// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Reveal, hide and pauses of the Desktop Bar on a simulated Dock.
@MainActor @Suite(.appTestApplication) struct DesktopBarPresenceTests {
    typealias Edge = DockCompanionPlacement.Edge

    /// Audit A, finding 1. A pause refuses actions and removes nothing.
    @Test(arguments: [SimulatedDock.Bar.rail, .besideDock],
          ["none", "title bar press", "quick switcher tap", "desktop change", "secure input"])
    func stayVisibleBarStays(_ bar: SimulatedDock.Bar, _ cause: String) async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: bar)
        defer { dock.close() }
        dock.runtime.switching.stayVisible = true
        await dock.run(700)
        let control = try #require(dock.control)
        let host = try #require(control.contentView), frame = control.frame
        let drag = dock.fixture.model.dragSnapForTesting
        switch cause {
        case "secure input": dock.secureInput = true
        case "title bar press":
            drag.primaryButtonIsPressed = { true }
            drag.beginExposedWindowDrag(with: dock.fixture.system.windows[0])
            try #require(!dock.fixture.model.workspaceAvailable)
        case "quick switcher tap": dock.runtime.beginPicker(held: true)
        case "desktop change": dock.fixture.model.beginActiveSpaceStabilization()
        default: break
        }
        #expect(control.contentView === host, "Removed at once")
        #expect(dock.runtime.barHasActions == (cause == "none"), "A paused bar must refuse clicks")
        await dock.run(400)
        #expect(control.contentView === host && control.frame == frame, "Removed by the next check")
        #expect(control.alphaValue == 1)
        drag.cancel()
        dock.secureInput = false
        dock.runtime.selectTrigger(.off, interactive: false)
        await dock.settleDesktops()
        await dock.run(400)
        #expect(control.contentView === host && control.frame == frame && !control.ignoresMouseEvents)
        #expect(dock.draw == nil && dock.runtime.barHasActions, "Nothing moved")
    }

    /// The edge bar's own time to leave must not outlive the bar.
    @Test func aBarThatMovesBesideTheDockStopsWaitingToLeave() async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .rail), runtime = dock.runtime
        defer { dock.close() }
        dock.pointer = BTPoint(x: 1, y: 400)
        await dock.run(700)
        dock.pointer = try #require(runtime.placement?.desktopCenter(at: 1, in: nil))
        await dock.run(500)
        try #require(runtime.drawerFrame != nil)
        runtime.setBarPlacement(.dock)
        dock.pointer = BTPoint(x: 700, y: 300)
        await dock.run(1500)
        var reads = 0
        let read = runtime.readDock
        runtime.readDock = { reads += 1; return await read($0) }
        await dock.run(3000)
        #expect(reads < 10)
    }

    /// A swipe or a macOS shortcut lights the new desktop before the windows
    /// on it have settled.
    @Test func aDesktopChangeByMacOSLightsItsNumberWhileItSettles() async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .rail), system = dock.fixture.system
        defer { dock.close() }
        dock.runtime.switching.stayVisible = true
        await dock.run(700)
        try #require(dock.runtime.bar?.items.first?.current == true)
        system.desktopObservation?.currentSpaceByDisplay[system.mainDisplay.id] = .init(rawValue: 2)
        dock.fixture.model.beginActiveSpaceStabilization()
        await dock.run(80)
        try #require(dock.fixture.model.isStabilizingSpace)
        #expect(dock.runtime.bar?.items.filter(\.current).map(\.number) == [2] && !dock.runtime.barHasActions)
        await dock.settleDesktops()
        await dock.run(400)
        #expect(dock.runtime.bar?.navigation.current == .init(rawValue: 2) && dock.runtime.barHasActions)
    }

    @Test(arguments: ["permission", "display", "full screen", "stopped"])
    func aRealEndRemovesTheBar(_ cause: String) async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .rail)
        defer { dock.close() }
        dock.runtime.switching.stayVisible = true
        await dock.run(700)
        let control = try #require(dock.control)
        switch cause {
        case "permission": dock.fixture.model.hasAccessibilityPermission = false
        case "display": dock.fixture.system.availableDisplays = []
        case "full screen": dock.fixture.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 1)]
        default: dock.runtime.stop()
        }
        await dock.run(3_400, every: 40)
        #expect(control.contentView == nil)
    }

    @Test(arguments: [Edge.bottom, .left, .right])
    func theBarRidesWithTheDockAndTurnsAroundWithIt(edge: Edge) async throws {
        let dock = try SimulatedDock(edge: edge, bar: .besideDock)
        defer { dock.close() }
        await dock.run(200)
        let control = try #require(dock.control)
        let resting = control.frame, host = control.contentView
        #expect(dock.draw == nil)
        await dock.slide(to: 1, stopAt: 0.6)
        let turned = dock.runtime.barSlide.hidden
        #expect(abs(turned - dock.hidden) < 0.08 && control.ignoresMouseEvents)
        dock.hidden -= 0.05
        await dock.run(16)
        #expect(abs(dock.runtime.barSlide.hidden - turned) < 0.12)
        await dock.slide(to: 0)
        await dock.run(300)
        #expect(control.frame == resting && control.contentView === host && !control.ignoresMouseEvents && dock.draw == nil)
        // Fully hidden: parked, out of the way and ready for the next reveal.
        await dock.slide(to: 1)
        await dock.run(500)
        #expect(!control.isVisible && control.ignoresMouseEvents && dock.draw == nil)
        await dock.slide(to: 0)
        await dock.run(300)
        #expect(try #require(dock.control).frame == resting && dock.draw == nil)
    }

    @Test func reducedMotionFadesAtTheRestingPlace() async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .rail)
        defer { dock.close() }
        dock.reducesMotion = true
        dock.pointer = BTPoint(x: 1, y: 400)
        await dock.run(48)
        let control = try #require(dock.control)
        let frame = control.frame
        #expect(control.alphaValue > 0 && control.alphaValue < 1 && control.ignoresMouseEvents)
        await dock.run(200)
        #expect(control.frame == frame && control.alphaValue == 1 && !control.ignoresMouseEvents && dock.draw == nil)
    }

    @Test func aLeavingPreviewTakesNoClicksAndReleasesItsPicturesLast() throws {
        var shown: [NSPanel] = []
        let panels = WorkspacePanels(present: { shown.append($0); return true }, switcherArea: { _ in nil }, observeClicks: { _ in {} })
        panels.animatesExit = { _ in true }
        let frame = OffscreenTestWindows.frame(NSRect(x: 0, y: 0, width: 300, height: 200))
        panels.showDrawer(frame: frame, content: AnyView(Color.red))
        let panel = try #require(shown.last as? WorkspacePanel)
        var released = false
        panels.hideDrawer(animated: true) { released = true }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        #expect(panels.isRetiring && !released && panel.contentView != nil)
        #expect(panel.ignoresMouseEvents && !panel.containsSurface(at: center))
        panel.updatePointer(at: center)
        #expect(panel.ignoresMouseEvents)
        // A real dismissal does not wait for the animation.
        panels.hideDock()
        #expect(!panels.isRetiring && released && panel.contentView == nil)
    }
}
