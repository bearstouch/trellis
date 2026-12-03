import AppKit
import SwiftTerm
import TrellisCore

/// The pane's retained rows as copy mode reads them (FR-CM04). Rows are built on first use and kept for one key, so a
/// word motion over many rows reads each row once. Cells follow `PaneTextSearch`: a wide character's continuation is
/// skipped and an empty cell reads as a space.
final class TerminalCopyGrid: CopyModeGrid {
    private let terminal: Terminal
    let rowCount: Int
    let columns: Int
    let visibleTop: Int
    let visibleRows: Int
    private var rows: [Int: [CopyModeCell]] = [:]

    init(_ terminal: Terminal) {
        self.terminal = terminal
        rowCount = Self.rowCount(terminal); columns = terminal.cols; visibleTop = terminal.getTopVisibleRow(); visibleRows = terminal.rows
    }

    /// The engine exposes rows by index, not count: find the end in logarithmic probes.
    static func rowCount(_ terminal: Terminal) -> Int {
        var lower = 0, upper = max(terminal.rows, 1)
        while terminal.bufferLine(atRow: upper) != nil { lower = upper + 1; upper *= 2 }
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if terminal.bufferLine(atRow: middle) != nil { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }

    func cells(inRow row: Int) -> [CopyModeCell] {
        if let cached = rows[row] { return cached }
        guard let line = terminal.bufferLine(atRow: row) else { return [] }
        var cells: [CopyModeCell] = []
        cells.reserveCapacity(terminal.cols)
        for col in 0..<terminal.cols {
            let character = terminal.getCharacter(for: line[col])
            if character == "\0", col > 0, line[col - 1].width == 2 { continue }
            cells.append(CopyModeCell(col: col, width: Int(line[col].width), character: character == "\0" ? " " : character))
        }
        rows[row] = cells
        return cells
    }

    func continuesPreviousRow(_ row: Int) -> Bool { row > 0 && terminal.bufferLine(atRow: row)?.isWrapped == true }
}

/// Copy mode in one pane (FR-CM): a cursor over the retained text, moved by vi-style keys, that selects with the pane's
/// ordinary selection and copies through the same path as ⌘C. While it is on no key reaches the PTY; output keeps
/// arriving, and the cursor, selection and view stay on the same text.
@MainActor
final class TerminalCopyMode {
    enum Notice: Equatable { case newOutput, noPromptMarks }

    private unowned let view: AccessibleTerminalView
    private(set) var state: CopyModeState?
    var isActive: Bool { state != nil }
    /// The pane header's extra word, in both directions of `isActive` too.
    private(set) var notice: Notice?
    /// Fires when `isActive` or `notice` changes.
    var onChange: (() -> Void)?
    /// `/` and `?` open the pane's find bar, searching forward or backward from the cursor.
    var onSearchRequested: ((Bool) -> Void)?
    /// VoiceOver announcements (FR-CM11); injected by tests. The text is never logged.
    var announce: (String) -> Void
    var voiceOverEnabled: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    var noticeDuration: Duration = .seconds(2)
    let cursorView = CopyModeCursorView()
    private(set) var lastSearch: (query: String, forward: Bool)?
    private let search = PaneTextSearch()
    private var savedMouseReporting = true
    private var savedPromptClicks = SemanticPromptClickBehavior.enabled
    private var enteredOnAlternate = false
    private var entryTop = 0
    private var entryFollowing = false
    /// Set once the view had to scroll to show the cursor; leaving then goes to the bottom (FR-CM03).
    private(set) var cursorLeftScreen = false
    private var noticeTask: Task<Void, Never>?

    /// A row remembered by its line object, so it can be found again after output moved or evicted rows.
    private struct Mark { let line: BufferLine; let row: Int }
    private struct Marks { var cursor: Mark?; var anchor: Mark?; var top: Mark?; var entryTop: Mark?; var trimmed: Int }
    private var marks: Marks?

