// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp

/// macOS stops telling about desktops just after an app got the request to open.
@MainActor @Suite(.appTestApplication) struct WindowGatheringUnreadableTests {
    private static let notes = "com.example.Notes"

    /// One command that has to open Notes beside Mail. Music is on another desktop and in neither.
    private func command(_ command: String) async throws
        -> (world: DesktopWorld, mail: WindowID, music: WindowID, start: () async throws -> String) {
        let world = try DesktopWorld(mode: .manual)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let mail = world.add("Mail", on: 1)
        let notes = command == "restore" ? world.add("Notes", on: 1) : nil
        await world.tour()
        if let notes {
            #expect(await world.save() == nil)
            world.remove(notes)
            await world.settle()
        }
        let music = world.add("Music", on: 2)
        world.launcher.quit = [Self.notes]
        return (world, mail, music, { [unowned world] in
            if command == "restore" { return await world.restore() ?? "" }
            let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
            return run.presentation.message + " " + run.presentation.pillDetail
        })
    }

    /// A visit fails while desktop information is unavailable. No app needs opening.
    @Test(arguments: [false, true])
    func losingTheDesktopListBetweenVisits(_ recovers: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onVisit = nil; world.close() }
        for (index, app) in ["Mail", "Notes", "Pages", "Numbers"].enumerated() { world.add(app, on: UInt64(index + 1)) }
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved, frames = world.frames
        var lost: BetterTileClock.Instant?
        world.onVisit = { [unowned world] _ in
            guard lost == nil else { return }
            lost = world.model.clock.now
            world.hideDesktops(pauses: recovers ? 4 : .max)
        }
        let problem = await world.restore()
        let elapsed = world.model.clock.now - (try #require(lost))
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty && world.saved == saved)
        if recovers {
            #expect(problem == nil && world.current == 1, "\(problem ?? "")")
        } else {
            #expect(problem?.contains("couldn’t read your desktops") == true, "\(problem ?? "")")
            #expect(elapsed < .seconds(10), "Waited \(elapsed)")
            #expect(world.frames == frames && world.carryTries.isEmpty)
        }
    }

    @Test(arguments: ["restore", "apply"])
    func anOpeningThatGoesUnreadableStopsSoonAndSaysWhy(_ name: String) async throws {
        let (world, mail, music, start) = try await command(name)
        defer { world.close() }
        var launched: BetterTileClock.Instant?, lost: NativeDesktopObservation?, opened: (WindowID, BTRect?)?
        // The window opens and the process stays, but no desktop information comes any more.
        world.launcher.opens = { [unowned world] _ in
            launched = world.model.clock.now
            world.open("Notes")
            opened = world.system.windows.last.map { ($0.id, $0.frame) }
            lost = world.system.desktopObservation
            world.system.desktopObservation = nil
        }
        let places = [world.frame(mail), world.frame(music)], saved = world.saved
        let message = try await start()
        let waited = world.model.clock.now - (try #require(launched))
        #expect(message.contains("couldn’t read your desktops while it waited for Notes"), "\(message)")
        #expect(!message.contains("open a window"), "\(message)")
        // The wait for the window, and then the look for the way back.
        #expect(waited < .seconds(12), "waited \(waited)")
        #expect(world.launcher.launches == [Self.notes] && world.newWindows.isEmpty && world.carryTries.isEmpty)
        #expect([world.frame(mail), world.frame(music)] == places && world.saved == saved)
        let window = try #require(opened)
        world.system.desktopObservation = lost
        #expect(world.frame(window.0) == window.1 && world.place(music) == 2 && world.current == 1)
    }

    /// Notes finishes its start without a window, and the desktops go away while BetterTile looks for New Window.
    @Test(arguments: ["restore", "apply"])
    func aNewWindowRequestThatGoesUnreadableIsNotSent(_ name: String) async throws {
        let (world, mail, _, start) = try await command(name)
        defer { world.close() }
        let choice = try #require(world.model.savedLayoutApplier?.application(Self.notes))
        world.launcher.quit = []
        world.launcher.undated = StubRunningApplication(processIdentifier: 900, launchDate: nil,
                                                        bundleIdentifier: Self.notes, url: choice.url)
        world.launcher.starting = [Self.notes]
        world.onPause = { [unowned world] in
            if world.runtime.setup.progress?.contains("Notes") == true { world.launcher.starting = [] }
        }
        var reached = false
        world.launcher.duringMenu = { [unowned world] in
            reached = true
            world.system.desktopObservation = nil
        }
        let place = world.frame(mail)
        let message = try await start()
        #expect(reached && message.contains("couldn’t read your desktops while it waited for Notes"), "\(message)")
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty && world.frame(mail) == place)
    }

    /// The app already has its window. Losing the list as the window leaves the Dock must not start another wait.
    @Test(arguments: ["restore", "apply"], [false, true])
    func aWindowLeavingTheDockWaitsOnlyWhileDesktopsCanReturn(_ name: String, recovers: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 1)
        await world.tour()
        if name == "restore" { try #require(await world.save() == nil) }
        world.minimize(notes)
        await world.settle()
        var since: BetterTileClock.Instant?
        world.onPause = { [unowned world] in
            guard since == nil, world.system.windows.first(where: { $0.id == notes })?.isMinimized == false else { return }
            since = world.model.clock.now
            world.hideDesktops(pauses: recovers ? 8 : .max)
        }
        let message: String
        if name == "restore" { message = await world.restore() ?? "" }
        else { message = try await world.apply(DesktopWorld.halves("Mail", "Notes")).presentation.pillDetail }
        let elapsed = world.model.clock.now - (try #require(since))
        #expect(world.newWindows.isEmpty && world.launcher.launches.isEmpty)
        if recovers {
            #expect(name == "restore" ? message.isEmpty : message.contains("2 arranged"), "\(message)")
        } else {
            #expect(message.contains("couldn’t read your desktops") && message.contains("Notes"), "\(message)")
            #expect(elapsed < .seconds(12), "Dock wait took \(elapsed)")
        }
    }

    /// A few missed reads are not the end, inside one look (6 pauses) or across two.
    @Test(arguments: ["restore", "apply"], [3, 8])
    func anOpeningGoesOnWhenTheDesktopsReadAgain(_ name: String, _ pauses: Int) async throws {
        let (world, _, _, start) = try await command(name)
        defer { world.close() }
        var launched: BetterTileClock.Instant?
        world.launcher.opens = { [unowned world] _ in
            launched = world.model.clock.now
            world.open("Notes")
            world.hideDesktops(pauses: pauses)
        }
        let message = try await start()
        // The fake counts each wait as a pause, also the shorter one between two reads.
        #expect(world.model.clock.now - (try #require(launched)) >= .milliseconds(350 * (pauses - 1)))
        let notes = try #require(world.system.windows.first { $0.bundleIdentifier == Self.notes }, "\(message)")
        #expect(world.place(notes.id) == 1 && world.launcher.launches == [Self.notes] && world.newWindows.isEmpty, "\(message)")
        #expect(!message.contains("couldn’t"), "\(message)")
    }

    @Test(arguments: ["restore", "apply"])
    func cancellingAnUnreadableOpeningEndsIt(_ name: String) async throws {
        let (world, mail, _, start) = try await command(name)
        defer { world.close() }
        var cancelled: BetterTileClock.Instant?, blind: Int?
        world.launcher.opens = { [unowned world] _ in world.system.desktopObservation = nil; blind = 0 }
        world.onPause = { [unowned world] in
            guard let count = blind else { return }
            blind = count + 1
            guard count == 3 else { return }
            cancelled = world.model.clock.now
            if name == "restore" { world.runtime.cancelSetup() } else { world.model.savedLayoutApplier?.cancel() }
        }
        let place = world.frame(mail)
        let message = try await start()
        let waited = world.model.clock.now - (try #require(cancelled))
        // Only the look for the way back is left.
        #expect(waited < .seconds(2), "waited \(waited), \(message)")
        #expect(world.launcher.launches == [Self.notes] && world.newWindows.isEmpty && world.frame(mail) == place)
    }
}
