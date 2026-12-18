// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// The bar can always fall back to its original list and grid controls.
public enum DesktopBarStyle: String, CaseIterable, Sendable {
    case numbers, thumbnails, compact
}

/// All measurements are logical points. Keep hit regions fixed during hover
/// magnification. The drawer has its own hit region, outside the Dock.
public struct DesktopBarMetrics: Equatable, Sendable {
    public let style: DesktopBarStyle
    public let thickness: Double
    public let length: Double
    public let cellLengths: [Double]
    public let showsName: Bool
    public let wraps: Bool
    private static let stackedTools = 31.0
    public var toolsLength: Double { wraps ? Self.stackedTools : Self.tools }
    public let isCollapsed: Bool
    public static let inset = 5.0
    public static let separator = 9.0
    public static let tools = 72.0

    init(space: Double, thickness: Double, count: Int, requested: DesktopBarStyle, namedIndex: Int?) {
        let size = min(58, max(36, thickness - 4))
        let padding = 2 * Self.inset + Self.separator + Self.tools
        for choice in (requested == .thumbnails ? [requested, .numbers] : [requested])
            where requested != .compact && (1...16).contains(count) {
            let cell = choice == .thumbnails ? 54.0 : 34.0
            let minimum = Double(count) * cell + padding
            if minimum > space {
                // A tall Dock on a small display can fit two rows of full
                // buttons. Keep every desktop and both tools within reach.
                let columns = Double((count + 1) / 2)
                let reserved = 2 * Self.inset + Self.separator + Self.stackedTools
                let width = min(cell, ((space - reserved) / columns).rounded(.down))
                guard count >= 2, size >= 58, width >= 28 else { continue }
                wraps = true
                showsName = false
                self.style = choice
                self.thickness = size
                length = reserved + columns * width
                cellLengths = Array(repeating: width, count: count)
                isCollapsed = false
                return
            }
            wraps = false
            var slots = Array(repeating: cell, count: count)
            if choice == .numbers, let namedIndex, slots.indices.contains(namedIndex), minimum + 74 <= space {
                slots[namedIndex] += 74
                showsName = true
            } else {
                showsName = false
            }
            self.style = choice
            self.thickness = size
            length = minimum + (showsName ? 74 : 0)
            cellLengths = slots
            isCollapsed = false
            return
        }
        style = .compact
        wraps = false
        self.thickness = 32
        isCollapsed = space < 88
        length = isCollapsed ? 32 : 88
        cellLengths = []
        showsName = false
    }

    public var cellsPerLine: Int { wraps ? (cellLengths.count + 1) / 2 : cellLengths.count }
    public var lineThickness: Double { (thickness - 2 * Self.inset) / (wraps ? 2 : 1) }

    public func index(at offset: Double, across: Double? = nil) -> Int? {
        guard !wraps || across != nil else { return nil }
        let cross = (across ?? thickness / 2) - Self.inset
        guard cross >= 0, cross < thickness - 2 * Self.inset else { return nil }
        let first = wraps && cross >= lineThickness ? cellsPerLine : 0
        var start = Self.inset
        for index in first ..< min(first + cellsPerLine, cellLengths.count) {
            let end = start + cellLengths[index]
            if offset >= start && offset < end { return index }
            start = end
        }
        return nil
    }
}

/// Two separate hit regions in top-left points. Never use their bounding box
/// as a panel, since that box can contain part of the native Dock.
public struct DockCompanionPlacement: Equatable, Sendable {
    public enum Edge: String, Sendable { case bottom, left, right }

    public let displayID: DisplayID
    public let bar: DesktopBarMetrics
    public let control: BTRect
    public let drawer: BTRect
    public let isCollapsed: Bool
    public let edge: Edge

