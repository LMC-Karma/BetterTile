// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// The bar can always fall back to its original list and grid controls.
public enum DesktopBarStyle: String, CaseIterable, Sendable {
    case numbers, thumbnails, compact
}

/// All measurements are logical points. Hover feedback stays inside each
/// fixed hit region. The drawer has its own hit region outside the Dock.
public struct DesktopBarMetrics: Equatable, Sendable {
    public let style: DesktopBarStyle
    public let thickness: Double
    public let length: Double
    public var cornerRadius: Double { min(length / 2, (thickness * 0.32).rounded()) }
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
        let size = thickness
        let padding = 2 * Self.inset + Self.separator + Self.tools
        for choice in (requested == .thumbnails ? [requested, .numbers] : [requested])
            where requested != .compact && size >= 24 && (1...16).contains(count) {
            let preferred = choice == .thumbnails ? 54.0 : 34.0
            let minimumWidth = choice == .numbers ? 24.0 : 28.0
            let cell = min(preferred, ((space - padding) / Double(count)).rounded(.down))
            let minimum = Double(count) * cell + padding
            if cell < minimumWidth {
                // A tall Dock on a small display can fit two rows of full
                // buttons. Keep every desktop and both tools within reach.
                let columns = Double((count + 1) / 2)
                let reserved = 2 * Self.inset + Self.separator + Self.stackedTools
                let width = min(preferred, ((space - reserved) / columns).rounded(.down))
                // A 58 pt bar already provides two 24 pt rows. Match that
                // hit size for numbers, but leave space to read a miniature.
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
        self.thickness = size
        isCollapsed = space < 88
        length = isCollapsed ? min(space, max(32, size)) : 88
        cellLengths = []
        showsName = false
    }

    public var cellsPerLine: Int { wraps ? (cellLengths.count + 1) / 2 : cellLengths.count }
    /// Retain a readable 20 pt row on small Docks.
    public var crossInset: Double { min(Self.inset, max(0, (thickness - 20) / 2)) }
    public var lineThickness: Double { (thickness - 2 * crossInset) / (wraps ? 2 : 1) }

    public func index(at offset: Double, across: Double? = nil) -> Int? {
        guard !wraps || across != nil else { return nil }
        let cross = (across ?? thickness / 2) - crossInset
        guard cross >= 0, cross < thickness - 2 * crossInset else { return nil }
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
    public static let inset = 8.0
    public static let spacing = 6.0
    public static let pager = 24.0
    public var footer: Double { pageCount > 1 ? Self.pager + Self.spacing : 0 }
    public enum Axis: String, CaseIterable, Sendable { case horizontal, vertical }
    public enum Style: String, CaseIterable, Sendable { case compact, regular }
    public let axis: Axis
    public let style: Style
    public let labelHeight: Double
    public var cardHeight: Double { pictureHeight + labelHeight }
    public let columns: Int
    public let rows: Int
    public var pageSize: Int { (count - 1) / pageCount + 1 }
    public let pageCount: Int
    private let count: Int
    public let cardWidth: Double
    public let pictureHeight: Double
    public let frame: BTRect

    public init?(in area: DockPreviewArea, anchor: BTPoint, windowCount: Int, pictures: Bool,
                 axis: Axis = .horizontal, scale: Double = 1, style: Style = .regular) {
        guard scale.isFinite, (0.75...1.5).contains(scale) else { return nil }
        let available = area.bounds.size.width - 2 * Self.inset
        let gap = Self.spacing
        let height = area.bounds.size.height - 2 * Self.inset
        guard windowCount > 0, available >= 144, height >= 76 else { return nil }
        self.axis = axis
        self.style = style
        // Count the label before choosing how many stacked cards fit.
        // Loading a picture must never move an action or change the page.
        let label = pictures && style == .regular ? 38.0 : 0.0
        labelHeight = label
        count = windowCount
        let maximum = min(8, windowCount)
        let minWidth = pictures ? max(144, (164 * scale).rounded()) : 164
        let capacity = (1...maximum).last { Double($0) * (minWidth + gap) - gap <= available } ?? 1
        // A second row keeps the entire app visible on common laptop
        // displays. Reserve its full height up front, including any pager.
        let twoRowFooter = windowCount > 2 * capacity ? Self.pager + gap : 0
        let twoRowHeight = 2 * ((pictures ? 114 * scale : 82) + label) + gap + twoRowFooter
        let lines = windowCount > capacity && height >= twoRowHeight ? 2 : 1
        let horizontalPages = (windowCount - 1) / (capacity * lines) + 1
        let perPage = (windowCount - 1) / horizontalPages + 1
        columns = axis == .horizontal ? (perPage - 1) / lines + 1 : 1
        let idealWidth = pictures ? ((columns == 1 ? 260.0 : 224.0) * scale).rounded() : 172.0
        cardWidth = min(idealWidth, ((available + gap) / Double(columns)).rounded(.down) - gap)
        let idealHeight = pictures ? (cardWidth * 0.58).rounded() : 82
        // Reserve a pager only when the cards cannot fit on a single page.
        let minimum = pictures ? min(114 * scale, idealHeight) : 82
        if axis == .vertical {
            let capacity = (1...maximum).last { slots in
                let footer = slots < windowCount ? Self.pager + gap : 0
                return Double(slots) * (minimum + label + gap) - gap + footer <= height
            } ?? 1
            pageCount = (windowCount - 1) / capacity + 1
            rows = (windowCount - 1) / pageCount + 1
        } else {
            pageCount = horizontalPages
            rows = lines
        }
        let controls = pageCount > 1 ? Self.pager + gap : 0
        pictureHeight = min(idealHeight, ((height - controls + gap) / Double(rows)).rounded(.down) - gap - label)
        guard pictureHeight >= 76 else { return nil }
        let size = BTSize(width: Double(columns) * (cardWidth + gap) - gap + 2 * Self.inset,
                          height: 2 * Self.inset + controls + Double(rows) * (pictureHeight + label + gap) - gap)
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
    /// A crowded Dock can use a complete strip just inside the screen edge.
    public let isInset: Bool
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
                 style: DesktopBarStyle = .numbers, namedIndex: Int? = nil, customThickness: Double? = nil) {
        self.edge = edge
        displayID = display.id
        guard let dock, let work = DockPreviewArea(dock: dock, display: display), work.edge == edge else { return nil }
        let screen = display.frame
        let gap = DockPreviewArea.gap
        let horizontal = edge == .bottom
        let bounds = screen.insetBy(dx: gap, dy: gap)
        let start = horizontal ? bounds.minX : max(screen.minY, display.visibleFrame.minY) + gap
        let end = horizontal ? bounds.maxX : bounds.maxY
        let before = (horizontal ? dock.minX : dock.minY) - gap
        let after = (horizontal ? dock.maxX : dock.maxY) + gap
        let space = max(0, before - start, end - after)

        // Prefer the trailing end, then the leading end, before collapsing.
        let requestedSize = customThickness ?? (horizontal ? dock.size.height : dock.size.width)
        guard requestedSize.isFinite, requestedSize >= 16 else { return nil }
        let strip = style != .compact && (1...16).contains(desktopCount)
        let thickness = strip ? max(24, requestedSize) : requestedSize
        let name = horizontal ? namedIndex : nil
        let adjacent = DesktopBarMetrics(space: space, thickness: thickness, count: desktopCount,
                                         requested: style, namedIndex: name)
        // Keep the requested style intact when neither end can fit all
        // desktops. Leave enough room for the drawer on the same display.
        let clearance = horizontal ? work.bounds.size.height - 320 : work.bounds.size.width - 288
        isInset = strip && adjacent.style != style && clearance >= thickness + gap
        guard isInset || space >= 32 else { return nil }
        if isInset {
            let available = horizontal ? work.bounds.size.width : work.bounds.size.height
            let single = DesktopBarMetrics(space: available, thickness: thickness, count: desktopCount,
                                           requested: style, namedIndex: name)
            // An inset bar can grow independently of a thin Dock. Keep
            // both rows legible even on a narrow portrait display.
            if single.style != style, thickness < 58, clearance >= 58 + gap {
                bar = DesktopBarMetrics(space: available, thickness: 58, count: desktopCount,
                                        requested: style, namedIndex: name)
            } else { bar = single }
        } else { bar = adjacent }
        let size = bar.thickness
        isCollapsed = bar.isCollapsed
        let length = bar.length
        let position = after + length <= end ? after : before - length
        // The Dock exposes the icon list. Its glass sits closer to the
        // display edge. Halve the observed outer gap, preserving a flush Dock.
        let center: Double
        switch edge {
        case .bottom: center = dock.midY + (screen.maxY - dock.maxY) / 2
        case .left: center = dock.midX - (dock.minX - screen.minX) / 2
        case .right: center = dock.midX + (screen.maxX - dock.maxX) / 2
        }
        let origin = center - size / 2
        let button = horizontal
            ? BTRect(x: position, y: origin, width: length, height: size)
            : BTRect(x: origin, y: position, width: size, height: length)
        if isInset {
            let anchor = BTPoint(x: work.bounds.maxX, y: work.bounds.maxY)
            guard let frame = work.frame(size: button.size, at: anchor) else { return nil }
            control = frame
        } else {
            control = button.clamped(to: screen)
        }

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
        let across = bar.crossInset + (Double(row) + 0.5) * bar.lineThickness
        return edge == .bottom ? BTPoint(x: control.minX + along, y: control.minY + across)
            : BTPoint(x: control.minX + across, y: control.minY + along)
    }
}
