import Foundation

/// Settings → Remote Access (FR-MC06, FR-MC18): which networks a phone may reach this Mac on, and the one fixed port. Both
/// switches are off by default; until one is on Trellis opens no listener and advertises nothing.
public struct MobileLinkSettings: Codable, Equatable, Sendable {
    /// The link's default port (`LinkProtocol.defaultPort`, kept here so Core needn't import the link library).
    public static let defaultPort: UInt16 = 47_821
    public static let portRange: ClosedRange<UInt16> = 1024...65_535

    /// **Allow on this network**: listen on local interfaces and advertise over Bonjour.
    public var allowLocalNetwork = false
    /// **Allow over Tailscale**: listen on this Mac's Tailscale addresses.
    public var allowTailscale = false
    /// The same port on every allowed interface, kept across restarts so saved addresses keep working.
    public var port = Self.defaultPort
    /// **Keep this Mac awake while agents run** (FR-MC15, MC-24): hold a system activity while an agent pane is working.
    public var keepAwakeWhileAgentsWork = false

    public init(allowLocalNetwork: Bool = false, allowTailscale: Bool = false, port: UInt16 = Self.defaultPort, keepAwakeWhileAgentsWork: Bool = false) {
        self.allowLocalNetwork = allowLocalNetwork; self.allowTailscale = allowTailscale; self.port = port; self.keepAwakeWhileAgentsWork = keepAwakeWhileAgentsWork
    }

    private enum CodingKeys: String, CodingKey { case allowLocalNetwork, allowTailscale, port, keepAwakeWhileAgentsWork }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allowLocalNetwork = try c.decodeIfPresent(Bool.self, forKey: .allowLocalNetwork) ?? false
        allowTailscale = try c.decodeIfPresent(Bool.self, forKey: .allowTailscale) ?? false
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? Self.defaultPort
        keepAwakeWhileAgentsWork = try c.decodeIfPresent(Bool.self, forKey: .keepAwakeWhileAgentsWork) ?? false
    }

    /// Whether `other` needs the listeners moved: the switches or the port, not keeping the Mac awake.
    public func movesListeners(from other: Self) -> Bool {
        allowLocalNetwork != other.allowLocalNetwork || allowTailscale != other.allowTailscale || port != other.port
    }

    public var isValid: Bool { Self.portRange.contains(port) }
    /// Whether any path is on: pairing needs one (MC-8).
    public var anyPathAllowed: Bool { allowLocalNetwork || allowTailscale }
}
