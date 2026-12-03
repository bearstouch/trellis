import XCTest
@testable import TrellisCore

final class CopyModeReviewTests: XCTestCase {
    func testCursorClampsToOldestLineWhenEvicted() {
        var state = CopyModeState(cursor: CopyModePosition(row: 3, col: 5))
        state.relocate(cursorRow: 1, anchorRow: nil)
        XCTAssertEqual(state.cursor, CopyModePosition(row: 1, col: 5))
        state.relocate(cursorRow: nil, anchorRow: nil)
        XCTAssertEqual(state.cursor, CopyModePosition(row: 0, col: 0))
        XCTAssertNil(state.selection)
    }

    func testSelectionCutThenClearedByEviction() {
        var state = CopyModeState(cursor: CopyModePosition(row: 6, col: 2), selection: CopyModeSelection(anchor: CopyModePosition(row: 2, col: 4), kind: .character))
        // The anchor's line goes first: the selection keeps what remains, from the oldest line.
        state.relocate(cursorRow: 3, anchorRow: nil)
        XCTAssertEqual(state.selection?.anchor, CopyModePosition(row: 0, col: 0))
        XCTAssertEqual(state.cursor, CopyModePosition(row: 3, col: 2))
        // Then the cursor's: nothing selected is left.
        state.relocate(cursorRow: nil, anchorRow: nil)
        XCTAssertNil(state.selection)
        XCTAssertEqual(state.cursor, CopyModePosition(row: 0, col: 0))
        // Only the cursor's line evicted: the cursor goes to the oldest line and the selection keeps its anchor.
        state = CopyModeState(cursor: CopyModePosition(row: 1, col: 0), selection: CopyModeSelection(anchor: CopyModePosition(row: 5, col: 1), kind: .line))
        state.relocate(cursorRow: nil, anchorRow: 2)
        XCTAssertEqual(state.cursor, CopyModePosition(row: 0, col: 0))
        XCTAssertEqual(state.selection, CopyModeSelection(anchor: CopyModePosition(row: 2, col: 1), kind: .line))
    }

    func testEscapeClearsSelectionBeforeLeaving() {
        let grid = TestCopyGrid(["abc"])
        var state = CopyModeState(cursor: CopyModePosition(row: 0, col: 0))
        _ = state.handle(.character("v"), in: grid)
        XCTAssertEqual(state.handle(.escape, in: grid), .selectionChanged)
        XCTAssertNil(state.selection)
        XCTAssertEqual(state.handle(.escape, in: grid), .exit)
        _ = state.handle(.character("V"), in: grid)
        XCTAssertEqual(state.handle(.character("q"), in: grid), .selectionChanged)
        XCTAssertEqual(state.handle(.character("q"), in: grid), .exit)
        // A pending count is dropped first, so a stray digit doesn't make Escape leave.
        _ = state.handle(.character("4"), in: grid)
        XCTAssertEqual(state.handle(.escape, in: grid), .none)
        XCTAssertEqual(state.handle(.escape, in: grid), .exit)
    }
}
