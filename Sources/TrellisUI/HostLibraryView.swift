import AppKit
import SwiftUI
import TrellisCore

/// Saved-host list with search and a field-validated editor. Connecting is a
/// separate action; editing here only changes metadata for future connections.
public struct HostLibraryView: View {
    @ObservedObject private var model: HostListModel
    @ObservedObject private var workspace: AppWorkspaceModel
    @State private var selection: UUID?
    @State private var draft = HostDraft()
    @State private var errors: [HostField: String] = [:]
    @State private var message: String?
    @State private var saving = false
    @State private var confirmingDelete = false
    @State private var discovering = false
    /// Typed only; a saved password is never read back into the editor.
    @State private var passwordDraft = ""
    @State private var replacingPassword = false
    @State private var requiresUserPresence = false
    @FocusState private var listFocused: Bool
    public init(model: HostListModel, workspace: AppWorkspaceModel) { self.model = model; self.workspace = workspace }

    private var editing: SavedHost? { selection.flatMap { id in model.hosts.first { $0.id == id } } }

    public var body: some View {
        // Mirrors AppSettingsView: themed sidebar, 1 px border, titled content pane.
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("HOSTS"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(workspace.themeColor(.mutedForeground))
                    .padding(.horizontal, 12).padding(.top, 24).padding(.bottom, 6)
                TextField(L("Search hosts"), text: $model.query)
                    .textFieldStyle(.roundedBorder).accessibilityLabel(L("Search hosts"))
                    .accessibilityHint(L("Matches names, destinations, users, and tags"))
                    .padding(.bottom, 6)
                // Plain-button rows aren't in the key loop without Full Keyboard Access, so the
                // list itself takes focus and moves the selection with the arrow keys like a List.
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(model.visibleHosts) { host in hostRow(host) }
                        }
                    }
                    .focusable().focused($listFocused)
                    .onKeyPress(.upArrow) { moveSelection(-1, proxy) }
                    .onKeyPress(.downArrow) { moveSelection(1, proxy) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L("Saved hosts"))
                .overlay {
                    if model.visibleHosts.isEmpty {
                        Text(model.hosts.isEmpty ? L("No saved hosts") : L("No matching hosts")).foregroundStyle(workspace.themeColor(.mutedForeground))
                    }
                }
                sidebarAction(L("New Host"), symbol: "plus") {
                    selection = nil
                    load(nil)
                }
                sidebarAction(L("Discover SSH Aliases…"), symbol: "doc.text.magnifyingglass") { discovering = true }
                    .disabled(model.loadFailed)
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
            .frame(width: 240)
            .background(workspace.themeColor(.sidebarBackground))
            Rectangle().fill(workspace.themeColor(.border)).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(editing == nil ? L("New Host") : L("Edit Host")).font(.system(size: 22, weight: .semibold))
                        Text(editing == nil ? L("Save an SSH destination for quick connections.") : L("Edit saved details for future connections."))
                            .font(.callout).foregroundStyle(workspace.themeColor(.mutedForeground))
                    }
                    Spacer(minLength: 0)
                    if let host = editing { connectMenu(host) }
                }
                .padding(28)
                Divider().padding(.horizontal, 28)
                editor.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                footer
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .foregroundStyle(workspace.themeColor(.foreground))
            .background(workspace.themeColor(.background))
        }
        .tint(workspace.chromeTint)
        .preferredColorScheme(workspace.effectiveChromeMode.colorScheme)
        .frame(minWidth: 700, minHeight: 480)
        .onChange(of: selection) { _, id in
            let host = id.flatMap { id in model.hosts.first { $0.id == id } }
            // A save that just selected its own result already shows it; keep its message.
            if host == nil || host?.draft != draft { load(host) }
        }
        .task {
            // The window opens on a blank new host; it starts from the Settings default (FR-H10).
            if selection == nil, draft == HostDraft() { draft = model.newDraft() }
            await model.load()
        }
        .sheet(isPresented: $discovering) { AliasDiscoveryView(model: model) }
        .confirmationDialog(L("Delete “%@”?", editing?.name ?? ""), isPresented: $confirmingDelete) {
            Button(L("Delete Host"), role: .destructive) { delete() }
        } message: {
            Text(
                L("Trellis’s saved details and any saved password in the Keychain are removed. SSH keys, ssh_config, and known_hosts are not changed, and open sessions keep running.")
            )
        }
    }

    /// Grouped like a settings pane (Settings → Sessions): label and help on the left, the control on the right.
    private var editor: some View {
        Form {
            if model.loadFailed {
                Section {
                    SettingsNote(text: HostListModel.message(for: .readOnly))
                    Button(L("Reset Host Library")) {
                        Task { message = await model.resetUnreadable() ? L("The unreadable file was kept beside the new library.") : L("The host library could not be reset.") }
                    }
                }
            }
            Section(L("Host")) {
                field(L("Name"), text: $draft.name, error: errors[.name], prompt: L("Production API"))
                field(L("SSH alias or hostname"), text: $draft.destination, error: errors[.destination], prompt: L("prod-api or api.example.com"))
                field(L("User (optional)"), text: $draft.user, error: errors[.user], prompt: "deploy")
                field(L("Port (optional)"), text: $draft.port, error: errors[.port], prompt: "22", width: 90, trailing: true)
                field(L("Identity file (optional)"), text: $draft.identityFile, error: errors[.identityFile], prompt: "/Users/you/.ssh/id_ed25519", monospaced: true) {
                    Button(L("Choose…"), action: chooseIdentity).accessibilityLabel(L("Choose identity file"))
                }
                field(L("Tags (comma-separated)"), text: $draft.tags, error: errors[.tags], prompt: "prod, api")
                Toggle(isOn: $draft.requirePostQuantum) {
                    SettingsLabel(
                        L("Require safe connections"),
                        help: L("Uses post-quantum key exchange only (ML-KEM or sntrup761 hybrids), so recorded traffic stays private against future quantum computers. Servers older than OpenSSH 9.0 are refused."))
                }
                .accessibilityIdentifier("hosts.requirePostQuantum")
                SettingsNote(text: L("Trellis never stores key contents. Changes apply to future connections only."))
            }
            passwordSection
            if let host = editing, let remote = model.remote {
                RemoteHelperSection(host: host, remote: remote, workspace: workspace, disabled: hasUnsavedChanges(host))
            }
        }
        .settingsFormStyle()
    }

    /// In the header, not the form: connecting is the window's main action and must not scroll away under the settings.
    private func connectMenu(_ host: SavedHost) -> some View {
        let unsaved = hasUnsavedChanges(host)
        return VStack(alignment: .trailing, spacing: 6) {
            Menu(L("Connect")) {
                Button(L("Connect in New Tab")) { model.onConnect?(host, .newTab) }
                    .accessibilityHint(L("Starts a new ssh process for %@", host.name))
                Button(L("Connect in New Space")) { model.onConnect?(host, .newSpace) }
                    .accessibilityHint(L("Opens a new space and starts a new ssh process for %@", host.name))
                if model.remote != nil, let open = model.onOpenRemoteWorkspace {
                    Button(L("Open Remote Workspace")) { open(host) }
                        .accessibilityHint(L("Opens a space whose sessions run on %@ and keep running when the connection drops", host.name))
                }
            }
            .menuStyle(.button).buttonStyle(.borderedProminent).fixedSize()
            .disabled(model.onConnect == nil || unsaved)
            .accessibilityLabel(L("Connect to %@", host.name))
            if unsaved {
                Text(L("Save or revert your changes before connecting.")).font(.caption).foregroundStyle(workspace.themeColor(.mutedForeground))
                    .multilineTextAlignment(.trailing).frame(maxWidth: 200, alignment: .trailing)
            }
        }
    }

    private var footer: some View {
        SettingsFooter(message: message, identifier: "hosts.result") {
            if editing != nil {
                Button(L("Delete…"), role: .destructive) { confirmingDelete = true }.disabled(saving)
            }
            Button(editing == nil ? L("Add Host") : L("Save Changes"), action: save)
                .keyboardShortcut(.defaultAction).disabled(saving || model.loadFailed)
        }
    }

    private var hasSavedPassword: Bool { editing?.savedPassword != nil }

    private func hasUnsavedChanges(_ host: SavedHost) -> Bool {
        draft != host.draft || !passwordDraft.isEmpty || (host.savedPassword.map { $0.requiresUserPresence != requiresUserPresence } ?? false)
    }

    private var passwordSection: some View {
        let help = L(
            "Stored only in this Mac’s Keychain and given to ssh only when it asks for this host’s password. Host-key checks and passphrases stay in the terminal. Changing the destination, user, port, or identity file removes it."
        )
        return Section(L("Password")) {
            if hasSavedPassword && !replacingPassword {
                LabeledContent {
                    HStack {
                        Label(L("Saved in Keychain"), systemImage: "key.fill").accessibilityLabel(L("Password saved in the Keychain"))
                        Button(L("Replace…")) { replacingPassword = true }.accessibilityLabel(L("Replace saved password"))
                        Button(L("Remove"), role: .destructive, action: removePassword).accessibilityLabel(L("Remove saved password")).disabled(saving)
                    }
                } label: {
                    SettingsLabel(L("Password (optional)"), help: help)
                }
            } else {
                LabeledContent {
                    HStack {
                        SecureField(L("Password"), text: $passwordDraft, prompt: Text(hasSavedPassword ? L("New password") : L("Not saved")))
                            .labelsHidden().frame(maxWidth: 220)
                            .accessibilityLabel(hasSavedPassword ? L("New password") : L("Password"))
                            .accessibilityValue(errors[.password].map { L("Error: %@", $0) } ?? "")
                        if replacingPassword {
                            Button(L("Cancel")) {
                                replacingPassword = false; passwordDraft = ""; errors[.password] = nil
                            }
                        }
                    }
                } label: {
                    SettingsLabel(L("Password (optional)"), help: errors[.password] ?? help, helpColor: errors[.password] == nil ? nil : .red)
                }
            }
            if hasSavedPassword || !passwordDraft.isEmpty {
                Toggle(isOn: $requiresUserPresence) {
                    SettingsLabel(L("Require Touch ID or Mac password to use"), help: L("Asks before each connection that uses the saved password"))
                }
            }
        }
    }

    private func hostRow(_ host: SavedHost) -> some View {
        let selected = selection == host.id
        return Button {
            selection = host.id; listFocused = true
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name).lineLimit(1).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(workspace.themeColor(selected ? .activeTabForeground : .foreground))
                HStack(spacing: 6) {
                    Text(summary(host)).font(.caption).foregroundStyle(workspace.themeColor(.mutedForeground)).lineLimit(1)
                    // FR-H10: a word, not only a color, so it reads the same without color and to VoiceOver.
                    if host.requirePostQuantum {
                        Text(L("SAFE")).font(.system(size: 9, weight: .bold)).foregroundStyle(workspace.themeColor(.success))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(workspace.themeColor(.success).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(workspace.themeColor(.success).opacity(0.6), lineWidth: 1))
                            .fixedSize().help(L("Requires post-quantum key exchange"))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(selected ? workspace.themeColor(.activeTabBackground) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Host %@", host.name))
        .accessibilityValue(host.requirePostQuantum ? L("%@, requires post-quantum key exchange", summary(host)) : summary(host))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func moveSelection(_ step: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let ids = model.visibleHosts.map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let index = selection.flatMap { ids.firstIndex(of: $0) }.map { min(max($0 + step, 0), ids.count - 1) } ?? (step > 0 ? 0 : ids.count - 1)
        selection = ids[index]; proxy.scrollTo(ids[index])
        return .handled
    }

    private func sidebarAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .contentShape(Rectangle())
            .foregroundStyle(workspace.themeColor(.foreground))
        }
        .buttonStyle(.plain)
    }

    /// A settings row: the label (with a field's error in red as its help), then the field and any trailing control.
    private func field(
        _ title: String, text: Binding<String>, error: String?, prompt: String, width: CGFloat = 260, trailing: Bool = false, monospaced: Bool = false,
        @ViewBuilder accessory: () -> some View = { EmptyView() }
    ) -> some View {
        LabeledContent {
            HStack {
                TextField(title, text: text, prompt: Text(prompt)).labelsHidden()
                    .font(monospaced ? .system(size: 12, design: .monospaced) : .body)
                    .multilineTextAlignment(trailing ? .trailing : .leading).frame(maxWidth: width)
                    .accessibilityLabel(title)
                    .accessibilityValue(error.map { L("%1$@. Error: %2$@", text.wrappedValue, $0) } ?? text.wrappedValue)
                accessory()
            }
        } label: {
            SettingsLabel(title, help: error, helpColor: .red)
        }
    }

    private func summary(_ host: SavedHost) -> String {
        var text = (host.user.map { "\($0)@" } ?? "") + host.destination
        if let port = host.port { text += ":\(port)" }
        if !host.tags.isEmpty { text += " · " + host.tags.joined(separator: ", ") }
        return text
    }

    private func load(_ host: SavedHost?) {
        draft = host?.draft ?? model.newDraft()
        passwordDraft = ""; replacingPassword = false
        requiresUserPresence = host?.savedPassword?.requiresUserPresence ?? false
        errors = [:]
        message = nil
    }

    private func save() {
        // Validate the password before any write, so a bad one never leaves a half-saved host.
        var password: Data?
        if !passwordDraft.isEmpty {
            do { password = try HostPassword.validated(passwordDraft) } catch {
                errors = error.fields; message = HostListModel.message(for: .invalid(error))
                return
            }
        }
        saving = true
        let current = editing, origin = selection, presence = requiresUserPresence
        Task {
            var result = await model.save(draft, editing: current)
            if case .success(let host) = result {
                if let password {
                    result = await model.setPassword(host, .save(password, requiresUserPresence: presence))
                } else if let policy = host.savedPassword, policy.requiresUserPresence != presence {
                    result = await model.setPassword(host, .policy(requiresUserPresence: presence))
                }
            }
            saving = false
            // The user moved to another host while saving; don't overwrite that editor.
            guard selection == origin else { return }
            switch result {
            case .success(let host):
                errors = [:]
                selection = host.id
                load(host)
                if current?.savedPassword != nil, host.savedPassword == nil {
                    message = L("Changes saved. The saved password was removed because the connection changed.")
                } else {
                    message = current == nil ? L("Host added.") : L("Changes saved for future connections.")
                }
            case .failure(let error):
                if case .invalid(let validation) = error { errors = validation.fields }
                // A created host stays selected even if its password could not be saved.
                if current == nil, let created = model.hosts.first(where: { $0.draft == draft }) { selection = created.id }
                message = HostListModel.message(for: error)
            }
        }
    }

    private func removePassword() {
        guard let host = editing else { return }
        saving = true
        Task {
            let result = await model.setPassword(host, .remove)
            saving = false
            guard selection == host.id else { return }
            switch result {
            case .success(let updated): load(updated); message = L("Saved password removed from the Keychain.")
            case .failure(let error): message = HostListModel.message(for: error)
            }
        }
    }

    private func delete() {
        guard let host = editing else { return }
        Task {
            let failure = await model.delete(host)
            guard selection == host.id else { return }
            if let failure {
                message = HostListModel.message(for: failure)
            } else {
                selection = nil
                load(nil)
                message = L("Host deleted. SSH files and open sessions were not changed.")
            }
        }
    }

    private func chooseIdentity() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        panel.message = L("Choose a private key file. Trellis stores only its path.")
        // Only the path is recorded; the key file is never opened by Trellis.
        if panel.runModal() == .OK, let url = panel.url { draft.identityFile = url.path }
    }
}

