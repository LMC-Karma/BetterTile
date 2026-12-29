// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Save Setup, Restore Setup and Apply while something else happens, or while a part of them cannot work.
@MainActor @Suite(.appTestApplication) struct SetupAndApplyTests {
    /// An app that is gone makes Restore report a problem, although an empty desktop counts as restored.
    @Test func anAppThatIsGoneIsAProblem() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let id = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(id)
        world.model.savedLayoutApplier?.application = { _ in nil }
        await world.tour()
        world.model.configuration.resultPills = .problemsOnly
        let result = await world.restore()
        let feedback = world.model.lastActionFeedback
        #expect(result != nil && feedback?.kind != .success, "\(result ?? "-")")
    }

    /// The check box of the question counts while a command runs.
    @Test func dontAskCountsWhileApplyRuns() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        world.runtime.reviewLaunch(launchedAtLogin: false) { _ in }
        let panel = try #require(world.runtime.launchPanel)
        panel.prompt.dontAskAgain = true
        var answered = false
        world.onVisit = { [unowned world] _ in
            guard !answered else { return }
            answered = true
            #expect(world.runtime.setup.busy && world.runtime.launchPanel != nil)
            panel.finish(.cancel)
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        try #require(answered && run.result.placed == 2 && world.runtime.launchPanel == nil)
        #expect(world.defaults.string(forKey: "BetterTileRestoreOnLaunch") == "off")
        #expect(!world.runtime.setup.restoreOnLaunch)
    }

    /// A window that appears on the way makes the trip needless. Focus mode there stays on.
    @Test func focusModeStaysWhenNoWindowIsNeeded() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2), notes = world.add("Notes", on: 2)
        await world.tour()
        await world.go(to: 2)
        await world.startFocusMode(brave)
        await world.go(to: 1); await world.settle()
        try #require(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
        world.onVisit = { [unowned world] space in
            guard space == 2 else { return }
            world.onVisit = nil
            world.add("Brave", on: 1)
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Brave"))
        await world.settle()
        try #require(run.result.placed == 2 && world.carried.isEmpty && world.place(brave) == 2)
        #expect(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
        #expect(world.system.windows.first { $0.id == notes }?.isMinimized == true)
    }

    /// A hidden app counts with the windows that BetterTile knows.
    @Test func aHiddenAppHasNoEndlessWindows() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 2)
        await world.tour()
        world.edit(mail) { $0.isHidden = true }
        let run = try await world.apply(DesktopWorld.columns("Mail|Notes", "Mail"))
        try #require(run.result.placed == 2)
        #expect(world.newWindows.isEmpty && world.place(notes) == 1, "\(world.newWindows) \(world.carried)")
    }

    /// A saved setup does not decide which window a layout takes.
    @Test(arguments: [false, true]) func applyTakesTheWindowThatCameHere(_ withSetup: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 1)
        await world.tour()
        if withSetup { try #require(await world.save() == nil) }
        await world.move(notes, to: 2)
        world.onVisit = { [unowned world] space in
            guard space == 2 else { return }
            world.onVisit = nil
            world.add("Notes", on: 1)
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        #expect(run.result.placed == 2 && world.carried.isEmpty && world.place(notes) == 2, "\(world.carried), \(run.presentation.message)")
    }

    /// The same layout again during Save Current Layout is a new Apply.
    @Test func theSameLayoutWaitsForACapture() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let file = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(DesktopWorld.columns("Mail", "Notes"))).lastPathComponent
        world.model.savedLayoutActions.refresh()
        try #require(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.settle(5)
        let first = try #require(applier.lastRun)
        await world.startFocusMode(mail)
        world.leaveTheDockLate([notes], after: .milliseconds(900))
        world.model.saveCurrentLayout(on: world.screen.id)
        await world.system.advance(by: .milliseconds(50))
        try #require(applier.isBusy && !applier.isApplying)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.settle(5)
        #expect(applier.lastRun?.date != first.date)
    }

    /// A layout that got no window did not work.
    @Test func aLayoutWithoutWindowsIsNotArranged() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        await world.tour()
        world.launcher.quit = ["com.example.Notes", "com.example.Mail"]
        world.launcher.opens = { _ in }
        let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        #expect(!run.presentation.title.contains("already arranged") && run.status != .applied)
    }

    /// A window that has its place and is too wide counts for one pane.
    @Test func aWideWindowFillsOnePane() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let area = world.screen.visibleFrame
        world.add("Paint", on: 1, minimum: .init(width: area.size.width + 80, height: 200))
        let second = world.add("Paint", on: 2)
        await world.tour()
        let run = try await world.apply(DesktopWorld.halves("Paint", "Paint"))
        #expect(world.place(second) == 1 && run.result.placed == 2)
    }

    /// An Apply during Save Current Setup starts after it, on the desktop where the user was.
    @Test func applyWaitsForSaveSetup() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let music = world.add("Music", on: 1); world.add("Mail", on: 2); world.add("Notes", on: 3)
        await world.tour()
        let original = world.frame(music)
        let applier = try #require(world.model.savedLayoutApplier)
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.onPause = { [unowned world] in
            guard world.runtime.setup.busy, world.current != 1 || world.runtime.setup.progress?.contains("Desktop 1") == true else { return }
            world.onPause = nil
            applier.start(DesktopWorld.halves("Mail", "Notes"), displayID: world.screen.id)
            #expect(!applier.isBusy)
        }
        #expect(await world.save() == nil)
        #expect(world.frame(music) == original && world.saved.map(\.slots.count) == [1, 1, 1])
        _ = await world.system.waitFor(timeout: .seconds(600)) { !applier.isBusy && applier.lastRun != nil }
        await world.settle()
        #expect(applier.lastRun?.result.placed == 2 && world.current == 1 && world.carried.count == 2 && world.frame(music) == original)
    }

    /// A window that closes on another desktop after Save read it is not in the save.
    @Test func aWindowThatClosesDuringSaveIsLeftOut() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let other = world.add("Notes", on: 2)
        await world.tour()
        world.onPause = { [unowned world] in
            guard world.runtime.setup.progress?.contains("Checking Desktop 1") == true else { return }
            world.onPause = nil
            world.remove(other)
        }
        #expect(await world.save() == nil)
        #expect(world.onPause == nil && world.saved(with: "Mail") != nil && world.saved(with: "Notes") == nil)
    }

    /// A window of this desktop in the Dock comes before one of another desktop.
    @Test(arguments: [false, true]) func theWindowInTheDockHereComesFirst(_ withSetup: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let old = world.add("Notes", on: 1)
        await world.tour()
        if withSetup { try #require(await world.save() == nil) }
        await world.move(old, to: 2)
        let local = world.add("Notes", on: 1)
        await world.settle()
        world.minimize(local)
        await world.settle()
        let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        #expect(run.result.placed == 2 && world.place(old) == 2 && world.place(local) == 1 && world.carried.isEmpty)
    }

    /// The review comes before BetterTile visits a desktop or ends Focus mode.
    @Test func theReviewComesBeforeAnyChange() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2)
        world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        world.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        await world.go(to: 2); await world.startFocusMode(brave)
        await world.go(to: 1); await world.settle()
        try #require(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
        var beforeReview = false, endedBeforeReview = false
        world.onVisit = { [unowned world] space in
            if space == 2 && world.prompts.isEmpty { beforeReview = true }
        }
        world.onPause = { [unowned world] in
            if world.prompts.isEmpty && world.model.focusModeDesktops.isEmpty { endedBeforeReview = true }
        }
        #expect(await world.restore() == nil)
        #expect(world.prompts.count == 1 && !beforeReview && !endedBeforeReview)
    }

    /// A review allows only the apps that it named.
    @Test func onlyNamedAppsOpen() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        world.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        world.remove(notes)
        world.launcher.quit = ["com.example.Notes"]
        await world.tour()
        var changed = false
        world.onVisit = { [unowned world] space in
            guard space == 2 && world.prompts.count == 1 && !changed else { return }
            changed = true
            world.remove(mail)
            world.launcher.quit.insert("com.example.Mail")
        }
        _ = await world.restore()
        try #require(changed && world.prompts.count == 1)
        #expect(world.launcher.launches == ["com.example.Notes"])
    }

    /// A command that stops says what it already did.
    @Test func aStoppedCommandNamesWhatItDid() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2)
        world.add("Notes", on: 2)
        await world.tour()
        await world.go(to: 2); await world.startFocusMode(brave)
        await world.go(to: 1); await world.settle()
        try #require(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
        world.onVisit = { [unowned world] space in if space == 2 { world.clicks = 500 } }
        let result = await world.save()
        try #require(world.model.focusModeDesktops.isEmpty)
        #expect(result?.contains("Nothing was changed") == false)
    }

    /// An Apply that waits belongs to the desktop where the user chose it.
    @Test func aWaitingApplyKeepsItsDesktop() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        world.add("Music", on: 2)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let first = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        let file = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(DesktopWorld.halves("Mail", "Notes"))).lastPathComponent
        world.model.savedLayoutActions.refresh()
        await world.startFocusMode(mail)
        world.leaveTheDockLate([notes], after: .milliseconds(900))
        world.model.saveCurrentLayout(on: world.screen.id)
        await world.system.advance(by: .milliseconds(50))
        try #require(applier.isBusy && !applier.isApplying && world.current == 1)
        try #require(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.go(to: 2)
        await world.settle(12)
        #expect(applier.lastRun?.date != first.date && applier.lastRun?.result.placed == 2)
        #expect(world.place(mail) == 1 && world.place(notes) == 1 && world.carried.isEmpty)
    }

    /// A desktop whose windows never stand still keeps its earlier save.
    @Test func aRestlessDesktopKeepsItsSave() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = try #require(world.saved(with: "Notes"))
        world.edit(notes) { $0.frame.origin.x += 80 }
        world.onLook = { [unowned world] in world.edit(notes) { $0.frame.origin.x += 9 } }
        world.onPause = { [unowned world] in world.edit(notes) { $0.frame.origin.x += 9 } }
        let result = await world.save()
        #expect(world.saved(with: "Notes") == earlier && result?.contains("The windows kept changing.") == true)
    }

    /// Escape during Save Current Setup also drops the Apply that waits for it.
    @Test func escapeDropsAWaitingApply() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Music", on: 1)
        let mail = world.add("Mail", on: 2)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        world.onVisit = { [unowned world] _ in
            world.onVisit = nil
            applier.start(DesktopWorld.halves("Mail"), displayID: world.screen.id)
            world.runtime.cancelSetup()
        }
        _ = await world.save()
        await world.settle(5)
        #expect(applier.lastRun == nil && world.place(mail) == 2)
    }

    /// A pill for a restore with a missing app is a warning. An extra note alone is not.
    @Test(arguments: [true, false]) func aMissingAppMakesTheResultAWarning(_ isGone: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        if isGone {
            world.remove(notes)
            world.launcher.quit = ["com.example.Notes"]
            world.launcher.opens = { _ in }
            await world.tour()
        }
        #expect(await world.restore() == nil)
        #expect(world.model.lastActionFeedback?.kind == (isGone ? .warning : .success))
    }

    /// An open window that is free fills a pane without a change of the other panes.
    @Test func aFreeWindowComesFirst() {
        let demand = SavedLayoutDemand(panes: [.init(slotID: "a", apps: ["Mail", "Notes"], app: "mail"), .init(slotID: "b", apps: ["Mail", "Music"])])
        let result = demand.allocation(open: { ["notes": 1, "music": 1][$0, default: 0] }, canOpen: { _ in true })
        #expect(result.chosen == ["b": "music"] && result.coming == ["music": 1] && result.unfilled.isEmpty)
    }

    /// An app that is closed gives one window, so a pane with a second choice does not stay empty.
    @Test func aClosedAppGivesOneWindow() {
        let demand = SavedLayoutDemand(panes: [.init(slotID: "a", apps: ["Mail", "Notes"]), .init(slotID: "b", apps: ["Mail"])])
        let result = demand.allocation(open: { _ in 0 }, canOpen: { _ in true })
        #expect(result.chosen == ["a": "notes", "b": "mail"] && result.coming == ["mail": 1, "notes": 1])
    }
}
