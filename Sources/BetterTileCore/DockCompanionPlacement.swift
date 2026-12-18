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
    private static let stackedTools = 28.0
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
                // A 58 pt bar already provides two 24 pt rows. Match that
                // hit size for numbers, but leave space to read a miniature.
                let minimumWidth = choice == .numbers ? 24.0 : 28.0
                guard count >= 2, size >= 58, width >= minimumWidth else { continue }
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

/// The part of a single display where a Dock panel can open. A full Dock
/// can still show app previews even if neither end has room for Desktop Bar.
public struct DockPreviewArea: Equatable, Sendable {
    public let edge: DockCompanionPlacement.Edge
    public let bounds: BTRect
    static let gap = 8.0

    public init?(dock: BTRect, display: DisplaySnapshot, control: BTRect? = nil, tile: BTRect? = nil) {
        let screen = display.frame
        guard dock.size.width >= 16, dock.size.height >= 16,
              [dock, screen, display.visibleFrame].allSatisfy({
                  !$0.isEmpty && $0.minX.isFinite && $0.minY.isFinite && $0.maxX.isFinite && $0.maxY.isFinite
              }),
              screen.contains(dock.origin), screen.contains(BTPoint(x: dock.maxX, y: dock.maxY)),
              let visible = screen.intersection(display.visibleFrame) else { return nil }

        let gap = Self.gap
        var work = visible.insetBy(dx: gap, dy: gap)
        // The list can be slightly inset. Magnification can push the tile
        // beyond the list. The panel must clear both and the adjacent control.
        let obstacles = [dock, control, tile].compactMap { $0 }
        if dock.size.width > dock.size.height {
            guard screen.maxY - dock.maxY <= 12 else { return nil }
            edge = .bottom
            for obstacle in obstacles {
                work.size.height = min(work.size.height, obstacle.minY - gap - work.minY)
            }
        } else if dock.minX - screen.minX <= 12 {
            edge = .left
            for obstacle in obstacles {
                let left = max(work.minX, obstacle.maxX + gap)
                work.size.width = work.maxX - left
                work.origin.x = left
            }
        } else {
            guard screen.maxX - dock.maxX <= 12 else { return nil }
            edge = .right
            for obstacle in obstacles {
                work.size.width = min(work.size.width, obstacle.minX - gap - work.minX)
            }
        }
        guard !work.isEmpty else { return nil }
        bounds = work
    }

    /// Center on the originating item, then slide along the Dock just
    /// enough to keep the complete panel inside this display.
    public func frame(size: BTSize, at anchor: BTPoint) -> BTRect? {
        guard anchor.x.isFinite, anchor.y.isFinite, size.width > 0, size.height > 0,
              size.width <= bounds.size.width, size.height <= bounds.size.height else { return nil }
        let x = edge == .bottom ? (anchor.x - size.width / 2).rounded()
            : edge == .left ? bounds.minX : bounds.maxX - size.width
        let y = edge == .bottom ? bounds.maxY - size.height : (anchor.y - size.height / 2).rounded()
        return BTRect(origin: BTPoint(x: x, y: y), size: size).clamped(to: bounds)
    }
}

/// Give every preview a full hit target before its picture is ready.
/// Extra windows use another page instead of shrinking to unreadable sizes.
public struct DockWindowPreviewLayout: Equatable, Sendable {
    public static let inset = 10.0
    public static let spacing = 4.0
    public static let header = 28.0
    public static let caption = 28.0
    public enum Axis: String, CaseIterable, Sendable { case horizontal, vertical }
    public let axis: Axis
    public let columns: Int
    public let rows: Int
    public var pageSize: Int { columns * rows }
    public let pageCount: Int
    private let count: Int
    public let cardWidth: Double
    public let pictureHeight: Double
    public let frame: BTRect

