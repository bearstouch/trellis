import Foundation
import TrellisCore

/// A conversation resume in flight (FR-AR06): when, and whether the user asked for it. Only the pane's current session
/// reaches `noteConversationResumeEnded`, so the pane names it.
struct ConversationResume: Equatable {
    var startedAt: Date
    var automatic: Bool
}

/// FR-AR01–FR-AR09: each agent pane remembers the conversation its hooks reported and can resume exactly that one.
extension AppWorkspaceModel {
    static let agentAutoResumeKey = "agents.autoResume"
    /// FR-AR06: an exit this soon after a conversation resume, before any hook spoke, means the agent couldn't open it.
    static let conversationResumeWindow: TimeInterval = 10
    /// FR-AR09: at most this many agents start at once.
    static let autoResumeLimit = 4
    /// An agent without live state never reports; its slot frees after this long.
    static let autoResumeSlotTimeout: TimeInterval = 30
    /// A repeated report of the same conversation refreshes its `reportedAt` (which decides eviction) at most this often,
    /// so a working agent doesn't rewrite the file every two seconds.
    static let conversationRefreshInterval: TimeInterval = 600

    /// FR-AR09: off by default; agents start without the user's gesture and may use their subscription.
    public var agentAutoResumeEnabled: Bool {
        get { preferences.object(forKey: Self.agentAutoResumeKey) as? Bool ?? false }
        set {
            objectWillChange.send()
            preferences.set(newValue, forKey: Self.agentAutoResumeKey)
        }
    }

    // MARK: Recording (FR-AR01, FR-AR03, FR-AR07)

    /// After a restore: panes that no longer exist lose their entries, and agent panes the broker didn't keep may resume.
    func loadAgentConversations() async {
        guard let agentConversationStore else { return }
        await conversationWrites?.value
        // A read-only workspace (saved by a newer Trellis) may have panes this one doesn't show: none is pruned for it.
        let all = persistenceReadOnly ? await agentConversationStore.all() : await agentConversationStore.retain(panes: Set(snapshot.panes.keys))
        agentConversations = all.filter { snapshot.panes[$0.key] != nil }
        queueAgentAutoResume()
    }

    /// Only a pane started as an agent (FR-AG04) records one: an agent typed in a shell (FR-AG15) isn't resumed.
    func recordAgentConversation(paneID: UUID, event: String) {
        guard let id = AgentConversationID.fromInfoEvent(event), let launch = agentLaunch(paneID: paneID) else { return }
        let machine = AgentMachine(hostID: launch.hostID)
        let previous = agentConversations[paneID]
        let changed = previous?.conversationID != id || previous?.agentID != launch.agentID || previous?.machine != machine.key
        let now = activityNow()
        if !changed, let previous, now.timeIntervalSince(previous.reportedAt) < Self.conversationRefreshInterval { return }
        agentConversations[paneID] = AgentConversationEntry(
            paneID: paneID, agentID: launch.agentID, machine: machine, conversationID: id, reportedAt: now,
            autoResumeBlocked: !changed && previous?.autoResumeBlocked == true)
        writeAgentConversations { await $0.record(paneID: paneID, agentID: launch.agentID, machine: machine, conversationID: id) }
    }

    /// Store writes run one after another in the order they were asked for, so a slower earlier one never lands after a
    /// later one; only the last one's result replaces the copy, and only for panes that still exist. Quitting waits for them.
    func writeAgentConversations(_ write: @escaping @Sendable (AgentConversationStore) async -> [UUID: AgentConversationEntry]?) {
        guard let agentConversationStore else { return }
        let previous = conversationWrites
        conversationWriteGeneration &+= 1
        let generation = conversationWriteGeneration
        conversationWrites = Task { [weak self] in
            await previous?.value
            let all = await write(agentConversationStore)
            guard let self, let all, generation == conversationWriteGeneration, !isRestoring else { return }
            agentConversations = all.filter { snapshot.panes[$0.key] != nil }
        }
    }

    /// Waits for every write asked for so far, then writes the file; for quitting.
    func flushAgentConversations() async {
        await conversationWrites?.value
        await agentConversationStore?.flush()
    }

