// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI)
struct DesktopBarNavigationTests {
    private func placement(horizontal: Bool, count: Int = 18, mode: DesktopBarOverflow = .pages) throws -> DockCompanionPlacement {
        let frame = BTRect(x: 0, y: 0, width: horizontal ? 1210 : 834, height: horizontal ? 834 : 1210)
        let display = DisplaySnapshot(id: .init(rawValue: "sample"), frame: frame, visibleFrame: frame)
        let dock = horizontal ? BTRect(x: 220, y: 777, width: 770, height: 57)
            : BTRect(x: 777, y: 220, width: 57, height: 770)
        return try #require(DockCompanionPlacement(dock: dock, edge: horizontal ? .bottom : .right,
            display: display, desktopCount: count, showsChevron: true, overflow: mode))
    }

    @Test(arguments: DesktopBarOverflow.allCases, [false, true])
    func dragNeverTurnsIntoAClickAndOnlyCompleteCellsAreTargets(mode: DesktopBarOverflow, horizontal: Bool) throws {
        let plan = try placement(horizontal: horizontal, mode: mode)
        let navigation = DesktopBarNavigation(plan, current: 0)
        func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            horizontal ? CGPoint(x: u, y: v) : CGPoint(x: v, y: u)
        }
        navigation.down(point(10, 10))
        #expect(navigation.up(point(12, 10)) == 0)
        navigation.down(point(40, 10))
        navigation.drag(point(19, 10))
        #expect(navigation.up(point(10, 10)) == nil)
        #expect(navigation.viewport.position == 1 && navigation.selected == nil)
        navigation.down(point(23, 10))
        navigation.drag(point(31, 10))
        #expect(navigation.up(point(23, 10)) == nil)
        navigation.down(point(40, 10))
        #expect(navigation.up(point(40, 36)) == nil)
        navigation.down(point(10, 10))
        navigation.reset(current: 17)
        #expect(navigation.up(point(10, 10)) == nil)
        #expect(navigation.viewport.cells.last?.id == 17)
        navigation.reset(current: 0)
        navigation.wheel(delta: 1, precise: false)
        #expect(navigation.viewport.position == 1)
        navigation.wheel(delta: -1, precise: false)
        #expect(navigation.viewport.position == 0)
        navigation.wheel(delta: 10, precise: true, began: true)
        #expect(navigation.viewport.position == (mode == .pages ? 0 : 0.4))
        navigation.wheel(delta: 12, precise: true)
        navigation.wheel(delta: 110, precise: true)
        navigation.finishScroll()
        #expect(navigation.viewport.position == (mode == .pages ? 1 : 5))
        #expect(navigation.viewport.cells.allSatisfy { $0.complete })
    }

    @Test(arguments: DesktopBarOverflow.allCases, [false, true])
    func keyboardCanReachBothEndsAndNeverChangesTheActiveDesktop(mode: DesktopBarOverflow, horizontal: Bool) throws {
        let plan = try placement(horizontal: horizontal, mode: mode)
        let navigation = DesktopBarNavigation(plan, current: 17)
        #expect(navigation.selected == nil && navigation.viewport.cells.last?.id == 17)
        navigation.beginKeyboard()
        navigation.move(.home)
        #expect(navigation.selected == 0 && navigation.viewport.position == 0)
        navigation.move(horizontal ? .rightArrow : .downArrow)
        #expect(navigation.selected == (mode == .pages ? 1 : 2))
        navigation.move(.pageDown)
        #expect(navigation.viewport.position == 1)
        navigation.move(.end)
        #expect(navigation.selected == 17 && !navigation.viewport.canGoForward)
        navigation.endKeyboard()
        #expect(navigation.selected == nil)
        navigation.reset(current: 7)
        #expect(navigation.viewport.cells.contains { $0.id == 7 })
    }

    @Test func onlyAnInteractiveVisibleBarCanBorrowTheKeyboard() throws {
        var panel: NSPanel?
        let panels = WorkspacePanels(present: { panel = $0; return true }, switcherArea: { _ in nil },
                                     observeClicks: { _ in {} })
        defer { panels.hideAll() }
        let frame = NSRect(x: 100, y: 100, width: 220, height: 72)
        panels.showControl(frame: frame, content: AnyView(Text("Desktop Bar")))
        let shown = try #require(panel)
        #expect(!shown.canBecomeKey && !shown.canBecomeMain)
        #expect(panels.requestBarKeyboard() && shown.canBecomeKey)
        panels.endBarKeyboard()
        #expect(!shown.canBecomeKey)
        try #require(panels.requestBarKeyboard())
        panels.parkControl()
        #expect(!shown.canBecomeKey && !panels.requestBarKeyboard())
        try #require(panels.moveControl(frame: frame, contentFrame: frame, interactive: false))
        #expect(!panels.requestBarKeyboard())
        panels.hideControl()
        #expect(!panels.requestBarKeyboard() && shown.contentView == nil)
    }
}

