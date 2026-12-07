import SwiftUI
import TrellisLink

@main
struct TrellisMobileApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup { RootView().environment(model) }
            // MC-19: connect in the foreground, let go in the background, reconnect on return without user action.
            .onChange(of: scenePhase, initial: true) { _, phase in
                model.scenePhaseChanged(phase)
                // `--demo` opens the demo at launch (screenshots, and checking it on a simulator); `--demo-terminal` its agent's terminal.
                let arguments = ProcessInfo.processInfo.arguments
                if phase == .active, arguments.contains("--demo") || arguments.contains("--demo-terminal"), model.entry(DemoMac.id) == nil {
                    let id = model.startDemo()
                    model.path = [.mac(id)]
                    if arguments.contains("--demo-terminal") { model.openTerminal(mac: id, pane: "p1") }
                }
            }
    }
}
