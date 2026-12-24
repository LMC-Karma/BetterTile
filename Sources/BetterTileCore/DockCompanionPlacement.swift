// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// The part of a single display where a Dock panel can open. A full Dock
/// can still show app previews even if neither end has room for Desktop Bar.
public struct DockPreviewArea: Equatable, Sendable {
    public let edge: DockCompanionPlacement.Edge
    public let bounds: BTRect
    private let control: BTRect?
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
        // beyond the list. The control matters only after the panel has
        // been centered and clamped along the edge.
        self.control = control.flatMap { screen.intersection($0) }
        let obstacles = [dock, tile].compactMap { $0 }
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
        let candidate = BTRect(origin: BTPoint(x: x, y: y), size: size).clamped(to: bounds)
        let usable = usableBounds(for: candidate)
        guard usable.size.width >= size.width, usable.size.height >= size.height else { return nil }
        return candidate.clamped(to: usable)
    }

    fileprivate func usableBounds(for candidate: BTRect) -> BTRect {
        guard let control else { return bounds }
        let padded = control.insetBy(dx: -Self.gap, dy: -Self.gap)
        guard padded.intersection(candidate) != nil else { return bounds }
        var room = bounds
        switch edge {
        case .bottom:
            guard candidate.maxX > padded.minX, candidate.minX < padded.maxX else { return room }
            room.size.height = min(room.size.height, padded.minY - room.minY)
        case .left, .right:
            guard candidate.maxY > padded.minY, candidate.minY < padded.maxY else { return room }
            if edge == .left {
                let x = max(room.minX, padded.maxX)
                room.size.width = room.maxX - x
                room.origin.x = x
            } else {
                room.size.width = min(room.size.width, padded.minX - room.minX)
            }
        }
        return room
    }
}

/// One stable strip of whole cards next to the app tile. Extra windows
/// scroll inside the strip instead of shrinking. Every card has its full
/// hit target before its picture is ready, and a picture that arrives later
/// never moves a card, the header or a control.
public struct DockWindowPreviewLayout: Equatable, Sendable {
    public enum Axis: String, CaseIterable, Sendable { case horizontal, vertical }
    public enum Style: String, CaseIterable, Sendable { case compact, regular }
    public enum Move: Sendable { case previous, next, previousPage, nextPage, first, last }

    /// The distance from the app tile, the Dock list, the Desktop Bar and
    /// the visible display edge on the Dock side.
    public static let clearance = 6.0
    /// One line for the app name, the overflow position and the window menu.
    public static let headerHeight = 24.0
    /// The title and desktop line below a picture.
    public static let captionHeight = 29.0
    /// Below this scale a picture is too small to identify a window.
    public static let minimumScale = 0.6
    public static let maximumVisible = 8

    public let axis: Axis
    public let style: Style
    public let edge: DockCompanionPlacement.Edge
    /// The requested scale, lower only when a single card cannot fit.
    public let scale: Double
    public let inset: Double
    public let spacing: Double
    public let labelHeight: Double
    public let cardWidth: Double
    public let pictureHeight: Double
    public var cardHeight: Double { pictureHeight + labelHeight }
    public let count: Int
    /// The number of whole cards in the strip at one time.
    public let visibleCount: Int
    public private(set) var frame: BTRect
    /// The hovered app tile, used only for the pointer path.
    public private(set) var tile: BTRect?

    public var overflows: Bool { visibleCount < count }
    public var lastStart: Int { count - visibleCount }

    /// The strip in panel coordinates, below the header.
    public var strip: BTRect {
        BTRect(x: inset, y: inset + Self.headerHeight + spacing,
               width: frame.size.width - 2 * inset,
               height: frame.size.height - 2 * inset - Self.headerHeight - spacing)
    }

