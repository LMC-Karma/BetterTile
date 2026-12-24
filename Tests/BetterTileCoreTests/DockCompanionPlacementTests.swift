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

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func matchDockTracksSizeAndCustomSizesKeepClearOfNativeControls(edge: DockCompanionPlacement.Edge) throws {
        for thickness in [32.0, 48, 72, 96, 116] {
            let bottom = edge == .bottom
            let dock = bottom ? BTRect(x: -1070, y: 690 - thickness, width: 940, height: thickness)
                : BTRect(x: edge == .left ? -1190 : -10 - thickness, y: 84, width: thickness, height: 452)
            for custom: Double? in [nil, 38, 52, 68] {
                let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display,
                    desktopCount: 6, customThickness: custom))
                #expect(plan.bar.thickness == max(plan.bar.wraps ? 58 : 0, custom ?? thickness))
                #expect(plan.bar.cornerRadius <= min(plan.bar.length, plan.bar.thickness) / 2)
                #expect(plan.control.intersection(dock) == nil)
                #expect(plan.control.intersection(display.frame) == plan.control)
                #expect(plan.drawer.intersection(plan.control) == nil)
                if custom == nil, plan.besideDock, plan.bar.thickness == thickness {
                    switch edge {
                    case .bottom: #expect(plan.control.maxY == display.frame.maxY - 5)
                    case .left: #expect(plan.control.minX == display.frame.minX + 5)
                    case .right: #expect(plan.control.maxX == display.frame.maxX - 5)
                    }
                }
                for index in plan.bar.cellLengths.indices {
                    let center = try #require(plan.desktopCenter(at: index))
                    #expect(plan.desktopIndex(at: center) == index)
                }
            }
        }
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

}

extension DockCompanionPlacementTests {

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func theChosenEndOfTheDockIsUsedUntilOnlyTheOtherHasRoom(_ edge: DockCompanionPlacement.Edge) throws {
        let screen = DisplaySnapshot(id: display.id, frame: .init(x: 0, y: 0, width: 1500, height: 1000),
                                     visibleFrame: .init(x: 0, y: 0, width: 1500, height: 1000))
        func plan(from start: Double, to end: Double, _ preferred: DockCompanionPlacement.Anchor,
                  previous: DockCompanionPlacement.Anchor? = nil) throws -> DockCompanionPlacement {
            let dock = switch edge {
            case .bottom: BTRect(x: start, y: 930, width: end - start, height: 64)
            case .left: BTRect(x: 6, y: start, width: 64, height: end - start)
            case .right: BTRect(x: 1430, y: start, width: 64, height: end - start)
            }
            return try #require(DockCompanionPlacement(dock: dock, edge: edge, display: screen, desktopCount: 3,
                                                       preferred: preferred, previous: previous))
        }
        let length = edge == .bottom ? 1500.0 : 1000
        for end in [DockCompanionPlacement.Anchor.beforeDock, .afterDock] {
            let both = try plan(from: 350, to: length - 350, end)
            #expect(both.anchor == end)
            let isBefore = edge == .bottom ? both.control.maxX <= 350 : both.control.maxY <= 350
            #expect(isBefore == (end == .beforeDock))
        }
        #expect(try plan(from: 20, to: length - 350, .beforeDock).anchor == .afterDock)
        #expect(try plan(from: 350, to: length - 20, .afterDock).anchor == .beforeDock)
        #expect(try plan(from: 350, to: length - 350, .beforeDock, previous: .afterDock).anchor == .afterDock, "It keeps an end that fits")
    }

}

extension DockCompanionPlacementTests {
}

extension DockCompanionPlacementTests {
}

extension DockCompanionPlacementTests {
}

extension DockCompanionPlacementTests {
    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func aFullDockKeepsListAndGridReachableWithASideHandle(edge: DockCompanionPlacement.Edge) throws {
        for width in [16.0, 44, 72] {
            let dock = edge == .bottom
                ? BTRect(x: -1184, y: 700 - width, width: 1168, height: width)
                : BTRect(x: edge == .left ? -1200 : -width, y: -58, width: width, height: 738)
            for count in [3, 6, 16] {
                for style in [DesktopBarStyle.numbers, .thumbnails] {
                    let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display,
                        desktopCount: count, style: style))
                    #expect(plan.anchor == .handle && plan.isCollapsed)
                    #expect(plan.control.size.width >= 32 && plan.control.size.height >= 32)
                    #expect(plan.edge == (edge == .right ? .left : .right))
                    #expect(plan.control.intersection(display.visibleFrame) == plan.control)
                    #expect(plan.control.intersection(dock) == nil)
                    #expect(plan.drawer.intersection(plan.control) == nil)
                    #expect(plan.drawer.intersection(dock) == nil)
                    #expect(plan.desktopIndex(at: plan.toolsCenter) == nil)
                    #expect(plan.desktopCenter(at: 0) == nil)
                    #expect(plan.toolsCenter == plan.control.center)
                }
            }
        }
    }
}