/// FR-RW17: the helper's last observed status on this host, its actions, and the auto-install choice.
private struct RemoteHelperSection: View {
    let host: SavedHost
    @ObservedObject var remote: RemoteHostsModel
    @ObservedObject var workspace: AppWorkspaceModel
    let disabled: Bool

    var body: some View {
        let preferences = remote.preferences(host)
        let busy = remote.activity[host.id]
        Section(L("Remote helper")) {
            LabeledContent {
                HStack {
                    Button(L("Check Helper Status")) { Task { await remote.check(host) } }.accessibilityHint(L("Connects to %@ and reports the helper's status", host.name))
                        .disabled(disabled || !remote.isAvailable || busy != nil)
                    // Outside the disabled controls: a running action must stay cancellable.
                    if busy != nil {
                        ProgressView().controlSize(.small).accessibilityLabel(label(busy))
                        Button(L("Cancel")) { remote.cancel(host) }
                    }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: symbol(preferences.helper?.state)).accessibilityHidden(true)
                    SettingsLabel(
                        preferences.helper?.summary ?? L("Unknown (never checked)"),
                        help: preferences.helper.flatMap(\.checkedAt).map { L("· checked %@", $0.formatted(.relative(presentation: .named))) })
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("hosts.helperStatus")
            }
            // On one row, not the Section: a Section's modifiers apply to each of its rows, which would stack several sheets.
            .sheet(item: $remote.console) { console in
                RemoteConsoleSheet(console: console, background: workspace.terminalBackground, close: { remote.console = nil })
                    // A later link for the same host swaps the terminal in an open sheet, which onAppear would miss.
                    .onChange(of: ObjectIdentifier(console.terminal), initial: true) { console.terminal.applyPalette(workspace.effectiveTheme.terminal) }
            }
            HStack {
                Spacer()
                Button(preferences.helper?.state == .outdated ? L("Update Helper…") : L("Install Trellis Helper…")) { Task { await remote.install(host) } }
                    .disabled(preferences.helper?.state == .current || preferences.helper?.state == .unsupported)
                Button(L("Remove Helper…"), role: .destructive) { Task { await remote.remove(host) } }
                    .disabled(!(preferences.helper?.state == .current || preferences.helper?.state == .outdated))
            }
            .disabled(disabled || !remote.isAvailable || busy != nil)
            Toggle(isOn: Binding(get: { preferences.autoInstall }, set: { value in Task { await remote.setAutoInstall(host, value) } })) {
                SettingsLabel(
                    L("Install helper automatically when opening a remote workspace"),
                    help: L("The helper keeps sessions running on the host. It lives in ~/.trellis there and needs no administrator rights."))
            }
            .accessibilityIdentifier("hosts.autoInstallHelper")
            if let message = remote.messages[host.id] { SettingsNote(text: message).accessibilityIdentifier("hosts.helperResult") }
        }
    }

