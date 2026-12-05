import AppKit
import XCTest
import TrellisCore
import TrellisTerminal
@testable import TrellisUI

/// Agents end to end on this Mac (FR-AG04–FR-AG12). The login shell is a stand-in that runs its `-c` line with /bin/sh,
/// so no user startup file is read; the agents are small scripts.
@MainActor
private final class AgentNotifications: DesktopNotifier {
    var posted: [DesktopNotification] = []
    func post(_ notification: DesktopNotification) { posted.append(notification) }
}

final class AgentLaunchFlowTests: XCTestCase {
    private var scratch: URL!
    private var project: String!
    private var shell: String!
    private var agentScript: String!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("trellis-ag-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        let manager = FileManager.default
        for folder in ["bin", "state", "project"] { try manager.createDirectory(at: scratch.appendingPathComponent(folder), withIntermediateDirectories: true) }
        project = scratch.appendingPathComponent("project").path
        shell = scratch.appendingPathComponent("bin/sh").path
        try "#!/bin/sh\nprintf 'SHELL-UP\\n'\n[ \"$2\" = -c ] && exec /bin/sh -c \"$3\"\nexec /bin/cat\n".write(toFile: shell, atomically: true, encoding: .utf8)
        agentScript = scratch.appendingPathComponent("bin/fake-agent").path
        try "#!/bin/sh\nprintf 'FAKE-AGENT-UP %s %s\\n' \"$PWD\" \"$*\"\nexec /bin/sleep 30\n".write(toFile: agentScript, atomically: true, encoding: .utf8)
        for file in [shell!, agentScript!] { try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file) }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: scratch) }

    private var fake: AgentDefinition {
        AgentDefinition(
            id: "fake", name: "Fake", executable: agentScript, resumeArguments: ["--continue"], integration: .none, icon: .monogram("F"),
            install: ["darwin": AgentInstallRecipe(command: "true")])
    }
    private var missing: AgentDefinition {
        AgentDefinition(id: "missing", name: "Missing", executable: scratch.appendingPathComponent("bin/not-installed").path, install: ["darwin": AgentInstallRecipe(command: "true", requires: ["npm"])])
    }

    @MainActor
    private func makeModel() async throws -> (AppWorkspaceModel, UUID) {
        _ = NSApplication.shared
        let preferences = try XCTUnwrap(UserDefaults(suiteName: "trellis-ag-\(UUID().uuidString)"))
        let model = AppWorkspaceModel(store: try WorkspaceStore(), preferences: preferences, persistence: WorkspacePersistence(directory: scratch.appendingPathComponent("state")))
        _ = await model.loadWorkspace()
        model.confirmCloseSessions = { _ in true }
        model.workspaceIsFrontmost = { true }
        let saved = await model.saveLaunchSettings(shell: shell, directory: project)
        XCTAssertTrue(saved)
        model.agentCatalog = AgentCatalogSnapshot(definitions: [fake, missing])
        _ = await model.createSpace(name: "W")
        let pane = try XCTUnwrap(model.presentation.activePane?.id)
        try await waitFor { self.text(model, pane).contains("SHELL-UP") }
        return (model, pane)
    }

    @MainActor
    private func cleanUp(_ model: AppWorkspaceModel) {
        model.terminals.values.forEach {
            $0.requestTermination(force: true); $0.adapter.detach()
        }
    }

    @MainActor
    private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    }

    @MainActor
    private func text(_ model: AppWorkspaceModel, _ pane: UUID) -> String { (try? model.terminals[pane]?.adapter.read(.retainedText)) ?? "" }

    @MainActor
    func testTheAgentButtonOpensTheAgentBesideThePaneWithItsIconAndTitle() async throws {
        let (model, source) = try await makeModel()
        defer { cleanUp(model) }
        let tab = try XCTUnwrap(model.presentation.selectedTab?.id)
        XCTAssertNil(model.tabAgent(tabID: tab), "A shell tab keeps its terminal icon")

        await model.launchAgent("fake", from: source, placement: .split)
        let agentPane = try XCTUnwrap(model.snapshot.tabs[tab]?.activePaneID)
        XCTAssertNotEqual(agentPane, source)
        XCTAssertEqual(model.snapshot.tabs[tab]?.root.paneIDs, [source, agentPane], "A split beside the source pane")
        XCTAssertEqual(model.agentLaunch(paneID: agentPane)?.agentID, "fake")
        try await waitFor { self.text(model, agentPane).contains("FAKE-AGENT-UP") }
        // $PWD names /private/var where the test's path says /var.
        XCTAssertTrue(text(model, agentPane).contains("/trellis-ag-"), "It starts in the pane's directory")
        XCTAssertTrue(text(model, agentPane).contains("/project \n") || text(model, agentPane).contains("/project "), "It starts in the pane's directory")
        XCTAssertEqual(model.tabAgent(tabID: tab)?.id, "fake", "The tab's icon becomes the agent's")
        XCTAssertEqual(model.paneTitle(agentPane), "Fake · project")
        XCTAssertNil(model.snapshot.panes[source].flatMap { model.agentLaunch(paneID: $0.id) }, "The shell is left untouched")

        model.terminals[agentPane]?.requestTermination(force: true)
        try await waitFor { [.exited, .failed].contains(model.terminals[agentPane]?.sessionState) }
        XCTAssertNil(model.tabAgent(tabID: tab), "Back to the terminal icon once the agent exits")

        await model.restartAgent(paneID: agentPane, resume: true)
        try await waitFor { self.text(model, agentPane).contains("--continue") }
        XCTAssertTrue(text(model, agentPane).contains("/project --continue"), "Resume passes the agent's resume arguments")
    }

    @MainActor
    func testTheDefaultNewTabPlacementAndHookEventsDriveTheTabBadge() async throws {
        let (model, source) = try await makeModel()
        defer { cleanUp(model) }
        let firstTab = try XCTUnwrap(model.presentation.selectedTab?.id)
        await model.launchAgent("fake", from: source)
        XCTAssertEqual(model.snapshot.tabs[firstTab]?.root.paneIDs, [source], "The default is a new tab; the source tab is untouched")
        let tab = try XCTUnwrap(model.presentation.selectedTab?.id)
        XCTAssertNotEqual(tab, firstTab)
        let pane = try XCTUnwrap(model.snapshot.tabs[tab]?.activePaneID)
        try await waitFor { self.text(model, pane).contains("FAKE-AGENT-UP") }
        let session = try XCTUnwrap(model.terminals[pane]?.sessionID)

        model.receiveAgentEvent(sessionID: session, event: "working")
        XCTAssertEqual(model.agentBadge(tabID: tab)?.state, .working)
        model.receiveAgentEvent(sessionID: session, event: "not-an-event")
        XCTAssertEqual(model.agentBadge(tabID: tab)?.state, .working, "Unknown events change nothing")
        model.receiveAgentEvent(sessionID: UUID(), event: "error")
        XCTAssertEqual(model.agentBadge(tabID: tab)?.state, .working, "Another session's event never lands here")

        await model.selectTab(firstTab)
        model.receiveAgentEvent(sessionID: session, event: "done")
        XCTAssertEqual(model.agentBadge(tabID: tab)?.state, .done, "Finished out of view: Done shows")
        XCTAssertEqual(model.tabPreviews(spaceID: try XCTUnwrap(model.snapshot.activeSpaceID)).first { $0.id == tab }?.agentState, .done)
        await model.selectTab(tab)
        XCTAssertNil(model.agentBadge(tabID: tab), "Seeing it clears Done")

        model.terminals[pane]?.onAttentionRequested?()
        XCTAssertEqual(model.agentStates[pane]?.state, .done, "A bell after a finished turn isn't a question")
        model.receiveAgentEvent(sessionID: session, event: "needs-input")
        XCTAssertEqual(model.agentBadge(tabID: tab)?.state, .needsInput)
    }

    @MainActor
    func testAgentNotificationsNameTheSpaceAndTab() async throws {
        let (model, source) = try await makeModel()
        defer { cleanUp(model) }
        let notifier = AgentNotifications()
        model.desktopNotifier = notifier
        let firstTab = try XCTUnwrap(model.presentation.selectedTab?.id)
        await model.launchAgent("fake", from: source)
        let tab = try XCTUnwrap(model.presentation.selectedTab?.id)
        let pane = try XCTUnwrap(model.snapshot.tabs[tab]?.activePaneID)
        try await waitFor { self.text(model, pane).contains("FAKE-AGENT-UP") }
        let session = try XCTUnwrap(model.terminals[pane]?.sessionID)
        await model.renameTab(tab, title: "Review")
        await model.selectTab(firstTab)
        model.receiveAgentEvent(sessionID: session, event: "needs-input")
        model.receiveAgentEvent(sessionID: session, event: "working")
        model.receiveAgentEvent(sessionID: session, event: "done")
        XCTAssertEqual(
            notifier.posted,
            [
                DesktopNotification(paneID: pane, title: "Fake needs you", subtitle: "W › Review", body: "Waiting for your input"),
                DesktopNotification(paneID: pane, title: "Fake finished", subtitle: "W › Review", body: "Finished its turn")
            ])
    }

    @MainActor
    func testAMissingAgentOffersItsInstallerAndRunsItInThePane() async throws {
        let (model, source) = try await makeModel()
        defer { cleanUp(model) }
        await model.launchAgent("missing", from: source)
        try await waitFor { model.agentInstallOffer != nil }
        let offer = try XCTUnwrap(model.agentInstallOffer)
        XCTAssertEqual(offer.agent.id, "missing")
        XCTAssertNil(offer.hostID)
        XCTAssertEqual(offer.recipe?.command, "true")
        XCTAssertFalse(offer.afterInstall)
        XCTAssertEqual(model.agentAvailability["missing"], .missing)

        // The installer runs first in the same pane; the agent is still missing afterwards, which the offer then says.
        await model.installAgent(offer)
        XCTAssertNil(model.agentInstallOffer)
        try await waitFor { model.agentInstallOffer != nil }
        XCTAssertEqual(model.agentInstallOffer?.afterInstall, true)
        XCTAssertEqual(model.agentInstallOffer?.paneID, offer.paneID)
    }

    @MainActor
    func testThisTabRunsTheAgentInPlaceOfTheIdleShellOnlyInATabWithoutAnAgent() async throws {
        let (model, source) = try await makeModel()
        defer { cleanUp(model) }
        let tab = try XCTUnwrap(model.presentation.selectedTab?.id)
        let terminal = try XCTUnwrap(model.terminals[source])
        let shellSession = terminal.sessionID
        var asked: [String] = [], accept = false
        model.confirmReplaceShell = {
            asked.append($0); return accept
        }
        model.agentPlacement = .currentTab
        XCTAssertTrue(model.canLaunchAgentInFocusedPane)
        XCTAssertEqual(model.effectiveAgentPlacement, .currentTab)

        await model.launchAgentFromSidebar("fake", resume: false)
        XCTAssertNotNil(model.errorMessage, "Without shell marks the shell's state is unknown, so it is never ended")
        XCTAssertEqual(model.terminals[source]?.sessionState, .running)
        XCTAssertNil(model.agentLaunch(paneID: source))

        model.errorMessage = nil
        terminal.onShellIntegrationEvent?(.promptStart(directory: nil))
        terminal.onShellIntegrationEvent?(.commandStart(commandLine: "make"))
        await model.launchAgentFromSidebar("fake", resume: false)
        XCTAssertNotNil(model.errorMessage, "A running command is never cut off")
        XCTAssertEqual(model.terminals[source]?.sessionState, .running)

        XCTAssertEqual(asked, [], "Refusals never ask")

        model.errorMessage = nil
        terminal.onShellIntegrationEvent?(.promptStart(directory: nil))
        await model.launchAgentFromSidebar("fake", resume: false)
        XCTAssertEqual(asked, ["Fake"], "Replacing a running shell asks first, naming the agent")
        XCTAssertNil(model.errorMessage, "Cancel is quiet")
        XCTAssertEqual(model.terminals[source]?.sessionState, .running, "Cancel leaves the shell running")
        XCTAssertEqual(model.terminals[source]?.sessionID, shellSession)
        XCTAssertNil(model.agentLaunch(paneID: source))

        accept = true
        await model.launchAgentFromSidebar("fake", resume: false)
        XCTAssertEqual(asked, ["Fake", "Fake"])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.presentation.selectedTab?.id, tab, "No new tab")
        XCTAssertEqual(model.snapshot.tabs[tab]?.root.paneIDs, [source], "No split: the same pane")
        XCTAssertEqual(model.agentLaunch(paneID: source)?.agentID, "fake")
        XCTAssertNotEqual(model.terminals[source]?.sessionID, shellSession, "A new session replaces the shell's")
        try await waitFor { self.text(model, source).contains("FAKE-AGENT-UP") }
        XCTAssertTrue(text(model, source).contains("/project"), "It starts in the shell's folder")

        XCTAssertTrue(model.agentRunning(inTab: tab))
        XCTAssertFalse(model.canLaunchAgentInFocusedPane, "This Pane isn't offered while the pane runs an agent")
        XCTAssertEqual(model.effectiveAgentPlacement, .tab, "New Tab stands in for it")
        XCTAssertEqual(model.agentPlacement, .currentTab, "The choice itself is kept")
        await model.launchAgent("fake", from: source, placement: .currentTab)
        XCTAssertNotNil(model.errorMessage, "A second agent never replaces the first")
        XCTAssertEqual(model.terminals[source]?.sessionState, .running)

        // Another split of the same tab takes its own agent in place, while the first one keeps running.
        model.errorMessage = nil
        let split = await model.splitPane(source, axis: .x, startSession: false)
        let sibling = try XCTUnwrap(split)
        _ = await model.selectPane(sibling)
        XCTAssertTrue(model.canLaunchAgentInFocusedPane, "This Pane is offered in a split beside an agent")
        XCTAssertEqual(model.effectiveAgentPlacement, .currentTab)
        await model.launchAgentFromSidebar("fake", resume: false)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.snapshot.tabs[tab]?.root.paneIDs, [source, sibling], "No new tab or split")
        XCTAssertEqual(model.agentLaunch(paneID: sibling)?.agentID, "fake")
        try await waitFor { self.text(model, sibling).contains("FAKE-AGENT-UP") }
        XCTAssertEqual(model.terminals[source]?.sessionState, .running, "The first agent is untouched")
        await model.closePane(sibling)
        _ = await model.selectPane(source)

        // Once the agent exits, the pane is reused without asking: nothing runs in it.
        model.errorMessage = nil
        model.terminals[source]?.requestTermination(force: true)
        try await waitFor { [.exited, .failed].contains(model.terminals[source]?.sessionState) }
        XCTAssertTrue(model.canLaunchAgentInFocusedPane)
        await model.launchAgentFromSidebar("fake", resume: true)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(asked.count, 2, "A finished pane is reused without a confirmation")
        XCTAssertEqual(model.snapshot.tabs[tab]?.root.paneIDs, [source])
        try await waitFor { self.text(model, source).contains("--continue") }
        XCTAssertEqual(model.terminals[source]?.sessionState, .running)
    }

    @MainActor
    func testTheCommandPaletteListsAgentsForTheFocusedPane() async throws {
        let (model, source) = try await makeModel()
        defer { cleanUp(model) }
        let items = model.commandPaletteItems.filter { $0.kind == .agent }
        XCTAssertEqual(items.map(\.title), ["Launch Agent: Fake", "Launch Agent: Missing"])
        let firstTab = try XCTUnwrap(model.presentation.selectedTab?.id)
        await model.performCommandPaletteTarget(.agent("fake"), modifier: .none)
        let tab = try XCTUnwrap(model.presentation.selectedTab)
        XCTAssertNotEqual(tab.id, firstTab, "Return opens a new tab")
        XCTAssertEqual(model.agentLaunch(paneID: tab.activePaneID)?.agentID, "fake")
        await model.selectTab(firstTab)
        await model.performCommandPaletteTarget(.agent("fake"), modifier: .option)
        let split = try XCTUnwrap(model.presentation.selectedTab)
        XCTAssertEqual(split.id, firstTab, "⌥Return splits the focused pane")
        XCTAssertEqual(split.root.paneIDs.first, source)
        XCTAssertEqual(model.agentLaunch(paneID: split.activePaneID)?.agentID, "fake")
    }
}

