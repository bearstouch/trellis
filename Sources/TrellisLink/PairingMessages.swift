import Foundation

/// The link protocol's version, sent in the pairing hello and checked by both sides.
public enum LinkProtocol {
    public static let version = 1
    /// The Bonjour service the Mac advertises with **Allow on this network** on (FR-MC06).
    public static let bonjourService = "_trellis-link._tcp"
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
