import SwiftUI
import UniformTypeIdentifiers
import TrellisCore
import TrellisTerminal
import class SwiftTerm.TerminalView

public struct WorkspaceRootView: View {
    @ObservedObject private var model: AppWorkspaceModel
    @State private var spaceToRename: Space?
    /// The right sidebar's width; layout only, never persisted. Held by reference so a drag redraws the handle and the panel, not this whole view.
    @State private var sidebarLayout = SidebarLayout()
    @State private var hoveredEditorTab: UUID?
    @State private var spaceName = ""
    @FocusState private var tabNameFocused: Bool
    @State private var draggedTabID: UUID?
    @State private var tabDropTargetID: UUID?
    @State private var draggedSpaceID: UUID?
    @State private var spaceDropTargetID: UUID?
    @State private var spaceDragStarts = 0
    /// The tab strip's visible width, so its empty end can be a window drag area (MAC-16).
    @State private var tabStripWidth: CGFloat = 0
    public init(model: AppWorkspaceModel) { self.model = model }
    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: model.sidebarCollapsed ? 52 : 205).animation(.easeInOut(duration: 0.15), value: model.sidebarCollapsed)
                    .disabled(model.isRestoring || model.recoveryMessage != nil)
                sidebarDivider
                mainArea
            }
            Divider().overlay(model.separatorOverlay).background(model.translucentChromeBackground)
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 14, height: 14).accessibilityHidden(true)
                    Text("Trellis")
                    Text(AppVersion.current).monospacedDigit().opacity(0.7).accessibilityLabel(L("Version %@", AppVersion.current))
                }
                // The live binding, so a customized shortcut shows what actually opens the palette.
                if let chord = model.keyboard.shortcuts[.commandPalette] {
                    Text("·").accessibilityHidden(true)
                    Button {
                        model.openCommandPalette()
                    } label: {
                        HStack(spacing: 4) {
                            Text(chord.description).monospacedDigit()
                            Text(L("Command Palette"))
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(L("Open the Command Palette (%@)", chord.description))
                    .accessibilityLabel(L("Command Palette, %@", chord.description))
                    .disabled(model.commandPaletteVisible || model.welcomeTourVisible || model.isRestoring || model.recoveryMessage != nil)
                }
                Spacer()
                if model.persistenceReadOnly { Text(L("Changes won’t be saved")) }
                if let notice = model.themeNotice { Text(notice).lineLimit(1).help(notice) }
                if let notice = model.appearanceNotice { Text(notice).lineLimit(1).help(notice) }
                let status = model.accessibility.status
                Text(status).foregroundStyle(sessionStatusColor).accessibilityLabel(L("Session status %@", status))
                Text("·  UTF-8  ·")
                PaneMachineLabel(machine: model.focusedMachine, model: model)
                if let name = model.presentation.selectedSpace?.name {
                    Text("·").accessibilityHidden(true)
                    HStack(spacing: 4) {
                        Image(systemName: "folder").accessibilityHidden(true)
                        Text(name).lineLimit(1).truncationMode(.middle).help(name).accessibilityLabel(L("Space %@", name))
                    }
                }
                Text("·").accessibilityHidden(true)
                lockButton
            }
            .font(.system(size: 11)).foregroundStyle(model.themeColor(.mutedForeground)).padding(.horizontal, 12).frame(height: 28)
            .background(model.chromeFill(.surface))
        }
        // MAC-16: no title bar of its own; the tab row is the window's top edge, under the system's window buttons.
        .ignoresSafeArea(.container, edges: .top)
        .foregroundStyle(model.themeColor(.foreground))
        .background { windowBackground.ignoresSafeArea() }
        .tint(model.chromeTint)
        .preferredColorScheme(model.effectiveChromeMode.colorScheme)
        .modifier(CommandPaletteHost(model: model))
        .modifier(WelcomeTourHost(model: model))
        // FR-LK07: VoiceOver can't walk into the panes (or read their text) beneath the lock screen.
        .accessibilityHidden(model.isLocked)
        // FR-LK02: above everything in the window, title bar strip included, and opaque even with translucent panes.
        .overlay {
            if model.isLocked {
                LockScreenView(
                    style: model.appearance.lockScreen, palette: ScreensaverPalette(theme: model.effectiveTheme), animated: !model.reduceMotion,
                    runningSessions: model.runningSessionCount, unlocking: model.unlockInProgress, onUnlock: { model.requestUnlock() }
                )
                .ignoresSafeArea().transition(.opacity)
            }
        }
        .animation(model.reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.isLocked)
        .onChange(of: model.tabRenameRequest) { _, _ in
            if let tab = model.presentation.selectedTab { beginTabRename(tab) }
        }
        .onChange(of: model.spaceRenameRequest) { _, _ in
            if let space = model.presentation.selectedSpace { beginSpaceRename(space) }
        }
        // A cancelled drag leaves its ID behind; starting one in the other list clears it, so a tab over a space row
        // (or a space over the tab bar) never shows a landing bar.
        .onChange(of: draggedTabID) { _, value in if value != nil { draggedSpaceID = nil; spaceDropTargetID = nil } }
        .onChange(of: draggedSpaceID) { _, value in if value != nil { draggedTabID = nil; tabDropTargetID = nil } }
        .onChange(of: model.editingTabID) { _, value in
            if value == nil, let terminal = model.activeTerminal {
                DispatchQueue.main.async { terminal.view.window?.makeFirstResponder(terminal.view) }
            }
        }
        .sheet(item: $spaceToRename) { space in
            VStack(alignment: .leading, spacing: 16) {
                Text(L("Rename Space")).font(.headline)
                TextField(L("Space name"), text: $spaceName).onSubmit { rename(space) }
                HStack {
                    Spacer()
                    Button(L("Cancel")) { spaceToRename = nil }.keyboardShortcut(.cancelAction)
                    Button(L("Rename")) { rename(space) }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 330)
        }
        .sheet(item: Binding(get: { model.pendingPaste }, set: { if $0 == nil { model.cancelPaste() } })) { paste in
            VStack(alignment: .leading, spacing: 14) {
                Text(paste.plan.isPath ? L("Review Escaped Path") : L("Review Paste")).font(.headline)
                Text(L("Target: %@", paste.targetName)).font(.subheadline)
                Text(L("%1$@ line(s) · %2$@ bytes · No newline added", "\(paste.plan.lineCount)", "\(paste.plan.text.utf8.count)"))
                    .font(.caption).foregroundStyle(model.themeColor(.mutedForeground))
                if paste.plan.unsupportedShell {
                    Text(L("This shell is not supported for path escaping. POSIX quoting is shown below; check it before pasting as text."))
                        .font(.callout)
                }
                ScrollView {
                    Text(paste.plan.preview).font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.frame(height: 220).background(model.themeColor(.background))
                Text(L("Controls appear in ⟨brackets⟩. Changing panes discards this review."))
                    .font(.caption).foregroundStyle(model.themeColor(.mutedForeground))
                HStack {
                    Spacer()
                    Button(L("Cancel")) { model.cancelPaste() }.keyboardShortcut(.cancelAction)
                    Button(paste.plan.unsupportedShell ? L("Paste Quoted Text") : L("Paste")) { model.confirmPaste(paste.id) }
                }
            }.padding(24).frame(width: 540)
        }
        .modifier(TaskSheets(model: model))
        // FR-LK02: an error waits until unlocking instead of showing over the lock screen.
        .alert("Trellis", isPresented: Binding(get: { model.errorMessage != nil && !model.isLocked }, set: { if !$0, !model.isLocked { model.errorMessage = nil } })) {
            Button(L("OK")) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var sessionStatusColor: Color {
        if model.usesNativeChrome { return .secondary }
        guard let terminal = model.activeTerminal else { return model.themeColor(.mutedForeground) }
        if terminal.sessionState == .failed || (terminal.sessionState == .exited && terminal.exitCode != 0) { return model.themeColor(.error) }
        return model.themeColor(terminal.sessionState == .running ? .success : .mutedForeground)
    }

    /// MAC-16: the height of the tab row, which is also the window's title bar (the system centers its buttons in it).
    public static let titleBarHeight: CGFloat = 40

    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarTitleStrip
            Group {
                if model.sidebarCollapsed { collapsedSidebar } else { expandedSidebar }
            }
            .padding(.top, 8).padding(.bottom, 14)
        }
        .font(.system(size: 12))
        .background(model.chromeFill(.sidebarBackground))
    }

    /// MAC-16: the sidebar's share of the title bar row, where the window buttons sit. The collapsed rail hides the zoom
    /// button so close and minimize fit inside it. Should the buttons still overhang the rail, the strip joins the tab row
    /// instead (its fill and bottom line, no divider), so the buttons sit on one surface.
    private var sidebarTitleStrip: some View {
        VStack(spacing: 0) {
            WindowDragArea().frame(height: Self.titleBarHeight)
                .background(titleBarOverhang > 0 ? model.chromeFill(.surface) : .clear)
            if titleBarOverhang > 0 { Divider().overlay(model.separatorOverlay).background(model.translucentChromeBackground) }
        }
        .accessibilityHidden(true)
    }

    /// The line between the sidebar and the tabs. When the window buttons overhang the rail it starts below the title bar
    /// row, which then runs unbroken under them (MAC-16).
    private var sidebarDivider: some View {
        VStack(spacing: 0) {
            if titleBarOverhang > 0 {
                model.chromeFill(.surface).frame(width: 1, height: Self.titleBarHeight)
                Divider().overlay(model.separatorOverlay).background(model.translucentChromeBackground).frame(width: 1)
            }
            HStack(spacing: 0) { Divider().overlay(model.separatorOverlay).background(model.translucentChromeBackground) }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// How far the tab row must start in to clear window buttons that overhang the collapsed rail (MAC-16). Normally 0:
    /// with zoom hidden, close and minimize end inside the 52-point rail and its divider.
    private var titleBarOverhang: CGFloat {
        guard model.sidebarCollapsed, model.windowControlsInset > 0 else { return 0 }
        return max(0, model.windowControlsInset + 2 - 53)
    }

    private var sidebarToggle: some View {
        Button {
            model.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.left")
        }
        .buttonStyle(.plain).help(shortcutHelp(model.sidebarCollapsed ? L("Show Sidebar") : L("Hide Sidebar"), .toggleSidebar))
        .accessibilityLabel(model.sidebarCollapsed ? L("Show Sidebar") : L("Hide Sidebar"))
    }

    private var newSpaceButton: some View {
        Button {
            Task { await model.createSpace() }
        } label: {
            Image(systemName: "plus")
        }
        .buttonStyle(.plain).help(shortcutHelp(L("New Space"), .newSpace)).accessibilityLabel(L("New Space"))
    }

    /// FR-LK01: at the right end of the status bar; the tooltip says why when it can't lock.
    private var lockButton: some View {
        Button {
            model.lockWorkspace()
        } label: {
            Image(systemName: "lock").contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(model.lockUnavailableReason != nil)
        .help(model.lockUnavailableReason ?? shortcutHelp(L("Lock Trellis"), .lockWorkspace)).accessibilityLabel(L("Lock Trellis"))
    }

    private var expandedSidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                sidebarToggle
                Text(L("SPACES")).font(.system(size: 10, weight: .semibold)).foregroundStyle(model.themeColor(.mutedForeground))
                    .accessibilityHidden(true)
                Spacer()
                newSpaceButton
            }.padding(.horizontal, 10).padding(.bottom, 8)
            ScrollView {
                let descriptors = model.accessibility.spaces
                VStack(spacing: 6) {
                    ForEach(model.snapshot.spaces) { space in
                        spaceRow(space, descriptor: descriptors.first { $0.id == space.id })
                    }
                }.accessibilityElement(children: .contain).accessibilityLabel(L("Spaces"))
            }
            Spacer(minLength: 0)
            Divider().overlay(model.separatorOverlay)
            Button {
                model.openProjects?()
            } label: {
                Label(L("Projects"), systemImage: "folder.badge.gearshape")
            }
            .buttonStyle(.plain).help(model.keyboard.shortcuts[.showProjects].map { L("Project library (%@)", $0.description) } ?? L("Project library")).padding(.horizontal, 10).padding(.top, 6)
            Button {
                model.openHosts?()
            } label: {
                Label(L("Hosts"), systemImage: "server.rack")
            }
            .buttonStyle(.plain).help(L("Saved SSH hosts")).padding(.horizontal, 10).padding(.top, 6)
            Button {
                model.openSettings?()
            } label: {
                Label(L("Settings"), systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.plain).help(L("Settings (⌘,)")).padding(.horizontal, 10).padding(.top, 6)
        }
        .padding(.horizontal, 10)
    }

    private var collapsedSidebar: some View {
        VStack(spacing: 10) {
            sidebarToggle.padding(.bottom, 8)
            newSpaceButton
            // Padding leaves room for the tile corner markers, which the scroll view would otherwise clip.
            ScrollView {
                let descriptors = model.accessibility.spaces
                VStack(spacing: 8) {
                    ForEach(model.snapshot.spaces) { space in
                        spaceTile(space, descriptor: descriptors.first { $0.id == space.id })
                    }
                }.padding(.vertical, 8).frame(maxWidth: .infinity).accessibilityElement(children: .contain).accessibilityLabel(L("Spaces"))
            }.scrollIndicators(.hidden)
            Spacer(minLength: 0)
            Divider().overlay(model.separatorOverlay)
            Button {
                model.openProjects?()
            } label: {
                Image(systemName: "folder.badge.gearshape")
            }
            .buttonStyle(.plain).help(L("Project library")).accessibilityLabel(L("Projects"))
            Button {
                model.openHosts?()
            } label: {
                Image(systemName: "server.rack")
            }
            .buttonStyle(.plain).help(L("Saved SSH hosts")).accessibilityLabel(L("Hosts"))
            Button {
                model.openSettings?()
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.plain).help(L("Settings (⌘,)")).accessibilityLabel(L("Settings"))
        }
        .frame(maxWidth: .infinity)
    }

    private func spaceRow(_ space: Space, descriptor: AccessibilityDescriptor?) -> some View {
        let selected = space.id == model.snapshot.activeSpaceID
        return Button {
            Task { await model.selectSpace(space.id) }
        } label: {
            HStack(spacing: 8) {
                let project = model.projectName(of: space)
                Image(systemName: space.remoteHostID != nil ? "server.rack" : project != nil ? "folder" : "macwindow")
                    .foregroundStyle(model.themeColor(.mutedForeground)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(space.name).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                    // FR-W08: the project this space was loaded from, when it isn't simply its name.
                    if let project, project != space.name {
                        Label(project, systemImage: "folder").font(.caption).foregroundStyle(model.themeColor(.mutedForeground)).lineLimit(1)
                            .help(L("Loaded from the project %@", project))
                    }
                    // FR-RW16: the link in words and a symbol, never color alone.
                    if let host = space.remoteHostID {
                        let link = model.remoteLinks[host] ?? .disconnected(nil)
                        Label("\(model.remoteHostName(host)) · \(link.label)", systemImage: link.symbol)
                            .font(.caption).foregroundStyle(model.themeColor(.mutedForeground)).lineLimit(1)
                            .help(link == .connected ? L("Connected to %@", model.remoteHostName(host)) : linkHelp(link))
                    }
                }
                Spacer()
                if model.spacesNeedingInput.contains(space.id) {
                    Image(systemName: "keyboard").font(.system(size: 10)).help(L("Waiting for input"))
                }
                if model.activity[space.id]?.hasExit == true {
                    Image(systemName: "stop.circle").help(L("A session exited"))
                } else if model.activity[space.id]?.hasOutput == true {
                    Circle().fill(model.themeColor(.accent)).frame(width: 6, height: 6).help(L("New terminal output"))
                }
                Text("\(space.tabIDs.count)").foregroundStyle(model.themeColor(.mutedForeground)).font(.system(size: 10))
            }.padding(.horizontal, 10).padding(.vertical, 8)
                .background(selected ? model.sidebarSelectionBackground : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(spaceDrag(space))
        .modifier(SpaceItemActions(space: space, descriptor: descriptor, selected: selected, model: model, rename: beginSpaceRename))
    }

    private func linkHelp(_ link: RemoteLinkDisplay) -> String {
        [link.label, link.detail, link.isUp ? nil : L("The space’s menu has Retry Now and Reconnect….")].compactMap { $0 }.joined(separator: " ")
    }

    private func spaceDrag(_ space: Space) -> DragReorder {
        DragReorder(
            id: space.id, order: model.snapshot.spaces.map(\.id), axis: .vertical, enabled: true, marker: model.themeColor(.accent),
            draggedID: $draggedSpaceID, dropTargetID: $spaceDropTargetID, onStart: { spaceDragStarts += 1 },
            move: { [model] in await model.moveSpace($0, to: $1) })
    }

    private func spaceTile(_ space: Space, descriptor: AccessibilityDescriptor?) -> some View {
        let selected = space.id == model.snapshot.activeSpaceID
        let shape = RoundedRectangle(cornerRadius: 7)
        return Button {
            Task { await model.selectSpace(space.id) }
        } label: {
            Text(WorkspaceAccessibility.initials(for: space.name))
                .font(.system(size: 12, weight: selected ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(selected ? AnyShapeStyle(model.accentForeground) : AnyShapeStyle(.foreground))
                .frame(width: 32, height: 32)
                .background(selected ? model.themeColor(.accent) : model.themeColor(.surface), in: shape)
                // Selection is a filled square with bold initials and a border, never color alone.
                .overlay(shape.strokeBorder(selected ? model.themeColor(.accent) : model.themeColor(.border).opacity(0.6), lineWidth: selected ? 2 : 1))
                .overlay(alignment: .bottomTrailing) {
                    if model.spacesNeedingInput.contains(space.id) {
                        Image(systemName: "keyboard.fill").font(.system(size: 8)).foregroundStyle(model.themeColor(.accent))
                            .background(Circle().fill(model.themeColor(.sidebarBackground)).padding(-2)).offset(x: 4, y: 4).help(L("Waiting for input"))
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let host = space.remoteHostID {
                        Image(systemName: (model.remoteLinks[host] ?? .disconnected(nil)).symbol).font(.system(size: 8))
                            .background(Circle().fill(model.themeColor(.sidebarBackground)).padding(-2)).offset(x: -4, y: 4)
                            .help("\(model.remoteHostName(host)) · \((model.remoteLinks[host] ?? .disconnected(nil)).label)")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if model.activity[space.id]?.hasExit == true {
                        Image(systemName: "stop.circle.fill").font(.system(size: 9)).foregroundStyle(model.themeColor(.mutedForeground))
                            .background(Circle().fill(model.themeColor(.sidebarBackground))).offset(x: 4, y: -4).help(L("A session exited"))
                    } else if model.activity[space.id]?.hasOutput == true {
                        Circle().fill(model.themeColor(.accent)).frame(width: 7, height: 7).offset(x: 3, y: -3).help(L("New terminal output"))
                    }
                }
                .contentShape(shape)
        }
        // The hover card carries the full name (FR-W06), so no tooltip competes with it.
        .buttonStyle(.plain)
        .modifier(spaceDrag(space))
        .modifier(SpaceItemActions(space: space, descriptor: descriptor, selected: selected, model: model, rename: beginSpaceRename))
        .modifier(SpaceHoverPreview(space: space, model: model, dragStarts: spaceDragStarts))
    }

    private func beginSpaceRename(_ space: Space) {
        spaceName = space.name
        spaceToRename = space
    }

    private func rename(_ space: Space) {
        let name = spaceName
        spaceToRename = nil
        Task { await model.renameSpace(space.id, name: name) }
    }

    @ViewBuilder private var mainArea: some View {
        if model.isRestoring {
            ProgressView(L("Restoring workspace…")).frame(maxWidth: .infinity, maxHeight: .infinity).background(model.translucentChromeBackground)
        } else if let message = model.recoveryMessage {
            VStack(spacing: 16) {
                Text(L("Recover Workspace")).font(.title2)
                Text(message).multilineTextAlignment(.center).frame(maxWidth: 430)
                if model.backupAvailable {
                    Button(L("Use Backup")) { Task { await model.recoverWorkspace(useBackup: true) } }
                }
                Button(L("Start Empty")) { Task { await model.recoverWorkspace(useBackup: false) } }
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(model.translucentChromeBackground)
        } else if model.presentation.isEmpty {
            VStack(spacing: 14) {
                TrellisLogoMark(blinks: !model.reduceMotion).frame(width: 64, height: 64)
                Text(L("Your terminals, organized.")).font(.system(size: 19, weight: .medium))
                // A view's key equivalent runs before the menu's, which the open palette or tour disables (FR-CP02, FR-ON04).
                Button(L("New Space")) { Task { await model.createSpace() } }.keyboardShortcut("n").disabled(model.commandPaletteVisible || model.welcomeTourVisible)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(model.chromeFill(.background))
        } else {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    tabBar
                    Divider().overlay(model.separatorOverlay).background(model.translucentChromeBackground)
                    HStack(spacing: 0) {
                        ZStack {
                            if model.reviewVisible, let review = model.currentReview {
                                ReviewTabView(model: model, review: review).frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                terminalCanvas
                            }
                            // Every editor tab stays mounted, hidden unless shown, so its undo and scroll survive (FR-ED01).
                            ForEach(model.allEditorTabs) { tab in
                                let shown = model.shownEditor?.id == tab.id
                                EditorTabView(model: model, tab: tab, shown: shown).frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .opacity(shown ? 1 : 0).allowsHitTesting(shown).accessibilityHidden(!shown)
                            }
                        }
                        if let view = model.visibleSidebarView {
                            SidebarResizeHandle(model: model, layout: sidebarLayout)
                            RightSidebarPanel(model: model, view: view).modifier(SidebarWidthFrame(layout: sidebarLayout))
                        }
                    }
                }
                SidebarDock(model: model)
            }
        }
    }

    private var tabBar: some View {
        // Built once per render: the descriptors cover the whole workspace, so one per tab label made the bar quadratic.
        let descriptors = model.accessibility.tabs
        return HStack(spacing: 0) {
            if titleBarOverhang > 0 { WindowDragArea().frame(width: titleBarOverhang).accessibilityHidden(true) }
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(model.presentation.visibleTabs) { tab in
                        tabLabel(tab, descriptor: descriptors.first { $0.id == tab.id })
                        Divider().overlay(model.separatorOverlay).frame(height: 20)
                    }
                    if let review = model.currentReview {
                        reviewTabLabel(review)
                        Divider().overlay(model.separatorOverlay).frame(height: 20)
                    }
                    ForEach(model.currentEditors) { tab in
                        editorTabLabel(tab)
                        Divider().overlay(model.separatorOverlay).frame(height: 20)
                    }
                }.background { WindowDragBlocker().accessibilityHidden(true) }
                    .accessibilityElement(children: .contain).accessibilityLabel(L("Tabs"))
                    // The strip's empty end stands in for the title bar (MAC-16); the tabs above it keep their clicks.
                    .frame(minWidth: tabStripWidth, alignment: .leading)
                    .background { WindowDragArea().accessibilityHidden(true) }
            }.scrollIndicators(.hidden)
                .background { GeometryReader { proxy in Color.clear.onAppear { tabStripWidth = proxy.size.width }.onChange(of: proxy.size.width) { _, width in tabStripWidth = width } } }
            Button {
                Task { await model.createTab() }
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.plain).padding(.horizontal, 14).help(shortcutHelp(L("New Tab"), .newTab)).accessibilityLabel(L("New Tab"))
        }.frame(height: 40).background(model.chromeFill(.surface))
    }

    /// The space's Review tab (FR-GC05): after the terminal tabs, never saved, not reorderable.
    private func reviewTabLabel(_ review: ReviewTab) -> some View {
        let selected = model.reviewVisible
        return HStack(spacing: 8) {
            Image(systemName: "plus.forwardslash.minus").font(.system(size: 10)).accessibilityHidden(true)
            Text(review.file.name).lineLimit(1).truncationMode(.middle)
            Button {
                model.closeReview()
            } label: {
                Image(systemName: "xmark").font(.system(size: 9))
            }
            .buttonStyle(.plain).help(L("Close Review")).accessibilityLabel(L("Close Review of %@", review.file.name))
        }
        .foregroundStyle(selected ? model.themeColor(.activeTabForeground) : model.themeColor(.foreground))
        .font(.system(size: 12, weight: selected ? .semibold : .regular)).padding(.horizontal, 14).frame(minWidth: 125, maxWidth: 240).frame(height: 40)
        .background(selected ? model.themeColor(.activeTabBackground) : .clear)
        .overlay(alignment: .bottom) { if selected { Rectangle().fill(model.themeColor(.accent)).frame(height: model.increaseContrast ? 3 : 2) } }
        .contentShape(Rectangle())
        .onTapGesture { model.showReview() }
        .help(L("Review: %@", review.file.path))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Review %@", review.file.name))
        .accessibilityValue(L("diff of %@", review.file.path))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
        .accessibilityAction { model.showReview() }
    }

    /// An editor tab (FR-ED01, FR-ED05, FR-ED10): after the terminal tabs, never saved, not reorderable.
    private func editorTabLabel(_ tab: EditorTab) -> some View {
        let selected = model.shownEditor?.id == tab.id
        let title = model.editorTitle(tab)
        return HStack(spacing: 8) {
            Image(systemName: "doc.text").font(.system(size: 10)).foregroundStyle(selected ? model.themeColor(.accent) : model.themeColor(.mutedForeground))
                .accessibilityHidden(true)
            Text(title).lineLimit(1).truncationMode(.middle)
            Button {
                Task { await model.closeEditor(tab.id) }
            } label: {
                // The unsaved dot stands where the close button is until the pointer is over it, as in document apps.
                Image(systemName: tab.isDirty && hoveredEditorTab != tab.id ? "circle.fill" : "xmark").font(.system(size: tab.isDirty && hoveredEditorTab != tab.id ? 7 : 9))
            }
            .buttonStyle(.plain).help(L("Close %@", tab.fileName)).accessibilityLabel(L("Close %@", tab.fileName))
        }
        .foregroundStyle(selected ? model.themeColor(.activeTabForeground) : model.themeColor(.foreground))
        .font(.system(size: 12, weight: selected ? .semibold : .regular)).padding(.horizontal, 14).frame(minWidth: 110, maxWidth: 240).frame(height: 40)
        .background(selected ? model.themeColor(.activeTabBackground) : .clear)
        .overlay(alignment: .bottom) { if selected { Rectangle().fill(model.themeColor(.accent)).frame(height: model.increaseContrast ? 3 : 2) } }
        .contentShape(Rectangle())
        .onHover { hoveredEditorTab = $0 ? tab.id : (hoveredEditorTab == tab.id ? nil : hoveredEditorTab) }
        .onTapGesture { model.selectEditor(tab.id) }
        .help(tab.remoteHost.map { L("%1$@ on %2$@, read-only", tab.document.path, $0.name) } ?? tab.document.path)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Editor tab, %@", title))
        .accessibilityValue(tab.remoteHost.map { L("read-only, on %@", $0.name) } ?? (tab.isDirty ? L("unsaved") : ""))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
        .accessibilityAction { model.selectEditor(tab.id) }
    }

    private func tabLabel(_ tab: WorkspaceTab, descriptor: AccessibilityDescriptor?) -> some View {
        let selected = tab.id == model.presentation.selectedTab?.id && !model.reviewVisible && !model.editorVisible
        let busy = model.busyTabIDs.contains(tab.id)
        let wait = model.inputWait(tabID: tab.id)
        let progress = model.progress(tabID: tab.id)
        let agentBadge = model.agentBadge(tabID: tab.id)
        let programBadge = model.programBadge(tabID: tab.id)
        let agent = model.tabAgent(tabID: tab.id)
        let linkDown = model.tabLinkDown(tabID: tab.id)
        let temporary = model.isTemporaryTab(tab)
        let parts: [String] = [
            descriptor?.value ?? "", temporary ? L("temporary tab") : "", linkDown.map { "\($0.hostName), \($0.link.label)" } ?? "", agentBadge.map { "\($0.agent.name) \($0.state.spokenText)" } ?? "",
            // FR-PS11: "needs approval: Deploy prod"; a working program's percentage is the progress already spoken.
            programBadge.flatMap { $0.state == .working && progress != nil ? nil : $0.spokenText } ?? "",
            wait?.text.lowercased() ?? "", progress?.spokenText ?? "", busy ? L("output in progress") : ""
        ]
        let value = parts.filter { !$0.isEmpty }.joined(separator: ", ")
        let label = HStack(spacing: 8) {
            // FR-AG09: a running agent's icon replaces the terminal's, in the same tint.
            Group {
                if let agent, let agentBadge, agentBadge.state == .working {
                    // FR-AG10: no word on the tab while working, so the tooltip names the agent that is (it can differ from the icon's).
                    // A plain reset doesn't stop a repeating animation, so turning on Reduce Motion replaces the view (`id`).
                    AgentBreathingMark(tint: tab.color?.swatchColor ?? model.themeColor(.accent), animated: !model.reduceMotion) {
                        AgentIconView(icon: agent.icon, directory: model.agentCatalog.iconDirectories[agent.id])
                    }.id(model.reduceMotion).help("\(agentBadge.agent.name): \(agentBadge.state.label)")
                } else if let agent {
                    AgentIconView(icon: agent.icon, directory: model.agentCatalog.iconDirectories[agent.id]).help(agent.name)
                } else {
                    Image(systemName: "terminal").font(.system(size: 10))
                }
            }
            .foregroundStyle(tab.color.map { AnyShapeStyle($0.swatchColor) } ?? AnyShapeStyle(.foreground))
            .accessibilityHidden(true)
            if model.editingTabID == tab.id {
                TextField(L("Tab name"), text: $model.tabRenameDraft)
                    .textFieldStyle(.plain).focused($tabNameFocused)
                    .accessibilityLabel(L("Tab name"))
                    .accessibilityHint(L("Return saves, Escape cancels"))
                    .onAppear { tabNameFocused = true }
                    .onChange(of: model.tabRenameFocusRequest) { _, _ in
                        // The palette's AppKit field took focus without SwiftUI noticing, so `true` alone may change nothing.
                        tabNameFocused = false
                        DispatchQueue.main.async { tabNameFocused = true }
                    }
                    .onSubmit { commitTabRename(tab.id) }
                    .onExitCommand {
                        Task { await model.finishTabRename(tab.id, draft: model.tabRenameDraft, action: .cancel) }
                    }
            } else {
                // Simultaneous double-tap: an exclusive one delays every single click by the double-click interval.
                // FR-W08: a tab the space's project doesn't define reads as temporary, in italics and in words.
                Text(model.displayTitle(tab)).lineLimit(1).italic(temporary)
                    .help(temporary ? L("Temporary tab: not part of this space's project") : "")
                    .onTapGesture { Task { await model.selectTab(tab.id) } }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { beginTabRename(tab) })
            }
            if let linkDown {
                // A symbol beside the red line, never color alone (FR-RW16); the tab's value speaks it.
                Image(systemName: linkDown.link.symbol).font(.system(size: 10)).foregroundStyle(Color.red)
                    .help("\(linkDown.hostName) · \(linkDown.link.label)").accessibilityHidden(true)
            }
            if let code = tab.root.paneIDs.lazy.compactMap(model.failedCommandExit(paneID:)).first {
                // A symbol plus spoken text; never color alone (FR-SI04).
                Image(systemName: "exclamationmark.circle").font(.system(size: 10))
                    .help(WorkspaceAccessibility.commandFailureText(code))
                    .accessibilityLabel(WorkspaceAccessibility.commandFailureText(code))
            }
            switch TabCapsuleKind.resolve(agentState: agentBadge?.state, program: programBadge, waitingForInput: wait != nil, progressActive: progress != nil) {
            case .agent(let state):
                // FR-AG10: the agent's state as a word and symbol; it outranks the generic Input capsule.
                AgentTabBadge(state: state).help("\(agentBadge?.agent.name ?? ""): \(state.label)")
            case .program(let state, let kind):
                // FR-PS05: the program's own words; its title only in the tooltip.
                ProgramStatusTabBadge(state: state, kind: kind).help(programBadge?.cleanedTitle().map { "\(ProgramStatusShown(state: state, kind: kind).label): \($0)" } ?? "")
            case .input:
                // A word in a capsule, not color alone (FR-T06); the tab's value speaks it.
                Label(L("Input"), systemImage: "keyboard").labelStyle(.titleAndIcon).font(.system(size: 10, weight: .medium)).lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(model.themeColor(.accent).opacity(0.18)))
                    .overlay(Capsule().strokeBorder(model.themeColor(.accent).opacity(0.6), lineWidth: 1))
                    .fixedSize().help(wait?.text ?? "").accessibilityHidden(true)
            case nil:
                EmptyView()
            }
            if let progress {
                // The bar's state in words (FR-T09); the tab's value speaks it.
                Text(progress.visibleText).font(.system(size: 10, weight: .medium)).monospacedDigit().lineLimit(1).fixedSize()
                    .foregroundStyle(progress.state == .error ? Color.red : progress.state == .paused ? Color.orange : model.themeColor(.mutedForeground))
                    .accessibilityHidden(true)
            }
            Button {
                Task { await model.closeTab(tab.id) }
            } label: {
                Image(systemName: "xmark").font(.system(size: 9))
            }
            .buttonStyle(.plain).help(L("Close Tab")).accessibilityLabel(L("Close %@", model.displayTitle(tab)))
        }.foregroundStyle(selected ? model.themeColor(.activeTabForeground) : model.themeColor(.foreground))
            .font(.system(size: 12, weight: selected ? .semibold : .regular)).padding(.horizontal, 14).frame(minWidth: 125, maxWidth: 220).frame(height: 40)
            // The tint sits above the opaque active background, so a selected tab keeps it.
            .background(tab.color.map { $0.swatchColor.opacity(selected ? 0.2 : 0.12) } ?? .clear)
            .background(selected ? model.themeColor(.activeTabBackground) : .clear)
            .overlay(alignment: .top) { tabTopEdge(tab, busy: busy, progress: progress, agentState: agentBadge?.state, programWorking: model.programWorking(tabID: tab.id)) }
            .overlay(alignment: .bottom) {
                // Every tab on a host that's down, selected or not, until its panes are back (FR-RW07).
                if selected || linkDown != nil { Rectangle().fill(linkDown != nil ? Color.red : model.themeColor(.accent)).frame(height: model.increaseContrast ? 3 : 2) }
            }
            .contentShape(Rectangle())
        return
            label
            .modifier(
                DragReorder(
                    id: tab.id, order: model.presentation.visibleTabs.map(\.id), axis: .horizontal, enabled: model.editingTabID != tab.id,
                    marker: model.themeColor(.accent), draggedID: $draggedTabID, dropTargetID: $tabDropTargetID
                ) { await model.moveTab($0, to: $1) }
            )
            .onTapGesture { if model.editingTabID != tab.id { Task { await model.selectTab(tab.id) } } }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(descriptor?.label ?? L("Tab %@", model.displayTitle(tab)))
            .accessibilityValue(value)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
            .accessibilityAction { Task { await model.selectTab(tab.id) } }
            .accessibilityAction(named: L("Rename")) { beginTabRename(tab) }
            .accessibilityAction(named: L("Move Left")) { Task { await model.moveTab(tab.id, offset: -1) } }
            .accessibilityAction(named: L("Move Right")) { Task { await model.moveTab(tab.id, offset: 1) } }
            .contextMenu {
                TabContextMenu(
                    model: model, tab: tab, canMoveLeft: model.presentation.visibleTabs.first?.id != tab.id,
                    canMoveRight: model.presentation.visibleTabs.last?.id != tab.id, separator: model.separatorOverlay,
                    rename: { beginTabRename(tab) }
                ).equatable()
            }
    }

    /// Progress outranks a working agent's thread, then the busy bar, then the color label stripe.
    @ViewBuilder private func tabTopEdge(_ tab: WorkspaceTab, busy: Bool, progress: TerminalProgress?, agentState: AgentState?, programWorking: Bool) -> some View {
        let fill = tab.color?.swatchColor ?? model.themeColor(.accent)
        switch TabTopEdgeKind.resolve(hasProgress: progress != nil, agentState: agentState, programWorking: programWorking, busy: busy, hasLabel: tab.color != nil) {
        case .progress:
            if let progress {
                let barFill =
                    switch progress.state {
                    case .error: Color.red
                    case .paused: Color.orange
                    default: fill
                    }
                TabProgressBar(progress: progress, fill: barFill, animated: !model.reduceMotion).help(L("Progress: %@", progress.visibleText))
            }
        case .agentWorking:
            TabAgentThread(fill: fill, animated: !model.reduceMotion)
        case .busy:
            TabBusyBar(fill: fill, track: tab.color?.swatchColor.opacity(0.3) ?? .clear, animated: !model.reduceMotion)
                .help(tab.color.map { L("Printing output · %@ label", $0.displayName) } ?? L("Printing output"))
        case .label:
            Rectangle().fill(fill).frame(height: 3).help(tab.color.map { L("%@ label", $0.displayName) } ?? "")
        case nil:
            EmptyView()
        }
    }

    private func beginTabRename(_ tab: WorkspaceTab) {
        Task { await model.beginTabRename(tab.id) }
    }
    private func commitTabRename(_ id: UUID) {
        let draft = model.tabRenameDraft
        Task { await model.finishTabRename(id, draft: draft, action: .commit) }
    }
    private func shortcutHelp(_ title: String, _ action: ShortcutAction) -> String {
        model.keyboard.shortcuts[action].map { "\(title) (\($0))" } ?? title
    }

    private var terminalCanvas: some View {
        GeometryReader { geometry in
            if let tab = model.presentation.selectedTab {
                let fullSize = CanvasDimensions.minimum(for: tab.root).fitting(width: geometry.size.width, height: geometry.size.height)
                let visible = model.maximizedPanes[tab.id].map(PaneLayout.pane) ?? tab.root
                let size = CanvasDimensions.minimum(for: visible).fitting(width: geometry.size.width, height: geometry.size.height)
                ScrollView([.horizontal, .vertical]) {
                    PaneTreeView(model: model, layout: visible, activePaneID: tab.activePaneID, tabID: tab.id)
                        .frame(width: size.width, height: size.height)
                }.background(canvasBackground)
                    .onAppear { model.setCanvasSize(fullSize, tabID: tab.id) }
                    .onChange(of: tab.id) { _, _ in model.setCanvasSize(fullSize, tabID: tab.id) }
                    .onChange(of: fullSize) { _, next in model.setCanvasSize(next, tabID: tab.id) }
            } else {
                canvasBackground
            }
        }
    }
    /// Translucent panes paint their own margins and background (FR-TH10); the window's blur is under them.
    @ViewBuilder private var canvasBackground: some View {
        if model.panesTranslucent { Color.clear } else { model.terminalBackground }
    }
    /// Translucent: one blur behind the whole window, so chrome and panes frost the desktop alike (FR-TH10).
    @ViewBuilder private var windowBackground: some View {
        if !model.panesTranslucent {
            model.chromeBackground
        } else if model.effectiveBackgroundBlur {
            BehindWindowBlur()
        } else {
            Color.clear
        }
    }
}

extension TabColor {
    /// Adaptive system colors, so labels stay distinct in light and dark chrome.
    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .gray: .systemGray
        }
    }
    var swatchColor: Color { Color(nsColor: nsColor) }
    /// Menus render symbols as templates and drop their tint; a drawn, non-template image keeps the color.
    /// One image per color: a fresh image on every redraw makes an open menu look changed, which closes it.
    @MainActor var swatchImage: Image { Self.swatchImages[self]! }

    @MainActor private static let swatchImages: [TabColor: Image] = Dictionary(
        uniqueKeysWithValues: allCases.map { label in
            let color = label.nsColor
            let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
                color.setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill(); return true
            }
            image.isTemplate = false
            return (label, Image(nsImage: image))
        })
}

