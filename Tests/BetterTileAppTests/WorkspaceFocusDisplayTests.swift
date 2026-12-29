// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication)
struct WorkspaceFocusDisplayTests {
    /// macOS moves the desktop to a new Space, or merges its windows into one that already shows.
    @Test(arguments: ["shortcut", "title bar"], [true, false])
    func saveAfterDisplayChange(_ way: String, merged: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 2)
        let notes = world.add("Notes", on: 2)
        let music = world.add("Music", on: 2)
        world.minimize(music)
        for app in ["Chat", "Maps", "Slides"] { world.add(app, on: 1) }
        await world.tour()
        await world.go(to: 2)
        await world.startFocusMode(mail, by: way)
        try #require(world.place(notes) == nil && world.model.focusModeDesktops.count == 1)
        await world.go(to: 1)
        await world.settle()

        let new = NativeSpaceID(rawValue: merged ? 1 : 12)
        let screen = world.screen.id
        let spaces = (merged ? [1, 3, 4] : [1, 12, 3, 4]).map { NativeSpaceID(rawValue: UInt64($0)) }
        world.system.desktopObservation?.desktopOrder[screen] = spaces
        world.system.desktopObservation?.knownSpacesByDisplay[screen] = Set(spaces)
        world.system.desktopObservation?.windowMembership[mail] = [new]
        world.system.minimizedMembership[notes] = [new]
        world.system.minimizedMembership[music] = [new]
        world.closedDesktops = [2]
        world.model.handleDisplayReconfiguration([.beginConfigurationFlag])
        world.model.handleDisplayReconfiguration([.setModeFlag])
        await world.settle(6)

        #expect(await world.save() == nil)
        #expect(world.place(notes) == new.rawValue)
        #expect(world.saved(with: "Notes") != nil)
        #expect(world.place(music) == nil)
        #expect(world.saved(with: "Music") == nil)
        #expect(world.model.focusModeDesktops.isEmpty)
    }

    @Test func quitReturnsOnlyWindowsThatFocusModeMinimized() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 2)
        let notes = world.add("Notes", on: 2)
        let music = world.add("Music", on: 2)
        world.minimize(music)
        await world.tour()
        await world.go(to: 2)
        await world.startFocusMode(mail)
        try #require(world.place(notes) == nil)
        await world.go(to: 1)

        let next = try DesktopWorld(mode: .bento, after: world)
        defer { next.close() }
        next.system.windows = world.system.windows
        next.system.desktopObservation = world.system.desktopObservation
        next.system.minimizedMembership = world.system.minimizedMembership
        await next.tour()
        #expect(await next.save() == nil)
        #expect(next.saved(with: "Notes") != nil)
        #expect(next.saved(with: "Music") == nil)
    }

    @Test func saveLeavesAPeerThatTheUserMinimizedAgainInTheDock() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 2)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        await world.go(to: 2)
        await world.startFocusMode(mail)
        try #require(world.place(notes) == nil)
        await world.go(to: 1)
        try world.system.setMinimized(false, for: notes)
        await world.settle()
        world.minimize(notes)
        await world.settle()

        #expect(await world.save() == nil)
        #expect(world.place(notes) == nil)
        #expect(world.saved(with: "Notes") == nil)
    }
}