    public init?(in area: DockPreviewArea, anchor: BTPoint, windowCount: Int, pictures: Bool,
                 axis: Axis = .horizontal) {
        let available = area.bounds.size.width - 2 * Self.inset
        let gap = Self.spacing
        let fixed = 2 * Self.inset + Self.header + gap
        let height = area.bounds.size.height - fixed
        guard windowCount > 0, available >= 144, height >= Self.caption + 48 else { return nil }
        self.axis = axis
        count = windowCount
        let maximum = min(4, windowCount)
        let capacity = (1...maximum).last { Double($0) * (164 + gap) - gap <= available } ?? 1
        let horizontalPages = (windowCount - 1) / capacity + 1
        columns = axis == .horizontal ? (windowCount - 1) / horizontalPages + 1 : 1
        let idealWidth = pictures ? (columns == 1 ? 260.0 : 224.0) : 172.0
        cardWidth = min(idealWidth, ((available + gap) / Double(columns)).rounded(.down) - gap)
        let idealHeight = pictures ? ((cardWidth - 12) * 0.625).rounded() : 54
        // Preserve each picture's proportions. On a short display prefer
        // another page over a column of tiny windows.
        let minimum = (pictures ? min(114, idealHeight) : 54) + Self.caption
        if axis == .vertical {
            let capacity = (1...maximum).last { Double($0) * (minimum + gap) - gap <= height } ?? 1
            pageCount = (windowCount - 1) / capacity + 1
            rows = (windowCount - 1) / pageCount + 1
        } else {
            pageCount = horizontalPages
            rows = 1
        }
        pictureHeight = min(idealHeight, ((height + gap) / Double(rows)).rounded(.down) - Self.caption - gap)
        let size = BTSize(width: Double(columns) * (cardWidth + gap) - gap + 2 * Self.inset,
                          height: fixed + Double(rows) * (pictureHeight + Self.caption + gap) - gap)
        guard let frame = area.frame(size: size, at: anchor) else { return nil }
        self.frame = frame
    }

    /// Avoid a lone card on the last page. The panel and paging controls
    /// stay fixed while the page sizes differ by at most one window.
    public func indices(on page: Int) -> Range<Int> {
        guard page >= 0, page < pageCount else { return 0..<0 }
        let perPage = count / pageCount
        let extra = count % pageCount
        let start = page * perPage + min(page, extra)
        return start..<(start + perPage + (page < extra ? 1 : 0))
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
    public let toolsCenter: BTPoint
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
        guard let dock, DockPreviewArea(dock: dock, display: display)?.edge == edge else { return nil }
        let screen = display.frame
        let gap = DockPreviewArea.gap
        let horizontal = edge == .bottom
        let bounds = screen.insetBy(dx: gap, dy: gap)
        let start = horizontal ? bounds.minX : max(screen.minY, display.visibleFrame.minY) + gap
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

        // The group stays in one place when switching between list and grid.
        let offset = bar.cellLengths.isEmpty ? length / 2 : length - DesktopBarMetrics.inset - bar.toolsLength / 2
        toolsCenter = horizontal ? BTPoint(x: control.minX + offset, y: control.midY)
            : BTPoint(x: control.midX, y: control.minY + offset)
        guard control.size == button.size, control.intersection(dock) == nil,
              let area = DockPreviewArea(dock: dock, display: display, control: control),
              let frame = area.frame(size: BTSize(width: 288, height: 320), at: toolsCenter) else { return nil }
        drawer = frame
    }

    /// Use the center of the drawn button, including wrapped rows and a
    /// wider named desktop. Entering at either edge gives the same preview.
    public func desktopCenter(at index: Int) -> BTPoint? {
        guard bar.cellLengths.indices.contains(index) else { return nil }
        let row = index / bar.cellsPerLine
        let start = row * bar.cellsPerLine
        let along = DesktopBarMetrics.inset + bar.cellLengths[start..<index].reduce(0, +) + bar.cellLengths[index] / 2
        let across = DesktopBarMetrics.inset + (Double(row) + 0.5) * bar.lineThickness
        return edge == .bottom ? BTPoint(x: control.minX + along, y: control.minY + across)
            : BTPoint(x: control.minX + across, y: control.minY + along)
    }
}
