import AppKit
import XCTest
import TrellisCore
import TrellisTerminal
@testable import TrellisUI

/// FR-AR09: agent panes that come back stopped resume their own conversation, only when asked to, never more than four at
/// once, and never a shell. The login shell is a stand-in that runs its `-c` line with /bin/sh; the agent is a script.
final class AgentAutoResumeTests: XCTestCase {
    private var scratch: URL!
    private var shell = "", agentScript = ""

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("trellis-aar-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        let manager = FileManager.default
        for folder in ["bin", "state", "project"] { try manager.createDirectory(at: scratch.appendingPathComponent(folder), withIntermediateDirectories: true) }
        shell = scratch.appendingPathComponent("bin/sh").path
        try "#!/bin/sh\nprintf 'SHELL-UP\\n'\n[ \"$2\" = -c ] && exec /bin/sh -c \"$3\"\nexec /bin/cat\n".write(toFile: shell, atomically: true, encoding: .utf8)
        agentScript = scratch.appendingPathComponent("bin/agent").path
        try """
        #!/bin/sh
        printf 'AGENT-UP %s\\n' "$*"
        case "$*" in *"--resume missing"*) exit 1;; esac
        exec /bin/sleep 30
        """.write(toFile: agentScript, atomically: true, encoding: .utf8)
        for file in [shell, agentScript] { try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file) }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: scratch) }

    private var agent: AgentDefinition {
        AgentDefinition(
            id: "conv", name: "Conv", executable: agentScript, resumeArguments: ["--continue"], integration: .none, icon: .monogram("C"),
            resumeConversationArguments: ["--resume", "{conversation}"])
    }

    /// A space whose first pane is a shell; `agents` stopped agent panes beside it, each with a recorded conversation, as
    /// a restore leaves them when the broker didn't keep their sessions. Starts never finish their slot on their own.
    @MainActor
    private func makeModel(agents: Int, conversations: [String]? = nil) async throws -> (AppWorkspaceModel, shell: UUID, agents: [UUID]) {
        _ = NSApplication.shared
        let preferences = try XCTUnwrap(UserDefaults(suiteName: "trellis-aar-\(UUID().uuidString)"))
        let model = AppWorkspaceModel(store: try WorkspaceStore(), preferences: preferences, persistence: WorkspacePersistence(directory: scratch.appendingPathComponent("state")))
        _ = await model.loadWorkspace()
        model.confirmCloseSessions = { _ in true }
        model.workspaceIsFrontmost = { true }
        model.activitySleep = { _ in try? await Task.sleep(for: .seconds(3600)) }
        _ = await model.saveLaunchSettings(shell: shell, directory: scratch.appendingPathComponent("project").path)
        model.agentCatalog = AgentCatalogSnapshot(definitions: [agent])
        model.agentConversationStore = AgentConversationStore(stateDirectory: scratch.appendingPathComponent("conversations"))
        _ = await model.createSpace(name: "W")
        let shellPane = try XCTUnwrap(model.presentation.activePane?.id)
        var panes: [UUID] = []
        for index in 0..<agents {
            let split = await model.splitPane(shellPane, axis: .x, startSession: false)
            let pane = try XCTUnwrap(split)
            let launch = AgentLaunch(agentID: "conv", directory: nil)
            model.publish(try await model.service.execute(.configureStoppedSession(paneID: pane, launch: .agent(launch))).snapshot)
            let id = conversations?[index] ?? "conv-\(index)"
            model.agentConversations[pane] = AgentConversationEntry(paneID: pane, agentID: "conv", machine: .local, conversationID: id, reportedAt: Date())
            panes.append(pane)
        }
        return (model, shellPane, panes)
    }

    @MainActor
    private func cleanUp(_ model: AppWorkspaceModel) {
        model.terminals.values.forEach {
            $0.requestTermination(force: true); $0.adapter.detach()
        }
    }

    @MainActor
    private func waitFor(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { XCTFail("Timed out: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    private func text(_ model: AppWorkspaceModel, _ pane: UUID) -> String { (try? model.terminals[pane]?.adapter.read(.retainedText)) ?? "" }

    @MainActor
    private func started(_ model: AppWorkspaceModel, _ panes: [UUID]) -> [UUID] {
        panes.filter { [.starting, .running, .exited, .failed].contains(model.terminals[$0]?.sessionState) }
    }

    @MainActor
    func testOffByDefaultStartsNothing() async throws {
        let (model, _, panes) = try await makeModel(agents: 2)
        defer { cleanUp(model) }
        XCTAssertFalse(model.agentAutoResumeEnabled)
        model.queueAgentAutoResume()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(started(model, panes), [])
    }

    @MainActor
    func testResumesOnlyAgentPanesWithConversation() async throws {
        let (model, shellPane, panes) = try await makeModel(agents: 2)
        defer { cleanUp(model) }
        // A third agent pane without a recorded conversation stays stopped too.
        let split = await model.splitPane(shellPane, axis: .y, startSession: false)
        let bare = try XCTUnwrap(split)
        model.publish(try await model.service.execute(.configureStoppedSession(paneID: bare, launch: .agent(AgentLaunch(agentID: "conv", directory: nil)))).snapshot)
        model.agentAutoResumeEnabled = true
        model.queueAgentAutoResume()
        for (index, pane) in panes.enumerated() {
            try await waitFor("pane \(index) resumes its own conversation") { self.text(model, pane).contains("AGENT-UP --resume conv-\(index)") }
        }
        XCTAssertEqual(model.terminals[shellPane]?.sessionState, .running, "The shell pane was already running and is untouched")
        XCTAssertEqual(model.terminals[bare]?.sessionState, .stopped, "No conversation, no automatic start")
    }

    @MainActor
    func testAtMostFourStartingAtOnce() async throws {
        let (model, _, panes) = try await makeModel(agents: 6)
        defer { cleanUp(model) }
        model.agentAutoResumeEnabled = true
        model.queueAgentAutoResume()
        try await waitFor("four start") { self.started(model, panes).count == 4 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(started(model, panes).count, 4, "The rest wait for a slot")
        let order = try XCTUnwrap(model.presentation.selectedTab?.root.paneIDs).filter(panes.contains)
        XCTAssertEqual(Set(started(model, panes)), Set(order.prefix(4)), "In sidebar order")
        // The first agent's hooks speaking frees its slot.
        let session = try XCTUnwrap(model.terminals[order[0]]?.sessionID)
        model.receiveAgentEvent(sessionID: session, event: "start")
        try await waitFor("a fifth starts") { self.started(model, panes).count == 5 }
    }

    @MainActor
    func testSkipsDisconnectedRemoteWorkspace() async throws {
        let (model, _, _) = try await makeModel(agents: 0)
        defer { cleanUp(model) }
        let host = UUID()
        let created = try await model.service.execute(.createRemoteSpace(name: "R", hostID: host))
        model.publish(created.snapshot)
        let space = try XCTUnwrap(created.snapshot.spaces.first { $0.remoteHostID == host })
        let pane = try XCTUnwrap(created.snapshot.tabs[space.activeTabID]?.activePaneID)
        // A restore attaches a terminal to every pane, remote ones included.
        if model.terminals[pane] == nil, let workspacePane = model.snapshot.panes[pane] { model.attachTerminal(workspacePane) }
        let remote = AgentLaunch(agentID: "conv", directory: nil, hostID: host)
        model.publish(try await model.service.execute(.configureStoppedSession(paneID: pane, launch: .agent(remote))).snapshot)
        model.agentConversations[pane] = AgentConversationEntry(paneID: pane, agentID: "conv", machine: .host(host), conversationID: "remote-1", reportedAt: Date())
        model.agentAutoResumeEnabled = true
        model.queueAgentAutoResume()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.terminals[pane]?.sessionState, .stopped, "No link is opened for it")
        XCTAssertEqual(model.autoResumeQueue, [pane], "It waits for the link")
        // The host may still run this pane's agent: nothing starts while the link connects, or before its kept sessions were adopted.
        model.remoteLinks[host] = .connecting
        model.remoteLinks[host] = .connected
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.terminals[pane]?.sessionState, .stopped, "Not before the host's sessions were adopted")
        XCTAssertEqual(model.autoResumeQueue, [pane])
        model.remoteSessionsReconciled.insert(host)
        model.drainAgentAutoResume()
        XCTAssertEqual(model.autoResumeQueue, [], "Once they were, it takes its turn")
        XCTAssertTrue(model.autoResumeStarting.contains(pane))
        // An ID recorded for this Mac is never used on the host.
        model.agentConversations[pane] = AgentConversationEntry(paneID: pane, agentID: "conv", machine: .local, conversationID: "local-1", reportedAt: Date())
        XCTAssertNil(model.resumableConversation(paneID: pane))
    }

    @MainActor
    func testWaitsForUnlock() async throws {
        let (model, _, panes) = try await makeModel(agents: 1)
        defer { cleanUp(model) }
        model.agentAutoResumeEnabled = true
        model.isLocked = true
        model.queueAgentAutoResume()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(started(model, panes), [], "Nothing starts behind the lock screen")
        model.isLocked = false
        model.drainAgentAutoResume()
        try await waitFor("it starts after unlock") { self.text(model, panes[0]).contains("AGENT-UP --resume conv-0") }
    }

    @MainActor
    func testSkipsWorkspaceInRecovery() async throws {
        // An unreadable workspace file puts the model in recovery.
        let state = scratch.appendingPathComponent("recovery")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: state.appendingPathComponent("workspace.json"))
        let preferences = try XCTUnwrap(UserDefaults(suiteName: "trellis-aar-\(UUID().uuidString)"))
        preferences.set(true, forKey: AppWorkspaceModel.agentAutoResumeKey)
        let model = AppWorkspaceModel(store: try WorkspaceStore(), preferences: preferences, persistence: WorkspacePersistence(directory: state))
        _ = await model.loadWorkspace()
        XCTAssertNotNil(model.recoveryMessage)
        let pane = UUID()
        model.autoResumeQueue = [pane]
        model.drainAgentAutoResume()
        XCTAssertEqual(model.autoResumeQueue, [pane], "Nothing is taken from the queue while in recovery")
        model.queueAgentAutoResume()
        XCTAssertEqual(model.autoResumeQueue, [pane], "Nor queued")
    }

    /// FR-AR07: a workspace in recovery shows a temporary workspace; its missing panes close nothing, so their recorded
    /// conversations stay for the backup or the next launch.
    @MainActor
    func testRecoveryKeepsRecordedConversations() async throws {
        let state = scratch.appendingPathComponent("recovery-keep")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: state.appendingPathComponent("workspace.json"))
        let store = AgentConversationStore(stateDirectory: scratch.appendingPathComponent("conversations-keep"))
        let pane = UUID()
        await store.record(paneID: pane, agentID: "conv", machine: .local, conversationID: "kept-1")
        let preferences = try XCTUnwrap(UserDefaults(suiteName: "trellis-aar-\(UUID().uuidString)"))
        let model = AppWorkspaceModel(store: try WorkspaceStore(), preferences: preferences, persistence: WorkspacePersistence(directory: state))
        model.agentConversationStore = store
        _ = await model.loadWorkspace()
        XCTAssertNotNil(model.recoveryMessage)
        // As at launch: the host library prunes, then the snapshot is published again.
        await model.retainAgentConversations(hosts: [])
        await model.refresh()
        model.recordAgentConversation(paneID: UUID(), event: "info conversation=other")
        try await Task.sleep(for: .milliseconds(200))
        let kept = await store.entry(paneID: pane)
        XCTAssertEqual(kept?.conversationID, "kept-1", "Recovery never deletes a pane's conversation")
    }

    @MainActor
    func testFailedAutoResumeNotRepeatedNextLaunch() async throws {
        let (model, _, panes) = try await makeModel(agents: 1, conversations: ["missing"])
        defer { cleanUp(model) }
        let pane = panes[0]
        await model.agentConversationStore?.record(paneID: pane, agentID: "conv", machine: .local, conversationID: "missing")
        model.agentAutoResumeEnabled = true
        model.queueAgentAutoResume()
        try await waitFor("the resume fails") { model.agentResumeFailures.contains(pane) }
        XCTAssertEqual(model.agentConversations[pane]?.autoResumeBlocked, true)
        try await Task.sleep(for: .milliseconds(100))
        let stored = await model.agentConversationStore?.entry(paneID: pane)
        XCTAssertEqual(stored?.autoResumeBlocked, true, "Remembered for the next launch")

        await model.restartPane(pane, startSession: false)
        model.queueAgentAutoResume()
        XCTAssertEqual(model.autoResumeQueue, [], "Not tried again automatically")
        // Resuming by hand lets it be tried again next time.
        await model.resumeAgentConversation(paneID: pane)
        XCTAssertEqual(model.agentConversations[pane]?.autoResumeBlocked, false)
    }

    @MainActor
    func testShellTypedAgentNeverAutoResumed() async throws {
        let (model, shellPane, _) = try await makeModel(agents: 0)
        defer { cleanUp(model) }
        model.terminals[shellPane]?.requestTermination(force: true)
        try await waitFor("the shell ends") { [.exited, .failed].contains(model.terminals[shellPane]?.sessionState) }
        await model.restartPane(shellPane, startSession: false)
        // Even with an entry (as if a typed agent had reported one), a shell pane has no agent launch to resume.
        model.agentConversations[shellPane] = AgentConversationEntry(paneID: shellPane, agentID: "conv", machine: .local, conversationID: "typed", reportedAt: Date())
        model.agentAutoResumeEnabled = true
        model.queueAgentAutoResume()
        XCTAssertEqual(model.autoResumeQueue, [])
        XCTAssertEqual(model.terminals[shellPane]?.sessionState, .stopped)
        model.recordAgentConversation(paneID: shellPane, event: "info conversation=other")
        XCTAssertEqual(model.agentConversations[shellPane]?.conversationID, "typed", "A shell pane never records one")
    }

    /// Recover Backup brings the recovered panes' conversations back, as a launch does.
    @MainActor
    func testRecoverBackupBringsConversationsBack() async throws {
        let state = scratch.appendingPathComponent("backup-recovery")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let store = try WorkspaceStore()
        let saved = try await store.execute(.createSpace(name: "Saved")).snapshot
        let pane = try XCTUnwrap(saved.panes.keys.first)
        try WorkspaceSnapshotCodec.encode(saved, settings: WorkspaceSettings()).write(to: state.appendingPathComponent("workspace.backup.json"))
        try Data("{not json".utf8).write(to: state.appendingPathComponent("workspace.json"))
        let conversations = AgentConversationStore(stateDirectory: scratch.appendingPathComponent("backup-conversations"))
        await conversations.record(paneID: pane, agentID: "conv", machine: .local, conversationID: "recovered-1")
        await conversations.flush()

        let preferences = try XCTUnwrap(UserDefaults(suiteName: "trellis-aar-\(UUID().uuidString)"))
        let model = AppWorkspaceModel(store: try WorkspaceStore(), preferences: preferences, persistence: WorkspacePersistence(directory: state))
        model.agentConversationStore = AgentConversationStore(stateDirectory: scratch.appendingPathComponent("backup-conversations"))
        defer { cleanUp(model) }
        _ = await model.loadWorkspace()
        XCTAssertNotNil(model.recoveryMessage)
        XCTAssertNil(model.agentConversations[pane], "Not loaded while in recovery")
        await model.recoverWorkspace(useBackup: true)
        XCTAssertNil(model.recoveryMessage)
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "recovered-1")
    }

    /// A stopped pane whose session the broker still runs wasn't lost, only not adopted: no second agent starts on its
    /// conversation. The other pane's session is gone, so it resumes.
    @MainActor
    func testPaneWhoseSessionTheBrokerStillRunsIsNotResumed() async throws {
        let (model, _, panes) = try await makeModel(agents: 2)
        defer { cleanUp(model) }
        let broker = FakeSessionBroker()
        let kept = try XCTUnwrap(model.snapshot.panes[panes[0]]?.sessionID)
        // Listed as running, but the adoption fails.
        broker.listing = .sessions([BrokerSessionSummary(sessionID: kept, running: true, exitCode: nil)])
        model.sessionBroker = broker
        model.confirmStopOrphans = { _ in false }
        _ = await model.reattachBrokerSessions()
        XCTAssertEqual(model.terminals[panes[0]]?.sessionState, .stopped)
        model.agentAutoResumeEnabled = true
        model.queueAgentAutoResume()
        XCTAssertEqual(model.autoResumeStarting, [panes[1]], "Only the pane whose session is gone")
        XCTAssertEqual(model.autoResumeQueue, [])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.terminals[panes[0]]?.sessionState, .stopped)
    }

    /// A broker that can't be listed (incompatible and left running) may still run every local agent.
    @MainActor
    func testUnlistedBrokerLeftRunningResumesNoLocalPane() async throws {
        let (model, _, panes) = try await makeModel(agents: 1)
        defer { cleanUp(model) }
        let broker = FakeSessionBroker()
        broker.listing = .incompatible
        model.sessionBroker = broker
        model.confirmStopOrphans = { _ in false }
        _ = await model.reattachBrokerSessions()
        model.agentAutoResumeEnabled = true
        model.queueAgentAutoResume()
        XCTAssertEqual(model.autoResumeStarting, [])
        XCTAssertEqual(started(model, panes), [])
        // Stopped at the user's word, nothing of it is left to collide with.
        model.confirmStopOrphans = { _ in true }
        _ = await model.reattachBrokerSessions()
        model.queueAgentAutoResume()
        XCTAssertEqual(model.autoResumeStarting, [panes[0]])
    }

    /// Recover Backup: the recovered pane adopts the session the broker kept (launch had no pane for it) instead of
    /// resuming its conversation beside it, and the orphan question isn't asked twice.
    @MainActor
    func testRecoverBackupAdoptsKeptSessionInsteadOfResuming() async throws {
        let state = scratch.appendingPathComponent("backup-adopt")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let store = try WorkspaceStore()
        var saved = try await store.execute(.createSpace(name: "Saved")).snapshot
        let pane = try XCTUnwrap(saved.panes.keys.first)
        saved = try await store.execute(.configureStoppedSession(paneID: pane, launch: .agent(AgentLaunch(agentID: "conv", directory: nil)))).snapshot
        let session = try XCTUnwrap(saved.panes[pane]?.sessionID)
        try WorkspaceSnapshotCodec.encode(saved, settings: WorkspaceSettings()).write(to: state.appendingPathComponent("workspace.backup.json"))
        try Data("{not json".utf8).write(to: state.appendingPathComponent("workspace.json"))
        let conversations = AgentConversationStore(stateDirectory: scratch.appendingPathComponent("backup-adopt-conversations"))
        await conversations.record(paneID: pane, agentID: "conv", machine: .local, conversationID: "kept-1")
        await conversations.flush()

        let preferences = try XCTUnwrap(UserDefaults(suiteName: "trellis-aar-\(UUID().uuidString)"))
        preferences.set(true, forKey: AppWorkspaceModel.agentAutoResumeKey)
        let model = AppWorkspaceModel(store: try WorkspaceStore(), preferences: preferences, persistence: WorkspacePersistence(directory: state))
        model.agentCatalog = AgentCatalogSnapshot(definitions: [agent])
        model.agentConversationStore = AgentConversationStore(stateDirectory: scratch.appendingPathComponent("backup-adopt-conversations"))
        let broker = FakeSessionBroker()
        broker.listing = .sessions([BrokerSessionSummary(sessionID: session, running: true, exitCode: nil)])
        let transport = FakeBrokerTransport(pid: 62_101, running: true)
        broker.adoptions[session] = BrokerAdoption(sessionID: session, processID: 62_101, exitCode: nil, nonce: nil, replay: Data("kept\r\n".utf8), transport: transport)
        model.sessionBroker = broker
        var asked = 0
        model.confirmStopOrphans = { _ in
            asked += 1; return false
        }
        defer { cleanUp(model) }
        _ = await model.loadWorkspace()
        XCTAssertNotNil(model.recoveryMessage)
        XCTAssertEqual(asked, 1, "No pane claims it in the temporary workspace")
        await model.recoverWorkspace(useBackup: true)
        XCTAssertEqual(asked, 1, "Not asked again about the same sessions")
        XCTAssertEqual(model.terminals[pane]?.sessionState, .running, "The kept session is adopted")
        XCTAssertEqual(model.terminals[pane]?.processID, 62_101)
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "kept-1")
        XCTAssertEqual(model.autoResumeStarting, [], "Nothing is resumed beside it")
        XCTAssertEqual(broker.transports.count, 0, "No new session was started")
    }

    /// An agent Trellis stops right after a resume didn't fail to open its conversation: no fallback, and the next launch
    /// resumes it again.
    @MainActor
    func testAgentStoppedByTrellisIsNoFailedResume() async throws {
        let (model, _, panes) = try await makeModel(agents: 1)
        defer { cleanUp(model) }
        let pane = panes[0]
        model.agentAutoResumeEnabled = true
        model.queueAgentAutoResume()
        try await waitFor("it resumes") { self.text(model, pane).contains("AGENT-UP --resume conv-0") }
        model.terminals[pane]?.requestTermination(force: false)
        try await waitFor("it ends") { [.exited, .failed].contains(model.terminals[pane]?.sessionState) }
        XCTAssertFalse(model.agentResumeFailures.contains(pane))
        XCTAssertNotEqual(model.agentConversations[pane]?.autoResumeBlocked, true)
        XCTAssertNil(model.conversationResumes[pane])
    }

    /// A failed resume's fallback is about that session: once the pane gets another, by any route, it is answered.
    @MainActor
    func testReplacedSessionAnswersTheFallback() async throws {
        let (model, _, panes) = try await makeModel(agents: 1, conversations: ["missing"])
        defer { cleanUp(model) }
        let pane = panes[0]
        await model.resumeAgentConversation(paneID: pane)
        try await waitFor("the resume fails") { model.agentResumeFailures.contains(pane) }
        await model.restartPane(pane, startSession: false)
        XCTAssertFalse(model.agentResumeFailures.contains(pane))

        await model.resumeAgentConversation(paneID: pane)
        try await waitFor("it fails again") { model.agentResumeFailures.contains(pane) }
        _ = try await model.automationRestart(pane, allowRunning: false, force: false)
        XCTAssertFalse(model.agentResumeFailures.contains(pane), "Automation's restart too")
    }
}
