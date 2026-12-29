// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// macOS names the next desktop about half a second after the user's keys or swipe. What the user chooses before that
/// is for the desktop that they go to.
@MainActor @Suite(.appTestApplication) struct DesktopArrivalTests {
    /// Preview and Notes are on desktop 1, Brave and Chat on 2, and desktop 4 is empty.
    private func world() async throws -> (DesktopWorld, String) {
        let world = try DesktopWorld(mode: .bento)
        world.add("Preview", on: 1); world.add("Notes", on: 1)
        world.add("Brave", on: 2); world.add("Chat", on: 2)
        world.add("Code", on: 3)
        await world.tour()
        var document = DesktopWorld.columns("Notes", "Preview")
        document.name = "Work"
        document.layout = .split(axis: .vertical, ratios: [0.3, 0.7], children: document.slots.map { .slot($0.id) })
        let url = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(document))
        world.model.savedLayoutActions.refresh()
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        return (world, url.lastPathComponent)
    }
    private func apps(_ world: DesktopWorld, on space: UInt64) -> [String] {
        world.system.windows.filter { world.place($0.id) == space }.map { String($0.bundleIdentifier!.dropFirst(12)) }.sorted()
    }
    private func layouts(_ world: DesktopWorld) throws -> [URL: [String]] {
        let files = world.model.savedLayoutActions.files
        return Dictionary(uniqueKeysWithValues: try files.entries().map { url in
            (url, try SavedLayoutValidator.decode(files.read(url)).slots.compactMap { if case let .app(id) = $0.prefer.first { String(id.dropFirst(12)) } else { nil } }.sorted())
        })
    }
    private func begin(_ command: WorkspaceRuntime.SetupCommand, in world: DesktopWorld) -> String? {
        world.runtime.beginSetup(command, revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher)
    }

    /// The user leaves desktop 2 or the empty desktop 4, and chooses `command` on the way to desktop 1.
    @Test(arguments: ["Apply", "Apply in Settings", "Undo", "Save Current Layout", "Save", "Restore"], [UInt64(2), 4])
    func aChoiceOnTheWayIsForTheNextDesktop(_ command: String, _ start: UInt64) async throws {
        let (world, file) = try await world()
        defer { world.close() }
        let before = world.frames, known = try layouts(world), applier = try #require(world.model.savedLayoutApplier)
        let two = apps(world, on: 2), notes = try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Notes" }).id
        if command == "Undo" {
            #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
            await world.finishCommand()
            #expect(applier.hasUndo && world.frames != before)
        }
        if command == "Restore" { #expect(await world.save() == nil) }
        await world.go(to: start)
        await world.settle()
        world.system.showsEmptyDesktops = true
        world.leave(for: 1)
        switch command {
        case "Apply": #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        case "Apply in Settings": applier.start(try world.model.savedLayoutActions.load(file), displayID: world.screen.id)
        case "Undo": world.model.undoApply(on: nil)
        case "Save Current Layout": world.model.saveCurrentLayout(on: world.screen.id)
        case "Save": #expect(begin(.save(nil), in: world) == nil)
        default: #expect(begin(.restore, in: world) == nil)
        }
        await world.system.advance(by: .milliseconds(200))
        #expect(!applier.mustWait, "The desktop does not show yet")
        await world.arrive()
        await world.finishCommand()
        #expect(world.current == 1, "\(world.model.statusMessage ?? "-")")
        #expect(apps(world, on: 1) == ["Notes", "Preview"] && apps(world, on: 2) == two)
        let width = try #require(world.frame(notes)).size.width / world.screen.visibleFrame.size.width
        switch command {
        case "Apply", "Apply in Settings": #expect(width < 0.35, "The layout is on desktop 1: \(width)")
        case "Undo": #expect(world.frames == before && !applier.hasUndo)
        case "Save Current Layout": #expect(try layouts(world).filter { known[$0.key] == nil }.values.map { $0 } == [["Notes", "Preview"]])
        default: #expect(world.runtime.setup.problem == nil && !world.saved.isEmpty)
        }
    }

    /// The next desktop is empty and macOS takes a second. The windows of the old one left the screen, so the choice still waits.
    @Test func aSlowSlideToAnEmptyDesktop() async throws {
        let (world, file) = try await world()
        defer { world.close() }
        await world.go(to: 2)
        await world.settle()
        world.leave(for: 4)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.arrive(after: .milliseconds(1_200))
        await world.finishCommand()
        #expect(world.current == 4 && apps(world, on: 4) == ["Notes", "Preview"] && apps(world, on: 2) == ["Brave", "Chat"])
    }

    /// The user presses the keys of three desktops at once. macOS shows one after the other, and the choice is for the last one.
    @Test func severalKeysInARow() async throws {
        let (world, file) = try await world()
        defer { world.close() }
        #expect(world.current == 1)
        world.runtime.secondsSinceKeyDown = { 0.1 }
        world.leave(for: 2)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        for (shown, next) in [(UInt64(2), UInt64(3)), (3, 4)] {
            await world.system.advance(by: .milliseconds(700))
            world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: shown)
            world.leave(for: next)
        }
        await world.arrive(after: .milliseconds(700))
        await world.finishCommand()
        #expect(world.current == 4 && apps(world, on: 4) == ["Notes", "Preview"], "\(world.model.statusMessage ?? "-")")
    }

    /// The other display slides to another desktop. Its notice stops a command, so the command waits for it.
    @Test func theOtherDisplaySlides() async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.add("Preview", on: 1); world.add("Notes", on: 1)
        let other = try #require(world.system.availableDisplays.last { $0.id != world.screen.id }).id
        let spaces = try #require(world.system.desktopObservation?.desktopOrder[other])
        world.add("Brave", on: spaces[0].rawValue); world.add("Chat", on: spaces[1].rawValue)
        await world.tour()
        await world.go(to: spaces[0].rawValue)
        await world.settle()
        let file = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(DesktopWorld.columns("Preview", "Notes"))).lastPathComponent
        world.model.savedLayoutActions.refresh()
        world.leave(for: spaces[1].rawValue)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        #expect(world.model.savedLayoutApplier?.isBusy == false)
        await world.arrive()
        await world.finishCommand()
        #expect(world.model.savedLayoutApplier?.lastRun?.result.placed == 2, "\(world.model.savedLayoutApplier?.lastRun?.presentation.message ?? world.model.statusMessage ?? "-")")
    }

    /// With no recent key and no sign of a slide, a click starts the command at once.
    @Test(arguments: [0.5, 1]) func aChoiceOnADesktopThatStandsStillRunsAtOnce(_ lastKey: TimeInterval) async throws {
        let (world, file) = try await world()
        defer { world.close() }
        world.system.showsEmptyDesktops = true
        world.runtime.secondsSinceKeyDown = { lastKey }
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        #expect(world.model.savedLayoutApplier?.isBusy == true)
        await world.finishCommand()
        #expect(begin(.save(nil), in: world) == nil)
        #expect(world.runtime.setup.busy)
        await world.finishCommand()
    }

    /// A command shortcut can hide the desktop key just before it. Without a slide the wait ends promptly.
    @Test(arguments: [0.0, 0.025, 0.15]) func aFreshKeyOnlyWaitsForTheFirstSignOfASwitch(_ lastKey: TimeInterval) async throws {
        let (world, file) = try await world()
        defer { world.close() }
        world.system.showsEmptyDesktops = true
        world.runtime.secondsSinceKeyDown = { lastKey }
        let applier = try #require(world.model.savedLayoutApplier)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        #expect(applier.waitingRequest == .apply && !applier.isBusy)
        // The final desktop check can wake at exactly 300 ms. Observe its result at that deadline.
        #expect(await world.system.waitFor(timeout: .milliseconds(300)) {
            applier.waitingRequest == nil && (applier.isBusy || applier.lastRun != nil)
        })
        await world.finishCommand()
        #expect(applier.lastRun?.result.placed == 2)
        #expect(begin(.save(nil), in: world) == nil)
        #expect(applier.waitingRequest == .setup && !world.runtime.setup.busy)
        #expect(await world.system.waitFor(timeout: .milliseconds(300)) {
            applier.waitingRequest == nil && (world.runtime.setup.busy || !world.saved.isEmpty)
        })
        await world.finishCommand()
        #expect(!world.saved.isEmpty)
    }

    /// The windows on screen do not tell an empty desktop from a slide to one. The choice waits for less than a second.
    @Test func aChoiceOnAnEmptyDesktopWaitsAMoment() async throws {
        let (world, file) = try await world()
        defer { world.close() }
        await world.go(to: 4)
        await world.settle()
        world.system.showsEmptyDesktops = true
        let applier = try #require(world.model.savedLayoutApplier)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        #expect(!applier.isBusy && applier.waitingRequest == .apply)
        for _ in 0..<9 { await world.system.advance(by: .milliseconds(100)) }
        #expect(applier.isBusy)
        await world.finishCommand()
        #expect(apps(world, on: 4) == ["Notes", "Preview"], "The layout brings its windows here")
    }

    /// macOS never names the next desktop. The command does not wait forever, says why it stops, and changes nothing.
    @Test func aSlideThatNeverEndsHoldsNothingForever() async throws {
        let (world, _) = try await world()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier), frames = world.frames
        world.visits = []
        world.leave(for: 2)
        #expect(begin(.save(nil), in: world) == nil)
        var looks = 0
        while applier.waitingRequest != nil, looks < 25 { await world.system.advance(by: .milliseconds(100)); looks += 1 }
        #expect(12..<25 ~= looks, "It ended after \(looks) looks")
        world.system.coming = [:]
        await world.finishCommand()
        #expect(world.runtime.setup.problem == SavedLayoutApplier.unconfirmedDesktop && !world.runtime.setup.busy)
        #expect(world.saved.isEmpty && world.visits.isEmpty && world.frames == frames && world.current == 1)
    }

    /// Escape during the wait drops the choice.
    @Test(arguments: ["Apply", "Undo", "Save", "Save Current Layout"]) func escapeDropsAChoiceOnTheWay(_ command: String) async throws {
        let (world, file) = try await world()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.finishCommand()
        await world.go(to: 2)
        await world.settle()
        let frames = world.frames, known = try layouts(world)
        applier.observesKeyboard = true
        applier.observeKeyDown = { _ in {} }
        var escape: (() -> Void)?
        world.runtime.observeEscape = { escape = $0; return { escape = nil } }
        world.leave(for: 1)
        switch command {
        case "Apply": #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        case "Undo": world.model.undoApply(on: nil)
        case "Save": #expect(begin(.save(nil), in: world) == nil)
        default: world.model.saveCurrentLayout(on: world.screen.id)
        }
        await world.system.advance(by: .milliseconds(100))
        let press = try #require(escape)
        press()
        await world.arrive()
        await world.finishCommand()
        #expect(world.frames == frames && world.current == 1 && applier.waitingRequest == nil)
        #expect(try layouts(world) == known && world.saved.isEmpty)
        let said = [world.model.statusMessage, applier.message, world.model.lastActionFeedback?.message].compactMap { $0 }.joined(separator: " ")
        #expect(said.localizedCaseInsensitiveContains("cancelled") && !said.contains("Couldn"), "\(said)")
    }

    /// The desktop shows, and BetterTile still reads its windows.
    @Test(arguments: ["Undo", "Save Current Layout"]) func aChoiceRightAfterTheArrivalWorks(_ command: String) async throws {
        let (world, file) = try await world()
        defer { world.close() }
        let before = world.frames, applier = try #require(world.model.savedLayoutApplier)
        #expect(world.model.applySavedLayoutAction(file, display: world.screen.id))
        await world.finishCommand()
        await world.go(to: 2)
        await world.settle()
        let known = try layouts(world)
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 1)
        world.model.beginActiveSpaceStabilization()
        #expect(world.model.isStabilizingSpace)
        if command == "Undo" { world.model.undoApply(on: nil) } else { world.model.saveCurrentLayout(on: world.screen.id) }
        await world.finishCommand()
        #expect(world.current == 1)
        if command == "Undo" { #expect(world.frames == before && !applier.hasUndo, "\(applier.message ?? "-")") }
        else { #expect(try layouts(world).filter { known[$0.key] == nil }.values.map { $0 } == [["Notes", "Preview"]]) }
    }

    /// Restore Setup changes many desktops. An Undo of only the last one would help nobody.
    @Test func restoreSetupOffersNoUndo() async throws {
        let (world, _) = try await world()
        defer { world.close() }
        #expect(await world.save() == nil)
        world.shuffle()
        #expect(await world.restore() == nil)
        await world.settle()
        #expect(world.model.savedLayoutApplier?.hasUndo == false)
        #expect(world.model.undoApplyProblem(on: nil) == "There is no Apply to undo.")
    }
}
