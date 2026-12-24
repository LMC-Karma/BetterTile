// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import BetterTileTestSupport
import SwiftUI
import Synchronization
import Testing
@testable import BetterTileApp

/// Pictures start with the hover, not with the panel. The panel takes the
/// running requests over, and every other way out of the hover drops them.
@MainActor @Suite(.appTestApplication) struct InstantPreviewTests {
    private typealias Target = WindowThumbnailProvider.Target

    private static func pixel() -> CGImage {
        CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }

    /// Counts what one hover asks for. `answer` decides when pictures arrive.
    @MainActor private final class Pictures {
        let access = WindowPreviewAccess(preflight: { true })
        var sessions: [WindowThumbnails] = []
        var captured: [[UInt32]] = []
        var valid = true
        var answers = true
        var receivers: [(Target, WindowThumbnails.Receiver)] = []
        private let clock: BetterTileClock
        init(clock: BetterTileClock = .live) {
            self.clock = clock
            access.enable()
        }

        func make(_ rows: [WindowSwitcherRow]) -> WindowThumbnails {
            let targets = Dictionary(uniqueKeysWithValues: rows.enumerated().map {
                ($1.id, Target(number: UInt32($0 + 1), pid: 42, bundleID: "test.app"))
            })
            let session = WindowThumbnails(access: access, targets: targets, verify: { [weak self] _, _ in self?.valid == true },
                                           clock: clock) {
                [weak self] batch, receive in
                guard let self else { return }
                captured.append(batch.map(\.number))
                for target in batch {
                    receivers.append((target, receive))
                    if answers { receive(target, InstantPreviewTests.pixel()) }
                }
            }
            sessions.append(session)
            return session
        }
    }

    private func dock(bar: SimulatedDock.Bar = .off) throws -> (SimulatedDock, Pictures) {
        let dock = try SimulatedDock(edge: .bottom, bar: bar), pictures = Pictures()
        dock.runtime.makeThumbnails = { _, rows, _ in pictures.make(rows) }
        dock.runtime.hasHiddenApps = { false }
        return (dock, pictures)
    }

    @Test func anAppHoverRequestsPicturesBeforeItsPanelOpensAndHandsThemOver() async throws {
        let (dock, pictures) = try dock()
        defer { dock.close() }
        let sweeps = dock.fixture.system.completeSweepCount
        dock.pointer = dock.tile.center
        await dock.run(150)
        #expect(dock.runtime.drawerFrame == nil)
        let session = try #require(pictures.sessions.first)
        await session.finishRequests()
        #expect(session.images.count == 1 && pictures.captured == [[1]])
        await dock.run(200)
        try #require(dock.isOpen)
        // One read and one session serve both the wait and the panel.
        #expect(dock.fixture.system.completeSweepCount == sweeps + 1)
        #expect(pictures.sessions.count == 1 && session.images.count == 1)
        dock.pointer = BTPoint(x: 500, y: 100)
        await dock.run(1500)
        #expect(!dock.isOpen && session.images.isEmpty)
    }

    @Test func crossingOrLeavingATargetCapturesNothingItKeeps() async throws {
        let (dock, pictures) = try dock()
        defer { dock.close() }
        let away = dock.pointer, sweeps = dock.fixture.system.completeSweepCount
        dock.pointer = dock.tile.center
        await dock.run(32)
        dock.pointer = away
        await dock.run(300)
        #expect(pictures.sessions.isEmpty && dock.fixture.system.completeSweepCount == sweeps)

        dock.pointer = dock.tile.center
        await dock.run(120)
        let session = try #require(pictures.sessions.first)
        await session.finishRequests()
        #expect(!session.images.isEmpty)
        let late = try #require(pictures.receivers.first)
        dock.pointer = away
        await dock.run(32)
        #expect(session.images.isEmpty)
        late.1(late.0, Self.pixel())
        #expect(session.images.isEmpty && !dock.isOpen)
    }

    @Test func secureInputDuringTheWaitDropsThePictures() async throws {
        let (dock, pictures) = try dock()
        defer { dock.close() }
        dock.pointer = dock.tile.center
        await dock.run(120)
        let session = try #require(pictures.sessions.first)
        await session.finishRequests()
        #expect(!session.images.isEmpty)
        dock.secureInput = true
        await dock.run(300)
        #expect(session.images.isEmpty && !dock.isOpen)
    }

    @Test func repeatedHoversKeepAtMostTheLastSession() async throws {
        let (dock, pictures) = try dock()
        defer { dock.close() }
        for _ in 0..<8 {
            dock.pointer = dock.tile.center
            await dock.run(400)
            #expect(dock.isOpen)
            dock.pointer = BTPoint(x: 500, y: 100)
            await dock.run(700)
        }
        #expect(pictures.sessions.count == 8 && pictures.sessions.allSatisfy(\.images.isEmpty))
        let alive = pictures.sessions.map { session in { [weak session] in session != nil } }
        pictures.sessions.removeAll()
        pictures.receivers.removeAll()
        await dock.run(200)
        // AppKit lets go of the panels as its run loop turns, and can hold
        // the content of the last one a little longer.
        #expect(await waitUntil { alive.count { $0() } <= 1 })
    }