    private func symbol(_ state: RemoteHelperRecord.State?) -> String {
        switch state {
        case .current: "checkmark.circle"
        case .outdated: "arrow.up.circle"
        case .missing: "minus.circle"
        case .unsupported: "exclamationmark.triangle"
        case nil: "questionmark.circle"
        }
    }

    private func label(_ activity: RemoteHostsModel.Activity?) -> String {
        switch activity {
        case .checking: L("Checking the helper")
        case .installing: L("Installing the helper")
        case .removing: L("Removing the helper")
        case nil: ""
        }
    }
}

/// ssh's own terminal for a host: host-key questions, passwords and one-time codes are answered here (FR-H04).
private struct RemoteConsoleSheet: View {
    let console: RemoteHostsModel.Console
    let background: Color
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Connecting to %@", console.hostName)).font(.headline)
            Text(L("This is ssh’s own terminal. Answer its questions here; Trellis never answers them for you."))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            // The same inset and background as a pane's terminal.
            NativeTerminalSurface(terminal: console.terminal).padding(.horizontal, 8).padding(.top, 8).background(background)
                .clipShape(RoundedRectangle(cornerRadius: 6)).frame(width: 600, height: 260)
                .accessibilityLabel(L("ssh connection console for %@", console.hostName))
            HStack {
                Spacer()
                Button(L("Close"), action: close).keyboardShortcut(.cancelAction)
            }
        }
        // A sheet takes its content's ideal height; without this it grows to the Hosts window's.
        .padding(16).frame(width: 632).fixedSize(horizontal: false, vertical: true)
    }
}
