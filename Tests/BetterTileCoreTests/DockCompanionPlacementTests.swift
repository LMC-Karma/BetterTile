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

    @Test func barFollowsTheVisibleDockAndPicturesUseTheWholeCard() throws {
        // At 2x the 72 pt Dock ends 5 pt from the edge. Its AX list ends 10 pt away.
        let dock = BTRect(x: -1000, y: 618, width: 800, height: 72)
        for style in DesktopBarStyle.allCases {
            let plan = try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: display,
                                                           desktopCount: 3, style: style))
            #expect(plan.control.size.height == dock.size.height)
            #expect(plan.control.maxY == display.frame.maxY - 5)
        }
        let area = try #require(DockPreviewArea(dock: dock, display: display))
        let gallery = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center, windowCount: 3, pictures: true, style: .compact))
        #expect(gallery.frame.size.height == gallery.pictureHeight + 2 * DockWindowPreviewLayout.inset)
    }

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func matchDockTracksSizeAndCustomSizesKeepClearOfNativeControls(edge: DockCompanionPlacement.Edge) throws {
        for thickness in [32.0, 48, 72, 96, 116] {
            let bottom = edge == .bottom
            let dock = bottom ? BTRect(x: -1070, y: 690 - thickness, width: 940, height: thickness)
                : BTRect(x: edge == .left ? -1190 : -10 - thickness, y: 84, width: thickness, height: 452)
            for custom: Double? in [nil, 38, 52, 68] {
                let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display,
                    desktopCount: 6, customThickness: custom))
                #expect(plan.bar.thickness == (custom ?? thickness))
                #expect(plan.bar.cornerRadius <= min(plan.bar.length, plan.bar.thickness) / 2)
                #expect(plan.control.intersection(dock) == nil)
                #expect(plan.control.intersection(display.frame) == plan.control)
                #expect(plan.drawer.intersection(plan.control) == nil)
                if custom == nil, !plan.isInset {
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

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func thinDockKeepsControlsAndRoomForTwoDigits(edge: DockCompanionPlacement.Edge) throws {
        for thickness in [24.0, 32, 16, 23] {
            let dock = edge == .bottom
                ? BTRect(x: -740, y: display.frame.maxY - thickness, width: 280, height: thickness)
                : BTRect(x: edge == .left ? display.frame.minX : -thickness, y: 400, width: thickness, height: 220)
            let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display,
                                                          desktopCount: 10, style: .numbers))
            #expect(plan.bar.thickness == max(24, thickness))
            #expect(!plan.isCollapsed)
            #expect(plan.control.intersection(dock) == nil)
            #expect(plan.bar.style == .numbers)
            #expect(plan.bar.lineThickness >= 20)
            let center = try #require(plan.desktopCenter(at: 9))
            #expect(plan.desktopIndex(at: center) == 9)
        }
    }

    @Test func bottomUsesLogicalPointsAndKeepsBothPanelsOffDock() throws {
        let dock = BTRect(x: -1000, y: 618, width: 800, height: 72)
        var reserved = display
        reserved.visibleFrame.size.height -= 78
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: reserved))
        #expect(!plan.isCollapsed)
        #expect(plan.control == BTRect(x: -192, y: 623, width: 88, height: 72))
        #expect(plan.drawer.maxY == dock.minY - 8)
        #expect(plan.drawer.intersection(reserved.visibleFrame) == plan.drawer)
    }

    @Test(arguments: [DockCompanionPlacement.Edge.left, .right])
    func sideDockOpensInwardAndFallsBackAboveList(edge: DockCompanionPlacement.Edge) throws {
        let dock = BTRect(x: edge == .left ? -1194 : -78, y: 90, width: 72, height: 570)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display))
        #expect(!plan.isCollapsed)
        #expect(plan.control.maxY == dock.minY - 8)
        #expect(plan.control.midX == dock.midX + (edge == .left ? -3 : 3))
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
        #expect(plan.control == BTRect(x: -40, y: 660, width: 32, height: 40))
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
    @Test func aThinDockOnANarrowDisplayKeepsAllSixteenMiniatures() throws {
        let frame = BTRect(x: 0, y: 0, width: 480, height: 720)
        let screen = DisplaySnapshot(id: display.id, frame: frame, visibleFrame: frame, scaleFactor: 1)
        let dock = BTRect(x: 12, y: 686, width: 456, height: 34)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: screen,
            desktopCount: 16, style: .thumbnails))
        #expect(plan.isInset && plan.bar.style == .thumbnails && plan.bar.wraps)
        #expect(plan.bar.lineThickness >= 24 && plan.bar.cellLengths.count == 16)
        #expect(plan.control.intersection(dock) == nil && plan.control.intersection(plan.drawer) == nil)
    }

    @Test(arguments: [false, true])
    func sevenWindowsFitInOneGalleryWithAMatchingHitTargetForEveryCard(pictures: Bool) throws {
        let dock = BTRect(x: -1040, y: 628, width: 880, height: 72)
        let area = try #require(DockPreviewArea(dock: dock, display: display))
        let plan = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center,
                                                       windowCount: 7, pictures: pictures))
        #expect(plan.columns == 4 && plan.rows == 2)
        #expect(plan.pageCount == 1 && plan.footer == 0)
        #expect(plan.indices(on: 0) == 0..<7)
        #expect(plan.frame.intersection(area.bounds) == plan.frame)
        #expect(plan.frame.intersection(dock) == nil)
    }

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
                #expect(result.desktopCenter(at: i) == (i < count ? point(center, cross) : nil))
            }
            #expect(result.desktopIndex(at: point(12, 1)) == nil)
            #expect(result.desktopIndex(at: point(bar.length - 18, 12)) == nil)
        }
        let fallback = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: screen, desktopCount: 9))
        #expect(fallback.bar.style == .numbers && fallback.bar.cellLengths.count == 9)
    }

    @Test func miniaturesKeepTheirStyleAndNeverShowAPartialSet() throws {
        let dock = BTRect(x: -1070, y: 650, width: 810, height: 44)
        func plan(_ count: Int) throws -> DockCompanionPlacement {
            try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: display,
                                                desktopCount: count, style: .thumbnails))
        }
        #expect(try plan(2).bar.style == .thumbnails)
        #expect(try plan(4).bar.style == .thumbnails)
        #expect(try plan(5).bar.style == .thumbnails)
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