    init(view: AccessibleTerminalView) {
        self.view = view
        announce = { [weak view] text in
            let element: Any
            if let window = view?.window { element = window } else { element = NSApplication.shared }
            NSAccessibility.post(
                element: element, notification: .announcementRequested,
                userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    // MARK: Entering and leaving

    /// Puts the cursor at the end of an existing selection (keeping it), else on the terminal's cursor when it is on
    /// screen, else on the last visible row.
    func enter() {
        guard state == nil else { return }
        let terminal = view.getTerminal(), grid = TerminalCopyGrid(terminal)
        guard grid.rowCount > 0 else { return }
        enteredOnAlternate = terminal.isCurrentBufferAlternate
        entryTop = terminal.getTopVisibleRow()
        entryFollowing = entryTop >= max(0, grid.rowCount - terminal.rows)
        cursorLeftScreen = false
        setNotice(nil)
        let screenTop = max(0, grid.rowCount - terminal.rows)
        let cursorRow = screenTop + terminal.buffer.y
        var cursor = CopyModePosition(row: cursorRow, col: min(terminal.buffer.x, max(0, terminal.cols - 1)))
        if !(entryTop..<(entryTop + terminal.rows)).contains(cursorRow) { cursor = CopyModePosition(row: min(grid.rowCount - 1, entryTop + terminal.rows - 1), col: 0) }
        var state = CopyModeState(cursor: CopyModeState.snap(cursor, in: grid))
        if view.selection.active, let selection = selectionFromView(grid: grid) { state.cursor = selection.cursor; state.selection = selection.selection }
        savedMouseReporting = view.allowMouseReporting
        // Mouse reporting would send a drag to the program; off, output also keeps the selection instead of clearing it.
        view.allowMouseReporting = false
        // A click on an OSC 133 prompt would send cursor keys to the shell (FR-CM02).
        savedPromptClicks = terminal.semanticPromptClickBehavior
        terminal.semanticPromptClickBehavior = .disabled
        self.state = state
        apply()
        say(L("Copy mode"))
        onChange?()
    }

    /// Leaves copy mode. Restores the entry scroll position if the cursor never moved off the visible screen,
    /// otherwise scrolls to the bottom, as typing would (FR-CM03).
    func exit(clearSelection: Bool = false) {
        guard state != nil else { return }
        state = nil
        marks = nil
        noticeTask?.cancel(); noticeTask = nil
        notice = nil
        view.allowMouseReporting = savedMouseReporting
        view.getTerminal().semanticPromptClickBehavior = savedPromptClicks
        cursorView.removeFromSuperview()
        if clearSelection { view.selection.selectNone() }
        view.scrollTo(row: cursorLeftScreen || entryFollowing ? .max : entryTop)
        say(L("Copy mode off"))
        onChange?()
    }

    func toggle() { if isActive { exit() } else { enter() } }

    // MARK: Keys

    /// Every key while copy mode is on: handled or ignored, never sent to the PTY (FR-CM02). ⌘ chords are left to the menus.
    func handle(_ event: NSEvent) {
        guard let key = Self.key(for: event) else { return }
        handle(key)
    }

    func handle(_ key: CopyModeKey) {
        guard var state else { return }
        let grid = TerminalCopyGrid(view.getTerminal())
        let effect = state.handle(key, in: grid)
        self.state = state
        switch effect {
        case .none: return
        case .moved(let horizontal):
            apply(reveal: true)
            if state.selection != nil { announceSelection() } else { announceCursor(horizontal: horizontal) }
        case .selectionChanged:
            apply()
            if state.selection != nil { announceSelection() }
        case .copySelection: view.copy(view); finishCopy()
        case .copyLine: copyLogicalLine(fromCursor: false); finishCopy()
        case .copyToLineEnd: copyLogicalLine(fromCursor: true); finishCopy()
        case .exit: exit()
        case .search(let forward): onSearchRequested?(forward)
        case .repeatSearch(let reverse, let count):
            guard let lastSearch else { return }
            var visited: [CopyModePosition] = []
            for _ in 0..<count {
                guard moveToMatch(lastSearch.query, forward: lastSearch.forward != reverse), let cursor = self.state?.cursor else { break }
                // Matches wrap around: once they repeat, the cycle decides where the count lands, without scanning
                // the whole buffer up to 9,999 times.
                if cursor == visited.first { self.state?.cursor = visited[(count - 1) % visited.count]; break }
                visited.append(cursor)
            }
            if !visited.isEmpty { apply(reveal: true); announceCursor(horizontal: false) }
        case .prompt(let forward, let count): jumpToPrompt(forward: forward, count: count)
        }
    }

    /// The layout's character for printable keys (with Shift or Option), so `$` or `[` typed with a modifier on a
    /// non-US layout still match; nil for ⌘ chords and keys copy mode doesn't read.
    static func key(for event: NSEvent) -> CopyModeKey? {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags
        if flags.contains(.command) { return nil }
        if event.keyCode == 53 { return .escape }
        if let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first {
            switch Int(scalar.value) {
            case NSLeftArrowFunctionKey: return .left
            case NSRightArrowFunctionKey: return .right
            case NSUpArrowFunctionKey: return .up
            case NSDownArrowFunctionKey: return .down
            case NSPageUpFunctionKey: return .pageUp
            case NSPageDownFunctionKey: return .pageDown
            case 0x1B: return .escape
            default: break
            }
        }
        if flags.contains(.control) {
            guard let base = event.charactersIgnoringModifiers?.lowercased(), base.count == 1, let character = base.first else { return nil }
            return .control(character)
        }
        guard let text = event.characters, text.count == 1, let character = text.first,
            !character.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) })
        else { return nil }
        return .character(character)
    }

