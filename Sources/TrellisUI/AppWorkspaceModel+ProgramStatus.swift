import Foundation
import TrellisCore

/// FR-PS: the Program Status Protocol (OSC 7501). Each pane keeps its records; the window draws the most urgent one on the
/// tab, the pane header and VoiceOver, notifies out of view, and reports it to automation. Records come only from live
/// output (the terminal drops replayed reports) and are never saved, logged or put in diagnostics (FR-PS08).
extension AppWorkspaceModel {
    func applyProgramStatus(_ message: ProgramStatusMessage, paneID: UUID) {
        guard snapshot.panes[paneID] != nil else { return }
        var records = programRecords[paneID] ?? PaneProgramStatus()
        guard records.apply(message, at: activityNow()) else { return }
        programRecords[paneID] = records.isEmpty ? nil : records
        refreshProgramStatus(paneID: paneID)
    }

    /// Back at the shell's prompt: working, blocked and idle records end (FR-PS03).
    func programStatusPromptStarted(paneID: UUID) { updateRecords(paneID) { $0.promptStarted() } }

    /// The session exited or was replaced: nothing is working or waiting; Done and Error stay until seen or replaced.
    func programStatusSessionEnded(paneID: UUID) { updateRecords(paneID) { $0.sessionEnded() } }

    /// RIS (`ESC c`) removes every record.
    func programStatusReset(paneID: UUID) { updateRecords(paneID) { $0.reset() } }

    private func updateRecords(_ paneID: UUID, _ change: (inout PaneProgramStatus) -> Bool) {
        guard var records = programRecords[paneID], change(&records) else { return }
        programRecords[paneID] = records.isEmpty ? nil : records
        refreshProgramStatus(paneID: paneID)
    }

    func clearProgramStatus(paneID: UUID) {
        programRecords.removeValue(forKey: paneID)
        pendingProgramStatus.remove(paneID)
        programStatusPublishedAt.removeValue(forKey: paneID)
        if programStatusUnseen.contains(paneID) { programStatusUnseen.remove(paneID) }
        // Checked first: removing a missing key from a published dictionary still publishes.
        guard programStatus[paneID] != nil else { return }
        programStatus.removeValue(forKey: paneID)
        refreshTerminalAccessibility()
    }

    /// A change of state, kind or record shows at once; a new percentage or text for the same one within
    /// ``progressRedrawInterval`` of the last waits, and only the latest is shown when the window ends (FR-PS security).
    func refreshProgramStatus(paneID: UUID) {
        let next = programRecords[paneID]?.shown
        let current = programStatus[paneID]
        guard next != current else { pendingProgramStatus.remove(paneID); return }
        let now = activityNow()
        if let next, next.isSameStatus(as: current), let last = programStatusPublishedAt[paneID], now.timeIntervalSince(last) < Self.progressRedrawInterval {
            pendingProgramStatus.insert(paneID)
            scheduleProgramStatusFlush()
            return
        }
        pendingProgramStatus.remove(paneID)
        publishProgramStatus(next, paneID: paneID, at: now)
    }

    private func publishProgramStatus(_ next: ProgramStatusShown?, paneID: UUID, at now: Date) {
        let previous = programStatus[paneID]
        if let next { programStatus[paneID] = next } else { programStatus.removeValue(forKey: paneID) }
        programStatusPublishedAt[paneID] = next == nil ? nil : now
        // An older record shown again because a newer, more urgent one ended (prompt, exit) was already announced: it neither
        // notifies again nor brings back a Done that was seen (FR-PS07). Its unseen flag stays as it was.
        if let next, !next.isSameStatus(as: previous), next.updatedAt >= (previous?.updatedAt ?? .distantPast) {
            // Done and Error stay on the tab until the pane has been seen (FR-PS05), as an agent's Done does.
            if next.state == .done || next.state == .error {
                let unseen = !agentPaneVisible(paneID)
                if unseen != programStatusUnseen.contains(paneID) { if unseen { programStatusUnseen.insert(paneID) } else { programStatusUnseen.remove(paneID) } }
            }
            if [.blocked, .error, .done].contains(next.state) { postProgramStatusNotification(next, paneID: paneID) }
        } else if next == nil, programStatusUnseen.contains(paneID) {
            programStatusUnseen.remove(paneID)
        }
        refreshTerminalAccessibility()
    }

