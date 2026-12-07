import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import TrellisControl
import TrellisCore
import TrellisLink
import TrellisLinkServer

/// Settings → Remote Access, **Phones and tablets** (FR-MC01, FR-MC05, FR-MC06, FR-MC18): where phones may reach this
/// Mac, pairing, and paired devices. Sections only: `RemoteAccessSettingsView` puts them in its form. Changes apply at once.
struct PhoneAccessSections: View {
    @ObservedObject var model: AppWorkspaceModel
    @ObservedObject var devices: DevicesModel
    @State private var port = Int(MobileLinkSettings.defaultPort)
    @State private var confirmingPort = false
    @State private var revoking: AutomationGrant?
    @State private var editing: AutomationGrant?
    @State private var message: String?

    private var portValid: Bool { (1024...65_535).contains(port) }

    init(model: AppWorkspaceModel, devices: DevicesModel) {
        self.model = model; self.devices = devices
        _port = State(initialValue: Int(model.mobileLink.port))
    }

    var body: some View {
        connections
        pairedDevices
    }

    /// The sections' sheets and alerts, on one row: a macOS form builds every row up front, so the row lives as long as
    /// the pane and nothing is presented twice.
    private func presenting(_ row: some View) -> some View {
        row
            .onAppear { Task { await devices.refresh() } }
            .onChange(of: model.mobileLink) { _, value in port = Int(value.port) }
            .sheet(isPresented: pairingShown) { PairingSheet(model: model, devices: devices) }
            .sheet(item: $editing) { grant in DevicePermissionsSheet(devices: devices, grant: grant) { message = $0 } }
            .alert(L("Change the port?"), isPresented: $confirmingPort) {
                Button(L("Cancel"), role: .cancel) { port = Int(model.mobileLink.port) }
                Button(L("Change Port")) { apply(port: UInt16(port)) }
            } message: {
                Text(L("Paired phones away from home can't reach this Mac until they connect once on the same network, or pair again."))
            }
            .alert(L("Revoke this device?"), isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking) { grant in
                Button(L("Cancel"), role: .cancel) {}
                Button(L("Revoke"), role: .destructive) { Task { message = await devices.revoke(grant) } }
            } message: { grant in
                Text(L("“%@” is disconnected now and can't connect again until you pair it again.", grant.name))
            }
    }

    private var pairingShown: Binding<Bool> {
        Binding(get: { devices.pairing != .idle }, set: { if !$0 { devices.endPairing() } })
    }

    @discardableResult
    private func settings(_ change: (inout MobileLinkSettings) -> Void) -> Bool {
        var settings = model.mobileLink
        change(&settings)
        return model.applyMobileLink(settings)
    }

    private func apply(port: UInt16) {
        var settings = model.mobileLink
        settings.port = port
        model.applyMobileLink(settings)
    }

    // MARK: Connections

