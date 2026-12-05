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

/// MAC-16: keeps the window's close/minimize/zoom buttons centered in the tab row, which is taller than the system title bar
/// (32 points on macOS 26, 28 before). There is no toolbar to make the title bar taller: built with the macOS 26 SDK, an
/// empty toolbar draws over the content beneath it and hid the tab row. AppKit lays the buttons out again on resizes, key
/// changes and full screen, so each move of theirs is answered by moving them back. Full screen is left alone.
@MainActor public final class WindowButtonCentering {
    private weak var window: NSWindow?
    private let rowHeight: CGFloat
    private var observers: [NSObjectProtocol] = []
    private var adjusting = false

    public init(window: NSWindow, rowHeight: CGFloat) {
        self.window = window
        self.rowHeight = rowHeight
        for button in buttons {
            button.postsFrameChangedNotifications = true
            observers.append(
                NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: button, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                })
        }
        apply()
    }

    private var buttons: [NSButton] { [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) } }

    /// Moves each button so its center sits half a row below the window's top edge.
    public func apply() {
        guard !adjusting, let window, !window.styleMask.contains(.fullScreen) else { return }
        adjusting = true
        defer { adjusting = false }
        for button in buttons {
            guard let superview = button.superview else { continue }
            let delta = (window.frame.height - rowHeight / 2) - button.convert(button.bounds, to: nil).midY
            guard abs(delta) > 0.25 else { continue }
            var frame = button.frame
            frame.origin.y += superview.isFlipped ? -delta : delta
            button.frame = frame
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

/// MAC-16: the system title bar still covers the top of the tab row, and a drag that begins there moves the window before
/// SwiftUI sees it; no view under the pointer can refuse it. So the window stops being movable by the system while the
/// pointer is over the tabs, and only then: everywhere else, and under sheets, it moves as any window does. Drawn behind
/// the tabs.
struct WindowDragBlocker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { BlockerView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class BlockerView: NSView {
        private var blocking = false { didSet { if blocking != oldValue { window?.isMovable = !blocking } } }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
            // A replaced area never reports the exit of the old one: when the tabs shrink or move from under a still pointer
            // (the last tab closed by its button, the sidebar toggled), the block has to end here.
            if blocking, let window, !visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { blocking = false }
        }

        override func mouseEntered(with event: NSEvent) { blocking = true }
        override func mouseExited(with event: NSEvent) { blocking = false }
        // Leaving the window (the tab row going away with the pointer still on it) must not leave it unmovable.
        override func viewWillMove(toWindow newWindow: NSWindow?) { blocking = false; super.viewWillMove(toWindow: newWindow) }
    }
}
