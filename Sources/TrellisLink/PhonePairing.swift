import Foundation

/// Why pairing ended without a saved Mac; the app says which (MC-9).
public enum PhonePairingError: Error, Equatable, Sendable {
    /// No address in the code answered (Tailscale off on the phone, another network).
    case unreachable
    /// The person chose **Cancel** on the Mac, or closed Settings.
    case declined
    case expired
    case alreadyUsed
    /// The Mac doesn't speak this app's link version.
    case unsupportedVersion
    /// The Mac is busy with another pairing or too many attempts.
    case busy
    /// The handshake failed: a different code, a look-alike Mac, or a damaged connection.
    case handshakeFailed
    /// The connection ended before the Mac answered.
    case connectionLost
}

/// The phone's side of pairing (FR-MC01, MC-9): connect over any address in the code with `Noise_XXpsk3`, send the hello,
/// then wait while the person decides on the Mac. Nothing is saved here; the caller saves the returned Mac.
public struct PhonePairing: Sendable {
    public var connector: LinkConnector
    /// How long to wait for the decision; the Mac's own code expiry (five minutes) ends it first.
    public var decisionTimeout: TimeInterval
    public var now: @Sendable () -> Date

    public init(connector: LinkConnector = LinkConnector(), decisionTimeout: TimeInterval = 330, now: @escaping @Sendable () -> Date = { Date() }) {
        self.connector = connector; self.decisionTimeout = decisionTimeout; self.now = now
    }

    /// Cancelling the calling task closes the connection: the Mac's sheet goes away and nothing is saved on either side.
    /// - Parameter waiting: called once the Mac has the request, so the app can say "Waiting for approval on your Mac".
    public func pair(_ code: PairingCode, phoneKey: NoiseKeyPair, hello: PairingHello, waiting: @escaping @Sendable (LinkPath) -> Void) async throws(PhonePairingError)
        -> SavedMac
    {
        let payload: Data
        do { payload = try hello.encoded() } catch { throw .handshakeFailed }
        let candidates = code.localAddresses.map { LinkCandidate($0, path: .local) } + code.tailscaleAddresses.map { LinkCandidate($0, path: .tailscale) }
        let established: LinkEstablished
        do {
            established = try await connector.connect(candidates) { () throws(LinkChannelError) in
                try LinkInitiator(kind: .pair, staticKey: phoneKey, macPublicKey: code.macPublicKey, secret: code.secret, payload: payload)
            }
        } catch {
            throw Self.map(error)
        }
        waiting(established.candidate.path)
        let result = try await awaitResult(established)
        switch result.outcome {
        case .approved:
            guard let welcome = result.welcome else { throw .handshakeFailed }
            var mac = SavedMac(
                publicKey: code.macPublicKey, name: welcome.macName, localAddresses: code.localAddresses, tailscaleAddresses: code.tailscaleAddresses,
                pairedAt: now())
            mac.adopt(welcome, at: now(), path: established.candidate.path)
            return mac
        case .declined: throw .declined
        case .expired: throw .expired
        case .alreadyUsed: throw .alreadyUsed
        case .unsupportedVersion: throw .unsupportedVersion
        }
    }

    private func awaitResult(_ established: LinkEstablished) async throws(PhonePairingError) -> PairingResult {
        let stream = established.stream
        let timeout = decisionTimeout
        let timer = Task {
            try await Task.sleep(for: .seconds(timeout))
            stream.close()
        }
        defer { timer.cancel(); stream.close() }
        var channel = established.channel
        do {
            return try await withTaskCancellationHandler {
                var messages = try channel.receive(Data())
                while messages.isEmpty { messages = try channel.receive(try await stream.receive()) }
                return try PairingResult.decode(messages[0])
            } onCancel: {
                stream.close()
            }
        } catch {
            // The Mac closes without a result when the secret was wrong (the psk fails its last message) or it went away.
            throw .connectionLost
        }
    }

    static func map(_ error: LinkClientError) -> PhonePairingError {
        switch error {
        case .unreachable, .noAddresses, .timedOut: .unreachable
        case .refused(.codeExpired), .refused(.noPairing): .expired
        case .refused(.codeUsed): .alreadyUsed
        case .refused(.busy): .busy
        case .refused(.notPaired): .handshakeFailed
        case .handshake: .handshakeFailed
        case .closed: .connectionLost
        }
    }
}
