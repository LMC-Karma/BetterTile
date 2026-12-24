// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

public enum DesktopBarStyle: String, CaseIterable, Sendable {
    case numbers, thumbnails, compact
}

public enum DesktopBarOverflow: String, CaseIterable, Sendable {
    case pages, scroll
}

/// All lengths run along the bar. The same metrics lay out a row or a
/// column. Only complete cells fit at rest. Tools never scroll.
public struct DesktopBarMetrics: Equatable, Sendable {
    public let style: DesktopBarStyle
    public let overflow: DesktopBarOverflow
    public let thickness: Double
    public let length: Double
    public var cornerRadius: Double { min(length / 2, (thickness * 0.32).rounded()) }
    public let count: Int
    public let cellLengths: [Double]
    public let showsName: Bool
    public let wraps: Bool
    public var overflows: Bool { count > cellLengths.count }
    public var toolsLength: Double {
        wraps ? length - 2 * Self.inset - Self.separator - navigationLength - stripLength : Self.tools
    }
    public var navigationLength: Double { overflows ? Self.stackedTools : 0 }
    public let isCollapsed: Bool
    public static let inset = 5.0
    public static let separator = 9.0
    public static let tools = 72.0
    private static let stackedTools = 28.0

    init(space: Double, thickness: Double, count: Int, requested: DesktopBarStyle, namedIndex: Int?,
         overflow: DesktopBarOverflow = .pages) {
        self.overflow = overflow
        let padding = 2 * Self.inset + Self.separator
        // Match the observation's defensive upper bound, independently of
        // the much smaller limit on creating new Mission Control desktops.
        if requested != .compact, (1...256).contains(count) {
            let preferred = requested == .thumbnails ? 54.0 : min(44, max(34, (thickness * 0.53).rounded()))
            let minimum = requested == .thumbnails ? 28.0 : 24.0
            let singleRoom = space - padding - Self.tools
            let single = min(preferred, (singleRoom / Double(count)).rounded(.down))
            if single >= minimum {
                let spare = singleRoom - Double(count) * single
                var slots = Array(repeating: single, count: count)
                if requested == .numbers, let namedIndex, slots.indices.contains(namedIndex), spare >= 74 {
                    slots[namedIndex] += 74
                    showsName = true
                } else {
                    showsName = false
                }
                style = requested
                self.count = count
                self.thickness = max(24, thickness)
                length = padding + Self.tools + slots.reduce(0, +)
                cellLengths = slots
                wraps = false
                isCollapsed = false
                return
            }

            let columns = (count + 1) / 2
            let room = space - padding - Self.stackedTools
            let needsNavigation = room < Double(columns) * minimum
            let available = room - (needsNavigation ? Self.stackedTools : 0)
            if available >= minimum {
                let capacity = Int(min(Double(columns), (available / minimum).rounded(.down)))
                // Keep the minimum page count, but reserve only enough columns
                // for the fullest page. The arrows then stay put on every page.
                let pages = (columns + capacity - 1) / capacity
                let visible = overflow == .pages ? (columns + pages - 1) / pages : capacity
                // Use the spare height of a two-row Dock for breathing room
                // around the tools, keeping every complete column reachable.
                let pitch = requested == .numbers ? max(28, min(36, (thickness / 3).rounded())) : preferred
                let width = min(pitch, (available / Double(capacity)).rounded(.down))
                let spare = width == pitch ? available - Double(visible) * width : 0
                let target = min(38, max(Self.stackedTools, (thickness * 0.44).rounded()))
                let tools = min(target, Self.stackedTools + spare.rounded(.down))
                style = requested
                self.count = count
                self.thickness = max(58, thickness)
                length = padding + tools + (needsNavigation ? Self.stackedTools : 0) + Double(visible) * width
                cellLengths = Array(repeating: width, count: min(count, visible * 2))
                showsName = false
                wraps = true
                isCollapsed = false
                return
            }
        }
        style = .compact
        self.count = 0
        wraps = false
        self.thickness = thickness
        isCollapsed = space < 88
        length = isCollapsed ? min(space, max(32, thickness)) : 88
        cellLengths = []
        showsName = false
    }

    public var cellsPerLine: Int { wraps ? (cellLengths.count + 1) / 2 : cellLengths.count }
    public var crossInset: Double { min(Self.inset, max(0, (thickness - 20) / 2)) }
    public var lineThickness: Double { (thickness - 2 * crossInset) / (wraps ? 2 : 1) }
    public var stripLength: Double { cellLengths.prefix(cellsPerLine).reduce(0, +) }