    // MARK: Search and prompts

    /// Return in the find bar opened by `/` or `?` (FR-CM07): moves the cursor to the next match from it.
    /// False, leaving the cursor, when nothing matches.
    @discardableResult
    func search(_ query: String, forward: Bool) -> Bool {
        guard isActive, !query.isEmpty, query.utf8.count <= 8192 else { return false }
        lastSearch = (query, forward)
        guard moveToMatch(query, forward: forward) else { return false }
        apply(reveal: true)
        announceCursor(horizontal: false)
        return true
    }

    private func moveToMatch(_ query: String, forward: Bool) -> Bool {
        guard let cursor = state?.cursor else { return false }
        let at = Position(col: cursor.col, row: cursor.row)
        guard let match = search.locate(query, forward: forward, after: (at, Position(col: cursor.col + 1, row: cursor.row)), in: view) else { return false }
        state?.cursor = CopyModeState.snap(CopyModePosition(row: match.start.row, col: match.start.col), in: TerminalCopyGrid(view.getTerminal()))
        return true
    }

    /// `[` and `]` (FR-CM07): the previous or next row with a shell-integration prompt mark (FR-SI06).
    private func jumpToPrompt(forward: Bool, count: Int) {
        guard let cursor = state?.cursor else { return }
        let terminal = view.getTerminal(), total = TerminalCopyGrid.rowCount(terminal)
        var row = cursor.row + (forward ? 1 : -1), found = 0, target: Int?
        while row >= 0, row < total {
            if terminal.semanticRowKind(at: row) == .initial {
                found += 1; target = row
                if found == count { break }
            }
            row += forward ? 1 : -1
        }
        if let target {
            state?.cursor = CopyModePosition(row: target, col: 0)
            apply(reveal: true)
            announceCursor(horizontal: false)
        } else if !(0..<total).contains(where: { terminal.semanticRowKind(at: $0) == .initial }) {
            flashNotice(.noPromptMarks)
        }
    }

    // MARK: Copying

    private func copyLogicalLine(fromCursor: Bool) {
        guard let cursor = state?.cursor else { return }
        let terminal = view.getTerminal()
        let rows = CopyModeState.logicalRows(cursor.row, in: TerminalCopyGrid(terminal))
        let start = fromCursor ? Position(col: cursor.col, row: cursor.row) : Position(col: 0, row: rows.lowerBound)
        view.writePlainText(terminal.getText(start: start, end: Position(col: terminal.cols, row: rows.upperBound)))
    }

    private func finishCopy() {
        say(L("Copied"))
        exit(clearSelection: true)
    }

    // MARK: Mouse, output and reflow