    /// - Parameters:
    ///   - scale: The preferred picture scale. Captions have a fixed height.
    ///   - tile: The hovered app tile in the same coordinates as `area`.
    public init?(in area: DockPreviewArea, anchor: BTPoint, windowCount: Int, pictures: Bool,
                 axis: Axis = .horizontal, scale: Double = 1, style: Style = .regular, tile: BTRect? = nil) {
        guard windowCount > 0, scale.isFinite, (0.75...1.5).contains(scale) else { return nil }
        let label = pictures && style == .compact ? 0 : Self.captionHeight
        // Scroll first. Shrink only if the requested card cannot fit alone.
        // A smaller strip can also clear the end of an adjacent control.
        var fitted = scale
        var visible = min(windowCount, Self.maximumVisible)
        var placed: BTRect?
        while placed == nil {
            let card = Self.card(fitted, pictures, label)
            while visible > 0 {
                if let size = Self.panel(card, count: visible, axis: axis, scale: fitted),
                   let candidate = Self.position(size: size, in: area, at: anchor) {
                    placed = candidate
                    break
                }
                visible -= 1
            }
            if placed == nil {
                guard fitted > Self.minimumScale else { return nil }
                fitted = max(Self.minimumScale, ((fitted - 0.05) * 100).rounded() / 100)
                visible = min(windowCount, Self.maximumVisible)
            }
        }
        guard let placed else { return nil }
        frame = placed
        let card = Self.card(fitted, pictures, label)
        let inset = (10 * fitted).rounded()
        let spacing = (8 * fitted).rounded()
        self.axis = axis
        self.style = style
        edge = area.edge
        self.scale = fitted
        self.inset = inset
        self.spacing = spacing
        labelHeight = label
        cardWidth = card.width
        pictureHeight = card.height - label
        count = windowCount
        visibleCount = visible
        self.tile = tile.flatMap { $0.isEmpty || !$0.minX.isFinite || !$0.minY.isFinite ? nil : $0 }
    }

    private static func position(size: BTSize, in area: DockPreviewArea, at anchor: BTPoint) -> BTRect? {
        guard let placed = area.frame(size: size, at: anchor) else { return nil }
        let shift = DockPreviewArea.gap - clearance
        switch area.edge {
        case .bottom: return placed.offsetBy(dx: 0, dy: shift)
        case .left: return placed.offsetBy(dx: -shift, dy: 0)
        case .right: return placed.offsetBy(dx: shift, dy: 0)
        }
    }

    /// Keep the current viewport, cards and window bindings during magnification.
    public func following(_ tile: BTRect, in area: DockPreviewArea) -> Self? {
        guard area.edge == edge, !tile.isEmpty,
              let moved = Self.position(size: frame.size, in: area, at: tile.center) else { return nil }
        var copy = self
        copy.frame = moved
        copy.tile = tile
        return copy
    }

    /// The tile left the screen with its Dock. Only the panel itself still
    /// holds the pointer.
    public func withoutTile() -> Self {
        var copy = self
        copy.tile = nil
        return copy
    }

    /// A refresh with fewer cards shrinks the panel. Slide it along the
    /// Dock so the pointer that holds the old panel stays inside the new one.
    public func holding(_ point: BTPoint, in area: DockPreviewArea) -> Self {
        guard !frame.contains(point) else { return self }
        let margin = min(24, frame.size.width / 2, frame.size.height / 2)
        var moved = frame
        if edge == .bottom {
            moved.origin.x = min(max(moved.minX, point.x + margin - moved.size.width), point.x - margin)
        } else {
            moved.origin.y = min(max(moved.minY, point.y + margin - moved.size.height), point.y - margin)
        }
        guard moved.contains(point), let placed = Self.position(size: moved.size, in: area, at: moved.center),
              placed.contains(point) else { return self }
        var copy = self
        copy.frame = placed
        return copy
    }

    private static func card(_ scale: Double, _ pictures: Bool, _ label: Double) -> BTSize {
        BTSize(width: (230 * scale).rounded(), height: ((pictures ? 162 : 72) * scale).rounded() + label)
    }

    private static func panel(_ card: BTSize, count: Int, axis: Axis, scale: Double) -> BTSize? {
        guard count > 0 else { return nil }
        let inset = (10 * scale).rounded()
        let spacing = (8 * scale).rounded()
        let cards = Double(count)
        let strip = axis == .horizontal
            ? BTSize(width: cards * (card.width + spacing) - spacing, height: card.height)
            : BTSize(width: card.width, height: cards * (card.height + spacing) - spacing)
        return BTSize(width: strip.width + 2 * inset, height: strip.height + headerHeight + spacing + 2 * inset)
    }

