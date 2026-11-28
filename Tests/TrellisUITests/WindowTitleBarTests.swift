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
}
