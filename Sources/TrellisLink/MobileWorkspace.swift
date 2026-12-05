import Foundation

/// The Mac's spaces, tabs, panes and agent runs as the phone shows them (FR-MC09, MC-11), built from `workspace.get` with
/// `include: ["tabs", "panes", "agents"]`, `agent.list` and `grant.get`. Everything is in the Mac's order. Only what the grant
/// shows arrives at all: a space outside the scope is never in the answer, so it can't appear here in any form.
public struct MobileWorkspace: Equatable, Sendable {
    public enum AgentPhase: String, Sendable, CaseIterable {
        case ready, working, needsInput, done, error
    }

    public struct AgentRun: Equatable, Sendable {
        public var agentID: String
        public var name: String
        public var phase: AgentPhase
        /// When the run entered `phase` (`since`).
        public var since: Date?
        /// The Mac's own text for `since`, sent back as `expectedStateSince` so an answer reaches only this state change
        /// (MC-5). Nil when the Mac didn't say, rather than a time the phone made up.
        public var stateSince: String? = nil
    }

    public struct Pane: Equatable, Sendable, Identifiable {
        public var id: String
        public var tabID: String
        public var spaceID: String
        public var title: String?
        public var sessionID: String?
        public var machine: String
        public var agent: AgentRun?
    }

    public struct Tab: Equatable, Sendable, Identifiable {
        public var id: String
        public var spaceID: String
        public var title: String
        /// The tab's color label (FR-T04), as its name; said in words with the tab.
        public var color: String?
        public var activePaneID: String?
        public var panes: [Pane]
        public var isSplit: Bool { panes.count > 1 }
        /// The pane tapping the tab opens: its focused one (FR-MC11).
        public var focusedPane: Pane? { panes.first { $0.id == activePaneID } ?? panes.first }
        /// The tab's agent: its focused pane's, else the first agent pane's.
        public var agent: AgentRun? { focusedPane?.agent ?? panes.lazy.compactMap(\.agent).first }
    }

