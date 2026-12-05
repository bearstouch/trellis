import XCTest
@testable import TrellisCore

/// FR-T09: OSC 9;4 progress resolution, staleness, aggregation and text.
final class TerminalProgressTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1000)

    func testReportsResolveLikeTheEngineBar() {
        var tracker = PaneProgressTracker()
        XCTAssertEqual(tracker.apply(.init(kind: .set, value: 50), at: start), TerminalProgress(state: .normal, percent: 50))
        XCTAssertEqual(tracker.apply(.init(kind: .error), at: start), TerminalProgress(state: .error, percent: 50), "An error keeps the last value")
        XCTAssertEqual(tracker.apply(.init(kind: .pause), at: start), TerminalProgress(state: .paused, percent: 50))
        XCTAssertEqual(tracker.apply(.init(kind: .indeterminate), at: start), TerminalProgress(state: .indeterminate))
        XCTAssertEqual(tracker.apply(.init(kind: .pause), at: start)?.percent, 50, "Indeterminate doesn't forget the last value")
        XCTAssertNil(tracker.apply(.init(kind: .remove), at: start))
        XCTAssertNil(tracker.progress)
        XCTAssertEqual(tracker.apply(.init(kind: .pause), at: start)?.percent, 100, "Remove forgets the value; a bare pause shows 100%")
        XCTAssertNil(tracker.apply(.init(kind: .remove), at: start))
        XCTAssertNil(tracker.apply(.init(kind: .error), at: start)?.percent)
        XCTAssertEqual(tracker.apply(.init(kind: .set), at: start)?.percent, 0, "A set without a value is 0%")
        XCTAssertEqual(TerminalProgressReport(kind: .set, value: 250).value, 100)
        XCTAssertEqual(TerminalProgressReport(kind: .set, value: -3).value, 0)
    }

    func testProgressExpiresFifteenSecondsAfterTheLastUpdate() {
        var tracker = PaneProgressTracker()
        XCTAssertNil(tracker.expiresAt)
        tracker.apply(.init(kind: .set, value: 10), at: start)
        tracker.apply(.init(kind: .set, value: 20), at: start.addingTimeInterval(10))
        XCTAssertEqual(tracker.expiresAt, start.addingTimeInterval(25))
        XCTAssertFalse(tracker.expire(at: start.addingTimeInterval(24.9)))
        XCTAssertEqual(tracker.progress?.percent, 20)
        XCTAssertTrue(tracker.expire(at: start.addingTimeInterval(25)))
        XCTAssertNil(tracker.progress)
        XCTAssertNil(tracker.expiresAt)
        XCTAssertFalse(tracker.expire(at: start.addingTimeInterval(100)))
        XCTAssertEqual(tracker.apply(.init(kind: .pause), at: start)?.percent, 100, "Expiry forgets the last value too")
    }

    func testAggregatePrefersErrorThenPauseThenLowestPercentThenIndeterminate() {
        let error = TerminalProgress(state: .error), paused = TerminalProgress(state: .paused, percent: 90)
        let low = TerminalProgress(state: .normal, percent: 20), high = TerminalProgress(state: .normal, percent: 80)
        let unknown = TerminalProgress(state: .indeterminate)
        XCTAssertEqual(TerminalProgress.aggregate([unknown, high, low, paused, error]), error)
        XCTAssertEqual(TerminalProgress.aggregate([unknown, high, paused, low]), paused)
        XCTAssertEqual(TerminalProgress.aggregate([high, unknown, low]), low)
        XCTAssertEqual(TerminalProgress.aggregate([unknown]), unknown)
        XCTAssertNil(TerminalProgress.aggregate([]))
    }

    func testStateIsAlwaysGivenInWords() {
        XCTAssertEqual(TerminalProgress(state: .normal, percent: 50).visibleText, "50%")
        XCTAssertEqual(TerminalProgress(state: .paused, percent: 50).visibleText, "Paused 50%")
        XCTAssertEqual(TerminalProgress(state: .error, percent: 50).visibleText, "Error")
        XCTAssertEqual(TerminalProgress(state: .indeterminate).visibleText, "Working")
        XCTAssertEqual(TerminalProgress(state: .normal, percent: 50).spokenText, "progress 50 percent")
        XCTAssertEqual(TerminalProgress(state: .paused, percent: 50).spokenText, "progress paused at 50 percent")
        XCTAssertEqual(TerminalProgress(state: .error).spokenText, "progress error")
        XCTAssertEqual(TerminalProgress(state: .indeterminate).spokenText, "progress, amount unknown")
    }

    func testPaneAccessibilityValueSpeaksProgress() {
        var snapshot = WorkspaceSnapshot()
        let spaceID = UUID(), tabID = UUID(), paneID = UUID(), sessionID = UUID()
        snapshot.spaces = [Space(id: spaceID, name: "W", tabIDs: [tabID], activeTabID: tabID)]
        snapshot.activeSpaceID = spaceID
        snapshot.tabs[tabID] = WorkspaceTab(id: tabID, spaceID: spaceID, title: "T", root: .pane(paneID), activePaneID: paneID)
        snapshot.panes[paneID] = WorkspacePane(id: paneID, tabID: tabID, sessionID: sessionID)
        let live = [paneID: WorkspaceAccessibility.LiveSession(state: .running, progress: TerminalProgress(state: .normal, percent: 40))]
        XCTAssertEqual(WorkspaceAccessibility(snapshot: snapshot, live: live).panes.first?.value, "Running, progress 40 percent")
    }

    /// FR-PS06: OSC 9;4 and a program's working record both feed the top edge; the more recently updated one shows.
    func testMostRecentOfOSC94AndRecordProgressShown() {
        let osc = TerminalProgress(state: .normal, percent: 20), record = TerminalProgress(state: .normal, percent: 70)
        let early = Date(timeIntervalSinceReferenceDate: 1), late = Date(timeIntervalSinceReferenceDate: 2)
        XCTAssertEqual(TerminalProgress.latest(osc: (osc, early), record: (record, late)), record)
        XCTAssertEqual(TerminalProgress.latest(osc: (osc, late), record: (record, early)), osc)
        XCTAssertEqual(TerminalProgress.latest(osc: nil, record: (record, early)), record)
        XCTAssertEqual(TerminalProgress.latest(osc: (osc, early), record: nil), osc)
        XCTAssertNil(TerminalProgress.latest(osc: nil, record: nil))
        XCTAssertEqual(ProgramStatusShown(state: .working, progress: 70).terminalProgress, record)
        XCTAssertNil(ProgramStatusShown(state: .blocked, progress: 70).terminalProgress, "Only a working record fills the bar")
        XCTAssertNil(ProgramStatusShown(state: .working).terminalProgress, "Without a percentage it is the moving edge instead")
    }

    func testPaneAccessibilityValueSpeaksProgramStatus() {
        var snapshot = WorkspaceSnapshot()
        let spaceID = UUID(), tabID = UUID(), paneID = UUID(), sessionID = UUID()
        snapshot.spaces = [Space(id: spaceID, name: "W", tabIDs: [tabID], activeTabID: tabID)]
        snapshot.activeSpaceID = spaceID
        snapshot.tabs[tabID] = WorkspaceTab(id: tabID, spaceID: spaceID, title: "T", root: .pane(paneID), activePaneID: paneID)
        snapshot.panes[paneID] = WorkspacePane(id: paneID, tabID: tabID, sessionID: sessionID, title: "Server")
        let live = [paneID: WorkspaceAccessibility.LiveSession(state: .running, programStatus: ProgramStatusShown(state: .error))]
        let pane = WorkspaceAccessibility(snapshot: snapshot, live: live).panes.first
        XCTAssertEqual(pane?.label, "Terminal Server")
        XCTAssertEqual(pane?.value, "Running, error")
    }
}
