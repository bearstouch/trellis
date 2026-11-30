import Darwin
import Foundation
import TrellisControl
import TrellisCore
import TrellisLink

/// The Mac's end of mobile connect (FR-MC01, FR-MC04 to FR-MC06, FR-MC18): listeners on the addresses `LinkPlan` allows,
/// the Noise handshake, pairing with the person's approval, and each paired device's protocol 2 session over the same
/// `ControlSession` as the automation socket.
///
/// One thread per connection, as in `ControlServer`. Connections are bounded (`Limits`), a handshake has `handshakeTimeout`
/// to finish, and an unknown device is turned away before any method runs.
public final class LinkServer: @unchecked Sendable {
    public struct Limits: Sendable {
        public var maximumConnections = 16
        /// Connections still in their handshake; past it, new ones are turned away as busy.
        public var maximumHandshakes = 8
        public var handshakeTimeout: TimeInterval = 10
        /// Encrypted bytes queued for a slow phone before it is disconnected.
        public var outboundLimit = 2 * 1_048_576
        /// How long a pairing request may wait for the person's decision (the phone gives up a little later).
        public var decisionTimeout: TimeInterval = 320
        public init() {}
    }

    private let handler: AuthorizingControlHandler
    private let grants: GrantStore
    private let loadKey: @Sendable (_ hasPairedDevices: Bool) throws -> NoiseKeyPair
    public let instanceID: UUID
    private let macName: @Sendable () -> String
    private let advertiser: (any LinkAdvertising)?
    private let limits: Limits
    private let now: @Sendable () -> Date
    private let peerAllowed: @Sendable (DevicePath, IPAddressLiteral?) -> Bool

    /// The Tailscale listener answers tailnet peers only (FR-MC18); the local one answers anyone on the network.
    public static let tailnetPeersOnly: @Sendable (DevicePath, IPAddressLiteral?) -> Bool = { path, peer in path != .tailscale || peer?.isTailnet == true }

    private let lock = NSLock()
    private var key: NoiseKeyPair?
    private var listeners: [LinkBinding: LinkSocketListener] = [:]
    private var plan: LinkPlan?
    private var current = LinkServerStatus()
    private var connections: [UUID: LinkConnection] = [:]
    private var handshaking = 0
    private var offer: PairingOffer?
    private var limiter = PairingAttemptLimiter()
    private var decisions: [UUID: DecisionBox] = [:]
    private var welcome: LinkWelcome?
    private var pairingRequested: @Sendable (PairingRequest) -> Void = { _ in }
    private var pairingEnded: @Sendable (UUID, PairingEnd) -> Void = { _, _ in }

    /// - Parameter loadKey: reads (or, the first time, makes) the Mac's link key; called only once a path is on (MC-3). It is
    ///   told whether devices are paired: a key missing then is an error, never a reason to make a new one.
    public init(
        handler: AuthorizingControlHandler, grants: GrantStore, instanceID: UUID, loadKey: @escaping @Sendable (_ hasPairedDevices: Bool) throws -> NoiseKeyPair,
        macName: @escaping @Sendable () -> String = { Host.current().localizedName ?? "Mac" }, advertiser: (any LinkAdvertising)? = BonjourLinkAdvertiser(),
        limits: Limits = Limits(), now: @escaping @Sendable () -> Date = { Date() },
        peerAllowed: @escaping @Sendable (DevicePath, IPAddressLiteral?) -> Bool = LinkServer.tailnetPeersOnly
    ) {
        self.handler = handler; self.grants = grants; self.instanceID = instanceID; self.loadKey = loadKey; self.macName = macName
        self.advertiser = advertiser; self.limits = limits; self.now = now; self.peerAllowed = peerAllowed
    }

    public var status: LinkServerStatus { lock.withLock { current } }
    public var connectionCount: Int { lock.withLock { connections.count } }
    /// The Mac's public key, once loaded.
    public var publicKey: Data? { lock.withLock { key?.publicKey } }

