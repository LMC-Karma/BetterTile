// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import ApplicationServices
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// One Dock on one display, read through the real observer. Tests move the
/// Dock and the pointer; no test touches the Dock of the Mac it runs on.
@MainActor final class SimulatedDock {
    enum Bar: CaseIterable, Sendable { case off, besideDock, rail }

    let fixture: SavedLayoutActionFixture
    /// The clock of the app model. It moves with `run`, so desktops settle on the same time as the Dock.
    let clock = ManualClock()
    let runtime: WorkspaceRuntime
    let panels: WorkspacePanels
    let edge: DockCompanionPlacement.Edge
    let shown: BTRect
    let tile: BTRect
    static let app = "com.example.Test"
    /// 0 is the resting place and 1 is flush behind the edge. macOS parks
    /// some Docks farther out, where the observer has nothing to report.
    var hidden = 0.0
    var parksBeyondEdge = true
    var missing = false
    var secureInput: Bool { get { presents.secure } set { presents.secure = newValue } }
    var reducesMotion = false
    var hasFrames = true
    /// A real display asks for the frame it shows next, ahead of the last sample.
    var displayLead = 0.0
    private(set) var seconds = 100.0
    /// The bar's frame callback. Nil while nothing moves.
    private(set) var draw: ((Double) -> Void)?
    var pointer = BTPoint(x: 500, y: 300)
    private(set) var now: ContinuousClock.Instant
    let screen = BTRect(x: 0, y: 0, width: 1000, height: 800)
    private let presents = Presents()
    @MainActor private final class Presents { var succeed = true; var secure = false; var panels: [NSPanel] = [] }

    init(edge: DockCompanionPlacement.Edge, bar: Bar) throws {
        self.edge = edge
        now = clock.now
        fixture = try SavedLayoutActionFixture(system: .init(manualClock: clock))
        let main = fixture.system.mainDisplay
        fixture.system.availableDisplays = [main]
        fixture.system.windows[0].displayID = main.id
        fixture.system.windows[0].frame = .init(x: 200, y: 100, width: 500, height: 400)
        fixture.system.desktopObservation = .init(currentSpaceByDisplay: [main.id: .init(rawValue: 1)],
            knownSpacesByDisplay: [main.id: [.init(rawValue: 1), .init(rawValue: 2)]],
            windowMembership: [fixture.system.windows[0].id: [.init(rawValue: 1)]])
        fixture.system.desktopObservation?.desktopOrder[main.id] = [.init(rawValue: 1), .init(rawValue: 2)]
        switch edge {
        case .bottom:
            shown = BTRect(x: 300, y: 734, width: 400, height: 60)
            tile = BTRect(x: 470, y: 736, width: 56, height: 56)
        case .left:
            shown = BTRect(x: 6, y: 250, width: 60, height: 300)
            tile = BTRect(x: 8, y: 370, width: 56, height: 56)
        case .right:
            shown = BTRect(x: 934, y: 250, width: 60, height: 300)
            tile = BTRect(x: 936, y: 370, width: 56, height: 56)
        }
        let presents = self.presents
        panels = WorkspacePanels(present: { presents.panels.append($0); return presents.succeed },
                                     switcherArea: { _ in nil }, observeClicks: { _ in {} })
        runtime = WorkspaceRuntime(model: fixture.model, panels: panels, secureInputEnabled: { presents.secure })
        runtime.pointerButtonDown = { false }
        runtime.switching.hoverApps = true
        runtime.switching.dock = bar != .off
        if bar == .rail { runtime.switching.barPlacement = edge == .left ? .right : .left }
        runtime.observer.observeMovement = { _ in {} }
        runtime.readScreens = { [NSRect(x: 0, y: 0, width: 1000, height: 800)] }
        runtime.readPointer = { [unowned self] in NSPoint(x: pointer.x, y: 800 - pointer.y) }
        runtime.mediaTime = { [unowned self] in seconds }
        runtime.reduceMotion = { [unowned self] in reducesMotion }
        runtime.readDock = { [unowned self] request in .init(sample: read(request), time: seconds) }
        runtime.barClock.makeFrames = { [unowned self] _, frame in
            guard hasFrames else { return nil }
            draw = frame
            return { [weak self] in self?.draw = nil }
        }
    }

