// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing
@testable import BetterTileApp

@MainActor struct WorkspaceSetupPageTests {
    private func draft(space: UInt64 = 1, entry: WorkspaceCatalog.Entry? = nil) -> WorkspaceContinuitySettings {
        WorkspaceContinuitySettings(
            desktop: .init(displayID: .init(rawValue: "Main"), spaceID: .init(rawValue: space)),
            entry: entry, navigation: nil, position: nil, originalPosition: nil,
            saved: entry != nil, following: false, paused: false, otherNames: ["Reading"]
        )
    }

    @Test func onlyACommittedSetupClearsTheSubmittedDraft() {
        let editor = WorkspaceSettingsEditor()
        let edits = draft()
        edits.name = "  Writing "
        edits.defaultMode = .tabbed
        editor.open(edits)
        #expect(editor.canSaveSetup && editor.canSaveDefaults && !editor.canRestoreSetup)
        editor.saveSetup(revision: 4) { revision, submitted in
            #expect(revision == 4 && submitted === edits)
            return "The display changed."
        }
        #expect(editor.error == "The display changed." && editor.draft === edits)
        editor.saveSetup(revision: 4) { _, submitted in
            #expect(submitted === edits)
            return nil
        }
        #expect(editor.error == nil && editor.draft === edits)
        let entry = WorkspaceCatalog.Entry(name: "Writing", defaultMode: .tabbed)
        let saved = draft(entry: entry)
        editor.refreshDraft(revision: 4) { saved }
        #expect(editor.draft === edits)
        editor.refreshDraft(revision: 5) { draft(space: 2, entry: entry) }
        #expect(editor.draft === edits)
        editor.refreshDraft(revision: 5) { saved }
        #expect(editor.draft === saved && editor.canRestoreSetup && !editor.canSaveDefaults)
    }

    @Test func invalidOrPendingEditsBlockSetupCommands() {
        let editor = WorkspaceSettingsEditor()
        // An established custom name cannot be cleared by a blank edit.
        let edits = draft(entry: .init(name: "Planning"))
        edits.defaultMode = .adaptive
        editor.open(edits)
        for name in ["", "  ", "READING", "Bad\nName"] {
            edits.name = name
            #expect(!editor.canSaveSetup && !editor.canRestoreSetup && !editor.canSaveDefaults)
            editor.saveSetup(revision: 1) { _, _ in
                Issue.record("Submitted invalid edits")
                return nil
            }
        }
        edits.name = "Writing"
        editor.open(draft(space: 2))
        #expect(!editor.canSaveSetup && !editor.canRestoreSetup && !editor.canSaveDefaults)
        editor.refreshDraft(revision: 2) { draft() }
        #expect(editor.draft === edits && editor.pending?.desktop.spaceID.rawValue == 2)
    }

    @Test func offAndAskApplyAtOnceButRestoreLastWaitsForConfirmation() {
        let editor = WorkspaceSettingsEditor()
        var applied: [RestoreOnLaunch] = []
        editor.chooseRestoreOnLaunch(.ask, current: .off, revision: 3) { applied.append($0) }
        editor.chooseRestoreOnLaunch(.ask, current: .ask, revision: 3) { applied.append($0) }
        #expect(applied == [.ask] && editor.restoreLastRevision == nil)
        editor.chooseRestoreOnLaunch(.last, current: .ask, revision: 3) { applied.append($0) }
        #expect(applied == [.ask] && editor.restoreLastRevision == 3)
        // Choosing another option closes the disclosure without storing Restore Last.
        editor.chooseRestoreOnLaunch(.off, current: .ask, revision: 3) { applied.append($0) }
        #expect(applied == [.ask, .off] && editor.restoreLastRevision == nil)
        // Leaving Restore Last needs no confirmation.
        editor.chooseRestoreOnLaunch(.ask, current: .last, revision: 4) { applied.append($0) }
        #expect(applied == [.ask, .off, .ask] && editor.restoreLastRevision == nil)
    }

    @Test func confirmingTheSetupTheUserSawStoresRestoreLastOnce() {
        let editor = WorkspaceSettingsEditor()
        var applied: [RestoreOnLaunch] = []
        editor.chooseRestoreOnLaunch(.last, current: .off, revision: 5) { applied.append($0) }
        editor.confirmRestoreLast(chosenAt: 5, revision: 5, eligible: true) { applied.append($0); return $0 }
        #expect(applied == [.last] && editor.error == nil && editor.restoreLastRevision == nil)
    }

    @Test(arguments: [(6, true), (5, false), (6, false)])
    func aChangedOrIneligibleSetupCannotBeConfirmed(revision: Int, eligible: Bool) {
        let editor = WorkspaceSettingsEditor()
        editor.chooseRestoreOnLaunch(.last, current: .ask, revision: 5) { _ in Issue.record("Applied early") }
        editor.confirmRestoreLast(chosenAt: 5, revision: revision, eligible: eligible) {
            Issue.record("Stored Restore Last for \($0) without a current setup")
            return $0
        }
        #expect(editor.error?.contains("choose Restore Last again") == true && editor.restoreLastRevision == nil)
    }

    @Test func restoreLastDisclosureNamesWhatRunsWithoutAsking() {
        let plain = WorkspaceSettingsPage.restoreLastDisclosure
        for phrase in ["sign-in", "last saved setup", "without asking", "visits desktops",
                       "asks before opening missing apps", "Quitting doesn’t save"] {
            #expect(plain.contains(phrase), "Missing \(phrase)")
        }
    }
}
