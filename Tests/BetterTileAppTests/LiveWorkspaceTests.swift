// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Foundation
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct LiveWorkspaceTests {

    @Test(arguments: ["none", "focused", "unknown", "popup", "sibling", "input", "rebound"])
    func aFallbackRaiseRechecksTheUnfocusedAppAfterReadingTheTarget(_ event: String) throws {
        let system = FakeAppWindowSystem()
        let target = system.windows[0]
        system.focusedID = target.id
        system.focusedWindowIsDesktop = true
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.configuration.defaultLayoutMode = .manual
        let source = try #require(model.observeWorkspace())
        var read = false
        system.onWindowSnapshots = { [unowned system] in
            read = true
            system.focusedWindowIsDesktop = event == "none" || event == "input" || event == "rebound"
            system.focusedWindowIsFallback = event == "popup"
            system.focusedWindowIsUnknown = event == "unknown"
            if event == "sibling" { system.applicationFocusedID = WindowID(rawValue: "other") }
            if event == "rebound" { system.pickerReboundAt[target.id] = source.bindingRevision + 1 }
        }
        let result = model.focusWorkspaceWindow(target.id, from: source, confirmLocally: false,
                                                unfocusedFallback: target, stillRequested: { !read || event != "input" })
        #expect(read)
        #expect(result == (event == "none" || event == "focused"))
        #expect(system.raiseRequests.map(\.0) == (event == "none" ? [target.id] : []))
    }

    @Test(arguments: ["unknown", "no window", "unknown then no window", "sibling", "popup"], [false, true])
    func fallbackFocusCannotConfirmAWorkspaceVisit(_ evidence: String, afterRaise: Bool) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let display = system.mainDisplay.id
        let home = NativeSpaceID(rawValue: 10), away = NativeSpaceID(rawValue: 11)
        let target = system.windows[0].id
        var sibling = system.windows[0]
        sibling.id = .init(rawValue: "42:1:82")
        system.windows.append(sibling)
        system.desktopObservation = .init(currentSpaceByDisplay: [display: home],
            knownSpacesByDisplay: [display: [home, away]], windowMembership: [target: [away], sibling.id: [away]])
        system.desktopObservation?.desktopOrder[display] = [home, away]
        system.windowNumberMap = [target: 91, sibling.id: 92]
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.configuration.defaultLayoutMode = .manual
        model.configuration.focusHalo = .afterActions
        let halo = RecordingHaloPresenter()
        model.focusHaloPresenterFactory = { halo }
        let source = try #require(model.observeWorkspace())
        guard case let .activated(baseline) = model.requestWorkspaceVisit(target, from: source) else {
            Issue.record("Expected one application activation")
            return
        }
        system.desktopObservation?.currentSpaceByDisplay[display] = away
        system.focusedID = afterRaise ? sibling.id : target
        model.beginActiveSpaceStabilization()
        await system.advance(by: .milliseconds(350))
        try #require(await system.waitFor { !model.isStabilizingSpace })

        // focusedWindow() can report the app's main window when the
        // application has no readable focused window.
        let setFallback = {
            system.focusedWindowIsUnknown = evidence == "unknown" || evidence == "unknown then no window"
            system.focusedWindowIsDesktop = evidence == "no window"
            system.focusedWindowIsFallback = evidence == "popup"
            if evidence == "sibling" { system.applicationFocusedID = sibling.id }
        }
        defer { system.onRaise = nil }
        if afterRaise { system.onRaise = setFallback } else { setFallback() }
        let check = WorkspaceVisitCheck()
        #expect(model.verifyWorkspaceVisit(target, from: baseline, check: check) == .confirmingFocus)
        if evidence == "unknown then no window" {
            #expect(system.raiseRequests.count == (afterRaise ? 1 : 0))
            system.focusedWindowIsUnknown = false
            system.focusedWindowIsDesktop = true
            system.onRaise = nil
            #expect(model.verifyWorkspaceVisit(target, from: baseline, check: check) == .confirmingFocus)
        }
        #expect(model.verifyWorkspaceVisit(target, from: baseline, check: check) == .confirmingFocus)
        #expect(halo.shown.isEmpty)
        system.focusedWindowIsUnknown = false
        system.focusedWindowIsDesktop = false
        system.focusedWindowIsFallback = false
        system.applicationFocusedID = target
        #expect(model.verifyWorkspaceVisit(target, from: baseline, check: check) == .arrived)
        #expect(halo.shown.map(\.windowID) == [target])
        let expectsRaise = afterRaise || evidence == "no window" || evidence == "unknown then no window"
        #expect(system.raiseRequests.map(\.0) == (expectsRaise ? [target] : []))
        #expect(system.applicationActivations == [sibling.processIdentifier])
    }

    @Test(arguments: ["membership", "visible", "omitted", "other app"])
    func aMissingSiblingCannotAuthorizeActivation(_ reason: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0]
        let bundle = try #require(target.bundleIdentifier)
        let home = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        let origin = SavedLayoutDesktop(displayID: target.displayID, spaceID: home)
        var desktop = NativeDesktopObservation(currentSpaceByDisplay: [target.displayID: home],
            knownSpacesByDisplay: [target.displayID: [home, away]], windowMembership: [target.id: [away]])
        desktop.desktopOrder[target.displayID] = [home, away]
        f.system.desktopObservation = desktop
        let source = try #require(f.model.observeWorkspace())
        // Only the selected sibling is returned on the next read. The
        // adapter retained independent evidence for the window it omitted.
        switch reason {
        case "membership": f.system.unlocatedPickerBundles = [bundle]
        case "visible": f.system.unreadVisibleApplicationBundles = [bundle]
        case "omitted": f.system.omittedPickerProcesses = [target.processIdentifier]
        default: f.system.unlocatedPickerBundles = ["example.other"]
        }
        let request = f.model.requestWorkspaceVisit(target.id, from: source)
        if reason == "other app" {
            guard case .activated = request else {
                Issue.record("Unrelated apps must not block activation")
                return
            }
            #expect(f.system.applicationActivations == [target.processIdentifier])
            return
        }
        if case let .navigate(from, to, false) = request {
            #expect(from == origin && to == away)
        } else {
            Issue.record("Travel to the verified desktop should still be available")
        }
        #expect(f.system.applicationActivations.isEmpty)
        // Even an AX-backed target must not authorize a raise or a process activation on an incomplete list.
        let route = try #require(DesktopRoute(from: origin, to: away, observation: desktop))
        #expect(!f.model.requestDesktopActivation(route, choice: (target.id, source)))
        #expect(!f.model.requestDesktopActivation(route))
        f.system.pickerVisitSpaces = [target.id: away]
        #expect(!f.model.requestDesktopActivation(route))
        #expect(f.system.applicationActivations.isEmpty && f.system.raiseRequests.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: ["selected", "sibling", "missing sibling", "unknown desktop", "no focus", "new input",
                      "focus changed", "rebound", "moved", "minimized sibling", "sibling unminimized",
                      "minimized moved", "minimized rebound", "minimized unknown"])
    func remoteFallbackRequiresTheSelectedWindowAtDispatch(_ scenario: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0]
        let home = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        let origin = SavedLayoutDesktop(displayID: target.displayID, spaceID: home)
        var sibling = target
        sibling.id = .init(rawValue: "42:1:84")
        sibling.isMinimized = scenario.hasPrefix("minimized ") || scenario == "sibling unminimized"
        f.system.windows.append(sibling)
        f.system.focusedID = target.id
        f.system.frontmostOverride = 999
        var desktop = NativeDesktopObservation(currentSpaceByDisplay: [target.displayID: home],
            knownSpacesByDisplay: [target.displayID: [home, away]], windowMembership: [target.id: [away], sibling.id: [home]])
        desktop.desktopOrder[target.displayID] = [home, away]
        f.system.desktopObservation = desktop
        let source = try #require(f.model.observeWorkspace())
        let route = try #require(DesktopRoute(from: origin, to: away, observation: desktop))
        if scenario == "missing sibling" {
            f.system.windows.removeLast()
            f.system.omittedPickerProcesses = [target.processIdentifier]
        }
        if scenario == "unknown desktop" { f.system.desktopObservation?.windowMembership[sibling.id] = nil }
        if scenario == "sibling" || scenario == "missing sibling" { f.system.applicationFocusedID = sibling.id }
        if scenario == "no focus" { f.system.focusedWindowIsDesktop = true }
        var quiet = true
        f.system.beforeActivationCheck = { [weak system = f.system] in
            switch scenario {
            case "sibling unminimized": system?.windows[1].isMinimized = false
            case "minimized moved": system?.desktopObservation?.windowMembership[sibling.id] = [away]
            case "minimized rebound": system?.pickerReboundAt[sibling.id] = source.bindingRevision + 1
            case "minimized unknown": system?.desktopObservation?.windowMembership[sibling.id] = nil
            case "new input": quiet = false
            case "focus changed": system?.focusedID = sibling.id
            case "rebound": system?.pickerReboundAt[target.id] = source.bindingRevision + 1
            case "moved": system?.desktopObservation?.windowMembership[target.id] = [home]
            default: break
            }
        }
        let sent = f.model.requestDesktopActivation(route, choice: (target.id, source), allowed: { quiet })
        let expected = scenario == "selected" || scenario == "minimized sibling"
        #expect(sent == expected)
        #expect(f.system.applicationActivations == (expected ? [target.processIdentifier] : []))
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: ["window", "number"], [
        "intact", "target moved", "sibling moved", "lost membership", "target rebound", "sibling rebound",
        "foreground changed", "desktop changed", "input", "popup"
    ])
    func activationRechecksTheDestinationAtDispatch(_ entry: String, _ change: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0]
        let home = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        let origin = SavedLayoutDesktop(displayID: target.displayID, spaceID: home)
        var sibling = target
        sibling.id = .init(rawValue: "42:1:84")
        f.system.windows.append(sibling)
        var desktop = NativeDesktopObservation(currentSpaceByDisplay: [target.displayID: home],
            knownSpacesByDisplay: [target.displayID: [home, away]], windowMembership: [target.id: [away], sibling.id: [away]])
        desktop.desktopOrder[target.displayID] = [home, away]
        f.system.desktopObservation = desktop
        let source = try #require(f.model.observeWorkspace())
        let route = try #require(DesktopRoute(from: origin, to: away, observation: desktop))
        var quiet = true
        var checks = 0
        f.system.beforeActivationCheck = { [weak system = f.system] in
            checks += 1
            switch change {
            case "target moved": system?.desktopObservation?.windowMembership[target.id] = [home]
            case "sibling moved": system?.desktopObservation?.windowMembership[sibling.id] = [home]
            case "lost membership": system?.desktopObservation?.windowMembership[sibling.id] = nil
            case "target rebound": system?.pickerReboundAt[target.id] = source.bindingRevision + 1
            case "sibling rebound": system?.pickerReboundAt[sibling.id] = source.bindingRevision + 1
            case "foreground changed": system?.frontmostOverride = 999
            case "desktop changed": system?.desktopObservation?.currentSpaceByDisplay[target.displayID] = away
            case "input": quiet = false
            case "popup": system?.focusedWindowIsFallback = true
            default: break
            }
        }
        let expected = change == "intact"
        if entry == "window" {
            let request = f.model.requestWorkspaceVisit(target.id, from: source, stillRequested: { quiet })
            switch request {
            case .activated: #expect(expected)
            case .unavailable: #expect(!expected)
            case .navigate: Issue.record("A rejected dispatch cannot start another route")
            }
        } else {
            let sent = f.model.requestDesktopActivation(route, allowed: { quiet })
            #expect(sent == expected)
        }
        #expect(checks == 1)
        #expect(f.system.applicationActivations == (expected ? [target.processIdentifier] : []))
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func dockPreviewsHaveTheirOwnChoice() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let defaults = MemoryDefaults()
        let runtime = WorkspaceRuntime(model: f.model, defaults: defaults)
        defer { runtime.stop() }
        #expect(!runtime.hoverApps && !runtime.switching.dock)
        runtime.setDockHover(true)
        #expect(runtime.hoverApps && !runtime.switching.dock)
        let restored = WorkspaceRuntime(model: f.model, defaults: defaults)
        defer { restored.stop() }
        #expect(restored.hoverApps && !restored.switching.dock)
        restored.setDockHover(false)
        defaults.set(true, forKey: "BetterTileDockCompanion")
        let separate = WorkspaceRuntime(model: f.model, defaults: defaults)
        defer { separate.stop() }
        #expect(!separate.hoverApps && separate.switching.dock)
    }

    @Test func readinessLostAfterTheFirstTabReleasesTheGesture() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        defer { runtime.stop() }
        var installed: CommandTabTap?
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { installed = $0; return true })
        }
        runtime.chooseShortcut(.command)
        let tap = try #require(installed)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: 48))
        // The UI can become unavailable between acceptance and delivery.
        f.model.hasAccessibilityPermission = false
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(f.system.raiseRequests.isEmpty)
    }

    @Test func applyingALayoutLeavesTheEntireCommandChordToMacOSAndKeepsRegistration() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        defer { runtime.stop() }
        var installed: CommandTabTap?
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { installed = $0; return true })
        }
        runtime.chooseShortcut(.command)
        let tap = try #require(installed)
        let desktop = try #require(f.model.workspaceDesktop()?.0)
        try #require(f.model.applySavedLayoutAction(f.url.lastPathComponent, on: desktop))
        try #require(!f.model.workspaceAvailable)
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: 48))
        f.model.refreshSavedLayoutActions()
        #expect(runtime.trigger == .command && tap.isRunning)
        await f.finish()
        try #require(f.model.workspaceAvailable)
        #expect(!tap.consume(.keyDown, flags: [.maskCommand, .maskShift], keyCode: 48))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
    }

    @Test func recordingOrTemporarilyDisablingShortcutsRestoresTheChosenSwitcher() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        defer { runtime.stop() }
        var taps: [CommandTabTap] = []
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { taps.append($0); return true })
        }
        runtime.chooseShortcut(.command)
        try #require(runtime.trigger == .command)
        f.model.setShortcutCaptureActive(true)
        #expect(runtime.trigger == .off && runtime.switching.shortcut == .command)
        #expect(taps.allSatisfy { !$0.isRunning })
        f.model.setShortcutCaptureActive(false)
        #expect(runtime.trigger == .command)
        f.model.updateConfiguration { $0.keyboardShortcutsEnabled = false }
        #expect(runtime.trigger == .off)
        f.model.setShortcutCaptureActive(true)
        f.model.setShortcutCaptureActive(false)
        #expect(runtime.trigger == .off)
        f.model.updateConfiguration { $0.keyboardShortcutsEnabled = true }
        #expect(runtime.trigger == .command)
        #expect(taps.count == 3 && taps.filter(\.isRunning).count == 1)
        f.model.setShortcutCaptureActive(true)
        f.model.updateConfiguration {
            $0.layoutWheel.isEnabled = true
            $0.layoutWheel.triggers = LayoutWheelTriggers(modifiers: [.command, .shift])
        }
        f.model.setShortcutCaptureActive(false)
        #expect(runtime.shortcutConflict(.command))
        #expect(runtime.trigger == .off && taps.allSatisfy { !$0.isRunning })
        runtime.chooseShortcut(.off)
        f.model.setShortcutCaptureActive(true)
        f.model.setShortcutCaptureActive(false)
        #expect(runtime.trigger == .off && taps.allSatisfy { !$0.isRunning })
    }

    @Test func openingReadsOnceAndOnlyCommitRaisesTheChosenWindow() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var second = f.system.windows[0]
        second.id = .init(rawValue: "42:1:2")
        second.title = "Field guide"
        f.system.windows.append(second)
        f.system.desktopObservation?.windowMembership[second.id] = [.init(rawValue: 2)]
        let count = f.system.completeSweepCount
        let source = try #require(f.model.observeWorkspace())
        let rows = source.inventory.rows.map {
            WindowSwitcherRow(id: $0.id, appName: "Safari", title: $0.title, workspaceLabel: "Writing")
        }
        let session = WindowSwitcherSession(rows: rows, focusedID: source.focusedID) { id in
            if let id { #expect(f.model.focusWorkspaceWindow(id, from: source)) }
        }
        let focusReads = f.system.focusedWindowReadCount
        let snapshots = f.system.fullDisplayReadCount
        for _ in 0..<20 { session.move(.reverse); session.search("Field") }
        #expect(f.system.focusedWindowReadCount == focusReads)
        #expect(f.system.raiseRequests.isEmpty)
        session.commit()
        #expect(f.system.completeSweepCount == count + 1)
        #expect(f.system.fullDisplayReadCount == snapshots)
        #expect(f.system.raiseRequests.map(\.0) == [second.id])
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: WindowSwitcherAction.allCases)
    func windowActionTargetsOnlyTheClickedWindow(_ action: WindowSwitcherAction) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var second = f.system.windows[0]
        second.id = .init(rawValue: "42:1:2")
        f.system.windows.append(second)
        f.system.desktopObservation?.windowMembership[second.id] = [.init(rawValue: 2)]
        let source = try #require(f.model.observeWorkspace())
        let count = f.system.completeSweepCount
        let rows = WorkspaceRows(source, bindings: .init(), loadMetadata: false).rows
        #expect(rows.first(where: { $0.id == second.id })?.canCloseOrMinimize == true)
        let snapshots = f.system.fullDisplayReadCount
        #expect(f.model.performSwitcherAction(action, on: second.id, from: source))
        #expect(f.system.fullDisplayReadCount == snapshots)
        #expect(f.system.closeRequests == (action == .close ? [second.id] : []))
        #expect(f.system.windows.filter(\.isMinimized).map(\.id) == (action == .minimize ? [second.id] : []))
        #expect(f.system.completeSweepCount == count)
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
        // The app may still be asking about unsaved changes.
        #expect(f.system.windows.contains(where: { $0.id == second.id }))
    }

    @Test(arguments: WindowSwitcherAction.allCases)
    func dockActionRejectsReplacedCardsAndOptionClickThenTargetsOneRemoteSibling(_ action: WindowSwitcherAction) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let sibling = f.system.windows[0]
        var remote = sibling
        remote.id = WindowID(rawValue: "42:1:9")
        f.system.windows.append(remote)
        let here = NativeSpaceID(rawValue: 2), there = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[sibling.displayID] = [here, there]
        f.system.desktopObservation?.windowMembership[remote.id] = [there]
        let panels = WorkspacePanels(present: { _ in true }, switcherArea: { _ in nil }, observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels, secureInputEnabled: { false })
        defer { runtime.stop() }
        let dock = BTRect(x: 1200, y: 730, width: 600, height: 70)
        let area = try #require(DockPreviewArea(dock: dock, display: f.other))
        let app = try #require(remote.bundleIdentifier)
        func present() throws -> UInt64 {
            runtime.showAppPreview(app, in: area, anchor: dock.center, main: NSRect(x: 0, y: 0, width: 1000, height: 800))
            return try #require(runtime.drawerRows?.source.inventory.revision)
        }
        runtime.setIncludeOtherDesktops(false)
        let old = try present()
        #expect(f.system.lastPickerScope?.includeRemote == false && f.system.lastPickerScope?.app == app)
        #expect(!runtime.actOnDockWindow(action, id: remote.id, revision: old, modifiers: []))
        runtime.setIncludeOtherDesktops(true)
        let revision = try present()
        #expect(f.system.lastPickerScope?.includeRemote == true && f.system.lastPickerScope?.app == app)
        let sweeps = f.system.completeSweepCount
        #expect(!runtime.actOnDockWindow(action, id: remote.id, revision: old, modifiers: []))
        #expect(!runtime.actOnDockWindow(action, id: remote.id, revision: revision, modifiers: .option))
        #expect(!runtime.actOnDockWindow(action, id: .init(rawValue: "absent"), revision: revision, modifiers: []))
        #expect(f.system.remotePickerReads.isEmpty)
        let snapshots = f.system.fullDisplayReadCount
        #expect(runtime.actOnDockWindow(action, id: remote.id, revision: revision, modifiers: []))
        #expect(f.system.fullDisplayReadCount == snapshots)
        #expect(runtime.drawerRows == nil)
        #expect(!runtime.actOnDockWindow(action, id: remote.id, revision: revision, modifiers: []))
        #expect(f.system.closeRequests == (action == .close ? [remote.id] : []))
        #expect(f.system.windows.filter(\.isMinimized).map(\.id) == (action == .minimize ? [remote.id] : []))
        #expect(f.system.remotePickerReads == [remote.id] && f.system.windows.first == sibling)
        #expect(f.system.completeSweepCount == sweeps)
        #expect(f.system.raiseRequests.isEmpty && f.system.applicationActivations.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test func remoteThumbnailNeedsOneInactiveDesktopAndThePresentedWindowNumber() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let sibling = f.system.windows[0]
        var remote = sibling
        remote.id = WindowID(rawValue: "42:1:9")
        f.system.windows.append(remote)
        let here = NativeSpaceID(rawValue: 2), there = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[sibling.displayID] = [here, there]
        f.system.desktopObservation?.windowMembership[remote.id] = [there]
        let source = try #require(f.model.observeWorkspace())
        let suppressed = source.thumbnailTargets(for: [remote.id], includeRemote: false) { _, _, _ in
            Issue.record("No number lookup for an excluded desktop")
            return 77
        }
        #expect(suppressed.isEmpty)
        let targets = source.thumbnailTargets(for: [remote.id], includeRemote: true) { id, pid, revision in
            #expect(id == remote.id && pid == remote.processIdentifier && revision == source.bindingRevision)
            return 77
        }
        #expect(targets.count == 1 && targets[remote.id]?.number == 77 && targets[remote.id]?.otherDesktop == there)
        #expect(source.thumbnailTargets(for: [remote.id], includeRemote: true) { _, _, _ in nil }.isEmpty)
        // Losing Space evidence does not make this offscreen window visible.
        f.system.offscreenWindowIDs.insert(remote.id)
        f.system.desktopObservation?.windowMembership[remote.id] = []
        let unknown = try #require(f.model.observeWorkspace())
        #expect(unknown.thumbnailTargets(for: [remote.id], includeRemote: true) { _, _, _ in 77 }.isEmpty)
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: ["missing", "popup", "foreground", "owner", "hidden", "permission", "desktop",
                      "disconnected", "remoteDisconnected",
                      "remoteMoved", "remotePopup", "remoteUnknown", "remoteClosed", "remoteRelaunched",
                      "remoteFullScreen", "remoteMembershipLost", "remoteMinimized", "remoteBecameCurrent",
                      "rebound", "remoteRebound", "reboundDuringRead"])
    func windowActionsRefuseAnUnverifiedTarget(_ reason: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0]
        let home = NativeSpaceID(rawValue: 2)
        let away = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation = .init(currentSpaceByDisplay: [target.displayID: home],
            knownSpacesByDisplay: [target.displayID: [home, away]],
            windowMembership: [target.id: [reason.hasPrefix("remote") ? away : home]])
        let source = try #require(f.model.observeWorkspace())
        switch reason {
        case "missing": f.system.windows.removeAll()
        case "popup": f.system.transientPopupIDs.insert(target.id)
        case "foreground": f.system.frontmostOverride = target.processIdentifier + 100
        case "owner": f.system.windows[0].processIdentifier += 1
        case "hidden": f.system.windows[0].isMinimized = true
        case "permission": f.model.hasAccessibilityPermission = false
        case "desktop": f.system.desktopObservation?.currentSpaceByDisplay[target.displayID] = away
        case "disconnected", "remoteDisconnected": f.system.availableDisplays = [f.system.mainDisplay]
        case "remoteMoved": f.system.desktopObservation?.windowMembership[target.id] = [home]
        case "remotePopup": f.system.focusedWindowIsFallback = true
        case "remoteUnknown": f.system.focusedWindowIsUnknown = true
        case "remoteClosed": f.system.windows.removeAll()
        case "remoteRelaunched": f.system.windows[0].id = .init(rawValue: "42:2:1")
        case "remoteFullScreen": f.system.windows[0].isFullScreen = true
        case "remoteMembershipLost": f.system.desktopObservation?.windowMembership[target.id] = nil
        case "remoteMinimized": f.system.windows[0].isMinimized = true
        case "remoteBecameCurrent": f.system.desktopObservation?.currentSpaceByDisplay[target.displayID] = away
        case "rebound", "remoteRebound":
            f.system.pickerBindingRevision = 1
            f.system.pickerReboundAt[target.id] = 1
        case "reboundDuringRead":
            f.system.onWindowSnapshots = { [weak system = f.system] in
                system?.pickerBindingRevision = 1
                system?.pickerReboundAt[target.id] = 1
            }
        default: Issue.record("Unknown case")
        }
        let before = f.system.windows
        for action in WindowSwitcherAction.allCases {
            #expect(!f.model.performSwitcherAction(action, on: target.id, from: source))
        }
        #expect(f.system.windows == before)
        #expect(f.system.closeRequests.isEmpty && f.system.raiseRequests.isEmpty)
        #expect(f.system.applicationActivations.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func foregroundChangeOrPopupWhileBrowsingCancelsTheRaise() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0]
        let source = try #require(f.model.observeWorkspace())
        f.system.frontmostOverride = target.processIdentifier + 100
        #expect(!f.model.focusWorkspaceWindow(target.id, from: source))
        f.system.frontmostOverride = nil
        f.system.transientPopupIDs.insert(target.id)
        #expect(!f.model.focusWorkspaceWindow(target.id, from: source))
        #expect(f.system.raiseRequests.isEmpty)
    }

    @Test func permissionLossChangedOwnerOrLostObservationRejectTheOriginalChoice() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let source = try #require(f.model.observeWorkspace())
        let id = f.system.windows[0].id
        f.system.windows[0].processIdentifier += 1
        #expect(!f.model.focusWorkspaceWindow(id, from: source))
        f.system.windows[0].processIdentifier -= 1
        let desktop = f.system.desktopObservation
        f.system.desktopObservation = nil
        #expect(!f.model.focusWorkspaceWindow(id, from: source))
        f.system.desktopObservation = desktop
        f.model.hasAccessibilityPermission = false
        #expect(!f.model.focusWorkspaceWindow(id, from: source))
        #expect(f.model.observeWorkspace() == nil)
        #expect(f.system.raiseRequests.isEmpty)
    }

    @Test func staleDrawerCannotApplyOrFocusOnTheNextDesktop() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let source = try #require(f.model.observeWorkspace())
        let desktop = try #require(source.target)
        f.system.desktopObservation?.currentSpaceByDisplay[desktop.displayID] = .init(rawValue: 8)
        #expect(!f.model.applySavedLayoutAction(f.url.lastPathComponent, on: desktop))
        #expect(!f.model.focusWorkspaceWindow(f.system.windows[0].id, from: source))
        #expect(f.system.raiseRequests.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.model.savedLayoutApplier?.lastRun == nil)
    }

    @Test func unavailableInventoryNeverUsesRememberedWindows() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let first = try #require(f.model.observeWorkspace())
        f.system.failedVisibleWindowSweeps.insert(f.system.completeSweepCount + 1)
        #expect(f.model.observeWorkspace() == nil)
        f.system.windows = []
        let selected = try #require(first.inventory.rows.first)
        #expect(!f.model.focusWorkspaceWindow(selected.id, from: first))
        #expect(f.system.raiseRequests.isEmpty)
    }
}