/// Drag reordering of tabs (FR-T10) and spaces (FR-W07): the dragged item takes the target's place, so it lands on
/// the side it comes from, where an accent bar marks it. The payload is the item's UUID and the drop reads it back, so
/// text dragged in from another app, the state a cancelled drag leaves behind, or a tab dropped on a space never moves
/// anything. Off while renaming, so a drag in the name field selects text.
/// The task review (FR-TK06) and project launch (FR-PL06) sheets, apart so the root's modifier chain type-checks.
private struct TaskSheets: ViewModifier {
    @ObservedObject var model: AppWorkspaceModel

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { model.pendingTaskReview }, set: { if $0 == nil, let id = model.pendingTaskReview?.id { model.resolveTaskReview(id, trust: false) } })) {
                TaskReviewView(model: model, review: $0)
            }
            .sheet(item: Binding(get: { model.projectLaunch }, set: { if $0 == nil, let session = model.projectLaunch { model.cancelProjectLaunch(session) } })) {
                ProjectLaunchSheet(model: model, session: $0)
            }
            .sheet(item: $model.agentInstallOffer) { AgentInstallSheet(model: model, offer: $0) }
    }
}

private struct DragReorder: ViewModifier {
    let id: UUID
    let order: [UUID]
    let axis: Axis
    let enabled: Bool
    let marker: Color
    @Binding var draggedID: UUID?
    @Binding var dropTargetID: UUID?
    var onStart: () -> Void = {}
    let move: @MainActor @Sendable (UUID, UUID) async -> Void

