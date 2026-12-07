import Darwin
import Foundation
import XCTest
import TrellisControl
import TrellisCore
import TrellisLink

@testable import TrellisLinkServer

/// MC-7, MC-28, MC-19 and MC-10 end to end: listeners, the paths, reconnecting and revocation, with the real `LinkServer` on
/// loopback (127.0.0.1 stands in for the local network, ::1 for Tailscale) and the phone's `LinkSession`.
final class LinkConnectionTests: XCTestCase {
    private var harness: LinkHarness!

    override func setUp() async throws {
        harness = LinkHarness()
        await harness.start()
    }

    override func tearDown() async throws { harness.server.stop() }

    /// Pairs the phone with defaults over the current plan and returns the saved Mac.
    private func paired(key: NoiseKeyPair? = nil) async throws -> SavedMac {
        try await harness.pair(try harness.code(), key: key)
    }

    private func updates(_ session: LinkSession) async -> Inbox<LinkSession.Update> {
        let inbox = Inbox<LinkSession.Update>()
        await session.observe { inbox.append($0) }
        return inbox
    }

    private func agentEvent(_ state: AgentState) async {
        let domain = StubDomain()
        await harness.hub.publish([.agentState(PaneRefV2(pane: domain.pane, session: UUID(), tab: domain.tab, space: domain.space), agentID: "claude", state: state, previous: nil)])
    }

    // MARK: MC-7, MC-28: off by default, only the allowed interfaces

    func testNothingListensOrIsAdvertisedByDefault() {
        let plan = LinkPlan(settings: MobileLinkSettings(), interfaces: [NetworkInterfaceAddress(interface: "en0", address: "192.168.1.20")], tailscale: nil)
        XCTAssertTrue(plan.bindings.isEmpty)
        let status = harness.server.apply(plan)
        XCTAssertEqual(status, LinkServerStatus())
        XCTAssertNil(harness.advertiser.advertised)
        XCTAssertNil(harness.server.publicKey, "the link key isn't even read until a path is on")
    }

    func testTheLocalListenerAdvertisesAKeyHashNotTheKey() throws {
        let status = harness.server.apply(harness.plan(local: true))
        XCTAssertEqual(status.local, .listening(["127.0.0.1"]))
        XCTAssertEqual(status.tailscale, .off)
        let advertised = try XCTUnwrap(harness.advertiser.advertised)
        XCTAssertEqual(advertised.port, harness.port)
        XCTAssertEqual(advertised.keyHash, LinkKeyHash.short(harness.macKey.publicKey))
        XCTAssertFalse(advertised.keyHash.contains(Base64URL.encode(harness.macKey.publicKey)))
        // Tailscale alone advertises nothing.
        harness.server.apply(harness.plan(local: false, tailscale: true))
        XCTAssertNil(harness.advertiser.advertised)
    }

    func testAPairedPhoneConnectsLocallyAndUsesProtocol2() async throws {
        harness.server.apply(harness.plan(local: true))
        let session = harness.session(try await paired())
        await session.start()
        let connected = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(connected)
        let result = try await session.call("workspace.get")
        XCTAssertEqual(result["method"]?.string, "workspace.get")
        let seen = await harness.store.grants.first { $0.isDevice }?.device
        XCTAssertEqual(seen?.lastPath, .local)
        await session.stop()
    }

    func testAnUnpairedDeviceIsRefusedAtTheHandshakeWithNoWorkspaceData() async throws {
        harness.server.apply(harness.plan(local: true))
        let stranger = SavedMac(
            publicKey: harness.macKey.publicKey, name: "Mac", localAddresses: [LinkAddress(host: "127.0.0.1", port: harness.port)!], tailscaleAddresses: [],
            pairedAt: harness.clock.now)
        let session = harness.session(stranger)
        await session.start()
        let refused = await session.waitForState { $0 == .notPaired }
        XCTAssertTrue(refused)
        do {
            _ = try await session.call("workspace.get")
            XCTFail("an unpaired device got an answer")
        } catch { XCTAssertEqual(error, .connectionLost) }
    }