    /// Called on a connection thread when a device asks to pair, and when that request ends.
    public func onPairing(request: @escaping @Sendable (PairingRequest) -> Void, ended: @escaping @Sendable (UUID, PairingEnd) -> Void) {
        lock.withLock {
            pairingRequested = request; pairingEnded = ended
        }
    }

    // MARK: Listening

    /// Moves the listeners to `plan`: starts what is new, stops what is gone, and closes the connections a stopped listener
    /// accepted (turning a path off closes its connections; the other path's stay open). Returns what each path does now.
    @discardableResult
    public func apply(_ plan: LinkPlan, hasPairedDevices: Bool = false) -> LinkServerStatus {
        let localOn = plan.localWaiting != nil || plan.bindings.contains { $0.path == .local }
        let tailscaleOn = plan.tailscaleWaiting != nil || plan.bindings.contains { $0.path == .tailscale }
        var keyError: String?
        if !plan.bindings.isEmpty, lock.withLock({ key }) == nil {
            do {
                let loaded = try loadKey(hasPairedDevices)
                lock.withLock { key = loaded }
            } catch {
                keyError = "Trellis couldn't read its link key from the Keychain (\(error)). Nothing listens until it can."
            }
        }
        let desired = keyError == nil ? Set(plan.bindings) : []
        let (stopping, dropped) = lock.withLock { () -> ([LinkSocketListener], [LinkConnection]) in
            let gone = listeners.keys.filter { !desired.contains($0) }
            let stopping = gone.compactMap { listeners.removeValue(forKey: $0) }
            let dropped = connections.values.filter { !desired.contains($0.binding) }
            self.plan = plan
            return (stopping, dropped)
        }
        for listener in stopping { listener.stop() }
        for connection in dropped { connection.shutdown() }
        var failures: [DevicePath: LinkListenerError] = [:]
        for binding in desired where lock.withLock({ listeners[binding] == nil }) {
            let listener = LinkSocketListener()
            do {
                try listener.start(address: binding.address, port: binding.port) { [weak self] fd, peer in self?.accept(fd, peer: peer, binding: binding) }
                lock.withLock { listeners[binding] = listener }
            } catch {
                // An address that went away meanwhile is retried on the next change; a taken port is reported.
                if failures[binding.path] == nil || error == .addressInUse { failures[binding.path] = error }
            }
        }
        let status = lock.withLock { () -> LinkServerStatus in
            func path(_ path: DevicePath, on: Bool, waiting: LinkPlan.Waiting?) -> LinkPathStatus {
                guard on else { return .off }
                if keyError != nil { return .failed("The link key is unavailable.") }
                if let waiting { return .waiting(waiting) }
                let listening = listeners.keys.filter { $0.path == path }.map(\.address).sorted()
                if let failure = failures[path], listening.isEmpty || failure == .addressInUse { return .failed(failure.message) }
                return listening.isEmpty ? .waiting(.noNetwork) : .listening(listening)
            }
            current = LinkServerStatus(
                local: path(.local, on: localOn, waiting: plan.localWaiting), tailscale: path(.tailscale, on: tailscaleOn, waiting: plan.tailscaleWaiting), keyError: keyError)
            return current
        }
        if status.local.isListening, let key = lock.withLock({ key }) {
            advertiser?.advertise(port: plan.port, keyHash: LinkKeyHash.short(key.publicKey))
        } else {
            advertiser?.stopAdvertising()
        }
        refreshWelcome()
        return status
    }

    /// Stops every listener, the advertisement and every connection.
    public func stop() {
        apply(LinkPlan(settings: MobileLinkSettings(), interfaces: [], tailscale: nil))
        let all = lock.withLock { Array(connections.values) }
        for connection in all { connection.shutdown() }
    }

    /// Ends the given protocol 2 connections (revocation, a narrowed grant): the phone reconnects and signs in again.
    public func closeConnections(_ controlIDs: Set<UUID>) {
        let matching = lock.withLock { connections.values.filter { $0.controlID.map(controlIDs.contains) == true } }
        for connection in matching { connection.shutdown() }
    }