extension LiveWorkspaceTests {
    @Test func queuedApplyRejectsSpaceChangeDuringPreparation() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let applier = try #require(f.model.savedLayoutApplier)
        let desktop = try #require(f.model.workspaceDesktop()?.0)
        applier.prepareAppGroups = {
            let other = NativeSpaceID(rawValue: 9)
            f.system.desktopObservation?.currentSpaceByDisplay[desktop.displayID] = other
            f.system.desktopObservation?.knownSpacesByDisplay[desktop.displayID] = [desktop.spaceID, other]
            f.system.desktopObservation?.windowMembership[f.system.windows[0].id] = [other]
        }
        #expect(f.model.applySavedLayoutAction(f.url.lastPathComponent, on: desktop))
        await f.finish()
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.raiseRequests.isEmpty)
    }

    @Test func recoveryUsesNewIdentityWithoutEditingTheLibrary() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Research", to: desktop, observation: observation)
        let owner = try #require(assigned)
        let old = f.system.windows[0]
        let before = try f.files.read(f.url)
        #expect(runtime.remember(owner, on: desktop))
        f.system.windows[0].id = .init(rawValue: "42:2:1")
        f.system.windows[0].frame = .init(x: 1000, y: 0, width: 400, height: 340)
        f.system.desktopObservation?.windowMembership = [f.system.windows[0].id: [desktop.spaceID]]
        #expect(runtime.restore(owner, on: desktop))
        await f.finish()
        #expect(f.system.windows[0].frame == old.frame, "Apply failed \(f.model.savedLayoutApplier?.message ?? "unavailable")")
        #expect(f.system.frameWriteCounts[old.id] == nil)
        #expect(try f.files.read(f.url) == before)
    }

}

