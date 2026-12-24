// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication) struct WorkspaceUndoIdentityTests {
    @Test(arguments: ["before Undo", "during Undo", "unrelated window"])
    func undoChecksOnlyTheReviewedBindings(_ change: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let applier = try #require(f.model.savedLayoutApplier)
        applier.observesKeyboard = false
        let system = f.system
        let window = system.windows[0]
        let desktop = try #require(f.model.workspaceDesktop(on: f.other.id)?.0)
        let choices = ["one": window.id]
        let state = try applier.snapshot()
        let review = try #require(applier.restoreReview(f.document, on: desktop, choices: choices, in: state))
        await applier.apply(f.document, displayID: f.other.id, choices: choices, requiring: desktop, reviewed: review)
        let run = try #require(applier.lastRun)
        try #require(applier.canUndo(run) && system.windows[0].frame != window.frame)
        let writes = system.frameWriteCounts[window.id, default: 0]
        let sweeps = system.completeSweepCount
        func rebind(_ id: WindowID) {
            system.pickerBindingRevision += 1
            system.pickerReboundAt[id] = system.pickerBindingRevision
        }
        if change == "during Undo" {
            f.model.savedLayoutInputCheckpoint = {
                rebind(window.id)
                return false // Recovery must not write the Apply frame to the replacement.
            }
        } else {
            rebind(change == "before Undo" ? window.id : WindowID(rawValue: "other"))
        }
        let available = change != "before Undo"
        #expect(applier.canUndo == available)
        #expect(applier.canUndo(on: f.other.id) == available)
        #expect(applier.canUndo(run) == available)
        #expect(system.completeSweepCount == sweeps)
        await applier.undoLastApply(displayID: f.other.id)
        #expect(system.frameWriteCounts[window.id] == writes + (available ? 1 : 0))
        #expect((system.windows[0].frame == window.frame) == available)
        #expect(!applier.canUndo)
        if change != "unrelated window" { #expect(applier.message == SavedLayoutApplier.undoExpired) }
    }
}
