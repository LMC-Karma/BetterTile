// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Foundation
import BetterTileCore
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct LiveWorkspaceTests {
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

    @Test func focusEventSharesOneDisplayReadAndKeepsThePreviousWindowAheadOfItsSiblings() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let first = f.system.windows[0]
        for sequence in 2...3 {
            var sibling = first
            sibling.id = .init(rawValue: "42:1:\(sequence)")
            f.system.windows.append(sibling)
            f.system.desktopObservation?.windowMembership[sibling.id] = [.init(rawValue: 2)]
        }
        let previous = f.system.windows[2]
        f.system.focusedID = previous.id
        var displayReads = 0
        f.system.onDisplays = { displayReads += 1 }
        f.system.eventHandler?(.init(kind: .focused, windowID: previous.id, processIdentifier: previous.processIdentifier))
        f.system.onDisplays = nil
        #expect(displayReads == 1)
        #expect(f.model.savedLayoutActionTargetName == "Studio")
        f.system.focusedID = first.id
        let observation = try #require(f.model.observeWorkspace())
        #expect(observation.inventory.rows.map(\.id) == [first.id, previous.id, f.system.windows[1].id])
        var labels: [DisplayID] = []
        let name = savedLayoutDisplayName(f.other.id, among: f.system.availableDisplays) { id in
            labels.append(id)
            return nil
        }
        #expect(name == "Display 2" && labels == [f.other.id])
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
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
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

    @Test func emptyAppHoverIsQuietAndMinimizedWindowsHaveAnExplicitAction() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var presented = 0
        let panels = WorkspacePanels(present: { _ in presented += 1; return true },
                                     switcherArea: { _ in nil }, observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
        defer { runtime.stop() }
        let dock = BTRect(x: 1200, y: 730, width: 600, height: 70)
        let area = try #require(DockPreviewArea(dock: dock, display: f.other))
        func hover(_ app: String) {
            runtime.showAppPreview(app, in: area, anchor: dock.center, main: NSRect(x: 0, y: 0, width: 1000, height: 800))
        }
        hover("com.bettertile.tests.noWindows")
        #expect(presented == 0 && runtime.drawerRows == nil)
        f.system.windows[0].isMinimized = true
        hover(try #require(f.system.windows[0].bundleIdentifier))
        #expect(presented == 1 && runtime.drawerRows?.rows.isEmpty == true)
        #expect(f.system.restoreRequests.isEmpty && f.system.raiseRequests.isEmpty)
    }

    @Test func hoveringAMixedAppReservesACardForEachMinimizedWindowWithoutRestoringIt() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var minimized = f.system.windows[0]
        minimized.id = .init(rawValue: "42:1:91")
        minimized.isMinimized = true
        minimized.title = "Outline"
        f.system.windows.append(minimized)
        f.system.desktopObservation?.windowMembership[minimized.id] = [.init(rawValue: 2)]
        var size: NSSize?
        let panels = WorkspacePanels(present: { size = $0.frame.size; return true },
                                     switcherArea: { _ in nil }, observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
        defer { runtime.stop() }
        let dock = BTRect(x: 1200, y: 730, width: 600, height: 70)
        let area = try #require(DockPreviewArea(dock: dock, display: f.other))
        let expected = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center,
                                                           windowCount: 2, pictures: false))
        runtime.showAppPreview(try #require(minimized.bundleIdentifier), in: area, anchor: dock.center,
                               main: NSRect(x: 0, y: 0, width: 1000, height: 800))
        #expect(size == NSSize(width: expected.frame.size.width, height: expected.frame.size.height))
        #expect(runtime.drawerRows?.rows.map(\.id) == [f.system.windows[0].id])
        #expect(f.system.restoreRequests.isEmpty && f.system.raiseRequests.isEmpty)
    }

    @Test func firstVisitCardsHaveDistinctLabelsEvenWithoutPicturesOrTitles() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var one = f.system.windows[0]
        one.title = ""
        var two = one
        two.id = .init(rawValue: "42:1:91")
        f.system.windows = [one, two]
        let home = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation = .init(currentSpaceByDisplay: [one.displayID: home],
            knownSpacesByDisplay: [one.displayID: [home, away]], windowMembership: [one.id: [away], two.id: [away]])
        f.system.desktopObservation?.desktopOrder[one.displayID] = [home, away]
        f.system.pickerVisitSpaces = [one.id: away, two.id: away]
        let source = try #require(f.model.observeWorkspace())
        let rows = WorkspaceRows(source, bindings: .init())
        #expect(rows.rows.map(\.title) == ["Window 1", "Window 2"])
        #expect(Set(rows.drawer.map(\.label)).count == 2)
        #expect(rows.rows.allSatisfy { !$0.canCloseOrMinimize })
        #expect(source.inventory.rows.allSatisfy { $0.title.isEmpty })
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

    @Test(arguments: WindowSwitcherAction.allCases)
    func remoteWindowActionTargetsOnlyTheHoveredDocument(_ action: WindowSwitcherAction) throws {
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
        let rows = WorkspaceRows(source, bindings: .init(), loadMetadata: false)
        let item = try #require(rows.rows.first(where: { $0.id == remote.id }))
        #expect(item.canCloseOrMinimize)
        #expect(!WorkspaceRows(source, bindings: .init(), localOnly: true).rows.contains { $0.id == remote.id })
        f.system.simulatesNativeClassification = true
        // Normal layout reads must keep ignoring this window.
        #expect(try f.system.windowSnapshots(ids: [remote.id]).isEmpty)
        let reads = f.system.completeSweepCount
        #expect(f.model.performSwitcherAction(action, on: remote.id, from: source))
        #expect(f.system.closeRequests == (action == .close ? [remote.id] : []))
        #expect(f.system.windows.filter(\.isMinimized).map(\.id) == (action == .minimize ? [remote.id] : []))
        #expect(f.system.remotePickerReads == [remote.id])
        #expect(f.system.windows.first == sibling)
        #expect(f.system.desktopObservation?.currentSpace(on: sibling.displayID) == here)
        #expect(f.system.completeSweepCount == reads)
        #expect(f.system.raiseRequests.isEmpty && f.system.applicationActivations.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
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

    @Test func explicitSwitchFromBetterTileCanChooseTheFallbackWindow() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let previous = f.system.windows[0]
        f.system.frontmostOverride = getpid()
        f.system.focusedID = previous.id
        let source = try #require(f.model.observeWorkspace())
        #expect(source.focusedID == nil)
        let picker = WindowSwitcherSession(rows: [
            .init(id: previous.id, appName: "Notes", title: "Draft", workspaceLabel: "")
        ], focusedID: source.focusedID) { id in
            if let id { #expect(f.model.focusWorkspaceWindow(id, from: source)) }
        }
        #expect(picker.selectedID == previous.id)
        picker.commit()
        #expect(f.system.raiseRequests.map(\.0) == [previous.id])
        #expect(f.system.frameWriteCounts.isEmpty)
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

    @Test func foregroundChangeBeforeARemoteChoiceCancelsTheVisit() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0]
        let home = NativeSpaceID(rawValue: 2)
        let away = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation = .init(currentSpaceByDisplay: [target.displayID: home],
            knownSpacesByDisplay: [target.displayID: [home, away]], windowMembership: [target.id: [away]])
        let source = try #require(f.model.observeWorkspace())
        #expect(source.inventory.rows.first?.location == .remote)
        f.system.frontmostOverride = target.processIdentifier + 100
        guard case .unavailable = f.model.requestWorkspaceVisit(target.id, from: source) else {
            Issue.record("Another application took focus before the user released the shortcut.")
            return
        }
        #expect(f.system.applicationActivations.isEmpty)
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
        #expect(f.system.windows[0].frame == old.frame)
        #expect(f.system.frameWriteCounts[old.id] == nil)
        #expect(try f.files.read(f.url) == before)
    }

    @Test func sameAppRowsUseOneIconAndNeverGuessAnAmbiguousRecovery() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Work", to: desktop, observation: observation)
        let owner = try #require(assigned)
        #expect(runtime.remember(owner, on: desktop))
        var second = f.system.windows[0]
        second.id = .init(rawValue: "42:1:7")
        f.system.windows.append(second)
        f.system.desktopObservation?.windowMembership[second.id] = [desktop.spaceID]
        let source = try #require(f.model.observeWorkspace())
        var count = 0
        let data = WorkspaceRows(source, bindings: runtime.bindings, app: second.bundleIdentifier) { _ in
            count += 1
            return ("Example", nil)
        }
        #expect(data.drawer.map(\.id) == data.rows.map(\.id))
        #expect(data.drawer.map(\.workspace) == ["Work", "Work"])
        #expect(count == 1)
        #expect(!runtime.restore(owner, on: desktop))
        #expect(f.system.frameWriteCounts.isEmpty)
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

    @Test(arguments: ["same", "changed", "unreadable", "revoked"])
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
        case "changed":
            let replacement = NativeSpaceID(rawValue: 4)
            f.system.desktopObservation?.knownSpacesByDisplay[desktop.displayID] = [replacement]
            f.system.desktopObservation?.currentSpaceByDisplay[desktop.displayID] = replacement
        case "unreadable": f.system.desktopObservation = nil
        case "revoked":
            f.model.hasAccessibilityPermission = false
            f.model.workspaceInterrupted?(true)
            f.model.hasAccessibilityPermission = true
        default: break
        }
        f.model.workspaceResumed?()
        f.system.desktopObservation = observation
        f.model.workspaceResumed?()
        #expect(runtime.bindings.desktop(for: id) == (condition == "same" ? desktop : nil))
        #expect(runtime.bindings.catalog.entries.first?.name == "Research")
        #expect(f.system.completeSweepCount == start)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: [false, true])
    func aFirstVisitOrDeclinedActivationUsesTheVerifiedDesktopOnly(visitOnly: Bool) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = f.system.windows[0]
        let home = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation = .init(currentSpaceByDisplay: [target.displayID: home],
            knownSpacesByDisplay: [target.displayID: [home, away]], windowMembership: [target.id: [away]])
        f.system.desktopObservation?.desktopOrder[target.displayID] = [home, away]
        if visitOnly { f.system.pickerVisitSpaces = [target.id: away] }
        f.system.activationResult = .unavailable
        let source = try #require(f.model.observeWorkspace())
        #expect(source.inventory.rows.first?.canCloseOrMinimize == !visitOnly)
        guard case let .navigate(origin, space) = f.model.requestWorkspaceVisit(target.id, from: source) else {
            Issue.record("Expected one direct visit to the verified desktop")
            return
        }
        #expect(origin.spaceID == home && origin.displayID == target.displayID && space == away)
        #expect(f.system.applicationActivations.count == (visitOnly ? 0 : 1))
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func aSecondWindowRequiresVerifiedDesktopNavigationAndOneRecheck() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let id = f.system.windows[0].id
        let remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [.init(rawValue: 2), remote]
        f.system.desktopObservation?.windowMembership[id] = [remote]
        let source = try #require(f.model.observeWorkspace())
        #expect(source.inventory.rows.first?.location == .remote)
        var local = f.system.windows[0]
        local.id = .init(rawValue: "42:1:2")
        f.system.windows.append(local)
        f.system.desktopObservation?.windowMembership[local.id] = [.init(rawValue: 2)]
        if case .unavailable = f.model.requestWorkspaceVisit(id, from: source) {} else {
            Issue.record("Without a verified desktop order, this choice should stop.")
        }
        let here = NativeSpaceID(rawValue: 2)
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, remote]
        let reads = f.system.completeSweepCount
        guard case let .navigate(origin, target) = f.model.requestWorkspaceVisit(id, from: source) else {
            Issue.record("Two windows in one app require a direct desktop visit.")
            return
        }
        #expect(f.system.lastPickerScope?.app == local.bundleIdentifier)
        #expect(origin == SavedLayoutDesktop(displayID: f.other.id, spaceID: here))
        #expect(target == remote)
        #expect(f.system.completeSweepCount == reads + 1)
        #expect(f.system.applicationActivations.isEmpty)

        f.system.windows[0].processIdentifier += 1
        if case .unavailable = f.model.requestWorkspaceVisit(id, from: source) {} else {
            Issue.record("A changed owner must not request a fallback visit.")
        }
        #expect(f.system.applicationActivations.isEmpty)
        f.system.windows[0].processIdentifier -= 1
        f.system.windows.removeLast()
        guard case let .activated(baseline) = f.model.requestWorkspaceVisit(id, from: source) else {
            Issue.record("A unique verified window should activate its app.")
            return
        }
        #expect(f.system.applicationActivations == [local.processIdentifier])
        #expect(f.model.verifyWorkspaceVisit(id, from: baseline) == .waiting)
        f.model.hasAccessibilityPermission = false
        #expect(f.model.verifyWorkspaceVisit(id, from: baseline) == .cancelled)
        #expect(f.system.raiseRequests.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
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
        case let .navigate(origin, space):
            #expect(change == "unchanged" && origin.spaceID == home && space == away)
        case .unavailable: #expect(change != "unchanged")
        case .activated: Issue.record("Retried an application activation")
        }
        #expect(f.system.applicationActivations == [target.processIdentifier])
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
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

    @Test func emptyDesktopCanBeNamedOnOneDisplayWithoutGuessingAcrossDisplays() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.windows = []
        let snapshots = f.system.fullDisplayReadCount
        var displayReads = 0
        f.system.onDisplays = { displayReads += 1 }
        #expect(f.model.workspaceDesktop() == nil)
        #expect(displayReads == 1)
        f.system.availableDisplays = [f.system.mainDisplay]
        displayReads = 0
        #expect(f.model.workspaceDesktop()?.0.displayID == f.system.mainDisplay.id)
        #expect(displayReads == 1)
        #expect(f.system.fullDisplayReadCount == snapshots)
    }
}

