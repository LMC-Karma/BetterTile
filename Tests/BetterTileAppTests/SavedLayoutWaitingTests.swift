// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct SavedLayoutWaitingTests {
    private func desktop() async throws -> DesktopWorld {
        let world = try DesktopWorld(mode: .manual)
        world.add("Mail", on: 1)
        world.add("Notes", on: 1)
        await world.tour()
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        return world
    }

    private func save(_ document: SavedLayoutDocument, in world: DesktopWorld) throws -> URL {
        let url = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(document))
        world.model.savedLayoutActions.refresh()
        return url
    }

    @Test func theLastClickCanBeTheFirstLayoutAgain() async throws {
        let world = try await desktop()
        defer { world.close() }
        let first = try save(DesktopWorld.halves("Mail", "Notes"), in: world)
        let second = try save(DesktopWorld.halves("Notes", "Mail"), in: world)
        for url in [first, second, first] {
            #expect(world.model.applySavedLayoutAction(url.lastPathComponent, display: world.screen.id))
        }
        await world.settle(5)
        #expect(world.model.savedLayoutApplier?.lastLayoutURL == first)
    }

    @Test func settingsReadsOnlyAfterSaveSetupReturns() async throws {
        let world = try await desktop()
        defer { world.close() }
        world.add("Music", on: 2)
        let applier = try #require(world.model.savedLayoutApplier)
        let home = try #require(world.model.shownDesktop(on: world.screen.id))
        applier.isHeld = { true }
        applier.destination = { _ in home }
        await world.go(to: 2)
        var read: UInt64?
        world.model.withEveryWindow(of: world.screen.id) { [unowned world] in read = world.current }
            refused: { Issue.record("\($0)") }
        #expect(read == nil)
        await world.go(to: 1)
        applier.isHeld = { false }
        applier.runNextAction()
        await world.settle()
        #expect(read == 1)
    }

    @Test func aWaitingSaveNeverCopiesAnotherDesktop() async throws {
        let world = try await desktop()
        defer { world.close() }
        world.add("Music", on: 2)
        let applier = try #require(world.model.savedLayoutApplier)
        applier.isHeld = { true }
        world.model.saveCurrentLayout(on: world.screen.id)
        try #require(await world.go(to: 2))
        applier.isHeld = { false }
        applier.runNextAction()
        await world.finishCommand()
        let files = world.model.savedLayoutActions.files
        let saved = try files.entries().map { try SavedLayoutValidator.decode(files.read($0)) }
        #expect(saved.count == 1)
        #expect(saved.first?.slots.count == 2)
        #expect(Set(saved.flatMap(\.slots).flatMap(\.prefer)) == [.app("com.example.Mail"), .app("com.example.Notes")])
    }

    @Test(arguments: [false, true]) func undoWaitsForSetupEvenWhenLayoutsGoOff(_ turnOff: Bool) async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let original = world.system.windows.map(\.frame)
        _ = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        let applied = world.system.windows.map(\.frame)
        try #require(original != applied && applier.canUndo)
        applier.isHeld = { true }
        world.model.undoApply(on: world.screen.id)
        if turnOff { world.model.setSavedLayoutsEnabled(false) }
        await world.settle()
        #expect(world.system.windows.map(\.frame) == applied)
        applier.isHeld = { false }
        applier.runNextAction()
        await world.settle()
        #expect(world.system.windows.map(\.frame) == original)
    }

    /// The first of two switches has settled. The notice was early, so the
    /// session already matches. The second slide is not yet on screen.
    @Test(arguments: [false, true], ["Apply", "Save Current Layout"])
    func aCommandInTheQuietGapBetweenDesktopKeys(queued: Bool, command: String) async throws {
        let world = try await desktop()
        defer { world.close() }
        world.add("Music", on: 2)
        world.add("Maps", on: 3)
        await world.tour()
        try #require(await world.go(to: 3))
        await world.settle()
        let applier = try #require(world.model.savedLayoutApplier)
        let file = try save(DesktopWorld.halves("Mail", "Notes"), in: world)
        let files = world.model.savedLayoutActions.files
        world.system.showsEmptyDesktops = true
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 2)
        world.model.beginActiveSpaceStabilization()
        for _ in 0..<5 { await world.system.advance(by: .milliseconds(25)) }
        try #require(!world.model.isStabilizingSpace)
        let chosen = world.model.clock.now
        world.runtime.secondsSinceKeyDown = { [unowned world] in 0.65 + (world.model.clock.now - chosen) / .seconds(1) }
        if queued { applier.isHeld = { true } }
        if command == "Apply" {
            try #require(world.model.applySavedLayoutAction(file.lastPathComponent, display: world.screen.id))
        } else { world.model.saveCurrentLayout(on: world.screen.id) }
        await world.system.advance(by: .milliseconds(50))
        world.leave(for: 1)
        await world.arrive(after: .milliseconds(400))
        if queued {
            applier.isHeld = { false }
            applier.runNextAction()
        }
        await world.finishCommand()
        #expect(world.current == 1 && world.visits.isEmpty && world.carried.isEmpty)
        if command == "Apply" {
            #expect(applier.lastRun?.result.placed == 2)
        } else {
            let saved = try files.entries().filter { $0 != file }.map { try SavedLayoutValidator.decode(files.read($0)) }
            #expect(Set(saved.flatMap(\.slots).flatMap(\.prefer)) == [.app("com.example.Mail"), .app("com.example.Notes")])
        }
    }

    /// The second switch can first appear at the end of the 200 ms interval.
    /// A check just before the new windows appear must not finish the choice.
    @Test func aSecondSwitchAtTheEndOfTheWaitKeepsTheLastChoice() async throws {
        let world = try await desktop()
        defer { world.close() }
        world.add("Music", on: 2)
        world.add("Maps", on: 3)
        await world.tour()
        try #require(await world.go(to: 3))
        await world.settle()
        let applier = try #require(world.model.savedLayoutApplier)
        let display = world.screen.id
        applier.isHeld = { true }
        let start = world.model.clock.now
        world.runtime.secondsSinceKeyDown = { [unowned world] in 0.1 + (world.model.clock.now - start) / .seconds(1) }
        world.system.showsEmptyDesktops = true
        world.leave(for: 2)
        world.model.saveCurrentLayout(on: display)
        for _ in 0..<2 { await world.system.advance(by: .milliseconds(100)) }
        world.system.coming[display] = nil
        world.system.desktopObservation?.currentSpaceByDisplay[display] = .init(rawValue: 2)
        for _ in 0..<3 { await world.system.advance(by: .milliseconds(100)) }
        world.leave(for: 1)
        await world.arrive(after: .milliseconds(400))
        applier.isHeld = { false }
        applier.runNextAction()
        await world.finishCommand()
        let files = world.model.savedLayoutActions.files
        let saved = try files.entries().map { try SavedLayoutValidator.decode(files.read($0)) }
        #expect(world.current == 1 && world.visits.isEmpty)
        #expect(Set(saved.flatMap(\.slots).flatMap(\.prefer)) == [.app("com.example.Mail"), .app("com.example.Notes")])
    }

    @Test(arguments: ["draft", "Undo"], [false, true])
    func queuedCommandsWaitForTheSessionAtRelease(_ command: String, notice: Bool) async throws {
        let world = try await desktop()
        defer { world.close() }
        world.add("Music", on: 2)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let draft = DesktopWorld.halves("Mail", "Notes")
        let original = world.frames
        if command == "Undo" {
            _ = try await world.apply(draft)
            try #require(original != world.frames && applier.canUndo)
        } else {
            world.remove(try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Notes" }?.id))
            world.launcher.quit = ["com.example.Notes"]
        }
        try #require(await world.go(to: 2))
        await world.settle()
        let before = world.frames
        world.visits = []
        applier.isHeld = { true }
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 1)
        if command == "Undo" { world.model.undoApply(on: world.screen.id) }
        else { applier.start(draft, displayID: world.screen.id) }
        applier.isHeld = { false }
        let release = world.model.clock.now
        applier.runNextAction()
        for _ in 0..<5 { await world.system.advance(by: .milliseconds(100)) }
        #expect(world.launcher.launches.isEmpty && world.frames == before && world.visits.isEmpty)
        if notice { world.model.beginActiveSpaceStabilization() }
        await world.finishCommand()
        if !notice {
            #expect(world.model.clock.now - release < .seconds(4))
            #expect(world.model.lastActionFeedback?.detail == SavedLayoutApplier.unconfirmedDesktop)
            #expect(world.launcher.launches.isEmpty && world.frames == before && world.visits.isEmpty)
            #expect(applier.hasUndo == (command == "Undo"))
        } else if command == "Undo" {
            #expect(world.frames == original && !applier.hasUndo)
        } else {
            #expect(applier.lastRun?.result.placed == 2 && world.launcher.launches == ["com.example.Notes"])
        }
    }

    @Test func anUndoStartsBeforeTheNextApply() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let file = try save(DesktopWorld.halves("Notes", "Mail"), in: world)
        _ = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        try #require(applier.canUndo)
        applier.startUndo()
        #expect(applier.mustWait)
        #expect(world.model.applySavedLayoutAction(file.lastPathComponent, display: world.screen.id))
        await world.settle(5)
        #expect(applier.lastLayoutURL == file && applier.canUndo)
    }

    @Test(arguments: [false, true]) func escapeDuringCaptureDropsTheNextApply(whileEndingFocus: Bool) async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        var key: ((UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { key = $0; return { key = nil } }
        var captured = false, cancelled = false
        if whileEndingFocus { applier.endFocusMode = { _ in key?(53) } }
        applier.captureAfterFocus(on: world.screen.id, refused: { cancelled = $0 is CancellationError }) { captured = true }
        applier.start(DesktopWorld.halves("Mail", "Notes"), displayID: world.screen.id)
        if !whileEndingFocus { key?(53) }
        await world.settle(5)
        #expect(cancelled && !captured)
        #expect(applier.lastRun == nil && key == nil && !applier.isBusy)
    }

    @Test func escapeWhileFocusWindowsReturnLeavesTheLibraryAlone() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        _ = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        await world.startFocusMode(mail)
        world.leaveTheDockLate([notes], after: .milliseconds(900))
        let files = world.model.savedLayoutActions.files
        let before = try files.entries()
        var key: ((UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { key = $0; return { key = nil } }
        world.model.saveCurrentLayout(on: world.screen.id)
        _ = await world.system.waitFor(timeout: .seconds(3)) { applier.isCapturing && key != nil }
        try #require(applier.isCapturing && key != nil)
        key?(53)
        await world.finishCommand()
        #expect(try files.entries() == before)
        #expect(world.model.lastActionFeedback?.message == "Save cancelled")
        #expect(key == nil && !applier.isBusy)
    }

    @Test func aWideWindowLeavesTheOtherPaneToItsSecondChoice() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Paint", on: 1, minimum: .init(width: 1100, height: 780))
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        let run = try await world.apply(DesktopWorld.columns("Paint|Notes", "Paint", "Mail"))
        #expect(world.place(notes) == 1 && world.newWindows.isEmpty, "\(world.newWindows) \(run.presentation.message)")
    }

    @Test func anAutomaticApplyOwnsTheWaitForFocusMode() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        var busy = false
        applier.endFocusMode = { _ in busy = applier.mustWait }
        let document = DesktopWorld.halves("Mail", "Notes"), display = world.screen.id
        _ = await world.system.drive { await applier.apply(document, displayID: display, automatic: true) }
        #expect(busy && !applier.isBusy)
        applier.endFocusMode = { _ in }
    }

    @Test func anAutomaticApplyExplainsTheWindowThatKeptMoving() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let display = world.screen.id, notes = world.system.windows[1].id
        let document = DesktopWorld.halves("Mail", "Notes")
        _ = await world.system.drive { await applier.apply(document, displayID: display, excluding: [notes], automatic: true) }
        let run = try #require(applier.lastRun)
        #expect(run.result.placed == 1 && run.presentation.pillDetail.contains("Notes"), "\(run.presentation.pillDetail)")
    }

    @Test func anEmptyDesktopHasNothingToArrange() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        await world.tour()
        let run = try await world.apply(DesktopWorld.columns("", ""))
        #expect(run.status == .notApplied && run.presentation.severity == .warning, "\(run.presentation.message)")
        #expect(world.session(1)?.mode == .manual && !run.offersUndo)
    }

    /// A minimized window can keep its desktop before BetterTile starts listening for minimize events.
    private func onlyWindow(_ id: WindowID, minimized: Bool, in world: DesktopWorld) {
        world.system.showsEmptyDesktops = true
        if minimized {
            world.system.minimizedMembership[id] = world.system.desktopObservation?.windowMembership[id]
            world.edit(id) { $0.isMinimized = true; $0.isFloating = true }
        } else {
            world.system.aboveNormalLevel.insert(id)
        }
    }

    /// macOS still names Desktop 1 while its window list cannot show that Desktop 2 is coming.
    @Test(arguments: ["at choice", "during switch", "permanent"])
    func aMissingWindowListCannotReleaseACommand(_ gap: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        let files = world.model.savedLayoutActions.files
        world.system.showsEmptyDesktops = true
        world.leave(for: 2)
        world.system.missingMotionList = gap != "during switch"
        world.model.saveCurrentLayout(on: world.screen.id)
        await world.system.advance(by: .milliseconds(100))
        world.system.missingMotionList = true
        for _ in 0..<3 { await world.system.advance(by: .milliseconds(100)) }
        if gap != "permanent" {
            world.system.missingMotionList = false
            await world.arrive(after: .milliseconds(400))
        }
        await world.finishCommand()
        let saved = try files.entries().map { try SavedLayoutValidator.decode(files.read($0)) }
        if gap == "permanent" {
            #expect(saved.isEmpty && world.model.lastActionFeedback?.detail == SavedLayoutApplier.unconfirmedDesktop)
        } else {
            #expect(saved.flatMap(\.slots).flatMap(\.prefer) == [.app("com.example.Notes")])
        }
        #expect(world.visits.isEmpty)
    }

    @Test(arguments: ["Save Current Setup", "Restore Setup", "Apply", "queued Apply"])
    func aMissingWindowListNeverStartsAVisitOrOpensAnApp(_ command: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(mail)
        world.launcher.quit = ["com.example.Mail"]
        await world.settle()
        let saved = world.saved, before = world.frames
        let applier = try #require(world.model.savedLayoutApplier)
        world.visits = []
        world.system.showsEmptyDesktops = true
        world.system.missingMotionList = true
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        if command.hasSuffix("Apply") {
            let url = try save(DesktopWorld.halves("Mail", "Notes"), in: world)
            if command == "queued Apply" { applier.isHeld = { true } }
            try #require(world.model.applySavedLayoutAction(url.lastPathComponent, display: world.screen.id))
            if command == "queued Apply" {
                await world.system.advance(by: .milliseconds(200))
                applier.isHeld = { false }
                applier.runNextAction()
            }
            await world.finishCommand()
            #expect(applier.message == SavedLayoutApplier.unconfirmedDesktop)
        } else {
            let refusal = world.runtime.beginSetup(command == "Restore Setup" ? .restore : .save(nil),
                revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher)
            try #require(refusal == nil)
            await world.finishCommand()
            #expect(world.runtime.setup.problem == SavedLayoutApplier.unconfirmedDesktop)
        }
        #expect(world.frames == before && world.saved == saved)
        #expect(world.launcher.launches.isEmpty && world.visits.isEmpty && world.newWindows.isEmpty)
    }

    /// A named Apply and a command whose place was already known can reach
    /// the handoff without an active slide observer.
    @Test(arguments: ["named Apply", "queued named Apply", "queued Apply", "draft", "Save Current Layout", "Save Current Setup"])
    func aListLostAtHandoffCannotAuthorizeWork(_ command: String) async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        world.system.showsEmptyDesktops = true
        let draft = DesktopWorld.halves("Mail", "Music")
        let file = try save(draft, in: world)
        world.launcher.quit = ["com.example.Music"]
        let before = world.frames, saved = world.saved
        let display = world.screen.id
        switch command {
        case "named Apply":
            let here = try #require(world.model.shownDesktop(on: display))
            world.system.missingMotionList = true
            try #require(world.model.applySavedLayoutAction(file.lastPathComponent, display: display, on: here))
        case "Save Current Setup":
            applier.captureAfterFocus(on: display, refused: { _ in Issue.record("Capture failed") }) {}
            try #require(applier.isCapturing)
            try #require(world.runtime.beginSetup(.save(nil), revision: world.runtime.setup.revision,
                actions: { world.actions }, launcher: world.launcher) == nil)
        default:
            applier.isHeld = { true }
            if command.hasSuffix("Apply") {
                let here = try #require(world.model.shownDesktop(on: display))
                let target = command == "queued named Apply" ? here : nil
                try #require(world.model.applySavedLayoutAction(file.lastPathComponent, display: display, on: target))
            } else if command == "draft" { applier.start(draft, displayID: display) }
            else { world.model.saveCurrentLayout(on: display) }
            try #require(applier.waitingRequest != nil)
            applier.isHeld = { false }
        }
        world.system.missingMotionList = true
        applier.runNextAction()
        await world.finishCommand()
        #expect(world.model.lastActionFeedback?.detail == SavedLayoutApplier.unconfirmedDesktop
            || world.runtime.setup.problem == SavedLayoutApplier.unconfirmedDesktop)
        #expect(world.frames == before && world.saved == saved && world.launcher.launches.isEmpty)
        #expect(try world.model.savedLayoutActions.files.entries() == [file])
    }

    @Test(arguments: ["missing list", "queued with missing list", "switch while queued"])
    func anUnconfirmedDesktopPreservesUndo(_ situation: String) async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let original = world.frames
        _ = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        let applied = world.frames
        try #require(original != applied && applier.canUndo)
        world.visits = []
        let queued = situation != "missing list"
        world.system.missingMotionList = !queued
        if queued { applier.isHeld = { true } }
        world.model.undoApply(on: world.screen.id)
        if queued {
            await world.system.advance(by: .milliseconds(200))
            if situation == "switch while queued" { world.leave(for: 2) }
            else { world.system.missingMotionList = true }
            applier.isHeld = { false }
            applier.runNextAction()
        }
        await world.finishCommand()
        #expect(world.frames == applied && world.visits.isEmpty && applier.canUndo)
        #expect(world.model.lastActionFeedback?.detail == SavedLayoutApplier.unconfirmedDesktop)
        world.system.missingMotionList = false
        world.system.coming = [:]
        world.model.undoApply(on: world.screen.id)
        await world.finishCommand()
        #expect(world.frames == original && !applier.hasUndo)
    }

    /// A closed window can stay in WindowServer with its desktop although the app no longer lists it.
    /// Choose the command before either of the normal window sweeps has run.
    @Test(arguments: ["Save Current Layout", "Apply", "Save Current Setup", "Restore Setup"], [UInt64(1), 5])
    func theLastWindowClosedJustBeforeTheCommand(command: String, desktop: UInt64) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: desktop == 5)
        defer { world.close() }
        let mail = world.add("Mail", on: desktop)
        world.add("Notes", on: 2)
        await world.tour()
        if command == "Restore Setup" { try #require(await world.save() == nil) }
        let display = world.display(of: desktop).id
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.system.showsEmptyDesktops = true
        world.system.keptClosedWindowIDs = [mail]
        world.system.applicationBundles[mail] = "com.example.Mail"
        try #require(world.system.closedWindowIDs.isEmpty)
        switch command {
        case "Save Current Layout":
            world.model.saveCurrentLayout(on: display)
            await world.finishCommand()
            #expect(world.model.lastActionFeedback?.detail == "There are no windows to save on this desktop.")
            #expect(try world.model.savedLayoutActions.files.entries().isEmpty)
        case "Apply":
            let url = try save(DesktopWorld.halves("Mail", "Notes"), in: world)
            try #require(world.model.applySavedLayoutAction(url.lastPathComponent, display: display))
            await world.finishCommand()
            #expect(world.model.savedLayoutApplier?.lastRun?.result.placed == 2)
        default:
            let saving = command == "Save Current Setup"
            let refusal = world.runtime.beginSetup(saving ? .save(nil) : .restore, revision: world.runtime.setup.revision,
                actions: { world.actions }, launcher: world.launcher)
            try #require(refusal == nil)
            await world.finishCommand()
            #expect(world.runtime.setup.problem == nil && world.saved(with: "Notes") != nil, "\(world.runtime.setup.problem ?? "")")
            #expect((world.saved(with: "Mail") != nil) == !saving)
        }
        let reopened = world.system.windows.filter { $0.bundleIdentifier == "com.example.Mail" && $0.id != mail }
        let opens = command == "Restore Setup" || command == "Apply"
        #expect(reopened.map { world.place($0.id) } == (opens ? [desktop] : []))
    }

    @Test(arguments: ["unreadable app", "incoming window", "empty destination"])
    func aDepartureStillStopsAnUnconfirmedCommand(_ evidence: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        world.system.showsEmptyDesktops = true
        switch evidence {
        case "unreadable app":
            world.system.keptClosedWindowIDs = [mail]
            world.system.applicationHoldsUntil[world.pid(of: "com.example.Mail")] = .infinity
        case "incoming window":
            world.system.keptClosedWindowIDs = [mail]
            world.leave(for: 2)
        default: world.leave(for: 4)
        }
        let url = try save(DesktopWorld.halves("Mail", "Closed"), in: world)
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let before = world.frames
        try #require(world.model.applySavedLayoutAction(url.lastPathComponent, display: world.screen.id))
        await world.finishCommand()
        #expect(world.model.savedLayoutApplier?.message == SavedLayoutApplier.unconfirmedDesktop)
        #expect(world.frames == before && world.launcher.launches.isEmpty && world.newWindows.isEmpty)
    }

    @Test(arguments: [false, true]) func aQuietDesktopWithoutNormalWindowsAllowsCaptureAndApply(minimized: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let id = world.add("Mail", on: 1)
        await world.tour()
        onlyWindow(id, minimized: minimized, in: world)
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let files = world.model.savedLayoutActions.files
        world.model.saveCurrentLayout(on: world.screen.id)
        await world.finishCommand()
        #expect(world.model.lastActionFeedback?.detail != SavedLayoutApplier.unconfirmedDesktop)
        #expect(try files.entries().count == (minimized ? 0 : 1))
        let url = try save(DesktopWorld.halves("Mail", "Notes"), in: world)
        try #require(world.model.applySavedLayoutAction(url.lastPathComponent, display: world.screen.id))
        await world.finishCommand()
        #expect(world.model.savedLayoutApplier?.lastRun?.result.placed == 2)
        #expect(world.system.windows.first(where: { $0.id == id })?.isMinimized == false)
    }

    @Test(arguments: [false, true]) func aQuietSecondDisplayAllowsSaveAndRestore(minimized: Bool) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), player = world.add("Player", on: 5)
        await world.tour()
        onlyWindow(player, minimized: minimized, in: world)
        let original = try #require(world.frame(mail))
        for command in [WorkspaceRuntime.SetupCommand.save(nil), .restore] {
            let refusal = world.runtime.beginSetup(command, revision: world.runtime.setup.revision,
                actions: { world.actions }, launcher: world.launcher)
            try #require(refusal == nil)
            await world.finishCommand()
            try #require(world.runtime.setup.problem == nil && !world.saved.isEmpty)
            if command.isSave { world.edit(mail) { $0.frame.origin.x += 60 } }
        }
        #expect(world.frame(mail)?.approximatelyEquals(original, tolerance: 0.000_001) == true)
    }

    @Test(arguments: [false, true]) func missingAppsOnAnEmptyDesktop(_ follows: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        applier.application = { _ in nil }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        var document = DesktopWorld.columns("Calendar", "Notes")
        document.keepForNewWindows = follows
        let url = try save(document, in: world)
        try #require(world.model.applySavedLayoutAction(url.lastPathComponent, display: world.screen.id))
        await world.finishCommand()
        let run = try #require(applier.lastRun)
        #expect(run.presentation.issues.filter { $0.kind == .notInstalled }.count == 2)
        #expect(run.status == (follows ? .applied : .notApplied))
        #expect(run.offersUndo == follows && applier.canUndo == follows)
        #expect(world.session(1)?.mode == (follows ? .bento : .manual))
        #expect((world.session(1)?.followed != nil) == follows)
        if follows {
            #expect(run.presentation.summary.contains("waiting for new windows"))
            world.model.undoApply(on: world.screen.id)
            await world.finishCommand()
            #expect(world.session(1)?.mode == .manual && world.session(1)?.followed == nil)
        }
    }

    @Test func applyingToAnEmptyDesktopKeepsTheEarlierUndo() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let before = world.frames
        let old = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        await world.finishCommand()
        try #require(old.offersUndo && before != world.frames)
        let message = applier.message
        await world.go(to: 2)
        await world.settle()
        #expect(applier.message == message)
        let empty = try await world.apply(DesktopWorld.columns("", ""))
        await world.finishCommand()
        #expect(!empty.offersUndo && empty.status == .notApplied)
        world.model.undoApply(on: world.screen.id)
        await world.finishCommand()
        #expect(world.current == 1 && before == world.frames && !applier.canUndo)
    }

    @Test(arguments: [LayoutMode.manual, .bento, .tabbed], [false, true])
    func applyHereNeedsAWindowOrAPaneToKeep(_ mode: LayoutMode, _ keep: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        applier.application = { _ in nil }
        var layout = switch mode {
        case .manual: DesktopWorld.halves("Mail", "Notes")
        case .tabbed: DesktopWorld.panes(["Mail"], ["Notes"])
        default: DesktopWorld.columns("Mail", "Notes")
        }
        // A layout can keep this field when its owner converts it to Manual.
        layout.keepForNewWindows = keep
        let preview = try applier.preview(layout, displayID: desktop.displayID, reviewing: desktop)
        let prompt = try #require(preview.confirmation(screenName: { _ in "Studio" }))
        let canWait = keep && mode != .manual
        #expect(prompt.canSubmit == canWait)
        #expect(prompt.detail.contains("new windows") == canWait)
        #expect(world.launcher.launches.isEmpty && world.session(1)?.mode == .manual)
    }

    @Test func aManualDraftNeverAsksToBeSavedForFollowing() async throws {
        let world = try await desktop()
        defer { world.close() }
        var layout = DesktopWorld.halves("Mail", "Notes")
        layout.keepForNewWindows = true
        let applier = try #require(world.model.savedLayoutApplier)
        _ = await world.system.drive { await applier.apply(layout, displayID: world.screen.id) }
        let run = try #require(applier.lastRun)
        #expect(run.status == .applied && !run.needsSaveForFollowing)
        #expect(world.session(1)?.followed == nil)
    }

    @Test func aChangedReviewExplainsWhyNothingMoved() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let display = world.screen.id, desktop = try #require(world.model.shownDesktop(on: display))
        let document = DesktopWorld.halves("Mail", "Notes"), url = try save(document, in: world)
        let review = try #require(try applier.preview(document, displayID: display, reviewing: desktop).review)
        applier.isHeld = { true }
        try #require(world.model.applySavedLayoutAction(url.lastPathComponent, on: desktop, reviewed: review))
        try SavedLayoutValidator.encode(DesktopWorld.halves("Notes", "Mail")).write(to: url)
        applier.isHeld = { false }
        applier.runNextAction()
        await world.settle()
        #expect(applier.lastRun == nil && world.model.lastActionFeedback?.kind == .failure)
        #expect(world.model.lastActionFeedback?.detail?.contains("layout changed") == true)
    }

    @Test(arguments: ["deleted", "off", "disconnected"]) func aWaitingApplyLosesItsTarget(_ cause: String) async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let display = world.screen.id, url = try save(DesktopWorld.halves("Mail", "Notes"), in: world)
        applier.isHeld = { true }
        try #require(world.model.applySavedLayoutAction(url.lastPathComponent, display: display))
        switch cause {
        case "deleted": try FileManager.default.removeItem(at: url)
        case "off": world.model.setSavedLayoutsEnabled(false)
        default: world.system.availableDisplays = []
        }
        applier.isHeld = { false }
        applier.runNextAction()
        await world.settle()
        #expect(applier.lastRun == nil && !applier.isBusy)
        if cause == "deleted" {
            #expect(world.model.lastActionFeedback?.detail?.contains("try again") == false)
        }
    }

    private func trigger(_ world: DesktopWorld, _ applier: SavedLayoutApplier) -> DisplayTriggerRuntime {
        let runtime = DisplayTriggerRuntime(applier: applier, initial: [], clock: world.system.manualClock!.clock)
        runtime.observesInput = false
        let screen = world.screen
        let fingerprint = DisplayFingerprint(uuid: "MAIN", vendor: 1, model: 2, serial: 3, builtIn: true, name: "Main", frame: screen.frame)
        runtime.liveDisplays = { [.init(id: screen.id, fingerprint: fingerprint)] }
        runtime.triggers = { [.init(layoutFile: "work.json", enabled: true, alsoAfterWake: false, displays: [fingerprint], target: 0)] }
        runtime.loadLayout = { _ in DesktopWorld.halves("Mail", "Notes") }
        runtime.observeFrames = { _ in [:] }
        return runtime
    }

    @Test func anAutomaticApplyWaitsForSetup() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let runtime = trigger(world, applier)
        defer { runtime.stop() }
        applier.isHeld = { true }
        runtime.displaysChanged()
        await world.settle(5)
        #expect(applier.lastRun == nil)
        applier.isHeld = { false }
        await world.settle(5)
        #expect(runtime.runs["work.json"]?.result.placed == 2)
    }

    /// A layout that changes while it waits is not the one that the user chose.
    @Test func theApplyButtonComparesTheFileAfterWaiting() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let runtime = trigger(world, applier)
        defer { runtime.stop() }
        runtime.runs["work.json"] = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        applier.isHeld = { true }
        runtime.applyNow("work.json")
        runtime.loadLayout = { _ in DesktopWorld.halves("Notes", "Mail") }
        applier.isHeld = { false }
        applier.runNextAction()
        await world.settle(5)
        #expect(applier.lastDocument == DesktopWorld.halves("Mail", "Notes") && applier.message == SavedLayoutApplier.fileChanged)
        runtime.applyNow("work.json")
        await world.settle(5)
        #expect(applier.lastDocument == DesktopWorld.halves("Notes", "Mail"))
    }

    @Test(arguments: [false, true]) func settingsChecksItsFileAfterSetup(_ deleted: Bool) async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let document = DesktopWorld.halves("Mail", "Notes"), url = try save(document, in: world)
        let editor = SavedLayoutEditor(files: world.model.savedLayoutActions.files)
        try #require(editor.load(url))
        let session = SavedLayoutApplySession(applier: applier, positions: { editor.positionContext })
        applier.isHeld = { true }
        session.apply(document: document, displayID: world.screen.id)
        if deleted { try FileManager.default.removeItem(at: url) }
        else { try SavedLayoutValidator.encode(DesktopWorld.halves("Notes", "Mail")).write(to: url) }
        applier.isHeld = { false }
        applier.runNextAction()
        await world.settle()
        #expect(applier.lastRun?.result.placed != 2 && session.problem != nil)
    }

    @Test func theShortcutComparesTheFileAfterSetup() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let url = try save(DesktopWorld.halves("Mail", "Notes"), in: world)
        let changed = DesktopWorld.halves("Notes", "Mail")
        applier.isHeld = { true }
        try #require(world.model.applySavedLayoutAction(url.lastPathComponent, display: world.screen.id))
        try SavedLayoutValidator.encode(changed).write(to: url)
        applier.isHeld = { false }
        applier.runNextAction()
        await world.settle()
        #expect(applier.lastRun == nil && world.model.statusMessage == SavedLayoutApplier.fileChanged)
        #expect(world.model.lastActionFeedback?.kind == .failure)
        #expect(world.model.applySavedLayoutAction(url.lastPathComponent, display: world.screen.id))
        await world.settle(5)
        #expect(applier.lastDocument == changed && applier.lastRun?.result.placed == 2)
    }

    @Test func twoApplyClicksDoNotRunAtOnce() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let runtime = trigger(world, applier)
        defer { runtime.stop() }
        runtime.runs["work.json"] = try await world.apply(DesktopWorld.halves("Notes", "Mail"))
        var preparing = false
        applier.prepareDesktop = { _, desktop in
            preparing = true
            await Task.yield()
            preparing = false
            return (desktop, nil)
        }
        applier.didFinish = { #expect(!preparing) }
        runtime.applyNow("work.json")
        #expect(applier.isBusy == true)
        runtime.applyNow("work.json")
        await world.settle()
        #expect(runtime.runs["work.json"]?.result.placed == 2 && !applier.isBusy)
    }

    @Test func twoWideWindowsDoNotAskForAnotherOne() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        for app in ["Paint", "Notes"] {
            world.add(app, on: 1, minimum: .init(width: 1100, height: 780))
        }
        world.add("Mail", on: 1)
        await world.tour()
        _ = try await world.apply(DesktopWorld.columns("Paint|Notes", "Paint", "Mail"))
        #expect(world.newWindows.isEmpty && world.launcher.launches.isEmpty)
    }

    @Test func aHiddenWindowAndAClosedAppShareThePanes() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        await world.tour()
        world.edit(mail) { $0.isHidden = true }
        world.launcher.quit = ["com.example.Notes"]
        let run = try await world.apply(DesktopWorld.columns("Mail|Notes", "Mail"))
        #expect(world.newWindows.isEmpty && world.launcher.launches == ["com.example.Notes"])
        #expect(run.result.placed == 2 && world.place(mail) == 1)
    }

    @Test func aStoppedApplyDoesNotKeepThePreviousLayoutAsItsOwner() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let first = DesktopWorld.halves("Mail", "Notes"), second = DesktopWorld.halves("Notes", "Mail")
        _ = try await world.apply(first)
        applier.prepareDesktop = { _, owner in (owner, .stopped("This desktop is unavailable.")) }
        let run = try await world.apply(second, named: true)
        let session = SavedLayoutApplySession(applier: applier)
        #expect(run.result.placed == 0 && !session.adoptRun(document: first))
        #expect(session.adoptRun(document: second))
    }

    @Test func aClickAsSetupEndsReplacesTheWaitingApply() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let first = try save(DesktopWorld.halves("Mail", "Notes"), in: world)
        let second = try save(DesktopWorld.halves("Notes", "Mail"), in: world)
        applier.isHeld = { true }
        try #require(world.model.applySavedLayoutAction(first.lastPathComponent, display: world.screen.id))
        applier.isHeld = { false }
        try #require(world.model.applySavedLayoutAction(second.lastPathComponent, display: world.screen.id))
        applier.runNextAction()
        await world.settle(5)
        #expect(applier.lastLayoutURL == second)
    }

    private func binding(_ document: SavedLayoutDocument, in world: DesktopWorld) throws -> DisplayTriggerRuntime {
        let applier = try #require(world.model.savedLayoutApplier), screen = world.screen
        let runtime = DisplayTriggerRuntime(applier: applier, initial: [], clock: world.system.manualClock!.clock)
        runtime.observesInput = false
        let fingerprint = DisplayFingerprint(uuid: "MAIN", vendor: 1, model: 2, serial: 3, builtIn: true, name: "Main", frame: screen.frame)
        runtime.liveDisplays = { [.init(id: screen.id, fingerprint: fingerprint)] }
        runtime.triggers = { [.init(layoutFile: "work.json", enabled: true, alsoAfterWake: false, displays: [fingerprint], target: 0)] }
        runtime.observeFrames = { _ in [:] }
        runtime.loadLayout = { _ in document }
        runtime.runs["work.json"] = try #require(applier.lastRun)
        return runtime
    }

    @Test func aShortcutIsNotTakenForAnotherLayoutThatRuns() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let document = DesktopWorld.halves("Mail", "Notes"), file = try save(document, in: world).lastPathComponent
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.settle(5)
        try #require(applier.lastDocument == document && !applier.isBusy)
        let runtime = try binding(DesktopWorld.halves("Notes", "Mail"), in: world)
        defer { runtime.stop() }
        runtime.applyNow("work.json")
        try #require(applier.isApplying)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.settle(8)
        #expect(applier.lastDocument == document)
    }

    @Test func theSameShortcutAfterEscapeAppliesAgain() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let document = DesktopWorld.halves("Mail", "Notes"), file = try save(document, in: world).lastPathComponent
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        try #require(applier.isApplying(document, on: world.screen.id))
        applier.cancel()
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.settle(8)
        #expect(applier.lastRun?.result.placed == 2, "\(applier.message ?? "")")
    }

    @Test func settingsShowsNoOldWordsWhileItsApplyWaits() async throws {
        let world = try await desktop()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        let document = DesktopWorld.halves("Mail", "Notes"), url = try save(document, in: world)
        let editor = SavedLayoutEditor(files: world.model.savedLayoutActions.files)
        try #require(editor.load(url))
        _ = try await world.apply(DesktopWorld.halves("Notes", "Mail"))
        let session = SavedLayoutApplySession(applier: applier, positions: { editor.positionContext })
        applier.isHeld = { true }
        session.apply(document: document, displayID: world.screen.id)
        #expect(session.problem == nil)
        guard case .applying = session.phase else { Issue.record("The page does not show that the Apply waits."); return }
        // Escape drops it.
        applier.dropNextAction()
        guard case .idle = session.phase else { Issue.record("The page still waits."); return }
        #expect(session.problem == nil)
        session.apply(document: document, displayID: world.screen.id)
        applier.isHeld = { false }
        applier.runNextAction()
        await world.settle(5)
        #expect(applier.lastDocument == document && session.problem == nil && session.run != nil)
    }

    @Test(arguments: [true, false]) func applyWaitsForTheWindowSwitcher(_ closes: Bool) async throws {
        let world = try await desktop()
        defer { world.close() }
        let brave = world.add("Brave", on: 2)
        await world.tour()
        world.runtime.beginPicker()
        try #require(world.runtime.picker != nil)
        var pauses = 0
        world.onPause = { [unowned world] in
            pauses += 1
            if closes, pauses == 3 { world.runtime.picker?.cancel() }
        }
        let run = try await world.apply(DesktopWorld.halves("Mail", "Brave"))
        // Without an answer, the windows that are here fill the layout.
        #expect(world.place(brave) == (closes ? 1 : 2) && run.result.placed == 2, "\(run.presentation.pillDetail)")
        #expect(run.presentation.pillDetail.contains("BetterTile waited for an answer") != closes, "\(run.presentation.pillDetail)")
        world.runtime.picker?.cancel()
    }
}