    /// Keep whole cards in view, including at the end of the strip.
    public func start(_ proposed: Int) -> Int { min(max(0, proposed), lastStart) }

    public func visibleRange(from start: Int) -> Range<Int> {
        let first = self.start(start)
        return first..<(first + visibleCount)
    }

    /// Scroll only as far as needed to show `index` completely.
    public func start(revealing index: Int, from start: Int) -> Int {
        let first = self.start(start)
        guard (0..<count).contains(index) else { return first }
        if index < first { return index }
        if index >= first + visibleCount { return index - visibleCount + 1 }
        return first
    }

    /// Advance by one strip. The last step stops at the final full strip.
    public func start(paging forward: Bool, from start: Int) -> Int {
        self.start(self.start(start) + (forward ? visibleCount : -visibleCount))
    }

    public func canScroll(forward: Bool, from start: Int) -> Bool {
        forward ? self.start(start) < lastStart : self.start(start) > 0
    }

    /// Scrolling the strip can move a previous selection out of view.
    /// Never commit that card or use it as the next arrow key's origin.
    public func visibleSelection(_ index: Int?, from start: Int) -> Int? {
        guard let index, visibleRange(from: start).contains(index) else { return nil }
        return index
    }

    /// Keyboard selection stops at both ends. Without a selection, the
    /// first card in view is chosen.
    public func select(_ move: Move, from index: Int?, start: Int) -> Int {
        guard let index = visibleSelection(index, from: start) else {
            switch move {
            case .first: return 0
            case .last: return count - 1
            default: return self.start(start)
            }
        }
        let target = switch move {
        case .previous: index - 1
        case .next: index + 1
        case .previousPage: index - visibleCount
        case .nextPage: index + visibleCount
        case .first: 0
        case .last: count - 1
        }
        return min(max(0, target), count - 1)
    }

    /// A card in panel coordinates while the strip starts at `start`.
    public func cardFrame(at index: Int, from start: Int) -> BTRect? {
        let range = visibleRange(from: start)
        guard range.contains(index) else { return nil }
        let offset = Double(index - range.lowerBound)
        let strip = strip
        return axis == .horizontal
            ? BTRect(x: strip.minX + offset * (cardWidth + spacing), y: strip.minY, width: cardWidth, height: cardHeight)
            : BTRect(x: strip.minX, y: strip.minY + offset * (cardHeight + spacing), width: cardWidth, height: cardHeight)
    }

    /// The panel and the gap between it and the tile. A straight move from
    /// any point on the tile toward any card stays inside this region.
    public func keepsPointer(at point: BTPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        if frame.contains(point) { return true }
        guard let tile else { return false }
        // Interpolate between the facing edges of the panel and the tile.
        func between(_ value: Double, _ panel: Double, _ icon: Double) -> Double? {
            guard icon != panel else { return nil }
            let progress = (value - panel) / (icon - panel)
            return (0...1).contains(progress) ? progress : nil
        }
        switch edge {
        case .bottom:
            guard let t = between(point.y, frame.maxY, tile.minY) else { return false }
            return point.x >= frame.minX + t * (tile.minX - frame.minX) && point.x <= frame.maxX + t * (tile.maxX - frame.maxX)
        case .left:
            guard let t = between(point.x, frame.minX, tile.maxX) else { return false }
            return point.y >= frame.minY + t * (tile.minY - frame.minY) && point.y <= frame.maxY + t * (tile.maxY - frame.maxY)
        case .right:
            guard let t = between(point.x, frame.maxX, tile.minX) else { return false }
            return point.y >= frame.minY + t * (tile.minY - frame.minY) && point.y <= frame.maxY + t * (tile.maxY - frame.maxY)
        }
    }
}

/// The geometry of a Desktop Bar as it opens and closes. One progress value
/// moves the glass, its corners, the chevron and the pointer region together.
public struct DesktopBarFold: Equatable, Sendable {
    public struct Rest: Equatable, Sendable {
        public let frame: BTRect
        public let radius: Double
        /// The center of the chevron, or of the two chevrons.
        public let chevron: BTPoint
        /// How far each of two chevrons lies from that center, along the bar.
        /// Zero draws one chevron.
        public var spread = 0.0
        /// The hover and press background. When closed, it follows the capsule.
        public let highlight: BTRect
        public let highlightRadius: Double
    }

