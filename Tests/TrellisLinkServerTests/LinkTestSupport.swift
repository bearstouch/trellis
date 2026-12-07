import Darwin
import Foundation
import XCTest
import TrellisControl
import TrellisCore
import TrellisLink

@testable import TrellisLinkServer

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_900_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}

struct NoSecrets: GrantSecretStore {
    func store(_ token: String, grantID: UUID) throws {}
    func remove(grantID: UUID) {}
}

/// Answers every allowed method with its name; the dispatcher has already checked capabilities and scope.
struct StubDomain: ControlDomainV2 {
    let space = UUID(uuidString: "5A5A5A5A-0000-4000-8000-000000000001")!
    let tab = UUID(uuidString: "5A5A5A5A-0000-4000-8000-000000000002")!
    let pane = UUID(uuidString: "5A5A5A5A-0000-4000-8000-000000000003")!
    func snapshot() async -> WorkspaceSnapshot {
        var snapshot = WorkspaceSnapshot()
        snapshot.spaces = [Space(id: space, name: "api-server", tabIDs: [tab], activeTabID: tab)]
        snapshot.tabs[tab] = WorkspaceTab(id: tab, spaceID: space, title: "claude", root: .pane(pane), activePaneID: pane)
        snapshot.activeSpaceID = space
        return snapshot
    }
    func host(_ id: UUID) async -> SavedHost? { nil }
    func revision(of subject: RevisionSubjectV2) async -> UInt64? { nil }
    func perform(_ call: CallV2) async -> Result<JSONValue, ControlError> { .success(.object(["method": .string(call.spec.name)])) }
}

/// StubDomain with a running session in its pane, counting what each method ran and calling `onPerform` first (for
/// example to drop the connection before the answer goes back).
final class CountingDomain: ControlDomainV2, @unchecked Sendable {
    let stub = StubDomain()
    let session = UUID(uuidString: "5A5A5A5A-0000-4000-8000-000000000004")!
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var _onPerform: (@Sendable (String) async -> Void)?
    var onPerform: (@Sendable (String) async -> Void)? {
        get { lock.withLock { _onPerform } }
        set { lock.withLock { _onPerform = newValue } }
    }
    func count(_ method: String) -> Int { lock.withLock { counts[method] ?? 0 } }
    func snapshot() async -> WorkspaceSnapshot {
        var snapshot = await stub.snapshot()
        snapshot.panes[stub.pane] = WorkspacePane(id: stub.pane, tabID: stub.tab, sessionID: session)
        return snapshot
    }
    func host(_ id: UUID) async -> SavedHost? { nil }
    func revision(of subject: RevisionSubjectV2) async -> UInt64? { nil }
    func perform(_ call: CallV2) async -> Result<JSONValue, ControlError> {
        lock.withLock { counts[call.spec.name, default: 0] += 1 }
        if let hook = onPerform { await hook(call.spec.name) }
        return .success(.object(["method": .string(call.spec.name), "runs": .number(Double(count(call.spec.name)))]))
    }
}

final class RecordingAdvertiser: LinkAdvertising, @unchecked Sendable {
    private let lock = NSLock()
    private var _advertised: (port: UInt16, keyHash: String)?
    var advertised: (port: UInt16, keyHash: String)? { lock.withLock { _advertised } }
    func advertise(port: UInt16, keyHash: String) { lock.withLock { _advertised = (port, keyHash) } }
    func stopAdvertising() { lock.withLock { _advertised = nil } }
}

/// Collects values handed over from other threads.
final class Inbox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func append(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
    var last: T? { lock.withLock { items.last } }
}

/// Polls until `condition` holds or `timeout` passes.
func eventually(_ timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

/// A port nothing listens on now (the kernel picks it).
func freePort() -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var sin = sockaddr_in()
    sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sin.sin_family = sa_family_t(AF_INET); sin.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    _ = withUnsafePointer(to: &sin) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &sin) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
    return UInt16(bigEndian: sin.sin_port)
}

