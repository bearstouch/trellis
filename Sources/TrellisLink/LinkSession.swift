import Foundation

/// How long to wait before each reconnect attempt (FR-MC08): doubling from `initial` to `maximum`.
public struct LinkBackoff: Equatable, Sendable {
    public var initial: TimeInterval
    public var maximum: TimeInterval
    public init(initial: TimeInterval = 0.5, maximum: TimeInterval = 30) { self.initial = initial; self.maximum = maximum }
    public func delay(attempt: Int) -> TimeInterval { min(maximum, initial * pow(2, Double(max(0, min(attempt, 16))))) }
}

/// The phone's connection to one paired Mac (FR-MC08, MC-19): it races every known path, prefers the local one and moves
/// to it when it appears, reconnects with backoff, and keeps one event subscription alive across connections. On every new
/// connection it subscribes again with `afterSequence`, and drops any event at or before the last one delivered, so no
/// event is lost or delivered twice. A restarted Mac (a new instance) or an `events.gap` asks the app for a fresh snapshot.
public actor LinkSession {
    public enum State: Equatable, Sendable {
        case idle
        case connecting
        case connected(LinkPath)
        /// The last attempt failed; another starts at `retryAt`.
        case offline(LinkClientError, retryAt: Date?)
        /// The Mac refused this device (revoked, or paired again elsewhere). No more attempts are made until `start` (the
        /// app returning to the foreground): the refusal is unauthenticated, so it never stops the phone for good.
        case notPaired
    }

    public enum Update: Sendable {
        case state(State)
        /// The Mac's addresses or name changed; save the record.
        case mac(SavedMac)
        /// Take a fresh snapshot (`workspace.get`): the Mac restarted, or events were missed.
        case resnapshot
        /// An `events.event` notification's params, in sequence order, each once.
        case event(LinkJSON)
        /// Connected anew (a reconnect or a path change): open terminals attach again (MC-12).
        case reconnected(LinkPath)
    }

    public struct Clock: Sendable {
        public var now: @Sendable () -> Date
        public var sleep: @Sendable (TimeInterval) async throws -> Void
        public init(now: @escaping @Sendable () -> Date = { Date() }, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
            self.now = now; self.sleep = sleep
        }
    }

    public private(set) var mac: SavedMac
    public private(set) var state: State = .idle
    private let phoneKey: NoiseKeyPair
    private let connector: LinkConnector
    private let discovered: @Sendable () async -> [LinkAddress]
    private let backoff: LinkBackoff
    private let clock: Clock
    /// While on Tailscale, how often to look for the local path.
    private let upgradeInterval: TimeInterval
    private var observer: @Sendable (Update) -> Void = { _ in }
    private var connection: LinkRPCConnection?
    private var running = false
    private var loop: Task<Void, Never>?
    private var upgrader: Task<Void, Never>?
    private var failures = 0
    private var instanceID: String?
    private var topics: [String] = []
    private var lastSequence: Double?
    private var connectedWaiters: [CheckedContinuation<Bool, Never>] = []
    private var wake: CheckedContinuation<Void, Never>?
    private var wakeGeneration = 0

    public init(
        mac: SavedMac, phoneKey: NoiseKeyPair, connector: LinkConnector = LinkConnector(), discovered: @escaping @Sendable () async -> [LinkAddress] = { [] },
        backoff: LinkBackoff = LinkBackoff(), clock: Clock = Clock(), upgradeInterval: TimeInterval = 15
    ) {
        self.mac = mac; self.phoneKey = phoneKey; self.connector = connector; self.discovered = discovered; self.backoff = backoff; self.clock = clock
        self.upgradeInterval = upgradeInterval
    }

    public func observe(_ observer: @escaping @Sendable (Update) -> Void) { self.observer = observer }

    /// The topics to follow (`events.subscribe`); applied now if connected and on every later connection.
    public func follow(topics: [String]) async {
        self.topics = topics
        if let connection { await subscribe(on: connection, instanceChanged: false) }
    }

    /// Connects and keeps connecting until `stop` (the app comes to the foreground, MC-19).
    public func start() {
        guard !running else { wakeUp(); return }
        running = true
        failures = 0
        loop = Task { await self.run() }
    }

    /// Closes the connection and stops trying (the app goes to the background, or the Mac is removed).
    public func stop() async {
        running = false
        loop?.cancel(); upgrader?.cancel()
        loop = nil; upgrader = nil
        wakeUp()
        let old = connection
        connection = nil
        await old?.close()
        resolveWaiters(false)
        set(.idle)
    }

    /// The network changed (Wi-Fi joined or lost): retry now instead of waiting out the backoff, and look for the local path.
    public func networkChanged() async {
        failures = 0
        wakeUp()
        if case .connected(.tailscale) = state { await tryUpgrade() }
    }

    /// A protocol 2 call on the current connection. Fails at once when there is none: nothing is queued for later (MC-13).
    public func call(_ method: String, _ params: [String: LinkJSON] = [:]) async throws(LinkRPCError) -> LinkJSON {
        guard let connection else { throw .connectionLost }
        return try await connection.call(method, params)
    }

    /// A notification on the current connection (an output acknowledgement, MC-27); dropped when there is none.
    public func notify(_ method: String, _ params: [String: LinkJSON]) async {
        await connection?.notify(method, params)
    }

    /// A mutating call carrying `idempotencyKey`, sent again if the connection is lost before the answer and a new one opens
    /// within `window` (a path change, FR-MC08). The Mac runs a repeated key once, so input is never typed twice; while
    /// that first run is still going, the resend is answered CONFLICT and asked again until the window ends.
    public func callIdempotent(_ method: String, _ params: [String: LinkJSON], window: TimeInterval = 8) async throws(LinkRPCError) -> LinkJSON {
        guard params["idempotencyKey"]?.string?.isEmpty == false else { throw .malformed }
        // No connection when asked: fail at once. Only a call the connection was lost under waits for the next one.
        guard let first = connection else { throw .connectionLost }
        do {
            return try await first.call(method, params)
        } catch .connectionLost {
            let deadline = clock.now().addingTimeInterval(window)
            // The lost connection may not have reported its end yet: wait for another one.
            guard await waitForConnection(window, replacing: first) else { throw .connectionLost }
            // The identical request again, so CONFLICT can only mean the Mac's first run hasn't finished yet: ask again for
            // its answer rather than say "not sent" about input that may have been typed.
            while true {
                do {
                    return try await call(method, params)
                } catch .server(let code, let message) where code == "CONFLICT" {
                    guard clock.now() < deadline, !Task.isCancelled else { throw .server(code: code, message: message) }
                    try? await clock.sleep(0.1)
                }
            }
        }
    }

    // MARK: Connecting

    private func run() async {
        while running && !Task.isCancelled {
            if connection == nil {
                set(.connecting)
                do {
                    try await open(mac.candidates(discovered: await discovered()))
                    failures = 0
                } catch .refused(.notPaired) {
                    guard !Task.isCancelled else { return }
                    running = false
                    set(.notPaired)
                    return
                } catch {
                    // `stop` (and maybe a new `start`) happened meanwhile: this loop is over.
                    guard !Task.isCancelled else { return }
                    let delay = backoff.delay(attempt: failures)
                    failures += 1
                    set(.offline(error, retryAt: clock.now().addingTimeInterval(delay)))
                    await pause(delay)
                    continue
                }
            }
            // Connected: wait until it ends, then go round again. It may already have ended while `open` finished.
            guard connection != nil else { continue }
            await waitForWake()
        }
    }

    /// Parks the loop until `wakeUp`. Only one wait at a time; an earlier one is resumed rather than lost.
    private func waitForWake() async {
        await withCheckedContinuation { continuation in
            let earlier = wake
            wake = continuation
            earlier?.resume()
        }
    }

    /// Waits out `delay`, or less if something wakes the loop (`networkChanged`, `start`, `stop`).
    private func pause(_ delay: TimeInterval) async {
        wakeGeneration += 1
        let generation = wakeGeneration
        let sleeper = Task { [clock] in
            try? await clock.sleep(delay)
            self.wakeUp(generation)
        }
        await waitForWake()
        sleeper.cancel()
    }

    /// Resumes the loop's wait. A late timer passes the generation it was started for, so it never ends a later wait.
    private func wakeUp(_ generation: Int? = nil) {
        if let generation, generation != wakeGeneration { return }
        wakeGeneration += 1
        let waiting = wake
        wake = nil
        waiting?.resume()
    }

    /// Connects over the best of `candidates`, authenticates, follows the topics, then retires any previous connection.
    private func open(_ candidates: [LinkCandidate]) async throws(LinkClientError) {
        let key = phoneKey, macKey = mac.publicKey
        let established = try await connector.connect(candidates) { () throws(LinkChannelError) in
            try LinkInitiator(kind: .connect, staticKey: key, macPublicKey: macKey)
        }
        let next = LinkRPCConnection(established, now: clock.now)
        // One ordered inbox per connection: a task per notification could run out of order, and the sequence check below
        // would then drop the earlier event. The end comes last, after every notification.
        let (inbox, feed) = AsyncStream<Inbound>.makeStream()
        Task {
            for await item in inbox {
                switch item {
                case .notification(let method, let params): self.notification(method, params)
                case .ended: self.ended(next)
                }
            }
        }
        await next.start(
            notification: { method, params in feed.yield(.notification(method, params)) },
            closed: {
                feed.yield(.ended)
                feed.finish()
            })
        do {
            _ = try await next.call("auth.authenticate", ["protocolVersion": .number(2)])
        } catch .server(code: "AUTH_REQUIRED", _) {
            await next.close()
            throw .refused(.notPaired)
        } catch {
            await next.close()
            throw .closed
        }
        var instanceChanged = false
        if let welcome = next.welcome {
            instanceChanged = instanceID != nil && instanceID != welcome.instanceID
            instanceID = welcome.instanceID
            mac.adopt(welcome, at: clock.now(), path: established.candidate.path)
        } else {
            mac.lastSeenAt = clock.now(); mac.lastPath = established.candidate.path
        }
        observer(.mac(mac))
        if instanceChanged { lastSequence = nil; observer(.resnapshot) }
        await subscribe(on: next, instanceChanged: instanceChanged)
        // `stop` ran while this connected, or the connection ended (its end was ignored, as it wasn't current yet): don't install it.
        guard !Task.isCancelled, running, await !next.isClosed else {
            await next.close()
            throw .closed
        }
        let previous = connection
        connection = next
        await previous?.close()
        set(.connected(established.candidate.path))
        observer(.reconnected(established.candidate.path))
        resolveWaiters(true)
        scheduleUpgrade()
    }

    private enum Inbound: Sendable {
        case notification(String, LinkJSON)
        case ended
    }

    private func subscribe(on connection: LinkRPCConnection, instanceChanged: Bool) async {
        guard !topics.isEmpty else { return }
        var params: [String: LinkJSON] = ["topics": .array(topics.map(LinkJSON.string))]
        if let lastSequence, let instanceID, !instanceChanged {
            params["afterSequence"] = .number(lastSequence); params["instanceId"] = .string(instanceID)
        }
        do {
            _ = try await connection.call("events.subscribe", params)
        } catch .server(code: "INVALID_CURSOR", _) {
            // The cursor is from another instance or ahead of the stream: start over from a snapshot.
            lastSequence = nil
            observer(.resnapshot)
            _ = try? await connection.call("events.subscribe", ["topics": .array(topics.map(LinkJSON.string))])
        } catch {}
    }

    private func notification(_ method: String, _ params: LinkJSON) {
        switch method {
        case "events.event":
            guard let sequence = params["sequence"]?.number else { observer(.event(params)); return }
            // The same event can arrive on the old and the new connection while the path changes: deliver it once.
            if let lastSequence, sequence <= lastSequence { return }
            lastSequence = sequence
            observer(.event(params))
        case "events.gap":
            observer(.resnapshot)
        case LinkProtocol.addressesNotification:
            // The Mac's addresses changed while connected (MC-28): save them for the next connection.
            guard let data = try? JSONEncoder().encode(params), let welcome = try? LinkWelcome.decode(data), case .connected(let path) = state else { return }
            mac.adopt(welcome, at: clock.now(), path: path)
            observer(.mac(mac))
        default: break
        }
    }

    private func ended(_ closed: LinkRPCConnection) {
        guard connection === closed else { return }
        connection = nil
        upgrader?.cancel()
        guard running else { return }
        set(.connecting)
        wakeUp()
    }

    // MARK: Moving to the local path

    private func scheduleUpgrade() {
        upgrader?.cancel()
        guard case .connected(.tailscale) = state else { return }
        upgrader = Task { [clock, upgradeInterval] in
            while !Task.isCancelled {
                try? await clock.sleep(upgradeInterval)
                guard !Task.isCancelled else { return }
                await self.tryUpgrade()
            }
        }
    }

    /// On Tailscale, try the local addresses alone; a success replaces the Tailscale connection (FR-MC08).
    private func tryUpgrade() async {
        guard case .connected(.tailscale) = state else { return }
        let local = mac.candidates(discovered: await discovered()).filter { $0.path == .local }
        guard !local.isEmpty else { return }
        try? await open(local)
    }

    // MARK: Helpers

    private func waitForConnection(_ window: TimeInterval, replacing lost: LinkRPCConnection) async -> Bool {
        // Checking `isClosed` suspends: a new connection installed meanwhile must not be missed, so look again.
        var current = connection
        while let candidate = current, candidate !== lost {
            if await !candidate.isClosed { return true }
            guard connection !== candidate else { break }
            current = connection
        }
        guard running else { return false }
        let timer = Task { [clock] in
            try? await clock.sleep(window)
            // Cancelled once its waiter was answered: don't end another caller's wait early.
            guard !Task.isCancelled else { return }
            self.resolveWaiters(false)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { connectedWaiters.append($0) }
    }

    private func resolveWaiters(_ connected: Bool) {
        let waiting = connectedWaiters
        connectedWaiters = []
        for waiter in waiting { waiter.resume(returning: connected) }
    }

    private func set(_ next: State) {
        guard state != next else { return }
        state = next
        observer(.state(next))
    }
}