    public let open: Rest
    public let closed: Rest
    /// The current desktop number in the closed bar.
    public let number: BTRect?
    public let horizontal: Bool

    /// The shape at `progress`, from open at 0 to closed at 1. A reversed
    /// spring can pass an end slightly. The glass never leaves the panel.
    public func rest(at progress: Double) -> Rest {
        let t = min(1, max(0, progress))
        if t == 0 { return open }
        if t == 1 { return closed }
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return Rest(frame: Self.mix(open.frame, closed.frame, t), radius: mix(open.radius, closed.radius),
                    chevron: .init(x: mix(open.chevron.x, closed.chevron.x), y: mix(open.chevron.y, closed.chevron.y)),
                    spread: mix(open.spread, closed.spread),
                    highlight: Self.mix(open.highlight, closed.highlight, t),
                    highlightRadius: mix(open.highlightRadius, closed.highlightRadius))
    }

    public static func mix(_ a: BTRect, _ b: BTRect, _ t: Double) -> BTRect {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return BTRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY),
                      width: mix(a.size.width, b.size.width), height: mix(a.size.height, b.size.height))
    }

    /// The two chevrons of a bar that folds around its center. The open pair
    /// keeps its distance from the end of the glass that holds it. The closed
    /// pair keeps its distance from both ends. Nil for a bar with one chevron.
    public func pairs(at progress: Double)
        -> (open: (first: BTPoint, second: BTPoint), closed: (first: BTPoint, second: BTPoint))? {
        guard open.spread > 0, closed.spread > 0 else { return nil }
        let now = rest(at: progress).frame, x = now.midX
        let start = open.chevron.y < open.frame.midY
        let slot = start ? now.minY + open.chevron.y - open.frame.minY : now.maxY - (open.frame.maxY - open.chevron.y)
        let inset = closed.frame.size.height / 2 - closed.spread
        return ((.init(x: x, y: slot - open.spread), .init(x: x, y: slot + open.spread)),
                (.init(x: x, y: now.minY + inset), .init(x: x, y: now.maxY - inset)))
    }

    /// Keep a piece of the open bar at the same relative place in the glass.
    /// The far pieces leave first and arrive last. All of them are gone at
    /// half way, before the number reaches its place. `spacing` is the share
    /// of the original distance between two pieces.
    public func piece(at center: BTPoint, progress: Double)
        -> (offset: BTPoint, presence: Double, spacing: Double) {
        let now = rest(at: progress).frame
        func place(_ value: Double, _ from: (min: Double, size: Double), _ to: (min: Double, size: Double)) -> Double {
            to.min + (value - from.min) / from.size * to.size
        }
        let x = place(center.x, (open.frame.minX, open.frame.size.width), (now.minX, now.size.width))
        let y = place(center.y, (open.frame.minY, open.frame.size.height), (now.minY, now.size.height))
        // Rows and columns stay in line. Only the length of the bar closes up.
        let across = horizontal ? now.midY - open.frame.midY : now.midX - open.frame.midX
        let offset = horizontal ? BTPoint(x: x - center.x, y: across) : BTPoint(x: across, y: y - center.y)
        let anchor = closed.frame.center
        func distance(_ point: BTPoint) -> Double { horizontal ? abs(point.x - anchor.x) : abs(point.y - anchor.y) }
        let reach = max(1, distance(open.frame.origin), distance(.init(x: open.frame.maxX, y: open.frame.maxY)))
        let delay = 0.16 * (1 - min(1, distance(center) / reach))
        let t = min(1, max(0, (progress - delay) / 0.34))
        let spacing = horizontal ? now.size.width / open.frame.size.width : now.size.height / open.frame.size.height
        return (offset, 1 - t * t * (3 - 2 * t), spacing)
    }
}

