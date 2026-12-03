import Foundation

/// A cell in copy mode (FR-CM04): a buffer row and the first column of a grapheme cluster.
public struct CopyModePosition: Hashable, Sendable, Comparable, CustomStringConvertible {
    public var row: Int
    public var col: Int
    public init(row: Int, col: Int) { self.row = row; self.col = col }
    public static func < (a: Self, b: Self) -> Bool { a.row != b.row ? a.row < b.row : a.col < b.col }
    public var description: String { "(\(row), \(col))" }
}

/// One grapheme cluster on a row: where it starts, how many columns it covers (a wide character is 2) and its text.
/// Empty cells read as a space.
public struct CopyModeCell: Equatable, Sendable {
    public let col: Int
    public let width: Int
    public let character: Character
    public init(col: Int, width: Int, character: Character) { self.col = col; self.width = max(1, width); self.character = character }
    public var isBlank: Bool { character.isWhitespace }
}

/// The text copy mode moves over, engine-independent so motions are tested without a terminal (FR-CM04).
/// Rows are the pane's retained rows, oldest first: the scrollback and the screen, or the alternate screen.
public protocol CopyModeGrid {
    var rowCount: Int { get }
    var columns: Int { get }
    /// The first row on screen and how many rows the screen shows, for `H`, `M`, `L` and paging.
    var visibleTop: Int { get }
    var visibleRows: Int { get }
    /// Every cluster of `row` in column order, blanks included; a wide character's second column has no cell.
    func cells(inRow row: Int) -> [CopyModeCell]
    /// True when `row` is a soft-wrapped continuation of the row above it.
    func continuesPreviousRow(_ row: Int) -> Bool
}

/// A key as copy mode reads it. Printable keys carry the character the active layout produced, so `$` or `[` typed
/// with Option or Shift on a non-US layout still match.
public enum CopyModeKey: Equatable, Sendable {
    case character(Character)
    case control(Character)
    case left, right, up, down, pageUp, pageDown, escape
}

public enum CopyModeSelectionKind: Equatable, Sendable { case character, line }

public struct CopyModeSelection: Equatable, Sendable {
    public var anchor: CopyModePosition
    public var kind: CopyModeSelectionKind
    public init(anchor: CopyModePosition, kind: CopyModeSelectionKind) { self.anchor = anchor; self.kind = kind }
}

/// What a key asks the terminal to do after the state changed.
public enum CopyModeEffect: Equatable, Sendable {
    /// Ignored, or waiting for more (a count, or the character after `f`).
    case none
    /// The cursor moved; `horizontal` for `h`/`l`, so VoiceOver reads the character instead of the line.
    case moved(horizontal: Bool)
    case selectionChanged
    /// `y` with a selection, `Y`, `D`: copy, then leave.
    case copySelection, copyLine, copyToLineEnd
    case exit
    /// `/` and `?`: open the find bar.
    case search(forward: Bool)
    /// `n` and `N`.
    case repeatSearch(reverse: Bool, count: Int)
    /// `[` and `]`: shell-integration prompt marks.
    case prompt(forward: Bool, count: Int)
}

/// Copy mode's cursor, selection and pending keys (FR-CM04, FR-CM05). Positions are rows of the grid it was given;
/// the terminal moves them when output evicts or reflows rows.
public struct CopyModeState: Equatable, Sendable {
    public static let maximumCount = 9999
    public var cursor: CopyModePosition
    public var selection: CopyModeSelection?
    public private(set) var count: Int?
    private var pendingFind: FindKind?
    private var lastFind: LastFind?

    enum FindKind: Equatable, Sendable {
        case f, F, t, T
        var forward: Bool { self == .f || self == .t }
        var till: Bool { self == .t || self == .T }
        var reversed: Self {
            switch self {
            case .f: .F
            case .F: .f
            case .t: .T
            case .T: .t
            }
        }
    }
    struct LastFind: Equatable, Sendable { var kind: FindKind; var character: Character }

    public init(cursor: CopyModePosition, selection: CopyModeSelection? = nil) { self.cursor = cursor; self.selection = selection }

    // MARK: Keys

