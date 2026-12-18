// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing

struct DockCompanionPlacementTests {
    private let display = DisplaySnapshot(
        id: DisplayID(rawValue: "secondary"),
        frame: BTRect(x: -1200, y: -100, width: 1200, height: 800),
        visibleFrame: BTRect(x: -1200, y: -70, width: 1200, height: 770),
        scaleFactor: 2
    )

    @Test func bottomUsesLogicalPointsAndKeepsBothPanelsOffDock() throws {
        let dock = BTRect(x: -1000, y: 618, width: 800, height: 72)
        var reserved = display
        reserved.visibleFrame.size.height -= 78
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: reserved))
        #expect(!plan.isCollapsed)
        #expect(plan.control == BTRect(x: -192, y: 638, width: 88, height: 32))
        #expect(plan.drawer.maxY == dock.minY - 8)
        #expect(plan.drawer.intersection(reserved.visibleFrame) == plan.drawer)
    }

    @Test(arguments: [DockCompanionPlacement.Edge.left, .right])
    func sideDockOpensInwardAndFallsBackAboveList(edge: DockCompanionPlacement.Edge) throws {
        let dock = BTRect(x: edge == .left ? -1194 : -78, y: 90, width: 72, height: 570)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display))
        #expect(!plan.isCollapsed)
        #expect(plan.control.maxY == dock.minY - 8)
        #expect(plan.control.midX == dock.midX)
        #expect(plan.drawer.intersection(display.visibleFrame) == plan.drawer)
        if edge == .left {
            #expect(plan.drawer.minX == dock.maxX + 8)
        } else {
            #expect(plan.drawer.maxX == dock.minX - 8)
        }
    }

    @Test func collapsesAtTheLastUsablePointThenHides() throws {
        var dock = BTRect(x: -1180, y: 660, width: 1132, height: 40)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: display))
        #expect(plan.isCollapsed)
        #expect(plan.control == BTRect(x: -40, y: 660, width: 32, height: 32))
        dock.size.width += 1
        #expect(DockCompanionPlacement(dock: dock, edge: .bottom, display: display) == nil)
    }

    @Test func hidesWhenDrawerWouldCoverDockEvenThoughButtonFits() {
        var short = display
        short.frame.size.height = 400
        short.visibleFrame.size.height = 370
        let dock = BTRect(x: -1000, y: 218, width: 800, height: 72)
        #expect(DockCompanionPlacement(dock: dock, edge: .bottom, display: short) == nil)
    }

    @Test func hidesWithoutVisibleMatchingObservation() {
        for dock: BTRect? in [
            nil, BTRect(x: -800, y: 700, width: 400, height: 60),
            BTRect(x: -800, y: 670, width: 400, height: 60),
            BTRect(x: -800, y: 640, width: 0, height: 60),
            BTRect(x: -800, y: 640, width: .nan, height: 60),
            BTRect(x: -800, y: 0, width: 400, height: 60),
            BTRect(x: 400, y: 640, width: 400, height: 60),
        ] {
            #expect(DockCompanionPlacement(dock: dock, edge: .bottom, display: display) == nil)
        }
    }
}

extension DockCompanionPlacementTests {
    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func shortDrawerStaysAnchoredAndLongContentScrolls(edge: DockCompanionPlacement.Edge) throws {
        let dock = edge == .bottom ? BTRect(x: -1000, y: 618, width: 800, height: 72)
            : BTRect(x: edge == .left ? -1194 : -78, y: 90, width: 72, height: 570)
        let position = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display))
        let bounds = position.drawer
        let short = position.fittedDrawer(in: bounds, contentHeight: 180)
        #expect(short.size.height == 180)
        #expect(short.intersection(bounds) == short)
        #expect(short.intersection(dock) == nil)
        #expect(short.minX == bounds.minX)
        if edge == .bottom { #expect(short.maxY == bounds.maxY) }
        else {
            #expect(short.midY == bounds.midY)
            let end = position.fittedDrawer(in: bounds, contentHeight: 74, anchorY: bounds.maxY)
            #expect(end.maxY == bounds.maxY)
            let start = position.fittedDrawer(in: bounds, contentHeight: 74, anchorY: bounds.minY)
            #expect(start.minY == bounds.minY)
        }
        #expect(position.fittedDrawer(in: bounds, contentHeight: 700) == bounds)
    }
}

