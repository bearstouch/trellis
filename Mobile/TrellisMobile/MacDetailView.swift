import SwiftUI
import TrellisLink

/// One paired Mac's details: its connection in words, and **Remove** (MC-10). Its spaces are `SpacesView`.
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
        .removeConfirmation(for: $removing, isLast: model.paired.count == 1) { entry in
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
            if entry.demo {
                Section {
                    Text("This demo runs on this device with sample spaces and agents. Answers and typing work within its script. To use your own Mac, pair it with Add Mac.")
                }
                Section { Button("End Demo", role: .destructive) { _ = model.remove(entry.id); dismiss() } }
            } else {
                paired(entry)
            }
        }
        .navigationTitle(LinkWords.name(entry.mac))
    }

    @ViewBuilder
    private func paired(_ entry: AppModel.Entry) -> some View {
        if model.localNetworkDenied { Section { LocalNetworkNotice() } }
        Section("Connection") {
            LabeledContent("Last path", value: entry.mac.lastPath.map(LinkWords.path) ?? "None yet")
            LabeledContent("Local addresses", value: "\(entry.mac.localAddresses.count)")
            LabeledContent("Tailscale addresses", value: "\(entry.mac.tailscaleAddresses.count)")
            LabeledContent("Last seen", value: entry.mac.lastSeenAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Not since pairing")
            LabeledContent("Paired", value: entry.mac.pairedAt.formatted(date: .abbreviated, time: .shortened))
        }
        Section {
            Button("Remove Mac", role: .destructive) { removing = entry }
        }
    }
}
