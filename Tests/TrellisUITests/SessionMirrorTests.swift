import AppKit
import XCTest
import TrellisControl
import TrellisCore
import TrellisTerminal
@testable import TrellisUI

/// MC-6 (FR-MC11): `session.attachMirror` over the real model and a real PTY. Screen faithfulness itself is checked
/// against headless terminals in `TerminalMirrorTests`.
final class SessionMirrorTests: XCTestCase {
    @MainActor
    func testAttachReturnsSizeRepaintModesAndACursorTakenWithThem() async throws {
        let h = try Harness()
        try await h.grant("full")
        try await h.grant("noOutput", Set(CapabilityV2.allCases).subtracting([.sessionOutputRead]))
        // A small journal, so eviction (a gap) is cheap to reach.
        h.model.outputJournal = OutputJournal(budget: 4_096)
        let _: [String: Any] = try await h.value("space", "space.create", ["name": "Mirror"])
        let pane = try XCTUnwrap(h.model.presentation.activePane?.id)
        // Raw mode, no echo: cat writes back exactly what it reads, so the test controls every byte of output.
        let script = #"stty raw -echo; printf '\033[31mred\033[0m \033[?2004hMIRROR-READY'; exec /bin/cat"#
        _ = try await h.model.service.execute(.configureStoppedSession(paneID: pane, launch: .process(executable: "/bin/zsh", arguments: ["-f", "-c", script], directory: "/tmp")))
        await h.model.refresh()
        _ = try await h.code("session.start", ["paneId": pane.uuidString])
        let terminal = NativeTerminalHandle(try XCTUnwrap(h.model.terminals[pane]))
        defer { terminal.close() }
        try await terminal.waitFor("MIRROR-READY")
        let session = terminal.native.sessionID
        let id = session.uuidString.lowercased()
        let sizeBefore = terminal.native.getWindowSize()
        let screenBefore = terminal.native.screenText

        let mirror = try result(try await h.call("session.attachMirror", ["id": id]))
        XCTAssertEqual(mirror["columns"] as? Int, Int(sizeBefore.ws_col))
        XCTAssertEqual(mirror["rows"] as? Int, Int(sizeBefore.ws_row))
        let repaint = String(decoding: try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(mirror["repaint"] as? String))), as: UTF8.self)
        XCTAssertTrue(repaint.hasPrefix("\u{1b}c"), "starts from a reset")
        XCTAssertTrue(repaint.contains("\u{1b}[0;38;5;1mred"), "colors come from the terminal's cells")
        XCTAssertTrue(repaint.contains("MIRROR-READY"))
        let modes = String(decoding: try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(mirror["modes"] as? String))), as: UTF8.self)
        XCTAssertTrue(modes.contains("\u{1b}[?2004h"), "bracketed paste is restored")
        XCTAssertEqual(mirror["scrollbackTruncated"] as? Bool, false)
        let cursor = try XCTUnwrap(OutputCursor(token: try XCTUnwrap(mirror["cursor"] as? String)))
        XCTAssertEqual(cursor.sessionID, session)
        XCTAssertEqual(cursor.offset, h.model.outputJournal.end(session: session), "the cursor is where the repaint's output ends")
        XCTAssertEqual(terminal.native.screenText, screenBefore, "attaching reads the screen and changes nothing")

        // Output after the attach is exactly what follows the cursor: nothing missing, nothing twice.
        _ = try await h.code("session.sendInput", ["id": id, "text": "after-attach"])
        try await terminal.waitFor("after-attach")
        let next = try result(try await h.call("session.readOutput", ["id": id, "view": "stream", "cursor": cursor.token]))
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(next["base64"] as? String)), Data("after-attach".utf8))
        XCTAssertEqual(next["gap"] as? Bool, false)

        // Attaching changes nothing on the Mac.
        let sizeAfter = terminal.native.getWindowSize()
        XCTAssertEqual(sizeAfter.ws_col, sizeBefore.ws_col); XCTAssertEqual(sizeAfter.ws_row, sizeBefore.ws_row)
        XCTAssertEqual(h.model.terminals[pane]?.sessionID, session)

        // Without session.output.read: refused, no output.
        let refused = try await h.call("session.attachMirror", ["id": id], as: "noOutput")
        XCTAssertEqual(errorCode(refused), "PERMISSION_DENIED")
        XCTAssertNil(refused["result"])

        // A session outside the scope is NOT_FOUND.
        try await h.grant("elsewhere", Set(CapabilityV2.allCases), scope: .spaces([UUID()]))
        let outside = try await h.code("session.attachMirror", ["id": id], as: "elsewhere")
        XCTAssertEqual(outside, "NOT_FOUND")
        let unknown = try await h.code("session.attachMirror", ["id": UUID().uuidString])
        XCTAssertEqual(unknown, "NOT_FOUND")

        // Output evicted past the cursor is a gap, never a silent loss; attaching again gives a cursor that works.
        let flood = String(repeating: "z", count: 6_000)
        _ = try await h.code("session.sendInput", ["id": id, "text": flood])
        try await terminal.waitUntil { h.model.outputJournal.end(session: session) >= cursor.offset + 6_012 }
        let evicted = try result(try await h.call("session.readOutput", ["id": id, "view": "stream", "cursor": cursor.token]))
        XCTAssertEqual(evicted["gap"] as? Bool, true)
        let reattached = try result(try await h.call("session.attachMirror", ["id": id]))
        let fresh = try XCTUnwrap(reattached["cursor"] as? String)
        let empty = try result(try await h.call("session.readOutput", ["id": id, "view": "stream", "cursor": fresh]))
        XCTAssertEqual(empty["gap"] as? Bool, false); XCTAssertEqual(empty["base64"] as? String, "")

        // After an app restart the old cursor is refused, and attaching again works.
        h.restartInstance()
        try await h.grant("full")
        let stale = try await h.code("session.readOutput", ["id": id, "view": "stream", "cursor": fresh])
        XCTAssertEqual(stale, "INVALID_CURSOR")
        let again = try await h.code("session.attachMirror", ["id": id])
        XCTAssertEqual(again, "OK")
    }
}
