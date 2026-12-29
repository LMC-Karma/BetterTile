// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// The user picks a window for a pane, and the layout has to bring other windows too.
@MainActor @Suite(.appTestApplication) struct SavedLayoutChosenWindowTests {
    private func desktop(_ mode: LayoutMode = .manual, twoDisplays: Bool = false) throws -> DesktopWorld {
        let world = try DesktopWorld(mode: mode, twoDisplays: twoDisplays)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        return world
    }

    private func choose(_ window: WindowID, for document: SavedLayoutDocument, in world: DesktopWorld) async throws -> SavedLayoutApplySession {
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let session = SavedLayoutApplySession(applier: applier)
        session.review(document: document, displayID: world.screen.id)
        try #require(session.choose(window: window, forSlot: document.slots[0].id), "\(session.problem ?? "-")")
        return session
    }

    /// Apply waits for Save Current Setup, and the chosen window goes away meanwhile. Nothing opens or moves.
    /// The next click uses the other window.
    @Test(arguments: ["closed", "minimized", "hidden", "other desktop"], ["closed", "on another desktop"])
    func aQueuedApplyStopsBeforeItBringsWindows(_ ending: String, notes state: String) async throws {
        let world = try desktop()
        defer { world.close() }
        let other = world.add("Mail", on: 1), chosen = world.add("Mail", on: 1)
        let notes = state == "closed" ? nil : world.add("Notes", on: 3)
        if notes == nil { world.launcher.quit = ["com.example.Notes"] }
        await world.tour()
        let document = DesktopWorld.columns("Mail", "Notes"), applier = try #require(world.model.savedLayoutApplier)
        let session = try await choose(chosen, for: document, in: world)
        try #require(world.runtime.beginSetup(.save(nil), revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher) == nil)
        session.apply(document: document, displayID: world.screen.id)
        try #require(applier.waitingRequest == .apply && world.runtime.setup.busy)
        switch ending {
        case "closed": world.remove(chosen)
        case "minimized": world.minimize(chosen)
        case "hidden": world.edit(chosen) { $0.isHidden = true }
        default: world.system.desktopObservation?.windowMembership[chosen] = [.init(rawValue: 2)]
        }
        let frames = world.frames
        await world.finishCommand()
        #expect(world.launcher.launches + world.newWindows == [] && world.carried.isEmpty, "\(world.launcher.launches) \(world.newWindows) \(world.carried)")
        #expect(world.frames == frames && world.current == 1 && notes.map { world.place($0) == 3 } != false)
        #expect(applier.lastRun?.result.placed == 0 && session.problem == SavedLayoutApplySession.unavailableChoice, "\(applier.message ?? "-")")
        #expect(session.choices.isEmpty)
        session.apply(document: document, displayID: world.screen.id)
        await world.finishCommand()
        #expect(applier.lastRun?.result.placed == 2 && applier.lastPlan?.assignments["pane-0"] == other, "\(applier.message ?? "-")")
    }

    /// Two apps are missing in the same count. Notes starts first.
    /// If the chosen window closes, Pages must stay where it was.
    @Test(arguments: [true, false]) func losingAChoiceStopsTheNextAppInTheSamePass(_ closed: Bool) async throws {
        let world = try desktop()
        defer { world.close() }
        world.add("Mail", on: 1)
        let chosen = world.add("Mail", on: 1)
        let pages = closed ? nil : world.add("Pages", on: 2)
        world.launcher.quit = ["com.example.Notes"]
        if closed { world.launcher.quit.insert("com.example.Pages") }
        world.launcher.opens = { [unowned world] app in
            if app == "com.example.Notes" {
                world.open("Notes")
                world.remove(chosen)
            } else { world.open("Pages") }
        }
        await world.tour()
        let document = DesktopWorld.columns("Mail", "Notes", "Pages")
        let session = try await choose(chosen, for: document, in: world)
        session.apply(document: document, displayID: world.screen.id)
        await world.finishCommand()
        #expect(session.problem == SavedLayoutApplySession.unavailableChoice)
        #expect(world.launcher.launches == ["com.example.Notes"] && world.newWindows.isEmpty)
        #expect(world.carried.isEmpty && pages.map { world.place($0) == 2 } != false)
    }