extension LiveWorkspaceTests {
    @Test func restartPreservesOnlyOptedInDataAndRequiresPairingBeforeRestore() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let defaults = MemoryDefaults()
        let url = f.root.appendingPathComponent("Workspaces.json")
        func launch() -> WorkspaceRuntime {
            WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        }
        let runtime = launch()
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Writing", to: desktop, observation: observation)
        let id = try #require(assigned)
        let file = f.url.lastPathComponent
        let changed = runtime.bindings.setDefault(file, for: id, library: [file])
        #expect(changed)
        #expect(runtime.remember(id, on: desktop))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(runtime.setPersistence(true))
        runtime.bindings.setSignInReminder(true, for: id)
        #expect(runtime.saveWorkspaces())
        let restored = launch()
        #expect(restored.keepsWorkspaces)
        #expect(restored.bindings.catalog.entries.first?.defaultLayoutFile == file)
        #expect(restored.bindings.catalog.entries.first?.remindAtSignIn == true)
        #expect(restored.bindings.desktop(for: id) == nil)
        #expect(!restored.restore(id, on: desktop))
        #expect(f.system.frameWriteCounts.isEmpty)
        let rebound = restored.bindings.rebind(id, to: desktop, observation: observation)
        #expect(rebound)
        #expect(restored.restore(id, on: desktop))
        await f.finish()
        #expect(restored.setPersistence(false))
        #expect(launch().bindings.catalog.entries.isEmpty)
        #expect(WorkspaceStore(url: url).load().isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.url.path))
    }

    @Test(arguments: ["same", "changed", "unreadable", "revoked", "revoked and changed"])
    func wakeOnlyResumesTheSameVerifiedDesktop(_ condition: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Research", to: desktop, observation: observation)
        let id = try #require(assigned)
        let start = f.system.completeSweepCount
        f.model.workspaceInterrupted?(true)
        f.model.workspaceInterrupted?(true)
        #expect(runtime.bindings.desktop(for: id) == nil)
        switch condition {
        case "changed", "revoked and changed":
            let replacement = NativeSpaceID(rawValue: 4)
            f.system.desktopObservation?.knownSpacesByDisplay[desktop.displayID] = [replacement]
            f.system.desktopObservation?.currentSpaceByDisplay[desktop.displayID] = replacement
        case "unreadable": f.system.desktopObservation = nil
        default: break
        }
        if condition.hasPrefix("revoked") {
            // The pairing returns with access only for the same desktops.
            f.model.hasAccessibilityPermission = false
            f.model.workspaceInterrupted?(true)
            f.model.hasAccessibilityPermission = true
        }
        f.model.workspaceResumed?()
        f.system.desktopObservation = observation
        f.model.workspaceResumed?()
        #expect(runtime.bindings.desktop(for: id) == (["same", "revoked"].contains(condition) ? desktop : nil))
        #expect(runtime.bindings.catalog.entries.first?.name == "Research")
        #expect(f.system.completeSweepCount == start)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: ["unchanged", "foreground", "reordered", "moved", "popup"])
    func stalledActivationCanVisitOnceOnlyWithTheSameWindowAndDesktop(_ change: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0]
        let home = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation = .init(currentSpaceByDisplay: [target.displayID: home],
            knownSpacesByDisplay: [target.displayID: [home, away]], windowMembership: [target.id: [away]])
        f.system.desktopObservation?.desktopOrder[target.displayID] = [home, away]
        let source = try #require(f.model.observeWorkspace())
        guard case let .activated(baseline) = f.model.requestWorkspaceVisit(target.id, from: source) else {
            Issue.record("Expected an initial activation")
            return
        }
        switch change {
        case "foreground": f.system.frontmostOverride = 208
        case "reordered": f.system.desktopObservation?.desktopOrder[target.displayID] = [away, home]
        case "moved": f.system.desktopObservation?.windowMembership[target.id] = [home]
        case "popup": f.system.transientPopupIDs.insert(target.id)
        default: break
        }
        switch f.model.requestWorkspaceVisit(target.id, from: baseline, afterActivation: true) {
        case let .navigate(origin, space, true):
            #expect(change == "unchanged" && origin.spaceID == home && space == away)
        case .unavailable: #expect(change != "unchanged")
        case .activated, .navigate: Issue.record("Retried an application activation")
        }
        #expect(f.system.applicationActivations == [target.processIdentifier])
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: ["presented", "reading", "unrelated"])
    func aSwitcherPickRechecksThePresentedNumberBeforeRaising(_ change: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0].id
        let source = try #require(f.model.observeWorkspace())
        f.system.pickerBindingRevision = source.bindingRevision + 1
        if change == "presented" { f.system.pickerReboundAt[target] = f.system.pickerBindingRevision }
        let reached = f.model.focusWorkspaceWindow(target, from: source) {
            if change == "reading" { f.system.pickerReboundAt[target] = f.system.pickerBindingRevision }
            return true
        }
        #expect(reached == (change == "unrelated"))
        #expect(f.system.raiseRequests.map(\.0) == (change == "unrelated" ? [target] : []))
    }

    @Test(arguments: ["before activation", "on arrival", "already focused"])
    func aRemotePickNeverPromotesAReplacementWindow(_ change: String) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let display = system.mainDisplay.id
        let home = NativeSpaceID(rawValue: 10), away = NativeSpaceID(rawValue: 11)
        let target = system.windows[0].id
        system.desktopObservation = .init(currentSpaceByDisplay: [display: home],
            knownSpacesByDisplay: [display: [home, away]], windowMembership: [target: [away]])
        system.desktopObservation?.desktopOrder[display] = [home, away]
        let model = makeModel(system: system)
        defer { model.shutdown() }
        let source = try #require(model.observeWorkspace())
        func rebind() {
            system.pickerBindingRevision = source.bindingRevision + 1
            system.pickerReboundAt[target] = system.pickerBindingRevision
        }
        if change == "before activation" {
            rebind()
            if case .unavailable = model.requestWorkspaceVisit(target, from: source) {} else {
                Issue.record("Activation must not follow a rebound identity")
            }
            #expect(system.applicationActivations.isEmpty)
            return
        }
        guard case let .activated(baseline) = model.requestWorkspaceVisit(target, from: source) else {
            Issue.record("Expected one remote app"); return
        }
        rebind()
        system.desktopObservation?.currentSpaceByDisplay[display] = away
        system.focusedID = change == "already focused" ? target : nil
        model.beginActiveSpaceStabilization()
        await system.advance(by: .milliseconds(350))
        try #require(await system.waitFor { !model.isStabilizingSpace })
        #expect(model.verifyWorkspaceVisit(target, from: baseline) == .cancelled)
        #expect(system.raiseRequests.isEmpty)
    }

    @Test func arrivalWaitsForTheExactWindowWithoutRaisingItsSibling() async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let display = system.mainDisplay.id
        let home = NativeSpaceID(rawValue: 10), away = NativeSpaceID(rawValue: 11)
        let target = system.windows[0]
        var sibling = target
        sibling.id = .init(rawValue: "42:1:20")
        system.windows.append(sibling)
        system.focusedID = sibling.id
        system.desktopObservation = .init(currentSpaceByDisplay: [display: home],
            knownSpacesByDisplay: [display: [home, away]], windowMembership: [target.id: [away], sibling.id: [away]])
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.configuration.defaultLayoutMode = .manual
        let source = try #require(model.observeWorkspace())
        system.windows = [sibling]
        system.desktopObservation?.currentSpaceByDisplay[display] = away
        model.beginActiveSpaceStabilization()
        await system.advance(by: .milliseconds(350))
        try #require(await system.waitFor { !model.isStabilizingSpace })
        #expect(model.verifyWorkspaceVisit(target.id, from: source, navigated: true) == .waiting)
        #expect(system.raiseRequests.isEmpty)
        system.windows.append(target)
        let reads = system.windowSnapshotRequests.count
        let interrupted = model.verifyWorkspaceVisit(target.id, from: source, navigated: true) {
            // Simulate user input while the final targeted AX read was in flight.
            system.windowSnapshotRequests.count == reads
        }
        #expect(interrupted == .cancelled)
        #expect(system.raiseRequests.isEmpty)
        #expect(model.verifyWorkspaceVisit(target.id, from: source, navigated: true) == .arrived)
        #expect(system.raiseRequests.map(\.0) == [target.id])
        #expect(system.frameWriteCounts.isEmpty)
    }

}