extension LiveWorkspaceTests {
    @Test func reopenOnlyOffersInstalledMissingAppsOnThePairedDesktop() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Desk", to: desktop, observation: observation)
        let id = try #require(assigned)
        #expect(runtime.remember(id, on: desktop))
        let bundle = try #require(f.system.windows.first?.bundleIdentifier)
        let app = ApplicationChoice(bundleIdentifier: bundle, name: "Editor", url: f.root.appendingPathComponent("Editor.app"))
        f.model.savedLayoutApplier?.application = { _ in app }
        #expect(runtime.missingApps(id, on: desktop, running: []) == [app])
        #expect(runtime.missingApps(id, on: desktop, running: [bundle.lowercased()]).isEmpty)
        f.model.savedLayoutApplier?.application = { _ in nil }
        #expect(runtime.missingApps(id, on: desktop, running: []).isEmpty)
        f.model.savedLayoutApplier?.application = { _ in app }
        f.system.desktopObservation?.currentSpaceByDisplay[desktop.displayID] = .init(rawValue: 99)
        #expect(runtime.missingApps(id, on: desktop, running: []).isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
    }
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
    @Test(arguments: [false, true])
    func aVisitAcceptsOnlyTheRequestedWindowAfterOneSettledSpaceChange(interrupted: Bool) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let display = system.mainDisplay.id
        let home = NativeSpaceID(rawValue: 10)
        let away = NativeSpaceID(rawValue: 11)
        let target = system.windows[0].id
        system.desktopObservation = .init(currentSpaceByDisplay: [display: home],
            knownSpacesByDisplay: [display: [home, away]], windowMembership: [target: [away]])
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.configuration.defaultLayoutMode = .manual
        let source = try #require(model.observeWorkspace())
        guard case let .activated(baseline) = model.requestWorkspaceVisit(target, from: source) else {
            Issue.record("Expected one verified activation.")
            return
        }
        system.desktopObservation?.currentSpaceByDisplay[display] = away
        system.focusedID = target
        model.beginActiveSpaceStabilization()
        #expect(model.verifyWorkspaceVisit(target, from: baseline) == .waiting)
        if interrupted {
            system.desktopObservation?.currentSpaceByDisplay[display] = home
            model.beginActiveSpaceStabilization()
        }
        await system.advance(by: .milliseconds(350))
        try #require(await system.waitFor { !model.isStabilizingSpace })
        let decision = model.verifyWorkspaceVisit(target, from: baseline)
        #expect(decision == (interrupted ? .cancelled : .arrived))
        if !interrupted { #expect(system.lastPickerScope?.includeRemote == false) }
        #expect(system.applicationActivations == [42])
        #expect(system.raiseRequests.isEmpty)
        #expect(system.frameWriteCounts.isEmpty)
    }
}

