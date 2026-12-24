// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Command-Tab opens Window Switcher while the desktop changes, and a press
/// that BetterTile takes always ends in a picker, a switch or a message.
@Suite(.appTestApplication, .serialized) @MainActor
struct CommandTabReliabilityTests {
    @MainActor private final class Desk {
        let f: SavedLayoutActionFixture
        var runtime: WorkspaceRuntime!
        var taps: [CommandTabTap] = []
        var installs = true
        var shown: [NSPanel] = []
        var system: FakeAppWindowSystem { f.system }
        var previous: WindowID { .init(rawValue: "42:1:2") }

        init() throws {
            f = try SavedLayoutActionFixture(system: makeManualWindowSystem(drivingPolicyDeadlines: true))
            var second = f.system.windows[0]
            second.id = .init(rawValue: "42:1:2")
            f.system.windows.append(second)
            f.system.desktopObservation?.windowMembership[second.id] = [.init(rawValue: 2)]
            f.system.focusedID = f.system.windows[0].id
            let area = OffscreenTestWindows.frame(NSRect(x: 0, y: 0, width: 1000, height: 700))
            runtime = WorkspaceRuntime(model: f.model, panels: WorkspacePanels(
                present: { [weak self] in self?.shown.append($0); return true },
                switcherArea: { _ in area }, observeClicks: { _ in {} }), secureInputEnabled: { false })
            runtime.visitInputIsQuiet = { _ in true }
            runtime.makeCommandShortcut = { [weak self] notify in
                CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: {
                    self?.taps.append($0)
                    return self?.installs ?? false
                }, uptime: { 1_100_000_000 })
            }
            runtime.chooseShortcut(.command)
            try #require(runtime.trigger == .command)
        }

        func close() { runtime.stop(); f.close() }