    /// A click or drag while copy mode is on keeps the mode: the cursor goes to where the mouse ended, and a dragged
    /// selection becomes copy mode's, its other end the anchor (FR-CM05).
    func mouseEnded(at position: Position) {
        guard var state else { return }
        let grid = TerminalCopyGrid(view.getTerminal())
        if view.selection.active, let selection = selectionFromView(grid: grid) {
            let point = CopyModeState.snap(CopyModePosition(row: position.row, col: position.col), in: grid)
            let anchor = selection.selection.anchor
            // The drag's end is the end nearer the mouse.
            if abs(point.row - anchor.row) * grid.columns + abs(point.col - anchor.col)
                < abs(point.row - selection.cursor.row) * grid.columns + abs(point.col - selection.cursor.col)
            {
                state.cursor = anchor; state.selection = CopyModeSelection(anchor: selection.cursor, kind: selection.selection.kind)
            } else {
                state.cursor = selection.cursor; state.selection = selection.selection
            }
        } else {
            state.cursor = CopyModeState.snap(CopyModePosition(row: position.row, col: position.col), in: grid)
            state.selection = nil
        }
        self.state = state
        apply()
    }

    /// The view's selection as copy mode's: anchor at its start, cursor on its last cell.
    private func selectionFromView(grid: TerminalCopyGrid) -> (cursor: CopyModePosition, selection: CopyModeSelection)? {
        let start = view.selection.start, end = view.selection.end
        let (low, high) = Position.compare(start, end) == .after ? (end, start) : (start, end)
        if view.selection.selectingRows {
            return (CopyModePosition(row: high.row, col: 0), CopyModeSelection(anchor: CopyModePosition(row: low.row, col: 0), kind: .line))
        }
        // The engine's end is half-open: the last selected cell is the one before it.
        let last: CopyModePosition
        if high.col > 0 {
            last = CopyModePosition(row: high.row, col: high.col - 1)
        } else if high.row > low.row {
            last = CopyModePosition(row: high.row - 1, col: grid.columns - 1)
        } else {
            return nil
        }
        let anchor = CopyModeState.snap(CopyModePosition(row: low.row, col: low.col), in: grid)
        return (CopyModeState.snap(last, in: grid), CopyModeSelection(anchor: anchor, kind: .character))
    }

    /// After the parser took output (FR-CM09): finds the cursor, anchor and view top again by their line objects,
    /// keeps the view on the same text, and ends copy mode when the alternate screen was switched.
    func outputArrived() {
        guard var state, let marks else { return }
        let terminal = view.getTerminal()
        guard terminal.isCurrentBufferAlternate == enteredOnAlternate else { exit(); return }
        let count = TerminalCopyGrid.rowCount(terminal)
        let delta = terminal.buffer.totalLinesTrimmed - marks.trimmed
        let screenTop = max(0, count - terminal.rows)
        func find(_ mark: Mark?) -> Int? {
            guard let mark, count > 0 else { return nil }
            let expected = mark.row - delta
            var row = min(expected, count - 1)
            while row >= 0 {
                if terminal.bufferLine(atRow: row) === mark.line { return row }
                row -= 1
            }
            // A screen row the program rewrote in place (a scroll region, the alternate screen) keeps its row.
            return expected >= screenTop && expected < count ? expected : nil
        }
        state.relocate(cursorRow: find(marks.cursor), anchorRow: state.selection == nil ? 0 : find(marks.anchor))
        let grid = TerminalCopyGrid(terminal)
        state.cursor = CopyModeState.snap(state.cursor, in: grid)
        if let anchor = state.selection?.anchor { state.selection?.anchor = CopyModeState.snap(anchor, in: grid) }
        self.state = state
        entryTop = find(marks.entryTop) ?? 0
        // Output must not move the view while copy mode is on, even when it was following the bottom.
        view.scrollTo(row: find(marks.top) ?? 0, notifyAccessibility: false)
        if terminal.getTopVisibleRow() < max(0, count - terminal.rows) { setNotice(.newOutput) }
        apply()
    }

