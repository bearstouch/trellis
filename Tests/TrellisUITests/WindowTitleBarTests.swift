import AppKit
import XCTest
@testable import TrellisUI

/// MAC-16: the tab row stands in for the title bar, so a double-click there follows the system's title bar setting.
@MainActor
final class WindowTitleBarTests: XCTestCase {
    func testDoubleClickFollowsTheSystemSetting() {
        XCTAssertEqual(TitleBarDoubleClickAction(preference: nil), .zoom)
        XCTAssertEqual(TitleBarDoubleClickAction(preference: "Maximize"), .zoom)
        XCTAssertEqual(TitleBarDoubleClickAction(preference: "Fill"), .zoom)
        XCTAssertEqual(TitleBarDoubleClickAction(preference: "Minimize"), .minimize)
        XCTAssertEqual(TitleBarDoubleClickAction(preference: "None"), TitleBarDoubleClickAction.none)
        XCTAssertEqual(TitleBarDoubleClickAction(preference: "unexpected"), .zoom)
    }

    func testDoNothingLeavesTheWindowAlone() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: true)
        let frame = window.frame
        TitleBarDoubleClickAction.none.perform(on: window)
        XCTAssertEqual(window.frame, frame)
        XCTAssertFalse(window.isMiniaturized)
    }

    /// 1.4.1 sized the title bar with a toolbar, which hid the tab row in SDK 26 builds; the buttons are now moved instead.
    func testWindowButtonsAreCenteredInTheTabRowAndStayThere() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        XCTAssertNil(window.toolbar)
        let centering = WindowButtonCentering(window: window, rowHeight: 40)
        func centers() -> [CGFloat] {
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }.map {
                window.frame.height - $0.convert($0.bounds, to: nil).midY
            }
        }
        XCTAssertEqual(centers().count, 3)
        for center in centers() { XCTAssertEqual(center, 20, accuracy: 0.5) }

        // AppKit laying the title bar out again moves a button; it is moved back.
        let close = window.standardWindowButton(.closeButton)!
        close.setFrameOrigin(NSPoint(x: close.frame.minX, y: close.frame.minY + 6))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(centers()[0], 20, accuracy: 0.5)
        window.setContentSize(NSSize(width: 640, height: 420))
        centering.apply()
        for center in centers() { XCTAssertEqual(center, 20, accuracy: 0.5) }
    }
}
