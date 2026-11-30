import CryptoKit
import Foundation

/// The link protocol's version, sent in the pairing hello and checked by both sides.
public enum LinkProtocol {
    public static let version = 1
    /// The Bonjour service the Mac advertises with **Allow on this network** on (FR-MC06).
    public static let bonjourService = "_trellis-link._tcp"
    /// The TXT record key holding `LinkKeyHash.short` of the Mac's key.
    public static let bonjourKeyHashKey = "kh"
    /// The listener's default port, the same on every allowed interface (MC-7, MC-28).
    public static let defaultPort: UInt16 = 47_821
    /// The JSON-RPC notification the Mac sends connected phones when its addresses change; its params are a `LinkWelcome`.
    public static let addressesNotification = "link.addresses"
}

/// A short, public fingerprint of a Mac's key for its Bonjour advertisement (FR-MC06): the phone matches a saved Mac by it,
/// and a browser on the network learns nothing it could use. The handshake still proves the key itself.
public enum LinkKeyHash {
    /// The first 8 bytes of SHA-256(key), base64url (11 characters).
    public static func short(_ key: Data) -> String { Base64URL.encode(Data(SHA256.hash(data: key).prefix(8))) }
}

/// What the Mac tells the phone in each handshake (`.connect`'s payload) and with a pairing result (MC-9, MC-19): its
/// current addresses, so the phone replaces the saved ones, and its app instance, so the phone knows when the Mac restarted
/// and its event cursors are void.
public struct LinkWelcome: Codable, Equatable, Sendable {
    public var linkVersion: Int
    /// The Mac app's instance (`instanceId` in protocol 2); changes on every launch.
    public var instanceID: String
    public var macName: String
    public var localAddresses: [LinkAddress]
    public var tailscaleAddresses: [LinkAddress]

    public init(linkVersion: Int = LinkProtocol.version, instanceID: String, macName: String, localAddresses: [LinkAddress], tailscaleAddresses: [LinkAddress]) {
        self.linkVersion = linkVersion; self.instanceID = instanceID; self.macName = macName
        self.localAddresses = localAddresses; self.tailscaleAddresses = tailscaleAddresses
    }

    private enum CodingKeys: String, CodingKey { case linkVersion, instanceID = "instanceId", macName, localAddresses = "lan", tailscaleAddresses = "ts" }

    /// Addresses that don't parse are dropped rather than failing the connection. Unlike the QR code's `ts`, entries aren't
    /// checked against Tailscale's ranges: the welcome arrives inside the handshake, authenticated by the pinned Mac key.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        linkVersion = try c.decode(Int.self, forKey: .linkVersion)
        instanceID = String(try c.decode(String.self, forKey: .instanceID).prefix(64))
        macName = DeviceName.display(try c.decodeIfPresent(String.self, forKey: .macName) ?? "") ?? ""
        let lan = (try c.decodeIfPresent([String].self, forKey: .localAddresses) ?? []).prefix(PairingCode.maximumAddresses)
        let ts = (try c.decodeIfPresent([String].self, forKey: .tailscaleAddresses) ?? []).prefix(PairingCode.maximumAddresses)
        localAddresses = lan.compactMap(LinkAddress.init)
        tailscaleAddresses = ts.compactMap(LinkAddress.init)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(linkVersion, forKey: .linkVersion); try c.encode(instanceID, forKey: .instanceID); try c.encode(macName, forKey: .macName)
        try c.encode(localAddresses.map(\.description), forKey: .localAddresses); try c.encode(tailscaleAddresses.map(\.description), forKey: .tailscaleAddresses)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= LinkHandshakeLimits.maximumPayload else { throw PairingMessageError.tooLarge }
        return data
    }

    public static func decode(_ data: Data) throws -> LinkWelcome {
        guard data.count <= LinkHandshakeLimits.maximumPayload else { throw PairingMessageError.tooLarge }
        return try JSONDecoder().decode(LinkWelcome.self, from: data)
    }
}

/// The Mac's first and only application message on a pairing connection (MC-8, MC-9): how pairing ended, and on
/// approval the welcome the phone saves. The Mac closes the connection after it; the phone reconnects by key.
public struct PairingResult: Codable, Equatable, Sendable {
    public var outcome: PairingOutcome
    public var welcome: LinkWelcome?
    public init(outcome: PairingOutcome, welcome: LinkWelcome? = nil) { self.outcome = outcome; self.welcome = welcome }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> PairingResult {
        guard data.count <= LinkHandshakeLimits.maximumPayload else { throw PairingMessageError.tooLarge }
        return try JSONDecoder().decode(PairingResult.self, from: data)
    }
}

/// What the phone tells the Mac in the pairing handshake's payload, so the Mac can ask
/// **Allow "<device name>" to connect?** (FR-MC01). Everything here is untrusted until the user allows it.
public struct PairingHello: Codable, Equatable, Sendable {
    public enum Platform: String, Codable, Sendable { case iPhone, iPad }

    public var linkVersion: Int
    public var deviceName: String
    public var platform: Platform
    public var appVersion: String

    public init(linkVersion: Int = LinkProtocol.version, deviceName: String, platform: Platform, appVersion: String) {
        self.linkVersion = linkVersion; self.deviceName = deviceName; self.platform = platform; self.appVersion = appVersion
    }

    /// Largest encoded hello either side accepts; a longer one is refused before decoding.
    public static let maximumEncodedSize = 4_096

    public func encoded() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumEncodedSize else { throw PairingMessageError.tooLarge }
        return data
    }

    public static func decode(_ data: Data) throws -> PairingHello {
        guard data.count <= maximumEncodedSize else { throw PairingMessageError.tooLarge }
        return try JSONDecoder().decode(PairingHello.self, from: data)
    }
}

/// How pairing ended, sent by the Mac so the phone can say why (MC-9).
public enum PairingOutcome: String, Codable, Equatable, Sendable {
    case approved
    /// The user chose **Cancel** or closed the sheet.
    case declined
    case expired
    case alreadyUsed
    /// The phone's link version isn't one this Mac speaks.
    case unsupportedVersion
}

public enum PairingMessageError: Error, Equatable, Sendable { case tooLarge }

/// Device names come from the other device and are shown in Settings and in the Allow sheet (MC-8).
public enum DeviceName {
    public static let maximumCharacters = 64

    /// The name to show, or nil when nothing printable is left (the UI then shows its own placeholder).
    /// Removes control characters and bidirectional overrides (which could make a name read as something else),
    /// folds runs of whitespace into one space, and truncates with "…" after `maximumCharacters` characters.
    public static func display(_ raw: String) -> String? {
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.properties.generalCategory == .control {
                pendingSpace = !scalars.isEmpty; continue
            }
            guard !isHidden(scalar) else { continue }
            if pendingSpace { scalars.append(" "); pendingSpace = false }
            scalars.append(scalar)
        }
        let name = String(scalars)
        guard !name.isEmpty else { return nil }
        guard name.count > maximumCharacters else { return name }
        return String(name.prefix(maximumCharacters - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Every invisible format character (general category Cf): bidirectional marks (including U+061C), embeddings,
    /// overrides and isolates, zero-width spaces, tags, soft hyphens. Zero-width joiners and non-joiners stay, because
    /// emoji sequences and some scripts need them.
    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .format && scalar.value != 0x200C && scalar.value != 0x200D
    }
}