    private var edge: Alignment? {
        guard dropTargetID == id, let draggedID, draggedID != id, let from = order.firstIndex(of: draggedID), let to = order.firstIndex(of: id) else { return nil }
        return axis == .horizontal ? (from > to ? .leading : .trailing) : (from > to ? .top : .bottom)
    }

    func body(content: Content) -> some View {
        if enabled {
            content
                .overlay(alignment: edge ?? .center) {
                    if edge != nil {
                        Rectangle().fill(marker).frame(width: axis == .horizontal ? 3 : nil, height: axis == .vertical ? 3 : nil).accessibilityHidden(true)
                    }
                }
                .onDrag {
                    draggedID = id; onStart()
                    return NSItemProvider(object: id.uuidString as NSString)
                }
                .onDrop(of: [.text], delegate: ReorderDropDelegate(targetID: id, draggedID: $draggedID, dropTargetID: $dropTargetID, move: move))
        } else {
            content
        }
    }
}

@MainActor private struct ReorderDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggedID: UUID?
    @Binding var dropTargetID: UUID?
    let move: @MainActor @Sendable (UUID, UUID) async -> Void

    func validateDrop(info: DropInfo) -> Bool { draggedID != nil && info.hasItemsConforming(to: [.text]) }
    func dropEntered(info: DropInfo) { dropTargetID = targetID }
    func dropExited(info: DropInfo) { if dropTargetID == targetID { dropTargetID = nil } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        let dragged = draggedID
        dropTargetID = nil; draggedID = nil
        guard let dragged, let provider = info.itemProviders(for: [.text]).first else { return false }
        let move = move, target = targetID
        // Only the drag this list started: a stale ID from a cancelled drag plus foreign UUID text never moves anything.
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let id = (object as? NSString).flatMap({ UUID(uuidString: $0 as String) }), id == dragged else { return }
            Task { @MainActor in await move(id, target) }
        }
        return true
    }
}

