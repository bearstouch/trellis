import Foundation

public struct AccessibilityDescriptor: Equatable, Sendable {
    public let id: UUID
    public let label: String
    public let value: String
    public let isSelected: Bool
}

/// Why a pane's program is waiting for the user (FR-T06). Runtime-only, never persisted.
public enum InputWaitReason: String, Sendable {
    /// The PTY has echo off with line editing on, as a password prompt does.
    case password
    /// The program rang the bell or posted a notification while the pane was not in view.
    case attention

    public var text: String { self == .password ? L("Waiting for a password") : L("Waiting for input") }
}

public enum SessionStatusText {
    /// Words, never color alone, describe each lifecycle state.
    public static func describe(_ state: SessionState, exitCode: Int32?) -> String {
        switch state {
        case .exited: exitCode.map { L("Exited (%d)", Int($0)) } ?? L("Exited")
        case .failed: L("Failed to start")
        case .stopped: L("Stopped")
        case .starting: L("Starting")
        case .running: L("Running")
        case .closing: L("Closing")
        }
    }
}

/// Pure projection of the workspace into VoiceOver labels, values, and selected
/// states. Views render these strings so spoken and visible status agree.
public struct WorkspaceAccessibility: Sendable {
    public struct LiveSession: Equatable, Sendable {
        public var state: SessionState
        public var exitCode: Int32?
        /// Exit status of the shell's last command, from shell integration; nil when unknown or zero.
        public var failedCommandExit: Int32?
        public var inputWait: InputWaitReason?
        /// OSC 9;4 progress (FR-T09).
        public var progress: TerminalProgress?
        /// The program's own status (FR-PS05, FR-PS11).
        public var programStatus: ProgramStatusShown?
        public init(
            state: SessionState, exitCode: Int32? = nil, failedCommandExit: Int32? = nil, inputWait: InputWaitReason? = nil, progress: TerminalProgress? = nil,
            programStatus: ProgramStatusShown? = nil
        ) {
            self.state = state; self.exitCode = exitCode; self.failedCommandExit = failedCommandExit; self.inputWait = inputWait; self.progress = progress
            self.programStatus = programStatus
        }
    }

    public static func commandFailureText(_ code: Int32) -> String { L("Last command failed (exit %d)", Int(code)) }
    public let spaces: [AccessibilityDescriptor]
    public let tabs: [AccessibilityDescriptor]
    public let panes: [AccessibilityDescriptor]
    /// Status of the focused pane, shown in the status bar.
    public let status: String

    /// `live` overrides stored session state with the running terminal's state,
    /// keyed by pane ID. Space attention sets come from activity tracking.
    public init(
        snapshot: WorkspaceSnapshot, live: [UUID: LiveSession] = [:],
        spacesWithOutput: Set<UUID> = [], spacesWithExit: Set<UUID> = [], spacesNeedingInput: Set<UUID> = [], titles: [UUID: String] = [:]
    ) {
        let presentation = WorkspacePresentation(snapshot: snapshot)
        func session(_ pane: WorkspacePane) -> LiveSession? {
            live[pane.id] ?? snapshot.sessions[pane.sessionID].map { LiveSession(state: $0.state, exitCode: $0.exitCode) }
        }
        spaces = snapshot.spaces.map { space in
            var parts = [space.tabIDs.count == 1 ? L("1 tab") : L("%d tabs", space.tabIDs.count)]
            if spacesNeedingInput.contains(space.id) { parts.append(L("waiting for input")) }
            if spacesWithExit.contains(space.id) { parts.append(L("a session exited")) } else if spacesWithOutput.contains(space.id) { parts.append(L("new output")) }
            return AccessibilityDescriptor(id: space.id, label: L("Space %@", space.name), value: parts.joined(separator: ", "), isSelected: space.id == snapshot.activeSpaceID)
        }
        let visible = presentation.visibleTabs
        tabs = visible.enumerated().map { index, tab in
            AccessibilityDescriptor(
                // The label is spoken too, so it never relies on color alone.
                id: tab.id, label: L("Tab %@", titles[tab.id] ?? tab.title),
                value: L("%1$d of %2$d", index + 1, visible.count) + (tab.color.map { ", " + L("%@ label", $0.displayName.lowercased()) } ?? ""),
                isSelected: tab.id == presentation.selectedTab?.id)
        }
        let paneIDs = presentation.selectedTab?.root.paneIDs ?? []
        panes = paneIDs.enumerated().compactMap { index, id in
            guard let pane = snapshot.panes[id] else { return nil }
            var state = session(pane).map { SessionStatusText.describe($0.state, exitCode: $0.exitCode) } ?? L("No session")
            if let code = live[pane.id]?.failedCommandExit { state += ", " + Self.commandFailureText(code) }
            if let wait = live[pane.id]?.inputWait { state += ", " + wait.text }
            if let progress = live[pane.id]?.progress { state += ", " + progress.spokenText }
            if let program = live[pane.id]?.programStatus { state += ", " + program.spokenText }
            let focused = id == presentation.selectedTab?.activePaneID
            return AccessibilityDescriptor(
                id: id, label: (pane.title ?? titles[id]).map { L("Terminal %@", $0) } ?? L("Terminal pane %d", index + 1),
                value: focused && paneIDs.count > 1 ? state + ", " + L("focused") : state, isSelected: focused)
        }
        status = presentation.activePane.flatMap(session).map { SessionStatusText.describe($0.state, exitCode: $0.exitCode) } ?? L("No session")
    }
}

extension WorkspaceAccessibility {
    /// Short label for the collapsed sidebar: first letters of the first two words,
    /// or the first two characters of a single word. Graphemes, so emoji stay whole.
    public static func initials(for name: String) -> String {
        let words = name.split { $0.isWhitespace || "-_.".contains($0) }
        guard let first = words.first else { return "?" }
        let letters = words.count > 1 ? [first.first, words[1].first].compactMap { $0 }.map(String.init).joined() : String(first.prefix(2))
        return letters.uppercased()
    }
}
