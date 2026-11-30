import SwiftUI
import TrellisLink

/// One paired Mac: its connection in words, and **Remove** (MC-10). Its spaces arrive with MC-11.
struct MacDetailView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var removing: AppModel.Entry?
    @State private var failure: String?

    var body: some View {
        Group {
            if let entry = model.entry(id) {
                details(entry)
            } else {
                ContentUnavailableView("Mac removed", systemImage: "laptopcomputer.slash", description: Text("This Mac is no longer saved on this device."))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .removeConfirmation(for: $removing, isLast: model.entries.count == 1) { entry in
            failure = model.remove(entry.id)
            if failure == nil { dismiss() }
        }
        .alert("Couldn't remove the Mac", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func details(_ entry: AppModel.Entry) -> some View {
        List {
            Section {
                MacRow(entry: entry)
            }
            if model.localNetworkDenied { Section { LocalNetworkNotice() } }
            Section("Connection") {
                LabeledContent("Last path", value: entry.mac.lastPath.map(LinkWords.path) ?? "None yet")
                LabeledContent("Local addresses", value: "\(entry.mac.localAddresses.count)")
                LabeledContent("Tailscale addresses", value: "\(entry.mac.tailscaleAddresses.count)")
                LabeledContent("Last seen", value: entry.mac.lastSeenAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Not since pairing")
                LabeledContent("Paired", value: entry.mac.pairedAt.formatted(date: .abbreviated, time: .shortened))
            }
            Section("Spaces") {
                Text("Spaces arrive in a later update.").foregroundStyle(.secondary)
            }
            Section {
                Button("Remove Mac", role: .destructive) { removing = entry }
            }
        }
        .navigationTitle(LinkWords.name(entry.mac))
    }
}