    // MARK: Window Switcher

    @MainActor private final class Presented { var panels: [NSPanel] = []; var secure = false }

    /// A model with this many windows, of which the first has the focus.
    private func switcher(_ count: Int, _ pictures: Pictures,
                          body: @MainActor (WorkspaceRuntime, FakeAppWindowSystem, Presented) async throws -> Void) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let first = system.windows[0]
        system.focusedID = first.id
        for index in 1..<count {
            var next = first
            next.id = .init(rawValue: "w\(index)")
            system.windows.append(next)
        }
        let model = makeOffscreenModel(system: system)
        defer { model.shutdown() }
        let presented = Presented()
        let area = OffscreenTestWindows.frame(NSRect(x: -1600, y: 20, width: 1600, height: 900))
        let panels = WorkspacePanels(present: { presented.panels.append($0); return true }, switcherArea: { _ in area },
                                     observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: model, panels: panels, secureInputEnabled: { presented.secure })
        defer { runtime.stop() }
        runtime.makeThumbnails = { _, rows, _ in pictures.make(rows) }
        try await body(runtime, system, presented)
    }

    @Test func theSwitcherOpensWithThePicturesItAskedForOnThePress() async throws {
        let pictures = Pictures()
        try await switcher(3, pictures) { runtime, system, presented in
            runtime.beginPicker(held: true)
            let session = try #require(pictures.sessions.first)
            await session.finishRequests()
            // All three are in view. The highlighted window comes first.
            #expect(presented.panels.isEmpty && session.images.count == 3 && pictures.captured == [[2, 1, 3]])
            await system.advance(by: .milliseconds(100))
            #expect(presented.panels.count == 1)
            for _ in 0..<10 {
                presented.panels[0].contentView?.layoutSubtreeIfNeeded()
                #expect(session.images.count == 3)
                try await Task.sleep(for: .milliseconds(10)) // real-time: SwiftUI reports the visible rows in its own updates, and nothing marks the last one
            }
            #expect(pictures.sessions.count == 1 && pictures.captured.count == 1)
            runtime.selectTrigger(.off, interactive: false)
            #expect(session.images.isEmpty)
        }
    }

    @Test(arguments: ["new press", "secure input"])
    func everyWayOutOfTheWaitDropsThePictures(_ cause: String) async throws {
        let pictures = Pictures()
        try await switcher(3, pictures) { runtime, system, presented in
            runtime.beginPicker(held: true)
            let session = try #require(pictures.sessions.first)
            await session.finishRequests()
            try #require(session.images.count == 3)
            if cause == "new press" { runtime.beginPicker(held: true) } else { presented.secure = true }
            await system.advance(by: .milliseconds(100))
            #expect(session.closed && session.images.isEmpty)
            #expect(presented.panels.count == (cause == "new press" ? 1 : 0))
            #expect(pictures.sessions.count == (cause == "new press" ? 2 : 1))
        }
    }

    @Test func aQuickTapKeepsNoPicture() async throws {
        let pictures = Pictures()
        pictures.answers = false
        try await switcher(3, pictures) { runtime, system, presented in
            runtime.beginPicker(held: true)
            let session = try #require(pictures.sessions.first)
            await session.finishRequests()
            let late = try #require(pictures.receivers.first)
            runtime.selectTrigger(.off, interactive: false)
            late.1(late.0, Self.pixel())
            await system.advance(by: .milliseconds(200))
            #expect(session.images.isEmpty && session.closed && presented.panels.isEmpty)
        }
    }

    // MARK: Session

    private func session(_ count: Int, _ pictures: Pictures) -> (WindowThumbnails, [WindowID]) {
        let rows = (1...count).map { WindowSwitcherRow(id: .init(rawValue: "w\($0)"), appName: "A", title: "\($0)", workspaceLabel: "") }
        return (pictures.make(rows), rows.map(\.id))
    }

    @Test(arguments: ["stale window", "revoked", "turned off", "other desktops off"])
    func aPreparedPictureStillNeedsEveryCheck(_ change: String) async throws {
        var granted = true
        let access = WindowPreviewAccess(preflight: { granted })
        access.enable()
        access.setOtherDesktops(true)
        let id = WindowID(rawValue: "w"), target = Target(number: 1, pid: 42, bundleID: "a", otherDesktop: .init(rawValue: 4))
        var valid = true
        var receive: WindowThumbnails.Receiver?
        let session = WindowThumbnails(access: access, targets: [id: target], verify: { _, _ in valid }) { receive = $1 }
        defer { session.close() }
        session.prepare([id])
        await session.finishRequests()
        let deliver = try #require(receive)
        if change != "stale window" {
            deliver(target, Self.pixel())
        }
        switch change {
        case "stale window": valid = false
        case "revoked": granted = false; access.refresh()
        case "turned off": access.disable()
        default: access.setOtherDesktops(false)
        }
        deliver(target, Self.pixel())
        #expect(session.images.isEmpty)
    }

}
