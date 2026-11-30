import Foundation

/// The QR code a Mac shows to pair a phone (FR-MC01): `trellis-pair:v1?k=…&s=…&lan=…&ts=…&relay=…&rid=…&exp=…`.
/// Keys and secrets are base64url without padding. `lan` (local addresses, with **Allow on this network**) and `ts` (the
/// MagicDNS name and Tailscale addresses, with **Allow over Tailscale**) are comma-separated lists of `host:port` (IPv6 in
/// brackets); either may be absent, but a code holds at least one address. A `ts` entry is a DNS name or an address in
/// Tailscale's ranges. `relay` and `rid` appear together or not at all. Unknown parameters are ignored so a newer Mac can add fields;
/// a repeated parameter is refused. The Mac stays the authority on expiry and single use: the phone's check only
/// spares a connection that would fail.
public struct PairingCode: Equatable, Sendable {
    public static let scheme = "trellis-pair"
    public static let version = "v1"
    public static let keyLength = 32
    public static let secretLength = 32
    /// A QR code at error-correction level M holds about 2,300 bytes; staying under keeps it scannable.
    public static let maximumLength = 2_048
    public static let maximumAddresses = 8
    public static let maximumRoutingIDBytes = 64
    public static let maximumRelayURLLength = 512
    /// The end of year 9999. A later `exp` (up to `Int64.max` parses) would trap converting back to `Int64` in `uri()`.
    public static let maximumExpiry: TimeInterval = 253_402_300_799

    public struct Relay: Equatable, Sendable {
        public var url: URL
        public var routingID: Data
        public init(url: URL, routingID: Data) { self.url = url; self.routingID = routingID }
    }

    /// The Mac's static Curve25519 key, pinned by the phone for every later connection.
    public var macPublicKey: Data
    /// The one-time pairing secret (the `Noise_XXpsk3` pre-shared key).
    public var secret: Data
    public var localAddresses: [LinkAddress]
    /// The Mac's MagicDNS name and Tailscale addresses (MC-28).
    public var tailscaleAddresses: [LinkAddress]
    public var relay: Relay?
    /// Whole seconds since 1970.
    public var expiresAt: Date

    public init(macPublicKey: Data, secret: Data, localAddresses: [LinkAddress], tailscaleAddresses: [LinkAddress] = [], relay: Relay? = nil, expiresAt: Date) {
        self.macPublicKey = macPublicKey; self.secret = secret; self.localAddresses = localAddresses; self.tailscaleAddresses = tailscaleAddresses
        self.relay = relay
        self.expiresAt = Date(timeIntervalSince1970: expiresAt.timeIntervalSince1970.rounded(.down))
    }

    /// The text to put in the QR code. Throws when the code couldn't be read back by `parse`.
    public func uri() throws(PairingCodeError) -> String {
        try Self.validate(self)
        var items = [("k", Base64URL.encode(macPublicKey)), ("s", Base64URL.encode(secret))]
        if !localAddresses.isEmpty { items.append(("lan", localAddresses.map(\.description).joined(separator: ","))) }
        if !tailscaleAddresses.isEmpty { items.append(("ts", tailscaleAddresses.map(\.description).joined(separator: ","))) }
        if let relay { items += [("relay", relay.url.absoluteString), ("rid", Base64URL.encode(relay.routingID))] }
        items.append(("exp", String(Int64(expiresAt.timeIntervalSince1970))))
        let text = "\(Self.scheme):\(Self.version)?" + items.map { "\($0.0)=\(Self.percentEncode($0.1))" }.joined(separator: "&")
        guard text.utf8.count <= Self.maximumLength else { throw .tooLong }
        return text
    }