    /// Wraps a pane resize or font change (FR-CM09): the cursor, anchor and view top keep their logical text offsets.
    func reflow(_ change: () -> Void) {
        guard var state else { change(); return }
        let terminal = view.getTerminal()
        let before = TerminalTextMap(view)
        func offset(_ position: CopyModePosition) -> Int? { before.offset(Position(col: position.col, row: position.row), view: view) }
        let cursor = offset(state.cursor), anchor = state.selection.flatMap { offset($0.anchor) }
        let top = offset(CopyModePosition(row: terminal.getTopVisibleRow(), col: 0)), entry = offset(CopyModePosition(row: entryTop, col: 0))
        change()
        let after = TerminalTextMap(view)
        // History trimmed by the reflow removes a prefix; offsets then shift by what was removed.
        let oldText = String(before.text.reversed().drop(while: { $0 == "\n" }).reversed())
        let newText = String(after.text.reversed().drop(while: { $0 == "\n" }).reversed())
        let shift = oldText.hasSuffix(newText) ? oldText.utf16.count - newText.utf16.count : 0
        func position(_ offset: Int?) -> CopyModePosition? {
            guard let offset, offset - shift >= 0, let found = after.position(offset - shift, end: false, view: view) else { return nil }
            return CopyModePosition(row: found.row, col: found.col)
        }
        let grid = TerminalCopyGrid(terminal)
        state.cursor = CopyModeState.snap(position(cursor) ?? CopyModePosition(row: 0, col: 0), in: grid)
        if state.selection != nil {
            if let restored = position(anchor) { state.selection?.anchor = CopyModeState.snap(restored, in: grid) } else { state.selection = nil }
        }
        self.state = state
        entryTop = position(entry)?.row ?? 0
        if let top = position(top) { view.scrollTo(row: top.row, notifyAccessibility: false) }
        apply(reveal: true, countsAsMove: false)
    }

    /// The view's selection back on copy mode's after search highlighted a match, with the cursor in view.
    func refresh() { apply(reveal: true, countsAsMove: false) }

    /// After the view scrolled (wheel, scroller): the cursor overlay follows its text.
    func viewScrolled() {
        guard isActive else { return }
        updateCursorView()
        updateNewOutputNotice()
    }

    // MARK: Drawing

    /// Mirrors the state onto the view: its selection, the cursor overlay, the remembered rows.
    private func apply(reveal: Bool = false, countsAsMove: Bool = true) {
        guard let state else { return }
        let terminal = view.getTerminal(), grid = TerminalCopyGrid(terminal)
        if let range = state.selectedRange(in: grid) {
            let start = Position(col: range.start.col, row: range.start.row), end = Position(col: range.end.col, row: range.end.row)
            let selection: SelectionService = view.selection
            // Unchanged (most output chunks): setting it again would redraw and notify accessibility for nothing.
            if !selection.active || selection.selectingRows || selection.start != start || selection.end != end {
                selection.setSoftStart(bufferPosition: start)
                selection.startSelection()
                selection.dragExtend(bufferPosition: end)
            }
        } else if view.selection.active {
            view.selection.selectNone()
        }
        if reveal {
            let top = terminal.getTopVisibleRow(), rows = terminal.rows
            var target: Int?
            if state.cursor.row < top { target = state.cursor.row } else if state.cursor.row >= top + rows { target = state.cursor.row - rows + 1 }
            if let target {
                view.scrollTo(row: target)
                if countsAsMove { cursorLeftScreen = true }
            }
        }
        updateCursorView()
        updateNewOutputNotice()
        remember()
    }

    private func remember() {
        guard let state else { marks = nil; return }
        let terminal = view.getTerminal()
        func mark(_ row: Int) -> Mark? { terminal.bufferLine(atRow: row).map { Mark(line: $0, row: row) } }
        marks = Marks(
            cursor: mark(state.cursor.row), anchor: state.selection.flatMap { mark($0.anchor.row) }, top: mark(terminal.getTopVisibleRow()),
            entryTop: mark(entryTop), trimmed: terminal.buffer.totalLinesTrimmed)
    }

    private func updateCursorView() {
        guard let state else { cursorView.removeFromSuperview(); return }
        let terminal = view.getTerminal(), top = terminal.getTopVisibleRow(), cell = view.cellMetrics.size
        guard cell.width > 0, cell.height > 0, state.cursor.row >= top, state.cursor.row < top + terminal.rows,
            let line = terminal.bufferLine(atRow: state.cursor.row), terminal.cols > 0
        else { cursorView.isHidden = true; return }
        let col = min(state.cursor.col, terminal.cols - 1)
        let width = max(1, Int(line[col].width))
        cursorView.frame = NSRect(
            x: CGFloat(col) * cell.width, y: view.frame.height - cell.height * CGFloat(state.cursor.row - top + 1),
            width: cell.width * CGFloat(width), height: cell.height)
        let character = terminal.getCharacter(for: line[col])
        cursorView.configure(
            text: character == "\0" ? " " : String(character), font: view.font, fill: view.caretColor,
            textColor: view.caretTextColor ?? view.nativeBackgroundColor, background: view.nativeBackgroundColor, foreground: view.nativeForegroundColor)
        cursorView.isHidden = false
        // Above the grid and the Metal view, which the engine may insert again when its renderer is rebuilt.
        if cursorView.superview !== view || view.subviews.last !== cursorView { view.addSubview(cursorView, positioned: .above, relativeTo: nil) }
    }

