import SwiftUI
import TrellisLink

/// The app's frame (MC-16): a stack on iPhone and in a narrow iPad window; on a wide iPad, Macs, spaces and tabs on the
/// left and the selected pane's terminal on the right. Both read the same `AppModel.path`, so changing width keeps the
/// selected pane.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var model = model
        if sizeClass == .regular {
            NavigationSplitView {
                NavigationStack(path: sidebarPath) { MacsView().appRoutes() }
            } detail: {
                if case .terminal(let mac, let pane)? = model.path.last {
                    NavigationStack { TerminalScreen(macID: mac, paneID: pane).id(pane) }
                } else {
                    ContentUnavailableView("No tab selected", systemImage: "terminal", description: Text("Choose a tab or pane to see its terminal here."))
                }
            }
        } else {
            NavigationStack(path: $model.path) { MacsView().appRoutes() }
        }
    }

    /// The sidebar's part of the path; the terminal stays selected while its Mac is still open there.
    private var sidebarPath: Binding<[Route]> {
        Binding(
            get: { model.path.filter { !$0.isTerminal } },
            set: { next in
                guard case .terminal(let mac, _)? = model.path.last(where: \.isTerminal), next.contains(.mac(mac)) else { model.path = next; return }
                model.path = next + [model.path.last(where: \.isTerminal)!]
            })
    }
}

extension View {
    func appRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .mac(let mac): SpacesView(macID: mac)
            case .macInfo(let mac): MacDetailView(id: mac)
            case .space(let mac, let space): SpaceView(macID: mac, spaceID: space)
            case .terminal(let mac, let pane): TerminalScreen(macID: mac, paneID: pane)
            }
        }
    }
}