/// The tab's context menu. Equatable on what it shows, so a busy tab redrawing every second (FR-T05) leaves an
/// open menu alone instead of rebuilding and closing it.
private struct TabContextMenu: View, Equatable {
    let model: AppWorkspaceModel
    let tab: WorkspaceTab
    let canMoveLeft: Bool
    let canMoveRight: Bool
    let separator: Color
    let rename: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tab.id == rhs.tab.id && lhs.tab.color == rhs.tab.color && lhs.canMoveLeft == rhs.canMoveLeft && lhs.canMoveRight == rhs.canMoveRight
            && lhs.separator == rhs.separator
    }

    var body: some View {
        Button(L("Rename…"), action: rename)
        Picker(L("Color"), selection: Binding(get: { tab.color }, set: { color in Task { await model.setTabColor(tab.id, color: color) } })) {
            Text(L("None")).tag(TabColor?.none)
            ForEach(TabColor.allCases, id: \.self) { color in
                Label {
                    Text(color.displayName)
                } icon: {
                    color.swatchImage
                }.tag(TabColor?.some(color))
            }
        }
        Button(L("Duplicate Tab")) { Task { await model.createTab(spaceID: tab.spaceID, duplicate: tab.id) } }
        Button(L("Move Left")) { Task { await model.moveTab(tab.id, offset: -1) } }.disabled(!canMoveLeft)
        Button(L("Move Right")) { Task { await model.moveTab(tab.id, offset: 1) } }.disabled(!canMoveRight)
        Divider().overlay(separator)
        Button(L("Close Tab…")) { Task { await model.closeTab(tab.id) } }
    }
}

