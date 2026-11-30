import Foundation
import SwiftTerm
import XCTest

@testable import TrellisTerminal

/// MC-6 (FR-MC11): a repaint generated from the Mac's terminal, applied to a fresh terminal of the same size and followed
/// by the same later output, shows the same screen: text, colors, attributes, cursor and modes.
final class TerminalMirrorTests: XCTestCase {
    private final class Sink: TerminalDelegate { func send(source: Terminal, data: ArraySlice<UInt8>) {} }
    private let sink = Sink()

    private func terminal(_ columns: Int = 40, _ rows: Int = 10, scrollback: Int = 10_000) -> Terminal {
        Terminal(delegate: sink, options: TerminalOptions(cols: columns, rows: rows, scrollback: scrollback))
    }

    private func feed(_ terminal: Terminal, _ text: String) { terminal.feed(byteArray: Array(text.utf8)) }

    /// A fresh terminal brought to `source`'s state the way the phone does it.
    private func mirror(of source: Terminal, scrollback: Int = 10_000) -> (Terminal, TerminalMirrorSnapshot) {
        let snapshot = TerminalMirror.snapshot(of: source)
        let copy = terminal(snapshot.columns, snapshot.rows, scrollback: scrollback)
        copy.feed(byteArray: Array(snapshot.repaint))
        copy.feed(byteArray: Array(snapshot.modes))
        return (copy, snapshot)
    }

