import XCTest
@testable import TrellisCore

/// A grid of plain rows for motion tests. A wide character (East Asian) covers two columns; a row whose text starts
/// with `\u{1}` is a soft-wrapped continuation of the row above.
struct TestCopyGrid: CopyModeGrid {
    var rows: [[CopyModeCell]] = []
    var wrapped: Set<Int> = []
    var columns: Int
    var visibleTop = 0
    var visibleRows = 4

    init(_ lines: [String], columns: Int = 20, visibleTop: Int = 0, visibleRows: Int = 4) {
        self.columns = columns; self.visibleTop = visibleTop; self.visibleRows = visibleRows
        for (index, line) in lines.enumerated() {
            var text = line
            if text.first == "\u{1}" { wrapped.insert(index); text.removeFirst() }
            var cells: [CopyModeCell] = [], col = 0
            for character in text where col < columns {
                let width = character.unicodeScalars.first.map { (0x1100...0x9FFF).contains($0.value) } == true ? 2 : 1
                cells.append(CopyModeCell(col: col, width: width, character: character))
                col += width
            }
            while col < columns { cells.append(CopyModeCell(col: col, width: 1, character: " ")); col += 1 }
            rows.append(cells)
        }
    }

    var rowCount: Int { rows.count }
    func cells(inRow row: Int) -> [CopyModeCell] { rows.indices.contains(row) ? rows[row] : [] }
    func continuesPreviousRow(_ row: Int) -> Bool { wrapped.contains(row) }
}

final class CopyModeTests: XCTestCase {
    private func keys(_ text: String, _ state: inout CopyModeState, _ grid: TestCopyGrid) -> [CopyModeEffect] {
        text.map { state.handle(.character($0), in: grid) }
    }

    private func at(_ row: Int, _ col: Int) -> CopyModePosition { CopyModePosition(row: row, col: col) }

    func testBasicMotionsMoveByCellAndLine() {
        let grid = TestCopyGrid(["abc", "defg", "hi"])
        var state = CopyModeState(cursor: at(0, 0))
        XCTAssertEqual(state.handle(.character("l"), in: grid), .moved(horizontal: true))
        XCTAssertEqual(state.cursor, at(0, 1))
        XCTAssertEqual(state.handle(.character("j"), in: grid), .moved(horizontal: false))
        XCTAssertEqual(state.cursor, at(1, 1))
        _ = state.handle(.down, in: grid)
        XCTAssertEqual(state.cursor, at(2, 1))
        // The last row: nothing to move to, and no beep.
        XCTAssertEqual(state.handle(.character("j"), in: grid), .none)
        _ = state.handle(.up, in: grid)
        _ = state.handle(.left, in: grid)
        XCTAssertEqual(state.cursor, at(1, 0))
        XCTAssertEqual(state.handle(.character("h"), in: grid), .none)
        _ = state.handle(.right, in: grid)
        _ = state.handle(.character("k"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 1))
    }

    func testCountRepeatsMotionAndCapsAt9999() {
        let grid = TestCopyGrid((1...500).map(String.init))
        var state = CopyModeState(cursor: at(499, 0))
        _ = state.handle(.character("k"), in: grid)
        XCTAssertEqual(state.cursor.row, 498)
        _ = keys("5k", &state, grid)
        XCTAssertEqual(state.cursor.row, 493)
        _ = keys("12j", &state, grid)
        XCTAssertEqual(state.cursor.row, 499)
        _ = keys("123456", &state, grid)
        XCTAssertEqual(state.count, CopyModeState.maximumCount)
        _ = state.handle(.character("k"), in: grid)
        XCTAssertEqual(state.cursor.row, 0)
        XCTAssertNil(state.count)
        _ = state.handle(.character("G"), in: grid)
        XCTAssertEqual(state.cursor.row, 499)
        _ = state.handle(.character("g"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 0))
    }

    func testZeroIsLineStartUnlessAfterDigit() {
        let grid = TestCopyGrid((0..<30).map { "line \($0)" })
        var state = CopyModeState(cursor: at(0, 3))
        XCTAssertEqual(state.handle(.character("0"), in: grid), .moved(horizontal: false))
        XCTAssertEqual(state.cursor, at(0, 0))
        _ = keys("10j", &state, grid)
        XCTAssertEqual(state.cursor, at(10, 0))
    }