/// A Mac (the real `LinkServer` over loopback TCP) and the phone-side code from TrellisLink.
final class LinkHarness: @unchecked Sendable {
    let clock = TestClock()
    let instanceID = UUID()
    let macKey = NoiseKeyPair()
    let phoneKey = NoiseKeyPair()
    let advertiser = RecordingAdvertiser()
    let port = freePort()
    let store: GrantStore
    let hub: EventHubV2
    let handler: AuthorizingControlHandler
    let server: LinkServer
    let requests = Inbox<PairingRequest>()
    let ended = Inbox<(UUID, PairingEnd)>()
    /// What each pairing request is answered with; nil leaves it waiting.
    var answer: PairingDecision? = .allow(permissions: .defaults, spaces: .all, notifications: true)

    init(limits: LinkServer.Limits = LinkServer.Limits(), allowLoopbackAsTailnet: Bool = true, domain: any ControlDomainV2 = StubDomain()) {
        let clock = clock
        store = GrantStore(url: nil, secrets: NoSecrets(), now: { clock.now })
        hub = EventHubV2(instanceID: instanceID, grants: store, now: { clock.now }, coalesceWindow: .milliseconds(1))
        handler = AuthorizingControlHandler(grants: store, domain: domain, events: hub)
        let key = macKey
        let anyPeer: @Sendable (DevicePath, IPAddressLiteral?) -> Bool = { _, _ in true }
        server = LinkServer(
            handler: handler, grants: store, instanceID: instanceID, loadKey: { _ in key }, macName: { "Test Mac" }, advertiser: advertiser, limits: limits,
            now: { clock.now }, peerAllowed: allowLoopbackAsTailnet ? anyPeer : LinkServer.tailnetPeersOnly)
        server.onPairing(
            request: { [weak self] request in
                guard let self else { return }
                requests.append(request)
                if let answer { server.decide(request.id, answer) }
            }, ended: { [weak self] id, end in self?.ended.append((id, end)) })
    }

    func start() async {
        let server = server
        await hub.setDelivery { id, data in server.push(data, to: id) }
    }

    /// Local on 127.0.0.1; Tailscale (as far as the server knows) on ::1.
    func plan(local: Bool = true, tailscale: Bool = false, tailscaleName: String? = nil) -> LinkPlan {
        var bindings: [LinkBinding] = []
        if local { bindings.append(LinkBinding(address: "127.0.0.1", path: .local, port: port)) }
        if tailscale { bindings.append(LinkBinding(address: "::1", path: .tailscale, port: port)) }
        return LinkPlan(bindings: bindings, port: port, tailscaleName: tailscaleName)
    }

    var connector: LinkConnector { LinkConnector(dialer: NWLinkDialer(), dialTimeout: 2, handshakeTimeout: 3, localGrace: 0.3, now: { [clock] in clock.now }) }

    var hello: PairingHello { PairingHello(deviceName: "Test iPhone", platform: .iPhone, appVersion: "0.1.0") }

    func pair(_ code: PairingCode, key: NoiseKeyPair? = nil) async throws(PhonePairingError) -> SavedMac {
        try await PhonePairing(connector: connector, decisionTimeout: 10, now: { [clock] in clock.now }).pair(code, phoneKey: key ?? phoneKey, hello: hello) { _ in }
    }

    func session(_ mac: SavedMac, key: NoiseKeyPair? = nil, upgradeInterval: TimeInterval = 3600) -> LinkSession {
        LinkSession(mac: mac, phoneKey: key ?? phoneKey, connector: connector, backoff: LinkBackoff(initial: 0.05, maximum: 0.2), upgradeInterval: upgradeInterval)
    }

    func code() throws -> PairingCode {
        switch server.startPairing() {
        case .success(let code): return code
        case .failure(let error): throw error
        }
    }
}

extension LinkSession {
    nonisolated func waitForState(_ timeout: TimeInterval = 5, _ match: @escaping @Sendable (State) -> Bool) async -> Bool {
        await eventually(timeout) { match(await state) }
    }
}