    /// Queues an event line for a device connection; false when it isn't one of the link's. Output events go through the
    /// connection's pacer (MC-27); every other event is sent at once.
    public func push(_ data: Data, to controlID: UUID) -> Bool {
        guard let connection = lock.withLock({ connections.values.first { $0.controlID == controlID } }) else { return false }
        if data.range(of: Self.outputMarker) != nil, let value = try? JSONDecoder().decode(LinkJSON.self, from: data), case .object(let params)? = value["params"],
            let accepted = connection.sendOutput(params)
        {
            return accepted
        }
        return connection.sendLines(data, now: now())
    }

    /// The hub encodes with sorted keys, so every `session.output` event holds these bytes.
    private static let outputMarker = Data(#""type":"session.output""#.utf8)

    /// Link-level messages from the phone (MC-27), read before protocol 2: an output acknowledgement is handled here and
    /// goes no further; an attach starts that session's output afresh and then runs as usual. Returns true when consumed.
    private func intercept(_ message: Data, on connection: LinkConnection) -> Bool {
        let ack = message.range(of: Data(LinkOutput.ackNotification.utf8)) != nil
        guard ack || message.range(of: Data("session.attachMirror".utf8)) != nil, let value = try? JSONDecoder().decode(LinkJSON.self, from: message),
            let method = value["method"]?.string
        else { return false }
        switch method {
        case LinkOutput.ackNotification:
            if let session = value["params"]?["sessionId"]?.string, let cursor = value["params"]?["cursor"]?.string { connection.acknowledgeOutput(session: session, cursor: cursor) }
            return value["id"] == nil
        case "session.attachMirror":
            if let session = value["params"]?["id"]?.string { connection.resumeOutput(session: session) }
            return false
        default: return false
        }
    }

    // MARK: Pairing (MC-8)

    /// Makes a new single-use code for five minutes, retiring any earlier one. It holds the addresses of every path that is
    /// listening now: `lan` for the local network, the MagicDNS name and addresses for Tailscale.
    public func startPairing() -> Result<PairingCode, PairingStartError> {
        lock.withLock { () -> Result<PairingCode, PairingStartError> in
            guard let plan, current.local != .off || current.tailscale != .off else { return .failure(.noPathAllowed) }
            let (lan, ts) = addresses(plan)
            guard !lan.isEmpty || !ts.isEmpty, let key else {
                if current.local == .off, case .waiting(.tailscale(let backend)) = current.tailscale { return .failure(.tailscaleNotRunning(backend)) }
                return .failure(.notListening)
            }
            // A new code retires the last one.
            let fresh = PairingOffer(expiresAt: now().addingTimeInterval(PairingOffer.lifetime))
            offer = fresh
            let tailscale = Array(ts.prefix(3))
            let local = Array(lan.prefix(PairingCode.maximumAddresses - tailscale.count))
            return .success(PairingCode(macPublicKey: key.publicKey, secret: fresh.secret, localAddresses: local, tailscaleAddresses: tailscale, expiresAt: fresh.expiresAt))
        }
    }

    /// Retires the code on show and declines any request waiting on the sheet (Settings closed, the sheet dismissed).
    public func cancelPairing() {
        let waiting = lock.withLock { () -> [DecisionBox] in
            offer = nil
            return Array(decisions.values)
        }
        for box in waiting { box.resolve(.decline) }
    }

    /// The person's answer for a pairing request.
    public func decide(_ requestID: UUID, _ decision: PairingDecision) {
        lock.withLock { decisions[requestID] }?.resolve(decision)
    }

    // MARK: Connections

    private func accept(_ fd: Int32, peer: IPAddressLiteral?, binding: LinkBinding) {
        // The Tailscale listener answers tailnet peers only (FR-MC18), before any byte of the handshake.
        guard peerAllowed(binding.path, peer) else {
            close(fd)
            return
        }
        let connection = LinkConnection(fd: fd, binding: binding, outboundLimit: limits.outboundLimit, now: now)
        let admitted = lock.withLock { () -> Bool in
            guard listeners[binding] != nil, connections.count < limits.maximumConnections, handshaking < limits.maximumHandshakes else { return false }
            connections[connection.id] = connection
            handshaking += 1
            return true
        }
        guard admitted else {
            _ = LinkSocketIO.write(LinkRefusal.busy.frame, to: fd)
            close(fd)
            return
        }
        let thread = Thread { [self] in serve(connection) }
        thread.name = "Trellis link connection"
        thread.start()
    }

    private func serve(_ connection: LinkConnection) {
        var inHandshake = true
        defer {
            lock.withLock {
                if inHandshake {
                    handshaking -= 1
                    // A pairing handshake that stalled or dropped gives the code back: the secret is checked only in the
                    // last message, so anyone on the network can start one, and a reservation kept until expiry would block
                    // the real phone.
                    if let reserved = connection.reservedOffer, offer?.id == reserved, offer?.use == .handshaking { offer?.use = .open }
                }
                connections.removeValue(forKey: connection.id)
            }
            connection.finish()
        }
        guard let key = lock.withLock({ key }) else { return }
        let fd = connection.fd
        LinkSocketIO.setTimeouts(fd, receive: 0.5, send: 30)
        var responder = LinkResponder(
            staticKey: key, pairingSecret: { [weak self] in self?.offerSecret(for: connection) },
            isPaired: { [weak self] key in self?.isPaired(key) ?? false }, welcome: { [weak self] _ in self?.welcomeData() ?? Data() })
        let deadline = Date().addingTimeInterval(limits.handshakeTimeout)
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var result: (LinkChannel, LinkHandshakeKind, Data)?
        while result == nil {
            switch LinkSocketIO.read(fd, into: &buffer) {
            case .end: return
            case .tick:
                guard Date() < deadline, !connection.isClosed else { return }
            case .bytes(let bytes):
                do {
                    switch try responder.receive(bytes, now: now()) {
                    case .needMore: break
                    case .send(let out): connection.sendRaw(out)
                    case .established(let channel, let kind, let payload, let out):
                        connection.sendRaw(out)
                        result = (channel, kind, payload)
                    }
                } catch {
                    refuse(connection, after: error)
                    return
                }
                guard Date() < deadline else { return }
            }
        }
        lock.withLock { handshaking -= 1 }
        inHandshake = false
        guard let (channel, kind, payload) = result else { return }
        connection.setChannel(channel)
        switch kind {
        case .connect: runDevice(connection, key: channel.peerKey)
        case .pair: runPairing(connection, key: channel.peerKey, payload: payload)
        }
    }

    /// Says why, in the clear, when the reason helps the phone (`LinkRefusal`), and counts a failed pairing handshake.
    private func refuse(_ connection: LinkConnection, after error: LinkChannelError) {
        switch error {
        case .notPaired:
            connection.sendRaw(LinkRefusal.notPaired.frame)
        case .unexpectedHandshake:
            if let refusal = connection.refusal { connection.sendRaw(refusal.frame) }
        default:
            // A pairing handshake that had the secret and failed: most likely a wrong secret (the psk fails the last message).
            lock.withLock {
                guard let reserved = connection.reservedOffer, offer?.id == reserved, offer?.use == .handshaking else { return }
                offer?.use = .open
                limiter.recordFailure(at: now())
            }
        }
    }

    /// The secret while the code can be used by this connection, reserving it; otherwise nil with the reason noted.
    private func offerSecret(for connection: LinkConnection) -> Data? {
        lock.withLock { () -> Data? in
            let at = now()
            guard var offer else { connection.refusal = .noPairing; return nil }
            guard at < offer.expiresAt else { connection.refusal = .codeExpired; return nil }
            guard offer.use != .used else { connection.refusal = .codeUsed; return nil }
            guard offer.use == .open, !limiter.isLimited(at: at) else { connection.refusal = .busy; return nil }
            offer.use = .handshaking
            self.offer = offer
            connection.reservedOffer = offer.id
            return offer.secret
        }
    }

    private func isPaired(_ deviceKey: Data) -> Bool {
        // An unloaded store has no grants: a paired phone connecting early at launch would be told it isn't paired.
        Self.wait { [grants] in
            await grants.ensureLoaded()
            return await grants.activeGrant(deviceKey: deviceKey) != nil
        }
    }

    private func runDevice(_ connection: LinkConnection, key deviceKey: Data) {
        let session = ControlSession(
            peerUID: geteuid(), handler: DeviceControlHandler(handler: handler, deviceKey: deviceKey, path: connection.binding.path),
            reply: { [weak connection, now] data in connection?.sendLines(data, now: now()) ?? false })
        connection.controlID = session.connectionID
        var keepAlive: Int32 = 1, idle: Int32 = 60
        setsockopt(connection.fd, SOL_SOCKET, SO_KEEPALIVE, &keepAlive, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(connection.fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, socklen_t(MemoryLayout<Int32>.size))
        defer { Self.wait { await session.connectionClosed() } }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var bytes = Data()
        while true {
            guard let messages = connection.receive(bytes) else { return }
            for message in messages {
                if intercept(message, on: connection) { continue }
                // One JSON-RPC object per link message; the control session reads lines.
                let (output, close) = Self.wait { await session.receive(message + [0x0A]) }
                _ = connection.sendLines(output, now: now())
                if close { return }
            }
            switch LinkSocketIO.read(connection.fd, into: &buffer) {
            case .end: return
            case .tick:
                guard !connection.isClosed else { return }
                bytes = Data()
            case .bytes(let read): bytes = read
            }
        }
    }

    private func runPairing(_ connection: LinkConnection, key deviceKey: Data, payload: Data) {
        let valid = lock.withLock { () -> Bool in
            guard let reserved = connection.reservedOffer, offer?.id == reserved else { return false }
            offer?.use = .used
            return true
        }
        // The code was retired (Settings closed, a new code) while this handshake ran.
        guard valid else { sendResult(PairingResult(outcome: .declined), on: connection); return }
        guard let hello = try? PairingHello.decode(payload) else { return }
        guard hello.linkVersion == LinkProtocol.version else { sendResult(PairingResult(outcome: .unsupportedVersion), on: connection); return }
        let request = PairingRequest(
            id: UUID(), deviceName: DeviceName.display(hello.deviceName) ?? "Unnamed device", platform: hello.platform.rawValue, keyHash: LinkKeyHash.short(deviceKey))
        let box = DecisionBox()
        let (requested, ended) = lock.withLock { () -> (@Sendable (PairingRequest) -> Void, @Sendable (UUID, PairingEnd) -> Void) in
            decisions[request.id] = box
            return (pairingRequested, pairingEnded)
        }
        defer { _ = lock.withLock { decisions.removeValue(forKey: request.id) } }
        requested(request)
        let deadline = Date().addingTimeInterval(limits.decisionTimeout)
        var decision: PairingDecision?
        while decision == nil {
            decision = box.wait(timeout: 0.25)
            guard decision == nil else { break }
            if connection.isClosed || LinkSocketIO.peerClosed(connection.fd) { ended(request.id, .abandoned); return }
            if Date() >= deadline { decision = .decline }
        }
        switch decision {
        case .allow(let permissions, let spaces, let notifications):
            // The phone may have left while the sheet was up: grant nothing then.
            guard !LinkSocketIO.peerClosed(connection.fd) else { ended(request.id, .abandoned); return }
            let created = Self.wait { [grants] () -> Result<AutomationGrant, GrantError> in
                do throws(GrantError) {
                    return .success(
                        try await grants.createDevice(
                            name: request.deviceName, publicKey: deviceKey, platform: request.platform, permissions: permissions, spaces: spaces,
                            notifications: notifications))
                } catch { return .failure(error) }
            }
            switch created {
            case .success(let grant):
                sendResult(PairingResult(outcome: .approved, welcome: lock.withLock { welcome }), on: connection)
                ended(request.id, .approved(grantID: grant.id))
            case .failure(let error):
                sendResult(PairingResult(outcome: .declined), on: connection)
                ended(request.id, .failed(error))
            }
        default:
            sendResult(PairingResult(outcome: .declined), on: connection)
            ended(request.id, .declined)
        }
    }

    private func sendResult(_ result: PairingResult, on connection: LinkConnection) {
        guard let body = try? result.encoded() else { return }
        _ = connection.send(message: body, now: now())
        connection.flush()
    }

    // MARK: Addresses

    /// Listening addresses as the phone dials them: local ones, then the MagicDNS name and Tailscale addresses.
    private func addresses(_ plan: LinkPlan) -> (lan: [LinkAddress], ts: [LinkAddress]) {
        let bound = listeners.keys.sorted { $0.address < $1.address }
        let lan = bound.filter { $0.path == .local }.compactMap(\.linkAddress)
        var ts = bound.filter { $0.path == .tailscale }.compactMap(\.linkAddress)
        // IPv4 first: it's the one most phones' Tailscale routes reach.
        ts.sort { !$0.host.contains(":") && $1.host.contains(":") }
        if !ts.isEmpty, let name = plan.tailscaleName, let address = LinkAddress(host: name, port: plan.port) { ts.insert(address, at: 0) }
        return (lan, ts)
    }

    private func welcomeData() -> Data { (try? lock.withLock { welcome }?.encoded()) ?? Data() }

    /// Rebuilds the welcome; when the addresses changed, connected phones get them at once (MC-28).
    private func refreshWelcome() {
        let name = macName()
        let (next, devices, changed) = lock.withLock { () -> (LinkWelcome?, [LinkConnection], Bool) in
            guard let plan else { return (nil, [], false) }
            let (lan, ts) = addresses(plan)
            let next = LinkWelcome(instanceID: ConventionsV2.id(instanceID), macName: name, localAddresses: lan, tailscaleAddresses: ts)
            let changed = welcome != nil && welcome != next
            welcome = next
            // Connections being closed (their path just went off) get nothing more.
            return (next, connections.values.filter { $0.controlID != nil && !$0.isClosed }, changed)
        }
        guard changed, let next, !devices.isEmpty, let params = try? next.encoded(), let json = try? JSONDecoder().decode(JSONValue.self, from: params) else { return }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let note: JSONValue = .object(["jsonrpc": .string("2.0"), "method": .string(LinkProtocol.addressesNotification), "params": json])
        guard let line = try? encoder.encode(note) else { return }
        for device in devices { _ = device.sendLines(line, now: now()) }
    }

    /// Bridges a connection thread to async work; never called on the main thread or the cooperative pool.
    static func wait<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<T>()
        Task.detached {
            box.value = await work()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value!
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    var value: T?
}

/// One decision, handed from the UI to a waiting connection thread.
final class DecisionBox: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var value: PairingDecision?

    func resolve(_ decision: PairingDecision) {
        let first = lock.withLock { () -> Bool in
            guard value == nil else { return false }
            value = decision
            return true
        }
        if first { semaphore.signal() }
    }

    func wait(timeout: TimeInterval) -> PairingDecision? {
        _ = semaphore.wait(timeout: .now() + timeout)
        return lock.withLock { value }
    }
}

/// One accepted socket: its channel (send and receive share the Noise state, so both go through `lock`), and an ordered
/// writer queue with a byte limit so a slow phone can't hold memory.
final class LinkConnection: @unchecked Sendable {
    let id = UUID()
    let fd: Int32
    let binding: LinkBinding
    private let outboundLimit: Int
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "Trellis link writer")
    private var channel: LinkChannel?
    private var queued = 0
    private var closed = false
    private var finished = false
    private var closing = false
    private var _controlID: UUID?
    private var _refusal: LinkRefusal?
    private var _reservedOffer: UUID?
    private var pacer = OutputPacer()
    private var flushScheduled = false
    private let pacing = DispatchQueue(label: "Trellis link output")
    /// The channel's clock (key rotation), injected in tests; pacing itself runs on wall time.
    private let now: @Sendable () -> Date

    init(fd: Int32, binding: LinkBinding, outboundLimit: Int, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fd = fd; self.binding = binding; self.outboundLimit = outboundLimit; self.now = now
    }

    var controlID: UUID? {
        get { lock.withLock { _controlID } }
        set { lock.withLock { _controlID = newValue } }
    }
    var refusal: LinkRefusal? {
        get { lock.withLock { _refusal } }
        set { lock.withLock { _refusal = newValue } }
    }
    var reservedOffer: UUID? {
        get { lock.withLock { _reservedOffer } }
        set { lock.withLock { _reservedOffer = newValue } }
    }
    var isClosed: Bool { lock.withLock { closed } }

    func setChannel(_ channel: LinkChannel) { lock.withLock { self.channel = channel } }

    /// Every complete message in `bytes`; nil once the channel failed (the connection must close).
    func receive(_ bytes: Data) -> [Data]? {
        lock.withLock { () -> [Data]? in
            guard channel != nil else { return nil }
            do { return try channel!.receive(bytes) } catch {
                closed = true
                return nil
            }
        }
    }

    /// Writes handshake bytes as they are.
    func sendRaw(_ data: Data) { _ = lock.withLock { enqueueLocked(data) } }

    /// Seals one message and queues it, in the same step, so frames leave in nonce order.
    @discardableResult
    func send(message: Data, now: Date) -> Bool {
        lock.withLock { () -> Bool in
            guard !closed, channel != nil, let bytes = try? channel!.send(message, now: now) else {
                closed = true
                return false
            }
            return enqueueLocked(bytes)
        }
    }

    /// Sends each newline-terminated JSON line of `data` as its own message.
    @discardableResult
    func sendLines(_ data: Data, now: Date) -> Bool {
        var ok = true
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) { ok = send(message: Data(line), now: now) && ok }
        return ok
    }