    private func updateNewOutputNotice() {
        guard notice == .newOutput else { return }
        let terminal = view.getTerminal()
        if terminal.getTopVisibleRow() >= max(0, TerminalCopyGrid.rowCount(terminal) - terminal.rows) { setNotice(nil) }
    }

    private func setNotice(_ next: Notice?) {
        guard notice != next else { return }
        noticeTask?.cancel(); noticeTask = nil
        notice = next
        onChange?()
    }

    private func flashNotice(_ next: Notice) {
        setNotice(next)
        let duration = noticeDuration
        noticeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, self.notice == next else { return }
            self.setNotice(nil)
        }
    }

    // MARK: VoiceOver

    private func say(_ text: String) {
        guard voiceOverEnabled() else { return }
        announce(text)
    }

    /// The character under the cursor for `h`/`l`, otherwise its line (FR-CM11).
    private func announceCursor(horizontal: Bool) {
        guard voiceOverEnabled(), let cursor = state?.cursor else { return }
        let terminal = view.getTerminal()
        if horizontal {
            let character = TerminalCopyGrid(terminal).cells(inRow: cursor.row).first { $0.col == cursor.col }?.character ?? " "
            say(character == " " ? L("Space") : String(character))
            return
        }
        let text = TerminalLogicalLine(terminal: terminal, row: cursor.row)?.text.trimmingCharacters(in: .whitespaces) ?? ""
        say(text.isEmpty ? L("Blank line") : text)
    }

    private func announceSelection() {
        guard voiceOverEnabled() else { return }
        let text = view.selectedText
        let count = text.count
        say(count > 500 ? L("Selected %d characters", count) : L("Selected %@", text))
    }
}

/// Copy mode's block cursor (FR-CM10): the theme's cursor colors, outlined while the window is inactive, with a 3:1
/// outline when the fill alone wouldn't stand out. It never blinks, so Reduce Motion has nothing to stop.
final class CopyModeCursorView: NSView {
    private var text = " "
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var fill = NSColor.gray, textColor = NSColor.black, background = NSColor.black, foreground = NSColor.white
    private var observers: [NSObjectProtocol] = []
    let blinks = false

    func configure(text: String, font: NSFont, fill: NSColor, textColor: NSColor, background: NSColor, foreground: NSColor) {
        guard
            text != self.text || font != self.font || fill != self.fill || textColor != self.textColor || background != self.background
                || foreground != self.foreground
        else { return }
        self.text = text; self.font = font; self.fill = fill; self.textColor = textColor; self.background = background; self.foreground = foreground
        needsDisplay = true
    }

    /// Clicks and drags belong to the terminal underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.needsDisplay = true }
                })
        }
    }

    var outlined: Bool { window?.isKeyWindow != true }

    /// The fill when it has 3:1 contrast with the background, otherwise the foreground.
    static func outlineColor(fill: NSColor, background: NSColor, foreground: NSColor) -> NSColor {
        func theme(_ color: NSColor) -> ThemeColor? {
            guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
            func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
            return ThemeColor(hex: String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent)))
        }
        guard let a = theme(fill), let b = theme(background) else { return foreground }
        return a.contrast(against: b) >= 3 ? fill : foreground
    }

    override func draw(_ dirtyRect: NSRect) {
        let outline = Self.outlineColor(fill: fill, background: background, foreground: foreground)
        let frame = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        frame.lineWidth = 1
        guard !outlined else {
            outline.setStroke(); frame.stroke(); return
        }
        fill.setFill()
        bounds.fill()
        if let context = NSGraphicsContext.current?.cgContext {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor.cgColor]))
            context.textPosition = CGPoint(x: 0, y: ceil(CTFontGetDescent(font) + CTFontGetLeading(font)))
            CTLineDraw(line, context)
        }
        if outline != fill { outline.setStroke(); frame.stroke() }
    }
}
