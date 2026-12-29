// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// The user applies a layout on the first display. The second one has the desktops 5 and 6.
@MainActor @Suite(.appTestApplication) struct SavedLayoutTwoDisplaysTests {
    private let other = DisplayID(rawValue: "other")
    nonisolated private static let modes = [LayoutMode.bento, .manual, .tabbed]

    @Test(arguments: modes) func theOtherDisplayShowsItsDesktopAgain(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode, twoDisplays: true)
        defer { world.close() }
        world.add("Notes", on: 1)
        world.add("Music", on: 5)
        let mail = world.add("Mail", on: 6)
        await world.tour()
        let run = try await world.apply(DesktopWorld.columns("Notes", "Mail"))
        #expect(world.place(mail) == 1, "\(run.presentation.message)")
        #expect(world.shown(on: other) == 5 && world.current == 1, "\(world.visits)")
    }

    /// While Notes is on its way, Mail could lose its pane or leave the desktop that shows. So it comes too.
    @Test(arguments: modes) func aWindowThatShowsOnTheOtherDisplayComesToo(_ mode: LayoutMode) async throws {
        for hidden in [2, 6] as [UInt64] {
            let world = try DesktopWorld(mode: mode, twoDisplays: true)
            defer { world.close() }
            let mail = world.add("Mail", on: 5), notes = world.add("Notes", on: hidden)
            world.add("Slides", on: 1)
            await world.tour()
            let run = try await world.apply(DesktopWorld.columns("Notes", "Mail"))
            #expect(world.place(mail) == 1 && world.place(notes) == 1, "Notes on \(hidden): \(run.presentation.message)")
            #expect(world.shown(on: other) == 5 && world.current == 1, "\(world.visits)")
        }
    }

    @Test func aFullScreenAppOnTheOtherDisplayStays() async throws {
        for place in [5, 6] as [UInt64] {
            let world = try DesktopWorld(mode: .bento, twoDisplays: true)
            defer { world.close() }
            world.add("Notes", on: 1)
            let mail = world.add("Mail", on: place), film = world.add("Film", on: 5)
            await world.tour()
            let space = NativeSpaceID(rawValue: 7), frame = world.display(of: 5).frame
            world.system.desktopObservation?.desktopOrder[other]?.insert(space, at: 1)
            world.system.desktopObservation?.knownSpacesByDisplay[other]?.insert(space)
            world.system.desktopObservation?.fullscreenSpaceIDs.insert(space)
            world.system.desktopObservation?.windowMembership[film] = [space]
            world.edit(film) { $0.isFullScreen = true; $0.frame = frame }
            await world.go(to: 7)
            await world.settle()
            world.fullScreenTries = 0
            let run = try await world.apply(DesktopWorld.columns("Notes", "Mail"))
            #expect(world.shown(on: other) == 7 && world.fullScreenTries == 0 && world.place(mail) == place, "\(world.visits)")
            #expect(run.presentation.pillDetail.contains("Mail stays on another display, because a full-screen app is in front there."), "\(run.presentation.pillDetail)")
            #expect(world.newWindows.isEmpty && world.launcher.launches.isEmpty)
        }
    }

    /// An app can open its window on the other display. Its pane there does not stay empty.
    @Test func theOtherDisplayFillsTheEmptyPane() async throws {
        let world = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { world.close() }
        world.add("Notes", on: 1)
        let mail = world.add("Mail", on: 5)
        await world.tour()
        world.launcher.quit = ["com.example.Paint"]
        world.launcher.opens = { [unowned world] _ in world.send(.created, world.add("Paint", on: 5)) }
        _ = try await world.apply(DesktopWorld.columns("Notes", "Paint"))
        await world.settle()
        let paint = try #require(world.system.windows.last { $0.bundleIdentifier == "com.example.Paint" })
        #expect(world.place(paint.id) == 1)
        #expect(world.frame(mail)!.size.width > world.display(of: 5).visibleFrame.size.width * 0.9, "\(world.frame(mail)!)")
    }

    /// The window is there for a moment only. It must not turn the panes, or end Focus mode.
    @Test(arguments: [false, true]) func aWindowOnItsWayChangesNothingOnTheOtherDisplay(_ isFocused: Bool) async throws {
        let world = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { world.close() }
        world.add("Notes", on: 1)
        let mail = world.add("Mail", on: 5), slides = world.add("Slides", on: 5)
        await world.tour()
        await world.go(to: 5)
        await world.settle()
        if isFocused {
            world.system.focusedID = mail
            world.model.perform(.maximize)
            await world.settle(2)
            try #require(world.model.isInFocusMode(other))
        }
        let before = [mail, slides].map { world.frame($0) }
        try #require(isFocused || before[0]?.minY == before[1]?.minY)
        world.launcher.quit = ["com.example.Paint"]
        world.launcher.opens = { [unowned world] _ in
            let paint = world.add("Paint", on: 5, .init(x: world.display(of: 5).frame.minX + 200, y: 150, width: 500, height: 400))
            world.system.focusedID = paint
            world.send(.created, paint)
        }
        let run = try await world.apply(DesktopWorld.columns("Notes", "Paint"))
        await world.settle(2)
        let paint = try #require(world.system.windows.last { $0.bundleIdentifier == "com.example.Paint" })
        #expect(world.place(paint.id) == 1, "\(run.presentation.message)")
        #expect([mail, slides].map { world.frame($0) } == before)
        #expect(world.model.isInFocusMode(other) == isFocused)
    }

    @Test func aNewWindowThatDoesNotComeGetsAPaneWhereItIs() async throws {
        let world = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Mail", on: 5)
        await world.tour()
        world.launcher.quit = ["com.example.Paint"]
        world.launcher.opens = { [unowned world] _ in
            let paint = world.add("Paint", on: 5)
            world.system.ignoredFrameWriteWindowIDs = [paint]
            world.send(.created, paint)
        }
        let run = try await world.apply(DesktopWorld.columns("Notes", "Paint"))
        await world.settle(2)
        let paint = try #require(world.system.windows.last { $0.bundleIdentifier == "com.example.Paint" })
        #expect(world.place(paint.id) == 5 && run.presentation.pillDetail.contains("BetterTile couldn’t move a window of Paint"), "\(run.presentation.pillDetail)")
        #expect(world.model.arrivingWindow == nil)
        #expect(world.session(5)?.windowIDs.contains(paint.id) == true)
    }

    @Test(arguments: [false, true]) func undoNamesTheWindowsThatStay(_ isClosed: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1)
        if isClosed { world.launcher.quit = ["com.example.Mail"] } else { world.add("Mail", on: 2) }
        await world.tour()
        _ = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        let applier = try #require(world.model.savedLayoutApplier)
        try #require(applier.canUndo)
        applier.startUndo()
        await world.settle(5)
        #expect(applier.message == "Mail stays on this desktop.", "\(applier.message ?? "-")")
    }
}
