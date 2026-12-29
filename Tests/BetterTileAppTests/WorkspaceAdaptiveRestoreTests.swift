// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct WorkspaceAdaptiveRestoreTests {
    /// Each app came back on the wrong desktop after login. A window in
    /// transit should not cause an extra split before its own placement.
    @Test(arguments: [false, true]) func singleWindowsTradeDesktopsAfterLogin(neighborArrives: Bool) async throws {
        let first = try DesktopWorld(mode: .bento)
        let apps = ["Mail", "Notes", "Browser", "Calendar"]
        let spaces: [UInt64] = [1, 2, 3, 4]
        let original = zip(apps, spaces).map { first.add($0, on: $1) }
        await first.tour()
        try #require(await first.save() == nil)
        let saved = first.saved, frames = first.frames

        let world = try DesktopWorld(mode: .bento, after: first)
        defer { world.onVisit = nil; world.close() }
        let windows = zip(apps, spaces.reversed()).map { world.add($0, on: $1) }
        await world.tour()
        var neighbor: WindowID?
        world.onVisit = { [unowned world] space in
            guard neighborArrives, space == 2, neighbor == nil else { return }
            let tools = world.add("Tools", on: space)
            neighbor = tools
            world.send(.created, tools)
        }
        world.system.frameWriteCounts = [:]
        try #require(await world.restore() == nil)
        await world.finishCommand()
        #expect(world.current == 1 && world.saved == saved)
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.system.windows.count == (neighborArrives ? 5 : 4))
        #expect(world.model.restoringDesktops.isEmpty)
        if !neighborArrives {
            for id in windows { #expect(world.system.frameWriteCounts[id, default: 0] <= 1) }
        }
        await world.tour()
        for (i, id) in windows.enumerated() {
            #expect(world.place(id) == spaces[i])
            let frame = try #require(world.frame(id))
            if neighborArrives, spaces[i] == 2 {
                let other = try #require(neighbor)
                #expect(world.place(other) == 2)
                let beside = try #require(world.frame(other))
                #expect(frame.insetBy(dx: 1, dy: 1).intersection(beside.insetBy(dx: 1, dy: 1)) == nil)
            } else {
                let expected = try #require(frames[original[i]])
                #expect(frame.approximatelyEquals(expected, tolerance: 2))
            }
        }
    }

    /// At login the browser recreated its windows while the other desktops
    /// were out of sight. Restore already has their complete layout.
    @Test(arguments: [false, true]) func restoreDoesNotArrangeAnAdaptiveDesktopTwice(_ together: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1)
        let others: [UInt64] = [2, 3, 4]
        var browsers: [WindowID] = []
        for space in others {
            world.add("Edit\(space)", on: space)
            browsers.append(world.add("Browser", on: space, process: 820))
        }
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved, frames = world.frames
        for (space, old) in zip(others, browsers) {
            world.remove(old)
            world.add("Browser", on: together ? 2 : space, process: 910)
        }
        await world.settle()
        let start = world.model.clock.now
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        let elapsed = world.model.clock.now - start
        await world.settle()
        #expect(world.current == 1 && world.saved == saved)
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.carried.count == (together ? 2 : 0))
        let windows = world.system.windows.filter { $0.bundleIdentifier == "com.example.Browser" }
        #expect(windows.count == 3)
        for (place, old) in zip(others, browsers) {
            let window = try #require(windows.first { world.place($0.id) == place })
            let frame = try #require(frames[old])
            #expect(window.frame.approximatelyEquals(frame, tolerance: 2))
            #expect(world.session(place)?.bentoState.root?.contains(windowID: window.id) == true)
            #expect(world.session(place)?.bentoState.root?.contains(windowID: old) == false)
            // A carried window can have been arranged once on the source desktop.
            #expect(world.system.frameWriteCounts[window.id, default: 0] <= (together ? 2 : 1))
        }
        // Virtual time includes the desktop switches. An extra automatic
        // layout pass on every visit used to take about 6 and 11 seconds.
        #expect(elapsed < .seconds(together ? 8 : 4))
    }

    /// A browser can supply its windows one at a time. The first desktop
    /// should be ready to leave while the second window is still on its way.
    @Test func restoreContinuesAsEachBrowserWindowArrives() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1)
        let desktops: [UInt64] = [2, 3, 4]
        let browsers = desktops.map { space in
            world.add("Edit\(space)", on: space)
            return world.add("Browser", on: space, process: 820)
        }
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved, frames = world.frames
        for id in browsers { world.remove(id) }
        await world.settle()
        let browser = "com.example.Browser"
        world.launcher.quit = [browser]
        var started: BetterTileClock.Instant?
        world.launcher.opens = { [unowned world] _ in started = world.model.clock.now }
        var arrived: [WindowID] = []
        world.onPause = { [unowned world] in
            guard let started, arrived.count < desktops.count,
                  world.model.clock.now - started >= .milliseconds(300 + 1_750 * arrived.count) else { return }
            let id = world.add("Browser", on: desktops[arrived.count], process: 910)
            arrived.append(id)
            world.send(.created, id)
        }
        var countWhenLeaving: Int?
        world.onVisit = { space in
            if space == 3, countWhenLeaving == nil { countWhenLeaving = arrived.count }
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(countWhenLeaving == 1)
        #expect(world.launcher.launches == [browser] && world.newWindows.isEmpty)
        #expect(arrived.count == desktops.count)
        for (old, id) in zip(browsers, arrived) {
            let frame = try #require(frames[old])
            #expect(world.frame(id)?.approximatelyEquals(frame, tolerance: 2) == true)
        }
        #expect(world.current == 1 && world.saved == saved && world.carried.isEmpty)
    }

    /// The user cancels or starts working. Restore must release the
    /// desktop promptly, even while it waits for the user to finish.
    @Test(arguments: [false, true]) func adaptiveResumesWhenTheUserTakesOver(cancel: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Home", on: 1)
        let mail = world.add("Mail", on: 2), first = world.add("Browser", on: 2)
        world.add("Music", on: 3)
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved
        world.remove(first)
        let next = world.add("Browser", on: 2)
        await world.settle()
        var resumedWhileWaiting = false
        world.onVisit = { [unowned world] destination in
            guard cancel ? world.current == 2 : destination == 2 else { return }
            world.onVisit = nil
            if cancel { world.runtime.cancelSetup() }
            else { world.clicks = 1 }
        }
        world.onPause = { [unowned world] in
            if world.runtime.setup.progress?.hasPrefix("Waiting while") == true {
                resumedWhileWaiting = world.model.restoringDesktops.isEmpty
            }
        }
        let problem = await world.restore()
        if cancel {
            #expect(problem?.hasPrefix("Restore cancelled.") == true)
            #expect(world.current == 1)
        } else {
            #expect(problem == nil && resumedWhileWaiting)
        }
        #expect(world.model.restoringDesktops.isEmpty && world.saved == saved)
        world.remove(next)
        let notes = world.add("Notes", on: 2)
        if world.current == 2 { try #require(await world.go(to: 1)) }
        try #require(await world.go(to: 2))
        await world.settle(4)
        #expect(Set(world.session(2)?.bentoState.root?.windowIDs ?? []) == [mail, notes])
        #expect(world.saved == saved)
    }
}