        func press() -> Bool {
            let taken = taps.last?.consume(.keyDown, flags: .maskCommand, keyCode: 48) == true
            _ = taps.last?.consume(.keyUp, flags: .maskCommand, keyCode: 48)
            return taken
        }
        func release() { _ = taps.last?.consume(.flagsChanged, flags: [], keyCode: 0, timestamp: 1_000_000_000) }
        func deliver() async { await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } } }
        /// Each wait poll registers its own sleep, so time moves in small steps.
        func pass(_ milliseconds: Int, until done: () -> Bool = { false }) async {
            for _ in 0..<(milliseconds / 20) where !done() { await system.advance(by: .milliseconds(20)) }
        }
        /// One desktop change after another, so the desktop does not settle.
        func keepChangingDesktops(_ milliseconds: Int) async {
            for _ in 0..<(milliseconds / 40) {
                f.model.beginActiveSpaceStabilization()
                await pass(40)
            }
            f.model.beginActiveSpaceStabilization()
        }
        /// The pointer holds a window by its title bar until `end`.
        func beginDrag() {
            f.model.dragSnapForTesting.primaryButtonIsPressed = { true }
            f.model.dragSnapForTesting.beginExposedWindowDrag(with: system.windows[0])
        }
        func endDrag() {
            f.model.dragSnapForTesting.primaryButtonIsPressed = { false }
            f.model.dragSnapForTesting.cancel()
        }
    }

    @Test func aQuickTapDuringADesktopChangeStillSwitchesToThePreviousWindow() async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.f.model.beginActiveSpaceStabilization()
        try #require(!desk.f.model.workspaceAvailable)
        #expect(desk.press())
        desk.release()
        await desk.deliver()
        #expect(desk.system.raiseRequests.isEmpty)
        await desk.pass(1_000) { !desk.system.raiseRequests.isEmpty }
        #expect(desk.system.raiseRequests.map(\.0) == [desk.previous])
        #expect(desk.shown.isEmpty)
    }

    @Test func aHeldPickerReopensAfterADesktopChange() async throws {
        let desk = try Desk()
        defer { desk.close() }
        #expect(desk.press())
        await desk.deliver()
        desk.f.model.beginActiveSpaceStabilization()
        await desk.pass(1_000) { !desk.shown.isEmpty }
        #expect(desk.shown.last?.contentView != nil)
        desk.release()
        await desk.deliver()
        #expect(desk.system.raiseRequests.map(\.0) == [desk.previous])
    }

    @Test func aLockedScreenKeepsCommandTabWithMacOS() async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.f.model.displayChangeScreenIsLocked = { true }
        desk.f.model.handleDisplayChange(.sleep)
        desk.f.model.handleDisplayChange(.wake)
        desk.f.model.beginActiveSpaceStabilization()
        await desk.pass(1_000)
        #expect(desk.runtime.trigger == .off && desk.taps.allSatisfy { !$0.isRunning })
    }

    @Test func aLongWaitSaysWhyAndReturnsTheKeysUntilTheDesktopSettles() async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.f.model.beginActiveSpaceStabilization()
        try #require(!desk.f.model.workspaceAvailable)
        #expect(desk.press())
        await desk.deliver()
        await desk.keepChangingDesktops(2_200)
        #expect(desk.f.model.statusMessage?.contains("macOS handles Command-Tab") == true)
        desk.release()
        #expect(!desk.press(), "The next press belongs to macOS")
        desk.release()
        await desk.pass(1_000)
        #expect(desk.shown.isEmpty && desk.system.raiseRequests.isEmpty)
        #expect(desk.press())
        desk.release()
        await desk.deliver()
        #expect(desk.system.raiseRequests.map(\.0) == [desk.previous])
    }

    @Test func aHeldTitleBarLeavesNewPressesWithMacOS() async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.beginDrag()
        #expect(!desk.press())
        desk.release()
        desk.endDrag()
        #expect(desk.press())
        desk.release()
        await desk.deliver()
        #expect(desk.system.raiseRequests.map(\.0) == [desk.previous])
    }

    @Test(arguments: [false, true])
    func aWaitingPressEndsWithEscapeOrOff(off: Bool) async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.f.model.beginActiveSpaceStabilization()
        #expect(desk.press())
        await desk.deliver()
        if off {
            desk.runtime.chooseShortcut(.off)
            #expect(!desk.press(), "Off must return the shortcut at once")
        } else {
            #expect(desk.taps.last?.consume(.keyDown, flags: .maskCommand, keyCode: 53) == true)
            await desk.deliver()
        }
        await desk.pass(1_000)
        #expect(desk.shown.isEmpty && desk.system.raiseRequests.isEmpty)
    }

    @Test func aFailedTapComesBackByItself() async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.installs = false
        desk.taps.last?.disabled { false }
        await desk.deliver()
        #expect(desk.runtime.trigger == .off)
        #expect(desk.runtime.shortcutPauseReason?.contains("macOS is handling") == true)
        await desk.pass(400)
        #expect(desk.runtime.trigger == .off && desk.taps.count >= 2)
        #expect(desk.runtime.shortcutPauseReason?.contains("macOS is handling") == true, "A failed retry keeps the reason")
        desk.installs = true
        await desk.pass(1_000) { desk.runtime.trigger == .command }
        #expect(desk.runtime.trigger == .command && desk.runtime.shortcutPauseReason == nil)
        #expect(desk.taps.filter(\.isRunning).count == 1)
    }

    @Test func offEndsTheRecoveryOfAFailedTap() async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.taps.last?.disabled { false }
        await desk.deliver()
        desk.runtime.chooseShortcut(.off)
        await desk.pass(1_000)
        #expect(desk.runtime.trigger == .off && desk.taps.count == 1)
    }

    @Test func wakeTakesTheShortcutBackBeforeTheDisplaysSettle() async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.f.model.displayChangeScreenIsLocked = { false }
        desk.f.model.handleDisplayChange(.sleep)
        #expect(desk.runtime.trigger == .off && desk.taps.allSatisfy { !$0.isRunning })
        desk.f.model.handleDisplayChange(.wake)
        try #require(desk.f.model.isHoldingDisplayChange)
        #expect(desk.runtime.trigger == .command)
        #expect(desk.press())
    }

}