    /// FR-AR10: the conversation automation reports for a pane: the one its current agent recorded on its machine, whether or
    /// not that agent can resume by ID. Another agent's ID (This Pane put a new agent in the pane) isn't reported.
    public func reportedConversation(paneID: UUID) -> String? {
        guard let launch = agentLaunch(paneID: paneID), let entry = agentConversations[paneID], entry.agentID == launch.agentID,
            entry.machine == AgentMachine(hostID: launch.hostID).key
        else { return nil }
        return entry.conversationID
    }

    /// The pane's recorded conversation, when its agent can resume one on the machine it was recorded on (FR-AR05, FR-AR08).
    public func resumableConversation(paneID: UUID) -> String? {
        guard let launch = agentLaunch(paneID: paneID) else { return nil }
        return recordedConversation(paneID: paneID, agentID: launch.agentID, hostID: launch.hostID)
    }

    /// The pane's conversation for this agent on this machine, if that agent's definition can resume one.
    func recordedConversation(paneID: UUID, agentID: String, hostID: UUID?) -> String? {
        guard let entry = agentConversations[paneID], entry.agentID == agentID, entry.machine == AgentMachine(hostID: hostID).key,
            let definition = agentCatalog.definition(agentID), definition.resumeArguments(conversation: entry.conversationID) != nil
        else { return nil }
        return entry.conversationID
    }

    /// A conversation resume started by automation is watched like one from the pane (FR-AR06).
    func noteConversationResumeStarting(paneID: UUID, conversation: String?) {
        agentResumeFailures.remove(paneID)
        if conversation != nil {
            conversationResumes[paneID] = ConversationResume(startedAt: activityNow(), automatic: false)
        } else {
            conversationResumes.removeValue(forKey: paneID)
        }
    }

    /// The pane got a new session some other way (Restart, This Pane, automation): the fallback was about the old one.
    func forgetConversationResume(paneID: UUID) {
        agentResumeFailures.remove(paneID)
        conversationResumes.removeValue(forKey: paneID)
    }

    /// Closed panes, and the spaces that held them, lose their entries at the next write (FR-AR07).
    func pruneAgentConversations(_ next: WorkspaceSnapshot) {
        agentResumeFailures = agentResumeFailures.filter { next.panes[$0] != nil }
        conversationResumes = conversationResumes.filter { next.panes[$0.key] != nil }
        autoResumeQueue.removeAll { next.panes[$0] == nil }
        autoResumeStarting = autoResumeStarting.filter { next.panes[$0] != nil }
        let gone = agentConversations.keys.filter { next.panes[$0] == nil }
        // In recovery or read-only the saved workspace still has its panes: the temporary one's absence closes nothing.
        guard !gone.isEmpty, !isRestoring, recoveryMessage == nil, !persistenceReadOnly else { return }
        for id in gone { agentConversations.removeValue(forKey: id) }
        writeAgentConversations { await $0.remove(paneIDs: gone) }
    }

    /// FR-AR07: a deleted host's conversations go with it.
    public func retainAgentConversations(hosts: Set<UUID>) async {
        guard let agentConversationStore else { return }
        agentConversations = await agentConversationStore.retain(hosts: hosts)
    }

    // MARK: Resuming (FR-AR05, FR-AR06)

    /// **Resume Conversation**: the pane's own conversation; without one, the agent's last (FR-AG06).
    public func resumeAgentConversation(paneID: UUID, automatic: Bool = false) async {
        await restartAgent(paneID: paneID, resume: true, conversation: true, automatic: automatic)
    }

    /// FR-AR06: the agent exited non-zero soon after a conversation resume and before any hook spoke. The ID is kept until
    /// the user picks Resume Last Conversation or Start New, and an automatic resume isn't repeated (FR-AR09).
    /// Only an exit the agent made itself counts: one Trellis caused (stop, close, quit) ends with a signal's status too.
    func noteConversationResumeEnded(paneID: UUID, code: Int32?, hooked: Bool, stopped: Bool = false) {
        autoResumeFinished(paneID)
        guard let resume = conversationResumes.removeValue(forKey: paneID) else { return }
        guard !stopped, !shuttingDown, !hooked, let code, code != 0, code != AgentCommand.notInstalledStatus,
            activityNow().timeIntervalSince(resume.startedAt) < Self.conversationResumeWindow
        else { return }
        agentResumeFailures.insert(paneID)
        if resume.automatic { setAutoResumeBlocked(paneID: paneID, true) }
    }