extension LiveWorkspaceTests {
    @Test func desktopCreationOffersAnExplicitDisplayAndKeepsUnboundDefaults() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        var entry = WorkspaceCatalog.Entry(name: "Writing")
        let file = f.url.lastPathComponent
        let assigned = entry.setDefaultLayoutFile(file, in: [file])
        #expect(assigned)
        runtime.bindings = WorkspaceBindings(entries: [entry])
        let menu = runtime.makeMenu()
        runtime.menuNeedsUpdate(menu)
        #expect(menu.item(withTitle: "Create Desktop for “Writing”…")?.isEnabled == true)
        let prompt = WorkspacePrompt.creation(workspaceName: entry.name,
            displayNames: ["Monitor", "Monitor"], preferredIndex: 1)
        #expect(prompt.choices.map(\.title) == ["Monitor", "Monitor"])
        #expect(prompt.selection == 1)
        #expect(prompt.action == "Create Desktop")
        #expect(prompt.title.contains("Writing"))
        #expect(prompt.isValid)
        prompt.selection = 2
        #expect(!prompt.isValid)
        #expect(!WorkspacePrompt.creation(workspaceName: nil, displayNames: [], preferredIndex: 0).isValid)
        #expect(runtime.bindings.desktop(for: entry.id) == nil)
        #expect(runtime.bindings.catalog.entries.first?.defaultLayoutFile == file)
        #expect(f.system.frameWriteCounts.isEmpty)
    }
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
        restored.reviewLogin(launchedAtLogin: false)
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

    @Test(arguments: [false, true])
    func aLongDragOnAnUntrackedDisplayDefersThePendingCheckpoint(interrupted: Bool) async throws {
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
        if interrupted { f.model.workspaceInterrupted?(false) }
        drag.primaryButtonIsPressed = { false }
        drag.cancel()
        await system.advance(by: .milliseconds(799))
        #expect(captures == 0)
        await system.advance(by: .seconds(1))
        #expect(captures == (interrupted ? 0 : 1))
        let saved = WorkspaceStore(url: url).load()
        #expect(saved.count == 1)
        #expect(saved.first?.checkpoint?.windows.first?.rect.width == (interrupted ? 0.6 : 0.5))
        #expect(system.frameWriteCounts.isEmpty)
        #expect(system.raiseRequests.isEmpty)
    }

    @Test func unrelatedWindowsAndInterruptionsCannotUpdateACheckpoint() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        defer { runtime.stop() }
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Writing", to: desktop, observation: observation)
        let id = try #require(assigned)
        #expect(runtime.setAutomatic(true, for: id, on: desktop))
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
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Writing", to: desktop, observation: observation)
        let id = try #require(assigned)
        #expect(runtime.setAutomatic(true, for: id, on: desktop))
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
    @Test(arguments: ["arrival", "input", "replacement", "differentDesktop"])
    func reopeningWaitsForStableRolesAndCancelsUnsafeArrivals(_ kind: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Writing", to: desktop, observation: observation)
        let id = try #require(assigned)
        #expect(runtime.remember(id, on: desktop))
        var window = f.system.windows[0]
        let wanted = window.frame
        window.id = .init(rawValue: "42:8:4")
        window.frame = .init(x: 1020, y: 40, width: 380, height: 310)
        f.system.windows = []
        var turn = 0
        let restored = await runtime.restoreWhenReady(id, on: desktop, before: [],
            launched: [kind == "replacement" ? 100 : window.processIdentifier], pause: {
                turn += 1
                if turn == 2 {
                    f.system.windows = [window]
                    f.system.desktopObservation?.windowMembership[window.id] = [desktop.spaceID]
                }
                if kind == "differentDesktop" && turn == 3 {
                    f.system.desktopObservation?.currentSpaceByDisplay[desktop.displayID] = .init(rawValue: 90)
                }
            }, continuing: { kind != "input" || turn < 3 })
        #expect(restored == (kind == "arrival"))
        await f.finish()
        if restored {
            #expect(f.system.windows[0].frame == wanted)
            #expect(turn >= 3)
        } else {
            #expect(f.system.frameWriteCounts.isEmpty)
        }
    }
}

