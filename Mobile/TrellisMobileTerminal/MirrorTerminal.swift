import SwiftTerm
import SwiftUI
import UIKit

/// Bytes for a mirrored session, fed into the terminal that shows it (FR-MC11, MC-12). The terminal is always at the Mac's
/// columns and rows; the phone asks the Mac for a grid that fits it (`fittingGrid`, FR-MC21), and pinch, drag and
/// double-tap zoom and pan whatever the Mac gives.
/// A mirror always starts from `session.attachMirror`'s repaint, never from buffered bytes. Nothing is written to disk.
@MainActor
public final class MirrorFeed {
    public private(set) var columns: Int
    public private(set) var rows: Int
    /// What the person typed (the keyboard, a hardware keyboard); only while `typingAllowed`.
    public var onInput: (([UInt8]) -> Void)?
    /// **Type into sessions** (MC-13): without it the terminal never takes the keyboard.
    public var typingAllowed = false {
        didSet {
            view?.typingAllowed = typingAllowed
            if !typingAllowed { _ = view?.resignFirstResponder() }
        }
    }
    fileprivate weak var view: MirrorTerminalView?
    fileprivate weak var host: MirrorHostView?
    /// The phone's width now fits a different number of columns (shown first, rotated): ask the Mac again (FR-MC21).
    public var onFittingColumnsChanged: (() -> Void)?
    fileprivate var fittedColumns: Int?

    /// The columns and rows that fit the terminal's area at the terminal's font, within `session.setViewSize`'s bounds;
    /// nil before the terminal is laid out.
    public var fittingGrid: (columns: Int, rows: Int)? {
        guard let view, let host, host.bounds.width > 0, host.bounds.height > 0 else { return nil }
        let grid = view.getOptimalFrameSize(), terminal = view.getTerminal()
        guard terminal.cols > 0, terminal.rows > 0, grid.width > 0, grid.height > 0 else { return nil }
        let cell = CGSize(width: grid.width / CGFloat(terminal.cols), height: grid.height / CGFloat(terminal.rows))
        let columns = Int((host.bounds.width - host.adjustedContentInset.left - host.adjustedContentInset.right) / cell.width)
        let rows = Int((host.bounds.height - host.adjustedContentInset.top - host.adjustedContentInset.bottom) / cell.height)
        return (min(500, max(20, columns)), min(300, max(5, rows)))
    }

    /// Called as the host lays out: a change in the columns that fit is reported once.
    fileprivate func hostLaidOut() {
        guard let columns = fittingGrid?.columns, columns != fittedColumns else { return }
        fittedColumns = columns
        onFittingColumnsChanged?()
    }

    public init(columns: Int, rows: Int) { self.columns = max(1, columns); self.rows = max(1, rows) }

    /// The terminal's cursor-key mode, which the repaint's modes restore (MC-13: arrows match it).
    public var applicationCursor: Bool { view?.getTerminal().applicationCursor ?? false }

    public var keyboardShown: Bool { view?.isFirstResponder ?? false }

    public func write(_ bytes: [UInt8]) {
        guard let view, !bytes.isEmpty else { return }
        view.feeding = true
        view.feed(byteArray: bytes[...])
        view.feeding = false
    }

    /// A fresh terminal at the Mac's size, before a repaint (attaching again after a gap or a resize).
    public func reset(columns: Int, rows: Int) {
        self.columns = max(1, columns); self.rows = max(1, rows)
        guard let view else { return }
        view.feeding = true
        view.getTerminal().resetToInitialState()
        view.feeding = false
        host?.fit(columns: self.columns, rows: self.rows)
    }

    /// Clears what the terminal holds (the pane closed or the app left the foreground).
    public func clear() {
        guard let view else { return }
        view.feeding = true
        view.getTerminal().resetToInitialState()
        view.feeding = false
    }

    public func showKeyboard() { if typingAllowed { _ = view?.becomeFirstResponder() } }
    public func hideKeyboard() { _ = view?.resignFirstResponder() }

    fileprivate func attach(_ view: MirrorTerminalView, host: MirrorHostView) {
        self.view = view; self.host = host
        host.feed = self
        view.typingAllowed = typingAllowed
        view.onUserInput = { [weak self] bytes in
            guard let self, self.typingAllowed else { return }
            self.onInput?(bytes)
        }
        host.fit(columns: columns, rows: rows)
    }
}