    func testWordMotionsTreatPathAsOneWord() {
        let grid = TestCopyGrid(["one two three four", "vim src/main.swift ok", "a=(b)"], columns: 24)
        var state = CopyModeState(cursor: at(0, 0))
        _ = keys("3w", &state, grid)
        XCTAssertEqual(state.cursor, at(0, 14))
        // The line break counts as a blank.
        _ = state.handle(.character("w"), in: grid)
        XCTAssertEqual(state.cursor, at(1, 0))
        _ = state.handle(.character("w"), in: grid)
        XCTAssertEqual(state.cursor, at(1, 4))
        _ = state.handle(.character("e"), in: grid)
        XCTAssertEqual(state.cursor, at(1, 17))
        _ = state.handle(.character("w"), in: grid)
        XCTAssertEqual(state.cursor, at(1, 19))
        _ = state.handle(.character("b"), in: grid)
        XCTAssertEqual(state.cursor, at(1, 4))
        _ = state.handle(.character("b"), in: grid)
        XCTAssertEqual(state.cursor, at(1, 0))
        // Punctuation is its own word for `w`.
        state.cursor = at(2, 0)
        _ = state.handle(.character("w"), in: grid)
        XCTAssertEqual(state.cursor, at(2, 1))
        _ = state.handle(.character("w"), in: grid)
        XCTAssertEqual(state.cursor, at(2, 3))
    }

    func testBigWordMotionsSplitOnWhitespaceOnly() {
        let grid = TestCopyGrid(["a=(b) c,d e"], columns: 16)
        var state = CopyModeState(cursor: at(0, 0))
        _ = state.handle(.character("W"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 6))
        _ = state.handle(.character("E"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 8))
        _ = state.handle(.character("B"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 6))
        _ = state.handle(.character("B"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 0))
    }

    func testWideCharacterIsOneStop() {
        let grid = TestCopyGrid(["漢字ab"], columns: 8)
        var state = CopyModeState(cursor: at(0, 0))
        var stops: [Int] = [state.cursor.col]
        for _ in 0..<3 { _ = state.handle(.character("l"), in: grid); stops.append(state.cursor.col) }
        XCTAssertEqual(stops, [0, 2, 4, 5])
        // Moving down onto a wide character's second column lands on its first.
        let tall = TestCopyGrid(["abcd", "漢字"], columns: 4)
        state = CopyModeState(cursor: at(0, 3))
        _ = state.handle(.character("j"), in: tall)
        XCTAssertEqual(state.cursor, at(1, 2))
        XCTAssertEqual(CopyModeState.snap(at(1, 1), in: tall), at(1, 0))
    }

    func testLineStartAndEndFollowSoftWraps() {
        let grid = TestCopyGrid(["  first part", "\u{1}second part  ", "next"], columns: 12)
        var state = CopyModeState(cursor: at(1, 3))
        _ = state.handle(.character("0"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 0))
        _ = state.handle(.character("$"), in: grid)
        XCTAssertEqual(state.cursor, at(1, 10))
        _ = state.handle(.character("^"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 2))
        XCTAssertEqual(CopyModeState.logicalRows(1, in: grid), 0...1)
        XCTAssertEqual(CopyModeState.logicalRows(2, in: grid), 2...2)
        // A soft wrap isn't a word break.
        let split = TestCopyGrid(["abcd", "\u{1}ef g"], columns: 4)
        state = CopyModeState(cursor: at(0, 0))
        _ = state.handle(.character("w"), in: split)
        XCTAssertEqual(state.cursor, at(1, 3))
    }

    func testScreenRelativeMotionsHML() {
        let grid = TestCopyGrid((0..<40).map { "row \($0)" }, visibleTop: 20, visibleRows: 10)
        var state = CopyModeState(cursor: at(25, 2))
        _ = state.handle(.character("H"), in: grid)
        XCTAssertEqual(state.cursor, at(20, 0))
        _ = state.handle(.character("L"), in: grid)
        XCTAssertEqual(state.cursor, at(29, 0))
        _ = state.handle(.character("M"), in: grid)
        XCTAssertEqual(state.cursor, at(24, 0))
    }

    func testHalfAndFullPageMotions() {
        let grid = TestCopyGrid((0..<100).map { "row \($0)" }, visibleTop: 60, visibleRows: 10)
        var state = CopyModeState(cursor: at(60, 0))
        _ = state.handle(.control("u"), in: grid)
        XCTAssertEqual(state.cursor.row, 55)
        _ = state.handle(.control("d"), in: grid)
        XCTAssertEqual(state.cursor.row, 60)
        _ = state.handle(.control("b"), in: grid)
        XCTAssertEqual(state.cursor.row, 50)
        _ = state.handle(.control("f"), in: grid)
        XCTAssertEqual(state.cursor.row, 60)
        _ = state.handle(.pageUp, in: grid)
        XCTAssertEqual(state.cursor.row, 50)
        _ = keys("2", &state, grid)
        _ = state.handle(.pageDown, in: grid)
        XCTAssertEqual(state.cursor.row, 70)
        _ = keys("99", &state, grid)
        _ = state.handle(.control("f"), in: grid)
        XCTAssertEqual(state.cursor.row, 99)
    }

