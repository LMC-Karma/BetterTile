// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct WorkspaceInputWaitTests {
    @Test(arguments: [true, false])
    func aStoppedVisitToFocusModeIsNotProofOfTyping(keepsStopping: Bool) async throws {
        let world = try makeWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        let browser = world.add("Browser", on: 2)
        let notes = world.add("Notes", on: 2), music = world.add("Music", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let before = try #require(world.saved(with: "Browser"))
        await world.go(to: 2)
        await world.startFocusMode(browser)
        world.remove(browser)
        await world.go(to: 1)
        world.open("Maps")
        await world.settle()
        try #require(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
        try #require(world.place(notes) == nil && world.place(music) == nil)

        var pauses = 0
        world.onPause = { pauses += 1 }
        world.stoppedVisits = Set(1...(keepsStopping ? 100 : 3))
        let problem = await world.save()
        if keepsStopping {
            #expect(problem?.contains("Desktop 2") == true, "\(problem ?? "-") after \(pauses) pauses and \(world.visitTries) visits")
            #expect(world.visitTries < 10 && world.saved(with: "Maps") != nil)
            #expect(world.model.lastActionFeedback?.kind == .warning && world.model.keptFocusModes.isEmpty)
            #expect(world.saved(with: "Browser") == before)
            #expect(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
            world.remove(mail)
            world.launcher.quit = ["com.example.Mail"]
            await world.settle()
            let restored = await world.restore()
            #expect(restored?.contains("Desktop 2") == true && restored?.contains("Focus mode") == true)
            #expect(world.launcher.launches == ["com.example.Mail"])
            #expect(world.system.windows.contains { $0.bundleIdentifier == "com.example.Mail" && world.place($0.id) == 1 })
            #expect(world.place(notes) == nil && world.place(music) == nil && world.newWindows.isEmpty)
            #expect(world.saved(with: "Browser") == before && world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
            world.stoppedVisits = []
            #expect(await world.save() == nil)
        } else { #expect(problem == nil) }
        #expect(world.current == 1 && world.place(notes) == 2 && world.place(music) == 2)
        #expect(world.saved(with: "Browser") == nil && world.saved(with: "Notes")?.slots.count == 2)
    }

    @Test(arguments: ["minimized", "unlocated", "hidden", "both minimized"])
    func restoreLeavesTheOtherWindowOfAnAppInFocusMode(_ peer: String) async throws {
        let world = try makeWorld(mode: .bento)
        defer { world.close() }
        let first = world.add("Notes", on: 1, process: 200)
        world.add("Mail", on: 1)
        let browser = world.add("Browser", on: 2)
        let second = world.add("Notes", on: 2, process: 200)
        let maps = world.add("Maps", on: 3)
        await world.tour()
        try #require(await world.save() == nil)
        let before = world.saved
        await world.go(to: 2)
        await world.startFocusMode(browser)
        world.remove(browser)
        await world.go(to: 1)
        let hasLocalWindow = peer == "both minimized"
        if hasLocalWindow { world.minimize(first) } else { world.remove(first) }
        world.remove(maps)
        world.launcher.quit = ["com.example.Maps"]
        await world.settle()
        try #require(world.place(second) == nil && world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
        if peer == "unlocated" { world.system.minimizedMembership[second] = nil }
        if peer == "hidden" { world.edit(second) { $0.isHidden = true } }
        // The next visit could succeed, so Restore must not try again to fetch Notes.
        world.stoppedVisits = [1, 2, 3, 4]
        let problem = try #require(await world.restore())
        #expect(problem.contains("Desktop 2") && problem.contains("Focus mode"), "\(problem)")
        if hasLocalWindow { #expect(world.place(first) == 1) } else { #expect(problem.contains("Notes"), "\(problem)") }
        #expect(world.current == 1 && world.visits.contains(3) && !world.visits.contains(2))
        #expect(world.launcher.launches == ["com.example.Maps"] && world.newWindows.isEmpty && world.carryTries.isEmpty)
        #expect(world.system.windows.contains { $0.bundleIdentifier == "com.example.Maps" && world.place($0.id) == 3 })
        #expect(world.system.windows.first { $0.id == second }?.isMinimized == true)
        #expect(world.system.windows.first { $0.id == second }?.isHidden == (peer == "hidden"))
        #expect(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2] && world.saved == before)
    }

    @Test func restoreDoesNotCountEmptyDesktopsWhenAllSavedWindowsAreInFocusMode() async throws {
        let world = try makeWorld(mode: .bento)
        defer { world.close() }
        let browser = world.add("Browser", on: 2), notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let before = world.saved
        await world.go(to: 2)
        await world.startFocusMode(browser)
        world.remove(browser)
        await world.go(to: 1)
        await world.settle()
        world.stoppedVisits = Set(1...100)
        let problem = try #require(await world.restore())
        #expect(problem.contains("Desktop 2") && problem.contains("Focus mode") && !problem.contains("desktops restored"))
        #expect(world.place(notes) == nil && world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.saved == before && world.model.keptFocusModes.isEmpty)
    }

    @Test(arguments: [true, false]) func repeatedInputStillStopsSetupAndKeepsFocusMode(saving: Bool) async throws {
        let world = try makeWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let browser = world.add("Browser", on: 2), notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let before = world.saved
        await world.go(to: 2)
        await world.startFocusMode(browser)
        await world.go(to: 1)
        await world.settle()
        world.stoppedVisits = [1]
        var pauses = 0
        world.onPause = { [unowned world] in
            pauses += 1
            if world.visitTries == 1 && pauses.isMultiple(of: 3) { world.clicks = 1 }
        }
        let problem = saving ? await world.save() : await world.restore()
        #expect(problem?.contains("Mac stayed in use") == true)
        #expect(world.visitTries == 1 && world.current == 1 && world.place(notes) == nil)
        #expect(world.saved == before && world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
    }

    @Test(arguments: [0, 2]) func saveReadsEveryWindowWithoutAVisitWhileControlIsDown(initialClicks: Int) async throws {
        let world = try makeWorld()
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()

        world.clicks = initialClicks
        try await run(world)
        #expect(world.clicks == 0)
        #expect(world.runtime.setup.problem == nil)
        #expect(world.saved(with: "Mail") != nil && world.saved(with: "Notes") != nil)
        #expect(world.visitTries == 0 && world.prompts.isEmpty && world.system.frameWriteCounts.isEmpty)
    }

    @Test func secureInputBlocksEvenAReadInPlace() async throws {
        let world = try makeWorld()
        defer { world.close() }
        world.add("Mail", on: 1)
        await world.tour()
        world.passwords.stay = true
        try await run(world)
        #expect(world.runtime.setup.problem?.contains("password field") == true)
        #expect(world.saved.isEmpty && world.visitTries == 0 && world.prompts.isEmpty)
    }

    /// Only the missing evidence needs a visit. A single hold must not run
    /// the entire wait again for every desktop and every retry.
    @Test(arguments: [true, false]) func aRequiredVisitWaitsForRelease(releases: Bool) async throws {
        let world = try makeWorld()
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = try #require(world.saved(with: "Notes"))
        world.add("Maps", on: 2)
        world.add("Music", on: 4)
        for space in [UInt64(2), 3] {
            world.system.desktopObservation?.windowMembership[.init(rawValue: "999:\(space)")] = [.init(rawValue: space)]
        }
        var pauses = 0
        world.onPause = { pauses += 1 }
        world.onVisit = { [unowned world] space in
            #expect(releases && pauses >= 5)
            world.system.desktopObservation?.windowMembership[.init(rawValue: "999:\(space)")] = nil
        }
        try await run(world, holding: { !releases || pauses < 5 })
        #expect(world.current == 1 && world.saved(with: "Music") != nil)
        if releases {
            #expect(world.runtime.setup.problem == nil)
            #expect(world.visits.contains(2) && world.visits.contains(3))
            #expect(world.saved(with: "Maps")?.slots.count == 2)
        } else {
            let problem = try #require(world.runtime.setup.problem)
            #expect(problem.contains("Desktop 2") && problem.contains("Desktop 3") && problem.contains("modifier"))
            #expect(world.visitTries == 0 && pauses < 30, "\(pauses) pauses")
            #expect(world.saved(with: "Notes") == earlier && world.saved(with: "Maps") == nil)
        }
    }

    @Test(arguments: [true, false]) func aHeldKeyCannotAnswerAQuestion(saving: Bool) async throws {
        let world = try makeWorld()
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        let before = world.saved
        world.remove(mail)
        await world.settle()
        world.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        try await run(world, command: saving ? .save(nil) : .restore)
        #expect(world.runtime.setup.problem?.contains("modifier") == true)
        #expect(world.prompts.isEmpty && world.visitTries == 0 && world.launcher.launches.isEmpty)
        #expect(world.saved == before)
    }

    @Test(arguments: [true, false]) func aMissingFocusDesktopCannotLoseItsReservation(saving: Bool) async throws {
        let world = try makeWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let browser = world.add("Browser", on: 2)
        world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let before = world.saved
        await world.go(to: 2)
        await world.startFocusMode(browser)
        await world.go(to: 1)
        await world.settle()

        world.stoppedVisits = Set(1...100)
        world.onPause = { [unowned world] in
            guard !world.model.keptFocusModes.isEmpty else { return }
            let display = world.screen.id
            world.system.desktopObservation?.desktopOrder[display]?.removeAll { $0.rawValue == 2 }
            world.system.desktopObservation?.knownSpacesByDisplay[display]?.remove(.init(rawValue: 2))
        }
        let result = saving ? await world.save() : await world.restore()
        #expect(result?.contains("Focus mode") == true, "\(result ?? "-")")
        #expect(world.saved == before && world.model.keptFocusModes.isEmpty)
    }

    @Test func aLayoutCannotVisitWhileAModifierStaysDown() async throws {
        let world = try makeWorld()
        defer { world.close() }
        world.add("Mail", on: 1)
        await world.tour()
        var pauses = 0
        world.onPause = { pauses += 1 }
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            actions.input = { _ in .modifier }
            return actions
        }
        let visit = try #require(world.model.savedLayoutApplier?.goTo)
        do {
            try await visit(.init(displayID: world.screen.id, spaceID: .init(rawValue: 2)), false)
            Issue.record("The requested desktop never appeared")
        } catch {
            #expect(error.localizedDescription.contains("modifier"))
        }
        #expect(world.current == 1 && world.visitTries == 0 && pauses < 30, "\(pauses) pauses")
    }

    private func makeWorld(mode: LayoutMode = .manual) throws -> DesktopWorld {
        let world = try DesktopWorld(mode: mode)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        return world
    }

    private func run(_ world: DesktopWorld, command: WorkspaceRuntime.SetupCommand = .save(nil),
                     holding: @escaping () -> Bool = { true }) async throws {
        var actions = world.actions
        let quiet = actions.inputIsQuiet
        actions.input = { since in
            guard quiet(since) else { return .busy }
            return holding() ? WindowCoordinator.modifierInput(keyboard: .maskControl, session: .maskControl, lastChange: 60) : .quiet
        }
        let runtime = world.runtime
        try #require(runtime.beginSetup(command, revision: runtime.setup.revision, actions: { actions }, launcher: world.launcher) == nil)
        try #require(await world.system.waitFor(timeout: .seconds(100)) { !runtime.setup.busy })
    }
}
