import Foundation
import TrellisTerminal

/// FR-MC21: a connection's grid for a session while it views it (a phone). Held in memory only, per connection.
struct ViewerSize: Equatable {
    let connectionID: UUID
    let name: String
    let columns: Int
    let rows: Int
}

extension AppWorkspaceModel {
    /// Sets (or, with nil, gives back) the connection's size for the session and applies the latest one. Returns the
    /// session's grid afterwards and whose size it is; nil when the session has no terminal.
    @discardableResult
    func setViewSize(sessionID: UUID, connectionID: UUID, name: String, columns: Int?, rows: Int?) -> (columns: Int, rows: Int, sizedFor: ViewerSize?)? {
        guard let terminal = terminal(sessionID: sessionID) else { return nil }
        var sizes = viewerSizes[sessionID, default: []].filter { $0.connectionID != connectionID }
        if let columns, let rows { sizes.append(ViewerSize(connectionID: connectionID, name: name, columns: columns, rows: rows)) }
        viewerSizes[sessionID] = sizes.isEmpty ? nil : sizes
        applyViewSize(terminal)
        let grid = terminal.gridSize
        return (grid.columns, grid.rows, viewerSizes[sessionID]?.last)
    }

    /// The connection closed: every size it set is given back.
    func releaseViewSizes(connectionID: UUID) {
        for (sessionID, sizes) in viewerSizes where sizes.contains(where: { $0.connectionID == connectionID }) {
            let kept = sizes.filter { $0.connectionID != connectionID }
            viewerSizes[sessionID] = kept.isEmpty ? nil : kept
            if let terminal = terminal(sessionID: sessionID) { applyViewSize(terminal) }
        }
    }

    /// **Use This Mac's Size**: every viewer's size for the session is given back.
    func useAppSize(sessionID: UUID) {
        viewerSizes[sessionID] = nil
        if let terminal = terminal(sessionID: sessionID) { applyViewSize(terminal) }
    }

    private func terminal(sessionID: UUID) -> NativeTerminal? { terminals.values.first { $0.sessionID == sessionID } }

    private func applyViewSize(_ terminal: NativeTerminal) {
        // Sizes of sessions that ended go with them.
        let live = Set(terminals.values.map(\.sessionID))
        viewerSizes = viewerSizes.filter { live.contains($0.key) }
        let size = viewerSizes[terminal.sessionID]?.last
        terminal.setViewerGrid(size.map { ViewerGrid(columns: $0.columns, rows: $0.rows, name: $0.name) })
    }
}
