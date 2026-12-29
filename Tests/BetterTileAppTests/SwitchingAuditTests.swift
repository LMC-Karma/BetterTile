// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Switching controls say what happened, and change only what they name.
@MainActor @Suite(.appTestApplication) struct SwitchingAuditTests {
    private func panels() -> WorkspacePanels {
        WorkspacePanels(present: { _ in false }, switcherArea: { _ in nil }, observeClicks: { _ in {} })
    }

    @Test func desktopBarAndDockHoverAreSeparateChoices() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let defaults = MemoryDefaults()
        func launch() -> WorkspaceRuntime { WorkspaceRuntime(model: f.model, defaults: defaults, panels: panels()) }
        let runtime = launch()
        let before = runtime.switching.hoverApps
        runtime.setDesktopBarEnabled(true)
        #expect(runtime.switching.dock && runtime.switching.hoverApps == before)
        runtime.stop()
        let relaunched = launch()
        #expect(relaunched.switching.dock && relaunched.switching.hoverApps == before)
        relaunched.setDesktopBarEnabled(false)
        #expect(relaunched.switching.hoverApps == before)
        relaunched.stop()
    }

    /// The saved position follows the desktop the user chose last.
    @Test(arguments: ["unchanged", "Settings", "menu"])
    func aReconnectedWorkspaceStaysOnItsNewDesktopAfterRelaunch(_ path: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let home = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        let at = try #require(f.system.availableDisplays.firstIndex { $0.id == f.other.id })
        f.system.availableDisplays[at].persistentIdentifier = UUID().uuidString
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [home, away]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [home, away]
        let defaults = MemoryDefaults()
        let url = f.root.appendingPathComponent("workspaces.json")
        func launch() -> WorkspaceRuntime {
            WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        }
        let first = launch()
        let draft = try #require(first.continuitySettings(on: f.other.id))
        draft.keep = true
        draft.signIn = .reconnect(try #require(draft.position))
        try #require(first.saveContinuity(draft, name: "Writing", defaultFile: nil) == nil)
        let id = try #require(first.bindings.catalog.entries.first).id
        first.stop()
        if path != "unchanged" {
            let second = launch()
            f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = away
            if path == "Settings" {
                let here = try #require(second.continuitySettings(on: f.other.id))
                let entry = try #require(second.unpairedWorkspaces.first { $0.id == id })
                try #require(second.reconnect(entry, to: here))
            } else {
                let menu = second.makeMenu()
                second.menuNeedsUpdate(menu)
                menu.performActionForItem(at: menu.indexOfItem(withTitle: "Use This Desktop for “Writing”"))
            }
            try #require(second.bindings.desktop(for: id)?.spaceID == away)
            #expect(f.system.frameWriteCounts.isEmpty && f.system.raiseRequests.isEmpty)
            second.stop()
        }
        let third = launch()
        defer { third.stop() }
        await third.prepareReservedWorkspaces()
        #expect(third.bindings.desktop(for: id)?.spaceID == (path == "unchanged" ? home : away))
    }

    /// The chosen window can close while the switcher is open.
    @Test func aPickedWindowThatIsGoneShowsAResultPill() async throws {
        // Time stands still, so a busy main thread cannot reach the delay
        // that draws the held switcher.
        let f = try SavedLayoutActionFixture(system: .init(manualClock: ManualClock()))
        defer { f.close() }
        var second = f.system.windows[0]
        second.id = .init(rawValue: "42:1:2")
        f.system.windows.append(second)
        f.system.desktopObservation?.windowMembership[second.id] = [.init(rawValue: 2)]
        f.system.focusedID = f.system.windows[0].id
        let runtime = WorkspaceRuntime(model: f.model, panels: panels(), secureInputEnabled: { false })
        defer { runtime.stop() }
        runtime.visitInputIsQuiet = { _ in true }
        var installed: CommandTabTap?
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { installed = $0; return true },
                               uptime: { 1_100_000_000 })
        }
        runtime.chooseShortcut(.command)
        let tap = try #require(installed)
        func deliver() async {
            await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
        }
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: 48))
        await deliver()
        f.system.windows.removeLast()
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0, timestamp: 1_000_000_000))
        await deliver()
        #expect(f.model.statusMessage?.contains("no longer available") == true)
        #expect(f.model.lastActionFeedback?.kind == .failure)
        #expect(f.system.raiseRequests.isEmpty)
    }

    @Test func aStaleDesktopNumberKeepsTheBarAndSaysTheDesktopsChanged() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var shown: [NSPanel] = []
        let runtime = WorkspaceRuntime(model: f.model, defaults: MemoryDefaults(),
            panels: WorkspacePanels(present: { shown.append($0); return false }, switcherArea: { _ in nil },
                                    observeClicks: { _ in {} }), secureInputEnabled: { false })
        defer { runtime.stop() }
        let here = NativeSpaceID(rawValue: 2), remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, remote]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, remote]
        runtime.switching.barPlacement = .right
        runtime.switching.barDisplay = .pointer
        runtime.switching.stayVisible = true
        runtime.setDockHover(false)
        runtime.setDesktopBarEnabled(true)
        runtime.sampleEdge(.right, point: .init(x: 1500, y: 400), main: NSRect(x: 0, y: 0, width: 1000, height: 800),
                           sample: nil, now: .now, refresh: true, changed: true)
        let panel = try #require(shown.last)
        try #require(panel.contentView != nil)
        let observation = try #require(f.model.desktopBarTopology(displays: f.system.availableDisplays))
        let drawn = try #require(DesktopBarSnapshot(display: f.other, observation: observation,
            bindings: runtime.bindings, sessions: [], thumbnails: false))
        f.system.desktopObservation?.desktopOrder[f.other.id] = [remote, here]
        runtime.visitDesktop(remote, from: drawn)
        #expect(f.model.lastActionFeedback?.kind == .failure)
        #expect(f.model.lastActionFeedback?.message == "The desktops changed")
        #expect(panel.contentView != nil, "A stale click must not remove the bar")
        #expect(f.system.raiseRequests.isEmpty && f.system.applicationActivations.isEmpty)
    }

    // MARK: Paused shortcut

    @Test func aPausedShortcutNamesItsReasonUntilItWorksAgain() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        defer { runtime.stop() }
        var installs = true
        var shortcut: CommandTabShortcut?
        runtime.makeCommandShortcut = { notify in
            let made = CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { _ in installs })
            shortcut = made
            return made
        }
        #expect(runtime.shortcutPauseReason == nil)
        runtime.chooseShortcut(.command)
        #expect(runtime.trigger == .command && runtime.shortcutPauseReason == nil)

        let wheel = f.model.configuration.layoutWheel
        f.model.updateConfiguration {
            $0.layoutWheel.isEnabled = true
            $0.layoutWheel.triggers = LayoutWheelTriggers(modifiers: [.command, .shift])
        }
        #expect(runtime.shortcutPauseReason?.contains("Layout Wheel") == true)
        // Leaving the page clears the last answer, not a reason that still applies.
        runtime.switching.problem = nil
        #expect(runtime.shortcutPauseReason?.contains("Layout Wheel") == true)
        f.model.updateConfiguration { $0.layoutWheel = wheel }
        #expect(runtime.trigger == .command && runtime.shortcutPauseReason == nil)

        f.model.updateConfiguration { $0.keyboardShortcutsEnabled = false }
        #expect(runtime.trigger == .off && runtime.shortcutPauseReason?.contains("shortcuts are off") == true)
        f.model.updateConfiguration { $0.keyboardShortcutsEnabled = true }
        #expect(runtime.trigger == .command)

        // The tap failed. The page says so until BetterTile takes the shortcut back.
        shortcut?.onInterruption?()
        #expect(runtime.trigger == .off && runtime.shortcutPauseReason?.contains("macOS is handling") == true)
        runtime.chooseShortcut(.command)
        #expect(runtime.trigger == .command && runtime.shortcutPauseReason == nil)

        // A start that fails without a click has a reason too.
        runtime.stop()
        installs = false
        runtime.resumePreferences()
        #expect(runtime.trigger == .off && runtime.shortcutPauseReason?.contains("in use") == true)
        f.model.hasAccessibilityPermission = false
        #expect(runtime.shortcutPauseReason?.contains("Accessibility") == true)
    }

    // MARK: Add a Desktop

    private struct AddedDesktop {
        let f: SavedLayoutActionFixture
        let defaults = MemoryDefaults()
        let home = NativeSpaceID(rawValue: 2), added = NativeSpaceID(rawValue: 3)
        let uuid = UUID()
        let url: URL
        var desktop: SavedLayoutDesktop { .init(displayID: f.other.id, spaceID: added) }

        @MainActor init() throws {
            f = try SavedLayoutActionFixture()
            url = f.root.appendingPathComponent("workspaces.json")
            let at = try #require(f.system.availableDisplays.firstIndex { $0.id == f.other.id })
            f.system.availableDisplays[at].persistentIdentifier = uuid.uuidString
            f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [home, added]
            f.system.desktopObservation?.desktopOrder[f.other.id] = [home, added]
            f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = added
        }

        @MainActor func launch() -> WorkspaceRuntime {
            WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        }
    }

    @Test(arguments: [false, true])
    func aNameFromAddADesktopSurvivesARelaunchOrSaysThatItWillNot(saved: Bool) async throws {
        let a = try AddedDesktop()
        defer { a.f.close() }
        let runtime = a.launch()
        if saved { try #require(runtime.setPersistence(true)) }
        let live = try #require(a.f.system.desktopObservation)
        runtime.finishAddingDesktop(a.desktop, observation: live, for: nil, name: "Drafts", defaultFile: nil)
        let feedback = try #require(a.f.model.lastActionFeedback)
        #expect(feedback.kind == .success && feedback.message == "Created “Drafts”")
        #expect(feedback.detail == (saved ? nil : WorkspaceRuntime.nameNote))
        #expect(runtime.continuitySettings(on: a.f.other.id)?.linkIsTemporary == !saved)
        runtime.stop()

        let relaunched = a.launch()
        defer { relaunched.stop() }
        await relaunched.prepareReservedWorkspaces()
        #expect(relaunched.bindings.catalog.entries.map(\.name) == (saved ? ["Drafts"] : []))
        if saved {
            let id = try #require(relaunched.bindings.catalog.entries.first).id
            #expect(relaunched.bindings.desktop(for: id) == a.desktop)
        }
        #expect(a.f.system.frameWriteCounts.isEmpty && a.f.system.raiseRequests.isEmpty)
    }

    /// No position is invented for a link to a different display.
    @Test func aLinkOnAnotherDisplayIsNamedAsTemporary() throws {
        let a = try AddedDesktop()
        defer { a.f.close() }
        let runtime = a.launch()
        defer { runtime.stop() }
        let entry = WorkspaceCatalog.Entry(name: "Writing")
        runtime.bindings = WorkspaceBindings(entries: [entry])
        try #require(runtime.setPersistence(true))
        let elsewhere = WorkspaceReservation(display: UUID(), position: 1)
        try #require(runtime.setReservation(elsewhere, for: entry.id))
        let draft = try #require(runtime.continuitySettings(on: a.f.other.id))
        #expect(!draft.linkIsTemporary)
        try #require(runtime.reconnect(entry, to: draft))
        let after = try #require(runtime.continuitySettings(on: a.f.other.id))
        #expect(after.entry == entry && after.originalPosition == elsewhere && after.linkIsTemporary)
        #expect(WorkspaceStore(url: a.url).load().first?.reservation == elsewhere)
    }

    // MARK: Honest text

    /// Each reason for a failed visit names what the user can change.
    @Test func adviceNamesWhatTheUserCanChange() {
        func advice(_ shortcuts: Bool = true, _ modifiers: NSEvent.ModifierFlags = [], steps: Bool = true, displays: Int = 1,
                    password: Bool = false) -> String {
            WorkspaceRuntime.VisitObstacle(secureInput: password, shortcuts: shortcuts, modifiers: modifiers, stepsAreOn: steps, displays: displays).advice
        }
        #expect(advice(false, .control, steps: false) == "Turn on Use desktop shortcuts in Window Switcher settings.")
        #expect(advice(false, .control, steps: false, password: true) == "Finish with the password field, then try again.")
        #expect(advice(true, .control, steps: false).hasPrefix("Release the modifier keys"))
        #expect(advice(steps: false).hasPrefix("Turn on “Move left a space” and “Move right a space” in Keyboard Settings"))
        #expect(advice(displays: 2).hasPrefix("Keep the pointer on that display"))
        #expect(advice().hasPrefix("Try again without typing or clicking"))
        #expect(SwitchingSettings.barCaption(shortcuts: true).hasSuffix("Click to switch to it."))
        #expect(SwitchingSettings.barCaption(shortcuts: false).contains("if it has an open window"))
    }

    @Test func theStepsInSystemSettingsFitOnThePill() throws {
        let guide = SwitchingSettings.shortcutGuide
        #expect(guide(true, []) == nil)
        for (steps, missing, words) in [(false, [2, 3], "“Move right a space”"), (true, [8], "“Switch to Desktop 8”."),
                                        (true, [16, 15], "“Switch to Desktop 16” and the others")] {
            let pill = try #require(guide(steps, missing))
            let detail = try #require(pill.detail)
            #expect(detail.contains(words) && ResultPillLayout.detailFits(detail) && ResultPillLayout.titleFits(pill.message), "\(detail)")
            #expect(pill.actions.map(\.title) == ["Done"] && pill.dismissDelay > 20)
            #expect(NSImage(systemSymbolName: pill.symbolName + ".circle.fill", accessibilityDescription: nil) != nil)
        }
    }

    @Test func aMissingShortcutNamesItsKeys() {
        let caption = SwitchingSettings.missingShortcutCaption
        #expect(caption([]) == nil)
        #expect(caption([8])?.hasPrefix("macOS has no Control-8 for Desktop 8, so") == true)
        #expect(caption([10])?.hasPrefix("macOS has no Control-0 for Desktop 10,") == true)
        #expect(caption([12])?.hasPrefix("macOS has no Control-Option-2 for Desktop 12, so") == true)
        #expect(caption([6, 8])?.contains("shortcuts for Desktops 6 and 8, so") == true)
        #expect(caption([2, 4, 5, 6, 9, 11])?.contains("shortcuts for Desktops 2, 4 to 6, 9 and 11, so") == true)
    }

    /// Turning the setting off stops a visit that travels by shortcut.
    @Test func turningOffDesktopShortcutsStopsATravellingVisit() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model, defaults: MemoryDefaults(), panels: panels(),
                                       secureInputEnabled: { false })
        defer { runtime.stop() }
        let here = NativeSpaceID(rawValue: 2), remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, remote]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, remote]
        runtime.visitInputIsQuiet = { _ in true }
        var steps = 0
        runtime.makeDesktopTravel = { _ in
            .init(status: { _, _ in .pending }, step: { _, _, _, _ in
                steps += 1
                return .posted(remote, .init(before: .init(down: 0, up: 0, modifiers: 0)))
            })
        }
        let observation = try #require(f.model.desktopBarTopology(displays: f.system.availableDisplays))
        let drawn = try #require(DesktopBarSnapshot(display: f.other, observation: observation,
            bindings: runtime.bindings, sessions: [], thumbnails: false))
        runtime.visitDesktop(remote, from: drawn)
        for _ in 0..<200 where steps == 0 { await Task.yield() }
        #expect(steps == 1 && runtime.continuitySettings(on: f.other.id) == nil)
        runtime.setDesktopShortcuts(false)
        for _ in 0..<200 where runtime.continuitySettings(on: f.other.id) == nil { await Task.yield() }
        #expect(runtime.continuitySettings(on: f.other.id) != nil, "The visit did not stop")
        #expect(f.model.lastActionFeedback == nil)
    }

    // MARK: Reset to Default

    @Test func resetToDefaultKeepsTheShortcutPermissionsAndWorkspaces() throws {
        let a = try AddedDesktop()
        defer { a.f.close() }
        let runtime = a.launch()
        defer { runtime.stop() }
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { _ in true })
        }
        let live = try #require(a.f.system.desktopObservation)
        let assigned = runtime.bindings.assign(name: "Writing", to: a.desktop, observation: live)
        _ = try #require(assigned)
        try #require(runtime.setPersistence(true))
        let file = try Data(contentsOf: a.url)
        let options = runtime.switching, access = a.f.model.windowPreviews
        #expect(options.switcherIsAtDefault && options.previewsAreAtDefault && options.barIsAtDefault)
        runtime.chooseShortcut(.command)
        #expect(options.switcherIsAtDefault, "The shortcut is not part of the reset")
        let pictures = (access.requested, access.includeOtherDesktops)

        runtime.setSwitcherDisplay(.main)
        runtime.setIncludeOtherDesktops(false)
        runtime.setDesktopShortcuts(false)
        runtime.setSwitcherStyle(.list)
        runtime.setSwitcherSize(.large)
        runtime.setDockHover(true)
        runtime.setDockPreviewAxis(.vertical)
        runtime.setPreviewStyle(.compact)
        runtime.setPreviewSize(.small)
        runtime.setDesktopBarEnabled(true)
        runtime.setBarPlacement(.right)
        runtime.setBarDisplay(.pointer)
        runtime.setBarStayVisible(true)
        runtime.setDesktopBarStyle(.compact)
        runtime.setBarOverflow(.scroll)
        runtime.setBarFinish(.solid)
        runtime.setMatchDockSize(false)
        runtime.setBarSize(.large)
        runtime.setShowsChevron(true)
        #expect(!options.switcherIsAtDefault && !options.previewsAreAtDefault && !options.barIsAtDefault)

        // Each page resets its own choices only.
        runtime.resetSwitcherSettings()
        #expect(options.switcherIsAtDefault && !options.previewsAreAtDefault && !options.barIsAtDefault)
        runtime.resetPreviewSettings()
        #expect(options.previewsAreAtDefault && !options.barIsAtDefault)
        runtime.resetDesktopBarSettings()
        #expect(options.barIsAtDefault && options.previewsAreAtDefault)
        #expect(runtime.trigger == .command && options.shortcut == .command)
        #expect(access.requested == pictures.0 && access.includeOtherDesktops == pictures.1)
        #expect(runtime.bindings.catalog.entries.map(\.name) == ["Writing"])
        #expect(try Data(contentsOf: a.url) == file)

        let relaunched = a.launch()
        defer { relaunched.stop() }
        let stored = relaunched.switching
        #expect(stored.switcherIsAtDefault && stored.previewsAreAtDefault && stored.barIsAtDefault)
        #expect(stored.shortcut == .command)
    }

    // MARK: Samples

}
