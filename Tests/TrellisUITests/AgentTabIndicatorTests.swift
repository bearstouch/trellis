import XCTest
import TrellisCore
@testable import TrellisUI

/// FR-AG10: a working agent shows on the tab's top edge and icon; every other state keeps its capsule.
final class AgentTabIndicatorTests: XCTestCase {
    func testWorkingHasNoCapsuleAndOtherStatesKeepTheirs() {
        XCTAssertNil(TabCapsuleKind.resolve(agentState: .working, waitingForInput: false))
        for state in [AgentState.needsInput, .done, .error] {
            XCTAssertEqual(TabCapsuleKind.resolve(agentState: state, waitingForInput: false), .agent(state))
        }
    }

    func testWorkingAgentNeverGainsTheInputCapsule() {
        XCTAssertNil(TabCapsuleKind.resolve(agentState: .working, waitingForInput: true))
    }

    func testAgentStateOutranksInputAndInputShowsWithoutAnAgent() {
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: .needsInput, waitingForInput: true), .agent(.needsInput))
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: nil, waitingForInput: true), .input)
        XCTAssertNil(TabCapsuleKind.resolve(agentState: nil, waitingForInput: false))
    }

    func testWorkingThreadReplacesTheBusyBarAndTheLabelStripe() {
        XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: false, agentState: .working, busy: true, hasLabel: true), .agentWorking)
    }

    func testProgressOutranksTheWorkingThread() {
        XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: true, agentState: .working, busy: true, hasLabel: true), .progress)
    }

    func testOtherAgentStatesLeaveTheBusyBarAndLabelAsBefore() {
        for state in [AgentState.needsInput, .done, .error] {
            XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: false, agentState: state, busy: true, hasLabel: true), .busy)
            XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: false, agentState: state, busy: false, hasLabel: true), .label)
            XCTAssertNil(TabTopEdgeKind.resolve(hasProgress: false, agentState: state, busy: false, hasLabel: false))
        }
    }

    func testTabsWithoutAnAgentKeepTheirTopEdgeOrder() {
        XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: true, agentState: nil, busy: true, hasLabel: true), .progress)
        XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: false, agentState: nil, busy: true, hasLabel: true), .busy)
        XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: false, agentState: nil, busy: false, hasLabel: true), .label)
    }

    // MARK: Program status (FR-PS05, FR-PS06)

    @MainActor
    private func makeTabs(_ h: Harness) async throws -> (a: UUID, b: UUID, paneA: UUID, paneB: UUID) {
        h.model.workspaceIsFrontmost = { true }
        let created = await h.model.createSpace(name: "W", startSession: false)
        let spaceID = try XCTUnwrap(created)
        let a = try XCTUnwrap(h.model.presentation.selectedTab?.id)
        let tab = await h.model.createTab(spaceID: spaceID, startSessions: false)
        let b = try XCTUnwrap(tab)
        let paneA = try XCTUnwrap(h.model.snapshot.tabs[a]?.activePaneID), paneB = try XCTUnwrap(h.model.snapshot.tabs[b]?.activePaneID)
        await h.model.selectTab(a)
        return (a, b, paneA, paneB)
    }

    @MainActor
    private func report(_ h: Harness, _ pane: UUID, _ payload: String) throws {
        try XCTUnwrap(h.model.terminals[pane]).onProgramStatus?(XCTUnwrap(ProgramStatusMessage.parse(Array(payload.utf8))))
    }

    private func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    @MainActor
    func testBlockedPermissionShowsNeedsApproval() async throws {
        let h = try Harness()
        defer { h.discardPreferences() }
        let t = try await makeTabs(h)
        try report(h, t.paneB, "state=blocked:kind=permission:title=\(b64("Deploy prod"))")
        let badge = try XCTUnwrap(h.model.programBadge(tabID: t.b))
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: nil, program: badge, waitingForInput: false), .program(.blocked, .permission))
        XCTAssertEqual(badge.label, "Needs approval")
        XCTAssertEqual(h.model.displayedProgramStatus(paneID: t.paneB)?.headerText, "Needs approval · Deploy prod")
        await h.model.selectTab(t.b)
        XCTAssertEqual(h.model.programBadge(tabID: t.b)?.state, .blocked, "Needs you lasts even while the tab is selected")
        XCTAssertTrue(try XCTUnwrap(h.model.accessibility.panes.first).value.contains("needs approval: Deploy prod"))
    }

    @MainActor
    func testDoneClearsWhenSeen() async throws {
        let h = try Harness()
        defer { h.discardPreferences() }
        let t = try await makeTabs(h)
        try report(h, t.paneB, "state=done")
        try report(h, t.paneA, "state=error")
        XCTAssertEqual(h.model.programBadge(tabID: t.b)?.state, .done)
        XCTAssertNil(h.model.programBadge(tabID: t.a), "An error in the pane being looked at is seen at once")
        await h.model.selectTab(t.b)
        XCTAssertNil(h.model.programBadge(tabID: t.b), "Seeing the pane clears Done from the tab")
        XCTAssertEqual(h.model.programStatus[t.paneB]?.state, .done, "The record itself stays")
        XCTAssertEqual(h.model.displayedProgramStatus(paneID: t.paneB)?.headerText, "Done")
    }

    @MainActor
    func testHookStateOverridesProgramStatus() async throws {
        let h = try Harness()
        defer { h.discardPreferences() }
        let t = try await makeTabs(h)
        var reducer = AgentStateReducer(integration: .none)
        reducer.apply(.hook(.working))
        h.model.agentStates[t.paneB] = reducer
        try report(h, t.paneB, "state=error")
        XCTAssertNil(h.model.displayedProgramStatus(paneID: t.paneB))
        XCTAssertNil(h.model.programBadge(tabID: t.b))
        XCTAssertEqual(h.model.programStatus[t.paneB]?.state, .error, "Automation still sees the program's own report")
    }

    func testTabMostUrgentAcrossPanesAndSources() {
        let blocked = ProgramStatusShown(state: .blocked, kind: .question), error = ProgramStatusShown(state: .error)
        let working = ProgramStatusShown(state: .working), done = ProgramStatusShown(state: .done)
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: .working, program: blocked, waitingForInput: false), .program(.blocked, .question))
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: .error, program: blocked, waitingForInput: false), .program(.blocked, .question), "Needs you outranks error")
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: .needsInput, program: blocked, waitingForInput: true), .agent(.needsInput))
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: nil, program: error, waitingForInput: true), .input, "A password or bell is needs you too")
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: .done, program: error, waitingForInput: false), .program(.error, nil))
        XCTAssertNil(TabCapsuleKind.resolve(agentState: .working, program: done, waitingForInput: false), "Working outranks done")
        XCTAssertNil(TabCapsuleKind.resolve(agentState: .done, program: working, waitingForInput: false))
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: nil, program: done, waitingForInput: false), .program(.done, nil))
        XCTAssertNil(TabCapsuleKind.resolve(agentState: nil, program: ProgramStatusShown(state: .idle), waitingForInput: false))
        XCTAssertNil(TabCapsuleKind.resolve(agentState: nil, program: done, waitingForInput: false, progressActive: true), "Progress in any pane outranks done")
        XCTAssertNil(TabCapsuleKind.resolve(agentState: .done, program: nil, waitingForInput: false, progressActive: true))
        XCTAssertEqual(TabCapsuleKind.resolve(agentState: nil, program: error, waitingForInput: false, progressActive: true), .program(.error, nil))
    }

    @MainActor
    func testWorkingEdgeAndTiesAcrossPanes() async throws {
        let h = try Harness()
        defer { h.discardPreferences() }
        h.model.activityNow = { Date(timeIntervalSince1970: 1_000) }
        let t = try await makeTabs(h)
        let second = await h.model.splitPane(t.paneB, axis: .x, startSession: false)
        let paneC = try XCTUnwrap(second)
        await h.model.selectTab(t.a)
        try report(h, paneC, "state=working")
        try report(h, t.paneB, "state=blocked:kind=question")
        XCTAssertEqual(h.model.programBadge(tabID: t.b)?.state, .blocked)
        XCTAssertTrue(h.model.programWorking(tabID: t.b), "Another pane's work still moves the edge")
        try report(h, t.paneB, "state=done")
        try report(h, paneC, "state=error")
        try report(h, t.paneB, "state=error")
        XCTAssertEqual(h.model.programBadge(tabID: t.b)?.recordID, "")
        XCTAssertEqual(h.model.programBadge(tabID: t.b), h.model.programStatus[t.paneB], "Equal urgency and time: the first pane in the tab")
    }

    @MainActor
    func testProgramStatusNeverSetsInputCapsule() async throws {
        let h = try Harness()
        defer { h.discardPreferences() }
        let t = try await makeTabs(h)
        try report(h, t.paneB, "state=blocked")
        XCTAssertNil(h.model.inputWaits[t.paneB])
        XCTAssertNil(h.model.inputWait(tabID: t.b))
        h.model.terminals[t.paneB]?.onAttentionRequested?()
        XCTAssertEqual(h.model.inputWait(tabID: t.b), .attention, "A bell still does")
    }

    func testReduceMotionStaticWorkingBar() {
        // Working without a percentage draws the agent's moving edge, which is a static full bar under Reduce Motion.
        XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: false, agentState: nil, programWorking: true, busy: true, hasLabel: true), .agentWorking)
        XCTAssertEqual(TabTopEdgeKind.resolve(hasProgress: true, agentState: nil, programWorking: true, busy: true, hasLabel: true), .progress)
    }

    @MainActor
    func testProgramProgressAndOSC94ShowTheMoreRecent() async throws {
        let h = try Harness()
        defer { h.discardPreferences() }
        var now = Date(timeIntervalSince1970: 1_000)
        h.model.activityNow = { now }
        let t = try await makeTabs(h)
        h.model.terminals[t.paneB]?.onProgress?(TerminalProgressReport(kind: .set, value: 20))
        now.addTimeInterval(1)
        try report(h, t.paneB, "state=working:progress=70")
        XCTAssertEqual(h.model.progress(tabID: t.b), TerminalProgress(state: .normal, percent: 70))
        now.addTimeInterval(1)
        h.model.terminals[t.paneB]?.onProgress?(TerminalProgressReport(kind: .set, value: 30))
        XCTAssertEqual(h.model.progress(tabID: t.b), TerminalProgress(state: .normal, percent: 30))
        h.model.terminals[t.paneB]?.onShellIntegrationEvent?(.promptStart(directory: nil))
        XCTAssertNil(h.model.programStatus[t.paneB], "The prompt ends a working record (FR-PS03)")
    }
}
