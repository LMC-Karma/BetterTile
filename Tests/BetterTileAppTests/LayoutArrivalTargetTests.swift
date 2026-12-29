// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// The user chooses a command and goes to another desktop at almost the same moment, or two displays slide at once.
/// The command belongs to the desktop that the user picked.
@MainActor @Suite(.appTestApplication) struct LayoutArrivalTargetTests {
    /// Preview and Notes are on desktop 1, Brave on 2, Code on 3, and desktop 4 is empty. The second display has Chat on 5 and Text on 6.
    private func timeline(from start: UInt64, mode: LayoutMode = .bento, twoDisplays: Bool = false,
                          anotherOnTwo: String? = nil) async throws -> SlideTimeline {
        let world = try DesktopWorld(mode: mode, twoDisplays: twoDisplays)
        for (app, space) in [("Preview", 1), ("Notes", 1), ("Brave", 2), ("Code", 3)] as [(String, UInt64)] { world.add(app, on: space) }
        if let anotherOnTwo { world.add(anotherOnTwo, on: 2) }
        if twoDisplays { world.add("Chat", on: 5); world.add("Text", on: 6) }
        await world.tour()
        var document = DesktopWorld.columns("Notes", "Preview")
        document.name = "Work"
        document.layout = .split(axis: .vertical, ratios: [0.3, 0.7], children: document.slots.map { .slot($0.id) })
        let url = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(document))
        world.model.savedLayoutActions.refresh()
        if twoDisplays { await world.go(to: 5) }
        await world.go(to: start)
        await world.settle()
        world.system.showsEmptyDesktops = true
        return SlideTimeline(world, file: url.lastPathComponent)
    }
    /// The narrow pane of the layout.
    private func isArranged(_ world: DesktopWorld) -> Bool {
        guard let notes = world.system.windows.first(where: { $0.bundleIdentifier == "com.example.Notes" }) else { return false }
        return notes.frame.size.width < world.screen.visibleFrame.size.width * 0.35
    }

    /// Each display goes to another desktop, and macOS sends a notice for each one. The last one comes when the command already began.
    @Test(arguments: ["Apply", "Undo"]) func bothDisplaysSlide(_ command: String) async throws {
        for choice in [625, 725, 800] {
            let line = try await timeline(from: 1, twoDisplays: true), world = line.world
            defer { world.close() }
            let before = world.frames
            if command == "Undo" { line.choose("Apply"); await line.play(); #expect(isArranged(world)) }
            await world.go(to: 6); await world.go(to: 3); await world.settle()
            line.begin()
            line.goes(to: 1, at: 0)
            line.goes(to: 5, at: 90)
            line.at(choice) { line.choose(command) }
            await line.play()
            #expect(world.current == 1 && isArranged(world) == (command == "Apply"), "chosen at \(choice): \(line.result)")
            if command == "Undo" { #expect(world.frames == before && world.model.savedLayoutApplier?.hasUndo == false, "chosen at \(choice): \(line.result)") }
        }
    }

    /// The notice of macOS comes while the windows go to their panes. The desktop is the same, so the command goes on.
    @Test(arguments: ["Apply", "Undo"]) func aLateNoticeStopsNothing(_ command: String) async throws {
        let line = try await timeline(from: 1), world = line.world
        defer { world.close() }
        if command == "Undo" { line.choose("Apply"); await line.play(); #expect(isArranged(world)) }
        var isLate = true
        world.system.onFrameWrite = { [unowned world] _, _ in
            guard isLate else { return }
            isLate = false
            world.model.beginActiveSpaceStabilization()
        }
        line.begin()
        line.choose(command)
        await line.play()
        #expect(!isLate && isArranged(world) == (command == "Apply"), "\(line.result)")
        #expect(world.model.savedLayoutApplier?.hasUndo == (command == "Apply"))
        if command == "Apply" { #expect(world.model.savedLayoutApplier?.lastRun?.result.placed == 2, "\(line.result)") }
    }

    /// Nothing on the screen tells an empty desktop from a slide to one, so Apply waits there. The user leaves meanwhile.
    @Test(arguments: [false, true]) func theUserLeavesAnEmptyDesktopAfterTheChoice(_ swipes: Bool) async throws {
        for leaves in [25, 125, 250, 325, 400, 625, 900] {
            let line = try await timeline(from: 4), world = line.world
            defer { world.close() }
            line.at(0) { line.choose("Apply") }
            line.goes(to: 2, at: leaves, swipes: swipes)
            await line.play()
            #expect(line.apps(on: 4) == ["Notes", "Preview"] && line.apps(on: 2) == ["Brave"] && world.current == 4, "left at \(leaves): \(line.result)")
        }
    }

    /// A gesture was already in progress at the click. No keyboard input preceded it.
    @Test func aSwipeAlreadyInProgressBelongsToTheChoice() async throws {
        let line = try await timeline(from: 4), world = line.world
        defer { world.close() }
        line.goes(to: 1, at: 0, swipes: true)
        line.at(200) { line.choose("Apply") }
        await line.play()
        #expect(isArranged(world) && world.current == 1, "\(line.result)")
    }

    /// The desktop shows, and its notice is on its way. The user chooses there and leaves at once.
    @Test(arguments: ["Apply", "Save Current Layout"]) func theUserLeavesRightAfterTheDesktopShows(_ command: String) async throws {
        for (choice, leaves) in [(580, 600), (590, 690), (650, 850)] {
            let line = try await timeline(from: 2), world = line.world
            defer { world.close() }
            let known = Set(try world.model.savedLayoutActions.files.entries())
            line.goes(to: 1, at: 0)
            line.at(choice) { line.choose(command) }
            line.goes(to: 3, at: leaves)
            await line.play()
            #expect(line.apps(on: 1) == ["Notes", "Preview"] && line.apps(on: 3) == ["Code"], "\(choice), \(leaves): \(line.result)")
            guard command != "Apply" else { #expect(isArranged(world), "\(choice), \(leaves): \(line.result)"); continue }
            let files = world.model.savedLayoutActions.files
            let saved = try files.entries().filter { !known.contains($0) }.map { try SavedLayoutValidator.decode(files.read($0)).slots.flatMap(\.prefer) }
            #expect(saved.map(Set.init) == [[.app("com.example.Notes"), .app("com.example.Preview")]], "\(choice), \(leaves): \(saved)")
            // A save changes nothing, so the user stays where they went.
            #expect(world.current == 3, "\(choice), \(leaves): \(line.result)")
        }
    }

    /// The user just swiped here and the desktop notice is late. A second swipe after the click belongs to the user.
    @Test(arguments: ["Apply", "Save Current Layout"])
    func twoSwipesWithAChoiceBetweenThem(_ command: String) async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        let files = world.model.savedLayoutActions.files, before = Set(try files.entries())
        line.goes(to: 1, at: 0, swipes: true)
        line.at(600) { line.choose(command) }
        line.goes(to: 3, at: 625, swipes: true)
        await line.play()
        #expect(line.apps(on: 1) == ["Notes", "Preview"] && line.apps(on: 3) == ["Code"], "\(line.result)")
        if command == "Apply" {
            #expect(world.current == 1 && isArranged(world))
        } else {
            let layouts = try files.entries().filter { !before.contains($0) }.map { try SavedLayoutValidator.decode(files.read($0)) }
            #expect(layouts.map { Set($0.slots.flatMap(\.prefer)) } == [[.app("com.example.Preview"), .app("com.example.Notes")]])
            #expect(world.current == 3)
        }
    }

    /// The keys came before the choice, also when nothing on the screen showed it yet. The choice is for the desktop that comes.
    @Test(arguments: ["Apply", "Save Current Layout"]) func theKeysCameFirst(_ command: String) async throws {
        // Desktops 2 and 3 have windows, so they stand still until the next windows show.
        for (start, keys, choice, sign, notice) in [
            (4, [(1, 0)], 25, 100, 150), (4, [(1, 0)], 300, 100, 150), (4, [(2, 0), (1, 80)], 150, 100, 150), (3, [(2, 0), (1, 80)], 620, 100, 150),
            (2, [(1, 0)], 75, 100, 150), (2, [(1, 0)], 75, 200, 150), (3, [(2, 0), (1, 50)], 125, 200, 150), (3, [(2, 0), (1, 80)], 575, 150, 0),
        ] as [(UInt64, [(UInt64, Int)], Int, Int, Int)] {
            let line = try await timeline(from: start), world = line.world
            defer { world.close() }
            let known = try line.layouts()
            (line.sign, line.notice) = (sign, notice)
            for (space, time) in keys { line.goes(to: space, at: time) }
            line.at(choice) { line.choose(command) }
            await line.play()
            let what = "\(start) \(keys) \(choice) \(sign) \(notice): \(line.result)"
            #expect(world.current == 1 && world.visits.isEmpty && line.apps(on: 1) == ["Notes", "Preview"], "\(what)")
            if command == "Apply" { #expect(isArranged(world), "\(what)") }
            else { #expect(try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps) == [["Notes", "Preview"]], "\(what)") }
        }
    }

    /// A command shortcut replaces the desktop key as the most recent key. Neither that nor a
    /// click less than 50 ms after the desktop key means the user chose the departing desktop.
    @Test(arguments: ["Save Current Layout", "Apply"], [false, true])
    func aChoiceJustAfterTheDesktopKeys(_ command: String, byShortcut: Bool) async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        let known = try line.layouts()
        line.sign = 175
        line.goes(to: 1, at: 0)
        line.at(byShortcut ? 75 : 25) { line.choose(command, byShortcut: byShortcut) }
        await line.play()
        #expect(world.current == 1 && world.visits.isEmpty && line.apps(on: 2) == ["Brave"], "\(line.result)")
        if command == "Apply" {
            #expect(isArranged(world), "\(line.result)")
        } else {
            let saved = try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps)
            #expect(saved == [["Notes", "Preview"]], "\(line.result)")
        }
    }

    /// The same choice while a password field has the keyboard. BetterTile does not ask for the last key then.
    @Test func theKeysCameFirstDuringSecureInput() async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        let known = try line.layouts()
        world.passwords.stay = true
        world.runtime.secondsSinceKeyDown = { Issue.record("Secure Input is on"); return 0 }
        line.goes(to: 1, at: 0)
        line.at(75) { line.choose("Save Current Layout") }
        await line.play()
        #expect(world.current == 1, "\(line.result)")
        #expect(try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps) == [["Notes", "Preview"]], "\(line.result)")
    }

    /// The desktop shows, but its notice does not come. BetterTile still has the layout of the desktop before it, which is Manual.
    @Test(arguments: ["Save Current Layout", "Apply", "Save"], [nil, 1_000]) func aLateNoticeNeverMixesTwoDesktops(_ command: String, _ notice: Int?) async throws {
        let line = try await timeline(from: 1, mode: .manual), world = line.world
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        applier.start(DesktopWorld.panes(["Notes", "Preview"]), displayID: world.screen.id)
        await line.play()
        try #require(world.session(1)?.mode == .tabbed)
        await world.go(to: 2)
        await world.settle()
        line.begin()
        let known = try line.layouts(), frames = world.frames, run = applier.lastRun?.date
        line.notice = notice
        line.goes(to: 1, at: 0)
        line.at(300) { line.choose(command) }
        await line.play()
        #expect(world.current == 1 && world.session(2)?.mode == .manual && world.session(1)?.mode == (command == "Apply" && notice != nil ? .bento : .tabbed), "\(line.result)")
        let saved = try line.layouts().filter { known[$0.key] == nil }.values.map(\.mode)
        guard notice == nil else {
            #expect(saved == (command == "Save Current Layout" ? [.tabbed] : []), "\(line.result)")
            #expect((applier.lastRun?.date != run) == (command == "Apply") && world.saved.isEmpty == (command != "Save"), "\(line.result)")
            return
        }
        #expect(saved.isEmpty && world.saved.isEmpty && world.frames == frames && applier.lastRun?.date == run, "\(saved) \(line.result)")
        #expect(world.model.lastActionFeedback?.detail == SavedLayoutApplier.unconfirmedDesktop, "\(line.result)")
    }

    /// The other display never gets its notice, or goes on and on. That does not hold a command for this display.
    @Test(arguments: [false, true]) func theOtherDisplayHoldsNothingForever(_ goesOn: Bool) async throws {
        let line = try await timeline(from: 1, twoDisplays: true), world = line.world
        defer { world.close() }
        let other = world.display(of: 5).id, applier = try #require(world.model.savedLayoutApplier)
        for step in 0..<(goesOn ? 12 : 1) {
            line.at(step * 500) { world.system.desktopObservation?.currentSpaceByDisplay[other] = .init(rawValue: step.isMultiple(of: 2) ? 6 : 7) }
        }
        line.at(25) { line.choose("Apply") }
        line.at(2_500) { #expect(applier.lastRun != nil, "It still waits: \(line.result)") }
        await line.play()
        #expect(isArranged(world) && world.current == 1, "\(line.result)")
    }

    /// A missing read during the slide must not release the command onto the desktop that is leaving.
    @Test(arguments: ["Apply", "Save Current Layout"])
    func aShortGapInDesktopObservationDuringASlide(_ command: String) async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        let before = world.system.desktopObservation
        let files = world.model.savedLayoutActions.files, known = Set(try files.entries())
        line.goes(to: 1, at: 0)
        line.at(200) { line.choose(command) }
        line.at(250) { world.system.desktopObservation = nil }
        line.at(450) { world.system.desktopObservation = before }
        await line.play()
        #expect(world.current == 1 && line.apps(on: 1) == ["Notes", "Preview"] && line.apps(on: 2) == ["Brave"], "\(line.result)")
        if command == "Apply" {
            #expect(isArranged(world), "\(line.result)")
        } else {
            let saved = try files.entries().filter { !known.contains($0) }.map { try SavedLayoutValidator.decode(files.read($0)) }
            #expect(saved.map { Set($0.slots.flatMap(\.prefer)) } == [[.app("com.example.Notes"), .app("com.example.Preview")]], "\(line.result)")
        }
    }

    /// macOS has not named the destination when the wait expires. Never save or place windows on the old desktop.
    @Test(arguments: ["Apply", "Save Current Layout"])
    func aSlideThatDoesNotEndCannotChooseTheOldDesktop(_ command: String) async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        let before = world.frames, files = world.model.savedLayoutActions.files, known = Set(try files.entries())
        world.leave(for: 1)
        line.choose(command)
        await line.play()
        #expect(world.frames == before && line.apps(on: 2) == ["Brave"] && world.visits.isEmpty, "\(line.result)")
        #expect(try Set(files.entries()) == known)
        #expect(world.model.lastActionFeedback != nil)
        #expect(world.model.savedLayoutApplier?.waitingRequest == nil)
    }

    @Test(arguments: ["Save", "Restore", "Undo", "Queued Apply"])
    func anUnconfirmedSwitchLeavesTheSetupAndUndoAlone(_ command: String) async throws {
        let line = try await timeline(from: 1), world = line.world
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        try #require(await world.save() == nil)
        await world.finishCommand()
        if command == "Undo" {
            line.choose("Apply")
            await line.play()
            try #require(applier.canUndo)
            line.begin()
        }
        let setup = world.root.appendingPathComponent("Workspaces.json")
        let saved = try Data(contentsOf: setup)
        world.visits = []
        let frames = world.frames
        world.leave(for: 2)
        switch command {
        case "Save", "Restore":
            let result = world.runtime.beginSetup(command == "Save" ? .save(nil) : .restore,
                                                  revision: world.runtime.setup.revision,
                                                  actions: { world.actions }, launcher: world.launcher)
            try #require(result == nil)
        case "Queued Apply":
            applier.isHeld = { true }
            line.choose("Apply")
            line.at(400) { applier.isHeld = { false }; applier.runNextAction() }
        default: line.choose("Undo")
        }
        await line.play()
        #expect(world.frames == frames && world.visits.isEmpty && !world.runtime.setup.busy)
        #expect(try Data(contentsOf: setup) == saved)
        #expect(applier.hasUndo == (command == "Undo"))
        #expect(world.model.lastActionFeedback?.detail == SavedLayoutApplier.unconfirmedDesktop
                || world.runtime.setup.problem == SavedLayoutApplier.unconfirmedDesktop, "\(line.result)")
    }

    /// A replaced request must not continue polling desktop membership.
    @Test func discardingAQueuedPlaceStopsItsObserver() async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        world.leave(for: 1)
        weak var dropped: SavedLayoutApplier.Place<SavedLayoutDesktop>?
        do {
            let place = applier.place(on: world.screen.id)
            try #require(!place.isKnown)
            dropped = place
        }
        await world.system.advance(by: .milliseconds(100))
        #expect(dropped == nil)
    }

    /// The user chooses on the way, and presses the keys of another desktop before the first one shows.
    @Test func keysAfterAChoiceOnTheWay() async throws {
        // At 75 ms the first slide is not on the screen yet.
        for (choice, next, sign) in [(200, 250, 100), (200, 560, 100), (75, 125, 100), (75, 250, 100), (75, 100, 200)] {
            let line = try await timeline(from: 2), world = line.world
            defer { world.close() }
            line.sign = sign
            line.goes(to: 1, at: 0)
            line.at(choice) { line.choose("Apply") }
            line.goes(to: 3, at: next)
            await line.play()
            #expect(isArranged(world) && line.apps(on: 1) == ["Notes", "Preview"] && line.apps(on: 3) == ["Code"], "\(choice), \(next), \(sign): \(line.result)")
        }
    }

    /// An Apply runs on desktop 2. The user leaves it with the keys for desktop 1, and chooses before that desktop shows.
    @Test(arguments: ["Apply", "Save Current Layout"]) func theKeysCameFirstWhileAnApplyRuns(_ command: String) async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        let known = try line.layouts()
        line.at(0) { world.model.savedLayoutApplier?.start(DesktopWorld.columns("Brave", "Code"), displayID: world.screen.id) }
        line.goes(to: 1, at: 100)
        line.at(175) { line.choose(command) }
        await line.play()
        if command == "Apply" { #expect(isArranged(world) && line.apps(on: 1) == ["Notes", "Preview"], "\(line.result)") }
        else { #expect(try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps) == [["Notes", "Preview"]], "\(line.result)") }
    }

    /// Another command runs, and macOS shows the two desktops of the keys one after the other. The choice is for the last one.
    @Test(arguments: ["Apply", "Save Current Layout"]) func aQueuedChoiceWaitsForTheLastDesktopOfTheKeys(_ command: String) async throws {
        // Desktop 2 shows from 570 to 1140 ms, and the slide to desktop 1 starts to show at 770 ms.
        for (choice, release) in [(125, 2_500), (600, 2_500), (125, 650)] {
            let line = try await timeline(from: 3), world = line.world
            defer { world.close() }
            let applier = try #require(world.model.savedLayoutApplier), known = try line.layouts()
            line.sign = 200
            line.hold(until: release)
            line.goes(to: 2, at: 0)
            line.goes(to: 1, at: 50)
            line.at(choice) { line.choose(command) }
            await line.play()
            let what = "\(choice), \(release): \(line.result)"
            #expect(world.current == 1 && world.visits.isEmpty && line.apps(on: 2) == ["Brave"] && applier.waitingRequest == nil, "\(what)")
            if command == "Apply" { #expect(isArranged(world) && line.apps(on: 1) == ["Notes", "Preview"], "\(what)") }
            else { #expect(try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps) == [["Notes", "Preview"]], "\(what)") }
        }
    }

    /// The command before it ends, and the notice of the desktop that shows is still on its way. BetterTile has the layout of
    /// desktop 2 until then. No app opens and nothing is saved before the notice, or without it. Later the same command works.
    @Test(arguments: ["Apply", "Save Current Layout"], [nil, 1_000]) func aQueuedCommandWaitsForTheNotice(_ command: String, _ notice: Int?) async throws {
        let line = try await timeline(from: 1, mode: .manual), world = line.world
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        applier.start(DesktopWorld.panes(["Notes", "Preview"]), displayID: world.screen.id)
        await line.play()
        try #require(world.session(1)?.mode == .tabbed)
        world.remove(try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Preview" }?.id))
        world.launcher.quit = ["com.example.Preview"]
        await world.go(to: 2)
        await world.settle()
        line.begin()
        let known = try line.layouts(), frames = world.frames, run = applier.lastRun?.date
        func saved() throws -> [String] { try line.layouts().filter { known[$0.key] == nil }.values.map { "\($0.mode) \($0.apps)" } }
        var isConfirmed = false
        let opens = world.launcher.opens
        world.launcher.opens = { #expect(isConfirmed, "It opened too early"); opens($0) }
        if let notice { line.at(570 + notice) { isConfirmed = true } }
        line.notice = notice
        line.hold(until: 800)
        line.goes(to: 1, at: 0)
        line.at(300) { line.choose(command) }
        await line.play()
        if notice == nil {
            #expect(world.launcher.launches.isEmpty && world.frames == frames && applier.lastRun?.date == run && world.visits.isEmpty, "\(line.result)")
            #expect(try saved().isEmpty)
            #expect(world.model.lastActionFeedback?.detail == SavedLayoutApplier.unconfirmedDesktop, "\(line.result)")
            isConfirmed = true
            world.model.beginActiveSpaceStabilization()
            await world.settle()
            line.begin()
            line.choose(command)
            await line.play()
        }
        #expect(world.current == 1 && world.session(2)?.mode == .manual, "\(line.result)")
        #expect(world.launcher.launches == (command == "Apply" ? ["com.example.Preview"] : []), "\(line.result)")
        #expect(command != "Apply" || isArranged(world) && line.apps(on: 1) == ["Notes", "Preview"] && world.session(1)?.mode == .bento, "\(line.result)")
        #expect(try saved() == (command == "Apply" ? [] : ["tabbed [\"Notes\"]"]), "\(line.result)")
    }

    /// The user goes on while a queued command waits for the notice. The command keeps the desktop where it was chosen.
    @Test(arguments: ["Apply", "Save Current Layout"]) func theUserLeavesWhileAQueuedCommandWaitsForTheNotice(_ command: String) async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        let known = try line.layouts()
        line.hold(until: 800)
        line.notice = nil
        line.goes(to: 1, at: 0)
        line.at(300) { line.choose(command) }
        line.at(850) { line.notice = 150; line.goes(to: 3, at: 900) }
        await line.play()
        #expect(line.apps(on: 1) == ["Notes", "Preview"] && line.apps(on: 3) == ["Code"], "\(line.result)")
        if command == "Apply" { #expect(isArranged(world) && world.current == 1, "\(line.result)") }
        else { #expect(try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps) == [["Notes", "Preview"]] && world.current == 3, "\(line.result)") }
    }

    /// The user leaves a running Apply with the keys. Its own step comes right after their slide, and the choice stays with them.
    @Test(arguments: ["Apply", "Save Current Layout", "Save"]) func theStepsOfARunningApplyDoNotMoveTheChoice(_ command: String) async throws {
        let line = try await timeline(from: 4), world = line.world
        defer { world.close() }
        let known = try line.layouts()
        line.at(0) { world.model.savedLayoutApplier?.start(DesktopWorld.columns("Notes", "Brave"), displayID: world.screen.id) }
        line.goes(to: 3, at: 700)
        // Desktop 3 shows at 1270 ms, and the slide of the Apply starts to show at 1370 ms.
        line.at(1_300) { line.choose(command, byShortcut: true) }
        await line.play()
        #expect(world.current == 3, "\(line.result)")
        switch command {
        case "Apply": #expect(isArranged(world) && line.apps(on: 3) == ["Code", "Notes", "Preview"], "\(line.result)")
        case "Save": #expect(!world.saved.isEmpty, "\(line.result)")
        default: #expect(try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps) == [["Code"]], "\(line.result)")
        }
    }

    /// A step of the running Apply is on its way to desktop 2, and the user presses the keys of desktop 3. macOS shows both,
    /// one after the other. The choice is for the last one. Keys after the choice, or an app that opens, do not move it.
    @Test(arguments: ["Apply", "Save Current Layout"]) func keysDuringAStepOfARunningApplyLeadTheChoice(_ command: String) async throws {
        // The step begins at 1150 ms. Desktop 2 shows at 1720 ms, and the slide to desktop 3 starts to show at 1820 ms.
        let cases: [(String, Int, Int, UInt64)] = [
            ("keys", 700, 800, 3),       // Motion begins just as Apply starts its step.
            ("keys", 1_200, 1_250, 3), ("keys", 1_200, 1_725, 3),
            ("two keys", 1_200, 1_300, 1),
            ("two keys", 1_300, 1_800, 1), // The step reached desktop 2 before the choice.
            ("later keys", 1_300, 1_250, 4), ("an app", 1_200, 1_250, 4)
        ]
        for (what, keys, choice, desktop) in cases {
            let line = try await timeline(from: 4), world = line.world
            defer { world.close() }
            let known = try line.layouts()
            line.at(0) { world.model.savedLayoutApplier?.start(DesktopWorld.columns("Notes", "Brave"), displayID: world.screen.id) }
            line.at(keys - 25) {
                if what == "an app" { world.runtime.noteOpening() }
                line.goes(to: 3, at: keys, swipes: what == "an app")
                if what == "two keys" { line.goes(to: 1, at: keys + 50) }
            }
            line.at(choice) { line.choose(command, byShortcut: desktop == 4) }
            await line.play()
            let result = "\(what), \(choice): \(line.result)"
            if command == "Apply" { #expect(isArranged(world) && Set(line.apps(on: desktop)).isSuperset(of: ["Notes", "Preview"]), "\(result)") }
            else { #expect(try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps) == [[3: ["Code"], 1: ["Preview"], 4: ["Brave", "Notes"]][desktop]], "\(result)") }
        }
    }

    /// The user presses the keys of two desktops during a step of the running Apply. macOS shows all three desktops, one after
    /// the other. Meanwhile Apply presses the keys of its next step. On a slow display that is still during the slides, and the
    /// first step is long over. Neither moves the choice, and neither do keys of the user after it.
    @Test(arguments: ["Apply", "Save Current Layout"], [
        (570, 25, 100, [3, 1], 1), (750, 50, 100, [3, 1], 1), (1_100, 50, 300, [3, 1], 1),
        // Apply goes to desktop 2 itself.
        (750, 50, 100, [3, 2], 2), (900, 50, 100, [3, 2], 2), (1_100, 50, 100, [3, 2], 2),
        (900, 50, 100, [3], 3), (1_100, 50, 100, [3], 3),
        (750, 50, 100, [], 4), (900, 50, 100, [], 4), (1_100, 50, 100, [], 4)
    ] as [(Int, Int, Int, [UInt64], UInt64)])
    func theNextStepOfARunningApplyDoesNotMoveTheChoice(
        _ command: String, _ row: (slide: Int, keys: Int, choice: Int, before: [UInt64], desktop: UInt64)
    ) async throws {
        let line = try await timeline(from: 4, anotherOnTwo: "Pages"), world = line.world
        defer { world.close() }
        let known = try line.layouts()
        (line.slideTime, line.skipsSameDesktop) = (row.slide, true)
        var steps = 0
        line.onVisit = { [unowned line] start in
            steps += 1
            // The user goes on during the next step too.
            guard steps == 1 else { return steps == 2 ? line.goes(to: 3, at: start + 100) : () }
            let keys = start + row.keys, choice = keys + row.choice
            for (index, space) in row.before.enumerated() { line.goes(to: space, at: keys + index * 50) }
            line.at(choice) { line.choose(command) }
            if row.before.isEmpty { line.goes(to: 3, at: choice + 50); line.goes(to: 1, at: choice + 100) }
        }
        line.at(0) { world.model.savedLayoutApplier?.start(DesktopWorld.columns("Notes", "Brave"), displayID: world.screen.id) }
        await line.play()
        #expect(steps >= 2, "\(line.result)")
        if command == "Apply" {
            #expect(isArranged(world) && Set(line.apps(on: row.desktop)).isSuperset(of: ["Notes", "Preview"]), "\(line.result)")
        } else {
            let apps = try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps)
            #expect(apps == [[1: ["Preview"], 2: ["Pages"], 3: ["Code"], 4: ["Brave", "Notes"]][row.desktop]], "\(line.result)")
            #expect(line.apps(on: 4) == ["Brave", "Notes"], "The running Apply still ends on its own desktop")
        }
    }

    /// A second press can be for the user's next desktop, even when the same layout is already on its way.
    @Test(arguments: [570, 900, 1_100], [[3], [3, 2], [3, 1], []] as [[UInt64]])
    func choosingTheSameLayoutDuringAVisit(_ slide: Int, _ keys: [UInt64]) async throws {
        let line = try await timeline(from: 4, anotherOnTwo: "Pages"), world = line.world
        defer { world.close() }
        (line.slideTime, line.skipsSameDesktop) = (slide, true)
        var pressed = false, starts = 0
        let applier = try #require(world.model.savedLayoutApplier)
        let prepare = applier.prepareDesktop
        applier.prepareDesktop = { id, desktop in
            starts += 1
            return await prepare(id, desktop)
        }
        line.onVisit = { [unowned line] start in
            guard !pressed else { return }
            pressed = true
            for (index, space) in keys.enumerated() { line.goes(to: space, at: start + 50 + index * 50) }
            line.at(start + 150) { line.choose("Apply") }
        }
        line.at(0) { line.choose("Apply") }
        await line.play()
        try #require(pressed)
        let target = keys.last ?? 4
        #expect(isArranged(world) && Set(line.apps(on: target)).isSuperset(of: ["Notes", "Preview"]), "\(line.result) \(line.apps(on: target))")
        #expect(starts == (keys.isEmpty ? 1 : 2), "\(line.result)")
    }

    /// Apply takes Brave from desktop 2 to 4. The user goes straight back
    /// to 2. Only a command chosen after those keys should follow them.
    @Test(arguments: ["Apply", "Save Current Layout"], [-50, 100, 300, 425, 600])
    func aChoiceOnTheWayBackToTheDesktopApplyJustLeft(_ command: String, _ delay: Int) async throws {
        let line = try await timeline(from: 4, anotherOnTwo: "Pages"), world = line.world
        defer { world.close() }
        // At 425 ms the choice lands on the first observation of desktop 4.
        // The next slide may first appear exactly 200 ms later.
        if delay == 425 { line.sign = 200 }
        let known = try line.layouts()
        var chose = false
        line.onCarry = { [unowned line] from, start in
            guard from == 2, !chose else { return }
            chose = true
            let key = start + 150
            line.goes(to: 2, at: key)
            line.at(key + delay) { line.choose(command) }
        }
        line.at(0) { world.model.savedLayoutApplier?.start(DesktopWorld.columns("Notes", "Brave"), displayID: world.screen.id) }
        await line.play()
        try #require(chose)
        if command == "Apply" {
            let target: UInt64 = delay > 0 ? 2 : 4
            #expect(isArranged(world) && Set(line.apps(on: target)).isSuperset(of: ["Notes", "Preview"]), "\(line.result)")
        } else {
            let saved = try line.layouts().filter { known[$0.key] == nil }.values.map(\.apps)
            #expect(saved == [delay > 0 ? ["Pages"] : ["Brave", "Notes"]], "\(line.result)")
        }
    }

    /// Restore Setup goes back to the desktop that the keys lead to.
    @Test func theKeysCameFirstBeforeRestoreSetup() async throws {
        let line = try await timeline(from: 2), world = line.world
        defer { world.close() }
        line.choose("Save")
        await line.play()
        world.shuffle()
        line.begin()
        line.goes(to: 1, at: 0)
        line.at(75) { line.choose("Restore") }
        await line.play()
        #expect(world.current == 1 && world.model.statusMessage?.hasPrefix("Setup restored") == true, "\(line.result)")
    }

    /// Nothing moves at the choice, and no earlier key can move it. The user goes on at once, and the command stays here.
    @Test(arguments: [false, true]) func theUserGoesOnRightAfterAChoiceAtRest(_ shortcut: Bool) async throws {
        for next in [25, 100, 175] {
            let line = try await timeline(from: 1), world = line.world
            defer { world.close() }
            line.at(0) { line.choose("Apply", byShortcut: shortcut) }
            line.goes(to: 3, at: next)
            await line.play()
            #expect(isArranged(world) && line.apps(on: 1) == ["Notes", "Preview"] && line.apps(on: 3) == ["Code"], "\(next): \(line.result)")
        }
    }

    /// A full-screen app is no desktop, so no layout waits for it. The user leaves it while the other display still slides.
    @Test func aFullScreenAppIsNotTheDesktopOfTheLayout() async throws {
        let line = try await timeline(from: 1, twoDisplays: true), world = line.world
        defer { world.close() }
        world.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 9)]
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 9)
        line.goes(to: 6, at: 0)
        line.at(300) { line.choose("Apply") }
        line.goes(to: 2, at: 350)
        await line.play()
        #expect(isArranged(world) && world.current == 2 && line.apps(on: 2) == ["Brave", "Notes", "Preview"], "\(line.result)")
    }

    /// The desktop of the layout does not show any more, so the layout stops and says so.
    @Test func theUserLeavesWhileTheWindowsGoToTheirPanes() async throws {
        let line = try await timeline(from: 1), world = line.world
        defer { world.close() }
        var isHere = true
        world.system.onFrameWrite = { [unowned world] _, _ in
            guard isHere else { return }
            isHere = false
            world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 3)
            world.model.beginActiveSpaceStabilization()
        }
        line.choose("Apply")
        await line.play()
        #expect(!isHere && world.current == 3, "\(line.result)")
        #expect(world.model.savedLayoutApplier?.lastRun?.result.placed == 0)
        #expect(world.model.lastActionFeedback != nil, "The user sees what happened")
    }
}

/// macOS, the user and BetterTile on one clock. Only `play` moves the time.
@MainActor private final class SlideTimeline {
    let world: DesktopWorld
    private let file: String
    private var events: [(ms: Int, run: () -> Void)] = []
    private var ms = 0
    /// Input of the user, as macOS tells it: only when, and not what.
    private var lastInput: TimeInterval = 0
    private var lastKey: Int?
    private var noticed: [DisplayID: UInt64] = [:]
    /// Only what the user did. It stops a step of BetterTile.
    private var userInput: TimeInterval = 0, isStopped = false
    var onCarry: ((UInt64, Int) -> Void)?
    /// Runs when a step of BetterTile has pressed its keys.
    var onVisit: ((Int) -> Void)?
    var slideTime = 570
    /// Keys for the desktop where the slides already end change nothing. The steps have to come in the order of their keys.
    var skipsSameDesktop = false
    private var slidesEnd: [DisplayID: UInt64] = [:]
    /// When macOS is done with the slides of a display. It shows one after the other.
    private var isFree: [DisplayID: Int] = [:]
    /// When the windows of the next desktop show, after the keys. The notice comes after the slide. Nil when it never comes.
    var sign = 100, notice: Int? = 150

    init(_ world: DesktopWorld, file: String) {
        (self.world, self.file) = (world, file)
        world.runtime.visitInputIsQuiet = { [unowned self] in lastInput < $0 && !world.passwords.isActive }
        world.runtime.secondsSinceKeyDown = { [unowned self] in
            guard let lastKey else { return .infinity }
            return Double(ms - lastKey) / 1_000
        }
        world.runtime.applyActions = { [unowned self] in actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
    }
    func begin() { (events, ms, isFree, lastKey) = ([], 0, [:], nil) }
    func at(_ time: Int, _ run: @escaping () -> Void) { events.append((time, run)) }
    /// Another command runs until then.
    func hold(until time: Int) {
        guard let applier = world.model.savedLayoutApplier else { return }
        let isHeld = applier.isHeld
        applier.isHeld = { true }
        at(time) { applier.isHeld = isHeld; applier.runNextAction() }
    }
    private func input() { userInput = ProcessInfo.processInfo.systemUptime; lastInput = userInput } // real-time: a stamp that is only compared with later ones

    func choose(_ command: String, byShortcut: Bool = false) {
        input()
        if byShortcut { lastKey = ms }
        switch command {
        case "Save": #expect(world.runtime.beginSetup(.save(nil), revision: world.runtime.setup.revision, actions: { actions }, launcher: world.launcher) == nil)
        case "Restore": #expect(world.runtime.beginSetup(.restore, revision: world.runtime.setup.revision, actions: { actions }, launcher: world.launcher) == nil)
        case "Apply": #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        case "Undo": world.model.undoApply(on: world.screen.id)
        default: world.model.saveCurrentLayout(on: world.screen.id)
        }
    }

    /// As measured on macOS 27: the windows of the next desktop are on the screen some time after the keys. macOS names
    /// the desktop when it stands still, and its notice comes after that.
    func goes(to space: UInt64, at time: Int, swipes: Bool = false) {
        if !swipes { at(time) { self.lastKey = self.ms; self.input() } }
        slide(to: space, at: time, notice: notice)
    }
    private func slide(to space: UInt64, at time: Int, with window: WindowID? = nil, notice: Int? = 150) {
        let display = world.display(of: space).id, start = max(time, isFree[display] ?? 0), end = start + slideTime
        if skipsSameDesktop, slidesEnd[display] == space { return }
        (isFree[display], slidesEnd[display]) = (end, space)
        at(start + sign) { [self] in world.leave(for: space) }
        at(end) { [self] in
            world.system.coming[display] = nil
            if let window { world.system.desktopObservation?.windowMembership[window] = [.init(rawValue: space)] }
            world.system.desktopObservation?.currentSpaceByDisplay[display] = .init(rawValue: space)
            world.system.focusedID = world.system.frontWindow
        }
        guard let notice else { return }
        at(end + notice) { [self] in
            world.model.beginActiveSpaceStabilization()
            for (display, space) in world.system.desktopObservation?.currentSpaceByDisplay ?? [:] { noticed[display] = space.rawValue }
        }
    }

    /// The steps of BetterTile take their time from the same clock.
    private var actions: WorkspaceRestoration.Actions {
        var result = world.actions
        let clock = world.system.manualClock!
        func arrival(_ display: DisplayID, _ space: NativeSpaceID) async -> BetterTileModel.WorkspaceArrival? {
            let pressed = ProcessInfo.processInfo.systemUptime // real-time: a stamp that is only compared with later ones
            // The keys of BetterTile count as keys too.
            (lastInput, lastKey, isStopped) = (pressed, ms, false)
            for _ in 0..<60 {
                do { try await clock.sleep(for: .milliseconds(50)) } catch { return nil }
                if userInput > pressed { isStopped = true; return nil }
                guard noticed[display] == space.rawValue, !world.model.isStabilizingSpace, let state = world.model.observeWorkspace(),
                      let desktop = state.desktop else { continue }
                return .init(desktop: .init(displayID: display, spaceID: space), observation: desktop, generation: state.generation,
                             inputSince: ProcessInfo.processInfo.systemUptime) // real-time: a stamp that is only compared with later ones
            }
            return nil
        }
        result.inputIsQuiet = { [unowned self] in lastInput < $0 }
        result.wasStopped = { [unowned self] in isStopped }
        result.pause = { try await clock.sleep(for: .milliseconds(350)) }
        result.visit = { [unowned self] from, space, _, _ in
            noticed[from.displayID] = nil
            world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: space)
            slide(to: space.rawValue, at: ms)
            onVisit?(ms)
            return await arrival(from.displayID, space)
        }
        result.carry = { [unowned self] window, from, space, _, _, _ in
            guard world.place(window) == from.spaceID.rawValue else { return .refused }
            noticed[from.displayID] = nil
            world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: space)
            slide(to: space.rawValue, at: ms, with: window)
            onCarry?(from.spaceID.rawValue, ms)
            return await arrival(from.displayID, space).map { .arrived($0) } ?? (isStopped ? .interrupted : .refused)
        }
        return result
    }

    /// Runs until nothing moves and no command runs or waits.
    func play() async {
        guard let applier = world.model.savedLayoutApplier else { return }
        var calm = 0
        while calm < 1_000, ms < 60_000 {
            for event in events.filter({ $0.ms <= ms }).sorted(by: { $0.ms < $1.ms }) { event.run() }
            events.removeAll { $0.ms <= ms }
            await world.system.advance(by: .milliseconds(25))
            ms += 25
            calm = events.isEmpty && !applier.mustWait && applier.waitingRequest == nil && !world.runtime.setup.busy ? calm + 25 : 0
        }
        #expect(calm == 1_000, "It never ended")
    }

    func apps(on space: UInt64) -> [String] {
        world.system.windows.filter { world.place($0.id) == space }.map { String($0.bundleIdentifier!.dropFirst(12)) }.sorted()
    }
    func layouts() throws -> [URL: (mode: LayoutMode, apps: [String])] {
        let files = world.model.savedLayoutActions.files
        return Dictionary(uniqueKeysWithValues: try files.entries().map { url in
            let document = try SavedLayoutValidator.decode(files.read(url))
            return (url, (document.mode, document.slots.compactMap { if case let .app(id) = $0.prefer.first { String(id.dropFirst(12)) } else { nil } }.sorted()))
        })
    }
    var result: String {
        "“\(world.model.statusMessage ?? "-")” “\(world.model.savedLayoutApplier?.message ?? "-")” shows \(world.current)"
    }
}
