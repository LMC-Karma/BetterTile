// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct SetupInterruptionTests {
    @Test(arguments: [LayoutMode.bento, .manual, .tabbed])
    func eightDesktops(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        let spaces = (1...8).map { NativeSpaceID(rawValue: $0) }
        world.system.desktopObservation?.desktopOrder[world.screen.id] = spaces
        world.system.desktopObservation?.knownSpacesByDisplay[world.screen.id] = Set(spaces)
        let windows = spaces.map { world.add("App\($0.rawValue)", on: $0.rawValue) }
        for space in spaces.reversed() { await world.go(to: space.rawValue); await world.settle() }
        let places = world.frames
        try #require(await world.save() == nil)
        #expect(world.saved.count == 8 && world.visits.isEmpty, "\(world.visits)")
        world.remove(windows[2])
        world.launcher.quit = ["com.example.App3"]
        await world.move(windows[6], to: 4)
        world.shuffle()
        #expect(await world.restore() == nil, "\(world.model.statusMessage ?? "")")
        await world.settle()
        #expect(world.current == 1 && world.prompts.isEmpty && world.system.windows.count == 8)
        for (space, original) in zip(spaces, windows) {
            let id = try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.App\(space.rawValue)" }?.id)
            let place = try #require(places[original])
            #expect(world.place(id) == space.rawValue && world.session(space.rawValue)?.mode == mode)
            #expect(world.frame(id)?.approximatelyEquals(place, tolerance: 2) == true, "\(space) \(place) → \(String(describing: world.frame(id)))")
        }
    }

    @Test(arguments: ["cancel", "escape", "file", "display", "replacement", "typing"])
    func anInterruptedReviewLeavesFocusModeAlone(_ cause: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 2), notes = world.add("Notes", on: 2)
        world.add("Music", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        await world.go(to: 2); await world.startFocusMode(mail)
        await world.go(to: 1); await world.settle()
        try #require(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
        var actions = world.actions, asked = false
        if cause == "typing" { world.clicks = 500 }
        if cause == "escape" { world.onPause = { [unowned world] in world.runtime.cancelSetup() } }
        actions.present = { _ in
            asked = true
            if cause == "cancel" { return .cancel }
            if cause == "file" { try? Data("[]".utf8).write(to: world.root.appendingPathComponent("Workspaces.json")) }
            if cause == "display" { world.system.availableDisplays[0].frame.size.width += 80 }
            if cause == "replacement" { world.system.availableDisplays[0].persistentIdentifier = UUID().uuidString }
            return .alertFirstButtonReturn
        }
        #expect(world.runtime.beginSetup(.restore, revision: world.runtime.setup.revision, actions: { actions }, launcher: world.launcher) == nil)
        _ = await world.system.waitFor(timeout: .seconds(600)) { !world.runtime.setup.busy }
        #expect(!world.runtime.setup.busy && asked == (cause != "escape" && cause != "typing"))
        #expect(world.visits.isEmpty && world.place(notes) == nil && world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
    }

    @Test(arguments: [UInt64(1), 2])
    func aWindowThatMovesByOnePointStillSaves(_ space: UInt64) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let notes = world.add("Notes", on: space)
        await world.tour()
        var step = 1.0
        let jitter = { [unowned world] in
            world.edit(notes) { $0.frame.origin.x += step }
            step = -step
        }
        if space != 1 { world.onLook = jitter }
        world.onPause = { jitter() }
        #expect(await world.save() == nil)
        #expect(world.saved(with: "Notes") != nil && world.visits.isEmpty)
    }

    @Test(arguments: ["click", "desktop", "window"])
    func nothingIsPressedAfterAChangeWhileFindingTheWindow(_ change: String) async {
        let point = BTPoint(x: 10, y: 20)
        var changed = false, pressed = false, blocked = false
        let carry = WindowCarry(handles: { [point] }, isInFront: { _ in !changed || change != "window" },
            place: { changed ? point : nil }, pointer: { point },
            send: { type, _ in if type == .leftMouseDown { pressed = true } },
            step: { _ in nil }, current: { .init(rawValue: changed && change == "desktop" ? 2 : 1) },
            isUndisturbed: { !changed || change != "click" }, block: { blocked = true; return true },
            unblock: { blocked = false }, pause: { if $0 == .milliseconds(25) { changed = true } })
        _ = await carry.run(from: .init(rawValue: 1), to: .init(rawValue: 2))
        #expect(changed && !pressed && !blocked)
    }

    @Test(arguments: ["clicks", "return", "password"])
    func focusModeSurvivesInterruptedVisitsUntilItsPeersAreBack(_ interruption: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let music = world.add("Music", on: 2), notes = world.add("Notes", on: 2)
        await world.tour()
        await world.go(to: 2); await world.startFocusMode(music)
        await world.go(to: 1); await world.settle()
        if interruption == "clicks" { world.stoppedVisits = [1, 2, 3] }
        else if interruption == "return" { world.refusedVisits = [2, 3, 4] }
        else { world.passwords.desktops = [2] }
        #expect(await world.save() == nil, "\(world.model.statusMessage ?? "")")
        #expect(world.current == 1 && world.model.focusModeDesktops.isEmpty, "\(world.visits)")
        #expect(world.place(notes) == 2 && world.saved(with: "Notes") != nil)
    }

    @Test(arguments: [true, false]) func aFailedReturnIsAWarning(_ saving: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 2)
        world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        if saving {
            await world.go(to: 2); await world.startFocusMode(mail)
            await world.go(to: 1); await world.settle()
        }
        world.closedDesktops = [1]
        world.model.configuration.resultPills = .problemsOnly
        _ = await (saving ? world.save() : world.restore())
        #expect(world.current == 2 && world.model.statusMessage?.contains("couldn’t return") == true)
        #expect(world.model.lastActionFeedback?.kind == .warning)
    }

    @Test func aWindowCanOpenDuringSaveOnAnotherDesktop() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Music", on: 2)
        await world.tour()
        world.onPause = { [unowned world] in
            guard world.runtime.setup.progress?.contains("Checking Desktop 1") == true else { return }
            world.onPause = nil
            world.add("Notes", on: 2)
        }
        #expect(await world.save() == nil)
        #expect(world.saved(with: "Notes")?.slots.count == 2 && world.current == 1)
    }

    @Test func escapeOnArrivalLeavesFocusModeAlone() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 2), notes = world.add("Notes", on: 2)
        world.add("Music", on: 1)
        await world.tour()
        await world.go(to: 2); await world.startFocusMode(mail)
        await world.go(to: 1); await world.settle()
        var actions = world.actions
        let visit = actions.visit
        actions.visit = { from, space, since, allowed in
            let arrival = await visit(from, space, since, allowed)
            if space.rawValue == 2 { world.runtime.cancelSetup() }
            return arrival
        }
        #expect(world.runtime.beginSetup(.save(nil), revision: world.runtime.setup.revision, actions: { actions }, launcher: world.launcher) == nil)
        _ = await world.system.waitFor(timeout: .seconds(600)) { !world.runtime.setup.busy }
        await world.settle()
        #expect(world.current == 1 && world.saved.isEmpty)
        #expect(world.place(notes) == nil && world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
    }

    @Test func aChangeBetweenStepsStopsTheCarry() async {
        let point = BTPoint(x: 10, y: 20)
        var here: UInt64 = 1, steps = 0, held = false
        let carry = WindowCarry(handles: { [point] }, isInFront: { _ in true },
            place: { held ? .init(x: 10, y: 25) : point }, pointer: { point },
            send: { type, _ in
                if type == .leftMouseDown { held = true }
                if type == .leftMouseUp { held = false }
            }, step: { space in
                steps += 1
                here = space.rawValue + 1
                return .init(rawValue: here)
            }, current: { .init(rawValue: here) }, isUndisturbed: { true },
            block: { true }, unblock: {}, pause: { if $0 == .milliseconds(80), here == 2 { here = 4 } })
        let outcome = await carry.run(from: .init(rawValue: 1), to: .init(rawValue: 3))
        #expect(outcome == .refused && !held && steps == 1)
    }

    @Test func aSilentAppOnTheLastReadKeepsItsSavedWindow() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = try #require(world.saved(with: "Notes"))
        // The app reports no windows at first. The second read identifies it as unresponsive.
        world.system.windows.removeAll { $0.id == notes }
        world.system.desktopObservation?.windowMembership[notes] = nil
        world.onPause = { [unowned world] in
            guard world.runtime.setup.progress?.contains("Checking Desktop 1") == true else { return }
            world.onPause = nil
            world.system.unreadVisibleApplicationBundles = ["com.example.Notes"]
        }
        _ = await world.save()
        #expect(world.saved(with: "Notes") == earlier && world.runtime.setup.problem?.contains("Notes") == true)
    }

    @Test func aReplacementDuringEscapeStopsTheReturnToo() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 2)
        world.add("Notes", on: 3)
        await world.tour()
        try #require(await world.save() == nil)
        world.onVisit = { [unowned world] space in
            guard space == 3 else { return }
            world.runtime.cancelSetup()
            try? Data("[]".utf8).write(to: world.root.appendingPathComponent("Workspaces.json"))
        }
        _ = await world.restore()
        #expect(!world.runtime.setupFileIsCurrent && world.visits == [2, 3])
    }

    @Test func aWindowThatMovedBeforeApplyArrivedLeavesFocusModeAlone() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let music = world.add("Music", on: 2)
        let slides = world.add("Slides", on: 2)
        await world.tour()
        await world.go(to: 2); await world.startFocusMode(music)
        await world.go(to: 1); await world.settle()
        let notes = world.add("Notes", on: 2)
        world.onVisit = { [unowned world] space in
            guard space == 2 else { return }
            world.onVisit = nil
            world.system.desktopObservation?.windowMembership[notes] = [.init(rawValue: 3)]
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        await world.settle()
        #expect(run.result.placed == 2 && world.current == 1)
        #expect(world.place(slides) == nil && world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
    }

    @Test func theReviewOnlyOpensAppsItNamedThatAreStillMissing() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        world.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        world.remove(notes)
        world.launcher.quit = ["com.example.Notes"]
        await world.tour()
        var actions = world.actions
        actions.present = { prompt in
            world.prompts.append(prompt)
            world.clicks = 1
            world.remove(mail)
            world.launcher.quit = ["com.example.Mail"]
            world.open("Notes")
            return .alertFirstButtonReturn
        }
        #expect(world.runtime.beginSetup(.restore, revision: world.runtime.setup.revision, actions: { actions }, launcher: world.launcher) == nil)
        _ = await world.system.waitFor(timeout: .seconds(600)) { !world.runtime.setup.busy }
        #expect(world.prompts.count == 1 && world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.system.windows.count == 1 && world.carried.count == 1 && world.current == 1)
        #expect(world.model.lastActionFeedback?.kind == .warning)
    }

    /// Restore takes Chat from a desktop that it did before. The user clicked there meanwhile.
    @Test func aLoneWindowGetsItsWholeDesktopBack() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let preview = world.add("Preview", on: 2), chat = world.add("Chat", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        let place = try #require(world.frame(preview))
        await world.move(preview, to: 3)
        await world.move(chat, to: 2)
        var hasClicked = false
        world.onLook = { [unowned world] in
            guard !hasClicked, world.current == 2, world.runtime.setup.progress?.hasPrefix("Bringing Chat") == true else { return }
            hasClicked = true
            world.clicks = 1
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(hasClicked && world.place(preview) == 2 && world.place(chat) == 3)
        #expect(world.frame(preview)?.approximatelyEquals(place, tolerance: 2) == true, "\(place) → \(world.frame(preview)!)")
        #expect(world.current == 1)
    }
}
