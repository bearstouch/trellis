import Observation
import SwiftUI
import TrellisLink
import UIKit

/// **Add Mac** (MC-9): scan the Mac's code (or paste it), connect, and wait for **Allow** on the Mac. Only an approval
/// saves anything; **Cancel** closes the connection.
@MainActor @Observable
final class PairingFlow {
    enum Step: Equatable {
        case scan
        case connecting
        case waiting(LinkPath)
        case failed(String)
    }

    private(set) var step: Step = .scan
    @ObservationIgnored private var task: Task<Void, Never>?

    func handle(_ text: String, model: AppModel, onPaired: @escaping (String) -> Void) {
        guard step == .scan else { return }
        let code: PairingCode
        do { code = try PairingCode.parse(text, now: Date()) } catch { step = .failed(LinkWords.code(error)); return }
        let key: NoiseKeyPair
        do { key = try model.pairingKey() } catch { step = .failed(LinkWords.identity(error)); return }
        step = .connecting
        let hello = Self.hello()
        task = Task { [weak self] in
            do throws(PhonePairingError) {
                let mac = try await PhonePairing().pair(code, phoneKey: key, hello: hello) { path in
                    Task { @MainActor in self?.reached(path) }
                }
                // A Cancel that raced the approval still means nothing is saved here.
                guard !Task.isCancelled, let self else { return }
                if let problem = model.add(mac) { step = .failed(problem) } else { onPaired(mac.id) }
            } catch {
                guard !Task.isCancelled, let self else { return }
                step = .failed(LinkWords.pairing(error))
            }
        }
    }

    /// Closes the connection: the Mac's sheet goes away and nothing is saved on either side.
    func cancel() {
        task?.cancel(); task = nil
        if step == .connecting || { if case .waiting = step { true } else { false } }() { step = .scan }
    }

    func tryAgain() { step = .scan }

    private func reached(_ path: LinkPath) {
        if step == .connecting { step = .waiting(path) }
    }

    private static func hello() -> PairingHello {
        let device = UIDevice.current
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return PairingHello(deviceName: device.name, platform: device.userInterfaceIdiom == .pad ? .iPad : .iPhone, appVersion: version)
    }
}

struct AddMacView: View {
    let onPaired: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var flow = PairingFlow()
    @State private var camera = CameraAccess.current()
    @State private var pasted = ""

    var body: some View {
        NavigationStack {
            Group {
                switch flow.step {
                case .scan: scan
                case .connecting: progress("Connecting to your Mac…")
                case .waiting(let path): progress("Waiting for approval on your Mac…", detail: "Connected over \(LinkWords.path(path)). Choose Allow on your Mac.")
                case .failed(let message): failed(message)
                }
            }
            .navigationTitle("Add Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        flow.cancel()
                        dismiss()
                    }
                }
            }
        }
        .onAppear { model.pairing = true }
        .onDisappear {
            flow.cancel()
            model.pairing = false
        }
        .task {
            if camera == .notDetermined { camera = await CameraAccess.request() }
        }
    }

    private var scan: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("On your Mac, open Settings → Remote Access and choose Pair iPhone or iPad…, then point this device's camera at the code.")
                if model.localNetworkDenied { LocalNetworkNotice() }
                viewfinder
                VStack(alignment: .leading, spacing: 8) {
                    Text("Or paste the code").font(.headline)
                    TextField("trellis-pair:v1?…", text: $pasted, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.footnote.monospaced())
                        .accessibilityLabel("Pairing code")
                    HStack {
                        PasteButton(payloadType: String.self) { strings in
                            Task { @MainActor in if let text = strings.first { pasted = text } }
                        }
                        Spacer()
                        Button("Pair") { submit(pasted) }
                            .buttonStyle(.borderedProminent)
                            .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .padding()
        }
    }

    @ViewBuilder private var viewfinder: some View {
        switch camera {
        case .authorized:
            QRScannerView(accepting: flow.step == .scan) { submit($0) }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        case .notDetermined:
            ProgressView("Asking for camera access…").frame(maxWidth: .infinity)
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Label("Camera access is off", systemImage: "camera.badge.ellipsis").font(.headline)
                Text("Trellis needs the camera to scan the pairing code. Turn on Camera for Trellis in Settings, or paste the code below.")
                    .font(.subheadline)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            .accessibilityElement(children: .contain)
        case .unavailable:
            Label("This device has no camera. Paste the code below instead.", systemImage: "camera")
                .font(.subheadline)
        }
    }

    private func progress(_ title: String, detail: String? = nil) -> some View {
        VStack(spacing: 16) {
            ProgressView().accessibilityHidden(true)
            Text(title).font(.headline)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            Button("Cancel", role: .cancel) { flow.cancel() }.buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func failed(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).accessibilityHidden(true)
            Text("Couldn't pair").font(.headline)
            Text(message).multilineTextAlignment(.center)
            Button("Try Again") { flow.tryAgain() }.buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func submit(_ text: String) {
        flow.handle(text, model: model, onPaired: onPaired)
    }
}