/// A tab's top edge filling and unfilling while its panes print output (FR-T05). Static under Reduce Motion.
/// The app icon's prompt mark (geometry from `Design/AppIcon/Trellis-small.svg`, 824-unit
/// canvas) with a terminal-style blinking cursor block.
private struct TrellisLogoMark: View {
    let blinks: Bool
    private static let green = Color(red: 0x9C / 255, green: 1, blue: 0x62 / 255)

    var body: some View {
        if blinks {
            TimelineView(.periodic(from: .now, by: 0.53)) { context in
                mark(cursorVisible: Int(context.date.timeIntervalSinceReferenceDate / 0.53).isMultiple(of: 2))
            }
        } else {
            mark(cursorVisible: true)
        }
    }

    private func mark(cursorVisible: Bool) -> some View {
        GeometryReader { geometry in
            let s = min(geometry.size.width, geometry.size.height) / 824
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 185 * s, style: .continuous).fill(Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x17 / 255))
                RoundedRectangle(cornerRadius: 130 * s, style: .continuous).fill(Color(red: 0x02 / 255, green: 0x03 / 255, blue: 0x02 / 255))
                    .frame(width: 684 * s, height: 684 * s).offset(x: 70 * s, y: 70 * s)
                Path { path in
                    path.move(to: CGPoint(x: 200 * s, y: 300 * s)); path.addLine(to: CGPoint(x: 370 * s, y: 412 * s)); path.addLine(to: CGPoint(x: 200 * s, y: 524 * s))
                }
                .stroke(Self.green, style: StrokeStyle(lineWidth: 86 * s, lineCap: .round, lineJoin: .round))
                .shadow(color: Self.green.opacity(0.6), radius: 22 * s)
                RoundedRectangle(cornerRadius: 10 * s).fill(Self.green).frame(width: 170 * s, height: 280 * s).offset(x: 440 * s, y: 272 * s)
                    .shadow(color: Self.green.opacity(0.6), radius: 22 * s).opacity(cursorVisible ? 1 : 0)
            }
            .frame(width: 824 * s, height: 824 * s)
        }
        .accessibilityElement().accessibilityLabel("Trellis").accessibilityAddTraits(.isImage)
    }
}

private struct TabBusyBar: View {
    let fill: Color
    let track: Color
    let animated: Bool
    @State private var filled = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                track
                fill.frame(width: animated ? geometry.size.width * (filled ? 1 : 0.08) : geometry.size.width)
            }
        }
        .frame(height: 3)
        .onAppear { start(animated) }
        .onChange(of: animated) { _, next in start(next) }
    }

    private func start(_ animated: Bool) {
        filled = false
        guard animated else { return }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { filled = true }
    }
}

/// A working agent along the tab's top edge (FR-AG10): a light sweeps over a faint track, or a full bar under Reduce Motion.
/// Taller than the bar only so its glow shows inside the tab; it takes no clicks, and the icon carries the tooltip.
private struct TabAgentThread: View {
    let fill: Color
    let animated: Bool
    @State private var swept = false

    var body: some View {
        GeometryReader { geometry in
            let comet = geometry.size.width * 0.4
            ZStack(alignment: .leading) {
                fill.opacity(0.18)
                if animated {
                    LinearGradient(stops: [.init(color: fill.opacity(0), location: 0), .init(color: fill, location: 0.7), .init(color: .white, location: 1)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: comet).shadow(color: fill, radius: 3)
                        .offset(x: swept ? geometry.size.width : -comet)
                } else {
                    fill
                }
            }
            .frame(height: 3)
        }
        .frame(height: 9, alignment: .top).clipped().allowsHitTesting(false)
        .onAppear { start(animated) }
        .onChange(of: animated) { _, next in start(next) }
    }

    private func start(_ animated: Bool) {
        swept = false
        guard animated else { return }
        withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: false)) { swept = true }
    }
}