extension DockCompanionPlacementTests {
    @Test func drawerOpensAtTheToolsOnAWideBar() throws {
        let dock = BTRect(x: -1110, y: 630, width: 310, height: 64)
        let position = try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: display,
                                                          desktopCount: 6, style: .numbers, namedIndex: 2))
        #expect(position.drawer.midX == position.control.maxX - DesktopBarMetrics.inset - position.bar.toolsLength / 2)
    }
}

extension DockCompanionPlacementTests {
    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func galleryFitsWholeCardsAndStaysClearOfTheDockAndButton(edge: DockCompanionPlacement.Edge) throws {
        let dock = edge == .bottom ? BTRect(x: -1040, y: 628, width: 880, height: 72)
            : BTRect(x: edge == .left ? -1200 : -72, y: 100, width: 72, height: 390)
        let placement = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display))
        let area = try #require(DockPreviewArea(dock: dock, display: display, control: placement.control))
        #expect(area.edge == edge)
        for pictures in [true, false] {
            for count in [1, 2, 3, 4, 5, 33] {
                for anchor in [dock.origin, dock.center, .init(x: dock.maxX, y: dock.maxY)] {
                    let layout = try #require(DockWindowPreviewLayout(in: area, anchor: anchor,
                                                                      windowCount: count, pictures: pictures))
                    let frame = layout.frame
                    #expect(frame.intersection(area.bounds) == frame)
                    #expect(frame.intersection(placement.control) == nil)
                    #expect(frame.intersection(dock) == nil)
                    #expect(layout.columns == min(6, count))
                    #expect(layout.cardWidth >= 164)
                    #expect(layout.pictureHeight >= (pictures ? 100 : 48))
                    switch edge {
                    case .bottom:
                        #expect(frame.maxY == dock.minY - 8)
                        #expect(frame.minX <= anchor.x && anchor.x <= frame.maxX)
                    case .left: #expect(frame.minX == dock.maxX + 8)
                    case .right: #expect(frame.maxX == dock.minX - 8)
                    }
                }
            }
        }
    }

    @Test(arguments: DockWindowPreviewLayout.Axis.allCases)
    func labeledPreviewsKeepPictureSizeAndReserveRoomForEveryFooter(_ axis: DockWindowPreviewLayout.Axis) throws {
        let dock = BTRect(x: -900, y: 628, width: 600, height: 72)
        let area = try #require(DockPreviewArea(dock: dock, display: display))
        for scale in [0.84, 1, 1.24] {
            let compact = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center, windowCount: 2,
                pictures: true, axis: axis, scale: scale, style: .compact))
            let regular = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center, windowCount: 2,
                pictures: true, axis: axis, scale: scale, style: .regular))
            #expect(regular.pictureHeight == compact.pictureHeight)
            #expect(regular.cardWidth == compact.cardWidth)
            #expect(regular.labelHeight >= 32)
            #expect(compact.labelHeight == 0)
            #expect(regular.frame.size.height == compact.frame.size.height + Double(regular.rows) * regular.labelHeight)
            #expect(regular.frame.maxY == compact.frame.maxY)
            for count in [3, 5, 9, 30] {
                let plan = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center, windowCount: count,
                    pictures: true, axis: axis, scale: scale, style: .regular))
                #expect(plan.frame.intersection(area.bounds) == plan.frame)
                #expect(plan.frame.size.height == 16 + plan.footer + Double(plan.rows) * (plan.cardHeight + 6) - 6)
                #expect((0..<plan.pageCount).flatMap { plan.indices(on: $0) } == Array(0..<count))
            }
        }
    }

    @Test func fullDockStillHasRoomForPreviewsAndMagnifiedIcons() throws {
        let dock = BTRect(x: -1190, y: 648, width: 1180, height: 52)
        let icon = BTRect(x: -808, y: 606, width: 94, height: 94)
        #expect(DockCompanionPlacement(dock: dock, edge: .bottom, display: display) == nil)
        let area = try #require(DockPreviewArea(dock: dock, display: display, tile: icon))
        let layout = try #require(DockWindowPreviewLayout(in: area, anchor: icon.center, windowCount: 2, pictures: true))
        #expect(layout.frame.midX == icon.midX)
        #expect(layout.frame.maxY == icon.minY - 8)
        #expect(layout.columns == 2)
    }

    @Test func narrowDisplaysReduceThePageSizeAndKeepTheMenuBarClear() throws {
        let frame = BTRect(x: 200, y: -900, width: 490, height: 900)
        let screen = DisplaySnapshot(id: display.id, frame: frame, visibleFrame: frame.insetBy(dx: 0, dy: 32))
        let dock = BTRect(x: 200, y: -865, width: 60, height: 800)
        let area = try #require(DockPreviewArea(dock: dock, display: screen))
        let layout = try #require(DockWindowPreviewLayout(in: area, anchor: dock.origin, windowCount: 45, pictures: true))
        #expect(layout.columns == 2)
        #expect(layout.frame.minY == screen.visibleFrame.minY + 8)
        #expect(layout.frame.maxX <= screen.visibleFrame.maxX - 8)
        #expect(DockWindowPreviewLayout(in: area, anchor: dock.origin, windowCount: 0, pictures: true) == nil)
        #expect(area.frame(size: .init(width: 600, height: 180), at: dock.center) == nil)
        #expect(area.frame(size: .init(width: 200, height: 180), at: .init(x: .nan, y: 0)) == nil)
    }
}

