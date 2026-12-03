import XCTest
@testable import TrellisCore

/// FR-PS03: records need no heartbeat. Prompts end what was live, a session's end ends it too, and RIS ends everything.
final class ProgramStatusLifetimeTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 0)

    private func status(_ states: [ProgramStatusState]) -> PaneProgramStatus {
        var status = PaneProgramStatus()
        for state in states { status.apply(.report(ProgramStatusReport(id: state.rawValue, state: state)), at: now) }
        return status
    }

    func testPromptMarkDropsWorkingAndBlocked() {
        var records = status([.working, .blocked])
        XCTAssertTrue(records.promptStarted())
        XCTAssertTrue(records.isEmpty)
        XCTAssertFalse(records.promptStarted(), "Nothing left to change")
    }

    func testDoneAndErrorSurvivePrompt() {
        var records = status([.done, .error, .working])
        records.promptStarted()
        XCTAssertEqual(Set(records.records.keys), ["done", "error"])
        XCTAssertEqual(records.shown?.state, .error)
    }

    func testIdleDroppedAtPrompt() {
        var records = status([.idle, .done])
        records.promptStarted()
        XCTAssertEqual(Set(records.records.keys), ["done"])
    }

    func testSessionExitDropsLiveRecords() {
        var records = status([.working, .blocked, .idle, .done, .error])
        XCTAssertTrue(records.sessionEnded())
        XCTAssertEqual(Set(records.records.keys), ["done", "error"], "Done and Error stay until replaced, cleared or reset")
    }

    func testResetClearsAll() {
        var records = status([.working, .done, .error])
        XCTAssertTrue(records.reset())
        XCTAssertTrue(records.isEmpty)
        XCTAssertFalse(records.reset())
    }
}
