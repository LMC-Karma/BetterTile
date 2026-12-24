// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication)
struct WorkspaceContinuitySettingsTests {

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
        let result = runtime.saveContinuity(draft, name: failure == "name" ? "  " : "Code",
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
        let observation = try #require(f.system.desktopObservation)
        let rebound = restarted.bindings.rebind(id, to: draft.desktop, observation: observation)
        try #require(rebound)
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
