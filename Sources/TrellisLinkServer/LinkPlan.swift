import Foundation
import TrellisControl
import TrellisCore
import TrellisLink

/// One address the link listens on, and the path it serves.
public struct LinkBinding: Equatable, Hashable, Sendable {
    public var address: String
    public var path: DevicePath
    public var port: UInt16
    public init(address: String, path: DevicePath, port: UInt16) { self.address = address; self.path = path; self.port = port }

    var linkAddress: LinkAddress? { LinkAddress(host: address, port: port) }
}

/// What the link should do for the current settings, interfaces and Tailscale state (MC-7, MC-28). Pure, so every rule
/// is testable without sockets.
public struct LinkPlan: Equatable, Sendable {
    public enum Waiting: Equatable, Sendable {
        /// On, but there's no address for it yet (no network; Tailscale not installed, stopped or signed out).
        case noNetwork
        case tailscale(TailscaleBackend)
    }

    public var bindings: [LinkBinding]
    /// Why a path that is on has nothing to listen on.
    public var localWaiting: Waiting?
    public var tailscaleWaiting: Waiting?
    /// The MagicDNS name phones may dial (`ts`), when Tailscale is on and connected.
    public var tailscaleName: String?
    public var port: UInt16

    /// - Parameters:
    ///   - interfaces: this Mac's up, non-loopback addresses (`NetworkInterfaceAddress.current()`).
    ///   - tailscale: the last `tailscale status` read, nil when not read (Tailscale off in settings, or unknown yet).
    public init(settings: MobileLinkSettings, interfaces: [NetworkInterfaceAddress], tailscale: TailscaleStatus?) {
        port = settings.port
        var bindings: [LinkBinding] = []
        if settings.allowLocalNetwork {
            // Every local address except Tailscale's: those belong to the other switch only.
            let local = Self.unique(
                interfaces.map(\.address).filter { address in
                    guard let literal = IPAddressLiteral(address) else { return false }
                    return !literal.isTailnet && !literal.isLoopback
                })
            bindings += local.map { LinkBinding(address: $0, path: .local, port: settings.port) }
            localWaiting = local.isEmpty ? .noNetwork : nil
        }
        if settings.allowTailscale {
            let status = tailscale ?? TailscaleStatus(backend: .notInstalled)
            if status.backend == .connected {
                let addresses = Self.unique(status.addresses.filter { IPAddressLiteral($0)?.isTailnet == true })
                bindings += addresses.map { LinkBinding(address: $0, path: .tailscale, port: settings.port) }
                tailscaleName = status.dnsName
                tailscaleWaiting = addresses.isEmpty ? .noNetwork : nil
            } else {
                tailscaleWaiting = .tailscale(status.backend)
            }
        }
        self.bindings = bindings
    }

    /// A plan as given (tests listen on loopback, which the settings-driven plan never does).
    public init(bindings: [LinkBinding], port: UInt16, localWaiting: Waiting? = nil, tailscaleWaiting: Waiting? = nil, tailscaleName: String? = nil) {
        self.bindings = bindings; self.port = port; self.localWaiting = localWaiting; self.tailscaleWaiting = tailscaleWaiting
        self.tailscaleName = tailscaleName
    }

    private static func unique(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }
}

/// What each path is doing now, shown in Settings → Remote Access.
public enum LinkPathStatus: Equatable, Sendable {
    case off
    case listening([String])
    /// On, waiting for a network or for Tailscale ("Waiting for Tailscale…"); the listener comes up without user action.
    case waiting(LinkPlan.Waiting)
    /// The listener couldn't start (for example, the port is taken); Trellis keeps working.
    case failed(String)

    public var isListening: Bool { if case .listening = self { true } else { false } }
}

public struct LinkServerStatus: Equatable, Sendable {
    public var local: LinkPathStatus = .off
    public var tailscale: LinkPathStatus = .off
    /// The link key couldn't be read or made (MC-3); nothing listens.
    public var keyError: String?
    public init(local: LinkPathStatus = .off, tailscale: LinkPathStatus = .off, keyError: String? = nil) {
        self.local = local; self.tailscale = tailscale; self.keyError = keyError
    }
}
