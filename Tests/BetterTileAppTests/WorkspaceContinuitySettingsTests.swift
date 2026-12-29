// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication)
struct WorkspaceContinuitySettingsTests {
    @Test(arguments: WorkspaceDefaultMode.allCases)
    func savedModePersistsIndependentlyOfTheAppAndLayout(_ choice: WorkspaceDefaultMode) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        _ = try display(f)
        let url = f.root.appendingPathComponent("Workspaces.json")
        let defaults = MemoryDefaults()
        let runtime = WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        let global = f.model.configuration.defaultLayoutMode
        let draft = try #require(runtime.continuitySettings(on: f.other.id))
        let editor = WorkspaceSettingsEditor()
        editor.open(draft)
        draft.name = "Notes"
        draft.defaultFile = f.url.lastPathComponent
        draft.keep = true
        draft.defaultMode = choice
        editor.save(in: runtime)
        let saved = try #require(editor.draft)
        #expect(saved.defaultMode == choice && !saved.hasChanges)
        #expect(saved.defaultFile == f.url.lastPathComponent)
        let loaded = WorkspaceStore(url: url).load()
        #expect(loaded.count == 1 && loaded[0].defaultMode == choice)
        #expect(loaded.first?.checkpoint == nil)
        let restarted = WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        let id = try #require(saved.entry?.id)
        let observed = try #require(f.system.desktopObservation)
        #expect(f.model.startingMode(on: f.other.id, observation: observed) == global)
        let rebound = restarted.bindings.rebind(id, to: draft.desktop, observation: observed)
        try #require(rebound)
        #expect(f.model.startingMode(on: f.other.id, observation: observed) == choice.mode)
        #expect(f.model.startingMode(on: f.system.mainDisplay.id, observation: observed) == global)
        #expect(f.model.startingMode(on: f.other.id, observation: nil) == global)
        var fullScreen = observed
        fullScreen.fullscreenSpaceIDs = [draft.desktop.spaceID]
        #expect(f.model.startingMode(on: f.other.id, observation: fullScreen) == global)
        let editing = try #require(restarted.continuitySettings(on: f.other.id))
        editing.defaultMode = nil
        #expect(editing.hasChanges)
        editor.open(editing)
        editor.save(in: restarted)
        #expect(editor.saved && editor.draft?.defaultMode == nil)
        #expect(editor.draft?.defaultFile == f.url.lastPathComponent)
        #expect(f.model.configuration.defaultLayoutMode == global)
        #expect(f.model.savedLayoutApplier?.lastRun == nil)
        #expect(f.system.frameWriteCounts.isEmpty && f.system.raiseRequests.isEmpty)
    }

    /// A command can refuse to start. The page names that command and offers it again.
    @Test func aRefusedCommandNamesItselfUntilTheNextResult() {
        let editor = WorkspaceSettingsEditor()
        editor.saveSetup(revision: 1) { _, _ in "Finish arranging windows." }
        #expect(editor.error == "Finish arranging windows." && editor.refused == .save)
        editor.restoreSetup(revision: 1) { _ in "Finish arranging windows." }
        #expect(editor.refused == .restore)
        editor.error = "Another problem"
        #expect(editor.refused == nil)
        editor.restoreSetup(revision: 1) { _ in nil }
        #expect(editor.error == nil && editor.refused == nil)
    }

    @Test func editRemoteWorkspaceWithoutSwitchingOrCapturingTheVisibleDesktop() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        _ = try display(f)
        let display = f.other.id
        let remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[display]?.insert(remote)
        f.system.desktopObservation?.desktopOrder[display]?.append(remote)
        let runtime = WorkspaceRuntime(model: f.model)
        let first = try #require(runtime.continuitySettings(on: display))
        #expect(first.desktops.map(\.current) == [true, false])
        let draft = try #require(runtime.continuitySettings(on: display, selecting: remote, in: first.navigation))
        #expect(!draft.isHere && draft.desktopTitle == "Desktop 2")
        let editor = WorkspaceSettingsEditor()
        draft.name = "Reading"
        draft.defaultMode = .tabbed
        draft.follow = true
        editor.open(draft)
        editor.save(in: runtime)
        #expect(editor.error != nil && runtime.bindings.catalog.entries.isEmpty)
        draft.follow = false
        editor.save(in: runtime)
        let saved = try #require(editor.draft)
        #expect(editor.saved && !saved.hasChanges && !saved.isHere)
        #expect(saved.desktop == draft.desktop && saved.defaultMode == .tabbed)
        #expect(runtime.bindings.entry(for: first.desktop) == nil)
        for action: WorkspaceRuntime.WorkspaceAction in [.applyLayout, .useMode] {
            #expect(runtime.perform(action, for: saved) != nil)
        }
        #expect(f.model.workspaceDesktop(on: display)?.0 == first.desktop)
        #expect(f.system.applicationActivations.isEmpty && f.system.frameWriteCounts.isEmpty)
        f.system.desktopObservation?.currentSpaceByDisplay[display] = remote
        f.model.beginActiveSpaceStabilization()
        #expect(f.model.activeMode(for: display) == .tabbed)
    }

    @Test func mapReorderingCannotTransferAnEditedNameToADifferentDesktop() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        _ = try display(f)
        let other = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id]?.insert(other)
        f.system.desktopObservation?.desktopOrder[f.other.id]?.append(other)
        let runtime = WorkspaceRuntime(model: f.model)
        let draft = try #require(runtime.continuitySettings(on: f.other.id, selecting: other))
        draft.defaultMode = .adaptive
        f.system.desktopObservation?.desktopOrder[f.other.id]?.reverse()
        #expect(runtime.continuitySettings(on: f.other.id, selecting: other, in: draft.navigation) == nil)
        #expect(runtime.saveContinuity(draft, name: "Work", defaultFile: nil) != nil)
        #expect(runtime.bindings.catalog.entries.isEmpty)
        #expect(f.system.raiseRequests.isEmpty)
    }

    private func display(_ f: SavedLayoutActionFixture) throws -> UUID {
        let id = UUID()
        let index = try #require(f.system.availableDisplays.firstIndex(where: { $0.id == f.other.id }))
        f.system.availableDisplays[index].persistentIdentifier = id.uuidString
        f.system.desktopObservation?.desktopOrder[f.other.id] = [.init(rawValue: 2)]
        f.model.savedLayoutActions.refresh()
        return id
    }

    @Test func requestsPreserveDraftNamesAndNeverTransferThemToAnotherDesktop() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        _ = try display(f)
        let runtime = WorkspaceRuntime(model: f.model)
        let editor = WorkspaceSettingsEditor()
        let draft = try #require(runtime.continuitySettings(on: f.other.id))
        editor.open(draft)
        draft.name = "In progress"
        let suggestion = try #require(runtime.continuitySettings(on: f.other.id))
        suggestion.defaultFile = f.url.lastPathComponent
        editor.open(suggestion)
        #expect(editor.draft === draft && draft.defaultFile == suggestion.defaultFile)
        let other = try #require(runtime.continuitySettings(on: f.system.mainDisplay.id))
        editor.open(other)
        #expect(editor.pending === other && editor.draft === draft)
        editor.save(in: runtime)
        #expect(runtime.bindings.catalog.entries.isEmpty)
        editor.replace(with: other)
        #expect(editor.pending == nil && editor.draft?.name == "")
        #expect(editor.draft?.defaultFile == nil)
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test func signInChoicesAreExclusiveAndNeverIssueApplyOrOpenCommands() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let uuid = try display(f)
        let url = f.root.appendingPathComponent("Workspaces.json")
        let defaults = MemoryDefaults()
        let runtime = WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        let file = f.url.lastPathComponent
        let draft = try #require(runtime.continuitySettings(on: f.other.id))
        #expect(!draft.keep)
        #expect(draft.signIn == .off)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let position = try #require(draft.position)
        #expect(position == WorkspaceReservation(display: uuid, position: 1))
        draft.keep = true
        draft.signIn = .reconnect(position)
        #expect(runtime.saveContinuity(draft, name: "Writing", defaultFile: file) == nil)
        var saved = try #require(WorkspaceStore(url: url).load().first)
        #expect(saved.defaultLayoutFile == file)
        #expect(saved.reservation == position)
        #expect(saved.checkpoint == nil)
        #expect(!saved.remindAtSignIn)

        let reminder = try #require(runtime.continuitySettings(on: f.other.id))
        #expect(reminder.signIn == .reconnect(position))
        reminder.signIn = .remind
        #expect(runtime.saveContinuity(reminder, name: "Writing", defaultFile: file) == nil)
        saved = try #require(WorkspaceStore(url: url).load().first)
        #expect(saved.reservation == nil)
        #expect(saved.remindAtSignIn)

        let off = try #require(runtime.continuitySettings(on: f.other.id))
        #expect(off.signIn == .remind)
        off.signIn = .off
        #expect(runtime.saveContinuity(off, name: "Writing", defaultFile: nil) == nil)
        saved = try #require(WorkspaceStore(url: url).load().first)
        #expect(saved.defaultLayoutFile == nil)
        #expect(saved.reservation == nil)
        #expect(!saved.remindAtSignIn)
        #expect(f.model.savedLayoutApplier?.lastRun == nil)
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(f.system.raiseRequests.isEmpty)
    }

    @Test(arguments: ["space", "order", "display", "duplicate", "permission", "unknownFile", "name"])
    func staleChoiceDoesNotPersistOrBind(_ failure: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let uuid = try display(f)
        let url = f.root.appendingPathComponent("Workspaces.json")
        let runtime = WorkspaceRuntime(model: f.model, defaults: MemoryDefaults(), store: WorkspaceStore(url: url))
        let draft = try #require(runtime.continuitySettings(on: f.other.id))
        draft.keep = true
        draft.follow = true
        draft.signIn = .reconnect(try #require(draft.position))
        switch failure {
        case "space": f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = .init(rawValue: 96)
        case "order": f.system.desktopObservation?.desktopOrder[f.other.id] = []
        case "display":
            let index = try #require(f.system.availableDisplays.firstIndex(where: { $0.id == f.other.id }))
            f.system.availableDisplays[index].persistentIdentifier = UUID().uuidString
        case "duplicate":
            let index = try #require(f.system.availableDisplays.firstIndex(where: { $0.id == f.system.mainDisplay.id }))
            f.system.availableDisplays[index].persistentIdentifier = uuid.uuidString
        case "permission": f.model.hasAccessibilityPermission = false
        default: break
        }
        let result = runtime.saveContinuity(draft, name: failure == "name" ? "Bad\nName" : "Code",
                                            defaultFile: failure == "unknownFile" ? "absent.json" : nil)
        #expect(result != nil)
        #expect(runtime.bindings.catalog.entries.isEmpty)
        #expect(!runtime.keepsWorkspaces)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test func failedWriteRollsBackTheNameAndAutomaticCapture() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        _ = try display(f)
        let url = f.root.appendingPathComponent("Workspaces.json")
        let runtime = WorkspaceRuntime(model: f.model, defaults: MemoryDefaults(), store: WorkspaceStore(url: url))
        let draft = try #require(runtime.continuitySettings(on: f.other.id))
        draft.keep = true
        try #require(runtime.saveContinuity(draft, name: "Writing", defaultFile: nil) == nil)
        let old = try #require(runtime.continuitySettings(on: f.other.id))
        old.follow = true
        old.signIn = .remind
        let external = Data("unrelated edit".utf8)
        try external.write(to: url)
        #expect(runtime.saveContinuity(old, name: "Drafting", defaultFile: f.url.lastPathComponent) != nil)
        let after = try #require(runtime.continuitySettings(on: f.other.id))
        #expect(after.entry?.name == "Writing")
        #expect(after.entry?.defaultLayoutFile == nil)
        #expect(!after.follow)
        #expect(after.signIn == .off)
        #expect(try Data(contentsOf: url) == external)
    }

    @Test func pausedAfterRestartUntilExplicitRememberAndMissingLayoutsKeepTheirReference() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        _ = try display(f)
        let defaults = MemoryDefaults()
        let url = f.root.appendingPathComponent("Workspaces.json")
        let runtime = WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        let draft = try #require(runtime.continuitySettings(on: f.other.id))
        draft.keep = true
        draft.follow = true
        try #require(runtime.saveContinuity(draft, name: "Code", defaultFile: f.url.lastPathComponent) == nil)
        let stored = try #require(WorkspaceStore(url: url).load().first)
        #expect(stored.followsChanges == true)
        #expect(stored.checkpoint?.slots.count == 1)
        let restarted = WorkspaceRuntime(model: f.model, defaults: defaults, store: WorkspaceStore(url: url))
        let id = WorkspaceID(rawValue: stored.id)
        let available = try #require(restarted.continuitySettings(on: f.other.id))
        let entry = try #require(restarted.unpairedWorkspaces.first)
        #expect(available.entry == nil && entry.id == id)
        available.name = "Unsaved"
        #expect(!restarted.reconnect(entry, to: available))
        available.name = ""
        try #require(restarted.reconnect(entry, to: available))
        #expect(restarted.unpairedWorkspaces.isEmpty)
        #expect(!restarted.reconnect(entry, to: available))
        #expect(f.system.frameWriteCounts.isEmpty && f.system.applicationActivations.isEmpty)
        let paused = try #require(restarted.continuitySettings(on: f.other.id))
        #expect(paused.paused)
        try FileManager.default.removeItem(at: f.url)
        f.model.savedLayoutActions.refresh()
        #expect(restarted.saveContinuity(paused, name: "Code", defaultFile: stored.defaultLayoutFile) == nil)
        #expect(restarted.bindings.entry(for: draft.desktop)?.defaultLayoutFile == f.url.lastPathComponent)
        #expect(restarted.continuitySettings(on: f.other.id)?.paused == true)
        #expect(restarted.remember(id, on: draft.desktop))
        #expect(restarted.continuitySettings(on: f.other.id)?.paused == false)
    }
}