    /// Every visible cell's text and attribute, the cursor and the modes the phone's input depends on.
    private func assertSameScreen(_ a: Terminal, _ b: Terminal, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.cols, b.cols, file: file, line: line); XCTAssertEqual(a.rows, b.rows, file: file, line: line)
        for row in 0..<a.rows {
            for column in 0..<a.cols {
                guard let x = a.getCharData(col: column, row: row), let y = b.getCharData(col: column, row: row) else { continue }
                let textA = a.utf8Count(for: x) == 0 ? " " : String(a.getCharacter(for: x))
                let textB = b.utf8Count(for: y) == 0 ? " " : String(b.getCharacter(for: y))
                guard textA == textB, x.attribute == y.attribute, x.width == y.width else {
                    return XCTFail("\(message) cell \(row),\(column): \(textA.debugDescription) \(x.attribute) vs \(textB.debugDescription) \(y.attribute)", file: file, line: line)
                }
            }
        }
        XCTAssertEqual(a.buffer.x, b.buffer.x, "\(message) cursor column", file: file, line: line)
        XCTAssertEqual(a.buffer.y, b.buffer.y, "\(message) cursor row", file: file, line: line)
        XCTAssertEqual(a.isCurrentBufferAlternate, b.isCurrentBufferAlternate, "\(message) screen", file: file, line: line)
        XCTAssertEqual(a.applicationCursor, b.applicationCursor, "\(message) application cursor", file: file, line: line)
        XCTAssertEqual(a.bracketedPasteMode, b.bracketedPasteMode, "\(message) bracketed paste", file: file, line: line)
        XCTAssertEqual("\(a.mouseMode)", "\(b.mouseMode)", "\(message) mouse", file: file, line: line)
        let sa = a.mirrorState, sb = b.mirrorState
        XCTAssertEqual(sa.cursorHidden, sb.cursorHidden, "\(message) cursor visibility", file: file, line: line)
        XCTAssertEqual(sa.attribute, sb.attribute, "\(message) pen", file: file, line: line)
        XCTAssertEqual(sa.mouseEncodingMode, sb.mouseEncodingMode, file: file, line: line)
        XCTAssertEqual(sa.applicationKeypad, sb.applicationKeypad, file: file, line: line)
        XCTAssertEqual(sa.originMode, sb.originMode, file: file, line: line)
        XCTAssertEqual(sa.wraparound, sb.wraparound, file: file, line: line)
        XCTAssertEqual(sa.insertMode, sb.insertMode, file: file, line: line)
        XCTAssertEqual(a.buffer.scrollTop, b.buffer.scrollTop, file: file, line: line)
        XCTAssertEqual(a.buffer.scrollBottom, b.buffer.scrollBottom, file: file, line: line)
    }

    /// Feeds the same bytes to both and checks they still agree: the mirror continues exactly from the cursor.
    private func continueBoth(_ a: Terminal, _ b: Terminal, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        feed(a, text); feed(b, text)
        assertSameScreen(a, b, "after more output", file: file, line: line)
    }

    private let colorful =
        "plain \u{1b}[1;31mbold red\u{1b}[0m \u{1b}[38;5;208morange\u{1b}[0m \u{1b}[38;2;10;20;30;48;2;200;210;220mrgb\u{1b}[0m\r\n"
        + "\u{1b}[3;4mitalic underline\u{1b}[0m \u{1b}[4:3mcurly\u{1b}[0m \u{1b}[7minverse\u{1b}[27m \u{1b}[9mstrike\u{1b}[0m \u{1b}[2mdim\u{1b}[0m\r\n"
        + "wide: 漢字 emoji: 👩‍💻 accent: é\r\n" + "\u{1b}[44m blue background to the end \u{1b}[K\u{1b}[0m\r\n"

    func testColorsAttributesAndWideTextMatch() {
        let mac = terminal()
        feed(mac, colorful)
        feed(mac, "$ ")
        let (phone, snapshot) = mirror(of: mac)
        XCTAssertEqual(snapshot.columns, 40); XCTAssertEqual(snapshot.rows, 10)
        assertSameScreen(mac, phone)
        continueBoth(mac, phone, "ls -la\r\n\u{1b}[32mok\u{1b}[0m\r\n$ ")
    }

    func testScrollbackAndSoftWrappedLinesMatch() {
        let mac = terminal(20, 5)
        for index in 0..<60 { feed(mac, "line \(index) " + String(repeating: "x", count: index % 45) + "\r\n") }
        feed(mac, "\u{1b}[35m" + String(repeating: "w", count: 47) + "\u{1b}[0m")
        let (phone, snapshot) = mirror(of: mac)
        XCTAssertFalse(snapshot.scrollbackTruncated)
        assertSameScreen(mac, phone)
        // The scrollback arrived too: the same lines are there when both scroll back.
        let macHistory = String(data: mac.getBufferAsData(kind: .normal), encoding: .utf8)
        let phoneHistory = String(data: phone.getBufferAsData(kind: .normal), encoding: .utf8)
        XCTAssertEqual(macHistory, phoneHistory)
        continueBoth(mac, phone, "!\r\nnext")
    }

    func testACursorWaitingToWrapStaysWaiting() {
        let mac = terminal(10, 4)
        feed(mac, "0123456789")
        let (phone, _) = mirror(of: mac)
        assertSameScreen(mac, phone)
        continueBoth(mac, phone, "A")
    }

    func testACursorWaitingToWrapAfterAWideCharacterStaysWaiting() {
        let mac = terminal(10, 4)
        feed(mac, "01234567\u{1b}[31m漢")
        let (phone, _) = mirror(of: mac)
        assertSameScreen(mac, phone)
        continueBoth(mac, phone, "A")
    }

    func testAFullScreenProgramOnTheAlternateScreenWithItsModesMatches() {
        let mac = terminal(30, 8)
        feed(mac, "shell before\r\n$ vim\r\n")
        // A full-screen program: alternate screen, app cursor keys, bracketed paste, SGR mouse, focus, hidden cursor.
        feed(mac, "\u{1b}[?1049h\u{1b}[?1h\u{1b}=\u{1b}[?2004h\u{1b}[?1002h\u{1b}[?1006h\u{1b}[?1004h\u{1b}[?25l")
        feed(mac, "\u{1b}[H\u{1b}[44;37m" + String(repeating: " ", count: 30) + "\u{1b}[0m")
        for row in 2...7 { feed(mac, "\u{1b}[\(row);1H~\u{1b}[\(row);5H\u{1b}[33mtext \(row)\u{1b}[0m") }
        feed(mac, "\u{1b}[3;7r\u{1b}[4;3H\u{1b}[1;32m")
        let (phone, _) = mirror(of: mac)
        assertSameScreen(mac, phone)
        continueBoth(mac, phone, "typed\u{1b}[0m\r\n\u{1b}[S")
        // Leaving the program returns both to the same shell screen.
        continueBoth(mac, phone, "\u{1b}[r\u{1b}[?25h\u{1b}[?1049l\u{1b}[?1l\u{1b}>\u{1b}[?2004l\u{1b}[?1002l\u{1b}[?1006l\u{1b}[?1004l$ ")
    }

    func testAScreenDrawnMoreThan256KBAgoStillMatches() {
        let mac = terminal(40, 10)
        feed(mac, "\u{1b}[?1049h\u{1b}[2J\u{1b}[H\u{1b}[7m top bar \u{1b}[0m\u{1b}[5;5H\u{1b}[36mdrawn once\u{1b}[0m")
        // 300 KB of output that never redraws: cursor moves and mode toggles a replay would have to keep whole.
        let noise = String(repeating: "\u{1b}[5;5H\u{1b}[?25l\u{1b}[?25h", count: 300 * 1_024 / 20)
        feed(mac, noise)
        let (phone, snapshot) = mirror(of: mac)
        XCTAssertLessThan(snapshot.repaint.count + snapshot.modes.count, 8_192, "a repaint of the screen, not the backlog")
        assertSameScreen(mac, phone)
    }

    func testScrollbackIsCappedAt256KBWithTheNewestKept() {
        let mac = terminal(80, 24, scrollback: 20_000)
        for index in 0..<12_000 { feed(mac, "history line \(index) " + String(repeating: "=", count: 40) + "\r\n") }
        feed(mac, "$ ")
        let (phone, snapshot) = mirror(of: mac, scrollback: 20_000)
        XCTAssertTrue(snapshot.scrollbackTruncated)
        XCTAssertLessThanOrEqual(snapshot.repaint.count, TerminalMirror.scrollbackLimit + 24 * 81 + 64)
        assertSameScreen(mac, phone)
        let text = String(data: phone.getBufferAsData(kind: .normal), encoding: .utf8) ?? ""
        XCTAssertTrue(text.contains("history line 11999 "))
        XCTAssertFalse(text.contains("history line 100 "), "the oldest lines were left out")
    }

    func testWrapOffInsertModeAndOriginModeAreRestored() {
        let mac = terminal(20, 6)
        feed(mac, "abc\u{1b}[?7l\u{1b}[4h\u{1b}[2;5r\u{1b}[?6h\u{1b}[2;3Hx")
        let (phone, _) = mirror(of: mac)
        assertSameScreen(mac, phone)
        continueBoth(mac, phone, "yz" + String(repeating: "q", count: 30))
    }

    func testMakingASnapshotChangesNothingOnTheSource() {
        let mac = terminal(30, 6)
        feed(mac, colorful + "\u{1b}[?1049h\u{1b}[?2004hscreen")
        let before = mac.getBufferAsData(kind: .active)
        let cursor = (mac.buffer.x, mac.buffer.y)
        _ = TerminalMirror.snapshot(of: mac)
        _ = TerminalMirror.snapshot(of: mac)
        XCTAssertEqual(mac.getBufferAsData(kind: .active), before)
        XCTAssertEqual(mac.buffer.x, cursor.0); XCTAssertEqual(mac.buffer.y, cursor.1)
        XCTAssertEqual(mac.cols, 30); XCTAssertEqual(mac.rows, 6)
    }

    func testTheRepaintCarriesNoControlCharactersFromCells() {
        let mac = terminal(20, 4)
        feed(mac, "safe\u{1b}]52;c;aGk=\u{07}text\u{1b}]8;;https://example.com\u{07}link\u{1b}]8;;\u{07}")
        let snapshot = TerminalMirror.snapshot(of: mac)
        let repaint = String(decoding: snapshot.repaint, as: UTF8.self)
        XCTAssertFalse(repaint.contains("]52;"), "no clipboard write is replayed")
        XCTAssertFalse(repaint.contains("]8;"), "hyperlink targets aren't replayed")
        XCTAssertFalse(repaint.contains("\u{07}"))
    }

    func testTheScrollbackBudgetHoldsForDenselyColoredLines() {
        let mac = terminal(80, 24, scrollback: 20_000)
        // Every cell its own true color, foreground and background: the costliest SGR per character.
        let line = (0..<40).map { "\u{1b}[1;3;4:3;9;38;2;\(200 + $0);201;202;48;2;\(100 + $0);101;102;58;2;1;2;\($0)mx" }.joined() + "\u{1b}[0m\r\n"
        for _ in 0..<2_000 { feed(mac, line) }
        let (phone, snapshot) = mirror(of: mac, scrollback: 20_000)
        XCTAssertTrue(snapshot.scrollbackTruncated)
        let screen = TerminalMirror.snapshot(
            of: {
                let t = terminal(80, 24); t.feed(byteArray: Array(String(repeating: line, count: 24).utf8)); return t
            }()
        ).repaint.count
        XCTAssertLessThanOrEqual(snapshot.repaint.count, TerminalMirror.scrollbackLimit + screen)
        assertSameScreen(mac, phone)
    }
}