extension LiveWorkspaceTests {
}

extension LiveWorkspaceTests {
    @Test func reviewRequiresDistinctCurrentWindowsAndRechecksAfterTheSheet() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Desk", to: desktop, observation: observation)
        let id = try #require(assigned)
        var second = f.system.windows[0]
        second.id = .init(rawValue: "42:1:2")
        second.frame = .init(x: 1600, y: 0, width: 350, height: 400)
        f.system.windows.append(second)
        f.system.desktopObservation?.windowMembership[second.id] = [desktop.spaceID]
        #expect(runtime.remember(id, on: desktop))
        let a = WindowID(rawValue: "42:2:1")
        let b = WindowID(rawValue: "42:2:2")
        f.system.windows[0].id = a
        f.system.windows[1].id = b
        f.system.desktopObservation?.windowMembership = [a: [desktop.spaceID], b: [desktop.spaceID]]
        var reviews = 0
        let cancel = runtime.restore(id, on: desktop, review: { _, candidates in
            reviews += 1
            #expect(candidates.count == 2)
            return nil
        })
        #expect(cancel && reviews == 1)
        #expect(!runtime.restore(id, on: desktop, choices: ["slot-1": a, "slot-2": a]))
        let frame = f.system.windows[0].frame
        let moved = runtime.restore(id, on: desktop, review: { _, _ in
            f.system.windows[0].frame = .init(x: 1020, y: 40, width: 380, height: 310)
            return ["slot-1": b, "slot-2": a]
        })
        #expect(!moved)
        if moved { await f.finish() }
        #expect(f.system.frameWriteCounts.isEmpty)
        f.system.windows[0].frame = frame
        let stale = runtime.restore(id, on: desktop, review: { _, _ in
            f.system.desktopObservation?.currentSpaceByDisplay[desktop.displayID] = .init(rawValue: 8)
            return ["slot-1": b, "slot-2": a]
        })
        #expect(!stale)
        #expect(f.system.frameWriteCounts.isEmpty)
        f.system.desktopObservation?.currentSpaceByDisplay[desktop.displayID] = desktop.spaceID
        let valid = runtime.restore(id, on: desktop, review: { _, _ in ["slot-1": b, "slot-2": a] })
        #expect(valid)
        await f.finish()
        #expect(f.model.savedLayoutApplier?.lastPlan?.assignments == ["slot-1": b, "slot-2": a])
    }
}