/// SwiftTerm's view, kept to the Mac's grid. Replies the terminal makes while parsing output (device attributes, cursor
/// reports) are the Mac terminal's to give, so they are never sent again from here (MC-12: hostile output can't send input).
final class MirrorTerminalView: TerminalView {
    var typingAllowed = false
    var feeding = false
    var onUserInput: (([UInt8]) -> Void)?

    override var canBecomeFirstResponder: Bool { typingAllowed }

    override func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

/// Holds the terminal at the Mac's size in a zooming scroll view: pinch to zoom, drag to pan, double-tap to fit the width.
public final class MirrorHostView: UIScrollView, UIScrollViewDelegate {
    let terminal: MirrorTerminalView
    private let content = UIView()
    private var fitted = false

    init(terminal: MirrorTerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 0.2
        maximumZoomScale = 4
        bouncesZoom = true
        backgroundColor = .black
        addSubview(content)
        content.addSubview(terminal)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(fitWidth))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        accessibilityElements = [terminal]
    }

    required init?(coder: NSCoder) { nil }

    /// Sizes the terminal to exactly `columns` × `rows` cells. A half point more keeps SwiftTerm's own size check from
    /// rounding down to one cell fewer.
    func fit(columns: Int, rows: Int) {
        terminal.getTerminal().resize(cols: columns, rows: rows)
        let cell = terminal.getOptimalFrameSize()
        let size = CGSize(width: cell.width + 0.5, height: cell.height + 0.5)
        let scale = zoomScale
        zoomScale = 1
        terminal.frame = CGRect(origin: .zero, size: size)
        content.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        zoomScale = scale
        fitted = false
        setNeedsLayout()
    }

    weak var feed: MirrorFeed?

    public override func layoutSubviews() {
        super.layoutSubviews()
        feed?.hostLaidOut()
        guard !fitted, bounds.width > 0, terminal.frame.width > 0 else { return }
        fitted = true
        fitWidth()
    }

    @objc func fitWidth() {
        guard terminal.frame.width > 0 else { return }
        setZoomScale(min(maximumZoomScale, max(minimumZoomScale, bounds.width / terminal.frame.width)), animated: true)
    }

    public func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
}

/// The terminal of a mirrored pane. Input reaches `MirrorFeed.onInput` only with **Type into sessions**; without it the
/// terminal is read-only and never shows the keyboard.
public struct MirrorTerminal: UIViewRepresentable {
    private let feed: MirrorFeed
    private let label: String

    public init(feed: MirrorFeed, label: String) { self.feed = feed; self.label = label }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> MirrorHostView {
        let terminal = MirrorTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        terminal.terminalDelegate = context.coordinator
        // Taps zoom and pan here; they never become mouse reports to the session.
        terminal.allowMouseReporting = false
        terminal.inputAccessoryView = nil
        terminal.isAccessibilityElement = true
        terminal.accessibilityLabel = label
        let host = MirrorHostView(terminal: terminal)
        feed.attach(terminal, host: host)
        return host
    }

    public func updateUIView(_ host: MirrorHostView, context: Context) {
        host.terminal.accessibilityLabel = label
    }

    /// Only what the person typed goes on; links, the clipboard and the window title from output are ignored. SwiftTerm
    /// calls it on the main thread, where the view lives.
    public final class Coordinator: NSObject, TerminalViewDelegate {
        public func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let bytes = Array(data)
            // Focus reports follow the keyboard opening and closing, not the person's typing.
            guard bytes != [0x1B, 0x5B, 0x49], bytes != [0x1B, 0x5B, 0x4F] else { return }
            MainActor.assumeIsolated {
                guard let view = source as? MirrorTerminalView, !view.feeding else { return }
                view.onUserInput?(bytes)
            }
        }
        public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        public func setTerminalTitle(source: TerminalView, title: String) {}
        public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        public func scrolled(source: TerminalView, position: Double) {}
        public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        public func bell(source: TerminalView) {}
        public func clipboardCopy(source: TerminalView, content: Data) {}
        public func clipboardRead(source: TerminalView) -> Data? { nil }
        public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
