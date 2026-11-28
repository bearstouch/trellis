import AppKit
import SwiftUI

/// MAC-16: what double-clicking the title bar does, from System Settings → Desktop & Dock ("AppleActionOnDoubleClick" in
/// the global domain). Fill has no public API, so it zooms like the default.
public enum TitleBarDoubleClickAction: Equatable, Sendable {
    case zoom, minimize, none

    public init(preference: String?) {
        switch preference {
        case "Minimize": self = .minimize
        case "None": self = .none
        default: self = .zoom
        }
    }

    @MainActor func perform(on window: NSWindow) {
        switch self {
        case .zoom: window.performZoom(nil)
        case .minimize: window.performMiniaturize(nil)
        case .none: break
        }
    }
}

/// MAC-16: the window has no title bar of its own, so the empty parts of the top row stand in for it: a drag moves the
/// window and a double-click does what the system setting says. Drawn behind the row's own controls, which keep their clicks.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                TitleBarDoubleClickAction(preference: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")).perform(on: window)
            } else {
                window.performDrag(with: event)
            }
        }
    }
}