    func testTheTailscaleListenerClosesPeersOutsideTheTailnetBeforeTheHandshake() async throws {
        let strict = LinkHarness(allowLoopbackAsTailnet: false)
        await strict.start()
        defer { strict.server.stop() }
        strict.server.apply(LinkPlan(bindings: [LinkBinding(address: "127.0.0.1", path: .tailscale, port: strict.port)], port: strict.port))
        let candidate = LinkCandidate(LinkAddress(host: "127.0.0.1", port: strict.port)!, path: .tailscale)
        let key = strict.phoneKey, macKey = strict.macKey.publicKey
        do {
            _ = try await strict.connector.connect([candidate]) { () throws(LinkChannelError) in try LinkInitiator(kind: .connect, staticKey: key, macPublicKey: macKey) }
            XCTFail("a non-tailnet peer got through")
        } catch {
            XCTAssertEqual(error, .closed, "closed with no answer, not refused after reading")
        }
    }

    func testTurningAPathOffClosesOnlyThatPathsConnections() async throws {
        harness.server.apply(harness.plan(local: true, tailscale: true))
        // One phone first dials only the local path, the other only Tailscale.
        var viaLocal = try await paired()
        viaLocal.tailscaleAddresses = []
        let secondKey = NoiseKeyPair()
        var viaTailscale = try await paired(key: secondKey)
        viaTailscale.localAddresses = []
        for (off, keep) in [(DevicePath.local, DevicePath.tailscale), (.tailscale, .local)] {
            harness.server.apply(harness.plan(local: true, tailscale: true))
            let onLocal = harness.session(viaLocal), onTailscale = harness.session(viaTailscale, key: secondKey)
            let localUpdates = await updates(onLocal), tailscaleUpdates = await updates(onTailscale)
            await onLocal.start(); await onTailscale.start()
            let both = await eventually {
                let local = await onLocal.state, tailscale = await onTailscale.state
                return local == .connected(.local) && tailscale == .connected(.tailscale)
            }
            XCTAssertTrue(both)
            let (closing, staying) = off == .local ? (onLocal, onTailscale) : (onTailscale, onLocal)
            let stayingUpdates = off == .local ? tailscaleUpdates : localUpdates
            let status = harness.server.apply(harness.plan(local: off != .local, tailscale: off != .tailscale))
            XCTAssertEqual(off == .local ? status.local : status.tailscale, .off)
            let closed = await closing.waitForState(2) { $0 != .connected(off == .local ? .local : .tailscale) }
            XCTAssertTrue(closed, "\(off) connections close")
            try await Task.sleep(for: .milliseconds(300))
            let state = await staying.state
            XCTAssertEqual(state, .connected(keep == .local ? .local : .tailscale), "\(keep) connections stay open")
            XCTAssertEqual(reconnects(stayingUpdates), 1, "the \(keep) connection was never dropped")
            await onLocal.stop(); await onTailscale.stop()
        }
    }

    func testStalledHandshakesAreBoundedAndTimedOut() async throws {
        var limits = LinkServer.Limits()
        limits.maximumHandshakes = 2; limits.handshakeTimeout = 0.5
        let bounded = LinkHarness(limits: limits)
        await bounded.start()
        defer { bounded.server.stop() }
        bounded.server.apply(bounded.plan())
        // Two silent connections fill the handshake slots; a third is turned away as busy at once.
        let stalled = (0..<2).map { _ in connectRaw(port: bounded.port) }
        let admitted = await eventually { bounded.server.connectionCount == 2 }
        XCTAssertTrue(admitted)
        let third = connectRaw(port: bounded.port)
        XCTAssertEqual(readAll(third, timeout: 2), LinkRefusal.busy.frame)
        // The stalled ones are closed when their handshake time runs out, and the slots free up.
        let freed = await eventually(3) { bounded.server.connectionCount == 0 }
        XCTAssertTrue(freed)
        for fd in stalled + [third] { close(fd) }
        // A real phone still gets through afterwards.
        let mac = try await bounded.pair(try bounded.code())
        XCTAssertEqual(mac.publicKey, bounded.macKey.publicKey)
    }