extension DockCompanionPlacementTests {
    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func desktopButtonsFitTheirDockWithoutChangingItsHitRegion(edge: DockCompanionPlacement.Edge) throws {
        let dock = edge == .bottom ? BTRect(x: -880, y: 630, width: 460, height: 64)
            : BTRect(x: edge == .left ? -1194 : -70, y: 5, width: 64, height: 222)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display,
                                                       desktopCount: 4, style: .thumbnails))
        #expect(plan.displayID == display.id)
        #expect(plan.bar.style == .thumbnails)
        #expect(plan.bar.cellLengths.count == 4)
        #expect(plan.control.intersection(dock) == nil)
        #expect(plan.drawer.intersection(plan.control) == nil)
        let start = plan.control.origin
        for index in 0..<4 {
            let center = 5.0 + (Double(index) + 0.5) * 54
            let point = edge == .bottom ? BTPoint(x: start.x + center, y: plan.control.midY)
                : BTPoint(x: plan.control.midX, y: start.y + center)
            #expect(plan.desktopIndex(at: point) == index)
        }
        #expect(plan.desktopIndex(at: dock.center) == nil)
        #expect(plan.desktopIndex(at: start) == nil)
        #expect(plan.bar.index(at: plan.bar.length - 28) == nil)
    }

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right], [5, 6])
    func twoLinesKeepDesktopButtonsOnSmallScreens(edge: DockCompanionPlacement.Edge, count: Int) throws {
        let bottom = edge == .bottom
        let frame = BTRect(x: -1210, y: 0, width: bottom ? 1210 : 834, height: bottom ? 834 : 1210)
        let screen = DisplaySnapshot(id: display.id, frame: frame, visibleFrame: frame)
        let dock = bottom ? BTRect(x: -1046, y: 762, width: 882, height: 72)
            : BTRect(x: edge == .left ? -1210 : -448, y: 164, width: 72, height: 882)
        for style in [DesktopBarStyle.numbers, .thumbnails] {
            let result = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: screen,
                                                            desktopCount: count, style: style, namedIndex: 1))
            let bar = result.bar
            #expect(bar.wraps && bar.style == style && !bar.showsName)
            #expect(bar.length <= 148 && bar.cellsPerLine == 3 && bar.lineThickness >= 24)
            #expect(result.control.intersection(dock) == nil)
            #expect(result.control.intersection(result.drawer) == nil)
            func point(_ offset: Double, _ cross: Double) -> BTPoint {
                .init(x: result.control.minX + (bottom ? offset : cross),
                      y: result.control.minY + (bottom ? cross : offset))
            }
            let cell = try #require(bar.cellLengths.first)
            for i in 0..<6 {
                let center = DesktopBarMetrics.inset + (Double(i % 3) + 0.5) * cell
                let cross = DesktopBarMetrics.inset + (Double(i / 3) + 0.5) * bar.lineThickness
                #expect(result.desktopIndex(at: point(center, cross)) == (i < count ? i : nil))
            }
            #expect(result.desktopIndex(at: point(12, 1)) == nil)
            #expect(result.desktopIndex(at: point(bar.length - 18, 12)) == nil)
        }
        let fallback = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: screen, desktopCount: 9))
        #expect(fallback.bar.style == .compact && !fallback.bar.wraps)
    }

    @Test func numbersFitBeforeCompactAndNeverShowAPartialSet() throws {
        let dock = BTRect(x: -1070, y: 650, width: 810, height: 44)
        func plan(_ count: Int) throws -> DockCompanionPlacement {
            try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: display,
                                                desktopCount: count, style: .thumbnails))
        }
        #expect(try plan(2).bar.style == .thumbnails)
        #expect(try plan(4).bar.style == .numbers)
        #expect(try plan(5).bar.style == .compact)
        #expect(try plan(17).bar.cellLengths.isEmpty)
        #expect(try plan(-1).bar.cellLengths.isEmpty)
        let roomy = try #require(DockCompanionPlacement(
            dock: .init(x: -880, y: 630, width: 460, height: 64),
            edge: .bottom, display: display, desktopCount: 4, style: .numbers, namedIndex: 2))
        #expect(roomy.bar.showsName)
        #expect(roomy.bar.index(at: 146) == 2)
        #expect(roomy.bar.index(at: 181) == 3)
        #expect(roomy.bar.index(at: 215) == nil)
    }
}
