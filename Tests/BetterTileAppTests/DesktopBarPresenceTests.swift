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

    /// A new choice moves a visible bar, although its old end still fits.
    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right])
    func theBarMovesToTheChosenEndOfTheDock(edge: DockCompanionPlacement.Edge) async throws {
        let dock = try SimulatedDock(edge: edge, bar: .besideDock), runtime = dock.runtime
        defer { dock.close() }
        await dock.run(1500)
        for (choice, end) in [(DesktopBarPlacement.dock, DockCompanionPlacement.Anchor.afterDock), (.beforeDock, .beforeDock), (.dock, .afterDock)] {
            runtime.setBarPlacement(choice)
            await dock.run(1500)
            #expect(runtime.placement?.anchor == end && runtime.barHasActions)
            #expect(dock.control?.ignoresMouseEvents == false)
        }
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

    private final class ClickProbe: NSView {
        var events: [(type: NSEvent.EventType, point: NSPoint)] = []
        override var isFlipped: Bool { true }
        override func mouseDown(with event: NSEvent) { events.append((event.type, convert(event.locationInWindow, from: nil))) }
        override func mouseUp(with event: NSEvent) { events.append((event.type, convert(event.locationInWindow, from: nil))) }
    }
    private struct Probe: NSViewRepresentable {
        let view: ClickProbe
        func makeNSView(context: Context) -> ClickProbe { view }
        func updateNSView(_ view: ClickProbe, context: Context) {}
    }

    /// A click on an arriving bar waits and then acts where the user clicked.
    @Test(arguments: ["quick", "held button", "Control-click after it", "dragged away", "turns around", "parks", "old"])
    func aClickOnAnArrivingBarActsWhenItRests(when: String) async throws {
        let panel = WorkspacePanel(keyboard: false), probe = ClickProbe()
        defer { panel.dismiss() }
        let full = OffscreenTestWindows.frame(NSRect(x: 0, y: 0, width: 52, height: 240))
        // The right half is still beyond the edge.
        let part = NSRect(x: full.minX, y: full.minY, width: 26, height: 240)
        panel.showControl(frame: part, contentFrame: full, content: AnyView(Probe(view: probe)),
                          interactive: false, holdsClicks: true, cornerRadius: 0)
        panel.contentView?.layoutSubtreeIfNeeded()
        (panel.contentView as? WorkspaceControlClipView)?.deliver = { window, event in
            let view = window.contentView?.hitTest(event.locationInWindow)
            if event.type == .leftMouseDown { view?.mouseDown(with: event) } else { view?.mouseUp(with: event) }
        }
        func send(_ type: NSEvent.EventType, age: Double = 0, up: Double = 0, flags: NSEvent.ModifierFlags = []) throws {
            // AppKit sends the release to the view that got the press.
            let clip = try #require(panel.contentView as? WorkspaceControlClipView), point = NSPoint(x: 13, y: 60 + up)
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime - age, // real-time: the panel compares the time of an event with the system uptime
                windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { #expect(clip.hitTest(point) === clip); clip.mouseDown(with: event) } else { clip.mouseUp(with: event) }
        }
        func rest() { #expect(panel.moveControl(frame: full, contentFrame: full, interactive: true)) }
        func settle() async { await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } } }
        // A busy test run must not make the click old, so its time is a minute ahead.
        try send(.leftMouseDown, age: when == "old" ? 2 : -60)
        #expect(panel.moveControl(frame: part, contentFrame: full, interactive: false, holdsClicks: true))
        switch when {
        case "held button":
            rest()
            await settle()
            #expect(probe.events.isEmpty, "The button is still down")
            try send(.leftMouseUp)
        case "Control-click after it":
            try send(.leftMouseUp)
            try send(.leftMouseDown, up: 70, flags: .control)
            try send(.leftMouseUp, up: 70, flags: .control)
            rest()
        case "dragged away":
            try send(.leftMouseUp, up: 70)
            rest()
        case "turns around":
            try send(.leftMouseUp)
            #expect(panel.moveControl(frame: part, contentFrame: full, interactive: false))
            rest()
        case "parks":
            try send(.leftMouseUp)
            panel.parkControl()
            rest()
        default:
            try send(.leftMouseUp)
            await settle()
            #expect(probe.events.isEmpty, "The bar does not rest yet")
            rest()
        }
        await settle()
        await settle()
        if ["turns around", "parks", "old"].contains(when) {
            #expect(probe.events.isEmpty)
        } else {
            try #require(probe.events.map(\.type) == [.leftMouseDown, .leftMouseUp])
            // The control decides about a release elsewhere, as it does at rest.
            let end = when == "dragged away" ? 110.0 : 180
            #expect(probe.events.allSatisfy { abs($0.point.x - 13) < 1 })
            #expect(abs(probe.events[0].point.y - 180) < 1 && abs(probe.events[1].point.y - end) < 1)
        }
        // One click acts once.
        rest()
        await settle()
        #expect(probe.events.count <= 2)
    }

    /// The same place can then be another desktop.
    @Test(arguments: ["nothing", "order", "current desktop"])
    func aHeldClickEndsWhenTheDesktopsChange(what: String) async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .besideDock)
        defer { dock.close() }
        let main = dock.fixture.system.mainDisplay.id
        func desktops(_ order: [UInt64], current: UInt64 = 1) {
            dock.fixture.system.desktopObservation?.knownSpacesByDisplay[main] = Set(order.map { .init(rawValue: $0) })
            dock.fixture.system.desktopObservation?.desktopOrder[main] = order.map { .init(rawValue: $0) }
            dock.fixture.system.desktopObservation?.currentSpaceByDisplay[main] = .init(rawValue: current)
        }
        await dock.run(200)
        await dock.slide(to: 1)
        await dock.run(500)
        await dock.slide(to: 0, stopAt: 0.4)
        let clip = try #require(dock.control?.contentView as? WorkspaceControlClipView)
        try #require(clip.holdsClicks && dock.runtime.bar?.items.count == 2)
        let press = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: clip.bounds.midX, y: clip.bounds.midY),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, // real-time: the panel compares the time of an event with the system uptime
            windowNumber: dock.control?.windowNumber ?? 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        clip.mouseDown(with: press)
        try #require(clip.heldClick != nil)
        if what == "order" { desktops([1, 3, 2]) } else if what == "current desktop" { desktops([1, 2], current: 2) }
        #expect(dock.runtime.placeDesktopBar(dock: dock.shown, main: NSRect(x: 0, y: 0, width: 1000, height: 800), refresh: true))
        #expect((clip.heldClick == nil) == (what != "nothing"))
    }

    /// macOS sends clicks on clear pixels to the window below until someone
    /// sets this property. Its default value looks the same.
    @Test func aBarThatNeverSlidTakesClicksOnClearGlass() throws {
        let panel = WorkspacePanel(keyboard: false)
        nonisolated(unsafe) var sets = 0
        let watch = panel.observe(\.ignoresMouseEvents) { _, _ in sets += 1 }
        defer { watch.invalidate(); panel.dismiss() }
        let frame = OffscreenTestWindows.frame(NSRect(x: 0, y: 0, width: 60, height: 200))
        panel.showControl(frame: frame, content: AnyView(Color.clear), interactive: true, cornerRadius: 12)
        #expect(sets > 0 && !panel.ignoresMouseEvents)
    }

    @Test func reducedMotionFadesAtTheRestingPlace() async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .rail)
        defer { dock.close() }
        dock.reducesMotion = true
        dock.pointer = BTPoint(x: 1, y: 400)
        await dock.run(48)
        let control = try #require(dock.control)
        let frame = control.frame
        #expect(control.alphaValue > 0 && control.alphaValue < 1 && !dock.runtime.barHasActions && dock.takesClickAtCenter == true)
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
