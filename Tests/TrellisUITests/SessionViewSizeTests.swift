import AppKit
import XCTest
import TrellisControl
import TrellisCore
import TrellisTerminal
@testable import TrellisUI

/// FR-MC21: `session.setViewSize` gives a session a viewer's grid while that connection views it, over the real model and
/// a real PTY: the program sees the size, the latest viewer's applies, and it is given back on release, on disconnect and
/// with **Use This Mac's Size**.
final class SessionViewSizeTests: XCTestCase {
    @MainActor
    private func runningSession(_ h: Harness) async throws -> (NativeTerminalHandle, String) {
        let _: [String: Any] = try await h.value("space", "space.create", ["name": "Phone"])
        let pane = try XCTUnwrap(h.model.presentation.activePane?.id)
        let script = #"printf VIEW-READY; exec /bin/cat"#
        _ = try await h.model.service.execute(.configureStoppedSession(paneID: pane, launch: .process(executable: "/bin/zsh", arguments: ["-f", "-c", script], directory: "/tmp")))
        await h.model.refresh()
        _ = try await h.code("session.start", ["paneId": pane.uuidString])
        let terminal = NativeTerminalHandle(try XCTUnwrap(h.model.terminals[pane]))
        try await terminal.waitFor("VIEW-READY")
        return (terminal, terminal.native.sessionID.uuidString.lowercased())
    }

    private func size(_ columns: Int, _ rows: Int) -> [String: Any] { ["columns": columns, "rows": rows] }

    @MainActor
    func testTheLatestViewersGridAppliesUntilItIsGivenBack() async throws {
        let h = try Harness()
        try await h.grant("full")
        try await h.grant("iPad")
        let (terminal, id) = try await runningSession(h)
        defer { terminal.close() }
        let own = terminal.native.getWindowSize()
        XCTAssertGreaterThan(own.ws_col, 60)

        // The phone's grid reaches the PTY before the call returns, so an attach right after has it.
        let phone = try result(try await h.call("session.setViewSize", ["id": id, "size": size(40, 12)]))
        XCTAssertEqual(phone["columns"] as? Int, 40); XCTAssertEqual(phone["rows"] as? Int, 12)
        XCTAssertEqual(phone["sizedFor"] as? String, "you")
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, 40); XCTAssertEqual(terminal.native.getWindowSize().ws_row, 12)
        XCTAssertEqual(terminal.native.viewerGrid, ViewerGrid(columns: 40, rows: 12, name: "full"), "the pane names who sized it")
        let mirror = try result(try await h.call("session.attachMirror", ["id": id]))
        XCTAssertEqual(mirror["columns"] as? Int, 40)

        // A second viewer's applies; when it goes, the first one's applies again.
        let tablet = try result(try await h.call("session.setViewSize", ["id": id, "size": size(50, 15)], as: "iPad"))
        XCTAssertEqual(tablet["columns"] as? Int, 50); XCTAssertEqual(tablet["sizedFor"] as? String, "you")
        let seen = try result(try await h.call("session.setViewSize", ["id": id, "size": size(40, 12)]))
        XCTAssertEqual(seen["sizedFor"] as? String, "you", "calling again makes it the latest")
        let other = try result(try await h.call("session.setViewSize", ["id": id, "size": size(50, 15)], as: "iPad"))
        XCTAssertEqual(other["sizedFor"] as? String, "you")
        await h.disconnect("iPad")
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, 40, "a closed connection gives its size back")

        // Giving it back restores the app's own size.
        let back = try result(try await h.call("session.setViewSize", ["id": id]))
        XCTAssertTrue(back["sizedFor"] is NSNull)
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, own.ws_col); XCTAssertEqual(terminal.native.getWindowSize().ws_row, own.ws_row)
        XCTAssertNil(terminal.native.viewerGrid)
        XCTAssertTrue(h.model.viewerSizes.isEmpty)
    }

    @MainActor
    func testUseThisMacsSizeAndLimits() async throws {
        let h = try Harness()
        try await h.grant("full")
        try await h.grant("noOutput", Set(CapabilityV2.allCases).subtracting([.sessionOutputRead]))
        let (terminal, id) = try await runningSession(h)
        defer { terminal.close() }
        let own = terminal.native.getWindowSize()

        // Never larger than the pane: a big grid is cut to what the pane holds.
        let big = try result(try await h.call("session.setViewSize", ["id": id, "size": size(500, 300)]))
        XCTAssertEqual(big["columns"] as? Int, Int(own.ws_col)); XCTAssertEqual(big["rows"] as? Int, Int(own.ws_row))

        // **Use This Mac's Size** gives every viewer's size back; another call sets one again.
        _ = try await h.code("session.setViewSize", ["id": id, "size": size(30, 10)])
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, 30)
        terminal.native.onUseAppSize?()
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, own.ws_col)
        XCTAssertNil(terminal.native.viewerGrid)
        _ = try await h.code("session.setViewSize", ["id": id, "size": size(30, 10)])
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, 30)

        // Bounds, permission and scope.
        let narrow = try await h.code("session.setViewSize", ["id": id, "size": size(10, 10)])
        XCTAssertNotEqual(narrow, "OK")
        let half = try await h.code("session.setViewSize", ["id": id, "size": ["columns": 40]])
        XCTAssertNotEqual(half, "OK", "a size needs both columns and rows")
        let denied = try await h.code("session.setViewSize", ["id": id, "size": size(40, 12)], as: "noOutput")
        XCTAssertEqual(denied, "PERMISSION_DENIED")
        let missing = try await h.code("session.setViewSize", ["id": UUID().uuidString, "size": size(40, 12)])
        XCTAssertEqual(missing, "NOT_FOUND")
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, 30, "refused calls change nothing")
    }

    /// On screen, the pane's container lays the terminal out at the viewer's grid from the top left and fills the pane again
    /// once it's given back.
    @MainActor
    func testAShownPaneTakesTheViewersGridFromTheTopLeft() throws {
        _ = NSApplication.shared
        let native = NativeTerminal()
        let container = TerminalContainerView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        container.native = native
        container.display(native.view, focused: false)
        container.layoutSubtreeIfNeeded()
        let full = native.gridSize
        XCTAssertGreaterThan(full.columns, 60)
        native.setViewerGrid(ViewerGrid(columns: 40, rows: 12, name: "iPhone"))
        XCTAssertEqual(native.gridSize.columns, 40); XCTAssertEqual(native.gridSize.rows, 12)
        XCTAssertEqual(native.view.frame.minX, 0)
        XCTAssertEqual(native.view.frame.maxY, container.bounds.maxY, accuracy: 0.01, "top-aligned")
        native.setViewerGrid(nil)
        XCTAssertEqual(native.gridSize.columns, full.columns); XCTAssertEqual(native.gridSize.rows, full.rows)
    }
}