/// OSC 9;4 progress along the tab's top edge (FR-T09). Indeterminate sweeps, or fills statically under Reduce Motion.
private struct TabProgressBar: View {
    let progress: TerminalProgress
    let fill: Color
    let animated: Bool
    @State private var swept = false

    private var sweeping: Bool { animated && progress.state == .indeterminate }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                fill.opacity(0.25)
                if sweeping {
                    fill.frame(width: geometry.size.width * 0.3).offset(x: swept ? geometry.size.width * 0.7 : 0)
                } else {
                    fill.frame(width: geometry.size.width * CGFloat(progress.state == .indeterminate ? 100 : progress.percent ?? 100) / 100)
                }
            }
        }
        .frame(height: 3).clipped()
        .onAppear { start(sweeping) }
        .onChange(of: sweeping) { _, next in start(next) }
    }

    private func start(_ sweeping: Bool) {
        swept = false
        guard sweeping else { return }
        withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { swept = true }
    }
}

/// Shared by the expanded row and the collapsed tile so both expose the same
/// VoiceOver description and space commands.
private struct SpaceItemActions: ViewModifier {
    let space: Space
    let descriptor: AccessibilityDescriptor?
    let selected: Bool
    @ObservedObject var model: AppWorkspaceModel
    let rename: (Space) -> Void

    /// FR-RW16: VoiceOver hears the host and its link, for example "build-box, Disconnected".
    private var value: String {
        guard let host = space.remoteHostID else { return descriptor?.value ?? "" }
        let state = model.remoteLinks[host] ?? .disconnected(nil)
        let link = ["\(model.remoteHostName(host)), \(state.label)", state.detail].compactMap { $0 }.joined(separator: ". ")
        return [descriptor?.value, link].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var canReconnect: Bool {
        guard let host = space.remoteHostID else { return false }
        return !(model.remoteLinks[host] ?? .disconnected(nil)).isUp
    }

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(descriptor?.label ?? space.name)
            .accessibilityValue(value)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityAction(named: L("Retry Now")) { if canReconnect, let host = space.remoteHostID { model.remoteReconnector.retryNow(host) } }
            .accessibilityAction(named: L("Reconnect")) { if canReconnect, let host = space.remoteHostID { Task { await model.reconnectRemote(hostID: host) } } }
            .accessibilityAction(named: L("Rename")) { rename(space) }
            .accessibilityAction(named: L("Move Up")) { Task { await model.moveSpace(space.id, offset: -1) } }
            .accessibilityAction(named: L("Move Down")) { Task { await model.moveSpace(space.id, offset: 1) } }
            .contextMenu {
                if let host = space.remoteHostID {
                    // Retry Now never prompts; Reconnect… lets ssh ask for a password or a host-key decision (FR-RW07).
                    Button(L("Retry Now")) { model.remoteReconnector.retryNow(host) }.disabled(!canReconnect)
                    Button(L("Reconnect to %@…", model.remoteHostName(host))) { Task { await model.reconnectRemote(hostID: host) } }.disabled(!canReconnect)
                    Divider().overlay(model.separatorOverlay)
                }
                Button(L("Rename…")) { rename(space) }
                Button(L("Move Up")) { Task { await model.moveSpace(space.id, offset: -1) } }
                    .disabled(model.snapshot.spaces.first?.id == space.id)
                Button(L("Move Down")) { Task { await model.moveSpace(space.id, offset: 1) } }
                    .disabled(model.snapshot.spaces.last?.id == space.id)
                Divider().overlay(model.separatorOverlay)
                Button(L("Delete Space…"), role: .destructive) { Task { await model.deleteSpace(space.id) } }
            }
    }
}

/// Hovering a rail tile opens a card of the space's tabs (FR-W06). A short grace lets the
/// pointer cross from the tile into the card without closing it.
private struct SpaceHoverPreview: ViewModifier {
    let space: Space
    @ObservedObject var model: AppWorkspaceModel
    let dragStarts: Int
    @State private var presented = false
    @State private var overTile = false
    @State private var overCard = false
    @State private var pending: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover {
                overTile = $0; schedule()
            }
            .accessibilityAction(named: L("Show Tabs")) { presented = true }
            // Not `.popover`: a transient popover swallows the click that dismisses it, so tabs, Settings and Hosts
            // ignored the first click while a card was up.
            .background(PassThroughPopoverAnchor(presented: $presented, edge: .maxX, content: AnyView(card)))
            // A card dismissed by an outside click may never report the pointer leaving it.
            .onChange(of: presented) { _, shown in if !shown { overCard = false } }
            .onChange(of: model.sidebarCollapsed) { _, _ in close() }
            // Dragging a space (FR-W07) closes the card and drops a pending open, so it never pops up mid-drag.
            .onChange(of: dragStarts) { _, _ in close() }
            // The card is its own window, so it would stay above the lock screen with the space's tab names (FR-LK02).
            .onChange(of: model.isLocked) { _, locked in if locked { close() } }
            .onDisappear { close() }
    }

    private var card: some View {
        SpaceTabsPreviewCard(space: space, model: model) { tabID in
            close()
            Task { await model.selectSpaceTab(spaceID: space.id, tabID: tabID) }
        }
        .onHover {
            overCard = $0; schedule()
        }
    }

    private func schedule() {
        pending?.cancel()
        let open = overTile || overCard
        guard open != presented else { return }
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(open ? 400 : 250))
            guard !Task.isCancelled, (overTile || overCard) == open else { return }
            presented = open
        }
    }

    private func close() {
        pending?.cancel(); pending = nil
        overTile = false; overCard = false; presented = false
    }
}

private struct SpaceTabsPreviewCard: View {
    let space: Space
    @ObservedObject var model: AppWorkspaceModel
    let select: (UUID) -> Void

    var body: some View {
        let tabs = model.tabPreviews(spaceID: space.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(space.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 12)
                Text(tabs.count == 1 ? L("1 tab") : L("%d tabs", tabs.count)).font(.system(size: 10)).foregroundStyle(model.themeColor(.mutedForeground))
            }.padding(.horizontal, 6).padding(.bottom, 4).accessibilityElement(children: .combine)
            ForEach(tabs) { tab in
                Button {
                    select(tab.id)
                } label: {
                    row(tab)
                }.buttonStyle(.plain)
                    .accessibilityLabel(Self.spoken(tab)).accessibilityAddTraits(tab.isActive ? [.isSelected] : [])
            }
        }
        .padding(10).frame(width: 280, alignment: .leading)
        .foregroundStyle(model.themeColor(.foreground))
        .background(model.themeColor(.surface))
        .accessibilityElement(children: .contain).accessibilityLabel(L("Tabs in %@", space.name))
    }

    private func row(_ tab: SpaceTabPreview) -> some View {
        HStack(spacing: 6) {
            // The active tab is marked by a chevron and weight, never color alone.
            Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).opacity(tab.isActive ? 1 : 0)
            Circle().fill(tab.color?.swatchColor ?? .clear).frame(width: 7, height: 7)
            if let agent = tab.agent { AgentIconView(icon: agent.icon, directory: tab.agentIconDirectory).accessibilityHidden(true) }
            Text(tab.title).lineLimit(1).fontWeight(tab.isActive ? .semibold : .regular)
            Spacer(minLength: 8)
            if tab.paneCount > 1 { Text(L("%d panes", tab.paneCount)).foregroundStyle(model.themeColor(.mutedForeground)) }
            if let code = tab.failedCommandExit { Label(L("exit %d", Int(code)), systemImage: "exclamationmark.circle").labelStyle(.titleAndIcon) }
            if tab.hasExitedSession { Label(L("Exited"), systemImage: "stop.circle").labelStyle(.titleAndIcon) }
            // A working agent reads as busy, like any tab printing output; only states that need a look get a capsule.
            if tab.agentState == .working {
                BusyLabel(color: model.themeColor(.accent))
            } else if let state = tab.agentState {
                AgentTabBadge(state: state)
            } else if let wait = tab.inputWait {
                Label(wait == .password ? L("Password") : L("Input"), systemImage: "keyboard").labelStyle(.titleAndIcon)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(model.themeColor(.accent).opacity(0.18)))
            } else if let progress = tab.progress {
                Label(progress.visibleText, systemImage: progress.state == .error ? "exclamationmark.triangle" : "chart.bar.fill").labelStyle(.titleAndIcon)
                    .monospacedDigit()
            } else if tab.isBusy {
                BusyLabel(color: model.themeColor(.accent))
            }
        }
        .font(.system(size: 11)).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 5)
        .background(tab.isActive ? model.sidebarSelectionBackground : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }

    static func spoken(_ tab: SpaceTabPreview) -> String {
        var parts = [L("Tab %@", tab.title)]
        if tab.isActive { parts.append(L("active")) }
        if let color = tab.color { parts.append(L("%@ label", color.displayName.lowercased())) }
        if tab.paneCount > 1 { parts.append(L("%d panes", tab.paneCount)) }
        if let code = tab.failedCommandExit { parts.append(WorkspaceAccessibility.commandFailureText(code)) }
        if tab.hasExitedSession { parts.append(L("a session exited")) }
        if let name = tab.agentStateName, let state = tab.agentState {
            parts.append("\(name) \(state.spokenText)")
        } else if let wait = tab.inputWait {
            parts.append(wait.text.lowercased())
        } else if let progress = tab.progress {
            parts.append(progress.spokenText)
        } else if tab.isBusy {
            parts.append(L("output in progress"))
        }
        return parts.joined(separator: ", ")
    }
}

