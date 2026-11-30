import Darwin
import Foundation
import Security
import TrellisControl
import TrellisCore
import TrellisLink

/// A device asking to pair, for the Mac's **Allow "<device name>" to connect?** sheet (MC-8). Everything here came from
/// the phone and is untrusted: the name is already made safe to show.
public struct PairingRequest: Equatable, Identifiable, Sendable {
    public let id: UUID
    /// Control characters and invisible formatting removed, truncated (`DeviceName.display`).
    public let deviceName: String
    public let platform: String
    /// A short fingerprint of the device's key, to tell two devices with the same name apart.
    public let keyHash: String
}

/// The person's answer on the sheet.
public enum PairingDecision: Equatable, Sendable {
    case allow(permissions: DevicePermissions, spaces: SpaceScope, notifications: Bool)
    /// **Cancel**, or Settings closed.
    case decline
}

/// How a pairing request ended, so the sheet can close and say why.
public enum PairingEnd: Equatable, Sendable {
    case approved(grantID: UUID)
    case declined
    /// The phone left (its **Cancel**, or the connection dropped) before a decision.
    case abandoned
    /// Allowed, but the grant couldn't be saved; nothing was granted.
    case failed(GrantError)
}

/// Why no code could be shown (MC-8).
public enum PairingStartError: Error, Equatable, Sendable {
    /// Neither **Allow on this network** nor **Allow over Tailscale** is on.
    case noPathAllowed
    /// Only Tailscale is on, and it isn't running or signed in.
    case tailscaleNotRunning(TailscaleBackend)
    /// A path is on but nothing is listening (no network, the port taken, or the link key unavailable).
    case notListening
}

/// The pairing code on show and its single use (FR-MC01). One code at a time: showing a new one retires the last.
struct PairingOffer {
    static let lifetime: TimeInterval = 300
    enum Use: Equatable { case open, handshaking, used }
    let id = UUID()
    let secret: Data
    let expiresAt: Date
    var use = Use.open

    init(expiresAt: Date) {
        var bytes = [UInt8](repeating: 0, count: PairingCode.secretLength)
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess, "no system randomness")
        secret = Data(bytes); self.expiresAt = expiresAt
    }
}

/// Counts failed pairing handshakes (a wrong secret): past `limit` in `window`, pairing attempts are refused as busy.
struct PairingAttemptLimiter {
    var limit = 5
    var window: TimeInterval = 60
    private var failures: [Date] = []

    mutating func isLimited(at now: Date) -> Bool {
        failures.removeAll { now.timeIntervalSince($0) >= window }
        return failures.count >= limit
    }
    mutating func recordFailure(at now: Date) { failures.append(now) }
}

/// The phone's protocol 2 session (FR-MC04): the same JSON-RPC as the automation socket, but `auth.authenticate` signs in
/// with the device key the Noise handshake proved, never a token. A token sent here is ignored.
struct DeviceControlHandler: ControlHandler {
    let handler: AuthorizingControlHandler
    let deviceKey: Data
    let path: DevicePath

    func authenticate(_ params: JSONValue?, connectionID: UUID, peerUID: uid_t) async -> Result<(ControlIdentity, JSONValue), ControlError> {
        guard params?["protocolVersion"] == .number(Double(ControlDiscovery.currentProtocolVersion)) else { return .failure(.unsupportedVersion) }
        return await handler.authenticate(deviceKey: deviceKey, connectionID: connectionID, path: path)
    }

    func dispatch(_ method: String, params: JSONValue?, identity: ControlIdentity) async -> Result<JSONValue, ControlError> {
        await handler.dispatch(method, params: params, identity: identity)
    }

    func disconnected(connectionID: UUID) async { await handler.disconnected(connectionID: connectionID) }
}
