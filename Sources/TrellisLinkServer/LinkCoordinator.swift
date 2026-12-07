import Foundation
import TrellisCore

/// Keeps the link's listeners on the right addresses (MC-7, MC-28): it re-reads the Mac's interfaces, and Tailscale's
/// status while **Allow over Tailscale** is on, every `interval`, and moves the listeners when the plan changes. So
/// Tailscale starting, stopping or changing address, or Wi-Fi joining, needs no user action. Nothing is read while both
/// switches are off.
public actor LinkCoordinator {
    private let server: LinkServer
    private let interfaces: @Sendable () -> [NetworkInterfaceAddress]
    private let tailscale: @Sendable () async -> TailscaleStatus?
    private let interval: TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let report: @Sendable (LinkServerStatus) -> Void
    private let hasPairedDevices: @Sendable () async -> Bool
    private var settings = MobileLinkSettings()
    private var applied: LinkPlan?
    private var lastStatus = LinkServerStatus()
    private var loop: Task<Void, Never>?

    public init(
        server: LinkServer, interfaces: @escaping @Sendable () -> [NetworkInterfaceAddress] = NetworkInterfaceAddress.current,
        tailscale: @escaping @Sendable () async -> TailscaleStatus?, hasPairedDevices: @escaping @Sendable () async -> Bool = { false }, interval: TimeInterval = 5,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        report: @escaping @Sendable (LinkServerStatus) -> Void
    ) {
        self.server = server; self.interfaces = interfaces; self.tailscale = tailscale; self.hasPairedDevices = hasPairedDevices; self.interval = interval
        self.sleep = sleep; self.report = report
    }

    /// New settings from Settings → Remote Access (or the restored workspace): applied at once.
    public func apply(_ settings: MobileLinkSettings) async {
        self.settings = settings
        await refresh(force: true)
        loop?.cancel()
        loop = nil
        guard settings.anyPathAllowed else { return }
        loop = Task { [interval, sleep] in
            while !Task.isCancelled {
                try? await sleep(interval)
                guard !Task.isCancelled else { return }
                await self.refresh(force: false)
            }
        }
    }

    /// Reads the network now and moves the listeners if anything changed, or retries a listener that failed.
    public func refresh(force: Bool = false) async {
        let status = settings.allowTailscale ? await tailscale() : nil
        let plan = LinkPlan(settings: settings, interfaces: settings.allowLocalNetwork ? interfaces() : [], tailscale: status)
        let failed = [lastStatus.local, lastStatus.tailscale].contains { if case .failed = $0 { true } else { false } }
        guard force || plan != applied || failed else { return }
        applied = plan
        let paired = server.publicKey == nil && !plan.bindings.isEmpty ? await hasPairedDevices() : false
        lastStatus = server.apply(plan, hasPairedDevices: paired)
        report(lastStatus)
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        server.stop()
    }
}
