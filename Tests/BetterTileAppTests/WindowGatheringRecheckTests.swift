// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Between the choice of a window or an app and the step itself, BetterTile can wait. Everything can change then.
@MainActor @Suite(.appTestApplication) struct WindowGatheringRecheckTests {
    private static let notes = "com.example.Notes"

    /// A failed observation already waited for macOS. A missing desktop list affects all displays together.
    @Test(arguments: [false, true], [false, true])
    func returningAfterMissingDesktopInformation(twoDisplays: Bool, recovers: Bool) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: twoDisplays)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        let tour = WorkspaceTour(runtime: world.runtime, actions: world.actions, command: "Apply", since: 0, usesSetup: false)
        try await tour.ready()
        try #require(tour.starts.count == (twoDisplays ? 2 : 1))
        let target = SavedLayoutDesktop(displayID: world.screen.id, spaceID: .init(rawValue: 2))
        try #require(try await tour.arrive(at: target))
        world.visits = []
        world.hideDesktops(pauses: recovers ? 8 : .max)
        try #require(try await tour.observe() == nil)
        let before = world.model.clock.now
        await tour.comeBack(to: tour.starts)
        if recovers {
            #expect(tour.here(on: world.screen.id)?.spaceID.rawValue == 1)
            #expect(world.visits == [1])
        } else {
            let elapsed = world.model.clock.now - before
            #expect(elapsed < .seconds(2), "Return took \(elapsed) after observation had already failed")
            #expect(world.visits.isEmpty && world.carried.isEmpty)
        }
    }

    /// The trip from desktop 3 to 1 stopped on 2. Coming back to 1 must still respect the current app rule and window identity.
    @Test(arguments: ["unchanged", "excluded", "replaced", "hidden", "during return"])
    func aStoppedTripChecksTheWindowAgain(_ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 3)
        try #require(await world.go(to: 3))
        await world.settle()
        let tour = WorkspaceTour(runtime: world.runtime, actions: world.actions, command: "Apply", since: 0, usesSetup: false)
        let origin = try #require(tour.here(on: world.screen.id))
        let start = SavedLayoutDesktop(displayID: world.screen.id, spaceID: .init(rawValue: 1))
        tour.takes(notes, of: "Notes", bundleID: Self.notes, from: origin, to: start)
        world.system.desktopObservation?.windowMembership[notes] = [.init(rawValue: 2)]
        world.runtime.noteStep(on: world.screen.id, from: origin.spaceID, to: .init(rawValue: 2))
        try #require(await world.go(to: 2))
        await world.settle()
        switch change {
        case "excluded": world.model.configuration.applicationRules.set(.ignoreEverywhere, for: Self.notes)
        case "replaced":
            world.system.pickerBindingRevision += 1
            world.system.pickerReboundAt[notes] = world.system.pickerBindingRevision
        case "hidden": world.edit(notes) { $0.isHidden = true }
        case "during return":
            world.onCarry = { [unowned world] in
                world.model.configuration.applicationRules.set(.ignoreEverywhere, for: Self.notes)
            }
        default: break
        }
        await tour.comeBack(to: [start], first: true)
        #expect(world.current == 1)
        #expect(world.carried == (change == "unchanged" ? [notes] : []))
        let final = NativeSpaceID(rawValue: change == "unchanged" ? 1 : 2)
        #expect(world.system.desktopObservation?.windowMembership[notes] == [final])
    }

    /// Desktop 1 needs Mail and Notes. Notes is on another desktop.
    private func world(notesOn space: UInt64, inDock: Bool = false) async throws -> (DesktopWorld, WindowID) {
        let world = try DesktopWorld(mode: .manual, twoDisplays: space > 4)
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        if space > 4 {
            world.edit(notes) { $0.displayID = world.display(of: space).id; $0.frame.origin.x += world.screen.frame.size.width }
        }
        await world.move(notes, to: space)
        if inDock { await world.go(to: space); world.minimize(notes); await world.tour() }
        return (world, notes)
    }

    /// The user clicks just before Notes leaves its desktop, and makes this change while BetterTile waits.
    private func change(_ world: DesktopWorld, _ body: @escaping () -> Void) {
        // The first two looks for input belong to the visit of its desktop.
        var looks = 0, isWaiting = false
        world.onLook = { [unowned world] in
            guard world.runtime.setup.progress?.contains("Bringing Notes") == true, !isWaiting else { return }
            looks += 1
            if looks == 3 { (isWaiting, world.clicks) = (true, 1) }
        }
        world.onPause = { [unowned world] in
            guard isWaiting else { return }
            world.onPause = nil
            body()
        }
    }

    /// After login, neither Notes window has a known home. The one leaving the Dock gets focus.
    @Test(arguments: [LayoutMode.manual, .bento, .tabbed], [false, true])
    func aWindowOutOfTheDockKeepsItsDestination(_ mode: LayoutMode, originalCloses: Bool) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.onPause = nil; world.close() }
        let first = world.add("Notes", on: 1), second = world.add("Notes", on: 2)
        world.add("Mail", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(first)
        world.remove(second)
        let open = world.add("Notes", on: 1, process: 910)
        let docked = world.add("Notes", on: 1, process: 910)
        world.send(.created, open)
        world.send(.created, docked)
        await world.settle()
        world.minimize(docked)
        await world.tour()
        var restored = false
        world.onPause = { [unowned world] in
            guard !restored, world.place(docked) == 1 else { return }
            restored = true
            world.system.bringToFront(docked)
            world.system.focusedID = docked
            world.send(.focused, docked)
            if originalCloses { world.remove(open) }
        }
        try #require(await world.restore() == nil)
        #expect(restored)
        #expect(world.place(docked) == (originalCloses ? 1 : 2))
        #expect(world.place(open) == (originalCloses ? nil : 1))
        #expect(world.carried == (originalCloses ? [] : [docked]))
        #expect(world.newWindows == (originalCloses ? [Self.notes] : []))
    }

    /// Desktop 1 offered its spare Notes window. The original closes before the spare leaves.
    @Test(arguments: [false, true])
    func aWindowThatItsOwnDesktopNowNeedsStays(_ originalCloses: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        let original = world.add("Notes", on: 1)
        let away = world.add("Notes", on: 2)
        world.add("Mail", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved
        world.remove(away)
        let spare = world.add("Notes", on: 1)
        world.send(.created, spare)
        await world.settle()
        var paused = false
        change(world) { [unowned world] in
            paused = true
            if originalCloses { world.remove(original) }
        }
        try #require(await world.restore() == nil)
        #expect(paused && world.saved == saved)
        #expect(world.place(spare) == (originalCloses ? 1 : 2))
        #expect(world.carried == (originalCloses ? [] : [spare]))
        #expect(world.newWindows == (originalCloses ? [Self.notes] : []))
        let places = world.system.windows.filter { $0.bundleIdentifier == Self.notes }.compactMap { world.place($0.id) }
        #expect(places.sorted() == [1, 2])
    }

    /// - Returns: What the command says about the windows that it left.
    private func run(_ command: String, in world: DesktopWorld) async throws -> String {
        if command == "Restore" { return await world.restore() ?? world.runtime.setup.outcome ?? "" }
        return try await world.apply(DesktopWorld.halves("Mail", "Notes")).result.issues.map(\.message).joined(separator: " ")
    }

    @Test(arguments: ["Restore", "Apply"], [(UInt64(2), true), (2, false), (6, false)])
    func anAppThatIsTurnedOffKeepsItsWindow(_ command: String, _ place: (space: UInt64, inDock: Bool)) async throws {
        let (world, notes) = try await world(notesOn: place.space, inDock: place.inDock)
        defer { world.close() }
        var isOff = false
        change(world) { [unowned world] in
            isOff = true
            world.model.configuration.applicationRules.set(.ignoreEverywhere, for: Self.notes)
        }
        let message = try await run(command, in: world)
        #expect(isOff)
        #expect(message.contains("Notes is off in Per-App Rules."), "\(message)")
        #expect(world.system.desktopObservation?.windowMembership[notes] == [.init(rawValue: place.space)])
        #expect(world.carried.isEmpty && world.newWindows.isEmpty && world.launcher.launches.isEmpty)
        #expect(world.current == 1)
    }

    /// The rule can change after macOS took hold of the window.
    @Test(arguments: ["Restore", "Apply"])
    func turningAnAppOffEndsItsTrip(_ command: String) async throws {
        let (world, notes) = try await world(notesOn: 2)
        defer { world.close() }
        world.onCarry = { [unowned world] in
            world.model.configuration.applicationRules.set(.ignoreEverywhere, for: Self.notes)
        }
        let message = try await run(command, in: world)
        #expect(message.contains("Notes is off in Per-App Rules."), "\(message)")
        #expect(world.place(notes) == 2 && world.carryTries.count == 1 && world.newWindows.isEmpty)
        #expect(world.current == 1)
    }

    /// Notes opens a window on desktop 1 by itself. macOS can list it before it names its desktop.
    @Test(arguments: [(UInt64(2), true), (6, true), (6, false)])
    func aWindowThatIsNoLongerNeededStays(_ space: UInt64, hasDesktop: Bool) async throws {
        let (world, notes) = try await world(notesOn: space)
        defer { world.close() }
        var late: WindowID?
        change(world) { [unowned world] in
            let id = world.add("Notes", on: 1)
            if !hasDesktop { world.unplace(id) }
            world.send(.created, id)
            late = id
        }
        let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        #expect(late != nil && run.result.placed == 2)
        #expect(world.place(notes) == space && world.carryTries.isEmpty, "\(world.visits)")
        #expect(world.system.windows.count == 3 && world.newWindows.isEmpty)
    }

    /// Another window can take over the ID while BetterTile waits. It has to be chosen first.
    @Test func aReplacedWindowIsChosenAgainBeforeItsTrip() async throws {
        let (world, notes) = try await world(notesOn: 2)
        defer { world.close() }
        var visits: Int?
        change(world) { [unowned world] in
            world.system.pickerBindingRevision += 1
            world.system.pickerReboundAt[notes] = world.system.pickerBindingRevision
            visits = world.visits.count
        }
        world.onCarry = { [unowned world] in
            #expect(world.visits.count > visits ?? .max, "BetterTile did not look at desktop 1 again.")
        }
        #expect(await world.restore() == nil)
        #expect(world.place(notes) == 1 && visits != nil)
    }

    /// The window that is already open can enter full screen while BetterTile checks the app's menu.
    @Test(arguments: [false, true])
    func fullScreenStopsTheWaitEvenWithTheSameWindowID(_ bringsAnother: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let first = world.add("Notes", on: 1)
        let changing = bringsAnother ? world.add("Notes", on: 2) : first
        await world.tour()
        var when: BetterTileClock.Instant?
        world.launcher.duringMenu = { [unowned world] in
            when = world.model.clock.now
            world.edit(changing) { $0.isFullScreen = true }
            world.send(.resized, changing)
        }
        let layout = bringsAnother ? DesktopWorld.columns("Notes", "Notes", "Notes") : DesktopWorld.halves("Notes", "Notes")
        let run = try await world.apply(layout)
        let elapsed = world.model.clock.now - (try #require(when))
        #expect(elapsed < .seconds(2), "\(elapsed)")
        #expect(world.newWindows.isEmpty)
        #expect(run.result.issues.contains { $0.message.contains("Notes stays in full screen") }, "\(run.result.issues)")
    }

    /// Notes opens a window on the other display during menu discovery. It cannot come from there.
    @Test(arguments: ["covered", "unknown", "full screen"])
    func aLateWindowThatCannotComeStillPreventsAnother(_ kind: String) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.add("Notes", on: 1)
        await world.tour()
        if kind == "covered" {
            let film = NativeSpaceID(rawValue: 9), other = world.display(of: 5).id
            world.system.desktopObservation?.knownSpacesByDisplay[other]?.insert(film)
            world.system.desktopObservation?.desktopOrder[other]?.append(film)
            world.system.desktopObservation?.fullscreenSpaceIDs = [film]
            world.system.desktopObservation?.currentSpaceByDisplay[other] = film
            await world.settle()
        }
        world.launcher.duringMenu = { [unowned world] in
            let id = world.add("Notes", on: 5)
            if kind == "unknown" { world.unplace(id) }
            if kind == "full screen" { world.edit(id) { $0.isFullScreen = true } }
            world.send(.created, id)
        }
        let run = try await world.apply(DesktopWorld.halves("Notes", "Notes"))
        #expect(world.newWindows.isEmpty && world.system.windows.count == 2)
        #expect(run.result.placed == 1 && run.result.issues.count == 1, "\(run.result.issues)")
    }
}
