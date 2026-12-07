import Foundation

/// An address to try, and the path it belongs to (FR-MC08).
public struct LinkCandidate: Equatable, Hashable, Sendable {
    public var address: LinkAddress
    public var path: LinkPath
    public init(_ address: LinkAddress, path: LinkPath) { self.address = address; self.path = path }
}

/// Why the phone couldn't connect. The app turns these into words (MC-9, MC-15).
public enum LinkClientError: Error, Equatable, Sendable {
    /// No address answered.
    case unreachable
    /// The Mac answered and turned the connection away (not paired, code expired or used, busy).
    case refused(LinkRefusal)
    /// The Mac answered, but the handshake failed: a look-alike Mac (`wrongMacKey`), a wrong pairing secret, or damage in
    /// transit.
    case handshake(LinkChannelError)
    /// The connection ended before the Mac finished answering.
    case closed
    case timedOut
    /// There was nothing to try.
    case noAddresses
}

/// A finished handshake on one stream.
public struct LinkEstablished: Sendable {
    public let stream: any LinkStream
    public let channel: LinkChannel
    /// The Mac's handshake payload (its welcome when connecting).
    public let payload: Data
    public let candidate: LinkCandidate
}

/// Runs the phone's side of a handshake on candidate addresses at once (FR-MC08): the first handshake to complete wins,
/// except that a winning Tailscale path waits `localGrace` for a local one still under way, because the local path is
/// preferred. Losing attempts are closed.
public struct LinkConnector: Sendable {
    public var dialer: any LinkDialer
    public var dialTimeout: TimeInterval
    public var handshakeTimeout: TimeInterval
    public var localGrace: TimeInterval
    public var now: @Sendable () -> Date

    public init(
        dialer: any LinkDialer = NWLinkDialer(), dialTimeout: TimeInterval = 6, handshakeTimeout: TimeInterval = 10, localGrace: TimeInterval = 0.4,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.dialer = dialer; self.dialTimeout = dialTimeout; self.handshakeTimeout = handshakeTimeout; self.localGrace = localGrace; self.now = now
    }

    private enum Attempt: Sendable {
        case done(LinkEstablished)
        case failed(LinkClientError)
        case graceOver
    }

    /// - Parameter initiator: makes a fresh handshake for each attempt (each needs its own ephemeral key).
    public func connect(_ candidates: [LinkCandidate], initiator: @escaping @Sendable () throws(LinkChannelError) -> LinkInitiator) async throws(LinkClientError)
        -> LinkEstablished
    {
        var unique: [LinkCandidate] = []
        for candidate in candidates where !unique.contains(candidate) { unique.append(candidate) }
        guard !unique.isEmpty else { throw .noAddresses }
        let outcome: Result<LinkEstablished, LinkClientError> = await withTaskGroup(of: Attempt.self) { group in
            for candidate in unique { group.addTask { await attempt(candidate, initiator: initiator) } }
            var pending = unique.count
            var held: LinkEstablished?
            var errors: [LinkClientError] = []
            var winner: LinkEstablished?
            while let next = await group.next() {
                switch next {
                case .graceOver:
                    winner = held
                case .done(let established):
                    pending -= 1
                    if let current = held {
                        // A local path beats a held Tailscale one; anything else that arrives late is closed.
                        if established.candidate.path == .local && current.candidate.path != .local {
                            current.stream.close(); winner = established
                        } else {
                            established.stream.close()
                        }
                    } else if established.candidate.path == .local || !unique.contains(where: { $0.path == .local }) {
                        winner = established
                    } else {
                        held = established
                        if pending == 0 {
                            winner = established
                        } else {
                            group.addTask { [localGrace] in
                                try? await Task.sleep(for: .seconds(localGrace)); return .graceOver
                            }
                        }
                    }
                case .failed(let error):
                    pending -= 1
                    errors.append(error)
                }
                // Nothing left to wait for: a held Tailscale connection wins (also when a second Tailscale address finished).
                if winner == nil, pending == 0, let held { winner = held }
                if winner != nil || pending == 0 { break }
            }
            group.cancelAll()
            // Close every attempt that finished after the choice.
            while let late = await group.next() { if case .done(let established) = late, established.stream !== winner?.stream { established.stream.close() } }
            if let winner { return .success(winner) }
            return .failure(Self.mostTelling(errors))
        }
        return try outcome.get()
    }

    /// A refusal or a failed handshake says more than an address that didn't answer.
    static func mostTelling(_ errors: [LinkClientError]) -> LinkClientError {
        if let refused = errors.first(where: { if case .refused = $0 { true } else { false } }) { return refused }
        if let handshake = errors.first(where: { if case .handshake = $0 { true } else { false } }) { return handshake }
        if errors.contains(.closed) { return .closed }
        if errors.contains(.timedOut) { return .timedOut }
        return errors.first ?? .unreachable
    }

    private func attempt(_ candidate: LinkCandidate, initiator: @Sendable () throws(LinkChannelError) -> LinkInitiator) async -> Attempt {
        let stream: any LinkStream
        do { stream = try await dialer.dial(candidate.address, timeout: dialTimeout) } catch LinkTransportError.timedOut { return .failed(.timedOut) } catch {
            return .failed(.unreachable)
        }
        do {
            var handshake = try initiator()
            // A losing attempt is cancelled: closing its stream ends a handshake still waiting on the Mac's answer.
            let (channel, payload) = try await withTaskCancellationHandler {
                try await Self.run(&handshake, on: stream, timeout: handshakeTimeout, now: now)
            } onCancel: {
                stream.close()
            }
            return .done(LinkEstablished(stream: stream, channel: channel, payload: payload, candidate: candidate))
        } catch let error as LinkClientError {
            stream.close()
            return .failed(error)
        } catch let error as LinkChannelError {
            stream.close()
            if case .refused(let reason) = error { return .failed(.refused(reason)) }
            return .failed(.handshake(error))
        } catch {
            stream.close()
            return .failed(.closed)
        }
    }

    /// Drives one handshake to completion on `stream`, closing it if `timeout` passes first.
    public static func run(_ handshake: inout LinkInitiator, on stream: any LinkStream, timeout: TimeInterval, now: @Sendable () -> Date) async throws -> (
        LinkChannel, Data
    ) {
        let expired = LinkOnce()
        let timer = Task {
            try await Task.sleep(for: .seconds(timeout))
            _ = expired.claim()
            stream.close()
        }
        defer { timer.cancel() }
        stream.send(try handshake.start())
        while true {
            let bytes: Data
            do { bytes = try await stream.receive() } catch { throw expired.claim() ? LinkClientError.closed : LinkClientError.timedOut }
            switch try handshake.receive(bytes, now: now()) {
            case .needMore: continue
            case .send(let out): stream.send(out)
            case .established(let channel, let out, let payload):
                stream.send(out)
                return (channel, payload)
            }
        }
    }
}