    /// Notes quits without a window, and the chosen window closes at the same time. The next app of the pane stays closed.
    @Test func aChoiceLostBetweenTwoAppsOpensNoMoreApps() async throws {
        let world = try desktop()
        defer { world.close() }
        world.add("Mail", on: 1)
        let chosen = world.add("Mail", on: 1)
        world.launcher.quit = ["com.example.Notes", "com.example.Pages"]
        world.launcher.opens = { [unowned world] app in
            if app == "com.example.Notes" { world.launcher.quit.insert(app); world.remove(chosen) } else { world.open("Pages") }
        }
        await world.tour()
        let document = DesktopWorld.columns("Mail", "Notes|Pages"), applier = try #require(world.model.savedLayoutApplier)
        let session = try await choose(chosen, for: document, in: world), frames = world.frames.filter { $0.key != chosen }
        session.apply(document: document, displayID: world.screen.id)
        await world.finishCommand()
        #expect(world.launcher.launches == ["com.example.Notes"] && world.newWindows.isEmpty && world.frames == frames)
        #expect(session.problem == SavedLayoutApplySession.unavailableChoice && applier.lastRun?.result.placed == 0, "\(applier.message ?? "-")")
    }

    /// Notes comes from the other desktop of the display with the chosen window. The chosen window is out of sight
    /// for that time, but it is still there. Mail opens no other one, and its second window stays.
    @Test(arguments: ["one window", "two windows", "closes meanwhile"])
    func aChosenWindowStaysChosenWhileItsDisplayShowsAnotherDesktop(_ mail: String) async throws {
        let world = try desktop(twoDisplays: true)
        defer { world.close() }
        let chosen = world.add("Mail", on: 5), notes = world.add("Notes", on: 6), closes = mail == "closes meanwhile"
        let second = mail == "two windows" ? world.add("Mail", on: 3) : nil
        await world.tour()
        let document = DesktopWorld.columns("Mail", "Notes"), applier = try #require(world.model.savedLayoutApplier)
        let session = try await choose(chosen, for: document, in: world)
        if closes { world.onVisit = { [unowned world] in if $0 == 6 { world.remove(chosen) } } }
        session.apply(document: document, displayID: world.screen.id)
        await world.finishCommand()
        #expect(world.launcher.launches + world.newWindows == [], "\(world.launcher.launches) \(world.newWindows)")
        #expect(world.place(notes) == 1 && second.map { world.place($0) == 3 } != false && world.shown(on: .init(rawValue: "other")) == 5)
        #expect(closes || world.place(chosen) == 1 && applier.lastPlan?.assignments["pane-0"] == chosen, "\(applier.message ?? "-")")
        #expect((session.problem == SavedLayoutApplySession.unavailableChoice) == closes && applier.lastRun?.result.placed == (closes ? 0 : 2))
    }

    /// macOS has the chosen window on the desktop that shows, but some reads miss it, or its display still settles.
    @Test(arguments: ["app does not answer", "display settles"], ["at the start", "after Notes opens", "before the windows move"])
    func anIncompleteReadKeepsTheChoice(_ cause: String, _ time: String) async throws {
        let world = try desktop(twoDisplays: true)
        defer { world.close() }
        let chosen = world.add("Mail", on: 5), other = world.add("Mail", on: 5), opens = time != "before the windows move"
        if opens { world.launcher.quit = ["com.example.Notes"] } else { world.add("Notes", on: 1) }
        await world.tour()
        let document = DesktopWorld.columns("Mail", "Notes"), applier = try #require(world.model.savedLayoutApplier)
        let session = try await choose(chosen, for: document, in: world), read = applier.snapshot
        session.apply(document: document, displayID: world.screen.id)
        var reads = 0
        let missed = opens ? 1...5 : 3...8
        applier.snapshot = { [unowned world] in
            var state = try read()
            if time != "after Notes opens" || !world.launcher.launches.isEmpty { reads += 1 }
            guard missed.contains(reads) else { return state }
            if cause == "display settles" { state.readyDisplays.remove(.init(rawValue: "other")) } else { state.windows.removeAll { $0.id == chosen } }
            return state
        }
        await world.finishCommand()
        #expect(reads > missed.upperBound && world.place(chosen) == 1 && world.place(other) == 5, "\(applier.message ?? "-") after \(reads) reads")
        #expect(world.launcher.launches == (opens ? ["com.example.Notes"] : []) && world.newWindows.isEmpty && applier.lastRun?.result.placed == 2)
    }