    public mutating func handle(_ key: CopyModeKey, in grid: some CopyModeGrid) -> CopyModeEffect {
        if let kind = pendingFind {
            pendingFind = nil
            let repeats = takeCount()
            guard case .character(let character) = key else { return .none }
            lastFind = LastFind(kind: kind, character: character)
            return find(kind, character, repeats: repeats, again: false, in: grid)
        }
        switch key {
        case .character(let character):
            if let digit = character.wholeNumberValue, character.isASCII, digit > 0 || count != nil {
                count = min(Self.maximumCount, (count ?? 0) * 10 + digit)
                return .none
            }
            return handle(character, in: grid)
        case .control(let character):
            let page = max(1, grid.visibleRows), half = max(1, grid.visibleRows / 2)
            switch character.lowercased() {
            case "u": return moveRows(-half * takeCount(), in: grid)
            case "d": return moveRows(half * takeCount(), in: grid)
            case "b": return moveRows(-page * takeCount(), in: grid)
            case "f": return moveRows(page * takeCount(), in: grid)
            default: count = nil; return .none
            }
        case .left: return repeatMove(horizontal: true, in: grid) { $0.left(in: grid) }
        case .right: return repeatMove(horizontal: true, in: grid) { $0.right(in: grid) }
        case .up: return moveRows(-takeCount(), in: grid)
        case .down: return moveRows(takeCount(), in: grid)
        case .pageUp: return moveRows(-max(1, grid.visibleRows) * takeCount(), in: grid)
        case .pageDown: return moveRows(max(1, grid.visibleRows) * takeCount(), in: grid)
        case .escape: return cancel()
        }
    }

    private mutating func handle(_ character: Character, in grid: some CopyModeGrid) -> CopyModeEffect {
        switch character {
        case "h": return repeatMove(horizontal: true, in: grid) { $0.left(in: grid) }
        case "l": return repeatMove(horizontal: true, in: grid) { $0.right(in: grid) }
        case "j": return moveRows(takeCount(), in: grid)
        case "k": return moveRows(-takeCount(), in: grid)
        case "w", "W": return repeatMove(in: grid) { $0.wordStart(forward: true, big: character == "W", in: grid) }
        case "b", "B": return repeatMove(in: grid) { $0.wordStart(forward: false, big: character == "B", in: grid) }
        case "e", "E": return repeatMove(in: grid) { $0.wordEnd(big: character == "E", in: grid) }
        case "0": return place(lineStart(cursor.row, in: grid), in: grid)
        case "^": return place(firstNonBlank(cursor.row, in: grid), in: grid)
        case "$": return place(lastNonBlank(cursor.row, in: grid), in: grid)
        case "g": return place(CopyModePosition(row: 0, col: 0), in: grid)
        case "G": return place(CopyModePosition(row: lastLine(in: grid), col: 0), in: grid)
        case "H", "M", "L":
            let top = max(0, min(grid.visibleTop, grid.rowCount - 1))
            let bottom = max(top, min(grid.visibleTop + grid.visibleRows - 1, grid.rowCount - 1))
            let row = character == "H" ? top : character == "L" ? bottom : (top + bottom) / 2
            return place(CopyModePosition(row: row, col: 0), in: grid)
        case "f": pendingFind = .f; return .none
        case "F": pendingFind = .F; return .none
        case "t": pendingFind = .t; return .none
        case "T": pendingFind = .T; return .none
        case ";", ",":
            let repeats = takeCount()
            guard let last = lastFind else { return .none }
            return find(character == ";" ? last.kind : last.kind.reversed, last.character, repeats: repeats, again: true, in: grid)
        case "/", "?": count = nil; return .search(forward: character == "/")
        case "n", "N": return .repeatSearch(reverse: character == "N", count: takeCount())
        case "[", "]": return .prompt(forward: character == "]", count: takeCount())
        case "v", "V":
            count = nil
            let kind: CopyModeSelectionKind = character == "v" ? .character : .line
            if let selection, selection.kind == kind {
                self.selection = nil
            } else if selection != nil {
                selection?.kind = kind
            } else {
                selection = CopyModeSelection(anchor: cursor, kind: kind)
            }
            return .selectionChanged
        case "o":
            count = nil
            guard let anchor = selection?.anchor else { return .none }
            selection?.anchor = cursor
            cursor = anchor
            return .moved(horizontal: false)
        case "y": count = nil; return selection == nil ? .none : .copySelection
        case "Y": count = nil; return .copyLine
        case "D": count = nil; return .copyToLineEnd
        case "q": return cancel()
        default: count = nil; return .none
        }
    }

    /// Escape and `q`: drop a pending count or find, then the selection, then leave (FR-CM03).
    private mutating func cancel() -> CopyModeEffect {
        if count != nil || pendingFind != nil { count = nil; pendingFind = nil; return .none }
        if selection != nil { selection = nil; return .selectionChanged }
        return .exit
    }

    private mutating func takeCount() -> Int {
        defer { count = nil }
        return count ?? 1
    }

    private mutating func place(_ position: CopyModePosition, in grid: some CopyModeGrid) -> CopyModeEffect {
        count = nil
        let target = Self.snap(position, in: grid)
        guard target != cursor else { return .none }
        cursor = target
        return .moved(horizontal: false)
    }