struct NativeTerminalSurface: NSViewRepresentable {
    let terminal: NativeTerminal
    var isFocused = true
    @Environment(\.terminalRowsHeld) private var rowsHeld
    func makeNSView(context: Context) -> TerminalContainerView {
        let container = TerminalContainerView()
        container.native = terminal
        container.display(terminal.view, focused: isFocused)
        return container
    }
    func updateNSView(_ view: TerminalContainerView, context: Context) {
        view.holdRows(rowsHeld)
        view.native = terminal
        view.display(terminal.view, focused: isFocused)
    }
}

/// True under a split whose top/bottom divider is being dragged: terminals keep their rows where they are (FR-P02).
private struct TerminalRowsHeldKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var terminalRowsHeld: Bool {
        get { self[TerminalRowsHeldKey.self] }
        set { self[TerminalRowsHeldKey.self] = newValue }
    }
}

/// SwiftUI retains representables across selection changes. Keep a stable host,
/// but explicitly replace its terminal so input always reaches the selected pane.
final class TerminalContainerView: NSView {
    private var wasFocused = false
    private var desiredTerminal: NSView?
    /// The hosted terminal's model, for a viewer's grid (FR-MC21).
    weak var native: NativeTerminal?
    /// The strips above and below the rows, painted with the terminal's background: under a translucent background
    /// (FR-TH10) nothing else paints them, so they would show as lighter bands.
    let gapAbove = NSView(), gapBelow = NSView()
    private var gaps: [NSView] { [gapAbove, gapBelow] }
    private var backgroundObservation: NSKeyValueObservation?
    private var hostedTerminal: NSView? { subviews.first { view in !gaps.contains { $0 === view } } }

    /// The strip above the rows while a divider drag changes the height. Centering the rows at every step would slide
    /// the text down by up to half a row and snap it back at each new row; the strip is frozen until the drag ends.
    private var heldAbove: CGFloat?

    func holdRows(_ held: Bool) {
        guard held != (heldAbove != nil) else { return }
        heldAbove = held ? (gapAbove.isHidden ? 0 : gapAbove.frame.height) : nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        gaps.forEach { $0.isHidden = true }
        guard let terminal = hostedTerminal else { return }
        let above = heldAbove.map { min($0, bounds.height) }
        let room = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height - (above ?? 0))
        if native?.view === terminal, let size = native?.viewerFrameSize(inPane: room.size) {
            // FR-MC21: a viewer's grid, from the top left like the viewer's own screen; the rest of the pane stays empty.
            // The frame is set once and doesn't follow the pane: passing through the pane's own grid would resize the
            // program, and the viewer's mirror, twice at every layout.
            terminal.autoresizingMask = []
            terminal.frame = NSRect(x: room.minX, y: room.maxY - size.height, width: size.width, height: size.height)
            gapBelow.frame = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(0, terminal.frame.minY - bounds.minY))
            gapBelow.isHidden = gapBelow.frame.height <= 0
            paintRowGaps()
            return
        }
        terminal.autoresizingMask = [.width, .height]
        terminal.frame = room
        guard let grid = terminal as? TerminalView else { return }
        let gridHeight = grid.getOptimalFrameSize().height
        guard gridHeight > 0, gridHeight <= room.height else { return }
        // Whole rows only, with the remainder of a row split evenly above and below them, so the top and bottom
        // padding always match. A tiny rounding allowance prevents floating-point division from dropping the final row.
        let height = min(room.height, gridHeight + 0.001)
        let below = above == nil ? ((room.height - height) / 2).rounded(.down) : room.height - height
        terminal.frame = NSRect(x: bounds.minX, y: bounds.minY + below, width: bounds.width, height: height)
        gapBelow.frame = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: below)
        gapAbove.frame = NSRect(x: bounds.minX, y: terminal.frame.maxY, width: bounds.width, height: max(0, bounds.maxY - terminal.frame.maxY))
        gaps.forEach { $0.isHidden = $0.frame.height <= 0 }
        paintRowGaps()
    }
    private func attach(_ terminal: NSView) {
        subviews.forEach { $0.removeFromSuperview() }
        // Under a viewer's grid (FR-MC21) the terminal keeps its size until `layout` places it.
        if native?.view !== terminal || native?.viewerGrid == nil {
            terminal.frame = bounds
            terminal.autoresizingMask = [.width, .height]
        }
        addSubview(terminal)
        gaps.forEach { addSubview($0) }
        // Themes, previews, opacity and OSC 11 all set the grid's layer background; follow them.
        terminal.wantsLayer = true
        backgroundObservation = terminal.layer?.observe(\.backgroundColor) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.paintRowGaps() }
        }
    }
    private func paintRowGaps() {
        guard let grid = hostedTerminal as? TerminalView else { return }
        for gap in gaps {
            gap.wantsLayer = true
            // The native color carries the opacity; the grid's own layer is clear while Metal draws.
            gap.layer?.backgroundColor = grid.nativeBackgroundColor.cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reconcileAfterTreeUpdate()
    }

    func display(_ terminal: NSView, focused: Bool = true) {
        desiredTerminal = terminal
        let changed = subviews.first !== terminal
        if changed { attach(terminal) }
        if focused && (changed || !wasFocused) {
            DispatchQueue.main.async { [weak self, weak terminal] in
                guard let self, let terminal, self.wasFocused, terminal.superview === self,
                    self.window?.isKeyWindow == true
                else { return }
                self.window?.makeFirstResponder(terminal)
            }
        }
        wasFocused = focused
        needsLayout = true
        reconcileAfterTreeUpdate()
    }

    private func reconcileAfterTreeUpdate() {
        // Collapsing a recursive SwiftUI split replaces several representable
        // hosts in one transaction. An old host can update after the new host
        // and temporarily reclaim its cached terminal. Reattach only from the
        // surviving native host once that transaction has finished.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, let terminal = self.desiredTerminal else { return }
            if terminal.superview !== self {
                self.attach(terminal)
                self.needsLayout = true
                if self.wasFocused, self.window?.isKeyWindow == true {
                    self.window?.makeFirstResponder(terminal)
                }
            }
        }
    }
}

