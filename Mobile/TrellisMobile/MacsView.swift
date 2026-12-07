import SwiftUI
import TrellisLink

/// The first screen: paired Macs (docs/features/mobile-connect.md, "What the app shows"), each with whether it's reachable
/// and over which path, in words. Opening one shows its spaces (MC-11). The first release pairs one Mac; the list leaves
/// room for more (MC-26). `RootView` holds the navigation.
struct MacsView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    /// The Mac just paired, opened once the Add Mac sheet is gone (MC-9: no further scan).
    @State private var paired: String?
    @State private var removing: AppModel.Entry?
    @State private var failure: String?

    var body: some View {
        Group {
            Group {
                if model.entries.isEmpty && model.keychainProblem == nil && !model.localNetworkDenied {
                    ContentUnavailableView {
                        Label("No Macs", systemImage: "laptopcomputer")
                    } description: {
                        Text("Pair this device with Trellis on your Mac to follow your spaces and agents here.")
                    } actions: {
                        Button("Add Mac") { adding = true }.buttonStyle(.borderedProminent)
                        tryDemo
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Macs")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        adding = true
                    } label: {
                        Label("Add Mac", systemImage: "plus")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("Link protocol \(LinkProtocol.version)")
                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 8)
                    .accessibilityLabel("Trellis link protocol version \(LinkProtocol.version)")
            }
        }
        .sheet(
            isPresented: $adding,
            onDismiss: {
                if let paired { model.path = [.mac(paired)] }
                paired = nil
            }
        ) {
            AddMacView { id in
                paired = id
                adding = false
            }
        }
        .removeConfirmation(for: $removing, isLast: model.paired.count == 1) { entry in failure = model.remove(entry.id) }
        .alert("Couldn't remove the Mac", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var tryDemo: some View {
        Button("Try the Demo") { model.path = [.mac(model.startDemo())] }
            .accessibilityHint("Opens sample spaces and agents on this device, without a Mac.")
    }

    /// The demo ends at once; a paired Mac asks first.
    private func remove(_ entry: AppModel.Entry) {
        if entry.demo { _ = model.remove(entry.id) } else { removing = entry }
    }

    private var list: some View {
        List {
            if let problem = model.keychainProblem {
                Section { Label(problem, systemImage: "exclamationmark.triangle") }
            }
            if model.localNetworkDenied { Section { LocalNetworkNotice() } }
            // A Keychain problem or a refused local network shows this list instead of the empty state: the demo stays reachable.
            if model.entries.isEmpty { Section { tryDemo } }
            Section {
                ForEach(model.entries) { entry in
                    NavigationLink(value: Route.mac(entry.id)) { MacRow(entry: entry) }
                        .swipeActions { Button(entry.demo ? "End Demo" : "Remove", role: .destructive) { remove(entry) } }
                        .contextMenu { Button(entry.demo ? "End Demo" : "Remove", systemImage: "trash", role: .destructive) { remove(entry) } }
                        .accessibilityAction(named: entry.demo ? "End Demo" : "Remove") { remove(entry) }
                }
            }
            if !model.entries.isEmpty {
                @Bindable var gate = model.gate
                Section {
                    Toggle("Require Face ID to send", isOn: $gate.required)
                } footer: {
                    Text("Asks before the first answer, key or message sent each time Trellis comes back to the front.")
                }
            }
        }
    }
}

struct MacRow: View {
    let entry: AppModel.Entry

    var body: some View {
        if entry.demo { demo } else { paired }
    }

    private var demo: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles").font(.title3).frame(width: 28).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(LinkWords.name(entry.mac)).font(.headline)
                Text("Demo").font(.subheadline)
                Text("Sample spaces on this device. Nothing connects to a Mac.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var paired: some View {
        HStack(spacing: 12) {
            Image(systemName: LinkWords.symbol(entry.state))
                .font(.title3).frame(width: 28).foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(LinkWords.name(entry.mac)).font(.headline)
                Text(LinkWords.state(entry.state)).font(.subheadline)
                if let detail = LinkWords.detail(entry.state, mac: entry.mac, onLocalNetwork: entry.onLocalNetwork) {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// MC-7: a refused local network permission is said, with where to turn it on.
struct LocalNetworkNotice: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Local network access is off", systemImage: "wifi.exclamationmark").font(.headline)
            Text("Trellis can't find or reach your Mac on this network. Turn it on in Settings → Privacy & Security → Local Network → Trellis.")
                .font(.subheadline)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// **Remove** asks first and says what is deleted (MC-10).
    func removeConfirmation(for entry: Binding<AppModel.Entry?>, isLast: Bool, remove: @escaping (AppModel.Entry) -> Void) -> some View {
        confirmationDialog(
            entry.wrappedValue.map { "Remove \(LinkWords.name($0.mac))?" } ?? "Remove Mac?",
            isPresented: Binding(get: { entry.wrappedValue != nil }, set: { if !$0 { entry.wrappedValue = nil } }),
            titleVisibility: .visible, presenting: entry.wrappedValue
        ) { target in
            Button("Remove", role: .destructive) { remove(target) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(
                isLast
                    ? "This deletes the Mac's record and this device's link key. To use the Mac again, pair it again. The Mac lists this device until you revoke it in Settings → Remote Access."
                    : "This deletes the Mac's record on this device. To use the Mac again, pair it again. The Mac lists this device until you revoke it in Settings → Remote Access.")
        }
    }
}

#Preview {
    let keychain = MemoryLinkKeychain()
    let mac = SavedMac(
        publicKey: Data(repeating: 7, count: 32), name: "Studio Mac", localAddresses: [LinkAddress("192.168.1.20:47821")!], tailscaleAddresses: [],
        pairedAt: Date(), lastSeenAt: Date().addingTimeInterval(-3_600))
    try? SavedMacStore(keychain: keychain).save(mac)
    _ = try? LinkIdentityStore(keychain: keychain).loadOrCreate(hasPairedPeers: false)
    return MacsView().environment(AppModel(keychain: keychain, monitorNetwork: false))
}
