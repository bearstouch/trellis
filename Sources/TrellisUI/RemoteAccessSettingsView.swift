import SwiftUI
import TrellisCore

/// Settings → Remote Access: everything that lets something outside this Mac's own programs reach it, in one form.
/// **Phones and tablets** (mobile connect, FR-MC) and the **MCP server** (FR-RC) keep their own switches, ports and
/// Tailscale exposure: turning one on never exposes the other.
struct RemoteAccessSettingsView: View {
    @ObservedObject var model: AppWorkspaceModel
    var devices: DevicesModel?
    var showAutomation: (() -> Void)?

    var body: some View {
        Form {
            if let devices { PhoneAccessSections(model: model, devices: devices) }
            MCPAccessSections(model: model, showAutomation: showAutomation)
        }
        .settingsFormStyle()
    }
}