/// Two separate hit regions in top-left points. Never use their bounding box
/// as a panel, since that box can contain part of the native Dock.
public struct DockCompanionPlacement: Equatable, Sendable {
    public enum Edge: String, Sendable { case bottom, left, right }

    public let displayID: DisplayID
    public let bar: DesktopBarMetrics
    /// The complete expanded control, including the optional chevron.
    public let control: BTRect
    /// Desktop buttons and tools in screen coordinates. Its length is `bar.length`.
    public let barContent: BTRect
    /// The button at the end nearest the Dock, also visible when folded.
    public let chevronFrame: BTRect?
    public enum Anchor: Equatable, Sendable { case beforeDock, afterDock, screenEdge, handle }
    public let anchor: Anchor
    public var besideDock: Bool { anchor == .beforeDock || anchor == .afterDock }
    public let drawer: BTRect
    private let drawerArea: BTRect
    public let toolsCenter: BTPoint
    public let isCollapsed: Bool
    public let edge: Edge

    /// The glass, panel clip and pointer route all use this same rectangle.
    public func foldedControl(showsNumber: Bool) -> BTRect? {
        fold(showsNumber: showsNumber)?.closed.frame
    }

    /// Both resting shapes of a bar with a chevron, in screen coordinates.
    ///
    /// Beside the Dock, the bar folds along the Dock toward the end that faces
    /// it. The chevron turns in place there and the number stops next to it.
    /// A bar on a screen edge folds around its own center into a narrow tab
    /// against that edge. It opens both ways, so it has a chevron at each end
    /// of the tab with the number between them.
    public func fold(showsNumber: Bool) -> DesktopBarFold? {
        guard let slot = chevronFrame else { return nil }
        let horizontal = edge == .bottom
        let rail = anchor == .screenEdge
        let first = horizontal ? slot.minX == control.minX : slot.minY == control.minY
        let length = horizontal ? control.size.width : control.size.height
        let across = min(rail ? 34 : 42, bar.thickness)
        let along = min(showsNumber ? (rail ? 56 : 60) : (rail ? 44 : 36), length)

        // Work from the end that holds the chevron, then place on the screen.
        func rect(from start: Double, _ size: Double, across top: Double, _ depth: Double) -> BTRect {
            let start = first ? start : length - start - size
            return horizontal ? BTRect(x: control.minX + start, y: control.minY + top, width: size, height: depth)
                : BTRect(x: control.minX + top, y: control.minY + start, width: depth, height: size)
        }
        func square(_ center: Double, _ side: Double, across middle: Double) -> BTRect {
            rect(from: center - side / 2, side, across: middle - side / 2, side)
        }
        let middle = bar.thickness / 2
        let button = max(12, min(26, bar.lineThickness - 2, bar.toolsLength - 4))
        let opened = square(Self.chevronInset, button, across: middle)
        let open = DesktopBarFold.Rest(frame: control, radius: bar.cornerRadius, chevron: opened.center,
                                       spread: rail ? min(4.5, button * 0.18) : 0, highlight: opened, highlightRadius: button / 2)

        // The tab touches the same inset from the screen edge as the rail.
        let start = rail ? ((length - along) / 2).rounded(.down) : 0
        let top = !rail ? middle - across / 2 : edge == .left ? 0 : bar.thickness - across
        let frame = rect(from: start, along, across: top, across)
        let inset = rail || across < 36 ? 3.0 : 4
        let highlight = frame.insetBy(dx: inset, dy: inset)
        let badge = max(12, min(rail ? 22 : 24, across - 8))
        let chevron = !showsNumber || rail ? along / 2 : Self.chevronInset
        let closed = DesktopBarFold.Rest(
            frame: frame, radius: min(across, along) / 2,
            chevron: square(start + min(chevron, along / 2), 0, across: top + across / 2).origin,
            spread: !rail ? 0 : showsNumber ? max(4, along / 2 - 9.5) : 5, highlight: highlight, highlightRadius: min(highlight.size.width, highlight.size.height) / 2)
        let number = !showsNumber ? nil
            : square(start + (rail ? along / 2 : along - 21), badge, across: top + across / 2)
        return DesktopBarFold(open: open, closed: closed, number: number, horizontal: horizontal)
    }