    func testAPortInUseIsReportedAndNothingElseBreaks() throws {
        let holder = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(holder) }
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sin.sin_family = sa_family_t(AF_INET); sin.sin_port = harness.port.bigEndian
        sin.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        XCTAssertEqual(withUnsafePointer(to: &sin) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(holder, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }, 0)
        XCTAssertEqual(listen(holder, 1), 0)
        let status = harness.server.apply(harness.plan(local: true))
        guard case .failed(let message) = status.local else { return XCTFail("\(status.local)") }
        XCTAssertTrue(message.contains("already in use"))
        XCTAssertEqual(harness.server.startPairing().failure, .notListening)
    }

    // MARK: MC-28: addresses follow Tailscale

    func testConnectedPhonesReceiveNewAddressesWhenTheyChange() async throws {
        harness.server.apply(harness.plan(local: true))
        let session = harness.session(try await paired())
        await session.start()
        let connected = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(connected)
        harness.server.apply(harness.plan(local: true, tailscale: true, tailscaleName: "mac.tail1234.ts.net"))
        let learned = await eventually { await session.mac.tailscaleAddresses.map(\.description) == ["mac.tail1234.ts.net:\(self.harness.port)", "[::1]:\(self.harness.port)"] }
        XCTAssertTrue(learned)
        let still = await session.state
        XCTAssertEqual(still, .connected(.local), "the local connection stays open")
        await session.stop()
    }

    // MARK: MC-19: choosing the path and recovering

    func testBothPathsReachablePrefersLocal() async throws {
        harness.server.apply(harness.plan(local: true, tailscale: true))
        let mac = try await paired()
        XCTAssertFalse(mac.tailscaleAddresses.isEmpty)
        let session = harness.session(mac)
        await session.start()
        let local = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(local)
        await session.stop()
    }

    func testOnTailscaleItMovesToTheLocalPathWhenItAppears() async throws {
        harness.server.apply(harness.plan(local: false, tailscale: true))
        let mac = try await paired()
        XCTAssertTrue(mac.localAddresses.isEmpty)
        let session = harness.session(mac)
        let inbox = await updates(session)
        await session.follow(topics: ["agent"])
        await session.start()
        let onTailscale = await session.waitForState { $0 == .connected(.tailscale) }
        XCTAssertTrue(onTailscale)
        await agentEvent(.working)
        let first = await eventually { self.events(inbox).count == 1 }
        XCTAssertTrue(first)
        // Home again: the Mac's local path comes up; the phone learns it, then moves when the network changes.
        harness.server.apply(harness.plan(local: true, tailscale: true))
        let learned = await eventually { await !session.mac.localAddresses.isEmpty }
        XCTAssertTrue(learned)
        await session.networkChanged()
        let moved = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(moved)
        await agentEvent(.needsInput)
        let second = await eventually { self.events(inbox).count == 2 }
        XCTAssertTrue(second)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(events(inbox).map { $0["data"]?["state"]?.string }, ["working", "needsInput"], "each event once, none lost")
        await session.stop()
    }

    func testWhenWiFiDropsItReconnectsOverTailscale() async throws {
        harness.server.apply(harness.plan(local: true, tailscale: true))
        let session = harness.session(try await paired())
        await session.start()
        let local = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(local)
        // Wi-Fi gone: only the Tailscale listener answers now.
        harness.server.apply(harness.plan(local: false, tailscale: true))
        let tailscale = await session.waitForState { $0 == .connected(.tailscale) }
        XCTAssertTrue(tailscale, "it moves to Tailscale with backoff, no user action")
        await session.stop()
    }

    func testAGapAsksForAFreshSnapshot() async throws {
        harness.server.apply(harness.plan())
        let session = harness.session(try await paired())
        let inbox = await updates(session)
        await session.follow(topics: ["agent"])
        await session.start()
        _ = await session.waitForState { $0 == .connected(.local) }
        await agentEvent(.working)
        let first = await eventually { self.events(inbox).count == 1 }
        XCTAssertTrue(first)
        harness.server.apply(harness.plan(local: false))
        _ = await session.waitForState { if case .connected = $0 { false } else { true } }
        // More events than the ring keeps happen while the phone is away.
        for index in 0...(EventHubV2.ringCapacity + 300) { await agentEvent(index.isMultiple(of: 2) ? .working : .needsInput) }
        harness.server.apply(harness.plan())
        await session.networkChanged()
        let resnapshot = await eventually { inbox.all.contains { if case .resnapshot = $0 { true } else { false } } }
        XCTAssertTrue(resnapshot, "events.gap makes the phone take a fresh snapshot")
        await session.stop()
    }

    func testAfterALostConnectionItReconnectsAndResumesFromTheLastSequence() async throws {
        harness.server.apply(harness.plan())
        let session = harness.session(try await paired())
        let inbox = await updates(session)
        await session.follow(topics: ["agent"])
        await session.start()
        let connected = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(connected)
        await agentEvent(.working)
        let first = await eventually { self.events(inbox).count == 1 }
        XCTAssertTrue(first)
        // The listener goes away (Wi-Fi drops), events happen meanwhile, then it comes back.
        harness.server.apply(harness.plan(local: false))
        let lost = await session.waitForState { if case .connected = $0 { false } else { true } }
        XCTAssertTrue(lost)
        await agentEvent(.needsInput)
        await agentEvent(.done)
        harness.server.apply(harness.plan())
        await session.networkChanged()
        let back = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(back)
        let all = await eventually { self.events(inbox).count == 3 }
        XCTAssertTrue(all, "missed events are replayed from afterSequence")
        XCTAssertEqual(events(inbox).map { $0["data"]?["state"]?.string }, ["working", "needsInput", "done"])
        let sequences = events(inbox).compactMap { $0["sequence"]?.number }
        XCTAssertEqual(sequences, sequences.sorted())
        XCTAssertEqual(Set(sequences).count, sequences.count)
        XCTAssertFalse(inbox.all.contains { if case .resnapshot = $0 { true } else { false } }, "same instance, nothing missed: no snapshot needed")
        await session.stop()
    }

    func testARestartedMacAsksForAFreshSnapshot() async throws {
        harness.server.apply(harness.plan())
        let session = harness.session(try await paired())
        let inbox = await updates(session)
        await session.follow(topics: ["agent"])
        await session.start()
        let connected = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(connected)
        harness.server.stop()
        // The same Mac key and grants, a new app instance.
        let key = harness.macKey
        let restarted = LinkServer(
            handler: harness.handler, grants: harness.store, instanceID: UUID(), loadKey: { _ in key }, macName: { "Test Mac" }, advertiser: nil, now: { [clock = harness.clock] in clock.now },
            peerAllowed: { _, _ in true })
        defer { restarted.stop() }
        restarted.apply(harness.plan())
        await session.networkChanged()
        let resnapshot = await eventually { inbox.all.contains { if case .resnapshot = $0 { true } else { false } } }
        XCTAssertTrue(resnapshot)
        let back = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(back)
        await session.stop()
    }

    func testWithoutAConnectionNothingIsQueuedForLater() async throws {
        let mac = SavedMac(publicKey: harness.macKey.publicKey, name: "Mac", localAddresses: [], tailscaleAddresses: [], pairedAt: harness.clock.now)
        let session = harness.session(mac)
        do {
            _ = try await session.call("session.sendInput", ["text": .string("ls\n")])
            XCTFail("sent without a connection")
        } catch { XCTAssertEqual(error, .connectionLost) }
    }

    /// MC-19, MC-13: the Mac runs the input, the connection drops before the answer reaches the phone, and the phone sends
    /// it again with the same `idempotencyKey` on the next connection: the Mac answers from its record and types it once.
    func testInputLostMidCallIsSentAgainButTypedOnce() async throws {
        harness.server.stop()
        let domain = CountingDomain()
        harness = LinkHarness(domain: domain)
        await harness.start()
        harness.server.apply(harness.plan())
        let session = harness.session(try await paired())
        let inbox = await updates(session)
        await session.start()
        let connected = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(connected)
        let grants = await harness.store.grants
        let grant = try XCTUnwrap(grants.first { $0.isDevice })
        // The first run drops every connection of the device while the call is running, so its answer is lost.
        let (server, handler) = (harness.server, harness.handler)
        domain.onPerform = { _ in
            domain.onPerform = nil
            server.closeConnections(await handler.connections(for: grant.id))
            // Answer only once the phone has seen the connection go, so the answer can't make it out.
            _ = await session.waitForState { if case .connected = $0 { false } else { true } }
        }
        let params = MobileAction.input(session: domain.session.uuidString, bytes: [0x6c, 0x73, 0x0d], key: "lost-answer-1")
        let answer = try await session.callIdempotent("session.sendInput", params)
        XCTAssertEqual(answer["method"]?.string, "session.sendInput")
        XCTAssertEqual(answer["runs"]?.number, 1, "the resend got the first run's answer")
        XCTAssertEqual(domain.count("session.sendInput"), 1, "typed once, though sent twice")
        XCTAssertGreaterThanOrEqual(reconnects(inbox), 1, "the answer was lost with the connection, so the phone sent it again on a new one")

        // A new key is new input: it runs.
        _ = try await session.callIdempotent("session.sendInput", MobileAction.input(session: domain.session.uuidString, bytes: [0x0d], key: "lost-answer-2"))
        XCTAssertEqual(domain.count("session.sendInput"), 2)
        await session.stop()
    }

    // MARK: MC-10: revoking

    func testRevokeClosesTheConnectionWithinASecondAndTheNextConnectionIsRefused() async throws {
        harness.server.apply(harness.plan())
        let session = harness.session(try await paired())
        await session.start()
        let connected = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(connected)
        let grants = await harness.store.grants
        let grant = try XCTUnwrap(grants.first { $0.isDevice })
        let ids = await harness.handler.connections(for: grant.id)
        XCTAssertEqual(ids.count, 1)
        let revokedAt = Date()
        try await harness.store.revoke(grant.id)
        harness.server.closeConnections(ids)
        let gone = await session.waitForState(1) { if case .connected = $0 { false } else { true } }
        XCTAssertTrue(gone)
        XCTAssertLessThan(Date().timeIntervalSince(revokedAt), 1)
        let refused = await session.waitForState { $0 == .notPaired }
        XCTAssertTrue(refused, "the phone says it's no longer paired")
    }

    func testEditedPermissionsApplyToTheOpenConnectionWithoutPairingAgain() async throws {
        harness.server.apply(harness.plan())
        let session = harness.session(try await paired())
        await session.start()
        _ = await session.waitForState { $0 == .connected(.local) }
        let before = try await session.call("grant.get")
        XCTAssertTrue(before["grant"]?["capabilities"]?.array?.contains(.string("session.input")) == true)
        let grants = await harness.store.grants
        let grant = try XCTUnwrap(grants.first { $0.isDevice })
        var narrower = grant.settings
        narrower.capabilities = DevicePermissions([]).capabilities
        try await harness.store.update(grant.id, to: narrower, expectedRevision: grant.revision, confirmedWidening: false)
        // What the app does on a narrowing edit: close the device's connections so it signs in again.
        harness.server.closeConnections(await harness.handler.connections(for: grant.id))
        let back = await eventually {
            guard await session.state == .connected(.local), let after = try? await session.call("grant.get") else { return false }
            return after["grant"]?["capabilities"]?.array == [.string("workspace.read")]
        }
        XCTAssertTrue(back, "the open connection now has the new limits, with no new pairing")
        XCTAssertEqual(harness.requests.all.count, 1)
        await session.stop()
    }

    func testARequestAfterRevocationDoesNotRun() async throws {
        harness.server.apply(harness.plan())
        let session = harness.session(try await paired())
        await session.start()
        _ = await session.waitForState { $0 == .connected(.local) }
        let grants = await harness.store.grants
        let grant = try XCTUnwrap(grants.first { $0.isDevice })
        // Revoked, but the connection not yet closed: the next call is refused by the live grant check.
        try await harness.store.revoke(grant.id)
        do {
            _ = try await session.call("workspace.get")
            XCTFail("a revoked device's request ran")
        } catch { XCTAssertEqual(error, .server(code: "AUTH_REQUIRED", message: "This grant expired or was revoked. Authenticate again with a valid grant.")) }
        await session.stop()
    }

    // MARK: Helpers

    private func reconnects(_ inbox: Inbox<LinkSession.Update>) -> Int {
        inbox.all.filter { if case .reconnected = $0 { true } else { false } }.count
    }

    private func events(_ inbox: Inbox<LinkSession.Update>) -> [LinkJSON] {
        inbox.all.compactMap { if case .event(let event) = $0 { event } else { nil } }
    }

    private func connectRaw(port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sin.sin_family = sa_family_t(AF_INET); sin.sin_port = port.bigEndian
        sin.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        _ = withUnsafePointer(to: &sin) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        return fd
    }

    private func readAll(_ fd: Int32, timeout: TimeInterval) -> Data {
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64)
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
}
