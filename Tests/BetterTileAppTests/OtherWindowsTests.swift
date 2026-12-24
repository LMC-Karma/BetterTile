// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication)
struct OtherWindowsTests {
    @Test(arguments: ["ready", "delayed", "animating", "unstable", "input", "read", "app", "desktop",
                      "popup", "missing", "timeout", "alreadyFocused", "late rebind"])
    func choosingARestoreCardFocusesOnlyTheOriginalVisibleWindow(_ change: String) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let f = try SavedLayoutActionFixture(system: system)
        defer { f.close() }
        let sibling = system.windows[0]
        system.focusedID = sibling.id
        var target = sibling
        target.id = .init(rawValue: "42:1:2")
        target.isMinimized = true
        system.windows.append(target)
        system.desktopObservation?.windowMembership[target.id] = [.init(rawValue: 2)]
        let source = try #require(f.model.observeWorkspace())
        let selected = try #require(f.model.otherWindows(from: source, running: { [] }).first)
        let reads = system.windowSnapshotRequests.count
        let sweeps = system.completeSweepCount
        var samples = 0
        system.readPresentedFrames = { ids in
            #expect(ids == [target.id])
            samples += 1
            var frame = target.frame
            if change == "unstable" || (change == "animating" && samples < 6) {
                frame.size.width = Double(60 * samples)
            }
            return [target.id: frame]
        }
        if change == "delayed" || change == "timeout" { system.slowRestoreIDs = [target.id] }
        let result = await system.drive(budget: .seconds(2)) {
            let update = Task { @MainActor in
                try await system.clock.sleep(for: .milliseconds(change == "delayed" ? 110 : 20))
                switch change {
                case "late rebind":
                    system.pickerBindingRevision = source.bindingRevision + 1
                    system.pickerReboundAt[target.id] = system.pickerBindingRevision
                case "app": system.frontmostOverride = 88
                case "alreadyFocused": system.focusedID = target.id
                case "delayed": system.windows[1].isMinimized = false
                case "desktop": system.desktopObservation?.windowMembership[target.id] = [.init(rawValue: 4)]
                case "missing": system.windows.removeLast()
                case "popup": system.transientPopupIDs.insert(target.id)
                default: break
                }
            }
            defer { update.cancel() }
            return await f.model.restoreOtherWindow(selected, generation: source.generation) {
                if change == "input" { return system.restoreRequests.isEmpty }
                if change == "read" { return system.windowSnapshotRequests.count <= reads + 1 }
                return true
            }
        }
        #expect(result == true)
        #expect(system.restoreRequests == [target.id])
        let expected = ["ready", "delayed", "animating"].contains(change)
        #expect(system.focusRequests == (expected ? [target.id] : []))
        if change == "animating" { #expect(samples >= 7) }
        if change == "unstable" { #expect(system.completeSweepCount == sweeps) }
        #expect(system.raiseRequests.map(\.0) == system.focusRequests)
        #expect(system.frameWriteCounts.isEmpty)
        #expect(system.windowSnapshotRequests.count >= reads + 1)
    }

    @Test(arguments: ["same desktop", "before visit", "missing reference", "unrelated"])
    func aMinimizedCardRequiresItsOriginalBinding(_ change: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.windows[0].isMinimized = true
        let id = f.system.windows[0].id
        let here = NativeSpaceID(rawValue: 2)
        let away = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, away]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, away]
        if change == "before visit" { f.system.desktopObservation?.windowMembership[id] = [away] }
        let source = try #require(f.model.observeWorkspace())
        let choice = try #require(f.model.otherWindows(from: source, running: { [] }).first)
        f.system.pickerBindingRevision = source.bindingRevision + 1
        if change == "missing reference" { f.system.unavailablePickerReferences.insert(id) }
        else if change != "unrelated" { f.system.pickerReboundAt[id] = f.system.pickerBindingRevision }
        if change == "before visit" {
            #expect(f.model.restoreVisitOrigin(choice, generation: source.generation) == nil)
        } else {
            let result = await f.model.restoreOtherWindow(choice, generation: source.generation)
            #expect(result == (change == "unrelated"))
        }
        #expect(f.system.restoreRequests == (change == "unrelated" ? [id] : []))
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func onlyExplicitRestoreUnminimizesTheChosenWindow() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.windows[0].isMinimized = true
        f.system.windows[0].title = "Outline"
        let id = f.system.windows[0].id
        let baseline = f.system.completeSweepCount
        let source = try #require(f.model.observeWorkspace())
        let runtime = WorkspaceRuntime(model: f.model)
        #expect(runtime.switchingRows(source).rows.isEmpty)
        #expect(runtime.switchingRows(source).drawer.isEmpty)
        #expect(f.model.otherWindows(from: source, app: "com.example.Unrelated", running: { [] }).isEmpty)
        let choices = f.model.otherWindows(from: source, running: { [] })
        let selection = try #require(choices.first)
        #expect(choices.count == 1)
        let labels = OtherWindow.labels(choices)
        #expect(labels.first?.title == "Restore “Outline”")
        #expect(OtherWindow.labels(choices, fromDock: true).first?.title == "Restore & Focus “Outline”")
        #expect(labels.first?.detail.hasSuffix("Minimized") == true)
        #expect(f.system.restoreRequests.isEmpty)
        #expect(await f.model.restoreOtherWindow(selection, generation: source.generation))
        #expect(await !f.model.restoreOtherWindow(selection, generation: source.generation))
        #expect(f.system.restoreRequests == [id])
        #expect(f.system.completeSweepCount == baseline + 1)
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.raiseRequests.isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
    }

    @Test(arguments: [false, true])
    func eventMarkedMinimizedWindowsUseFreshPickerOnlyMembership(changed: Bool) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.windows[0].isMinimized = true
        let id = f.system.windows[0].id
        f.system.desktopObservation?.windowMembership[id] = nil
        f.system.minimizedMembership[id] = [.init(rawValue: 2)]
        let source = try #require(f.model.observeWorkspace(includeRemote: false))
        let choice = try #require(f.model.otherWindows(from: source, running: { [] }).first)
        #expect(f.system.desktopObservation?.windowMembership[id] == nil)
        #expect(f.system.restoreRequests.isEmpty)
        if changed { f.system.minimizedMembership[id] = [.init(rawValue: 3)] }
        let restored = await f.model.restoreOtherWindow(choice, generation: source.generation)
        #expect(restored == !changed)
        #expect(f.system.restoreRequests == (changed ? [] : [id]))
        #expect(f.system.frameWriteCounts.isEmpty && f.system.applicationActivations.isEmpty)
    }

    @Test func changingTheOwnerSpaceOrWindowNeverRestoresANeighbor() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.windows[0].isMinimized = true
        let original = f.system.windows[0]
        let source = try #require(f.model.observeWorkspace())
        let choice = try #require(f.model.otherWindows(from: source, running: { [] }).first)
        func refused() async {
            #expect(await !f.model.restoreOtherWindow(choice, generation: source.generation))
            #expect(f.system.restoreRequests.isEmpty)
        }
        f.system.windows[0].processIdentifier += 1
        await refused()
        f.system.windows[0] = original
        f.system.windows[0].isFullScreen = true
        await refused()
        f.system.windows[0] = original
        f.system.windows[0].id = .init(rawValue: "42:2:1")
        await refused()
        f.system.windows[0] = original
        f.system.desktopObservation?.windowMembership[original.id] = [.init(rawValue: 2), .init(rawValue: 99)]
        await refused()
        f.system.desktopObservation = nil
        await refused()
        f.system.desktopObservation = source.desktop
        #expect(await !f.model.restoreOtherWindow(choice, generation: source.generation + 1))
        f.model.hasAccessibilityPermission = false
        await refused()
    }

    @Test(arguments: ["exact", "rebound", "process", "membership", "order", "sibling", "popup", "input",
                      "unknownFocus", "foreground", "lostFullScreen", "wrongFocus", "wrongSpace", "lateRebind", "timeout"])
    func fullScreenSelectionRequiresTheExactWindowAndSpace(_ change: String) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let f = try SavedLayoutActionFixture(system: system)
        defer { f.close() }
        let home = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        let sibling = system.windows[0]
        var target = sibling
        target.id = .init(rawValue: "42:1:2")
        target.title = "Outline"
        target.isFullScreen = true
        system.windows.append(target)
        system.focusedID = target.id
        system.frontmostOverride = 88
        system.desktopObservation?.knownSpacesByDisplay[target.displayID] = [home, away]
        system.desktopObservation?.desktopOrder[target.displayID] = [home, away]
        system.desktopObservation?.fullscreenSpaceIDs = [away]
        system.desktopObservation?.windowMembership[target.id] = [away]
        let source = try #require(f.model.observeWorkspace())
        #expect(f.model.otherWindows(from: source, includeRemote: false, running: { [] }).isEmpty)
        let choices = f.model.otherWindows(from: source, running: { [] })
        let choice = try #require(choices.first)
        #expect(OtherWindow.labels(choices).first?.title == "Switch to “Outline”")
        #expect(system.raiseRequests.isEmpty)
        switch change {
        case "rebound": system.pickerReboundAt[target.id] = source.bindingRevision + 1
        case "process": system.windows[1].processIdentifier += 1
        case "membership": system.desktopObservation?.windowMembership[target.id] = [home, away]
        case "order": system.desktopObservation?.desktopOrder[target.displayID] = [away, home]
        case "sibling": system.focusedID = sibling.id
        case "unknownFocus": system.focusedWindowIsUnknown = true
        case "foreground": system.frontmostOverride = 89
        case "lostFullScreen": system.desktopObservation?.fullscreenSpaceIDs = []
        case "popup": system.transientPopupIDs.insert(target.id)
        case "wrongFocus": system.activationFocusesInstead = sibling.id
        default: break
        }
        system.onRaise = { [weak system, weak model = f.model] in
            guard let system, change != "timeout" else { return }
            system.frontmostOverride = target.processIdentifier
            system.desktopObservation?.currentSpaceByDisplay[target.displayID] = change == "wrongSpace" ? home : away
            if change == "lateRebind" { system.pickerReboundAt[target.id] = source.bindingRevision + 1 }
            model?.beginActiveSpaceStabilization()
        }
        let result = await system.drive(budget: .seconds(3)) {
            await f.model.restoreOtherWindow(choice, generation: source.generation) { change != "input" }
        }
        #expect(result == (change == "exact"))
        let requested = ["exact", "wrongFocus", "wrongSpace", "lateRebind", "timeout"].contains(change)
        #expect(system.focusRequests == (requested ? [target.id] : []))
        #expect(system.raiseRequests.map(\.0) == system.focusRequests)
        #expect(system.applicationActivations.isEmpty && system.restoreRequests.isEmpty)
        #expect(system.frameWriteCounts.isEmpty && system.windows[1].isFullScreen)
    }

    @Test(arguments: [true, false])
    func aDesktopVisitCannotRenewAMinimizedWindowBinding(rebound: Bool) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.windows[0].isMinimized = true
        let id = f.system.windows[0].id
        let here = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, away]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, away]
        f.system.desktopObservation?.windowMembership[id] = [away]
        let source = try #require(f.model.observeWorkspace())
        let choice = try #require(f.model.otherWindows(from: source, running: { [] }).first)
        try #require(f.model.restoreVisitOrigin(choice, generation: source.generation) != nil)
        f.system.pickerBindingRevision = source.bindingRevision + 1
        if rebound { f.system.pickerReboundAt[id] = f.system.pickerBindingRevision }
        f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = away
        let desktop = try #require(f.system.desktopObservation)
        let arrival = BetterTileModel.WorkspaceArrival(desktop: .init(displayID: f.other.id, spaceID: away),
            observation: desktop, generation: source.generation, inputSince: 0)
        let arrived = f.model.minimizedAfterVisit(choice, arrival: arrival)
        if rebound {
            #expect(arrived == nil && f.system.restoreRequests.isEmpty)
        } else {
            let card = try #require(arrived)
            guard case let .minimized(_, _, revision, nil) = card else { Issue.record("Expected an arrived card"); return }
            #expect(revision == source.bindingRevision)
            #expect(await f.model.restoreOtherWindow(card, generation: source.generation))
            #expect(f.system.restoreRequests == [id])
        }
        #expect(f.system.raiseRequests.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func aMinimizedWindowOnAnotherDesktopNeverRestoresHere() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.windows[0].isMinimized = true
        let window = f.system.windows[0]
        let here = NativeSpaceID(rawValue: 2)
        let remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, remote]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, remote]
        f.system.desktopObservation?.windowMembership[window.id] = [remote]
        let source = try #require(f.model.observeWorkspace())
        #expect(f.model.otherWindows(from: source, includeRemote: false, running: { [] }).isEmpty)
        let choices = f.model.otherWindows(from: source, running: { [] })
        let choice = try #require(choices.first)
        var reads: [DisplayID] = []
        let labels = OtherWindow.labels(choices, displayName: { id in
            reads.append(id)
            return "Studio"
        })
        #expect(reads == [f.other.id])
        #expect(labels.first?.detail.contains("Desktop 2 · Studio") == true)
        #expect(labels.first?.title.hasPrefix("Restore") == true)
        #expect(OtherWindow.labels(choices, fromDock: true).first?.title.hasPrefix("Restore & Focus") == true)
        let origin = try #require(f.model.restoreVisitOrigin(choice, generation: source.generation))
        #expect(origin == SavedLayoutDesktop(displayID: f.other.id, spaceID: here))
        #expect(await !f.model.restoreOtherWindow(choice, generation: source.generation))
        f.system.desktopObservation?.desktopOrder[f.other.id] = [remote, here]
        #expect(f.model.restoreVisitOrigin(choice, generation: source.generation) == nil)
        f.system.desktopObservation = source.desktop
        f.system.windows[0].processIdentifier += 1
        #expect(f.model.restoreVisitOrigin(choice, generation: source.generation) == nil)
        #expect(f.system.restoreRequests.isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
    }

}