extension DockCompanionPlacementTests {

}

extension DockCompanionPlacementTests {

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func previewKeepsSixPointsFromTheTileAndClearsTheDesktopBar(edge: DockCompanionPlacement.Edge) throws {
        let dock = edge == .bottom ? BTRect(x: -1040, y: 628, width: 880, height: 72)
            : BTRect(x: edge == .left ? -1200 : -72, y: 100, width: 72, height: 390)
        let placement = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display,
                                                           desktopCount: 4))
        let resting = edge == .bottom ? BTRect(x: -700, y: 628, width: 72, height: 72)
            : BTRect(x: dock.minX, y: 250, width: 72, height: 72)
        // Magnification grows the hovered tile beyond the Dock list.
        let magnified = edge == .bottom ? BTRect(x: -714, y: 590, width: 100, height: 100)
            : BTRect(x: edge == .left ? dock.minX : dock.maxX - 100, y: 236, width: 100, height: 100)
        for tile in [resting, magnified] {
            let area = try #require(DockPreviewArea(dock: dock, display: display, control: placement.control, tile: tile))
            for count in [1, 3, 12] {
                let plan = try #require(DockWindowPreviewLayout(in: area, anchor: tile.center, windowCount: count,
                                                               pictures: true, tile: tile))
                let frame = plan.frame
                #expect(frame.intersection(tile) == nil)
                #expect(frame.intersection(dock) == nil)
                #expect(frame.intersection(placement.control) == nil)
                #expect(frame.intersection(display.visibleFrame) == frame)
                switch edge {
                case .bottom:
                    #expect(frame.maxY == tile.minY - 6)
                    #expect(frame.midX == tile.midX)
                case .left:
                    #expect(frame.minX == tile.maxX + 6)
                case .right:
                    #expect(frame.maxX == tile.minX - 6)
                }
                for obstacle in [dock, placement.control] {
                    let near = obstacle.insetBy(dx: -5.9, dy: -5.9)
                    #expect(frame.intersection(near) == nil)
                }
            }
        }
    }

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func everyWindowIsReachableInOneStripOfWholeCards(edge: DockCompanionPlacement.Edge) throws {
        let dock = edge == .bottom ? BTRect(x: -1040, y: 628, width: 880, height: 72)
            : BTRect(x: edge == .left ? -1200 : -72, y: 100, width: 72, height: 390)
        let placement = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display))
        let area = try #require(DockPreviewArea(dock: dock, display: display, control: placement.control))
        let room = area.bounds.insetBy(dx: -2, dy: -2)
        for axis in DockWindowPreviewLayout.Axis.allCases {
            for pictures in [true, false] {
                for count in [1, 2, 3, 4, 5, 7, 9, 33, 128] {
                    for anchor in [dock.origin, dock.center, BTPoint(x: dock.maxX, y: dock.maxY)] {
                        let plan = try #require(DockWindowPreviewLayout(in: area, anchor: anchor, windowCount: count,
                                                                       pictures: pictures, axis: axis))
                        #expect(plan.frame.intersection(room) == plan.frame)
                        #expect(plan.frame.intersection(dock) == nil)
                        #expect(plan.frame.intersection(placement.control) == nil)
                        #expect(plan.cardWidth == 230 && plan.pictureHeight == (pictures ? 162 : 72))
                        #expect(plan.visibleCount >= 1 && plan.visibleCount <= min(count, 8))
                        #expect(plan.overflows == (plan.visibleCount < count))
                        if plan.overflows && plan.visibleCount < 8 {
                            // One more whole card would not fit.
                            let along = axis == .horizontal ? plan.cardWidth : plan.cardHeight
                            let extent = axis == .horizontal ? plan.frame.size.width : plan.frame.size.height
                            let limit = axis == .horizontal ? area.bounds.size.width : area.bounds.size.height
                            #expect(extent + along + plan.spacing > limit)
                        }
                        // Paging reaches the end, and each window can be scrolled into view.
                        var start = 0
                        var seen = Set(plan.visibleRange(from: start))
                        while plan.canScroll(forward: true, from: start) {
                            let next = plan.start(paging: true, from: start)
                            #expect(next > start)
                            start = next
                            seen.formUnion(plan.visibleRange(from: start))
                        }
                        #expect(seen == Set(0..<count) && start == plan.lastStart)
                        for index in [0, count / 2, count - 1] {
                            let shown = plan.start(revealing: index, from: start)
                            #expect(plan.visibleRange(from: shown).contains(index))
                            let card = try #require(plan.cardFrame(at: index, from: shown))
                            #expect(card.intersection(plan.strip) == card)
                        }
                    }
                }
            }
        }
    }

    @Test func keyboardSelectionStopsAtTheEndsAndScrollsTheLeastDistance() throws {
        let dock = BTRect(x: -1040, y: 628, width: 880, height: 72)
        let area = try #require(DockPreviewArea(dock: dock, display: display))
        let plan = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center, windowCount: 9, pictures: true))
        try #require(plan.visibleCount == 4 && plan.lastStart == 5)
        #expect(plan.select(.next, from: nil, start: 2) == 2)
        // Manual scrolling can move the highlighted card outside the strip.
        #expect(plan.visibleSelection(0, from: 5) == nil)
        #expect(plan.visibleSelection(8, from: 2) == nil)
        #expect(plan.visibleSelection(5, from: 5) == 5)
        #expect(plan.visibleSelection(8, from: 5) == 8)
        #expect(plan.select(.next, from: 0, start: 5) == 5)
        #expect(plan.select(.previous, from: 8, start: 2) == 2)
        #expect(plan.select(.last, from: nil, start: 2) == 8)
        #expect(plan.select(.next, from: 3, start: 0) == 4)
        #expect(plan.start(revealing: 4, from: 0) == 1)
        #expect(plan.start(revealing: 8, from: 1) == 5)
        #expect(plan.start(revealing: 0, from: 5) == 0)
        #expect(plan.start(revealing: 6, from: 5) == 5)
        #expect(plan.select(.next, from: 8, start: 5) == 8)
        #expect(plan.select(.previous, from: 0, start: 0) == 0)
        #expect(plan.select(.previousPage, from: 5, start: 5) == 1)
        #expect(plan.select(.nextPage, from: 6, start: 5) == 8)
        #expect(plan.select(.first, from: 6, start: 5) == 0)
        #expect(plan.start(paging: true, from: 0) == 4)
        #expect(plan.start(paging: true, from: 4) == 5)
        #expect(plan.start(paging: false, from: 5) == 1)
        #expect(!plan.canScroll(forward: true, from: 5) && !plan.canScroll(forward: false, from: 0))
        #expect(plan.start(-3) == 0 && plan.visibleRange(from: 99) == 5..<9)
    }

    @Test func thePointerPathFromTheTileKeepsThePreviewOpen() throws {
        let dock = BTRect(x: -1040, y: 628, width: 880, height: 72)
        let tile = BTRect(x: -700, y: 628, width: 72, height: 72)
        let area = try #require(DockPreviewArea(dock: dock, display: display, tile: tile))
        let plan = try #require(DockWindowPreviewLayout(in: area, anchor: tile.center, windowCount: 5,
                                                       pictures: true, tile: tile))
        let frame = plan.frame
        try #require(frame.maxY == 622)
        #expect(plan.keepsPointer(at: BTPoint(x: tile.midX, y: 625)))
        #expect(plan.keepsPointer(at: BTPoint(x: frame.minX + 40, y: 622.2)))
        #expect(plan.keepsPointer(at: BTPoint(x: tile.minX + 1, y: 627.8)))
        #expect(!plan.keepsPointer(at: BTPoint(x: frame.minX + 1, y: 627.8)))
        #expect(!plan.keepsPointer(at: BTPoint(x: tile.midX, y: 640)))
        #expect(!plan.keepsPointer(at: BTPoint(x: .nan, y: 625)))
        #expect(plan.keepsPointer(at: frame.center))
        let untracked = try #require(DockWindowPreviewLayout(in: area, anchor: tile.center, windowCount: 5, pictures: true))
        #expect(!untracked.keepsPointer(at: BTPoint(x: tile.midX, y: 625)))
        #expect(untracked.keepsPointer(at: frame.center))

        let side = BTRect(x: -1200, y: 100, width: 72, height: 390)
        let icon = BTRect(x: -1200, y: 250, width: 72, height: 72)
        let sideArea = try #require(DockPreviewArea(dock: side, display: display, tile: icon))
        let left = try #require(DockWindowPreviewLayout(in: sideArea, anchor: icon.center, windowCount: 2,
                                                       pictures: true, tile: icon))
        #expect(left.frame.minX == icon.maxX + 6)
        #expect(left.keepsPointer(at: BTPoint(x: icon.maxX + 3, y: icon.midY)))
        #expect(!left.keepsPointer(at: BTPoint(x: icon.maxX + 3, y: left.frame.maxY - 1)))
    }

}

extension DockCompanionPlacementTests {
}
