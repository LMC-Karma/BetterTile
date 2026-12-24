// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing

@Suite struct DesktopBarFoldTests {
    private typealias Edge = DockCompanionPlacement.Edge
    private let screen = BTRect(x: -1440, y: 0, width: 1440, height: 900)
    private var display: DisplaySnapshot {
        DisplaySnapshot(id: .init(rawValue: "fold"), frame: screen, visibleFrame: screen, scaleFactor: 2)
    }

    private func besideDock(_ edge: Edge, before: Bool, thickness: Double, count: Int) throws -> DockCompanionPlacement {
        let dock: BTRect = switch edge {
        case .bottom: BTRect(x: before ? -1020 : -1400, y: 820, width: 980, height: 72)
        case .left: BTRect(x: -1432, y: before ? 420 : 40, width: 72, height: 440)
        case .right: BTRect(x: -80, y: before ? 420 : 40, width: 72, height: 440)
        }
        return try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display, desktopCount: count,
                                                   customThickness: thickness, showsChevron: true))
    }

    private func holds(_ outer: BTRect, _ inner: BTRect) -> Bool {
        inner.minX >= outer.minX - 0.001 && inner.maxX <= outer.maxX + 0.001
            && inner.minY >= outer.minY - 0.001 && inner.maxY <= outer.maxY + 0.001
    }

    private func checkClosedHighlight(_ fold: DesktopBarFold) throws {
        let frame = fold.closed.frame, light = fold.closed.highlight
        let inset = light.minX - frame.minX
        #expect((3...4).contains(inset))
        #expect(light == frame.insetBy(dx: inset, dy: inset))
        #expect(fold.closed.radius == min(frame.size.width, frame.size.height) / 2)
        #expect(fold.closed.highlightRadius == fold.closed.radius - inset)
        #expect(light.contains(fold.closed.chevron))
        if let number = fold.number { #expect(holds(light, number)) }
    }

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right], [false, true])
    func aBarBesideTheDockFoldsToTheDockAndItsChevronStaysUnderThePointer(edge: DockCompanionPlacement.Edge, before: Bool) throws {
        for thickness in [24.0, 38, 52, 72, 96] {
            for count in [0, 4, 9] {
                let plan = try besideDock(edge, before: before, thickness: thickness, count: count)
                try #require(plan.besideDock && plan.anchor == (before ? .beforeDock : .afterDock))
                let fold = try #require(plan.fold(showsNumber: true))
                let whole = fold.open.frame, closed = fold.closed.frame
                #expect(whole == plan.control && plan.foldedControl(showsNumber: true) == closed)
                #expect(holds(whole, closed))
                // The end that faces the Dock stays. The other end moves.
                if edge == .bottom {
                    #expect(before ? closed.maxX == whole.maxX : closed.minX == whole.minX)
                    #expect(closed.midY == whole.midY && closed.size.width == 60)
                } else {
                    #expect(before ? closed.maxY == whole.maxY : closed.minY == whole.minY)
                    #expect(closed.midX == whole.midX && closed.size.height == 60)
                }
                #expect(fold.closed.chevron == fold.open.chevron)
                #expect(fold.closed.spread == 0 && fold.open.spread == 0 && fold.pairs(at: 0.5) == nil)
                #expect(fold.open.highlight.contains(fold.closed.chevron) && closed.contains(fold.open.chevron))
                #expect(plan.desktopIndex(at: fold.open.chevron) == nil)
                try checkClosedHighlight(fold)
                // The number stops on the far side, so it never crosses the chevron.
                let number = try #require(fold.number)
                let away = before ? -1.0 : 1
                #expect(away * (edge == .bottom ? number.midX - fold.closed.chevron.x : number.midY - fold.closed.chevron.y)
                    >= number.size.width / 2 + 4)
            }
        }
    }

    @Test func everyShapeOnTheWayStaysInsideTheLastOneAndHoldsItsContent() throws {
        let plans = try [besideDock(.bottom, before: false, thickness: 72, count: 9), besideDock(.left, before: true, thickness: 52, count: 4),
                         #require(DockCompanionPlacement(side: .right, display: display, desktopCount: 6))]
        for plan in plans {
            let fold = try #require(plan.fold(showsNumber: true))
            #expect(fold.rest(at: 0) == fold.open && fold.rest(at: 1) == fold.closed)
            // A reversed spring may pass an end. The panel cannot show more.
            #expect(fold.rest(at: -0.05) == fold.open && fold.rest(at: 1.05) == fold.closed)
            var last = fold.open
            for step in 1...50 {
                let t = Double(step) / 50
                let now = fold.rest(at: t)
                #expect(holds(last.frame, now.frame) && holds(now.frame, fold.closed.frame))
                #expect(now.radius <= min(now.frame.size.width, now.frame.size.height) / 2 + 0.001)
                #expect(holds(now.frame, now.highlight) && now.highlight.contains(now.chevron))
                for index in 0..<plan.bar.cellLengths.count {
                    let center = try #require(plan.desktopCenter(at: index))
                    let piece = fold.piece(at: center, progress: t)
                    let moved = BTPoint(x: center.x + piece.offset.x, y: center.y + piece.offset.y)
                    if piece.presence > 0 { #expect(now.frame.contains(moved)) }
                    if t >= 0.5 { #expect(piece.presence == 0) }
                }
                last = now
            }
            let home = fold.piece(at: plan.toolsCenter, progress: 0)
            #expect(home.offset == BTPoint(x: 0, y: 0) && home.presence == 1)
        }
    }

}
