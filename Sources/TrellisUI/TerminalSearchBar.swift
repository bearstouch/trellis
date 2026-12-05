import AppKit
import SwiftUI
import TrellisCore
import TrellisTerminal

struct TerminalSearchBar: View {
    @ObservedObject var terminal: NativeTerminal

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                PaneSearchField(terminal: terminal)
                    .frame(minHeight: 22, maxHeight: 22)
                    .onChange(of: terminal.searchQuery) { _, _ in terminal.findInPane(reset: true) }
                Button {
                    terminal.onFocused?(); terminal.findInPane(forward: false)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .accessibilityLabel(L("Previous Match")).help(L("Previous Match (⇧⌘G)"))
                Button {
                    terminal.onFocused?(); terminal.findInPane()
                } label: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel(L("Next Match")).help(L("Next Match (⌘G)"))
                Button {
                    terminal.closeSearch()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel(L("Close Search")).help(L("Close Search (Esc)"))
            }
            Text(terminal.searchStatus).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                .frame(height: 24, alignment: .leading)
        }.buttonStyle(.plain).padding(7).background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SearchableTerminalSurface: View {
    @ObservedObject var terminal: NativeTerminal
    let isFocused: Bool
    let background: Color
    var dim = 0.0
    /// The terminal draws its own translucent background (FR-TH10), so only the margins are painted under it.
    var opacity = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// No top inset: the pane header above already separates the first row.
    private static let inset = EdgeInsets(top: 0, leading: 8, bottom: 4, trailing: 8)
    var body: some View {
        VStack(spacing: 0) {
            // Keyed by terminal: a reused surface (another tab of the same shape) must not keep the previous
            // pane's field, whose coordinator would type into, search and close that pane instead.
            if terminal.searchVisible { TerminalSearchBar(terminal: terminal).id(ObjectIdentifier(terminal)) }
            if let grid = terminal.viewerGrid { ViewerSizeStrip(grid: grid) { terminal.onUseAppSize?() } }
            // Opening/selecting a pane with an active find field must not let
            // the native terminal host steal that field's first responder.
            NativeTerminalSurface(terminal: terminal, isFocused: isFocused && !terminal.searchVisible)
                .padding(Self.inset)
                .background {
                    if opacity < 1 {
                        MarginFrame(insets: Self.inset).fill(background.opacity(opacity), style: FillStyle(eoFill: true))
                    } else {
                        background
                    }
                }
                // FR-P05: the terminal only, not the find bar, and never in the way of its clicks and scrolling.
                .overlay {
                    background.opacity(dim).allowsHitTesting(false).accessibilityHidden(true)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: dim)
                }
        }
    }
}

/// A focus request is an event, rather than a Boolean that can remain true after
/// AppKit moves first responder back to a terminal. Fulfill it after attachment.
private struct PaneSearchField: NSViewRepresentable {
    @ObservedObject var terminal: NativeTerminal
    func makeCoordinator() -> Coordinator { Coordinator(terminal) }
    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.placeholderString = L("Find in this pane")
        field.setAccessibilityLabel(L("Find in this pane"))
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = .systemFont(ofSize: 13)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.onFocused = { [weak terminal] in terminal?.onFocused?() }
        return field
    }
    func updateNSView(_ field: SearchField, context: Context) {
        if field.stringValue != terminal.searchQuery { field.stringValue = terminal.searchQuery }
        field.requestFocus(terminal.searchFocusRequest)
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let terminal: NativeTerminal
        init(_ terminal: NativeTerminal) { self.terminal = terminal }
        func controlTextDidBeginEditing(_ notification: Notification) { terminal.onFocused?() }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            terminal.searchQuery = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                terminal.submitSearch(); return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                terminal.closeSearch(); return true
            }
            return false
        }
    }
    final class SearchField: NSTextField {
        var onFocused: (() -> Void)?
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { onFocused?() }
            return accepted
        }
        private var request: UUID?
        private var pendingFocus = false
        func requestFocus(_ token: UUID) {
            guard request != token else { return }
            request = token
            pendingFocus = true
            scheduleFocus()
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); scheduleFocus() }
        private func scheduleFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pendingFocus, let window = self.window,
                    !self.isHiddenOrHasHiddenAncestor
                else { return }
                if window.makeFirstResponder(self) { self.pendingFocus = false }
            }
        }
    }
}

/// FR-MC21: the pane is at a viewer's grid (a phone's); the button gives it back its own size.
private struct ViewerSizeStrip: View {
    let grid: ViewerGrid
    let useAppSize: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "iphone").accessibilityHidden(true)
            Text(L("Sized for %1$@ (%2$d × %3$d)", grid.name, grid.columns, grid.rows)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button(L("Use This Mac's Size"), action: useAppSize).controlSize(.small)
        }
        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
    }
}