extension LiveWorkspaceTests {
}

extension LiveWorkspaceTests {
}

extension LiveWorkspaceTests {
    @Test func preparingAReservedPositionSurvivesRestartWithoutAVisitOrApply() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let defaults = MemoryDefaults()
        let url = f.root.appendingPathComponent("Workspaces.json")
        let uuid = UUID()
        let index = try #require(f.system.availableDisplays.firstIndex(where: { $0.id == f.other.id }))
        f.system.availableDisplays[index].persistentIdentifier = uuid.uuidString
        func launch() -> WorkspaceRuntime {
            WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        }
        let original = launch()
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = original.bindings.assign(name: "Writing", to: desktop, observation: observation)
        let id = try #require(assigned)
        #expect(original.setPersistence(true))
        #expect(original.setReservation(.init(display: uuid, position: 2), for: id))
        let restored = launch()
        restored.reviewLaunch(launchedAtLogin: false)
        #expect(restored.bindings.desktop(for: id) == nil)
        let target = NativeSpaceID(rawValue: 65)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [desktop.spaceID, target]
        await restored.prepareReservedWorkspaces()
        #expect(restored.bindings.desktop(for: id) == nil)
        f.system.desktopObservation?.desktopOrder[f.other.id] = [desktop.spaceID, target]
        await restored.prepareReservedWorkspaces()
        #expect(restored.bindings.desktop(for: id)?.spaceID == target)
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(f.system.raiseRequests.isEmpty)
        #expect(restored.setReservation(nil, for: id))
        let stopped = launch()
        await stopped.prepareReservedWorkspaces()
        #expect(stopped.bindings.desktop(for: id) == nil)
    }

    private func addMainWindow(to system: FakeAppWindowSystem) -> WindowSnapshot {
        var main = system.windows[0]
        main.id = .init(rawValue: "42:1:2")
        main.displayID = system.mainDisplay.id
        main.frame = .init(x: 100, y: 80, width: 400, height: 400)
        system.windows.append(main)
        system.desktopObservation?.windowMembership[main.id] = [.init(rawValue: 1)]
        return main
    }

    @Test(arguments: [false, true], [false, true])
    func automaticMemoryFollowsChangedWindowsAcrossDisplays(changeBoth: Bool, loseOwnership: Bool) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let url = f.root.appendingPathComponent("Workspaces.json")
        let runtime = WorkspaceRuntime(model: f.model, store: WorkspaceStore(url: url))
        let system = f.system
        let main = addMainWindow(to: system)
        for window in system.windows {
            system.focusedID = window.id
            let settings = try #require(runtime.continuitySettings(on: window.displayID))
            settings.keep = true
            settings.follow = true
            #expect(runtime.saveContinuity(settings, name: window.displayID.rawValue, defaultFile: nil) == nil)
        }

        let event = try #require(system.eventHandler)
        let resized = system.windows[0]
        system.focusedID = resized.id
        system.windows[0].frame.size.width = 500
        system.windows[1].frame.size.width = 750
        let before = system.completeSweepCount
        for _ in 0..<20 {
            event(.init(kind: .resized, windowID: resized.id, processIdentifier: resized.processIdentifier))
        }
        // Focus changes before the debounce fires. Only a geometry event
        // from the main display should let it update its own checkpoint.
        system.focusedID = main.id
        if changeBoth {
            event(.init(kind: .moved, windowID: main.id, processIdentifier: main.processIdentifier))
        }
        if loseOwnership { system.desktopObservation?.windowMembership[resized.id] = nil }
        #expect(system.completeSweepCount == before)
        let reads = system.focusedWindowReadCount
        runtime.finishBeforeQuit()
        #expect(system.focusedWindowReadCount == reads)
        #expect(system.completeSweepCount == before + 1)
        let records = WorkspaceStore(url: url).load()
        func width(_ display: DisplayID) -> Double? {
            records.first { $0.name == display.rawValue }?.checkpoint?.windows.first?.rect.width
        }
        #expect(width(f.other.id) == (loseOwnership ? 0.6 : 0.5))
        #expect(width(main.displayID) == (changeBoth ? 0.75 : 0.4))
        #expect(system.frameWriteCounts.isEmpty)
        #expect(system.raiseRequests.isEmpty)
    }

    @Test func aLongDragOnAnUntrackedDisplayDefersThePendingCheckpoint() async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let f = try SavedLayoutActionFixture(system: system)
        defer { f.close() }
        let url = f.root.appendingPathComponent("Workspaces.json")
        let runtime = WorkspaceRuntime(model: f.model, store: WorkspaceStore(url: url))
        defer { runtime.stop() }
        let main = addMainWindow(to: system)
        system.focusedID = system.windows[0].id
        let settings = try #require(runtime.continuitySettings(on: f.other.id))
        settings.keep = true
        settings.follow = true
        try #require(runtime.saveContinuity(settings, name: "Writing", defaultFile: nil) == nil)

        let applier = try #require(f.model.savedLayoutApplier)
        let snapshot = applier.snapshot
        var captures = 0
        applier.snapshot = { captures += 1; return try snapshot() }
        system.windows[0].frame.size.width = 500
        f.model.workspaceGeometryChanged?(system.windows[0].id)
        await system.advance(by: .milliseconds(300))
        system.focusedID = main.id
        let drag = f.model.dragSnapForTesting
        drag.primaryButtonIsPressed = { true }
        drag.beginExposedWindowDrag(with: main)
        f.model.workspaceGeometryChanged?(main.id)
        try #require(!f.model.canRememberWorkspaceChanges)
        await system.advance(by: .seconds(2))
        #expect(captures == 0)
        drag.primaryButtonIsPressed = { false }
        drag.cancel()
        await system.advance(by: .milliseconds(799))
        #expect(captures == 0)
        await system.advance(by: .seconds(1))
        #expect(captures == 1)
        let saved = WorkspaceStore(url: url).load()
        #expect(saved.count == 1)
        #expect(saved.first?.checkpoint?.windows.first?.rect.width == 0.5)
        #expect(system.frameWriteCounts.isEmpty)
        #expect(system.raiseRequests.isEmpty)
    }

    /// Turn on automatic arrangement updates for the current desktop.
    private func follow(_ f: SavedLayoutActionFixture, in runtime: WorkspaceRuntime) throws -> (WorkspaceID, SavedLayoutDesktop) {
        let draft = try #require(runtime.continuitySettings(on: f.other.id))
        draft.follow = true
        try #require(runtime.saveContinuity(draft, name: "Writing", defaultFile: nil) == nil)
        return (try #require(runtime.bindings.entry(for: draft.desktop)?.id), draft.desktop)
    }

    @Test func unrelatedWindowsAndInterruptionsCannotUpdateACheckpoint() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        defer { runtime.stop() }
        let (id, desktop) = try follow(f, in: runtime)
        let sweeps = f.system.completeSweepCount
        let event = try #require(f.system.eventHandler)
        let tracked = f.system.windows[0]
        event(.init(kind: .resized, windowID: nil, processIdentifier: tracked.processIdentifier))
        event(.init(kind: .moved, windowID: .init(rawValue: "untracked"), processIdentifier: tracked.processIdentifier))
        runtime.captureSettledChanges()
        #expect(f.system.completeSweepCount == sweeps)

        event(.init(kind: .moved, windowID: tracked.id, processIdentifier: tracked.processIdentifier))
        f.model.workspaceInterrupted?(false)
        runtime.captureSettledChanges()
        #expect(f.system.completeSweepCount == sweeps)

        runtime.stop(preservingDesktops: true)
        #expect(runtime.bindings.desktop(for: id) == nil)
        f.model.workspaceGeometryChanged?(tracked.id)
        runtime.captureSettledChanges()
        #expect(f.system.completeSweepCount == sweeps)
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test func failedAutomaticSavePreservesThePriorArrangementAndExternalEdit() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let url = f.root.appendingPathComponent("Workspaces.json")
        let store = WorkspaceStore(url: url)
        let runtime = WorkspaceRuntime(model: f.model, store: store)
        defer { runtime.stop() }
        let draft = try #require(runtime.continuitySettings(on: f.other.id))
        draft.keep = true
        draft.follow = true
        #expect(runtime.saveContinuity(draft, name: "Writing", defaultFile: nil) == nil)
        let id = try #require(runtime.bindings.entry(for: draft.desktop)?.id)
        let window = f.system.windows[0]
        f.system.windows[0].frame.size.width = 300
        f.model.workspaceGeometryChanged?(window.id)
        let external = try Data(contentsOf: url) + Data([0x0a])
        try external.write(to: url, options: .atomic)
        runtime.captureSettledChanges()
        #expect(store.problem != nil)
        #expect(try Data(contentsOf: url) == external)
        #expect(runtime.restore(id, on: draft.desktop))
        await f.finish()
        #expect(f.system.windows[0].frame == window.frame)
    }

    @Test func automaticMemoryTracksChangesButKeepsLastGoodGeometryOnReplacement() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (id, desktop) = try follow(f, in: runtime)
        let wanted = BTRect(x: 1080, y: 40, width: 520, height: 560)
        f.system.windows[0].frame = wanted
        f.model.workspaceGeometryChanged?(f.system.windows[0].id)
        runtime.captureSettledChanges()
        f.system.windows[0].id = .init(rawValue: "42:8:9")
        f.system.windows[0].frame = .init(x: 1000, y: 0, width: 300, height: 300)
        f.system.desktopObservation?.windowMembership = [f.system.windows[0].id: [desktop.spaceID]]
        f.model.workspaceGeometryChanged?(f.system.windows[0].id)
        runtime.captureSettledChanges()
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(runtime.restore(id, on: desktop))
        await f.finish()
        #expect(f.system.windows[0].frame == wanted)
        let updated = BTRect(x: 1100, y: 90, width: 400, height: 450)
        f.system.windows[0].frame = updated
        f.model.workspaceGeometryChanged?(f.system.windows[0].id)
        runtime.captureSettledChanges()
        f.system.windows[0].frame = wanted
        #expect(runtime.restore(id, on: desktop))
        await f.finish()
        #expect(f.system.windows[0].frame == updated)
    }
}