    /// Centers the chevron the same distance from the Dock end, open or closed.
    private static let chevronInset = 18.0

    /// A desktop preview must clear the entire bar, including a second
    /// row above the top of a thin Dock, on either side of the screen.
    public func desktopPreview(at point: BTPoint, size: BTSize) -> BTRect? {
        guard size.width > 0, size.height > 0, point.x.isFinite, point.y.isFinite else { return nil }
        let gap = DockPreviewArea.gap
        var area = drawerArea
        switch edge {
        case .bottom: area.size.height = min(area.size.height, control.minY - gap - area.minY)
        case .left:
            let x = max(area.minX, control.maxX + gap)
            area.size.width = area.maxX - x
            area.origin.x = x
        case .right: area.size.width = min(area.size.width, control.minX - gap - area.minX)
        }
        guard area.size.width >= size.width, area.size.height >= size.height else { return nil }
        let x = edge == .bottom ? (point.x - size.width / 2).rounded() : edge == .left ? area.minX : area.maxX - size.width
        let y = edge == .bottom ? area.maxY - size.height : (point.y - size.height / 2).rounded()
        return BTRect(origin: .init(x: x, y: y), size: size).clamped(to: area)
    }

    /// Leave room above an explicit drawer for the detached search field.
    /// A side Dock may put the tool buttons against the menu bar.
    public func drawerBounds(reserving height: Double) -> BTRect {
        guard height.isFinite, height > 0, height < drawerArea.size.height else { return drawer }
        var room = drawerArea
        room.origin.y += height
        room.size.height -= height
        var frame = drawer
        frame.size.height = min(frame.size.height, room.size.height)
        return frame.clamped(to: room)
    }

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

    public func desktopIndex(at point: BTPoint, in viewport: DesktopBarViewport? = nil) -> Int? {
        let view = viewport ?? DesktopBarViewport(bar)
        guard view.metrics == bar else { return nil }
        guard barContent.contains(point) else { return nil }
        let x = point.x - barContent.minX
        let y = point.y - barContent.minY
        return edge == .bottom ? view.index(at: x, across: y) : view.index(at: y, across: x)
    }