    /// Reads a scanned code. `now` is injected so expiry is testable.
    public static func parse(_ scanned: String, now: Date) throws(PairingCodeError) -> PairingCode {
        let text = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= maximumLength else { throw .tooLong }
        let prefix = scheme + ":"
        guard text.count > prefix.count, text.prefix(prefix.count).lowercased() == prefix else { throw .notTrellisCode }
        let rest = text.dropFirst(prefix.count)
        let question = rest.firstIndex(of: "?")
        let version = String(rest[..<(question ?? rest.endIndex)])
        guard version == Self.version else { throw .unsupportedVersion(String(version.prefix(16))) }
        guard let question else { throw .missing("k") }

        var fields: [String: String] = [:]
        for pair in rest[rest.index(after: question)...].split(separator: "&", omittingEmptySubsequences: true) {
            guard let equals = pair.firstIndex(of: "=") else { throw .invalid(String(pair.prefix(16))) }
            let name = String(pair[..<equals])
            guard let value = String(pair[pair.index(after: equals)...]).removingPercentEncoding else { throw .invalid(name) }
            guard fields[name] == nil else { throw .duplicate(name) }
            fields[name] = value
        }
        func required(_ name: String) throws(PairingCodeError) -> String {
            guard let value = fields[name], !value.isEmpty else { throw .missing(name) }
            return value
        }
        func key(_ name: String, length: Int) throws(PairingCodeError) -> Data {
            guard let data = Base64URL.decode(try required(name)), data.count == length else { throw .invalid(name) }
            return data
        }

        let macKey = try key("k", length: keyLength), secret = try key("s", length: secretLength)
        func addresses(_ name: String) throws(PairingCodeError) -> [LinkAddress] {
            guard let list = fields[name] else { return [] }
            var addresses: [LinkAddress] = []
            for entry in list.split(separator: ",", omittingEmptySubsequences: false) {
                guard let address = LinkAddress(String(entry)) else { throw .invalid(name) }
                addresses.append(address)
            }
            return addresses
        }
        let local = try addresses("lan"), tailscale = try addresses("ts")
        guard let seconds = Int64(try required("exp")), seconds > 0 else { throw .invalid("exp") }

        var relay: Relay?
        switch (fields["relay"], fields["rid"]) {
        case (nil, nil): relay = nil
        case (let text?, let rid?):
            guard let url = URL(string: text) else { throw .invalid("relay") }
            guard let id = Base64URL.decode(rid) else { throw .invalid("rid") }
            relay = Relay(url: url, routingID: id)
        case (nil, _): throw .missing("relay")
        case (_, nil): throw .missing("rid")
        }

        let code = PairingCode(
            macPublicKey: macKey, secret: secret, localAddresses: local, tailscaleAddresses: tailscale, relay: relay,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(seconds)))
        try validate(code)
        guard now < code.expiresAt else { throw .expired }
        return code
    }

    private static func validate(_ code: PairingCode) throws(PairingCodeError) {
        guard code.macPublicKey.count == keyLength else { throw .invalid("k") }
        guard code.secret.count == secretLength else { throw .invalid("s") }
        guard !code.localAddresses.isEmpty || !code.tailscaleAddresses.isEmpty else { throw .noAddress }
        guard code.localAddresses.count <= maximumAddresses else { throw .invalid("lan") }
        guard code.localAddresses.count + code.tailscaleAddresses.count <= maximumAddresses else { throw .invalid("ts") }
        guard code.tailscaleAddresses.allSatisfy(\.isTailscaleHost) else { throw .invalid("ts") }
        guard code.expiresAt.timeIntervalSince1970 >= 1, code.expiresAt.timeIntervalSince1970 <= maximumExpiry else { throw .invalid("exp") }
        if let relay = code.relay {
            let url = relay.url
            guard url.scheme?.lowercased() == "wss", let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
                url.absoluteString.utf8.count <= maximumRelayURLLength
            else { throw .invalid("relay") }
            guard !relay.routingID.isEmpty, relay.routingID.count <= maximumRoutingIDBytes else { throw .invalid("rid") }
        }
    }

    /// Unreserved characters plus the separators a value legitimately holds; `&`, `=`, `?`, `#`, `%` and spaces are escaped.
    private static let valueCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/[],")
    private static func percentEncode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: valueCharacters) ?? value }
}