/// **Spaces** (MC-11): every space in scope in the Mac's order, with a **Needs you** section above them.
struct SpacesView: View {
    let macID: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let entry = model.entry(macID)
        let workspace = model.workspace(macID)
        let live = workspace?.live ?? false
        List {
            if let entry, let banner = LinkWords.banner(entry) { Section { OfflineBanner(title: banner.title, detail: banner.detail) } }
            if let problem = workspace?.loadProblem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
            if let spaces = workspace?.model {
                if !spaces.needsYou.isEmpty {
                    Section {
                        ForEach(spaces.needsYou) { pane in
                            Button {
                                model.openTerminal(mac: macID, pane: pane.id)
                            } label: {
                                PaneRow(pane: pane, title: spaces.tab(pane.tabID)?.title ?? "Tab", place: spaces.space(pane.spaceID)?.name ?? "", live: live, showsChevron: true)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text(live ? "Needs you" : "Needed you")
                    }
                }
                Section("Spaces") {
                    if spaces.spaces.isEmpty { Text("No spaces this device can see.").foregroundStyle(.secondary) }
                    ForEach(spaces.spaces) { space in
                        NavigationLink(value: Route.space(mac: macID, space: space.id)) { SpaceRow(space: space, live: live) }
                    }
                }
            } else if workspace?.loadProblem == nil {
                Section {
                    if case .connected? = entry?.state {
                        ProgressView("Loading spaces…")
                    } else {
                        Text("Spaces show here once your Mac is connected.").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(entry.map { LinkWords.name($0.mac) } ?? "Mac")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: Route.macInfo(macID)) { Label("Mac details", systemImage: "info.circle") }
            }
        }
        .refreshable { workspace?.refresh() }
    }
}

/// **Space** (MC-11): the space's tabs in order; a split tab lists its panes under it. A tab opens its focused pane.
struct SpaceView: View {
    let macID: String
    let spaceID: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let workspace = model.workspace(macID)
        let live = workspace?.live ?? false
        Group {
            if let space = workspace?.model?.space(spaceID) {
                List {
                    if let entry = model.entry(macID), let banner = LinkWords.banner(entry) { Section { OfflineBanner(title: banner.title, detail: banner.detail) } }
                    if let notice = workspace?.notice {
                        Section { Label(notice, systemImage: "rectangle.badge.xmark") }
                    }
                    ForEach(space.tabs) { tab in
                        Section {
                            Button {
                                if let pane = tab.focusedPane { model.openTerminal(mac: macID, pane: pane.id) }
                            } label: {
                                TabRow(tab: tab, live: live)
                            }
                            .buttonStyle(.plain)
                            if tab.isSplit {
                                ForEach(Array(tab.panes.enumerated()), id: \.element.id) { index, pane in
                                    Button {
                                        model.openTerminal(mac: macID, pane: pane.id)
                                    } label: {
                                        PaneRow(pane: pane, title: pane.title ?? "Pane \(index + 1)", place: tab.title, live: live, showsChevron: true)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.leading, 28)
                                }
                            }
                        }
                    }
                }
                .navigationTitle(space.name)
            } else {
                ContentUnavailableView("Space unavailable", systemImage: "square.slash", description: Text("This space closed on your Mac, or this device can no longer see it."))
            }
        }
        .onDisappear { workspace?.notice = nil }
    }
}

struct SpaceRow: View {
    let space: MobileWorkspace.Space
    let live: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(space.name.prefix(1).uppercased())
                .font(.headline).frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(.tint.opacity(0.2)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(space.name).font(.headline)
                Text(space.tabs.count == 1 ? "1 tab" : "\(space.tabs.count) tabs").font(.subheadline).foregroundStyle(.secondary)
                if let summary = AgentWords.summary(space.panes, live: live) { Text(summary).font(.subheadline) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct TabRow: View {
    let tab: MobileWorkspace.Tab
    let live: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(tab.agent?.agentID, machine: tab.focusedPane?.machine)).frame(width: 28).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title).font(.body).lineLimit(1)
                HStack(spacing: 6) {
                    if let color = tab.color { Text("\(color.capitalized) label").font(.caption).foregroundStyle(.secondary) }
                    if tab.isSplit { Text("\(tab.panes.count) panes").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Spacer(minLength: 8)
            if !tab.isSplit, let agent = tab.agent { StateCapsule(phase: agent.phase, live: live) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityHint("Opens the terminal")
        .accessibilityAddTraits(.isButton)
    }

    private var label: String {
        var parts = [tab.title]
        if let color = tab.color { parts.append("\(color) label") }
        if tab.isSplit { parts.append("\(tab.panes.count) panes") } else if let agent = tab.agent { parts.append(AgentWords.spoken(agent, in: tab.title, live: live)) }
        return parts.joined(separator: ", ")
    }

    static func symbol(_ agentID: String?, machine: String?) -> String {
        if agentID != nil { return AgentWords.symbol(agentID) }
        switch machine {
        case "ssh": return "network"
        case "remote": return "server.rack"
        default: return "terminal"
        }
    }
}

/// An agent or shell pane: its icon, its title, and the agent's state in words.
struct PaneRow: View {
    let pane: MobileWorkspace.Pane
    let title: String
    /// Where it is, for VoiceOver: "Claude Code in api-server needs your input".
    let place: String
    let live: Bool
    var showsChevron = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: TabRow.symbol(pane.agent?.agentID, machine: pane.machine)).frame(width: 28).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(pane.agent?.name ?? title).font(.body).lineLimit(1)
                if pane.agent != nil { Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if let agent = pane.agent { StateCapsule(phase: agent.phase, live: live) }
            if showsChevron { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pane.agent.map { AgentWords.spoken($0, in: place, live: live) } ?? title)
        .accessibilityHint("Opens the terminal")
        .accessibilityAddTraits(.isButton)
    }
}

/// An agent's state in words, with a symbol; color only repeats what the words say. Past while the Mac is offline.
struct StateCapsule: View {
    let phase: MobileWorkspace.AgentPhase
    let live: Bool

    var body: some View {
        Label(AgentWords.state(phase, live: live), systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(live ? color.opacity(0.18) : Color.secondary.opacity(0.12)))
            .foregroundStyle(live ? color : .secondary)
    }

    private var symbol: String {
        switch phase {
        case .needsInput: "hand.raised.fill"
        case .working: "ellipsis.circle"
        case .done: "checkmark.circle"
        case .error: "exclamationmark.triangle"
        case .ready: "circle"
        }
    }

    private var color: Color {
        switch phase {
        case .needsInput: .orange
        case .working: .blue
        case .done: .green
        case .error: .red
        case .ready: .secondary
        }
    }
}

/// MC-15: said plainly whenever the Mac isn't live, with when it was last seen and what to try.
struct OfflineBanner: View {
    let title: String
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: "moon.zzz").font(.headline)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}
