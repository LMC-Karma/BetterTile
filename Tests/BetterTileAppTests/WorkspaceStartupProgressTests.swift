// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct WorkspaceStartupProgressTests {
    /// The app opened a panel on launch. Its New Window command can do the same.
    @Test(arguments: ["Restore", "Apply"], ["panels", "becomes usable", "late", "no reply"])
    func aSecondPanelIsAReply(_ command: String, _ result: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        let mail = "com.example.Mail"
        let closed = world.add("Mail", on: 1)
        world.add("Music", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(closed)
        await world.settle()
        world.launcher.quit = [mail]
        var asked: BetterTileClock.Instant?, second: WindowID?
        world.launcher.opens = { [unowned world] app in
            if !world.newWindows.isEmpty {
                asked = world.model.clock.now
                if result == "late" || result == "no reply" { return }
            }
            let panel = world.add("Mail", on: 1, process: 900)
            world.edit(panel) { $0.isFloating = true }
            world.send(.created, panel)
            if asked != nil { second = panel }
        }
        var delivered = false
        world.onPause = { [unowned world] in
            guard let asked, !delivered else { return }
            let elapsed = world.model.clock.now - asked
            if let second, result == "becomes usable", elapsed >= .seconds(2) {
                delivered = true
                world.edit(second) { $0.isFloating = false }
                world.send(.resized, second)
            }
            if result == "late", elapsed >= .seconds(6) {
                delivered = true
                world.send(.created, world.add("Mail", on: 1, process: 900))
            }
        }
        let message: String
        if command == "Restore" {
            try #require(await world.restore() == nil)
            message = try #require(world.model.statusMessage)
        } else {
            let run = try await world.apply(DesktopWorld.halves("Mail", "Music"))
            message = run.presentation.pillDetail
            #expect(run.result.placed == (delivered ? 2 : 1))
        }
        let elapsed = world.model.clock.now - (try #require(asked))
        if result == "panels" { #expect(elapsed < .seconds(5), "\(elapsed)") }
        if result == "no reply" { #expect(elapsed >= .seconds(7), "\(elapsed)") }
        #expect(delivered == (result == "becomes usable" || result == "late"))
        #expect(message.contains("no window that fits") != delivered, "\(message)")
        #expect(world.launcher.launches == [mail] && world.newWindows == [mail])
    }

    /// Mail finishes while Notes opens. Only an unfilled place still needs another try.
    @Test(arguments: [false, true])
    func aLateWindowCanFillItsSavedPlace(_ needsTwo: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        let display = world.screen.id, desktop = NativeSpaceID(rawValue: 1)
        world.system.desktopObservation?.desktopOrder[display] = [desktop]
        world.system.desktopObservation?.knownSpacesByDisplay[display] = [desktop]
        world.system.showsEmptyDesktops = true
        var closed = [world.add("Mail", on: 1), world.add("Notes", on: 1)]
        if needsTwo { closed.append(world.add("Mail", on: 1)) }
        world.add("Music", on: 1)
        try #require(await world.go(to: 1))
        await world.settle()
        try #require(await world.save() == nil)
        let saved = world.saved
        for id in closed { world.remove(id) }
        await world.settle()
        let mail = "com.example.Mail", notes = "com.example.Notes"
        world.launcher.quit = [mail, notes]
        // macOS first reports the unfinished start on the next observation.
        var waitingSince: BetterTileClock.Instant?
        world.onPause = { [unowned world] in
            guard waitingSince != nil else { return }
            world.launcher.starting.insert(mail)
            world.onPause = nil
        }
        world.launcher.opens = { [unowned world] app in
            if app == mail { waitingSince = world.model.clock.now; return }
            if let waitingSince { #expect(world.model.clock.now - waitingSince >= .seconds(8)) }
            world.launcher.starting.remove(mail)
            world.open("Mail")
            world.open("Notes")
        }
        try #require(await world.restore() == nil)
        let message = try #require(world.model.statusMessage)
        #expect(message.contains("still starting") == needsTwo, "\(message)")
        #expect(world.launcher.launches == [mail, notes] && world.newWindows.isEmpty)
        #expect(world.saved == saved && world.system.windows.count == 3)
    }

    /// A browser can supply the first window while the editor launches and another after the desktop changes.
    @Test(arguments: ["second window", "only one", "new process", "quit"])
    func aLaunchCanContinueOnTheNextDesktop(_ result: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        let browser = "com.example.Browser", editor = "com.example.Editor"
        let closed = [world.add("Browser", on: 1), world.add("Browser", on: 2), world.add("Editor", on: 2)]
        world.add("Music", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved
        for id in closed { world.remove(id) }
        await world.settle()
        world.launcher.quit = [browser, editor]
        var first: BetterTileClock.Instant?, second: BetterTileClock.Instant?
        func supply(_ space: UInt64) {
            world.send(.created, world.add("Browser", on: space, process: 900))
        }
        world.launcher.opens = { [unowned world] app in
            if app == editor {
                #expect(world.current == 2 && world.launcher.starting.contains(browser))
                world.launcher.starting.remove(browser)
                first = world.model.clock.now
                supply(2)
                world.open("Editor")
                if result == "new process" { world.launcher.launchDate.addTimeInterval(5) }
                if result == "quit" { world.launcher.quit.insert(browser) }
            } else if first == nil {
                world.launcher.started[app] = world.model.clock.now
                world.launcher.starting.insert(app)
            } else {
                second = world.model.clock.now
                supply(world.current)
            }
        }
        var automatic = false
        world.onPause = { [unowned world] in
            guard result == "second window", !automatic, let first, world.model.clock.now - first >= .seconds(1) else { return }
            automatic = true
            supply(1)
        }
        try #require(await world.restore() == nil)
        let appeared = try #require(first)
        #expect(world.saved == saved && world.current == 1)
        #expect(world.launcher.launches == [browser, editor])
        #expect(world.newWindows == (result == "only one" ? [browser] : []))
        if result == "only one" {
            let sinceFirst = try #require(second) - appeared
            #expect(sinceFirst >= .seconds(2) && sinceFirst < .seconds(5))
        }
        #expect(automatic == (result == "second window"))
        let places = world.system.windows.filter { $0.bundleIdentifier == browser }.compactMap { world.place($0.id) }
        #expect(places.sorted() == (result == "new process" || result == "quit" ? [2] : [1, 2]))
    }

    /// The browser supplied one window at launch. A later New Window command supplies exactly one.
    @Test func aNewWindowDoesNotRestartTheStartupWaitOnEachDesktop() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let browser = "com.example.Browser"
        let closed = (1...4).map { space in
            world.add("Editor", on: UInt64(space))
            return world.add("Browser", on: UInt64(space))
        }
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved
        for id in closed { world.remove(id) }
        await world.settle()
        world.launcher.quit = [browser]
        var times: [BetterTileClock.Instant] = []
        world.launcher.opens = { [unowned world] app in
            if times.isEmpty { world.launcher.started[app] = world.model.clock.now }
            times.append(world.model.clock.now)
            world.send(.created, world.add("Browser", on: world.current, process: 900))
        }
        try #require(await world.restore() == nil)
        try #require(times.count == 4)
        #expect(times[1] - times[0] >= .seconds(2))
        #expect(times[2] - times[1] < .seconds(2))
        #expect(times[3] - times[2] < .seconds(2))
        #expect(world.launcher.launches == [browser] && world.newWindows == Array(repeating: browser, count: 3))
        let places = world.system.windows.filter { $0.bundleIdentifier == browser }.compactMap { world.place($0.id) }
        #expect(places.sorted() == [1, 2, 3, 4])
        #expect(world.saved == saved)
    }

    /// The browser answered a request on desktop 2. Any follow-up on the other desktops still belongs to that
    /// process. If its window was there without a request, a closed or new browser gets its first one.
    @Test(arguments: ["launch", "reopen", "New Window", "New Window without a date", "nothing"],
          ["same launch", "quit", "reused PID", "other PID", "no window", "all arrive"])
    func aQuitEndsRequestsAfterTheFirstWindow(_ request: String, _ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onVisit = nil; world.close() }
        let browser = "com.example.Browser"
        let windows = (1...3).map { space in
            world.add("Editor", on: UInt64(space))
            return world.add("Browser", on: UInt64(space), process: 900)
        }
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved
        // New Window needs a browser that has a window elsewhere.
        let open = request == "New Window" ? windows[0] : request == "nothing" ? windows[1] : nil
        for id in windows where id != open { world.remove(id) }
        await world.settle()

        func supply(_ space: UInt64, pid: Int = 900) {
            world.send(.created, world.add("Browser", on: space, process: pid))
        }
        if request == "launch" { world.launcher.quit = [browser] }
        let url = try #require(world.model.savedLayoutApplier?.application(browser)?.url)
        func replace(pid: Int32) {
            world.launcher.launchDate.addTimeInterval(5)
            guard request == "New Window without a date" else { return }
            world.launcher.undated = StubRunningApplication(processIdentifier: pid, launchDate: nil, bundleIdentifier: browser, url: url)
        }
        replace(pid: 900)
        world.launcher.opens = { [unowned world] _ in supply(world.current) }
        var reached = false
        world.onVisit = { [unowned world] space in
            guard !reached, space == 3 else { return }
            reached = true
            #expect(world.system.windows.contains { $0.bundleIdentifier == browser && world.place($0.id) == 2 })
            guard change != "same launch" else { return }
            for window in world.system.windows where window.bundleIdentifier == browser { world.remove(window.id) }
            if change == "quit" { world.launcher.quit.insert(browser); return }
            let pid = change == "other PID" ? 901 : 900
            replace(pid: Int32(pid))
            guard change != "no window" else { return }
            supply(2, pid: pid)
            if change == "all arrive" { supply(1); supply(3) }
        }
        try #require(await world.restore() == nil)
        #expect(reached && world.saved == saved)
        let closed = change == "quit" || change == "no window", arrives = change == "all arrive"
        let goesOn = change == "same launch" || request == "nothing" && !arrives
        // `launches` counts a reopen too.
        let launches = request == "launch" || request == "reopen" || goesOn && closed ? 1 : 0
        let newWindows = (goesOn ? 2 : 0) + (request == "New Window without a date" || request == "New Window" && !goesOn ? 1 : 0)
        #expect(world.launcher.launches == Array(repeating: browser, count: launches))
        #expect(world.newWindows == Array(repeating: browser, count: newWindows))
        let places = world.system.windows.filter { $0.bundleIdentifier == browser }.compactMap { world.place($0.id) }
        #expect(places.sorted() == (goesOn || arrives ? [1, 2, 3] : closed ? [] : [2]), "\(world.model.statusMessage ?? "-")")
    }

    /// Mail and Maps have accepted their launches. Neither has a usable window yet.
    @Test(arguments: ["Restore", "Apply"], ["starting", "quit", "replacement", "another window", "panel", "finishes"])
    func aNewLaunchCanWaitWhileTheNextAppOpens(_ command: String, _ state: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        world.model.configuration.resultPills = .never
        let display = world.screen.id, desktop = NativeSpaceID(rawValue: 1)
        world.system.desktopObservation?.desktopOrder[display] = [desktop]
        world.system.desktopObservation?.knownSpacesByDisplay[display] = [desktop]
        world.system.showsEmptyDesktops = true
        let closed = ["Mail", "Maps", "Notes"].map { world.add($0, on: 1) }
        world.add("Music", on: 1)
        try #require(await world.go(to: 1))
        await world.settle()
        try #require(await world.save() == nil)
        let saved = world.saved
        for id in closed { world.remove(id) }
        await world.settle()
        let mail = "com.example.Mail", maps = "com.example.Maps", notes = "com.example.Notes"
        world.launcher.quit = [mail, maps, notes]
        let start = world.model.clock.now
        var first: BetterTileClock.Instant?, ready: BetterTileClock.Instant?, panel: WindowID?
        world.launcher.opens = { [unowned world] app in
            let now = world.model.clock.now
            world.launcher.started[app] = now
            if app == notes {
                ready = now
                world.open("Notes")
                if state == "quit" {
                    world.launcher.quit.insert(mail)
                    world.launcher.starting.remove(mail)
                }
                if state == "replacement" {
                    // The process that accepted the launch no longer owns this PID.
                    world.launcher.launchDate.addTimeInterval(5)
                    world.launcher.starting.removeAll()
                    world.open("Maps")
                }
                if state == "another window" || state == "panel" {
                    if let panel { world.remove(panel) }
                    world.launcher.starting.removeAll()
                    world.open("Mail")
                    world.open("Maps")
                }
            } else if app == mail, state == "panel" {
                first = now
                let id = world.add("Mail", on: 1, process: 900)
                world.edit(id) { $0.isFloating = true }
                world.send(.created, id)
                panel = id
            } else {
                if first == nil { first = now }
                world.launcher.starting.insert(app)
            }
        }
        world.onPause = { [unowned world] in
            guard state == "finishes", let first, world.model.clock.now - first >= .seconds(4) else { return }
            world.onPause = nil
            world.launcher.starting.removeAll()
            world.open("Mail")
            world.open("Maps")
        }
        let complete = !["starting", "quit", "replacement"].contains(state)
        let count = complete ? 4 : state == "replacement" ? 3 : 2
        let message: String
        if command == "Restore" {
            try #require(await world.restore() == nil)
            message = try #require(world.model.statusMessage)
        } else {
            let run = try await world.apply(DesktopWorld.columns("Mail", "Maps", "Notes", "Music"))
            #expect(run.result.placed == count)
            message = run.presentation.pillDetail
        }
        let interval = try #require(ready) - (try #require(first))
        #expect(interval < .seconds(1), "\(interval)")
        #expect(world.model.clock.now - start < .seconds(11))
        #expect(world.launcher.launches == [mail, maps, notes] && world.newWindows.isEmpty)
        if state == "replacement" { #expect(message.contains("Mail"), "\(message)") }
        else { #expect(message.contains("still starting") != complete, "\(message)") }
        #expect(world.system.windows.count == count)
        #expect(world.saved == saved && world.visits.isEmpty)
    }

    /// Mail and Maps sort before Notes. They can still be starting while Notes is ready.
    @Test(arguments: ["Restore", "Apply"], ["stuck", "both stuck", "finish together", "slow", "just launched", "splash", "replacement"])
    func aSlowStartDoesNotHoldUpTheOtherApps(_ command: String, _ state: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        let display = world.screen.id, desktop = NativeSpaceID(rawValue: 1)
        world.system.desktopObservation?.desktopOrder[display] = [desktop]
        world.system.desktopObservation?.knownSpacesByDisplay[display] = [desktop]
        world.system.showsEmptyDesktops = true
        let mail = world.add("Mail", on: 1), maps = world.add("Maps", on: 1), notes = world.add("Notes", on: 1)
        try #require(await world.go(to: 1))
        await world.settle()
        try #require(await world.save() == nil)
        let saved = world.saved
        try #require(saved.count == 1 && saved[0].slots.count == 3)
        let both = state == "both stuck" || state == "finish together" || state == "replacement"
        world.remove(mail)
        if both { world.remove(maps) }
        world.remove(notes)
        await world.settle()
        let first = "com.example.Mail", second = "com.example.Maps", ready = "com.example.Notes"
        let started = world.model.clock.now
        world.launcher.quit = [ready]
        if state == "just launched" { world.launcher.quit.insert(first) }
        else { world.launcher.starting = both ? [first, second] : [first] }
        var request: Duration?
        world.launcher.opens = { [unowned world] app in
            if app == ready {
                request = world.model.clock.now - started
                world.open("Notes")
            } else if app == first && state == "just launched" {
                world.launcher.starting.insert(first)
            } else {
                Issue.record("Unexpected request to \(app)")
            }
        }
        let finishes = state == "slow" || state == "finish together" || state == "replacement"
        var delivered = false, replaced = false
        world.onPause = { [unowned world] in
            if request == nil, state != "just launched" {
                #expect(world.runtime.setup.progress?.hasPrefix("Waiting for a window from") != true)
            }
            guard !delivered else { return }
            let elapsed = world.model.clock.now - started
            if state == "replacement" {
                // While Mail starts, Maps restarts with the same PID. Its old wait belongs to the earlier launch.
                if !replaced && elapsed >= .seconds(5) {
                    replaced = true
                    world.launcher.starting.remove(first)
                    world.open("Mail")
                    world.launcher.launchDate.addTimeInterval(5)
                } else if elapsed >= .seconds(10) {
                    delivered = true
                    world.launcher.starting.remove(second)
                    world.open("Maps")
                }
            } else if state == "splash", elapsed >= .seconds(1) {
                delivered = true
                let panel = world.add("Mail", on: 1, process: 900)
                world.edit(panel) { $0.isFloating = true }
                world.send(.created, panel)
            } else if finishes && elapsed >= .milliseconds(both ? 5_000 : 8_050) {
                delivered = true
                world.launcher.starting.removeAll()
                world.open("Mail")
                if both { world.open("Maps") }
            }
        }

        let message: String
        if command == "Restore" {
            let applier = try #require(world.model.savedLayoutApplier)
            try #require(await world.restore() == nil)
            try #require(await world.system.waitFor(timeout: .seconds(60)) {
                !world.runtime.setup.busy && !applier.mustWait && applier.waitingRequest == nil
            })
            #expect(world.runtime.setup.problem == nil)
            message = world.model.statusMessage ?? "-"
        } else {
            let run = try await world.apply(DesktopWorld.columns("Mail", "Maps", "Notes"))
            message = run.presentation.pillDetail
            #expect(run.result.placed == (finishes ? 3 : both ? 1 : 2), "\(message)")
        }

        let elapsed = world.model.clock.now - started
        let when = try #require(request)
        // Allow the empty desktop to settle. The check above also rules out a wait for Mail before Notes.
        if state != "just launched" { #expect(when < .seconds(2), "\(command) \(when)") }
        #expect(elapsed < .seconds(11), "\(command) \(elapsed)")
        #expect(message.contains("still starting") != finishes, "\(message)")
        if !finishes {
            #expect(message.contains("Mail"), "\(message)")
            #expect(message.contains("Maps") == both, "\(message)")
        }
        #expect(world.launcher.launches == (state == "just launched" ? [first, ready] : [ready]))
        #expect(world.newWindows.isEmpty && world.visits.isEmpty && world.current == 1)
        #expect(world.system.windows.count { $0.bundleIdentifier == ready } == 1)
        if finishes { #expect(delivered && world.system.windows.count == 3) }
        #expect(world.saved == saved)
    }
}