    // MARK: Output (MC-27)

    /// Holds a `session.output` event for the next batch. Nil when it isn't one; false once the connection is closed.
    func sendOutput(_ params: [String: LinkJSON]) -> Bool? {
        lock.withLock { () -> Bool? in
            guard !closed else { return false }
            guard pacer.add(params) else { return nil }
            scheduleFlushLocked()
            return true
        }
    }

    func acknowledgeOutput(session: String, cursor: String) { lock.withLock { pacer.acknowledge(session: session, cursor: cursor) } }

    func resumeOutput(session: String) { lock.withLock { pacer.resume(session: session) } }

    private func scheduleFlushLocked() {
        let wall = Date()
        guard !flushScheduled, !closed, let due = pacer.due(now: wall) else { return }
        flushScheduled = true
        pacing.asyncAfter(deadline: .now() + max(0, due.timeIntervalSince(wall))) { [weak self] in self?.flushOutput() }
    }

    private func flushOutput() {
        // Output may fill at most half the write queue, so events and answers always have room.
        let events = lock.withLock { () -> [LinkJSON] in
            flushScheduled = false
            guard !closed else { return [] }
            return pacer.flush(now: Date(), queued: queued, queueLimit: outboundLimit / 2)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for event in events {
            guard let body = try? encoder.encode(event) else { continue }
            send(message: body, now: now())
        }
        lock.withLock { scheduleFlushLocked() }
    }

    @discardableResult
    private func enqueueLocked(_ data: Data) -> Bool {
        guard !closed, !data.isEmpty else { return false }
        guard queued + data.count <= outboundLimit else {
            closed = true
            Darwin.shutdown(fd, SHUT_RDWR)
            return false
        }
        queued += data.count
        let fd = self.fd
        writer.async { [self] in
            let ok = LinkSocketIO.write(data, to: fd)
            lock.withLock {
                queued -= data.count
                if !ok {
                    closed = true
                    if !finished { Darwin.shutdown(fd, SHUT_RDWR) }
                }
            }
        }
        return true
    }

    /// Waits until everything queued so far is written.
    func flush() { writer.sync {} }

    /// Wakes the connection's thread; it closes the socket. Under the lock, so a closed (and maybe reused) fd is never hit.
    func shutdown() {
        lock.withLock {
            closed = true
            if !finished { Darwin.shutdown(fd, SHUT_RDWR) }
        }
    }

    /// Called once by the connection's thread when it is done: stops new writes, flushes queued ones, then closes the socket.
    func finish() {
        let first = lock.withLock { () -> Bool in
            defer { closed = true }
            return !finished && !closing
        }
        guard first else { return }
        lock.withLock { closing = true }
        flush()
        lock.withLock {
            finished = true
            Darwin.shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }
}