    func close() { runtime.stop(); fixture.close() }
    var preview: NSPanel? { presents.panels.last { $0.contentView != nil && !($0.contentView is WorkspaceControlClipView) } }
    var control: NSPanel? { presents.panels.last { $0.contentView is WorkspaceControlClipView } }
    /// Whether the bar's panel gets a click in its middle. The window below gets it otherwise.
    var takesClickAtCenter: Bool? {
        (control as? WorkspacePanel).map { panel in
            panel.updatePointer(at: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
            return !panel.ignoresMouseEvents
        }
    }
    var isOpen: Bool { runtime.drawerFrame != nil && runtime.drawerRows != nil && preview != nil }

    private func moved(_ rect: BTRect) -> BTRect {
        let extra = hidden >= 1 && parksBeyondEdge ? 6.0 : 0
        switch edge {
        case .bottom: return rect.offsetBy(dx: 0, dy: (screen.maxY - shown.minY) * hidden + extra)
        case .left: return rect.offsetBy(dx: -(shown.maxX - screen.minX) * hidden - extra, dy: 0)
        case .right: return rect.offsetBy(dx: (screen.maxX - shown.minX) * hidden + extra, dy: 0)
        }
    }

    func read(_ request: DockCompanionObserver.Request) -> DockCompanionObserver.Sample? {
        guard !missing else { return nil }
        let list = moved(shown), icon = moved(tile)
        func value(_ rect: BTRect) -> [Any] {
            var origin = CGPoint(x: rect.minX, y: rect.minY)
            var size = CGSize(width: rect.size.width, height: rect.size.height)
            return [AXValueCreate(.cgPoint, &origin)!, AXValueCreate(.cgSize, &size)!]
        }
        let listElement: NSString = "list", tileElement: NSString = "tile"
        return DockCompanionObserver.read(
            pointer: request.pointer, screens: request.screens, children: [listElement],
            tracking: request.tracking, resolveApplication: request.resolveApplication, followMotion: request.followMotion,
            attributes: { element, names in
                if names == [kAXURLAttribute] { return [URL(fileURLWithPath: "/Applications/Example.app")] }
                if element === listElement { return [kAXListRole] + value(list) }
                return [kAXDockItemRole, kAXApplicationDockItemSubrole, listElement] + value(icon)
            },
            hitTest: { icon.contains($0) ? tileElement : list.contains($0) ? listElement : nil },
            bundleID: { _ in Self.app }, isCurrent: { true })
    }

    /// Advance time in steps, sampling like the running app does.
    func run(_ milliseconds: Int, every step: Int = 16) async {
        var elapsed = 0
        while elapsed < milliseconds {
            let next = min(step, milliseconds - elapsed)
            now += .milliseconds(next)
            seconds += Double(next) / 1000
            elapsed += next
            clock.advance(by: .milliseconds(next))
            // A desktop change, a visit or a timer of the model runs before the next sample.
            // Without one there is no pause, so nothing that runs in real time gets ahead.
            if fixture.model.isStabilizingSpace || runtime.isTravelling || clock.pendingSleepCount + clock.returningSleepCount > 0 {
                repeat {
                    await withCheckedContinuation { turn in DispatchQueue.main.async { turn.resume() } }
                } while clock.returningSleepCount > 0
            }
            await runtime.sampleDock(at: now)
            draw?(seconds + displayLead)
        }
    }

    /// Advance time until the model has the windows of the new desktop.
    func settleDesktops() async {
        for _ in 0..<100 where fixture.model.isStabilizingSpace { await run(16) }
    }

    /// A 300 ms slide with the acceleration of a system animation.
    func slide(to target: Double, stopAt fraction: Double = 1) async {
        let start = hidden
        for step in 1...19 where Double(step) / 19 <= fraction {
            let t = Double(step) / 19
            hidden = start + (target - start) * t * t * (3 - 2 * t)
            await run(16)
        }
    }

    func openAppPreview() async throws {
        pointer = tile.center
        await run(400)
        try #require(isOpen, "The app preview did not open")
    }

    func openDesktopPreview() async throws {
        if runtime.switching.barPlacement != .dock {
            pointer = BTPoint(x: edge == .left ? 999 : 1, y: 400)
            await run(60)
        } else { await run(60) }
        // The second desktop is not current, so its number is a plain target.
        pointer = try #require(runtime.placement?.desktopCenter(at: 1))
        await run(400)
        try #require(isOpen, "The desktop preview did not open")
    }

    func moveIntoPreview() async throws {
        pointer = try #require(runtime.drawerFrame).center
        await run(48)
    }
}

@MainActor @Suite(.appTestApplication) struct DockPreviewLifetimeTests {
    typealias Edge = DockCompanionPlacement.Edge