extension DesktopBarNavigationTests {

    @Test(arguments: [DockCompanionPlacement.Edge.left, .right])
    func anIndependentRailSurvivesDockWithdrawalAndFollowsOnlyTheChosenDisplay(
        edge: DockCompanionPlacement.Edge
    ) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var presentations: [NSPanel] = []
        let panels = WorkspacePanels(present: { presentations.append($0); return true }, switcherArea: { _ in nil },
                                     observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
        defer { runtime.stop() }
        runtime.switching.dock = true
        runtime.switching.barPlacement = edge == .left ? .left : .right
        runtime.switching.barDisplay = .pointer
        runtime.switching.stayVisible = true
        let now = ManualClock().now
        let main = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let dock = BTRect(x: 95, y: 730, width: 810, height: 70)
        let peer = BTPoint(x: 1500, y: 400)
        let first = BTPoint(x: 500, y: 400)
        f.system.desktopObservation?.desktopOrder = [f.other.id: [.init(rawValue: 2)], f.system.mainDisplay.id: [.init(rawValue: 1)]]
        let sweeps = f.system.completeSweepCount
        runtime.sampleEdge(edge, point: peer, main: main, sample: .init(dock: dock, hoveredBundleID: nil),
                           now: now, refresh: true, changed: true)
        let panel = try #require(presentations.last)
        // It arrives with each desktop and stays off full-screen apps.
        #expect(panel.collectionBehavior == [.transient, .ignoresCycle, .canJoinAllSpaces])
        #expect(panel.frame.minX > 1000 && panel.frame.maxX < 2000)
        let original = panel.frame
        let host = try #require(panel.contentView)
        runtime.sampleEdge(edge, point: peer, main: main, sample: nil, now: now, refresh: false, changed: false)
        #expect(panel.frame == original && panel.contentView === host)
        #expect(presentations.count == 1)
        runtime.sampleEdge(edge, point: first, main: main, sample: nil, now: now, refresh: false, changed: true)
        #expect(panel.frame.minX > 0 && panel.frame.maxX < 1000)
        f.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 1)]
        runtime.sampleEdge(edge, point: first, main: main, sample: nil, now: now, refresh: true, changed: true)
        #expect(panel.contentView == nil)
        runtime.sampleEdge(edge, point: peer, main: main, sample: nil, now: now, refresh: true, changed: true)
        let restored = try #require(presentations.last)
        #expect(restored !== panel && restored.frame == original)
        f.system.availableDisplays = [f.system.mainDisplay]
        runtime.sampleEdge(edge, point: peer, main: main, sample: nil, now: now, refresh: true, changed: true)
        #expect(restored.contentView == nil)
        #expect(f.system.completeSweepCount == sweeps && f.system.applicationActivations.isEmpty)
    }

    @Test func edgeRevealLeavesAPathAcrossTheDisplaySeamAndReleasesOnExit() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var panel: NSPanel?
        let panels = WorkspacePanels(present: { panel = $0; return false }, switcherArea: { _ in nil },
                                     observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
        defer { runtime.stop() }
        runtime.switching.dock = true
        runtime.switching.barPlacement = .right
        let now = ManualClock().now
        func move(_ x: Double, _ y: Double, _ ms: Int) {
            runtime.sampleEdge(.right, point: .init(x: x, y: y), main: .init(x: 0, y: 0, width: 1000, height: 800),
                               sample: nil, now: now + .milliseconds(ms), refresh: ms == 0, changed: true)
        }
        move(900, 400, 0)
        move(999, 60, 50)
        #expect(panel == nil)
        move(999, 400, 100)
        let rail = try #require(panel)
        #expect(rail.frame.maxX <= 992)
        move(975, 410, 180)
        #expect(rail.contentView != nil)
        move(1100, 300, 210)
        #expect(rail.contentView != nil)
        move(1150, 230, 470)
        #expect(rail.contentView == nil)
    }
}

extension DesktopBarNavigationTests {

}

extension DesktopBarNavigationTests {
}
