import SwiftUI

@main
struct TrellisMobileApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup { RootView().environment(model) }
            // MC-19: connect in the foreground, let go in the background, reconnect on return without user action.
            .onChange(of: scenePhase, initial: true) { _, phase in model.scenePhaseChanged(phase) }
    }
}
