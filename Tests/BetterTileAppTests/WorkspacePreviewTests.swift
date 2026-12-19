// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

#if DEBUG
import BetterTileCore
import Testing
@testable import BetterTileApp

struct WorkspacePreviewTests {
    @Test @MainActor func searchingWorkspaceAndCommittingSelectsTheExactSafariWindow() throws {
        var model = try WorkspacePreview()
        let before = model.desks
        let picker = WindowSwitcherSession(rows: model.switcherRows, focusedID: model.focusedID) { target in
            if let target { model.focus(target) }
        }
        picker.search("Research")
        #expect(picker.results.map(\.title) == ["Field guide", "Research paper"])
        #expect(model.desks == before)
        picker.commit()
        #expect(model.current == .research)
        #expect(model.visible.map(\.title) == ["Field guide"])
        #expect(model.desks[.drafting] == before[.drafting])
    }

    @Test func reopeningUsesNewWindowsAndRetainsTheSelectedTab() throws {
        var model = try WorkspacePreview()
        let old = try #require(model.windows.first { $0.title == "Field guide" })
        let original = model.desks[.drafting]
        model.focus(old.id)
        try model.reopen()
        #expect(model.visible.map(\.title) == [old.title])
        #expect(!model.recent.contains(old.id))
        #expect(model.desks[.drafting] == original)
        model.visit(.drafting)
        model.focus(old.id)
        #expect(model.current == .drafting)
    }

    @Test func changingTheDefaultDoesNotMoveWindowsOrEditTheOtherWorkspace() throws {
        var model = try WorkspacePreview()
        let original = model.desks
        let file = WorkspacePreview.Desktop.research.file
        model.setDefault(file)
        #expect(model.defaultFile == file)
        #expect(model.desks == original)
        try model.applyDefault()
        #expect(model.visible.count == 1)
        #expect(model.desks[.research] == original[.research])
        model.undo()
        #expect(model.desks == original)
        model.setDefault(nil)
        try model.applyDefault()
        #expect(model.desks == original)
        model.visit(.research)
        #expect(model.defaultFile == file)
    }

    @Test func filteredDockAndSwitcherSelectionsReachTheSameWindow() throws {
        var dock = try WorkspacePreview()
        var keyboard = dock
        let rows = dock.switcherRows.filter { $0.appName == "Safari" }
        #expect(rows.map(\.workspaceLabel) == ["Research", "Drafting"])
        let target = try #require(rows.first)
        let card = DockCompanionDrawer.Window(id: target.id, appName: target.appName,
                                               title: target.title, workspace: target.workspaceLabel)
        #expect(card.label.contains("Research"))
        let selector = try #require(keyboard.switcherRows.first { $0.matches("Field guide") })
        keyboard.focus(selector.id)
        dock.focus(card.id)
        #expect(dock.current == .research)
        #expect(dock.focusedID == selector.id)
        #expect(dock.desks == keyboard.desks)
        #expect(dock.recent == keyboard.recent)
    }

    @Test func applyAndUndoPreserveOtherDesktop() throws {
        var model = try WorkspacePreview()
        let desks = model.desks
        try model.applyDefault()
        #expect(model.desks[.drafting] != desks[.drafting])
        #expect(model.desks[.research] == desks[.research])
        model.undo()
        #expect(model.desks == desks)
        #expect(model.previous == nil)
    }

    @Test func selectingTheOtherSafariRevealsItsHiddenTab() throws {
        var model = try WorkspacePreview()
        let original = model.desks[.drafting]
        let target = try #require(model.windows.first { $0.title == "Field guide" }?.id)
        model.visit(.research)
        #expect(model.visible.map(\.title) == ["Research paper"])
        model.visit(.drafting)
        model.focus(target)
        #expect(model.current == .research)
        #expect(model.visible.map(\.id) == [target])
        #expect(model.recent.first == target)
        #expect(model.desks[.drafting] == original)
        model.visit(.drafting)
        model.visit(.research)
        #expect(model.visible.map(\.id) == [target])
    }

    @Test func staleSelectionHasNoEffectAndUndoWaitsForItsOwner() throws {
        var model = try WorkspacePreview()
        try model.applyDefault()
        let applied = model.desks
        let recent = model.recent
        model.focus(.init(rawValue: "closed"))
        #expect(model.current == .drafting)
        #expect(model.recent == recent)
        #expect(model.previous != nil)
        model.visit(.research)
        model.undo()
        #expect(model.previous == nil)
        #expect(model.desks == applied)
        model.visit(.drafting)
        #expect(model.previous != nil)
        model.undo()
        #expect(model.desks != applied)
    }

    @Test func aLaterApplyReplacesTheDisplayCheckpoint() throws {
        var model = try WorkspacePreview()
        try model.applyDefault()
        let first = model.desks[.drafting]
        let target = try #require(model.windows.first { $0.title == "Field guide" }?.id)
        model.focus(target)
        try model.applyDefault()
        #expect(model.previous != nil)
        model.visit(.drafting)
        #expect(model.previous == nil)
        model.undo()
        #expect(model.desks[.drafting] == first)
    }
}
#endif