    @Test(arguments: [Edge.bottom, .left, .right], SimulatedDock.Bar.allCases)
    func anAppPreviewStaysUnderThePointerAfterTheDockHides(edge: Edge, bar: SimulatedDock.Bar) async throws {
        for beyond in [true, false] {
            let dock = try SimulatedDock(edge: edge, bar: bar)
            defer { dock.close() }
            dock.parksBeyondEdge = beyond
            try await dock.openAppPreview()
            try await dock.moveIntoPreview()
            let frame = dock.runtime.drawerFrame
            let content = dock.preview?.contentView
            let sweeps = dock.fixture.system.completeSweepCount
            await dock.slide(to: 1)
            #expect(dock.isOpen, "Closed during the slide")
            await dock.run(180_000, every: 500)
            #expect(dock.isOpen, "Closed after the Dock hid")
            #expect(dock.runtime.drawerFrame == frame && dock.preview?.contentView === content)
            #expect(dock.fixture.system.completeSweepCount == sweeps)
            // A Dock that returns under the pointer moves nothing.
            await dock.slide(to: 0)
            await dock.run(400)
            #expect(dock.isOpen && dock.runtime.drawerFrame == frame && dock.preview?.contentView === content)
            dock.pointer = BTPoint(x: 500, y: 60)
            await dock.run(150)
            #expect(dock.isOpen, "The short grace period is part of the behaviour")
            await dock.run(150)
            #expect(!dock.isOpen)
        }
    }

    @Test(arguments: SimulatedDock.Bar.allCases)
    func thePreviewLeavesWithAnAnimationLongAfterTheDock(bar: SimulatedDock.Bar) async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: bar)
        defer { dock.close() }
        dock.panels.animatesExit = { _ in true }
        try await dock.openAppPreview()
        try await dock.moveIntoPreview()
        let panel = try #require(dock.preview)
        await dock.slide(to: 1)
        await dock.run(5_000, every: 50)
        dock.pointer = BTPoint(x: 500, y: 60)
        // The exit plays in real time, so look at it as soon as the preview closes.
        for _ in 0..<38 where dock.isOpen { await dock.run(16) }
        #expect(!dock.isOpen && dock.panels.isRetiring && panel.contentView != nil, "A hard cut")
        #expect(panel.ignoresMouseEvents)
        #expect(await waitUntil { !dock.panels.isRetiring })
        #expect(panel.contentView == nil)
    }

    @Test(arguments: [false, true])
    func aDesktopChangeRefreshesTheCardsUnderThePointer(dockHides: Bool) async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .off)
        defer { dock.close() }
        try await dock.openAppPreview()
        try await dock.moveIntoPreview()
        if dockHides { await dock.slide(to: 1); await dock.run(200) }
        let before = try #require(dock.runtime.drawerRows?.source)
        let panel = try #require(dock.preview)
        let frame = dock.runtime.drawerFrame
        dock.fixture.model.beginActiveSpaceStabilization()
        await dock.run(80)
        #expect(dock.preview === panel && dock.runtime.drawerFrame == frame, "The preview vanished under the pointer")
        // A card from the previous desktop state cannot act.
        #expect(!dock.runtime.actOnDockWindow(.close, id: before.windows[0].id, revision: before.inventory.revision, modifiers: []))
        await dock.settleDesktops()
        try #require(!dock.fixture.model.isStabilizingSpace)
        await dock.run(80)
        let after = try #require(dock.runtime.drawerRows?.source)
        #expect(dock.isOpen && dock.preview === panel && dock.runtime.drawerFrame == frame)
        #expect(dock.fixture.model.isWorkspaceCurrent(after.generation))
        #expect(after.inventory.revision != before.inventory.revision)
        #expect(!dock.runtime.actOnDockWindow(.close, id: before.windows[0].id, revision: before.inventory.revision, modifiers: []))
        #expect(dock.fixture.system.closeRequests.isEmpty)
    }

    @Test func aRealInvalidationStillClosesThePreview() async throws {
        for cause in ["display", "feature", "permission", "stopped"] {
            let dock = try SimulatedDock(edge: .bottom, bar: .off)
            defer { dock.close() }
            try await dock.openAppPreview()
            try await dock.moveIntoPreview()
            await dock.slide(to: 1)
            try #require(dock.isOpen)
            switch cause {
            case "display": dock.fixture.system.availableDisplays = [dock.fixture.other]
            case "feature": dock.runtime.setDockHover(false)
            case "permission": dock.fixture.model.hasAccessibilityPermission = false
            default: dock.runtime.stop()
            }
            await dock.run(3_200, every: 50)
            #expect(!dock.isOpen, "\(cause)")
        }
    }

}
