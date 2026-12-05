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

    /// A size is held under an authentication: when the grant is narrowed, expires or is revoked the connection stays
    /// open (the socket answers AUTH_REQUIRED), so the size is given back then, not when the client happens to leave.
    @MainActor
    func testASizeIsGivenBackWhenItsGrantIsNarrowedExpiredOrSignedInAgain() async throws {
        let h = try Harness()
        try await h.grant("full")
        try await h.grant("iPad")
        let (terminal, id) = try await runningSession(h)
        defer { terminal.close() }
        let own = terminal.native.getWindowSize()

        // Narrowed: given back at once, as the app does on every narrowing edit.
        _ = try await h.code("session.setViewSize", ["id": id, "size": size(40, 12)], as: "iPad")
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, 40)
        let all = await h.grants.grants
        var grant = try XCTUnwrap(all.first { $0.name == "iPad" })
        var settings = grant.settings
        settings.capabilities.remove(.sessionInput)
        grant = try await h.grants.update(grant.id, to: settings, expectedRevision: grant.revision, confirmedWidening: false)
        await h.handler.grantNarrowed(grant.id)
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, own.ws_col)
        XCTAssertTrue(h.model.viewerSizes.isEmpty)
        let stale = try await h.code("session.setViewSize", ["id": id, "size": size(40, 12)], as: "iPad")
        XCTAssertEqual(stale, "AUTH_REQUIRED")
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, own.ws_col)

        // Signing in again on the same connection starts without the size the earlier sign-in set.
        _ = try await h.code("session.setViewSize", ["id": id, "size": size(44, 12)])
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, 44)
        _ = try await h.reauthenticate("full")
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, own.ws_col)

        // Expired: the next call is AUTH_REQUIRED and gives it back.
        _ = try await h.code("session.setViewSize", ["id": id, "size": size(48, 12)])
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, 48)
        h.clock.advance(7200)
        let expired = try await h.code("session.get", ["id": id])
        XCTAssertEqual(expired, "AUTH_REQUIRED")
        XCTAssertEqual(terminal.native.getWindowSize().ws_col, own.ws_col)
        XCTAssertNil(terminal.native.viewerGrid)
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

    /// A layout pass that changes nothing (every SwiftUI update asks for one) and the pane growing must not take the
    /// terminal through the pane's full grid and back: each step would be a resize for the program and for the viewer.
    @MainActor
    func testLayoutUnderAViewersGridNeverResizesThroughThePanesGrid() throws {
        _ = NSApplication.shared
        let native = NativeTerminal()
        let container = TerminalContainerView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        container.native = native
        container.display(native.view, focused: false)
        container.layoutSubtreeIfNeeded()
        native.setViewerGrid(ViewerGrid(columns: 40, rows: 12, name: "iPhone"))
        var resizes: [String] = []
        native.onResized = { resizes.append("\($0)x\($1)") }
        container.display(native.view, focused: false)
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(resizes, [], "an unchanged layout")
        container.setFrameSize(NSSize(width: 1000, height: 700))
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(resizes, [], "a larger pane")
        XCTAssertEqual(native.gridSize.columns, 40); XCTAssertEqual(native.gridSize.rows, 12)
        XCTAssertEqual(native.view.frame.maxY, container.bounds.maxY, accuracy: 0.01)
        // Another host taking the terminal over (its tab shown again) keeps the grid too.
        let other = TerminalContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        other.native = native
        other.display(native.view, focused: false)
        other.layoutSubtreeIfNeeded()
        XCTAssertEqual(resizes, [], "shown in another host")
        native.setViewerGrid(nil)
        XCTAssertEqual(native.view.frame.size.width, other.bounds.width, "the pane is filled again")
        XCTAssertGreaterThan(native.gridSize.columns, 60)
    }

    /// A grid set while the pane was shown and given back (or changed) after its tab was hidden: the terminal has no host
    /// then, and still gets the pane's size back.
    @MainActor
    func testAGridSetOnScreenIsGivenBackOffScreen() throws {
        _ = NSApplication.shared
        let native = NativeTerminal()
        let container = TerminalContainerView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        container.native = native
        container.display(native.view, focused: false)
        container.layoutSubtreeIfNeeded()
        let full = native.gridSize
        native.setViewerGrid(ViewerGrid(columns: 40, rows: 12, name: "iPhone"))
        native.view.removeFromSuperview()
        native.setViewerGrid(ViewerGrid(columns: 60, rows: 14, name: "iPhone"))
        XCTAssertEqual(native.gridSize.columns, 60, "a wider grid (the phone rotated) isn't held to the earlier one"); XCTAssertEqual(native.gridSize.rows, 14)
        native.setViewerGrid(nil)
        XCTAssertEqual(native.gridSize.columns, full.columns); XCTAssertEqual(native.gridSize.rows, full.rows)
    }
}