    private mutating func repeatMove(horizontal: Bool = false, in grid: some CopyModeGrid, _ step: (Self) -> CopyModePosition?) -> CopyModeEffect {
        let start = cursor
        for _ in 0..<takeCount() {
            guard let next = step(self), next != cursor else { break }
            cursor = next
        }
        return cursor == start ? .none : .moved(horizontal: horizontal)
    }

    private mutating func moveRows(_ delta: Int, in grid: some CopyModeGrid) -> CopyModeEffect {
        guard grid.rowCount > 0 else { return .none }
        let row = max(0, min(grid.rowCount - 1, cursor.row + delta))
        return place(CopyModePosition(row: row, col: cursor.col), in: grid)
    }

    // MARK: Selection

    /// The selected cells as a half-open range: the end is just past the last selected cell (and may equal `columns`).
    /// A line selection covers its rows from column 0 to `columns`.
    public func selectedRange(in grid: some CopyModeGrid) -> (start: CopyModePosition, end: CopyModePosition)? {
        guard let selection else { return nil }
        let low = min(selection.anchor, cursor), high = max(selection.anchor, cursor)
        if selection.kind == .line {
            return (CopyModePosition(row: low.row, col: 0), CopyModePosition(row: high.row, col: grid.columns))
        }
        let width = grid.cells(inRow: high.row).first { $0.col == high.col }?.width ?? 1
        return (low, CopyModePosition(row: high.row, col: min(grid.columns, high.col + width)))
    }

    /// Rows evicted or moved by output (FR-CM09): nil means the row is gone. The cursor goes to the oldest retained
    /// line; a selection that lost one end is cut to what remains, and one that lost both is cleared.
    public mutating func relocate(cursorRow: Int?, anchorRow: Int?) {
        if let cursorRow { cursor.row = cursorRow }
        if selection != nil {
            if let anchorRow {
                selection?.anchor.row = anchorRow
            } else if cursorRow == nil {
                selection = nil
            } else {
                selection?.anchor = CopyModePosition(row: 0, col: 0)
            }
        }
        if cursorRow == nil {
            cursor = CopyModePosition(row: 0, col: 0)
        }
    }

    // MARK: Motions

    /// The cell containing `position`, clamped to the grid.
    public static func snap(_ position: CopyModePosition, in grid: some CopyModeGrid) -> CopyModePosition {
        guard grid.rowCount > 0 else { return CopyModePosition(row: 0, col: 0) }
        let row = max(0, min(grid.rowCount - 1, position.row))
        let cells = grid.cells(inRow: row)
        guard let last = cells.last else { return CopyModePosition(row: row, col: 0) }
        let cell = cells.last { $0.col <= position.col } ?? cells[0]
        return CopyModePosition(row: row, col: min(cell.col, last.col))
    }

    private func left(in grid: some CopyModeGrid) -> CopyModePosition? {
        grid.cells(inRow: cursor.row).last { $0.col < cursor.col }.map { CopyModePosition(row: cursor.row, col: $0.col) }
    }

    private func right(in grid: some CopyModeGrid) -> CopyModePosition? {
        grid.cells(inRow: cursor.row).first { $0.col > cursor.col }.map { CopyModePosition(row: cursor.row, col: $0.col) }
    }

    enum CharacterClass { case blank, word, punctuation }

    /// Letters, digits and `_`, plus the path characters smart selection keeps together (FR-C06), so `src/main.swift`
    /// is one word. `W`, `B`, `E` split on whitespace only.
    static func characterClass(_ character: Character, big: Bool) -> CharacterClass {
        if character.isWhitespace { return .blank }
        if big || character.isLetter || character.isNumber || "_/.-~".contains(character) { return .word }
        return .punctuation
    }

    /// The next or previous cell in reading order, and whether a hard line break lies between (soft wraps don't count).
    private static func step(_ position: CopyModePosition, forward: Bool, in grid: some CopyModeGrid) -> (CopyModePosition, Bool)? {
        let cells = grid.cells(inRow: position.row)
        if forward {
            if let next = cells.first(where: { $0.col > position.col }) { return (CopyModePosition(row: position.row, col: next.col), false) }
            var row = position.row + 1
            while row < grid.rowCount {
                if let first = grid.cells(inRow: row).first { return (CopyModePosition(row: row, col: first.col), !grid.continuesPreviousRow(row)) }
                row += 1
            }
            return nil
        }
        if let previous = cells.last(where: { $0.col < position.col }) { return (CopyModePosition(row: position.row, col: previous.col), false) }
        var row = position.row - 1, crossed = !grid.continuesPreviousRow(position.row)
        while row >= 0 {
            if let last = grid.cells(inRow: row).last { return (CopyModePosition(row: row, col: last.col), crossed) }
            crossed = crossed || !grid.continuesPreviousRow(row)
            row -= 1
        }
        return nil
    }

