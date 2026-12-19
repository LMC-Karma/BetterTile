// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication)
struct OtherWindowsTests {
    @Test(arguments: ["ready", "delayed", "animating", "unstable", "input", "read", "app", "desktop",
                      "popup", "missing", "timeout", "alreadyFocused"])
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

    @Test func panelArrowsReachSelectionsBeyondTheVisibleRows() throws {
        let prompt = WorkspacePrompt("Choose a display", detail: "", icon: "display", action: "Continue")
        prompt.choices = (0..<9).map { index in
            .init(title: "Test", detail: "Display \(index + 1)")
        }
        let panel = prompt.makePanel()
        defer { panel.close() }
        func arrow(_ down: Bool) throws {
            let key = down ? "\u{F701}" : "\u{F700}"
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                keyCode: down ? 125 : 126))
            panel.sendEvent(event)
        }
        for _ in 0..<9 { try arrow(true) }
        #expect(prompt.selection == 8)
        #expect(prompt.choices[prompt.selection].detail == "Display 9")
        try arrow(false)
        #expect(prompt.selection == 7)
        #expect(prompt.choices[prompt.selection].detail == "Display 8")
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

    @Test func fullScreenOnlyOffersMissionControlAndUnknownMembershipHidesRows() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.windows[0].isFullScreen = true
        f.system.windows[0].isMinimized = true
        let source = try #require(f.model.observeWorkspace())
        let choices = f.model.otherWindows(from: source, running: { [] })
        #expect(OtherWindow.labels(choices).first?.title == "Open Mission Control")
        let fullScreen = try #require(choices.first)
        #expect(await !f.model.restoreOtherWindow(fullScreen, generation: source.generation))
        #expect(f.system.restoreRequests.isEmpty)
        f.system.desktopObservation?.windowMembership = [:]
        let unknown = try #require(f.model.observeWorkspace())
        #expect(f.model.otherWindows(from: unknown, running: { [] }).isEmpty)
        #expect(OtherWindow.labels([]).isEmpty)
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

    @Test func nativeFullScreenMembershipStaysOutOfQuickSwitching() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 2)]
        let source = try #require(f.model.observeWorkspace())
        #expect(WorkspaceRows(source, bindings: .init()).rows.isEmpty)
        let choices = f.model.otherWindows(from: source, running: { [] })
        #expect(choices.count == 1)
        #expect(OtherWindow.labels(choices).first?.title == "Open Mission Control")
    }

    @Test func rejectedRestoreDoesNotActivateOrRepositionAnApp() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let id = f.system.windows[0].id
        f.system.failedRestoreWindowIDs = [id]
        f.system.windows[0].isMinimized = true
        let source = try #require(f.model.observeWorkspace())
        let choice = try #require(f.model.otherWindows(from: source, running: { [] }).first)
        #expect(await !f.model.restoreOtherWindow(choice, generation: source.generation))
        #expect(f.system.restoreRequests == [id])
        #expect(f.system.windows[0].isMinimized)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
    }
}
