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

    @Test func collapsesAtTheLastUsablePointThenHides() throws {
        var dock = BTRect(x: -1180, y: 660, width: 1132, height: 40)
        let plan = try #require(DockCompanionPlacement(dock: dock, edge: .bottom, display: display))
        #expect(plan.isCollapsed)
        #expect(plan.control == BTRect(x: -40, y: 660, width: 32, height: 40))
        dock.size.width += 1
        #expect(DockCompanionPlacement(dock: dock, edge: .bottom, display: display) == nil)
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

}

extension DockCompanionPlacementTests {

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

}

extension DockCompanionPlacementTests {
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