public struct LaunchSettingsView: View {
    @ObservedObject private var model: AppWorkspaceModel
    @State private var shell: String
    @State private var directory: String
    @State private var message = ""
    @State private var saving = false
    @State private var customShell: Bool
    @State private var scrollbackLines: Int
    private let shells: [ShellOption]
    private static let customTag = ""
    public init(model: AppWorkspaceModel) {
        self.model = model
        let shells = ShellCatalog.options(current: model.defaultShell)
        self.shells = shells
        _shell = State(initialValue: model.defaultShell)
        _directory = State(initialValue: model.defaultDirectory)
        _customShell = State(initialValue: !shells.contains { $0.path == model.defaultShell })
        _scrollbackLines = State(initialValue: model.appearance.scrollbackLines)
    }
    /// GPU rendering (FR-TX05) and notifications (FR-T08, FR-SI08) are saved with the appearance settings
    /// but apply at once, like the other toggles here.
    private func appearanceSetting<Value>(_ keyPath: WritableKeyPath<AppearanceSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.appearance[keyPath: keyPath] },
            set: { value in
                var settings = model.appearance
                settings[keyPath: keyPath] = value
                _ = model.applyAppearance(settings)
            })
    }
    private var shellSelection: Binding<String> {
        Binding(
            get: { customShell ? Self.customTag : shell },
            set: { selected in
                customShell = selected == Self.customTag
                if !customShell { shell = selected }
            })
    }
    /// Spoken and visible, not color-only: whether the chosen shell gets integration (FR-SI01).
    private var integrationNote: String {
        let name = (shell as NSString).lastPathComponent
        guard ShellIntegrationKind(executable: shell) != nil else {
            return name.isEmpty
                ? L("This shell has no shell integration: Trellis won't track its directory or commands.")
                : L("%@ has no shell integration: Trellis won't track its directory or commands.", name)
        }
        return model.shellIntegrationEnabled ? L("%@ supports shell integration.", name) : L("%@ supports shell integration; it's turned off below.", name)
    }
    /// Spoken and visible: when the chosen prompt takes effect, or why it can't (FR-SI10).
    private var promptHelp: String {
        guard model.shellIntegrationEnabled else { return L("Needs shell integration, which is turned off above.") }
        guard ShellIntegrationKind(executable: shell) != nil else { return L("Needs zsh, bash or fish; this shell keeps its own prompt.") }
        return model.appearance.shellPrompt == .none
            ? L("Your shell's own prompt, from your dotfiles.")
            : L("For new sessions, including remote workspaces. Replaces the prompt your dotfiles set; your dotfiles aren't edited.")
    }
    private var stopSessionsHelp: String {
        model.keepSessionsRunning
            ? L("Sessions run in a background helper: they keep running when you quit, close the window or Trellis stops unexpectedly, and reconnect next time. Logging out or restarting ends them.")
            : L("Quitting or closing the window stops every session. Sessions still survive if Trellis stops unexpectedly.")
    }
    private var clipboardHelp: String {
        switch model.appearance.clipboardWriteAccess {
        case .off: L("Programs can't set the clipboard (OSC 52). Selecting text and ⌘C always work.")
        case .ssh:
            L("Programs on remote hosts (saved hosts, remote workspaces and ssh or mosh sessions) can replace what you copied, as Claude Code, tmux and Neovim do over SSH. They can never read it.")
        // Spoken and visible, not color-only: the risk is in the words.
        case .everywhere:
            L("Risk: any output, including a file you cat or a page you curl, can silently replace what you copied. Check what you paste. Programs can never read the clipboard.")
        }
    }
    public var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("Shell")) {
                    Picker(selection: shellSelection) {
                        ForEach(shells) { option in
                            Text(option.integration == nil ? "\(option.name)  —  \(option.path)" : L("%1$@  —  %2$@  ·  Shell integration", option.name, option.path))
                                .tag(option.path)
                        }
                        Divider()
                        Text(L("Other…")).tag(Self.customTag)
                    } label: {
                        SettingsLabel(L("Shell"), help: integrationNote)
                    }
                    .accessibilityIdentifier("settings.shell")
                    if customShell {
                        TextField(L("Shell executable"), text: $shell).accessibilityIdentifier("settings.shellPath")
                    }
                    LabeledContent {
                        TextField(L("Working directory"), text: $directory).labelsHidden().frame(maxWidth: 260)
                    } label: {
                        SettingsLabel(L("Working directory"), help: L("For new local sessions. Use an absolute path."))
                    }
                    Toggle(isOn: Binding(get: { model.shellIntegrationEnabled }, set: { model.setShellIntegrationEnabled($0) })) {
                        SettingsLabel(
                            L("Shell integration (zsh, bash, fish)"), help: L("Tracks the directory, commands and prompts without editing your dotfiles. For new sessions."))
                    }
                    .accessibilityIdentifier("settings.shellIntegration")
                    Picker(selection: appearanceSetting(\.shellPrompt)) {
                        Text(ShellPromptPreset.none.displayName).tag(ShellPromptPreset.none)
                        Divider()
                        ForEach(ShellPromptPreset.allCases.filter { $0 != .none }, id: \.self) { Text($0.displayName).tag($0) }
                    } label: {
                        SettingsLabel(L("Prompt"), help: promptHelp)
                    }
                    .disabled(!model.shellIntegrationEnabled).accessibilityIdentifier("settings.shellPrompt")
                    if model.shellIntegrationEnabled, model.appearance.shellPrompt != .none {
                        ShellPromptPreview(preset: model.appearance.shellPrompt, theme: model.effectiveTheme, appearance: model.appearance)
                    }
                    Toggle(isOn: Binding(get: { model.directoryHistoryEnabled }, set: { model.setDirectoryHistoryEnabled($0) })) {
                        SettingsLabel(
                            L("Remember directories"),
                            help: L("Lists where your shells have been under Jump to Directory (⌘J). Kept on this Mac; system, credential and network folders are skipped."))
                    }
                    .accessibilityIdentifier("settings.directoryHistory")
                    LabeledContent {
                        // Always enabled: a backup or set-aside copy can hold paths while the list is empty (FR-DJ08).
                        Button(L("Clear Directory History…")) { Task { await model.clearDirectoryHistory() } }
                            .accessibilityIdentifier("settings.clearDirectoryHistory")
                    } label: {
                        SettingsLabel(L("Directory history"), help: L("Removes every remembered directory from Jump to Directory."))
                    }
                }
                Section(L("Output")) {
                    LabeledContent {
                        TextField(L("Scrollback lines (0–50,000)"), value: $scrollbackLines, format: .number.grouping(.never))
                            .labelsHidden().multilineTextAlignment(.trailing).frame(maxWidth: 100)
                            .accessibilityIdentifier("settings.scrollbackLines")
                    } label: {
                        SettingsLabel(L("Scrollback lines (0–50,000)"), help: L("For every pane, up to 16 MiB of text. Lowering it drops older output."))
                    }
                    Toggle(isOn: appearanceSetting(\.gpuRendering)) {
                        SettingsLabel(L("GPU rendering (Metal)"), help: L("Draws terminals with Metal, or with the CPU if Metal fails."))
                    }
                    .accessibilityIdentifier("settings.gpuRendering")
                }
                Section(L("When Trellis quits")) {
                    Toggle(isOn: Binding(get: { !model.keepSessionsRunning }, set: { model.setKeepSessionsRunning(!$0) })) {
                        SettingsLabel(L("Stop sessions when Trellis quits"), help: stopSessionsHelp)
                    }
                    .accessibilityIdentifier("settings.stopSessionsOnQuit")
                    if model.sessionDefaultNoticePending {
                        SettingsNote(text: L("New: sessions now keep running after quit by default. Turn this on to stop them when Trellis quits."))
                            .accessibilityIdentifier("settings.sessionDefaultNotice")
                            .onDisappear { model.dismissSessionDefaultNotice() }
                    }
                    Toggle(isOn: Binding(get: { model.restoreScrollback }, set: { model.setRestoreScrollback($0) })) {
                        SettingsLabel(
                            L("Restore scrollback after quit"),
                            help: L("Shows each pane's last output after relaunch. Saved unencrypted; secrets are removed on a best-effort basis."))
                    }
                    .accessibilityIdentifier("settings.restoreScrollback")
                    Picker(selection: Binding(get: { model.saveBudgetMegabytesPerHour }, set: { model.setSaveBudget(megabytesPerHour: $0) })) {
                        ForEach(WorkspaceWriteBudget.choices, id: \.self) { Text(L("Up to %d MB per hour", $0)).tag($0) }
                    } label: {
                        SettingsLabel(
                            L("Workspace disk writes"),
                            help: model.savesThrottled
                                ? L("Limit reached: changes are now saved together every 5 minutes. Quit and ⌘S still save at once.")
                                : L("Past this, changes to spaces, tabs and settings are saved together every 5 minutes instead of right away."))
                    }
                    .accessibilityIdentifier("settings.saveBudget")
                }
                Section(L("Notifications and clipboard")) {
                    Toggle(isOn: appearanceSetting(\.desktopNotifications)) {
                        SettingsLabel(L("Desktop notifications"), help: L("Shows notifications from programs (OSC 9, 777, 99) when you aren’t looking at their pane."))
                    }
                    .accessibilityIdentifier("settings.desktopNotifications")
                    Picker(selection: appearanceSetting(\.commandFinishedNotificationSeconds)) {
                        ForEach(AppearanceSettings.commandFinishedNotificationChoices, id: \.self) { Text($0 == 0 ? L("Off") : L("After %d s", $0)).tag($0) }
                    } label: {
                        SettingsLabel(
                            L("Notify when a command finishes"),
                            help: L("With shell integration, a long command notifies when it finishes out of view. Only the program name is shown, never the command line."))
                    }
                    .disabled(!model.appearance.desktopNotifications).accessibilityIdentifier("settings.commandFinishedNotification")
                    Picker(selection: appearanceSetting(\.clipboardWriteAccess)) {
                        ForEach(ClipboardWriteAccess.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    } label: {
                        SettingsLabel(
                            L("Programs can copy to the clipboard"), help: clipboardHelp,
                            helpColor: model.appearance.clipboardWriteAccess == .everywhere ? model.themeColor(.warning) : nil)
                    }
                    .accessibilityIdentifier("settings.clipboardWriteAccess")
                }
                Section(L("SSH hosts")) {
                    Toggle(isOn: appearanceSetting(\.newHostsRequirePostQuantum)) {
                        SettingsLabel(
                            L("New SSH hosts require safe connections"),
                            help: L("Hosts you add from now on start with post-quantum key exchange required. Saved hosts keep their own setting, which you can change in the host library."))
                    }
                    .accessibilityIdentifier("settings.newHostsRequirePostQuantum")
                }
            }
            .settingsFormStyle()
            SettingsFooter(message: message.isEmpty ? nil : message) {
                Button(L("Save")) {
                    guard (0...50_000).contains(scrollbackLines) else { message = L("Use 0–50,000 scrollback lines."); return }
                    saving = true
                    Task {
                        // Nothing is saved unless the shell and directory are valid.
                        var saved = await model.saveLaunchSettings(shell: shell, directory: directory)
                        if saved {
                            var settings = model.appearance
                            settings.scrollbackLines = scrollbackLines
                            saved = model.applyAppearance(settings)
                        }
                        message = saved ? L("Saved.") : L("Check that the shell is executable and the directory is accessible.")
                        saving = false
                    }
                }
                .disabled(saving)
            }
        }
        .onChange(of: model.appearance.scrollbackLines) { _, value in scrollbackLines = value }
    }
}

/// The right sidebar's width (FR-SB03), outside the root view's state so each drag step invalidates only its two observers.
@MainActor final class SidebarLayout: ObservableObject {
    static let widths: ClosedRange<CGFloat> = 280...640
    @Published private(set) var width: CGFloat = 380
    func setWidth(_ value: CGFloat) {
        let next = min(max(value.rounded(), Self.widths.lowerBound), Self.widths.upperBound)
        if next != width { width = next }
    }
}

private struct SidebarWidthFrame: ViewModifier {
    @ObservedObject var layout: SidebarLayout
    func body(content: Content) -> some View { content.frame(width: layout.width) }
}

/// Drag to resize the sidebar, whichever view it shows; the canvas takes the rest, so split minimums follow (FR-SB03).
private struct SidebarResizeHandle: View {
    @ObservedObject var model: AppWorkspaceModel
    @ObservedObject var layout: SidebarLayout
    @State private var dragStart: CGFloat?
    /// Whether the resize cursor is pushed, so it is popped exactly once, also when the panel closes under the mouse.
    @State private var cursorPushed = false

    var body: some View {
        // A 1-point line, like the other dividers, with a wider invisible grab area over its neighbors.
        Color.clear.frame(width: 7).overlay(model.themeColor(.border).frame(width: 1)).contentShape(Rectangle()).padding(.horizontal, -3).zIndex(1)
            .onHover { inside in
                guard inside != cursorPushed else { return }
                cursorPushed = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear { if cursorPushed { cursorPushed = false; NSCursor.pop() } }
            .gesture(
                // Global: the handle moves with the width, so a local translation would chase itself and jitter.
                DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                    let start = dragStart ?? layout.width
                    dragStart = start
                    layout.setWidth(start - value.translation.width)
                }.onEnded { _ in dragStart = nil }
            )
            .accessibilityElement().accessibilityLabel(L("Sidebar width")).accessibilityValue(L("%d points", Int(layout.width)))
            .accessibilityAdjustableAction { direction in layout.setWidth(layout.width + (direction == .increment ? 20 : -20)) }
    }
}