    /// Requires the currently shown Dock list, never a cached strip thickness.
    /// - Parameter preferred: The end of the Dock to use when both show as many desktops.
    ///   Before the Dock is left of it, or above a Dock at the side.
    public init?(dock: BTRect?, edge: Edge, display: DisplaySnapshot, desktopCount: Int = 0,
                 style: DesktopBarStyle = .numbers, namedIndex: Int? = nil, customThickness: Double? = nil,
                 tile: BTRect? = nil, showsChevron: Bool = false, preferred: Anchor = .afterDock, previous: Anchor? = nil,
                 overflow: DesktopBarOverflow = .pages) {
        guard let dock, let work = DockPreviewArea(dock: dock, display: display, tile: tile),
              work.edge == edge else { return nil }
        let screen = display.frame
        let gap = DockPreviewArea.gap
        let horizontal = edge == .bottom
        let bounds = screen.insetBy(dx: gap, dy: gap)
        let start = horizontal ? bounds.minX : max(screen.minY, display.visibleFrame.minY) + gap
        let end = horizontal ? bounds.maxX : bounds.maxY
        // A magnified end tile may extend past the Dock list. Allow space
        // for that tile along the edge without changing the bar thickness.
        let occupied = tile ?? dock
        let before = (horizontal ? min(dock.minX, occupied.minX) : min(dock.minY, occupied.minY)) - gap
        let after = (horizontal ? max(dock.maxX, occupied.maxX) : max(dock.maxY, occupied.maxY)) + gap
        let requested = customThickness ?? (horizontal ? dock.size.height : dock.size.width)
        guard requested.isFinite, requested >= 16 else { return nil }
        let thickness = style == .compact || desktopCount <= 0 ? requested : max(24, requested)
        func fit(_ side: Anchor, space: Double) -> (side: Anchor, bar: DesktopBarMetrics, chevron: Double)? {
            let chevron = showsChevron ? 28.0 : 0
            guard space >= 32 + chevron else { return nil }
            func measure(_ fold: Double) -> DesktopBarMetrics {
                DesktopBarMetrics(space: space - fold, thickness: thickness, count: desktopCount,
                                  requested: style, namedIndex: horizontal ? namedIndex : nil, overflow: overflow)
            }
            let measured = measure(chevron)
            // A 27-point fold target can preserve a full last column.
            if showsChevron, style != .compact, measured.style != style || measured.overflows {
                let tight = measure(27)
                if tight.style == style, !tight.overflows { return (side, tight, 27) }
            }
            return (side, measured, chevron)
        }

        let candidates = [fit(.afterDock, space: end - after), fit(.beforeDock, space: before - start)].compactMap { $0 }
        func rank(_ metrics: DesktopBarMetrics) -> Int {
            if metrics.isCollapsed { return 0 }
            if metrics.style == .compact { return 1 }
            return metrics.overflows ? 2 : 3
        }
        let choice = candidates.max { first, second in
            let a = first.bar, b = second.bar
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            if a.overflows, a.cellLengths.count != b.cellLengths.count {
                return a.cellLengths.count < b.cellLengths.count
            }
            if previous == first.side || previous == second.side { return previous == second.side }
            return second.side == preferred
        }
        guard let choice else {
            // No icon-free end can hold the tools. Keep a small list/grid
            // handle on a side of this display, outside the Dock's lane.
            self.init(rail: edge == .right ? .left : .right, display: display, room: work.bounds,
                      desktopCount: 0, style: .compact, thickness: 38, showsChevron: false, handle: true)
            return
        }
        let bar = choice.bar
        let length = bar.length
        let size = bar.thickness
        let totalLength = length + choice.chevron
        // Let a tall Dock breathe when the gap fits. Never lose a desktop
        // or move to the opposite end to make room for an extra two points.
        let spare = choice.side == .afterDock ? end - after - totalLength : before - start - totalLength
        let breathingRoom = min(max(0, spare), max(0, min(2, (requested / 9).rounded() - gap)))
        let position = choice.side == .afterDock ? after + breathingRoom : before - totalLength - breathingRoom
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
            ? BTRect(x: position, y: origin, width: totalLength, height: size)
            : BTRect(x: origin, y: position, width: size, height: totalLength)
        let control = button.clamped(to: screen)
        let pieces = Self.parts(control: control, edge: edge, fold: choice.chevron, first: choice.side == .afterDock)
        let centerOfTools = Self.centerOfTools(in: pieces.body, edge: edge, bar: bar)
        guard control.size == button.size, control.intersection(dock) == nil, tile?.intersection(control) == nil,
              let area = DockPreviewArea(dock: dock, display: display, control: control, tile: tile),
              let frame = area.frame(size: BTSize(width: 288, height: 320), at: centerOfTools) else { return nil }
        self.init(display: display.id, edge: edge, anchor: choice.side, bar: bar, control: control, pieces: pieces,
                  tools: centerOfTools, drawer: frame, area: area.usableBounds(for: frame))
    }

    /// A side bar uses the chosen display even when the Dock is on a peer.
    /// The visible frame normally excludes a permanent Dock. A revealed
    /// auto-hidden Dock can take additional space on any of the three edges.
    public init?(side: Edge, display: DisplaySnapshot, dock: BTRect? = nil, tile: BTRect? = nil,
                 desktopCount: Int, style: DesktopBarStyle = .numbers, thickness: Double = 52,
                 showsChevron: Bool = true, overflow: DesktopBarOverflow = .pages) {
        guard side != .bottom, thickness.isFinite, thickness >= 24,
              let visible = display.frame.intersection(display.visibleFrame) else { return nil }
        let room: BTRect
        if let dock, dock.intersection(display.frame) != nil {
            guard let area = DockPreviewArea(dock: dock, display: display, tile: tile) else { return nil }
            room = area.bounds
        } else {
            room = visible.insetBy(dx: DockPreviewArea.gap, dy: DockPreviewArea.gap)
        }
        self.init(rail: side, display: display, room: room, desktopCount: desktopCount, style: style,
                  thickness: thickness, showsChevron: showsChevron, handle: false, overflow: overflow)
    }