    func setAutoResumeBlocked(paneID: UUID, _ blocked: Bool) {
        guard agentConversations[paneID] != nil, agentConversations[paneID]?.autoResumeBlocked != blocked else { return }
        agentConversations[paneID]?.autoResumeBlocked = blocked
        writeAgentConversations { await $0.setAutoResumeBlocked(paneID: paneID, blocked) }
    }

    /// A start that failed before running is no resume to watch.
    func cancelConversationResume(paneID: UUID) { conversationResumes.removeValue(forKey: paneID) }

    /// The first hook event of a resumed agent means it opened the conversation.
    func noteAgentHookArrived(paneID: UUID) {
        conversationResumes.removeValue(forKey: paneID)
        autoResumeFinished(paneID)
    }

    // MARK: Automatic resume (FR-AR09)

    /// Restored agent panes the broker didn't keep, that have a usable conversation and no failed automatic resume, in
    /// sidebar order. Never a shell, task or host pane: only sessions launched as agents.
    func queueAgentAutoResume() {
        guard agentAutoResumeEnabled, recoveryMessage == nil else { return }
        var queue: [UUID] = []
        for space in snapshot.spaces {
            for tabID in space.tabIDs {
                guard let tab = snapshot.tabs[tabID] else { continue }
                for paneID in tab.root.paneIDs where terminals[paneID]?.sessionState == .stopped && resumableConversation(paneID: paneID) != nil {
                    if agentConversations[paneID]?.autoResumeBlocked != true, !agentMayRunInBroker(paneID: paneID) { queue.append(paneID) }
                }
            }
        }
        autoResumeQueue = queue
        drainAgentAutoResume()
    }

    /// A stopped local pane whose session the broker still runs (or may: its sessions couldn't be listed) wasn't lost, only
    /// not adopted; resuming would put a second agent on the same conversation.
    func agentMayRunInBroker(paneID: UUID) -> Bool {
        guard let pane = snapshot.panes[paneID], agentLaunch(paneID: paneID)?.hostID == nil else { return false }
        return brokerSessionsUnknown || brokerUnclaimedSessions.contains(pane.sessionID)
    }

    /// Starts queued panes while fewer than four are starting. Waits while locked or in recovery; a remote pane waits for its
    /// link, and this never opens one.
    func drainAgentAutoResume() {
        guard !autoResumeQueue.isEmpty, !isLocked, recoveryMessage == nil, !shuttingDown, agentAutoResumeEnabled else { return }
        var index = 0
        while autoResumeStarting.count < Self.autoResumeLimit, index < autoResumeQueue.count {
            let paneID = autoResumeQueue[index]
            guard terminals[paneID]?.sessionState == .stopped, resumableConversation(paneID: paneID) != nil, let launch = agentLaunch(paneID: paneID) else {
                autoResumeQueue.remove(at: index)
                continue
            }
            // A host's kept sessions are adopted after its link is up; until then a stopped pane may still have its agent there.
            if let host = launch.hostID, remoteLinks[host] != .connected || !remoteSessionsReconciled.contains(host) {
                index += 1
                continue
            }
            autoResumeQueue.remove(at: index)
            autoResumeStarting.insert(paneID)
            Task { [weak self] in
                guard let self else { return }
                await resumeAgentConversation(paneID: paneID, automatic: true)
                // A start that never got going (refused, closed meanwhile) frees its slot now.
                if terminals[paneID]?.sessionState != .running, terminals[paneID]?.sessionState != .starting { autoResumeFinished(paneID) }
                await activitySleep(Self.autoResumeSlotTimeout)
                autoResumeFinished(paneID)
            }
        }
    }

    func autoResumeFinished(_ paneID: UUID) {
        guard autoResumeStarting.remove(paneID) != nil else { return }
        drainAgentAutoResume()
    }
}