extension DockCompanionPlacementTests {
    @Test(arguments: DockWindowPreviewLayout.Axis.allCases)
    func previewPagesKeepEveryWindowInOrderAndFitWithoutShrinking(axis: DockWindowPreviewLayout.Axis) throws {
        let dock = BTRect(x: -880, y: 630, width: 460, height: 64)
        let area = try #require(DockPreviewArea(dock: dock, display: display))
        for pictures in [true, false] {
            for count in 1...128 {
                let plan = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center, windowCount: count,
                                                                pictures: pictures, axis: axis))
                let pages = (0..<plan.pageCount).map { plan.indices(on: $0) }
                #expect(pages.flatMap { $0 } == Array(0..<count))
                #expect(pages.allSatisfy { !$0.isEmpty && $0.count <= plan.pageSize && $0.count >= plan.pageSize - 1 })
                #expect(plan.frame.intersection(area.bounds) == plan.frame)
                #expect(plan.pictureHeight >= (pictures ? 100 : 48))
                if axis == .vertical { #expect(plan.columns == 1) }
                else { #expect((1...2).contains(plan.rows)) }
                #expect(plan.indices(on: -1).isEmpty && plan.indices(on: plan.pageCount).isEmpty)
            }
        }
    }

    @Test func verticalToolsAnchorTheShortDrawer() throws {
        let dock = BTRect(x: -1194, y: 5, width: 64, height: 222)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: .left, display: display,
                                                       desktopCount: 4, style: .thumbnails))
        let short = plan.fittedDrawer(in: plan.drawer, contentHeight: 84, anchorY: plan.toolsCenter.y)
        #expect(short.midY == plan.toolsCenter.y)
        #expect(short.minY > plan.control.midY)
    }
}

