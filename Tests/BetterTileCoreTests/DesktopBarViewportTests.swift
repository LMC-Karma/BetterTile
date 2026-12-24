// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing

struct DesktopBarViewportTests {
    private let screen = DisplaySnapshot(id: .init(rawValue: "book"),
        frame: BTRect(x: -1210, y: 0, width: 1210, height: 834),
        visibleFrame: BTRect(x: -1210, y: 28, width: 1210, height: 806), scaleFactor: 2)

    @Test(arguments: [34.0, 57, 58, 72], [1, 4, 7, 18])
    func thinDocksKeepTheBarBesideTheIcons(height: Double, count: Int) throws {
        let dock = BTRect(x: -1010, y: 834 - height, width: 810, height: height)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: screen,
            desktopCount: count, style: .thumbnails, showsChevron: true))
        #expect(plan.control.maxX < dock.minX || plan.control.minX > dock.maxX)
        #expect(plan.control.intersection(screen.frame) == plan.control)
        #expect(plan.bar.style == .thumbnails)
        #expect(plan.bar.wraps == (count > 2))
        #expect(plan.bar.lineThickness >= 24)
        #expect(!plan.bar.cellLengths.isEmpty)
        #expect(plan.control.intersection(plan.drawer) == nil)
    }
}

extension DesktopBarViewportTests {
    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right], DesktopBarOverflow.allCases)
    func everyPageOrScrollPositionHitsOnlyVisibleDesktops(edge: DockCompanionPlacement.Edge,
                                                          mode: DesktopBarOverflow) throws {
        let horizontal = edge == .bottom
        let frame = BTRect(x: -1210, y: -900, width: horizontal ? 1210 : 834, height: horizontal ? 834 : 1210)
        let display = DisplaySnapshot(id: screen.id, frame: frame, visibleFrame: frame, scaleFactor: 1)
        let dock = horizontal ? BTRect(x: -990, y: -123, width: 770, height: 57)
            : BTRect(x: edge == .left ? frame.minX : frame.maxX - 57, y: -680, width: 57, height: 770)
        for count in [17, 18] {
            let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display,
                                                          desktopCount: count, showsChevron: true, overflow: mode))
            let bar = plan.bar
            let capacity = mode == .pages ? 6 : 8
            try #require(bar.overflows && bar.wraps && bar.cellLengths.count == capacity)
            #expect(bar.navigationLength >= 24 && bar.lineThickness >= 24)
            var view = DesktopBarViewport(bar)
            #expect(!view.canGoBack && view.canGoForward)
            #expect(view.cells.map(\.id) == Array(0..<capacity))
            var visited = Set<Int>()
            for _ in 0...view.last {
                for cell in view.cells {
                    let center = try #require(plan.desktopCenter(at: cell.id, in: view))
                    #expect(plan.desktopIndex(at: center, in: view) == cell.id)
                    #expect(plan.barContent.contains(center))
                    #expect(cell.complete)
                    visited.insert(cell.id)
                }
                #expect(plan.desktopIndex(at: plan.toolsCenter, in: view) == nil)
                view.step(forward: true)
            }
            #expect(visited == Set(0..<count))
            #expect(!view.canGoForward && view.canGoBack)
            #expect(view.cells.map(\.id) == Array((mode == .pages ? 12 : 10)..<count))
            #expect(plan.desktopCenter(at: 0, in: view) == nil)
            view.reveal(2)
            #expect(view.cells.map(\.id).contains(2))
            view.reveal(count - 1)
            #expect(!view.canGoForward && view.cells.last?.id == count - 1)
            for _ in 0...view.last { view.step(forward: false) }
            #expect(view.position == 0)
            let active = DesktopBarViewport(bar, current: count - 1)
            #expect(active.cells.last?.id == count - 1)
        }
    }

    @Test func remembersTheCurrentEndUntilItNeedsOverflow() throws {
        let centered = BTRect(x: -940, y: 777, width: 670, height: 57)
        let first = try #require(DockCompanionPlacement(dock: centered, edge: .bottom, display: screen,
                                                       desktopCount: 7, previous: .beforeDock))
        #expect(first.anchor == .beforeDock)
        let unequal = centered.offsetBy(dx: -147, dy: 0)
        let other = try #require(DockCompanionPlacement(dock: unequal, edge: .bottom, display: screen,
                                                       desktopCount: 7, previous: first.anchor))
        #expect(other.anchor == .afterDock && !other.bar.wraps && !other.bar.overflows)
        #expect(other.control.minX == unequal.maxX + 8)
    }

    @Test(arguments: [DockCompanionPlacement.Edge.left, .right], [1.0, 2])
    func railsRespectTheMenuBarAndAnyRevealedDock(side: DockCompanionPlacement.Edge, scale: Double) throws {
        let frame = BTRect(x: -1210, y: -670, width: 1210, height: 530)
        let visible = BTRect(x: -1210, y: -636, width: 1210, height: 496)
        let display = DisplaySnapshot(id: screen.id, frame: frame, visibleFrame: visible, scaleFactor: scale)
        for dock in [nil, BTRect(x: -1210, y: -218, width: 1210, height: 78),
                     BTRect(x: -1210, y: -540, width: 64, height: 370),
                     BTRect(x: -64, y: -540, width: 64, height: 370)] {
            for count in [1, 4, 7, 18] {
                for mode in DesktopBarOverflow.allCases {
                    let rail = try #require(DockCompanionPlacement(side: side, display: display, dock: dock,
                                                                  desktopCount: count, style: .thumbnails, overflow: mode))
                    let handle = try #require(rail.foldedControl(showsNumber: true))
                    #expect(abs(handle.midY - rail.control.midY) <= 0.5)
                    #expect(side == .left ? handle.minX == rail.control.minX : handle.maxX == rail.control.maxX)
                    #expect(handle.size == BTSize(width: 34, height: 56))
                    #expect(handle.intersection(rail.control) == handle && dock?.intersection(handle) == nil)
                    #expect(rail.anchor == .screenEdge && rail.displayID == display.id && rail.edge == side)
                    #expect(rail.control.intersection(visible) == rail.control)
                    #expect(rail.drawer.intersection(visible) == rail.drawer)
                    #expect(rail.control.intersection(rail.drawer) == nil)
                    #expect(dock?.intersection(rail.control) == nil && dock?.intersection(rail.drawer) == nil)
                    #expect(side == .left ? rail.drawer.minX > rail.control.maxX : rail.drawer.maxX < rail.control.minX)
                    #expect(rail.control.minX >= frame.minX + 8 && rail.control.maxX <= frame.maxX - 8)
                    let view = DesktopBarViewport(rail.bar, current: count - 1)
                    let point = try #require(rail.desktopCenter(at: count - 1, in: view))
                    #expect(rail.desktopIndex(at: point, in: view) == count - 1)
                }
            }
        }
        #expect(DockCompanionPlacement(side: .bottom, display: display, desktopCount: 1) == nil)
        #expect(DockCompanionPlacement(side: side, display: display, desktopCount: 1, thickness: .nan) == nil)
    }
}

extension DesktopBarViewportTests {
    @Test func aRetreatingDockAllowsThePointerToFinishItsCrossing() {
        let dock = BTRect(x: -990, y: 777, width: 770, height: 57)
        let bar = BTRect(x: -210, y: 767, width: 193, height: 66)
        let start = ManualClock().now
        var route = DesktopBarApproach()
        func sample(_ x: Double, _ y: Double, _ time: Int, retreating: Bool = true) -> Bool {
            route.track(.init(x: x, y: y), from: dock, to: bar, on: screen.frame,
                        retreating: retreating, at: start + .milliseconds(time))
        }
        #expect(!sample(-250, 801, 0, retreating: false))
        #expect(sample(-220, 790, 30))
        #expect(sample(-215, 780, 160))
        #expect(sample(-150, 778, 290))
        #expect(sample(-50, 778, 1300))
        #expect(!sample(-200, 674, 1410))
        #expect(!sample(-250, 801, 1450, retreating: false))
        #expect(sample(-218, 785, 1510))
        #expect(!sample(-218, 785, 1800))
        #expect(!sample(-190, 843, 1810))
    }

}
