// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// The layout takes Mail and Music from desktop 5 of the second display to desktop 1, beside Notes and Slides.
/// One app ignores the first Undo without an error. The windows that did go back must not stop the next Undo.
@MainActor @Suite(.appTestApplication) struct SavedLayoutPartialUndoTests {
    @MainActor private struct Scene {
        let world: DesktopWorld, applier: SavedLayoutApplier
        let mail: WindowID, music: WindowID, notes: WindowID, slides: WindowID
        let before: [WindowID: BTRect]
        var places: [UInt64?] { [mail, music, notes, slides].map { world.place($0) } }
        func undo() async {
            _ = await world.system.drive { await applier.undoLastApply() }
        }
    }

    /// - Parameter mode: The mode of desktop 1 before Apply. Desktop 5 is Manual.
    private func scene(_ mode: LayoutMode) async throws -> Scene {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        world.model.configuration.resultPills = .never
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let applier = try #require(world.model.savedLayoutApplier)
        world.identifyAllWindows(for: applier)
        let mail = world.add("Mail", on: 5), music = world.add("Music", on: 5)
        let notes = world.add("Notes", on: 1), slides = world.add("Slides", on: 1)
        await world.tour()
        if mode != .manual { world.model.setActiveMode(mode, on: world.screen.id); await world.settle() }
        // Notes becomes a tab behind Slides.
        if mode == .tabbed { world.model.performTabbed(.preset(.single, grouping: .keepTabGroups)); await world.settle() }
        return Scene(world: world, applier: applier, mail: mail, music: music, notes: notes, slides: slides, before: world.frames)
    }

    /// Adaptive and Tabbed cancel the whole Undo when a visible pane refuses. So a window outside the panes refuses in
    /// Adaptive, and a background tab in Tabbed.
    private func partlyUndone(_ mode: LayoutMode) async throws -> (Scene, stuck: WindowID) {
        let scene = try await scene(mode), world = scene.world
        let run = try await world.apply(DesktopWorld.columns("Mail", "Music", "Notes", "Slides"))
        await world.settle()
        try #require(run.result.placed == 4 && scene.places == [1, 1, 1, 1] && scene.applier.canUndo)
        let stuck = mode == .bento ? scene.music : scene.notes
        world.system.ignoredFrameWriteWindowIDs = [stuck]
        await scene.undo()
        world.system.ignoredFrameWriteWindowIDs = []
        await world.settle()
        try #require(world.frame(scene.mail) == scene.before[scene.mail] && world.place(scene.mail) == 5)
        try #require(world.frame(stuck) != scene.before[stuck] && scene.applier.canUndo, "\(scene.applier.message ?? "")")
        return (scene, stuck)
    }

    /// - Parameter leaves: The second display shows desktop 6 when the user chooses Undo again.
    @Test(arguments: [LayoutMode.manual, .bento, .tabbed], [false, true])
    func anotherUndoMovesOnlyTheWindowsThatDidNotGoBack(_ mode: LayoutMode, leaves: Bool) async throws {
        let scene = try await partlyUndone(mode).0, world = scene.world
        defer { world.close() }
        if leaves { await world.go(to: 6); await world.settle() }
        let writes = world.system.frameWriteCounts
        await scene.undo()
        await world.settle()
        #expect(world.frames == scene.before && scene.places == [5, 5, 1, 1], "\(scene.applier.message ?? "")")
        #expect(world.system.frameWriteCounts[scene.mail] == writes[scene.mail])
        #expect(world.session(1)?.mode == mode && !scene.applier.canUndo)
        let after = world.system.frameWriteCounts
        await scene.undo()
        #expect(world.system.frameWriteCounts == after && scene.applier.message == "There is no Apply to undo.")
    }

    /// Mail is back on desktop 5, but not in the way Undo left it. Then Undo leaves Notes where it is and never writes to Mail.
    @Test(arguments: ["moves", "resizes", "goes to another desktop during Undo", "is replaced during Undo", "its display leaves during Undo"])
    func aReturnedWindowMustStillBeInItsPlace(_ change: String) async throws {
        let (scene, stuck) = try await partlyUndone(.manual)
        let world = scene.world, mail = scene.mail, system = world.system, other = world.display(of: 5).id
        defer { world.close() }
        let writes = system.frameWriteCounts, left = world.frame(stuck)
        // The last checkpoint of Undo comes after Notes is back.
        world.model.savedLayoutInputCheckpoint = {
            guard world.frame(stuck) == scene.before[stuck] else { return true }
            switch change {
            case "goes to another desktop during Undo": system.desktopObservation?.windowMembership[mail] = [.init(rawValue: 6)]
            case "is replaced during Undo":
                system.pickerBindingRevision += 1
                system.pickerReboundAt[mail] = system.pickerBindingRevision
            case "its display leaves during Undo": system.desktopObservation?.currentSpaceByDisplay[other] = .init(rawValue: 6)
            default: break
            }
            return true
        }
        if change == "moves" { world.edit(mail) { $0.frame.origin.y += 40 } }
        if change == "resizes" { world.edit(mail) { $0.frame.size.width += 30 } }
        let changedBeforeUndo = change == "moves" || change == "resizes"
        await scene.undo()
        #expect(world.frame(stuck) == left, "\(scene.applier.message ?? "")")
        #expect(system.frameWriteCounts[stuck] == writes[stuck]! + (changedBeforeUndo ? 0 : 2))
        if changedBeforeUndo {
            #expect(scene.applier.message == "Mail is back on its display at a different size or position. Nothing was moved.")
        }
        #expect(system.frameWriteCounts[mail] == writes[mail])
        #expect(scene.applier.canUndo == (change != "is replaced during Undo"))
    }
}