    /// Shrink inside the safe rectangle. Keep the edge closest to the
    /// bottom Dock fixed, or stay centered next to a vertical Dock.
    public func fittedDrawer(in bounds: BTRect, contentHeight: Double, anchorY: Double? = nil) -> BTRect {
        guard contentHeight.isFinite, contentHeight > 0, contentHeight < bounds.size.height else { return bounds }
        var result = bounds
        let removed = bounds.size.height - contentHeight
        let center = anchorY ?? bounds.midY
        result.origin.y += edge == .bottom ? removed : min(removed, max(0, center - bounds.minY - contentHeight / 2))
        result.size.height = contentHeight
        return result
    }

    public func desktopIndex(at point: BTPoint) -> Int? {
        guard control.contains(point) else { return nil }
        let x = point.x - control.minX
        let y = point.y - control.minY
        return edge == .bottom ? bar.index(at: x, across: y) : bar.index(at: y, across: x)
    }

    /// Requires the currently shown Dock list, never a cached strip thickness.
    public init?(dock: BTRect?, edge: Edge, display: DisplaySnapshot, desktopCount: Int = 0,
                 style: DesktopBarStyle = .numbers, namedIndex: Int? = nil) {
        self.edge = edge
        displayID = display.id
        let screen = display.frame
        guard let dock, dock.size.width >= 16, dock.size.height >= 16,
              [dock, screen, display.visibleFrame].allSatisfy({
                  !$0.isEmpty && $0.minX.isFinite && $0.minY.isFinite && $0.maxX.isFinite && $0.maxY.isFinite
              }),
              screen.contains(dock.origin), screen.contains(BTPoint(x: dock.maxX, y: dock.maxY)),
              let visible = screen.intersection(display.visibleFrame)
        else { return nil }

        let edgeInset = switch edge {
        case .bottom: screen.maxY - dock.maxY
        case .left: dock.minX - screen.minX
        case .right: screen.maxX - dock.maxX
        }
        // The observed list can sit slightly inside the physical edge.
        guard edgeInset <= 12 else { return nil }

        let gap = 8.0
        let horizontal = edge == .bottom
        let bounds = screen.insetBy(dx: gap, dy: gap)
        let start = horizontal ? bounds.minX : visible.minY + gap
        let end = horizontal ? bounds.maxX : bounds.maxY
        let before = (horizontal ? dock.minX : dock.minY) - gap
        let after = (horizontal ? dock.maxX : dock.maxY) + gap
        let space = max(before - start, end - after)
        guard space >= 32 else { return nil }

        // Prefer the trailing end, then the leading end, before collapsing.
        bar = DesktopBarMetrics(space: space, thickness: horizontal ? dock.size.height : dock.size.width,
                                count: desktopCount, requested: style, namedIndex: horizontal ? namedIndex : nil)
        isCollapsed = bar.isCollapsed
        let length = bar.length
        let buttonSize = bar.thickness
        let position = after + length <= end ? after : before - length
        let button = horizontal
            ? BTRect(x: position, y: dock.midY - buttonSize / 2, width: length, height: buttonSize)
            : BTRect(x: dock.midX - buttonSize / 2, y: position, width: buttonSize, height: length)
        control = button.clamped(to: bounds)

        // The drawer opens inward, including when the Dock auto-hides and
        // the visible frame still covers the whole Dock strip.
        let work = visible.insetBy(dx: gap, dy: gap)
        let size = BTSize(width: 288, height: 320)
        let origin = BTPoint(x: control.midX - size.width / 2, y: control.midY - size.height / 2)
        var panel = BTRect(origin: origin, size: size)
        switch edge {
        case .bottom: panel.origin.y = min(dock.minY, control.minY) - gap - panel.size.height
        case .left: panel.origin.x = max(dock.maxX, control.maxX) + gap
        case .right: panel.origin.x = min(dock.minX, control.minX) - gap - panel.size.width
        }
        drawer = panel.clamped(to: work)
        guard control.size == button.size, control.intersection(dock) == nil,
              drawer.size == panel.size, drawer.intersection(control) == nil,
              drawer.intersection(dock) == nil else { return nil }
    }
}
