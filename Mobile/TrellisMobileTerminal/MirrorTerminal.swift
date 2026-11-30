import SwiftTerm
import SwiftUI
import UIKit

/// Bytes for a mirrored session, fed into the terminal that shows it (FR-MC11). The phone never resizes the session,
/// so the terminal is sized to the Mac's columns and rows. Output that arrives before the view exists is dropped;
/// a mirror always starts from `session.attachMirror`'s repaint (MC-6, MC-12), never from buffered bytes.
@MainActor
public final class MirrorFeed {
    public private(set) var columns: Int
    public private(set) var rows: Int
    fileprivate weak var view: TerminalView?

    public init(columns: Int, rows: Int) { self.columns = max(1, columns); self.rows = max(1, rows) }

    public func write(_ bytes: [UInt8]) { view?.feed(byteArray: bytes[...]) }

    /// The Mac resized the session; the caller attaches again for a fresh repaint (MC-12).
    public func resize(columns: Int, rows: Int) {
        self.columns = max(1, columns); self.rows = max(1, rows)
        view?.getTerminal().resize(cols: self.columns, rows: self.rows)
    }

    fileprivate func attach(_ view: TerminalView) {
        self.view = view
        view.getTerminal().resize(cols: columns, rows: rows)
    }
}

/// A read-only terminal for a mirrored pane. Typing arrives with MC-13; until then input is discarded here.
public struct MirrorTerminal: UIViewRepresentable {
    private let feed: MirrorFeed

    public init(feed: MirrorFeed) { self.feed = feed }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero)
        view.terminalDelegate = context.coordinator
        view.isAccessibilityElement = true
        view.accessibilityLabel = String(localized: "Terminal")
        feed.attach(view)
        return view
    }

    public func updateUIView(_ view: TerminalView, context: Context) {}

    /// Drops what the terminal would send to the session; MC-13 replaces this with `session.sendInput`.
    public final class Coordinator: NSObject, TerminalViewDelegate {
        public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        public func setTerminalTitle(source: TerminalView, title: String) {}
        public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        public func send(source: TerminalView, data: ArraySlice<UInt8>) {}
        public func scrolled(source: TerminalView, position: Double) {}
        public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        public func bell(source: TerminalView) {}
        public func clipboardCopy(source: TerminalView, content: Data) {}
        public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
