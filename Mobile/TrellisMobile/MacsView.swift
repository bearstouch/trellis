import SwiftUI
import TrellisLink

/// The first screen: paired Macs (docs/features/mobile-connect.md, "What the app shows"). Pairing arrives with MC-9, so
/// for now the list is always empty. The first release pairs one Mac; the list leaves room for more (MC-26).
struct MacsView: View {
    /// Saved Macs come from the Keychain in MC-3 and MC-9.
    @State private var macs: [LinkAddress] = []

    var body: some View {
        NavigationStack {
            Group {
                if macs.isEmpty {
                    ContentUnavailableView {
                        Label("No Macs", systemImage: "laptopcomputer")
                    } description: {
                        Text("Pair this device with Trellis on your Mac to follow your spaces and agents here.")
                    }
                } else {
                    List(macs, id: \.self) { Text($0.description) }
                }
            }
            .navigationTitle("Macs")
            .safeAreaInset(edge: .bottom) {
                Text("Link protocol \(LinkProtocol.version)")
                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 8)
                    .accessibilityLabel("Trellis link protocol version \(LinkProtocol.version)")
            }
        }
    }
}

#Preview { MacsView() }