    func testFindCharacterAndRepeatBothDirections() {
        let grid = TestCopyGrid(["a.b.c.d.e"], columns: 12)
        var state = CopyModeState(cursor: at(0, 0))
        _ = keys("f.", &state, grid)
        XCTAssertEqual(state.cursor, at(0, 1))
        _ = state.handle(.character(";"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 3))
        _ = state.handle(.character(","), in: grid)
        XCTAssertEqual(state.cursor, at(0, 1))
        _ = keys("2f.", &state, grid)
        XCTAssertEqual(state.cursor, at(0, 5))
        _ = keys("F.", &state, grid)
        XCTAssertEqual(state.cursor, at(0, 3))
        _ = keys("td", &state, grid)
        XCTAssertEqual(state.cursor, at(0, 5))
        _ = keys("Ta", &state, grid)
        XCTAssertEqual(state.cursor, at(0, 1))
        // `t` repeated with `;` moves past the match next to the cursor.
        state.cursor = at(0, 0)
        _ = keys("t.", &state, grid)
        XCTAssertEqual(state.cursor, at(0, 0))
        _ = state.handle(.character(";"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 2))
        // A character that isn't there leaves the cursor; Escape cancels a pending find.
        _ = keys("fz", &state, grid)
        XCTAssertEqual(state.cursor, at(0, 2))
        _ = state.handle(.character("f"), in: grid)
        XCTAssertEqual(state.handle(.escape, in: grid), .none)
        XCTAssertEqual(state.handle(.character("l"), in: grid), .moved(horizontal: true))
    }

    func testSelectionSwapEndsWithO() {
        let grid = TestCopyGrid(["one two", "three four"], columns: 12)
        var state = CopyModeState(cursor: at(0, 4))
        XCTAssertEqual(state.handle(.character("v"), in: grid), .selectionChanged)
        _ = state.handle(.character("e"), in: grid)
        XCTAssertEqual(state.selectedRange(in: grid)?.start, at(0, 4))
        XCTAssertEqual(state.selectedRange(in: grid)?.end, at(0, 7))
        _ = state.handle(.character("o"), in: grid)
        XCTAssertEqual(state.cursor, at(0, 4))
        _ = state.handle(.character("h"), in: grid)
        XCTAssertEqual(state.selectedRange(in: grid)?.start, at(0, 3))
        XCTAssertEqual(state.selectedRange(in: grid)?.end, at(0, 7))
        // A line selection spans whole rows.
        state = CopyModeState(cursor: at(0, 2))
        _ = keys("Vj", &state, grid)
        XCTAssertEqual(state.selectedRange(in: grid)?.start, at(0, 0))
        XCTAssertEqual(state.selectedRange(in: grid)?.end, at(1, 12))
        // A wide character's selection ends past both its columns.
        let wide = TestCopyGrid(["a漢"], columns: 4)
        state = CopyModeState(cursor: at(0, 0))
        _ = keys("vl", &state, wide)
        XCTAssertEqual(state.selectedRange(in: wide)?.end, at(0, 3))
    }

    func testSameSelectionKeyTwiceClears() {
        let grid = TestCopyGrid(["abc"])
        var state = CopyModeState(cursor: at(0, 0))
        _ = keys("vv", &state, grid)
        XCTAssertNil(state.selection)
        _ = keys("VV", &state, grid)
        XCTAssertNil(state.selection)
        _ = keys("vV", &state, grid)
        XCTAssertEqual(state.selection?.kind, .line)
        XCTAssertEqual(state.handle(.character("y"), in: grid), .copySelection)
        state.selection = nil
        XCTAssertEqual(state.handle(.character("y"), in: grid), .none)
        XCTAssertEqual(state.handle(.character("Y"), in: grid), .copyLine)
        XCTAssertEqual(state.handle(.character("D"), in: grid), .copyToLineEnd)
    }

    func testUnknownKeysAreIgnored() {
        let grid = TestCopyGrid(["abc"])
        var state = CopyModeState(cursor: at(0, 1))
        let before = state
        for key: CopyModeKey in [.character("z"), .character("Z"), .character("é"), .character("\r"), .control("x"), .control("v")] {
            XCTAssertEqual(state.handle(key, in: grid), .none)
        }
        XCTAssertEqual(state, before)
        XCTAssertEqual(state.handle(.character("/"), in: grid), .search(forward: true))
        XCTAssertEqual(state.handle(.character("?"), in: grid), .search(forward: false))
        _ = keys("3", &state, grid)
        XCTAssertEqual(state.handle(.character("N"), in: grid), .repeatSearch(reverse: true, count: 3))
        _ = keys("2", &state, grid)
        XCTAssertEqual(state.handle(.character("["), in: grid), .prompt(forward: false, count: 2))
        XCTAssertEqual(state.handle(.character("]"), in: grid), .prompt(forward: true, count: 1))
    }
}
