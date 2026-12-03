import AppKit
import SwiftTerm
import TrellisCore
import XCTest
@testable import TrellisTerminal

@MainActor
final class TerminalCopyModeTests: XCTestCase {
    private var natives: [NativeTerminal] = []
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for native in natives { native.adapter.detach() }
        for window in windows { window.close() }
        natives = []; windows = []
    }

    private func make(lines: Int = 0) throws -> (NativeTerminal, AccessibleTerminalView) {
        _ = NSApplication.shared
        let native = NativeTerminal()
        natives.append(native)
        let surface = try XCTUnwrap(native.view as? AccessibleTerminalView)
        if lines > 0 { feed(native, (1...lines).map(String.init).joined(separator: "\r\n") + "\r\n") }
        return (native, surface)
    }

    private func feed(_ native: NativeTerminal, _ text: String) { native.adapter.receive(Data(text.utf8)) }

    private func window(for surface: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = surface
        windows.append(window)
        return window
    }

    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags = [], ignoring: String? = nil, code: UInt16 = 0, type: NSEvent.EventType = .keyDown, window: NSWindow? = nil)
        throws -> NSEvent
    {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
                characters: characters, charactersIgnoringModifiers: ignoring ?? characters, isARepeat: false, keyCode: code))
    }

    private func press(_ keys: String, _ surface: AccessibleTerminalView) throws {
        for character in keys { surface.keyDown(with: try key(String(character))) }
    }

    private func cursorText(_ surface: AccessibleTerminalView) -> String {
        guard let cursor = surface.copyMode.state?.cursor else { return "" }
        let terminal = surface.getTerminal()
        return terminal.getText(start: Position(col: 0, row: cursor.row), end: Position(col: terminal.cols, row: cursor.row))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testNoKeyReachesPTYWhileInCopyMode() throws {
        let (native, surface) = try make(lines: 3)
        let input = InputRecorder()
        surface.terminalDelegate = input
        let window = window(for: surface)
        XCTAssertTrue(window.makeFirstResponder(surface))
        var pastes = 0
        surface.onPasteRequested = { _ in pastes += 1 }
        surface.readClipboardText = { "pasted" }
        native.enterCopyMode()
        XCTAssertTrue(native.copyModeActive)
        try press("hello", surface)
        surface.keyDown(with: try key("\r", code: 36))
        surface.keyDown(with: try key("\u{3}", .control, ignoring: "c", code: 8))
        surface.keyUp(with: try key("a", type: .keyUp))
        surface.flagsChanged(
            with: try XCTUnwrap(
                NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)))
        surface.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        // ⌘V is taken and does nothing: no paste review, and the pane stays in copy mode.
        XCTAssertTrue(surface.performKeyEquivalent(with: try key("v", .command, code: 9, window: window)))
        surface.pasteEscapedPath(nil)
        XCTAssertFalse(surface.acceptDroppedPaths(["/tmp/file"]))
        XCTAssertEqual(input.received, Data())
        XCTAssertEqual(pastes, 0)
        XCTAssertTrue(native.copyModeActive)
        // Output still arrives while the mode is on.
        feed(native, "more\r\n")
        XCTAssertTrue(surface.retainedText.contains("more"))
        native.exitCopyMode()
        surface.keyDown(with: try key("a"))
        XCTAssertEqual(input.received, Data("a".utf8))
    }

    func testNoWheelClickOrKeyReleaseReachesPTYAroundCopyMode() throws {
        let (native, surface) = try make(lines: 3)
        let input = InputRecorder()
        surface.terminalDelegate = input
        _ = window(for: surface)
        // An alternate-screen program: without mouse reporting the engine turns the wheel into arrow keys.
        // The kitty keyboard protocol reporting every key and its release (flags 8 and 2).
        feed(native, "\u{1b}[?1049hfull screen\u{1b}[>10u")
        native.enterCopyMode()
        XCTAssertEqual(surface.getTerminal().semanticPromptClickBehavior, .disabled)
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        surface.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        // Escape leaves; its release must not be reported afterwards either (kitty keyboard protocol).
        surface.keyDown(with: try key("\u{1b}", code: 53))
        XCTAssertFalse(native.copyModeActive)
        surface.keyUp(with: try key("\u{1b}", code: 53, type: .keyUp))
        XCTAssertEqual(input.received, Data())
        XCTAssertEqual(surface.getTerminal().semanticPromptClickBehavior, .enabled)
        // Outside copy mode releases and the wheel are reported as before.
        surface.keyUp(with: try key("\u{1b}", code: 53, type: .keyUp))
        XCTAssertFalse(input.received.isEmpty)
        input.received = Data()
        surface.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        XCTAssertFalse(input.received.isEmpty)
    }

    func testYankUsesSameTextAsCommandC() throws {
        let (native, surface) = try make()
        var writes: [String] = []
        surface.writeClipboard = { writes.append($0) }
        feed(native, "\u{1b}[31mred\u{1b}[0m\r\nnext\r\n")
        native.enterCopyMode()
        try press("ggV", surface)
        surface.copy(self)
        try press("y", surface)
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.first, writes.last)
        XCTAssertEqual(writes.last, "red")
        XCTAssertFalse(native.copyModeActive)
        XCTAssertFalse(surface.selection.active)
        // `y` without a selection copies nothing and stays.
        native.enterCopyMode()
        try press("y", surface)
        XCTAssertEqual(writes.count, 2)
        XCTAssertTrue(native.copyModeActive)
    }

    func testYankLineJoinsSoftWrappedRows() throws {
        let (native, surface) = try make()
        var writes: [String] = []
        surface.writeClipboard = { writes.append($0) }
        let cols = surface.getTerminal().cols
        let long = String(repeating: "abcdefghij", count: (cols * 3) / 10 - 1)
        feed(native, "$ " + long + "\r\nafter\r\n")
        native.enterCopyMode()
        try press("gjY", surface)
        XCTAssertEqual(writes, ["$ " + long])
        XCTAssertFalse(native.copyModeActive)
    }

    func testCopyToEndOfLine() throws {
        let (native, surface) = try make()
        var writes: [String] = []
        surface.writeClipboard = { writes.append($0) }
        feed(native, "hello world again\r\n")
        native.enterCopyMode()
        try press("gwD", surface)
        XCTAssertEqual(writes, ["world again"])
    }

    func testSelectionStaysOnTextWhileOutputArrives() throws {
        let (native, surface) = try make(lines: 60)
        var writes: [String] = []
        surface.writeClipboard = { writes.append($0) }
        native.enterCopyMode()
        // The cursor starts on the empty row under the output.
        try press("kkVk", surface)
        let selected = surface.selectedText
        XCTAssertEqual(selected, "58\n59")
        let top = surface.getTerminal().getTopVisibleRow()
        feed(native, (61...90).map(String.init).joined(separator: "\r\n") + "\r\n")
        // The view doesn't follow the output, the selection keeps its text, and the header says output arrived.
        XCTAssertEqual(surface.getTerminal().getTopVisibleRow(), top)
        XCTAssertEqual(surface.selectedText, selected)
        XCTAssertEqual(native.copyModeNotice, "New output")
        try press("y", surface)
        XCTAssertEqual(writes, ["58\n59"])
    }

    func testEvictionMovesCursorAndClearsSelection() throws {
        _ = NSApplication.shared
        let native = NativeTerminal(scrollbackBudget: ScrollbackBudget(lineLimit: 100))
        natives.append(native)
        let surface = try XCTUnwrap(native.view as? AccessibleTerminalView)
        feed(native, (1...150).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n")
        native.enterCopyMode()
        try press("gvj", surface)
        XCTAssertTrue(surface.selectedText.hasPrefix("line "))
        feed(native, (151...400).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n")
        XCTAssertNil(surface.copyMode.state?.selection)
        XCTAssertEqual(surface.copyMode.state?.cursor, CopyModePosition(row: 0, col: 0))
        XCTAssertTrue(native.copyModeActive)
    }

    func testAlternateScreenSwitchEndsCopyMode() throws {
        let (native, _) = try make(lines: 5)
        native.enterCopyMode()
        feed(native, "\u{1b}[?1049hvim")
        XCTAssertFalse(native.copyModeActive)
        // Entered on the alternate screen, leaving it ends the mode too.
        native.enterCopyMode()
        XCTAssertTrue(native.copyModeActive)
        feed(native, "\u{1b}[?1049l")
        XCTAssertFalse(native.copyModeActive)
    }

    func testSessionExitEndsCopyMode() async throws {
        let (native, _) = try make()
        let exited = expectation(description: "exits")
        native.onExit = { _ in exited.fulfill() }
        native.start(arguments: ["-f", "-c", "printf ready; sleep 1"])
        let deadline = Date().addingTimeInterval(5)
        while !native.retainedText.contains("ready"), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        native.enterCopyMode()
        XCTAssertTrue(native.copyModeActive)
        await fulfillment(of: [exited], timeout: 10)
        XCTAssertFalse(native.copyModeActive)
    }

    func testReflowKeepsCursorOnSameText() throws {
        let (native, surface) = try make()
        _ = window(for: surface)
        surface.setFrameSize(NSSize(width: 900, height: 400))
        let cols = surface.getTerminal().cols
        let words = (1...(cols / 4)).map { String(format: "w%02d", $0) }.joined(separator: " ")
        feed(native, words + "\r\nend\r\n")
        native.enterCopyMode()
        try press("k", surface)
        try press("$", surface)
        try press("b", surface)
        let grid = TerminalCopyGrid(surface.getTerminal())
        func word(at position: CopyModePosition?) -> String {
            guard let position else { return "" }
            let cells = TerminalCopyGrid(surface.getTerminal()).cells(inRow: position.row).drop { $0.col < position.col }
            return String(cells.prefix { !$0.isBlank }.map(\.character))
        }
        let before = word(at: surface.copyMode.state?.cursor)
        XCTAssertFalse(before.isEmpty)
        XCTAssertGreaterThan(grid.columns, 20)
        surface.setFrameSize(NSSize(width: 300, height: 400))
        XCTAssertLessThan(surface.getTerminal().cols, cols)
        XCTAssertEqual(word(at: surface.copyMode.state?.cursor), before)
        XCTAssertTrue(native.copyModeActive)
    }

    func testPromptJumpUsesIntegrationMarks() throws {
        let (native, surface) = try make()
        for index in 1...3 { feed(native, "\u{1b}]133;A\u{07}$ cmd\(index)\u{1b}]133;B\u{07}\r\n\u{1b}]133;C\u{07}out \(index)\r\n\u{1b}]133;D;0\u{07}") }
        feed(native, "\u{1b}]133;A\u{07}$ ")
        native.enterCopyMode()
        try press("[", surface)
        XCTAssertEqual(cursorText(surface), "$ cmd3")
        try press("[[", surface)
        XCTAssertEqual(cursorText(surface), "$ cmd1")
        try press("]", surface)
        XCTAssertEqual(cursorText(surface), "$ cmd2")
        XCTAssertNil(native.copyModeNotice)
    }

    func testPromptJumpWithoutMarksDoesNothing() async throws {
        let (native, surface) = try make(lines: 10)
        surface.copyMode.noticeDuration = .milliseconds(50)
        native.enterCopyMode()
        let before = surface.copyMode.state?.cursor
        try press("[", surface)
        XCTAssertEqual(surface.copyMode.state?.cursor, before)
        XCTAssertEqual(native.copyModeNotice, "No prompt marks")
        let deadline = Date().addingTimeInterval(2)
        while native.copyModeNotice != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(native.copyModeNotice)
    }

    func testLeavingRestoresEntryScrollPosition() throws {
        let (native, surface) = try make(lines: 200)
        surface.scrollTo(row: 50)
        native.enterCopyMode()
        try press("kkk", surface)
        surface.keyDown(with: try key("\u{1b}", code: 53))
        XCTAssertFalse(native.copyModeActive)
        XCTAssertEqual(surface.getTerminal().getTopVisibleRow(), 50)
        // The cursor went off the screen: leaving goes to the bottom.
        native.enterCopyMode()
        try press("gq", surface)
        XCTAssertFalse(native.copyModeActive)
        let terminal = surface.getTerminal()
        XCTAssertEqual(terminal.getTopVisibleRow(), TerminalCopyGrid.rowCount(terminal) - terminal.rows)
    }

    func testEnteringKeepsSelectionAndMouseDragKeepsMode() throws {
        let (native, surface) = try make()
        feed(native, "alpha beta gamma\r\n")
        surface.selection.setSoftStart(bufferPosition: Position(col: 6, row: 0))
        surface.selection.startSelection()
        surface.selection.dragExtend(bufferPosition: Position(col: 10, row: 0))
        native.enterCopyMode()
        XCTAssertEqual(surface.selectedText, "beta")
        XCTAssertEqual(surface.copyMode.state?.cursor, CopyModePosition(row: 0, col: 9))
        // A drag while the mode is on becomes its selection; the cursor is where the drag ended.
        surface.selection.setSoftStart(bufferPosition: Position(col: 0, row: 0))
        surface.selection.startSelection()
        surface.selection.dragExtend(bufferPosition: Position(col: 5, row: 0))
        surface.copyMode.mouseEnded(at: Position(col: 5, row: 0))
        XCTAssertTrue(native.copyModeActive)
        XCTAssertEqual(surface.copyMode.state?.cursor, CopyModePosition(row: 0, col: 4))
        XCTAssertEqual(surface.selectedText, "alpha")
        try press("e", surface)
        XCTAssertEqual(surface.selectedText, "alpha beta")
    }

    func testLayoutKeysAreReadFromTheEvent() throws {
        // Option-composed `[` on a Portuguese layout, Shift-4 `$`, and Control chords.
        XCTAssertEqual(TerminalCopyMode.key(for: try key("[", .option, ignoring: "8")), .character("["))
        XCTAssertEqual(TerminalCopyMode.key(for: try key("$", .shift, ignoring: "4")), .character("$"))
        XCTAssertEqual(TerminalCopyMode.key(for: try key("\u{15}", .control, ignoring: "u")), .control("u"))
        XCTAssertEqual(TerminalCopyMode.key(for: try key("\u{1b}", code: 53)), .escape)
        XCTAssertEqual(TerminalCopyMode.key(for: try key(String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!), .function)), .up)
        XCTAssertNil(TerminalCopyMode.key(for: try key("c", [.command, .shift])))
        XCTAssertNil(TerminalCopyMode.key(for: try key("\r", code: 36)))
    }

    func testCopyModeAnnouncements() throws {
        let (native, surface) = try make()
        var spoken: [String] = []
        surface.copyMode.voiceOverEnabled = { true }
        surface.copyMode.announce = { spoken.append($0) }
        surface.writeClipboard = { _ in }
        feed(native, "first line\r\nsecond line\r\n")
        native.enterCopyMode()
        try press("gjVy", surface)
        XCTAssertEqual(spoken, ["Copy mode", "first line", "second line", "Selected second line", "Copied", "Copy mode off"])
        spoken = []
        native.enterCopyMode()
        try press("gl", surface)
        XCTAssertEqual(spoken.last, "i")
    }

    func testLongSelectionAnnouncesCharacterCount() throws {
        let (native, surface) = try make(lines: 300)
        var spoken: [String] = []
        surface.copyMode.voiceOverEnabled = { true }
        surface.copyMode.announce = { spoken.append($0) }
        native.enterCopyMode()
        try press("gV", surface)
        surface.keyDown(with: try key("2"))
        try press("00j", surface)
        let count = surface.selectedText.count
        XCTAssertGreaterThan(count, 500)
        XCTAssertEqual(spoken.last, "Selected \(count) characters")
        // Nothing is announced without VoiceOver.
        surface.copyMode.voiceOverEnabled = { false }
        spoken = []
        try press("k", surface)
        XCTAssertEqual(spoken, [])
    }

    func testCopyModeCursorIsSteadyAndOutlinesWithContrast() throws {
        let (native, surface) = try make(lines: 3)
        native.enterCopyMode()
        let cursor = surface.copyMode.cursorView
        XCTAssertTrue(cursor.superview === surface)
        XCTAssertFalse(cursor.isHidden)
        XCTAssertFalse(cursor.blinks)
        XCTAssertNil(cursor.hitTest(NSPoint(x: 1, y: 1)))
        // A cursor fill too close to the background gets a foreground outline.
        let black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let gray = NSColor(srgbRed: 0.15, green: 0.15, blue: 0.15, alpha: 1)
        XCTAssertEqual(CopyModeCursorView.outlineColor(fill: gray, background: black, foreground: white), white)
        XCTAssertEqual(CopyModeCursorView.outlineColor(fill: white, background: black, foreground: gray), white)
        native.exitCopyMode()
        XCTAssertNil(cursor.superview)
    }
}

private final class InputRecorder: NSObject, @preconcurrency TerminalViewDelegate {
    var received = Data()
    func send(source: TerminalView, data: ArraySlice<UInt8>) { received.append(contentsOf: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
