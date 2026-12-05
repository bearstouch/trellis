import Foundation

public struct WorkspacePresentation: Sendable {
    public let snapshot: WorkspaceSnapshot
    public init(snapshot: WorkspaceSnapshot) { self.snapshot = snapshot }
    public var selectedSpace: Space? { snapshot.spaces.first { $0.id == snapshot.activeSpaceID } }
    public var visibleTabs: [WorkspaceTab] { selectedSpace?.tabIDs.compactMap { snapshot.tabs[$0] } ?? [] }
    public var selectedTab: WorkspaceTab? { selectedSpace.flatMap { snapshot.tabs[$0.activeTabID] } }
    public var activePane: WorkspacePane? { selectedTab.flatMap { snapshot.panes[$0.activePaneID] } }
    public var isEmpty: Bool { snapshot.spaces.isEmpty }
}

public struct CanvasDimensions: Equatable, Sendable {
    public static let dividerThickness: Double = 1
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
    public static func minimum(for layout: PaneLayout, cellWidth: Double = 8, cellHeight: Double = 18) -> Self {
        switch layout {
        case .pane: return Self(width: cellWidth * 20, height: cellHeight * 5 + 26)
        case .split(_, let axis, let ratio, let children):
            guard children.count == 2, ratio.isFinite, (0.1...0.9).contains(ratio) else {
                return Self(width: cellWidth * 20, height: cellHeight * 5 + 26)
            }
            let first = minimum(for: children[0], cellWidth: cellWidth, cellHeight: cellHeight)
            let second = minimum(for: children[1], cellWidth: cellWidth, cellHeight: cellHeight)
            return axis == .x
                ? Self(width: max(first.width / ratio, second.width / (1 - ratio)) + dividerThickness, height: max(first.height, second.height))
                : Self(width: max(first.width, second.width), height: max(first.height / ratio, second.height / (1 - ratio)) + dividerThickness)
        }
    }
    /// The ratio nearest `requested` that a dragged divider can take in a split `length` points long on its axis:
    /// the first child gets whole points, and neither child goes below its minimum (FR-P02). Nil when the split has no room to move.
    public static func dividerRatio(nearest requested: Double, in layout: PaneLayout, length: Double) -> Double? {
        guard case .split(_, let axis, _, let children) = layout, children.count == 2, requested.isFinite, length.isFinite else { return nil }
        let usable = length - dividerThickness
        guard usable > 0 else { return nil }
        let first = minimum(for: children[0]), second = minimum(for: children[1])
        // Just inside the store's 0.1...0.9 and minimum checks, so a clamped drag is never rejected for rounding.
        let lower = max(0.1, (axis == .x ? first.width : first.height) / usable) + 1e-9
        let upper = min(0.9, 1 - (axis == .x ? second.width : second.height) / usable) - 1e-9
        guard lower <= upper else { return nil }
        return min(max((requested * usable).rounded() / usable, lower), upper)
    }
    public func fitting(width: Double, height: Double) -> Self {
        Self(width: max(self.width, width), height: max(self.height, height))
    }
}

public struct WindowRectangle: Equatable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public func constrained(to displays: [Self]) -> Self {
        let available = displays.filter { [$0.x, $0.y, $0.width, $0.height].allSatisfy(\.isFinite) && $0.width > 0 && $0.height > 0 }
        guard let first = available.first else { return Self(x: 100, y: 100, width: 980, height: 620) }
        guard [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 else {
            return Self(x: first.x, y: first.y, width: min(980, first.width), height: min(620, first.height))
        }
        func overlap(_ display: Self) -> Double {
            max(0, min(x + width, display.x + display.width) - max(x, display.x))
                * max(0, min(y + height, display.y + display.height) - max(y, display.y))
        }
        let display = available.max { overlap($0) < overlap($1) } ?? first
        let w = min(width, display.width), h = min(height, display.height)
        return Self(
            x: min(max(x, display.x), display.x + display.width - w),
            y: min(max(y, display.y), display.y + display.height - h), width: w, height: h)
    }
    /// A window of the given size centered over this one, kept inside `display` (the parent's visible screen frame).
    public func centering(width: Double, height: Double, within display: Self) -> Self {
        Self(x: x + (self.width - width) / 2, y: y + (self.height - height) / 2, width: width, height: height).constrained(to: [display])
    }
}