    private static func character(at position: CopyModePosition, in grid: some CopyModeGrid) -> Character {
        grid.cells(inRow: position.row).first { $0.col == position.col }?.character ?? " "
    }

    /// `w` and `b`: the start of the next or previous word.
    private func wordStart(forward: Bool, big: Bool, in grid: some CopyModeGrid) -> CopyModePosition? {
        func kind(_ position: CopyModePosition) -> CharacterClass { Self.characterClass(Self.character(at: position, in: grid), big: big) }
        if forward {
            let start = kind(cursor)
            var position = cursor, sawBlank = false
            while let (next, crossed) = Self.step(position, forward: true, in: grid) {
                position = next
                if crossed { sawBlank = true }
                let current = kind(position)
                if current == .blank { sawBlank = true; continue }
                if sawBlank || current != start { return position }
            }
            return nil
        }
        // Back over blanks to a word, then to that word's first cell.
        var position = cursor
        var current: CharacterClass?
        while let (previous, crossed) = Self.step(position, forward: false, in: grid) {
            if let current, crossed || kind(previous) != current { return position }
            position = previous
            if current == nil, kind(position) != .blank { current = kind(position) }
        }
        return current == nil ? nil : position
    }

    /// `e`: the last cell of this word or the next.
    private func wordEnd(big: Bool, in grid: some CopyModeGrid) -> CopyModePosition? {
        func kind(_ position: CopyModePosition) -> CharacterClass { Self.characterClass(Self.character(at: position, in: grid), big: big) }
        guard var (position, _) = Self.step(cursor, forward: true, in: grid) else { return nil }
        while kind(position) == .blank {
            guard let (next, _) = Self.step(position, forward: true, in: grid) else { return nil }
            position = next
        }
        let current = kind(position)
        while let (next, crossed) = Self.step(position, forward: true, in: grid), !crossed, kind(next) == current { position = next }
        return position
    }

    /// The rows of the logical line (soft-wrapped rows together) around `row`.
    public static func logicalRows(_ row: Int, in grid: some CopyModeGrid) -> ClosedRange<Int> {
        guard grid.rowCount > 0 else { return 0...0 }
        var first = max(0, min(row, grid.rowCount - 1)), last = first
        while first > 0, grid.continuesPreviousRow(first) { first -= 1 }
        while last + 1 < grid.rowCount, grid.continuesPreviousRow(last + 1) { last += 1 }
        return first...last
    }

    private static func logicalCells(_ row: Int, in grid: some CopyModeGrid) -> [(CopyModePosition, CopyModeCell)] {
        logicalRows(row, in: grid).flatMap { row in grid.cells(inRow: row).map { (CopyModePosition(row: row, col: $0.col), $0) } }
    }

    private func lineStart(_ row: Int, in grid: some CopyModeGrid) -> CopyModePosition {
        CopyModePosition(row: Self.logicalRows(row, in: grid).lowerBound, col: 0)
    }

    private func firstNonBlank(_ row: Int, in grid: some CopyModeGrid) -> CopyModePosition {
        Self.logicalCells(row, in: grid).first { !$0.1.isBlank }?.0 ?? lineStart(row, in: grid)
    }

    private func lastNonBlank(_ row: Int, in grid: some CopyModeGrid) -> CopyModePosition {
        Self.logicalCells(row, in: grid).last { !$0.1.isBlank }?.0 ?? lineStart(row, in: grid)
    }

    /// `G`: the last row with text, so the blank rows under a prompt don't count.
    private func lastLine(in grid: some CopyModeGrid) -> Int {
        var row = grid.rowCount - 1
        while row > 0, grid.cells(inRow: row).allSatisfy(\.isBlank) { row -= 1 }
        return max(0, row)
    }

    /// `f`, `F`, `t`, `T` on the cursor's logical line. Repeating `t` with `;` skips the match right next to the cursor.
    private mutating func find(_ kind: FindKind, _ character: Character, repeats: Int, again: Bool, in grid: some CopyModeGrid) -> CopyModeEffect {
        let cells = Self.logicalCells(cursor.row, in: grid)
        guard let index = cells.firstIndex(where: { $0.0 == cursor }) else { return .none }
        var current = index, found = 0
        let skip = again && kind.till ? 1 : 0
        let order = kind.forward ? Array(cells.indices.dropFirst(index + 1 + skip)) : Array(cells.indices.prefix(max(0, index - skip)).reversed())
        for candidate in order where cells[candidate].1.character == character {
            found += 1
            current = candidate
            if found == repeats { break }
        }
        guard found > 0 else { return .none }
        if kind.till { current += kind.forward ? -1 : 1 }
        let target = cells[current].0
        guard target != cursor else { return .none }
        cursor = target
        return .moved(horizontal: true)
    }
}