extension LiveWorkspaceTests {
    @Test func cancelledRestoreCannotReplaceTheCheckpointWithUnrestoredWindows() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (id, desktop) = try follow(f, in: runtime)
        let wanted = f.system.windows[0].frame
        f.system.windows[0].id = .init(rawValue: "42:8:5")
        f.system.desktopObservation?.windowMembership = [f.system.windows[0].id: [desktop.spaceID]]
        f.system.windows[0].frame = .init(x: 1050, y: 20, width: 390, height: 315)
        #expect(runtime.restore(id, on: desktop))
        f.model.savedLayoutApplier?.cancel()
        await f.finish()
        f.model.workspaceGeometryChanged?(f.system.windows[0].id)
        runtime.captureSettledChanges()
        #expect(runtime.restore(id, on: desktop))
        await f.finish()
        #expect(f.system.windows[0].frame == wanted)
    }
}

extension LiveWorkspaceTests {
    @Test func visualPreferencesPersistIndependentlyWithoutStartingCaptureOrShortcuts() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let defaults = MemoryDefaults()
        let reads = f.system.completeSweepCount
        let first = WorkspaceRuntime(model: f.model, defaults: defaults)
        #expect(first.switching.switcherStyle == .grid && first.switching.previewAxis == .horizontal)
        #expect(first.switching.matchDockSize && first.switching.customThickness == nil)
        #expect(first.switching.barFinish == .clear)
        first.setBarSize(.small)
        first.setMatchDockSize(false)
        first.setBarFinish(.regular)
        first.setSwitcherSize(.large)
        #expect(first.switching.previewStyle == .regular)
        first.setPreviewSize(.small)
        first.setPreviewStyle(.compact)
        first.setSwitcherStyle(.grid)
        #expect(first.switching.previewAxis == .horizontal)
        first.setDockPreviewAxis(.vertical)
        let second = WorkspaceRuntime(model: f.model, defaults: defaults)
        #expect(second.switching.switcherStyle == .grid && second.switching.previewAxis == .vertical)
        #expect(second.switching.switcherSize == .large && second.switching.previewSize == .small)
        #expect(!second.switching.matchDockSize && second.switching.customThickness == SwitchingSize.small.barThickness)
        #expect(second.switching.barFinish == .regular)
        #expect(second.switching.previewStyle == .compact)
        second.setMatchDockSize(true)
        second.setSwitcherStyle(.list)
        #expect(second.switching.previewAxis == .vertical)
        defaults.set("future", forKey: "BetterTileWindowSwitcherStyle")
        defaults.set("future", forKey: "BetterTileDockPreviewAxis")
        defaults.set("future", forKey: "BetterTileWindowSwitcherSize")
        defaults.set("future", forKey: "BetterTileDockPreviewSize")
        defaults.set("future", forKey: "BetterTileDockPreviewStyle")
        defaults.set("future", forKey: "BetterTileDesktopBarFinish")
        let third = WorkspaceRuntime(model: f.model, defaults: defaults)
        #expect(third.switching.switcherSize == .medium && third.switching.previewSize == .medium)
        #expect(third.switching.previewStyle == .regular)
        #expect(third.switching.matchDockSize && third.switching.barSize == .small && third.switching.barFinish == .clear)
        #expect(third.switching.switcherStyle == .grid && third.switching.previewAxis == .horizontal)
        #expect(!third.switching.dock && third.trigger == .off && !f.model.windowPreviews.requested)
        #expect(f.system.completeSweepCount == reads)
    }
}

