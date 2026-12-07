import Foundation
import TrellisControl
import TrellisCore
import TrellisLink
import TrellisLinkServer

/// Settings → Remote Access (FR-MC01, FR-MC05, FR-MC06, FR-MC18): the link's status, pairing, and the paired devices. The
/// listeners themselves belong to the app's `LinkCoordinator`; this model shows and drives them.
@MainActor
public final class DevicesModel: ObservableObject {
    public enum Pairing: Equatable {
        case idle
        /// A code on show, and the text the QR code holds.
        case code(PairingCode, text: String)
        /// No code could be made; the sentence says why.
        case unavailable(String)
        /// Neither switch is on: the sheet offers to turn one on (MC-8).
        case needsPath
        /// A device is asking: **Allow "<device name>" to connect?**
        case request(PairingRequest)
        case finished(String)
    }

    @Published public private(set) var status = LinkServerStatus()
    /// What the listeners are doing now, from the app's coordinator.
    public func update(status: LinkServerStatus) { if self.status != status { self.status = status } }
    @Published public private(set) var devices: [AutomationGrant] = []
    @Published public var pairing: Pairing = .idle
    @Published public private(set) var now = Date()
    private let server: LinkServer
    private let store: GrantStore
    /// Applies settings and waits until the listeners follow (the app's coordinator), so a code made next has addresses.
    private let settle: (MobileLinkSettings) async -> Void

    public init(server: LinkServer, store: GrantStore, settle: @escaping (MobileLinkSettings) async -> Void) {
        self.server = server; self.store = store; self.settle = settle
        server.onPairing(
            request: { [weak self] request in Task { @MainActor in self?.pairing = .request(request) } },
            ended: { [weak self] id, end in Task { @MainActor in await self?.ended(id, end) } })
    }

    public func refresh() async {
        devices = await store.grants.filter(\.isDevice).sorted { ($0.revokedAt == nil ? 0 : 1, $1.createdAt) < ($1.revokedAt == nil ? 0 : 1, $0.createdAt) }
        now = await store.currentDate()
    }

    // MARK: Pairing (MC-8)

    /// Shows a new five-minute code, or says why there can't be one.
    public func startPairing(settings: MobileLinkSettings) {
        guard settings.anyPathAllowed else { pairing = .needsPath; return }
        switch server.startPairing() {
        case .success(let code):
            guard let text = try? code.uri() else { pairing = .unavailable(L("The pairing code couldn't be made. Try again.")); return }
            pairing = .code(code, text: text)
        case .failure(.noPathAllowed): pairing = .needsPath
        case .failure(.tailscaleNotRunning(let backend)): pairing = .unavailable(Self.tailscaleWords(backend))
        case .failure(.notListening): pairing = .unavailable(L("Trellis isn't reachable on any network yet. Check the status above, then try again."))
        }
    }

    /// Turns a path on from the pairing sheet, then shows a code.
    public func enable(_ settings: MobileLinkSettings, apply: (MobileLinkSettings) -> Bool) async {
        guard apply(settings) else { return }
        await settle(settings)
        startPairing(settings: settings)
    }

    /// The sheet closed: the code is retired and a waiting request is declined.
    public func endPairing() {
        server.cancelPairing()
        pairing = .idle
    }

    public func allow(_ request: PairingRequest, permissions: DevicePermissions, spaces: SpaceScope, notifications: Bool) {
        server.decide(request.id, .allow(permissions: permissions, spaces: spaces, notifications: notifications))
    }

    public func decline(_ request: PairingRequest) { server.decide(request.id, .decline) }

    private func ended(_ id: UUID, _ end: PairingEnd) async {
        guard case .request(let request) = pairing, request.id == id else { await refresh(); return }
        // The code was used: it's retired either way.
        server.cancelPairing()
        switch end {
        case .approved: pairing = .finished(L("“%@” is paired. It can connect now.", request.deviceName))
        case .declined: pairing = .finished(L("Pairing was declined. Nothing was granted."))
        case .abandoned: pairing = .finished(L("The device cancelled pairing. Nothing was granted."))
        case .failed: pairing = .finished(L("The device couldn't be saved, so nothing was granted. Try pairing again."))
        }
        await refresh()
    }

    // MARK: Devices (MC-10)

    /// Revokes at once; the app's revocation observer closes the device's connections.
    public func revoke(_ grant: AutomationGrant) async -> String? {
        defer { Task { await refresh() } }
        do {
            try await store.revoke(grant.id)
            return nil
        } catch {
            return L("The device was cut off, but the change couldn't be saved. It stays revoked until Trellis quits.")
        }
    }

    /// Changes a device's permissions; the open connection signs in again and gets the new limits (MC-10).
    public func setPermissions(_ grant: AutomationGrant, _ permissions: DevicePermissions, confirmed: Bool) async -> GrantListModel.EditOutcome {
        defer { Task { await refresh() } }
        var settings = grant.settings
        settings.capabilities = permissions.capabilities
        do {
            try await store.update(grant.id, to: settings, expectedRevision: grant.revision, confirmedWidening: confirmed)
            return .saved
        } catch .confirmationRequired {
            return .needsConfirmation
        } catch {
            return .failed(error, applied: false)
        }
    }

    // MARK: Words

    static func tailscaleWords(_ backend: TailscaleBackend) -> String {
        switch backend {
        case .notInstalled: L("Tailscale isn't installed. Install it, or turn on Allow on this network.")
        case .stopped: L("Tailscale isn't running. Open Tailscale and connect.")
        case .needsLogin: L("Tailscale needs you to sign in.")
        case .connected: L("Waiting for Tailscale…")
        }
    }

    /// One path's status in words (never color alone).
    public static func words(_ status: LinkPathStatus, tailscale: Bool) -> String {
        switch status {
        case .off: L("Off")
        case .listening(let addresses): L("Listening on %@", addresses.joined(separator: ", "))
        case .waiting(.noNetwork): tailscale ? L("Waiting for Tailscale…") : L("Waiting for a network…")
        case .waiting(.tailscale(let backend)): L("Waiting for Tailscale…") + " " + tailscaleWords(backend)
        case .failed(let reason): L("Not listening: %@", reason)
        }
    }

    public static func pathWords(_ path: DevicePath?) -> String {
        switch path {
        case .local?: L("Local")
        case .tailscale?: L("Tailscale")
        case .relay?: L("Relay")
        case nil: L("Never connected")
        }
    }

    public static func permissionWords(_ grant: AutomationGrant) -> String {
        let permissions = DevicePermissions(capabilities: grant.capabilitiesV2)
        var names = [L("View workspace")]
        if permissions.contains(.viewOutput) { names.append(L("View output")) }
        if permissions.contains(.answerAgents) { names.append(L("Answer agents")) }
        if permissions.contains(.typeIntoSessions) { names.append(L("Type into sessions")) }
        if permissions.contains(.startAndRestart) { names.append(L("Start and restart")) }
        if permissions.contains(.close) { names.append(L("Close")) }
        return names.joined(separator: ", ")
    }
}