    public struct Space: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var tabs: [Tab]
        public var panes: [Pane] { tabs.flatMap(\.panes) }
    }

    public struct Permissions: Equatable, Sendable {
        public var viewOutput: Bool
        public var answerAgents: Bool
        public var typeInput: Bool
        public init(capabilities: Set<String>) {
            viewOutput = capabilities.contains("session.output.read")
            typeInput = capabilities.contains("session.input")
            // `agent.respond` takes either (FR-MC12).
            answerAgents = capabilities.contains("agent.respond") || typeInput
        }
        public static let none = Permissions(capabilities: [])
    }

    public var spaces: [Space]
    public var permissions: Permissions

    public init(spaces: [Space] = [], permissions: Permissions = .none) { self.spaces = spaces; self.permissions = permissions }

    /// From the three answers. `agents` is `agent.list`'s result, for names; `grant` is `grant.get`'s.
    public init(workspace: LinkJSON, agents: LinkJSON? = nil, grant: LinkJSON? = nil) {
        var names: [String: String] = [:]
        for definition in agents?["agents"]?.array ?? [] {
            if let id = definition["id"]?.string, let name = definition["name"]?.string { names[id] = name }
        }
        var runs: [String: AgentRun] = [:]
        for run in workspace["agentRuns"]?.array ?? [] {
            guard let pane = run["paneId"]?.string, let agentID = run["agentId"]?.string, let phase = run["state"]?.string.flatMap(AgentPhase.init(rawValue:)) else { continue }
            runs[pane] = AgentRun(agentID: agentID, name: names[agentID] ?? Self.name(agentID), phase: phase, since: run["since"]?.string.flatMap(Self.date), stateSince: run["since"]?.string)
        }
        var panes: [String: Pane] = [:]
        for pane in workspace["panes"]?.array ?? [] {
            guard let id = pane["id"]?.string, let tab = pane["tabId"]?.string, let space = pane["spaceId"]?.string else { continue }
            var agent = runs[id]
            if agent == nil, let summary = pane["agent"], let agentID = summary["agentId"]?.string, let phase = summary["state"]?.string.flatMap(AgentPhase.init(rawValue:)) {
                agent = AgentRun(agentID: agentID, name: names[agentID] ?? Self.name(agentID), phase: phase, since: nil)
            }
            panes[id] = Pane(
                id: id, tabID: tab, spaceID: space, title: pane["title"]?.string.flatMap(Self.safe), sessionID: pane["sessionId"]?.string,
                machine: pane["machine"]?["kind"]?.string ?? "local", agent: agent)
        }
        var tabs: [String: Tab] = [:]
        for tab in workspace["tabs"]?.array ?? [] {
            guard let id = tab["id"]?.string, let space = tab["spaceId"]?.string else { continue }
            let paneIDs = tab["paneIds"]?.array?.compactMap(\.string) ?? []
            tabs[id] = Tab(
                id: id, spaceID: space, title: tab["title"]?.string.flatMap(Self.safe) ?? "Tab", color: tab["color"]?.string, activePaneID: tab["activePaneId"]?.string,
                panes: paneIDs.compactMap { panes[$0] })
        }
        spaces = (workspace["spaces"]?.array ?? []).compactMap { space in
            guard let id = space["id"]?.string else { return nil }
            let tabIDs = space["tabIds"]?.array?.compactMap(\.string) ?? []
            return Space(id: id, name: space["name"]?.string.flatMap(Self.safe) ?? "Space", tabs: tabIDs.compactMap { tabs[$0] })
        }
        let capabilities = grant?["capabilities"]?.array?.compactMap(\.string) ?? []
        permissions = Permissions(capabilities: Set(capabilities))
    }

    // MARK: Looking things up

    public func space(_ id: String) -> Space? { spaces.first { $0.id == id } }
    public func tab(_ id: String) -> Tab? { spaces.lazy.flatMap(\.tabs).first { $0.id == id } }
    public func pane(_ id: String) -> Pane? { spaces.lazy.flatMap(\.panes).first { $0.id == id } }
    public func pane(session: String) -> Pane? { spaces.lazy.flatMap(\.panes).first { $0.sessionID == session } }

    /// Every agent pane that needs you, across spaces, in the Mac's order (the **Needs you** section).
    public var needsYou: [Pane] { spaces.flatMap(\.panes).filter { $0.agent?.phase == .needsInput } }

    // MARK: Events

    /// Applies an `events.event`'s params. Returns false when the change needs a fresh `workspace.get` (anything but an
    /// agent's state, since workspace events name changed fields, not their values).
    public mutating func apply(event params: LinkJSON) -> Bool {
        guard let type = params["type"]?.string else { return true }
        switch type {
        case "agent.state":
            guard let paneID = params["data"]?["paneId"]?.string, let phase = params["data"]?["state"]?.string.flatMap(AgentPhase.init(rawValue:)) else { return false }
            let since = params["data"]?["since"]?.string.flatMap(Self.date) ?? params["at"]?.string.flatMap(Self.date)
            for s in spaces.indices {
                for t in spaces[s].tabs.indices {
                    guard let p = spaces[s].tabs[t].panes.firstIndex(where: { $0.id == paneID }) else { continue }
                    guard spaces[s].tabs[t].panes[p].agent != nil else { return false }
                    spaces[s].tabs[t].panes[p].agent?.phase = phase
                    spaces[s].tabs[t].panes[p].agent?.since = since
                    spaces[s].tabs[t].panes[p].agent?.stateSince = params["data"]?["since"]?.string
                    return true
                }
            }
            return false
        case "agent.settings", "agent.conversation", "pane.progress", "tab.busy", "command.started", "command.finished", "folder.changed", "session.output", "selection.space",
            "selection.tab", "pane.needsInput":
            // Nothing the phone shows changed.
            return true
        default:
            return false
        }
    }

    /// The topics the phone follows for this model (FR-MC10: none carries conversation text or a command line).
    public static let topics = ["workspace", "session", "agent", "grant"]

    // MARK: Helpers

    /// `trellis-claude-code` → "Claude Code" when `agent.list` didn't say.
    static func name(_ agentID: String) -> String {
        let bare = agentID.hasPrefix("trellis-") ? String(agentID.dropFirst(8)) : agentID
        return bare.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Titles come from programs and are untrusted: no control characters, and a bounded length.
    static func safe(_ text: String) -> String? {
        let cleaned = String(String.UnicodeScalarView(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        return cleaned.count > 120 ? String(cleaned.prefix(119)) + "…" : cleaned
    }

    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

/// The words the phone uses for agents (FR-MC09, FR-MC15): state is always said, never shown by color alone, and while the
/// Mac can't be reached it reads as past, never as live.
public enum AgentWords {
    public static func state(_ phase: MobileWorkspace.AgentPhase, live: Bool = true) -> String {
        switch (phase, live) {
        case (.ready, true): "Ready"
        case (.working, true): "Working"
        case (.needsInput, true): "Needs you"
        case (.done, true): "Done"
        case (.error, true): "Error"
        case (.ready, false): "Was ready"
        case (.working, false): "Was working"
        case (.needsInput, false): "Was waiting for you"
        case (.done, false): "Was done"
        case (.error, false): "Had an error"
        }
    }

    /// "1 needs you · 2 working": the most urgent first, nothing when no agent runs.
    public static func summary(_ panes: [MobileWorkspace.Pane], live: Bool = true) -> String? {
        let phases = panes.compactMap(\.agent?.phase)
        guard !phases.isEmpty else { return nil }
        let order: [MobileWorkspace.AgentPhase] = [.needsInput, .error, .working, .done, .ready]
        let parts = order.compactMap { phase -> String? in
            let count = phases.filter { $0 == phase }.count
            guard count > 0 else { return nil }
            switch (phase, live) {
            case (.needsInput, true): return "\(count) needs you"
            case (.needsInput, false): return "\(count) was waiting"
            case (.error, true): return count == 1 ? "1 error" : "\(count) errors"
            case (.error, false): return count == 1 ? "1 had an error" : "\(count) had errors"
            case (_, true): return "\(count) \(state(phase).lowercased())"
            case (_, false): return "\(count) \(state(phase, live: false).lowercased())"
            }
        }
        return parts.joined(separator: " · ")
    }

    /// What VoiceOver reads for an agent row: "Claude Code in api-server needs your input".
    public static func spoken(_ run: MobileWorkspace.AgentRun, in place: String, live: Bool = true) -> String {
        let what: String
        switch (run.phase, live) {
        case (.needsInput, true): what = "needs your input"
        case (.working, true): what = "is working"
        case (.done, true): what = "is done"
        case (.error, true): what = "has an error"
        case (.ready, true): what = "is ready"
        case (_, false): what = state(run.phase, live: false).lowercased()
        }
        return "\(run.name) in \(place) \(what)"
    }

    /// How long the agent has been in its state, for the agent bar: "for 3 min".
    public static func duration(since: Date?, now: Date) -> String? {
        guard let since else { return nil }
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        switch seconds {
        case ..<60: return "for \(seconds) s"
        case ..<3_600: return "for \(seconds / 60) min"
        default: return "for \(seconds / 3_600) h \(seconds % 3_600 / 60) min"
        }
    }

    /// A neutral SF Symbol per agent (no product marks), shown with the agent's name.
    public static func symbol(_ agentID: String?) -> String {
        guard let agentID else { return "terminal" }
        switch agentID {
        case "trellis-claude-code": return "sparkle"
        case "trellis-codex": return "chevron.left.forwardslash.chevron.right"
        default: return "cpu"
        }
    }
}