/// A remote pick can arrive as a hidden member of a Tabbed group. The
/// selection is then a placement that can still settle late, roll back or
/// leave keyboard focus elsewhere. The visit must not report arrival, or
/// show its halo, until the exact window is selected and has native focus.
/// Polling during the placement must not dispatch a second selection.
extension LiveWorkspaceTests {
    @Test(arguments: ["delayed", "rejected", "rollback", "focus", "input", "input on raise",
                      "rebound", "new selection"])
    func aVisitToAHiddenTabArrivesOnlyAfterTheSelectionSettlesWithFocus(_ scenario: String) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let display = system.mainDisplay.id
        let group = NativeSpaceID(rawValue: 10), start = NativeSpaceID(rawValue: 11)
        func window(_ name: String, _ pid: Int32) -> WindowSnapshot {
            WindowSnapshot(id: .init(rawValue: name), processIdentifier: pid, bundleIdentifier: "com.example.\(name)",
                title: name, frame: BTRect(x: 100, y: 100, width: 400, height: 300), displayID: display,
                constraints: .init(minimumSize: .init(width: 120, height: 80), minimumSizeSource: .hint))
        }
        let shown = window("visit-shown", 410), target = window("visit-target", 411)
        let other = window("visit-other", 610)
        system.windows = [shown, target]
        system.focusedID = shown.id
        system.windowNumberMap = [shown.id: 91, target.id: 92, other.id: 93]
        system.desktopObservation = .init(currentSpaceByDisplay: [display: group],
            knownSpacesByDisplay: [display: [group, start]],
            windowMembership: [shown.id: [group], target.id: [group], other.id: [start]])
        system.desktopObservation?.desktopOrder[display] = [group, start]
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.configuration.defaultLayoutMode = .manual
        model.configuration.focusHalo = .afterActions
        let halo = RecordingHaloPresenter()
        model.focusHaloPresenterFactory = { halo }
        func settle() async throws {
            await system.advance(by: .milliseconds(350))
            try #require(await system.waitFor {
                !model.isStabilizingSpace && !model.hasPendingTabbedPlacement && model.windowEventTask == nil
            })
            await system.join(model.tabbedFocusTask)
            // Give a continuation that the placement resumed one main-queue turn.
            for _ in 0..<3 {
                await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            }
        }

        // One pane shows `shown` over the hidden `target` on the group desktop.
        model.setActiveMode(.tabbed)
        try await settle()
        try #require(model.activeTabbedState?.windowIDs == Set([shown.id, target.id]))
        try #require(model.activeTabbedState?.hiddenWindowIDs == Set([target.id]))

        // Leave for a Manual desktop. Accessibility lists only its window.
        system.windows = [other]
        system.focusedID = other.id
        system.desktopObservation?.currentSpaceByDisplay[display] = start
        model.beginActiveSpaceStabilization()
        try await settle()
        try #require(model.activeTabbedState == nil)

        // The switcher presents the group members as remote windows.
        system.windows = [other, shown, target]
        let source = try #require(model.observeWorkspace())
        try #require(source.inventory.rows.first { $0.id == target.id }?.location == .remote)

        // A verified navigation reaches the group desktop. macOS gives focus
        // to the group's selected window, not to the requested hidden tab.
        system.windows = [shown, target]
        system.focusedID = shown.id
        system.desktopObservation?.currentSpaceByDisplay[display] = group
        model.beginActiveSpaceStabilization()
        try await settle()
        try #require(model.activeTabbedState?.hiddenWindowIDs == Set([target.id]))
        #expect(halo.shown.isEmpty)

        // Activation requests no longer move keyboard focus by themselves.
        system.acceptsFocusRequests = false
        var inputArrived = false
        switch scenario {
        case "input on raise": system.onRaise = { inputArrived = true }
        case "rejected": system.failingRaiseWindowIDs = [target.id]
        case "rollback":
            // The early raise succeeds. The verified placement then cannot order the tab.
            system.onRaise = { [unowned system] in system.failingRaiseWindowIDs.insert(target.id) }
        default: break
        }
        defer { system.onRaise = nil }
        let check = WorkspaceVisitCheck()
        func poll() -> BetterTileModel.VisitStatus {
            model.verifyWorkspaceVisit(target.id, from: source, navigated: true,
                                       check: check, stillRequested: { !inputArrived })
        }

        // The first poll dispatches the selection. Its placement and the
        // focus are both unproven, so the visit cannot have arrived yet.
        let first = poll()
        #expect(first != .arrived, "A dispatched Tabbed selection is not an arrival")
        #expect(first != .cancelled)
        #expect(model.hasPendingTabbedPlacement)
        #expect(halo.shown.isEmpty)

        // Late focus can reach the window while the placement still runs.
        if ["delayed", "input", "input on raise", "rebound", "new selection"].contains(scenario) {
            system.focusedID = target.id
        }
        // A poll during the placement waits. It neither selects nor raises again.
        let raises = system.raiseRequests.count
        let pending = poll()
        #expect(pending != .arrived, "An unsettled Tabbed placement is not an arrival")
        #expect(pending == (inputArrived ? .cancelled : .confirmingFocus))
        #expect(system.raiseRequests.count == raises)
        #expect(halo.shown.isEmpty)

        // New input retires the request while the placement settles.
        if scenario == "input" { inputArrived = true }
        if scenario == "rebound" { system.pickerReboundAt[target.id] = source.bindingRevision + 1 }
        try await settle()
        if inputArrived || scenario == "rebound" {
            #expect(system.raiseRequests.count == raises)
        }
        if scenario == "new selection" {
            // A new choice can end on the same tab before the next poll.
            // It did not finish the original visit.
            system.acceptsFocusRequests = true
            for window in [shown, target] {
                model.performTabbed(.select(window.id))
                try await settle()
                try #require(model.activeTabbedState?.selectedWindowIDs.contains(window.id) == true)
            }
        }
        let completedRaises = system.raiseRequests.count
        let final = poll()
        #expect(system.raiseRequests.count == completedRaises)
        // No later poll dispatches a duplicate selection.
        #expect(!model.hasPendingTabbedPlacement)
        let state = try #require(model.activeTabbedState)
        switch scenario {
        case "delayed":
            #expect(state.selectedWindowIDs.contains(target.id))
            #expect(final == .arrived)
            #expect(halo.shown.map(\.windowID) == [target.id])
        case "rebound":
            #expect(state.selectedWindowIDs.contains(shown.id))
            #expect(final == .cancelled)
            #expect(halo.shown.isEmpty)
        case "rejected", "rollback":
            // Tabbed refused the selection and restored `shown`.
            #expect(state.selectedWindowIDs.contains(shown.id))
            #expect(state.hiddenWindowIDs.contains(target.id))
            #expect(model.statusMessage != nil)
            #expect(final == .cancelled)
            #expect(halo.shown.isEmpty)
        case "focus":
            // The tab is selected, but macOS never gave it keyboard focus.
            #expect(state.selectedWindowIDs.contains(target.id))
            #expect(system.focusedID == shown.id)
            #expect(final == .confirmingFocus || final == .cancelled)
            #expect(halo.shown.isEmpty)
        default:
            #expect(state.selectedWindowIDs.contains(target.id))
            #expect(final == .cancelled)
            #expect(halo.shown.isEmpty, "A superseded visit cannot show the halo")
        }
    }
}