/// FR-AR05, FR-AR06: each pane resumes its own conversation, and a conversation that can't be opened falls back safely.
extension AgentLaunchFlowTests {
    /// Prints its arguments and keeps running; with `--resume missing` it fails at once, as an agent does for a deleted transcript.
    private func writeConversationAgent() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("trellis-ar-\(UUID().uuidString.prefix(8))").path
        try """
        #!/bin/sh
        printf 'CONV-AGENT-UP %s\\n' "$*"
        case "$*" in *"--resume missing"*) printf 'No conversation found\\n'; exit 1;; esac
        exec /bin/sleep 30
        """.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return path
    }

    @MainActor
    private func conversationModel(withKey: Bool = true) async throws -> (AppWorkspaceModel, UUID, AgentConversationStore) {
        let (model, source) = try await makeModel()
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("trellis-ar-state-\(UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: state) }
        let store = AgentConversationStore(stateDirectory: state)
        model.agentConversationStore = store
        let agent = AgentDefinition(
            id: "conv", name: "Conv", executable: try writeConversationAgent(), resumeArguments: ["--continue"], integration: .none, icon: .monogram("C"),
            resumeConversationArguments: withKey ? ["--resume", "{conversation}"] : nil)
        model.agentCatalog = AgentCatalogSnapshot(definitions: model.agentCatalog.definitions + [agent])
        await model.launchAgent("conv", from: source, placement: .split)
        let pane = try XCTUnwrap(model.presentation.selectedTab?.activePaneID)
        try await waitFor { self.text(model, pane).contains("CONV-AGENT-UP") }
        return (model, pane, store)
    }

    @MainActor
    private func report(_ model: AppWorkspaceModel, _ pane: UUID, _ conversation: String) throws {
        let session = try XCTUnwrap(model.terminals[pane]?.sessionID)
        model.receiveAgentEvent(sessionID: session, event: "start")
        model.receiveAgentEvent(sessionID: session, event: "info conversation=\(conversation)")
    }

    @MainActor
    private func endAgent(_ model: AppWorkspaceModel, _ pane: UUID) async throws {
        model.terminals[pane]?.requestTermination(force: true)
        try await waitFor { [.exited, .failed].contains(model.terminals[pane]?.sessionState) }
    }

    @MainActor
    func testStoppedPaneWithConversationOffersResumeConversation() async throws {
        let (model, pane, store) = try await conversationModel()
        defer { cleanUp(model) }
        let session = try XCTUnwrap(model.terminals[pane]?.sessionID)
        model.receiveAgentEvent(sessionID: session, event: "info conversation=early")
        XCTAssertNil(model.agentConversations[pane], "Like the settings, only after the agent's own hooks spoke")
        try report(model, pane, "conv-1")
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "conv-1")
        model.receiveAgentEvent(sessionID: session, event: "info conversation=-rf")
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "conv-1", "An unsafe ID changes nothing")
        try report(model, pane, "conv-2")
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "conv-2", "The latest report wins (/clear)")
        try await Task.sleep(for: .milliseconds(100))
        let stored = await store.entry(paneID: pane)
        XCTAssertEqual(stored?.conversationID, "conv-2")
        XCTAssertEqual(stored?.target, .local)

        try await endAgent(model, pane)
        await model.restartPane(pane, startSession: false)
        XCTAssertEqual(model.terminals[pane]?.sessionState, .stopped)
        XCTAssertEqual(model.resumableConversation(paneID: pane), "conv-2", "The stopped pane offers Resume Conversation")
        await model.resumeAgentConversation(paneID: pane)
        try await waitFor { self.text(model, pane).contains("CONV-AGENT-UP --resume conv-2") }
        XCTAssertFalse(text(model, pane).contains("--continue"), "Its own conversation, not the folder's newest")
    }

    @MainActor
    func testPaneWithoutConversationOffersResumeLast() async throws {
        let (model, pane, _) = try await conversationModel()
        defer { cleanUp(model) }
        try await endAgent(model, pane)
        XCTAssertNil(model.resumableConversation(paneID: pane))
        await model.resumeAgentConversation(paneID: pane)
        try await waitFor { self.text(model, pane).contains("CONV-AGENT-UP --continue") }
    }

    @MainActor
    func testDefinitionWithoutKeyUsesResumeArguments() async throws {
        let (model, pane, _) = try await conversationModel(withKey: false)
        defer { cleanUp(model) }
        try report(model, pane, "conv-1")
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "conv-1", "Recorded all the same")
        try await endAgent(model, pane)
        XCTAssertNil(model.resumableConversation(paneID: pane), "Resume Last Conversation")
        await model.resumeAgentConversation(paneID: pane)
        try await waitFor { self.text(model, pane).contains("CONV-AGENT-UP --continue") }
    }

    @MainActor
    func testFastFailedResumeShowsFallbackAndKeepsId() async throws {
        let (model, pane, _) = try await conversationModel()
        defer { cleanUp(model) }
        try report(model, pane, "missing")
        try await endAgent(model, pane)
        await model.resumeAgentConversation(paneID: pane)
        try await waitFor { model.agentResumeFailures.contains(pane) }
        XCTAssertTrue(text(model, pane).contains("No conversation found"))
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "missing", "Kept until the user chooses")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNotEqual(model.terminals[pane]?.sessionState, .running, "Nothing restarts by itself")

        await model.restartAgent(paneID: pane, resume: true)
        XCTAssertFalse(model.agentResumeFailures.contains(pane), "Choosing Resume Last Conversation answers it")
        try await waitFor { self.text(model, pane).contains("CONV-AGENT-UP --continue") }
    }

    @MainActor
    func testExit127StillOpensInstaller() async throws {
        let (model, source) = try await makeModel()
        defer { cleanUp(model) }
        let missing = AgentDefinition(
            id: "gone", name: "Gone", executable: scratch.appendingPathComponent("bin/not-there").path, resumeArguments: ["--continue"],
            install: ["darwin": AgentInstallRecipe(command: "true")], resumeConversationArguments: ["--resume", "{conversation}"])
        model.agentCatalog = AgentCatalogSnapshot(definitions: model.agentCatalog.definitions + [missing])
        await model.launchAgent("gone", from: source, placement: .split)
        let pane = try XCTUnwrap(model.presentation.selectedTab?.activePaneID)
        try await waitFor { model.agentInstallOffer != nil }
        model.agentInstallOffer = nil
        model.agentConversations[pane] = AgentConversationEntry(paneID: pane, agentID: "gone", machine: .local, conversationID: "c1", reportedAt: Date())
        await model.resumeAgentConversation(paneID: pane)
        try await waitFor { model.agentInstallOffer != nil }
        XCTAssertFalse(model.agentResumeFailures.contains(pane), "A missing agent is offered its installer, not the conversation fallback")
    }

    @MainActor
    func testStartNewReplacesIdAfterFirstReport() async throws {
        let (model, pane, store) = try await conversationModel()
        defer { cleanUp(model) }
        try report(model, pane, "missing")
        try await endAgent(model, pane)
        await model.resumeAgentConversation(paneID: pane)
        try await waitFor { model.agentResumeFailures.contains(pane) }

        await model.restartAgent(paneID: pane, resume: false)
        XCTAssertFalse(model.agentResumeFailures.contains(pane))
        try await waitFor { self.text(model, pane).components(separatedBy: "CONV-AGENT-UP").count > 3 }
        XCTAssertEqual(model.terminals[pane]?.sessionState, .running, "Started without resume arguments")
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "missing", "Kept until the new conversation reports its own")
        try report(model, pane, "fresh-1")
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "fresh-1")
        try await Task.sleep(for: .milliseconds(100))
        await store.flush()
        let stored = await store.entry(paneID: pane)
        XCTAssertEqual(stored?.conversationID, "fresh-1")
    }

    @MainActor
    func testClosingAnAgentPaneForgetsItsConversation() async throws {
        let (model, pane, store) = try await conversationModel()
        defer { cleanUp(model) }
        try report(model, pane, "conv-1")
        try await endAgent(model, pane)
        await model.closePane(pane)
        XCTAssertNil(model.agentConversations[pane])
        try await Task.sleep(for: .milliseconds(100))
        await store.flush()
        let stored = await store.entry(paneID: pane)
        XCTAssertNil(stored)
    }

    /// One datagram may carry the settings and the conversation together; both count.
    @MainActor
    func testCombinedInfoAppliesSettingsAndConversation() async throws {
        let (model, pane, _) = try await conversationModel()
        defer { cleanUp(model) }
        let session = try XCTUnwrap(model.terminals[pane]?.sessionID)
        model.receiveAgentEvent(sessionID: session, event: "start")
        model.receiveAgentEvent(sessionID: session, event: "info effort=high model=claude-opus-5-5 conversation=both-1")
        XCTAssertEqual(model.agentConversations[pane]?.conversationID, "both-1")
        XCTAssertEqual(model.agentStates[pane]?.settings, AgentSettings(model: "claude-opus-5-5", effort: "high"))
    }

    /// The same conversation reported with every turn refreshes its time at most every ten minutes.
    @MainActor
    func testRepeatedReportsRefreshAtMostEveryTenMinutes() async throws {
        let (model, pane, _) = try await conversationModel()
        defer { cleanUp(model) }
        var now = Date(timeIntervalSince1970: 1_900_000_000)
        model.activityNow = { now }
        try report(model, pane, "same-1")
        let first = try XCTUnwrap(model.agentConversations[pane]?.reportedAt)
        now += 300
        try report(model, pane, "same-1")
        XCTAssertEqual(model.agentConversations[pane]?.reportedAt, first, "Nothing new to write")
        now += 301
        try report(model, pane, "same-1")
        XCTAssertEqual(model.agentConversations[pane]?.reportedAt, now)
    }

    /// Automation reports only the conversation of the agent the pane runs now, on its machine.
    @MainActor
    func testAnotherAgentsConversationIsNotReported() async throws {
        let (model, pane, _) = try await conversationModel()
        defer { cleanUp(model) }
        try report(model, pane, "mine-1")
        XCTAssertEqual(model.reportedConversation(paneID: pane), "mine-1")
        model.agentConversations[pane] = AgentConversationEntry(paneID: pane, agentID: "fake", machine: .local, conversationID: "other-1", reportedAt: Date())
        XCTAssertNil(model.reportedConversation(paneID: pane), "Recorded by another agent this pane ran before")
        model.agentConversations[pane] = AgentConversationEntry(paneID: pane, agentID: "conv", machine: .host(UUID()), conversationID: "remote-1", reportedAt: Date())
        XCTAssertNil(model.reportedConversation(paneID: pane), "Recorded on another machine")
    }
}