extension DockCompanionPlacementTests {
    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func sixDesktopsFitTheRemaining120PointsBesideATallDock(edge: DockCompanionPlacement.Edge) throws {
        let horizontal = edge == .bottom
        let frame = BTRect(x: 0, y: 0, width: horizontal ? 1210 : 834, height: horizontal ? 834 : 1210)
        let screen = DisplaySnapshot(id: display.id, frame: frame, visibleFrame: frame, scaleFactor: 2)
        let dock = horizontal ? BTRect(x: 136, y: 752, width: 938, height: 72)
            : BTRect(x: edge == .left ? 10 : 752, y: 136, width: 72, height: 938)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: screen,
                                                       desktopCount: 6, style: .numbers))
        try #require(plan.bar.style == .numbers && plan.bar.wraps)
        #expect(plan.bar.toolsLength >= 24 && plan.bar.length <= 120)
        #expect(plan.bar.lineThickness >= 24 && plan.bar.cellLengths.allSatisfy { $0 >= 24 })
        for i in 0..<6 {
            let point = try #require(plan.desktopCenter(at: i))
            #expect(plan.desktopIndex(at: point) == i)
        }
        #expect(plan.control.intersection(dock) == nil)
        #expect(plan.desktopIndex(at: plan.toolsCenter) == nil)
    }
}

extension DockCompanionPlacementTests {
    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func aCrowdedDockKeepsEveryRequestedDesktopReachable(edge: DockCompanionPlacement.Edge) throws {
        for width in [16.0, 44, 72] {
            let dock = edge == .bottom
                ? BTRect(x: -1184, y: 700 - width, width: 1168, height: width)
                : BTRect(x: edge == .left ? -1200 : -width, y: -58, width: width, height: 738)
            for count in [3, 6, 16] {
                for style in [DesktopBarStyle.numbers, .thumbnails] {
                    let plan = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display,
                        desktopCount: count, style: style))
                    #expect(plan.bar.style == style && plan.bar.cellLengths.count == count)
                    #expect(plan.isInset)
                    #expect(plan.control.intersection(display.visibleFrame) == plan.control)
                    #expect(plan.control.intersection(dock) == nil)
                    #expect(plan.drawer.intersection(plan.control) == nil)
                    #expect(plan.drawer.intersection(dock) == nil)
                    #expect(plan.desktopIndex(at: plan.toolsCenter) == nil)
                    for index in 0..<count {
                        let point = try #require(plan.desktopCenter(at: index))
                        #expect(plan.desktopIndex(at: point) == index)
                    }
                }
            }
        }
    }
}