    private var connections: some View {
        Section {
            presenting(
                Toggle(isOn: Binding(get: { model.mobileLink.allowLocalNetwork }, set: { value in _ = settings { $0.allowLocalNetwork = value } })) {
                    SettingsLabel(
                        L("Allow on this network"),
                        help: L("Phones on the same Wi-Fi or Ethernet network find this Mac over Bonjour and connect directly. Only paired devices get in."))
                })
            statusRow(devices.status.local, tailscale: false)
            Toggle(isOn: Binding(get: { model.mobileLink.allowTailscale }, set: { value in _ = settings { $0.allowTailscale = value } })) {
                SettingsLabel(
                    L("Allow over Tailscale"),
                    help: L("Phones on your tailnet reach this Mac from anywhere, with no port forwarding. Being on the tailnet isn't enough: a device still needs to pair."))
            }
            statusRow(devices.status.tailscale, tailscale: true)
            LabeledContent {
                HStack {
                    TextField(L("Port"), value: $port, format: .number.grouping(.never))
                        .labelsHidden().multilineTextAlignment(.trailing).frame(maxWidth: 90)
                        .accessibilityLabel(L("Port"))
                    Button(L("Apply")) { confirmingPort = true }
                        .disabled(!portValid || port == Int(model.mobileLink.port))
                }
            } label: {
                SettingsLabel(
                    L("Port (1024–65535)"),
                    help: portValid ? L("The same port on every network. Keep it fixed so saved addresses keep working.") : L("Use a port from 1024 to 65535."),
                    helpColor: portValid ? nil : model.themeColor(.warning))
            }
            Toggle(isOn: Binding(get: { model.mobileLink.keepAwakeWhileAgentsWork }, set: { value in _ = settings { $0.keepAwakeWhileAgentsWork = value } })) {
                SettingsLabel(
                    L("Keep this Mac awake while agents run"),
                    help: L("While an agent is working, this Mac doesn't go to sleep when idle, so your phone can still reach it. Closing the lid still sleeps it."))
            }
            if let error = devices.status.keyError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(model.themeColor(.warning))
            }
        } header: {
            Text(L("Phones and tablets"))
        }
    }

    private func statusRow(_ status: LinkPathStatus, tailscale: Bool) -> some View {
        let symbol =
            switch status {
            case .off: "circle"
            case .listening: "checkmark.circle.fill"
            case .waiting: "ellipsis.circle"
            case .failed: "exclamationmark.triangle.fill"
            }
        return Label(DevicesModel.words(status, tailscale: tailscale), systemImage: symbol)
            .font(.callout)
            .foregroundStyle(model.themeColor(.mutedForeground))
            .accessibilityLabel((tailscale ? L("Tailscale") : L("This network")) + ": " + DevicesModel.words(status, tailscale: tailscale))
    }

    // MARK: Devices

    private var pairedDevices: some View {
        Section {
            Button(L("Pair iPhone or iPad…")) { devices.startPairing(settings: model.mobileLink) }
            if devices.devices.isEmpty {
                Text(L("No paired devices.")).foregroundStyle(model.themeColor(.mutedForeground))
            }
            ForEach(devices.devices) { grant in deviceRow(grant) }
            if let message { SettingsNote(text: message) }
        } header: {
            Text(L("Paired devices"))
        }
    }

    private func deviceRow(_ grant: AutomationGrant) -> some View {
        let active = grant.isActive(at: devices.now)
        let seen = grant.device.map { RelativeDateTimeFormatter().localizedString(for: $0.lastSeenAt, relativeTo: devices.now) } ?? ""
        let state: String =
            if active {
                L("Last seen %1$@ over %2$@", seen, DevicesModel.pathWords(grant.device?.lastPath))
            } else if grant.revocationReason == .unseen {
                L("Revoked: not seen for 90 days")
            } else if grant.revocationReason == .repaired {
                L("Replaced: this device paired again")
            } else {
                L("Revoked")
            }
        let scope: String =
            switch grant.spaceScope {
            case .all: L("All spaces")
            case .created: L("Spaces it created")
            case .spaces(let ids): L("%d spaces", ids.count)
            }
        return HStack(alignment: .top) {
            Image(systemName: grant.device?.platform == "iPad" ? "ipad" : "iphone").accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(grant.name).font(.body.weight(.medium))
                Text(state).font(.callout)
                Text(DevicesModel.permissionWords(grant) + " · " + scope).font(.caption).foregroundStyle(model.themeColor(.mutedForeground))
            }
            Spacer()
            if active {
                Button(L("Permissions…")) { editing = grant }
                Button(L("Revoke"), role: .destructive) { revoking = grant }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The pairing sheet: a path to turn on, the QR code with its expiry, then **Allow "<device name>" to connect?** (MC-8).
private struct PairingSheet: View {
    @ObservedObject var model: AppWorkspaceModel
    @ObservedObject var devices: DevicesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch devices.pairing {
            case .idle: EmptyView()
            case .needsPath: needsPath
            case .unavailable(let reason): finished(L("Can't show a pairing code"), reason)
            case .code(let code, let text): codeView(code, text: text)
            case .request(let request): AllowView(model: model, devices: devices, request: request)
            case .finished(let text): finished(L("Pair iPhone or iPad"), text)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private var needsPath: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Pairing needs a way to reach this Mac")).font(.title3.weight(.semibold))
            Text(L("Turn on Allow on this network to pair at home, or Allow over Tailscale to pair and connect from anywhere on your tailnet."))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Cancel"), role: .cancel) { devices.endPairing() }
                Spacer()
                Button(L("Allow over Tailscale")) { enable { $0.allowTailscale = true } }
                Button(L("Allow on This Network")) { enable { $0.allowLocalNetwork = true } }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func enable(_ change: (inout MobileLinkSettings) -> Void) {
        var settings = model.mobileLink
        change(&settings)
        Task { await devices.enable(settings) { model.applyMobileLink($0) } }
    }

    private func codeView(_ code: PairingCode, text: String) -> some View {
        VStack(alignment: .center, spacing: 12) {
            Text(L("Scan with Trellis on your iPhone or iPad")).font(.title3.weight(.semibold))
            Text(L("In Trellis Mobile, tap Add Mac and point the camera at this code."))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let image = Self.qrImage(text) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: 240, height: 240)
                    .accessibilityLabel(L("Pairing code"))
                    .accessibilityHint(L("Scan it with Trellis Mobile. It works once, for five minutes."))
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, Int(code.expiresAt.timeIntervalSince(context.date)))
                if left > 0 {
                    Text(L("Expires in %d:%02d. Works once.", left / 60, left % 60)).font(.callout.monospacedDigit())
                } else {
                    Text(L("This code expired.")).font(.callout)
                }
            }
            Text(pathsNote(code)).font(.caption).foregroundStyle(model.themeColor(.mutedForeground)).multilineTextAlignment(.center)
            HStack {
                Button(L("Show New Code")) { devices.startPairing(settings: model.mobileLink) }
                Spacer()
                Button(L("Done"), role: .cancel) { devices.endPairing() }.keyboardShortcut(.cancelAction)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func pathsNote(_ code: PairingCode) -> String {
        switch (!code.localAddresses.isEmpty, !code.tailscaleAddresses.isEmpty) {
        case (true, true): L("Works on this network and over Tailscale.")
        case (false, true): L("Works over Tailscale. Turn on Tailscale on the phone.")
        default: L("Works on this network. Join the same Wi-Fi on the phone.")
        }
    }

    private func finished(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            Text(text).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("Done")) { devices.endPairing() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// **Allow "<device name>" to connect?** with each permission, its default, and the spaces it can see (MC-8). Nothing is
/// granted until **Allow**.
private struct AllowView: View {
    @ObservedObject var model: AppWorkspaceModel
    @ObservedObject var devices: DevicesModel
    let request: PairingRequest
    @State private var permissions = DevicePermissions.defaults
    @State private var notifications = true
    @State private var allSpaces = true
    @State private var chosen: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Allow “%@” to connect?", request.deviceName)).font(.title3.weight(.semibold)).lineLimit(2).truncationMode(.tail)
            Text(L("%1$@ · key %2$@", request.platform, request.keyHash)).font(.caption).foregroundStyle(model.themeColor(.mutedForeground))
            Form {
                Section(L("This device may")) {
                    Toggle(L("View workspace"), isOn: .constant(true)).disabled(true)
                        .help(L("Always on: spaces, tabs, panes, and session and agent state."))
                    toggle(L("View output"), .viewOutput, L("Open tabs and panes as live terminals."))
                    toggle(L("Answer agents"), .answerAgents, L("Approve, Reject and Reply to an agent that needs you, and nothing else."))
                    toggle(L("Type into sessions"), .typeIntoSessions, L("Use the key bar, the keyboard and the composer in any session."))
                    toggle(L("Start and restart"), .startAndRestart, L("Start stopped sessions, and restart or resume agents."))
                    toggle(L("Close"), .close, L("Close panes, with the usual confirmation for running ones."))
                    Toggle(L("Notifications"), isOn: $notifications).help(L("Arrives in a later update. Shows only what View workspace shows."))
                }
                Section(L("Spaces")) {
                    Picker(L("Spaces"), selection: $allSpaces) {
                        Text(L("All spaces")).tag(true)
                        Text(L("Only these spaces")).tag(false)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    if !allSpaces {
                        ForEach(model.snapshot.spaces) { space in
                            Toggle(space.name, isOn: Binding(get: { chosen.contains(space.id) }, set: { if $0 { chosen.insert(space.id) } else { chosen.remove(space.id) } }))
                        }
                    }
                }
            }
            .formStyle(.grouped).frame(height: 380)
            HStack {
                Button(L("Cancel"), role: .cancel) { devices.decline(request) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Allow")) { devices.allow(request, permissions: permissions, spaces: allSpaces ? .all : .spaces(chosen), notifications: notifications) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!allSpaces && chosen.isEmpty)
            }
        }
    }

    private func toggle(_ title: String, _ permission: DevicePermissions, _ help: String) -> some View {
        Toggle(title, isOn: Binding(get: { permissions.contains(permission) }, set: { if $0 { permissions.insert(permission) } else { permissions.remove(permission) } }))
            .help(help)
            .accessibilityHint(help)
    }
}

/// Edits a paired device's permissions; widening asks first (MC-10).
private struct DevicePermissionsSheet: View {
    @ObservedObject var devices: DevicesModel
    let grant: AutomationGrant
    let report: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var permissions: DevicePermissions = []
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Permissions for “%@”", grant.name)).font(.title3.weight(.semibold))
            Form {
                Toggle(L("View workspace"), isOn: .constant(true)).disabled(true)
                toggle(L("View output"), .viewOutput)
                toggle(L("Answer agents"), .answerAgents)
                toggle(L("Type into sessions"), .typeIntoSessions)
                toggle(L("Start and restart"), .startAndRestart)
                toggle(L("Close"), .close)
            }
            .formStyle(.grouped)
            Text(L("Changes apply to the device's open connection at once, without pairing again.")).font(.caption)
            HStack {
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Save")) { save(confirmed: false) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 420)
        .onAppear { permissions = DevicePermissions(capabilities: grant.capabilitiesV2) }
        .alert(L("Allow more?"), isPresented: $confirming) {
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Allow")) { save(confirmed: true) }
        } message: {
            Text(L("“%@” will be able to do more as soon as you save.", grant.name))
        }
    }

    private func toggle(_ title: String, _ permission: DevicePermissions) -> some View {
        Toggle(title, isOn: Binding(get: { permissions.contains(permission) }, set: { if $0 { permissions.insert(permission) } else { permissions.remove(permission) } }))
    }

    private func save(confirmed: Bool) {
        Task {
            switch await devices.setPermissions(grant, permissions, confirmed: confirmed) {
            case .saved: report(nil); dismiss()
            case .needsConfirmation: confirming = true
            case .failed: report(L("The permissions couldn't be saved.")); dismiss()
            }
        }
    }
}