    /// Focus mode put the chosen window into the Dock. It stays on when that window closed there. Otherwise Apply
    /// ends it, and the window comes back.
    @Test(arguments: [true, false]) func focusModeEndsOnlyForAWindowThatCanComeBack(_ closes: Bool) async throws {
        let world = try desktop(.bento)
        defer { world.close() }
        let calendar = world.add("Calendar", on: 1), chosen = world.add("Mail", on: 1)
        world.add("Mail", on: 1)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier), read = applier.snapshot
        applier.snapshot = { [unowned world] in var state = try read(); state.knownWindows = world.system.windows; return state }
        let document = DesktopWorld.columns("Mail", "Calendar")
        let session = try await choose(chosen, for: document, in: world)
        applier.isHeld = { true }
        session.apply(document: document, displayID: world.screen.id)
        await world.startFocusMode(calendar)
        try #require(world.model.isInFocusMode(world.screen.id) && world.place(chosen) == nil)
        if closes { world.remove(chosen) }
        applier.isHeld = { false }
        applier.runNextAction()
        await world.finishCommand()
        #expect(world.model.isInFocusMode(world.screen.id) == closes, "\(applier.message ?? "-")")
        #expect((session.problem == SavedLayoutApplySession.unavailableChoice) == closes && world.newWindows.isEmpty)
        #expect(closes || world.place(chosen) == 1 && applier.lastPlan?.assignments["pane-0"] == chosen)
    }

    /// Two windows of Mail are on the other display. With a window of Mail here, Calendar is in the second pane until Mail comes. The chooser offers each one once, and Apply moves only the chosen one.
    @Test(arguments: [false, true]) func theChooserOffersEveryWindowOfAnotherDisplay(_ hasLocal: Bool) async throws {
        let world = try desktop(twoDisplays: true)
        defer { world.close() }
        let calendar = world.add("Calendar", on: 1), local = hasLocal ? world.add("Mail", on: 1) : nil
        let windows = [world.add("Mail", on: 5), world.add("Mail", on: 5)]
        // These cannot come: one is on a desktop that does not show, and one is a dialog.
        world.add("Mail", on: 6)
        let dialog = world.add("Mail", on: 5)
        world.edit(dialog) { $0.isFloating = true }
        await world.tour()
        let document = hasLocal ? DesktopWorld.columns("Mail", "Mail") : DesktopWorld.columns("Mail", "Calendar")
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let session = SavedLayoutApplySession(applier: applier)
        session.review(document: document, displayID: world.screen.id)
        let slot = document.slots[hasLocal ? 1 : 0].id
        func row() throws -> SavedLayoutPreviewRow { try #require(session.preview?.rows.first { $0.id == slot }) }
        let proposed = try row()
        #expect(Set(proposed.choiceWindows.map(\.id)) == Set(windows) && proposed.choiceWindows.count == 2, "\(proposed.choiceWindows.map(\.id))")
        let chooser = SavedLayoutWindowChoiceList(appName: "Mail", windows: proposed.choiceWindows,
            sources: [world.display(of: 5).id: "Laptop"]) { _ in }
        #expect(chooser.instruction == "Choose the window to move from Laptop.")
        // The proposal changes with every choice, and the user can go back.
        for window in windows + windows {
            try #require(session.choose(window: window, forSlot: slot), "\(session.problem ?? "-")")
            #expect(session.preview?.plan?.assignments[slot] == window && session.choices == [slot: window])
            #expect(try row().choiceWindows.map(\.id) == proposed.choiceWindows.map(\.id))
            #expect(session.preview?.windows.contains { $0.id == windows.first { $0 != window } } == false)
        }
        let before = world.frames
        session.apply(document: document, displayID: world.screen.id)
        await world.finishCommand()
        #expect(world.place(windows[1]) == 1 && world.place(windows[0]) == 5 && applier.lastRun?.result.placed == 2, "\(applier.message ?? "-")")
        #expect(world.frames.allSatisfy { id, frame in id == windows[1] || id == calendar || id == local || before[id] == frame })
        #expect(world.launcher.launches + world.newWindows == [] && world.system.windows.count == before.count)
    }

    /// The other window closes while the chooser is open. It cannot be chosen any more.
    @Test func aClosedWindowLeavesTheChooser() async throws {
        let world = try desktop(twoDisplays: true)
        defer { world.close() }
        world.add("Calendar", on: 1)
        let first = world.add("Mail", on: 5), second = world.add("Mail", on: 5)
        await world.tour()
        let document = DesktopWorld.columns("Mail", "Calendar")
        let session = try await choose(second, for: document, in: world)
        world.remove(second)
        session.review(document: document, displayID: world.screen.id)
        #expect(session.choices.isEmpty && session.preview?.plan?.assignments["pane-0"] == first)
        #expect(!session.choose(window: second, forSlot: "pane-0") && session.problem == SavedLayoutApplySession.unavailableChoice)
    }
}