    public func index(at offset: Double, across: Double? = nil) -> Int? {
        DesktopBarViewport(self).index(at: offset, across: across)
    }
}

/// Geometry shared by drawing, pointer routing and keyboard traversal.
/// Pages fill rows first. Scroll keeps each pair of neighbors together
/// as a column and allows a fractional displacement during a gesture.
public struct DesktopBarViewport: Equatable, Sendable {
    public let metrics: DesktopBarMetrics
    public var mode: DesktopBarOverflow { metrics.overflow }
    /// A page in Pages, a column in Scroll.
    public private(set) var position = 0.0

    public init(_ metrics: DesktopBarMetrics, current: Int = 0) {
        self.metrics = metrics
        reveal(current)
    }

    private var scrolls: Bool { metrics.overflows && mode == .scroll }
    private var capacity: Int { metrics.cellLengths.count }
    private var pitch: Double { metrics.cellLengths.first ?? 1 }
    public var last: Int {
        guard metrics.overflows else { return 0 }
        return scrolls ? (metrics.count + 1) / 2 - metrics.cellsPerLine : (metrics.count - 1) / capacity
    }
    public var canGoBack: Bool { position > 0 }
    public var canGoForward: Bool { position < Double(last) }

    // Distribute the remainder across the first pages. No two pages
    // differ by more than one desktop, even with several pages.
    private func range(of page: Int) -> Range<Int> {
        let pages = last + 1
        let size = metrics.count / pages
        let remainder = metrics.count % pages
        let first = page * size + min(page, remainder)
        return first..<(first + size + (page < remainder ? 1 : 0))
    }

    /// Keyboard traversal uses the actual row on this page.
    public var cellsPerLine: Int {
        guard metrics.overflows, !scrolls else { return metrics.cellsPerLine }
        let shown = range(of: Int(position)).count
        return shown <= metrics.cellsPerLine ? shown : (shown + 1) / 2
    }

    public mutating func reveal(_ index: Int) {
        guard metrics.overflows, (0..<metrics.count).contains(index) else { return }
        if scrolls {
            let column = Double(index / 2)
            position = min(column, max(column - Double(metrics.cellsPerLine - 1), position.rounded()))
        } else if let page = (0...last).first(where: { range(of: $0).contains(index) }) {
            position = Double(page)
        }
    }

    public mutating func step(forward: Bool) {
        let next = forward ? position.rounded(.down) + 1 : position.rounded(.up) - 1
        position = min(Double(last), max(0, next))
    }

    public mutating func scroll(by points: Double) {
        guard scrolls, points.isFinite else { return }
        position = min(Double(last), max(0, position + points / pitch))
    }

    public mutating func settle() { position.round() }

    public struct Cell: Equatable, Sendable, Identifiable {
        public let id: Int
        public let along: Double
        public let across: Double
        public let length: Double
        public let complete: Bool
    }

    public var cells: [Cell] {
        guard capacity > 0 else { return [] }
        if scrolls {
            let first = Int(position) * 2
            let extra = position == position.rounded() ? 0 : 2
            return (first..<min(metrics.count, first + capacity + extra)).map { index in
                let along = (Double(index / 2) - position) * pitch
                return Cell(id: index, along: along, across: Double(index % 2) * metrics.lineThickness,
                            length: pitch, complete: along >= 0 && along + pitch <= metrics.stripLength)
            }
        }
        let shown = range(of: Int(position))
        let columns = cellsPerLine
        let top = metrics.wraps && shown.count <= columns ? metrics.lineThickness / 2 : 0
        return shown.map { index in
            let slot = index - shown.lowerBound
            let row = slot / columns
            let rowStart = row * columns
            let width = min(columns, shown.count - rowStart)
            let inset = metrics.overflows ? (metrics.stripLength - Double(width) * pitch) / 2 : 0
            let along = inset + metrics.cellLengths[rowStart..<slot].reduce(0, +)
            return Cell(id: index, along: along, across: top + Double(row) * metrics.lineThickness,
                        length: metrics.cellLengths[slot], complete: true)
        }
    }

    public func index(at offset: Double, across: Double? = nil) -> Int? {
        guard !metrics.wraps || across != nil else { return nil }
        let along = offset - DesktopBarMetrics.inset
        let cross = (across ?? metrics.thickness / 2) - metrics.crossInset
        return cells.first {
            $0.complete && along >= $0.along && along < $0.along + $0.length
                && cross >= $0.across && cross < $0.across + metrics.lineThickness
        }?.id
    }
}