/// Why a scanned code can't be used. The phone turns these into words (MC-9); `field` names the parameter.
public enum PairingCodeError: Error, Equatable, Sendable {
    /// Not a `trellis-pair:` code at all.
    case notTrellisCode
    /// A Trellis code of a version this app doesn't read (update the app).
    case unsupportedVersion(String)
    case tooLong
    case missing(String)
    case invalid(String)
    case duplicate(String)
    /// Neither `lan` nor `ts` holds an address.
    case noAddress
    case expired
}

/// A `host:port` the phone can dial on the local network. IPv6 hosts are written in brackets.
public struct LinkAddress: Equatable, Hashable, Sendable, CustomStringConvertible {
    public static let maximumHostLength = 253
    public var host: String
    public var port: UInt16

    public init?(host: String, port: UInt16) {
        guard port > 0, Self.isValidHost(host) else { return nil }
        self.host = host; self.port = port
    }

    /// Parses `host:port` or `[v6]:port`.
    public init?(_ text: String) {
        let host: Substring, portText: Substring
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]"), text[text.index(after: close)...].hasPrefix(":") else { return nil }
            host = text[text.index(after: text.startIndex)..<close]
            guard host.contains(":") else { return nil }
            portText = text[text.index(close, offsetBy: 2)...]
        } else {
            guard let colon = text.lastIndex(of: ":") else { return nil }
            host = text[..<colon]
            guard !host.contains(":") else { return nil }
            portText = text[text.index(after: colon)...]
        }
        guard !portText.isEmpty, portText.allSatisfy(\.isASCII), portText.allSatisfy(\.isNumber), let port = UInt16(portText) else { return nil }
        self.init(host: String(host), port: port)
    }

    public var description: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    /// The host is an IPv4 or IPv6 literal rather than a name.
    public var isIPLiteral: Bool { LinkIPAddress(host) != nil }

    /// A host the `ts` list may hold: a DNS name (MagicDNS), or an address in Tailscale's ranges (`100.64.0.0/10`,
    /// `fd7a:115c:a1e0::/48`). A literal anywhere else (a LAN address in `ts`) is refused.
    public var isTailscaleHost: Bool {
        if let ip = LinkIPAddress(host) { return ip.isTailnet }
        // A name has a letter in its last label (numeric-looking hosts that aren't valid literals are malformed).
        guard !host.contains(":"), !host.contains("%"), let last = host.split(separator: ".").last else { return false }
        return last.contains { $0.isLetter }
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= maximumHostLength else { return false }
        // Names, IPv4, and IPv6 with an optional zone (`fe80::1%en0`).
        return host.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-.:%_".unicodeScalars.contains($0)) }
    }
}

/// Base64url without padding (RFC 4648 §5), as used in pairing codes.
public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Nil for anything that isn't canonical unpadded base64url.
    public static func decode(_ text: String) -> Data? {
        guard !text.isEmpty, text.utf8.allSatisfy({ isAlphabet($0) }), text.utf8.count % 4 != 1 else { return nil }
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: standard), encode(data) == text else { return nil }
        return data
    }

    private static func isAlphabet(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2D || byte == 0x5F
    }
}

/// A parsed IPv4 or IPv6 literal (no zone), for the link's address checks on both platforms.
public enum LinkIPAddress: Equatable, Hashable, Sendable {
    case v4([UInt8])
    case v6([UInt8])

    public init?(_ text: String) {
        guard !text.isEmpty, text.utf8.count <= 45, !text.contains("%") else { return nil }
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            self = .v4(withUnsafeBytes(of: &v4) { Array($0) })
        } else if inet_pton(AF_INET6, text, &v6) == 1 {
            self = .v6(withUnsafeBytes(of: &v6) { Array($0) })
        } else {
            return nil
        }
    }

    /// Tailscale's ranges: `100.64.0.0/10` and `fd7a:115c:a1e0::/48`.
    public var isTailnet: Bool {
        switch self {
        case .v4(let b): b[0] == 100 && b[1] & 0xC0 == 64
        case .v6(let b): Array(b.prefix(6)) == [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0]
        }
    }

    public var isLoopback: Bool {
        switch self {
        case .v4(let b): b[0] == 127
        case .v6(let b): b == [UInt8](repeating: 0, count: 15) + [1]
        }
    }
}