extension LiveWorkspaceTests {
    @Test func cancelledRestoreCannotReplaceTheCheckpointWithUnrestoredWindows() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let (desktop, observation) = try #require(f.model.workspaceDesktop())
        let assigned = runtime.bindings.assign(name: "Writing", to: desktop, observation: observation)
        let id = try #require(assigned)
        let wanted = f.system.windows[0].frame
        #expect(runtime.setAutomatic(true, for: id, on: desktop))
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
    @Test func desktopCreationSupportsAnonymousSpacesAndChecksNamesBeforePressingAdd() {
        let prompt = WorkspacePrompt.creation(workspaceName: nil, displayNames: ["Left", "Right"], preferredIndex: 8)
        #expect(prompt.selection == 0)
        #expect(prompt.isValid)
        prompt.existingNames = ["Research"]
        prompt.name = "  Réséarch "
        #expect(!prompt.isValid)
        prompt.name = "Design\nReview"
        #expect(!prompt.isValid)
        prompt.name = String(repeating: "a", count: 257)
        #expect(!prompt.isValid)
        prompt.name = "  Drafts  "
        #expect(prompt.isValid)
        #expect(prompt.trimmedName == "Drafts")
    }

    @Test func switchingSettingsAreInertUntilAnExplicitChoice() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let defaults = MemoryDefaults()
        let runtime = WorkspaceRuntime(model: f.model, defaults: defaults)
        let menu = runtime.makeMenu()
        runtime.menuNeedsUpdate(menu)
        let links = try #require(menu.item(withTitle: "Switching & Dock")?.submenu)
        let before = f.system.completeSweepCount
        var visits = 0
        f.model.openSettings = { visits += 1 }
        #expect(links.items.map(\.title) == ["Window Switcher…", "Window Previews…", "Desktop Bar…"])
        for (index, page) in SettingsDestination.switchingDestinations.enumerated() {
            links.performActionForItem(at: index)
            #expect(f.model.requestedSettingsDestination == page)
        }
        #expect(visits == 3)
        #expect(f.system.completeSweepCount == before)
        #expect(runtime.trigger == .off)
        #expect(!f.model.windowPreviews.requested)
        #expect(!defaults.bool(forKey: "BetterTileDockCompanion"))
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