    private func scheduleProgramStatusFlush() {
        guard programStatusFlushTask == nil else { return }
        programStatusFlushTask = Task { [weak self] in
            guard let sleep = self?.activitySleep else { return }
            await sleep(Self.progressRedrawInterval)
            guard let self, !Task.isCancelled else { return }
            self.programStatusFlushTask = nil
            let pending = self.pendingProgramStatus
            self.pendingProgramStatus.removeAll()
            for id in pending.sorted(by: { $0.uuidString < $1.uuidString }) {
                let latest = self.programRecords[id]?.shown
                if latest != self.programStatus[id] { self.publishProgramStatus(latest, paneID: id, at: self.activityNow()) }
            }
        }
    }

    /// Seeing a pane clears its program's Done or Error from the tab (FR-PS05); the record itself stays.
    func markProgramStatusViewed() {
        guard !programStatusUnseen.isEmpty, let tab = presentation.selectedTab else { return }
        let seen = programStatusUnseen.filter { tab.root.paneIDs.contains($0) && agentPaneVisible($0) }
        if !seen.isEmpty { programStatusUnseen.subtract(seen) }
    }

    /// FR-PS06: in an agent pane whose hooks have spoken, the hooks' state is the one shown.
    public func displayedProgramStatus(paneID: UUID) -> ProgramStatusShown? {
        guard let status = programStatus[paneID], agentStates[paneID]?.hooked != true else { return nil }
        return status
    }

    /// What a pane adds to its tab: needs-you and working while they last, Done and Error until seen, never Idle.
    func tabProgramStatus(paneID: UUID) -> ProgramStatusShown? {
        guard let status = displayedProgramStatus(paneID: paneID) else { return nil }
        switch status.state {
        case .blocked, .working: return status
        case .done, .error: return programStatusUnseen.contains(paneID) ? status : nil
        case .idle: return nil
        }
    }

    /// The most urgent program status among a tab's panes (FR-PS05); ties go to the most recently updated, then to the
    /// pane that comes first in the tab, so the same state always shows the same capsule.
    public func programBadge(tabID: UUID) -> ProgramStatusShown? {
        let statuses = (snapshot.tabs[tabID]?.root.paneIDs ?? []).enumerated().compactMap { index, id in tabProgramStatus(paneID: id).map { (index, $0) } }
        return statuses.min { a, b in
            (a.1.state.urgency, -a.1.updatedAt.timeIntervalSinceReferenceDate, a.0) < (b.1.state.urgency, -b.1.updatedAt.timeIntervalSinceReferenceDate, b.0)
        }?.1
    }

    /// Any pane of the tab has a working program, so its top edge moves even when another pane's status is more urgent.
    public func programWorking(tabID: UUID) -> Bool {
        (snapshot.tabs[tabID]?.root.paneIDs ?? []).contains { displayedProgramStatus(paneID: $0)?.state == .working }
    }

    /// The pane's progress on the tab's top edge: the more recent of OSC 9;4 and a working record's percentage (FR-PS06).
    func shownProgress(paneID: UUID) -> TerminalProgress? {
        let osc = progress[paneID].map { ($0, progressUpdatedAt(paneID: paneID)) }
        let record = displayedProgramStatus(paneID: paneID).flatMap { status in status.terminalProgress.map { ($0, status.updatedAt) } }
        return TerminalProgress.latest(osc: osc, record: record)
    }

    /// FR-PS07: a pane's shown status became blocked, error or done while it was out of view, under FR-T08's rules.
    private func postProgramStatusNotification(_ status: ProgramStatusShown, paneID: UUID) {
        guard appearance.desktopNotifications, let desktopNotifier, snapshot.panes[paneID] != nil, agentStates[paneID]?.hooked != true, !atShellPrompt(paneID),
            !agentPaneVisible(paneID), notificationLimiter.allow(paneID, at: activityNow())
        else { return }
        // Cleaned like OSC notification text: controls and bidi overrides become spaces, lengths are bounded.
        guard let text = TerminalNotification(title: status.title ?? status.app ?? paneTitle(paneID), body: status.message ?? status.label) else { return }
        desktopNotifier.post(DesktopNotification(paneID: paneID, title: text.title, subtitle: programNotificationContext(paneID: paneID, title: text.title), body: text.body))
    }
}