    private init?(rail: Edge, display: DisplaySnapshot, room: BTRect, desktopCount: Int,
                  style: DesktopBarStyle, thickness: Double, showsChevron: Bool, handle: Bool,
                  overflow: DesktopBarOverflow = .pages) {
        let gap = DockPreviewArea.gap
        let fold = showsChevron ? 28.0 : 0
        let space = handle ? 38 : room.size.height - fold
        guard space >= 32 else { return nil }
        let bar = DesktopBarMetrics(space: space, thickness: thickness, count: desktopCount,
                                    requested: style, namedIndex: nil, overflow: overflow)
        let length = bar.length + fold
        let left = rail == .left
        let x = left ? room.minX : room.maxX - bar.thickness
        let y = ((handle ? display.visibleFrame.midY : room.midY) - length / 2).rounded(.down)
        var control = BTRect(x: x, y: y, width: bar.thickness, height: length).clamped(to: room)
        guard control.size == BTSize(width: bar.thickness, height: length) else { return nil }
        var area = room
        if room.size.width >= 288 + bar.thickness + gap {
            area.size.width -= bar.thickness + gap
            if left { area.origin.x += bar.thickness + gap }
        } else if handle {
            control.origin.y = room.maxY - length
            area.size.height -= length + gap
        } else { return nil }
        guard area.size.width >= 288, area.size.height >= 320 else { return nil }
        let pieces = Self.parts(control: control, edge: rail, fold: fold, first: false)
        let tools = Self.centerOfTools(in: pieces.body, edge: rail, bar: bar)
        let drawer = BTRect(x: left ? area.minX : area.maxX - 288, y: tools.y - 160,
                            width: 288, height: 320).clamped(to: area)
        self.init(display: display.id, edge: rail, anchor: handle ? .handle : .screenEdge,
                  bar: bar, control: control, pieces: pieces, tools: tools, drawer: drawer, area: area)
    }

    private typealias Parts = (body: BTRect, fold: BTRect?)

    private static func parts(control: BTRect, edge: Edge, fold: Double, first: Bool) -> Parts {
        guard fold > 0 else { return (control, nil) }
        let horizontal = edge == .bottom
        let length = (horizontal ? control.size.width : control.size.height) - fold
        func part(_ start: Double, _ size: Double) -> BTRect {
            horizontal ? BTRect(x: control.minX + start, y: control.minY, width: size, height: control.size.height)
                : BTRect(x: control.minX, y: control.minY + start, width: control.size.width, height: size)
        }
        return (part(first ? fold : 0, length), part(first ? 0 : length, fold))
    }

    private static func centerOfTools(in body: BTRect, edge: Edge, bar: DesktopBarMetrics) -> BTPoint {
        let offset = bar.cellLengths.isEmpty ? bar.length / 2 : bar.length - DesktopBarMetrics.inset - bar.toolsLength / 2
        return edge == .bottom ? BTPoint(x: body.minX + offset, y: body.midY)
            : BTPoint(x: body.midX, y: body.minY + offset)
    }

    private init(display: DisplayID, edge: Edge, anchor: Anchor, bar: DesktopBarMetrics, control: BTRect,
                 pieces: Parts, tools: BTPoint, drawer: BTRect, area: BTRect) {
        displayID = display
        self.edge = edge
        self.anchor = anchor
        self.bar = bar
        self.control = control
        barContent = pieces.body
        chevronFrame = pieces.fold
        toolsCenter = tools
        isCollapsed = bar.isCollapsed
        drawerArea = area
        self.drawer = drawer
    }

    public func desktopCenter(at index: Int, in viewport: DesktopBarViewport? = nil) -> BTPoint? {
        let view = viewport ?? DesktopBarViewport(bar)
        guard view.metrics == bar, let cell = view.cells.first(where: { $0.id == index && $0.complete }) else { return nil }
        let along = DesktopBarMetrics.inset + cell.along + cell.length / 2
        let across = bar.crossInset + cell.across + bar.lineThickness / 2
        return edge == .bottom ? BTPoint(x: barContent.minX + along, y: barContent.minY + across)
            : BTPoint(x: barContent.minX + across, y: barContent.minY + along)
    }
}
