// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// After a login, windows arrive one by one while Apply waits for an app.
@MainActor @Suite(.appTestApplication) struct SavedLayoutConcurrentArrivalTests {
    /// - Parameters:
    ///   - here: The apps with a window on the desktop of the layout.
    ///   - closed: The apps that do not run yet.
    private func makeWorld(here: [String], closed: [String] = [], twoDisplays: Bool = false) async throws -> DesktopWorld {
        let world = try DesktopWorld(mode: .manual, twoDisplays: twoDisplays)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        for app in here { world.add(app, on: 1) }
        world.launcher.quit = Set(closed.map { "com.example." + $0 })
        await world.tour()
        await world.model.savedLayoutApplier?.prepareAppGroups()
        return world
    }

    /// Runs a step in every second pause, from the first one on, while Apply waits for an app that has just started.
    /// These apps never get so old that Apply asks them for their first window.
    /// - Parameters:
    ///   - chosen: The window that the user chose for the first pane.
    ///   - confirmed: Whether the user confirmed Apply Here, which names the apps that may open.
    private func apply(_ layout: SavedLayoutDocument, in world: DesktopWorld, starting: [String], chosen: WindowID? = nil, confirmed: Bool = false,
                       while progress: String = "Waiting for a window", _ steps: [@MainActor (DesktopWorld) -> Void]) async throws -> SavedLayoutRun {
        let applier = try #require(world.model.savedLayoutApplier)
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let review = confirmed ? try applier.preview(layout, displayID: world.screen.id, reviewing: desktop).reviewForApply(endingFocus: false) : nil
        world.launcher.new = Set(starting.map { "com.example." + $0 })
        var left = steps[...], pauses = 0
        world.onPause = { [unowned world] in
            guard world.runtime.setup.progress?.hasPrefix(progress) == true else { return }
            pauses += 1
            if !pauses.isMultiple(of: 2), let step = left.popFirst() { step(world) }
        }
        applier.start(layout, displayID: world.screen.id, choices: chosen.map { [layout.slots[0].id: $0] } ?? [:],
                      requiring: confirmed ? desktop : nil, reviewed: review)
        await world.finishCommand()
        #expect(left.isEmpty, "\(left.count) steps are left after \(world.said)")
        return try #require(applier.lastRun)
    }

    private func opens(_ app: String) -> @MainActor (DesktopWorld) -> Void {
        { $0.launcher.quit.remove("com.example." + app); $0.open(app) }
    }

    /// The app that Apply waits for opens its window.
    private let waitedAppOpens: @MainActor (DesktopWorld) -> Void = { world in
        if let name = world.runtime.setup.progress?.split(separator: " ").last?.dropLast() { world.open(String(name)) }
    }

    private func app(of slot: String, in world: DesktopWorld) -> String? {
        let id = world.model.savedLayoutApplier?.lastPlan?.assignments[slot]
        return world.system.windows.first { $0.id == id }?.bundleIdentifier
    }

    /// Chrome already fills its pane. Its other windows and those of an app
    /// that the layout does not name are no reason to give up on Mail.
    @Test(arguments: [false, true]) func moreWindowsOfAFilledPaneDoNotEndTheWait(usesGroup: Bool) async throws {
        let world = try await makeWorld(here: ["Chrome"])
        defer { world.close() }
        var layout = DesktopWorld.columns("Chrome|Safari", "Mail")
        if usesGroup {
            let browsers = AppGroup(name: "Browsers", apps: ["Chrome", "Safari"].map { .init(bundleID: "com.example." + $0) })
            try world.model.appGroupsStore.save(.init(groups: [browsers]))
            layout.slots[0].prefer = [.group("Browsers")]
        }
        let run = try await apply(layout, in: world, starting: ["Mail"],
                                  [opens("Chrome"), opens("Music"), opens("Chrome"), opens("Chrome"), waitedAppOpens])
        #expect(run.result.placed == 2 && app(of: "pane-1", in: world) == "com.example.Mail", "\(run.presentation.message)")
        #expect(world.launcher.launches + world.newWindows == [])
    }

    /// Zoom opens by itself and fills three panes, one at a time. The fourth
    /// pane still gets its window.
    @Test func eachUsefulWindowLeavesTheOtherPanesTheirWait() async throws {
        let world = try await makeWorld(here: [], closed: ["Zoom"])
        defer { world.close() }
        let first = ["Mail", "Notes", "Pages", "Safari"], choices = first.map { $0 + "|Zoom" }
        let layout = DesktopWorld.columns(choices[0], choices[1], choices[2], choices[3])
        let run = try await apply(layout, in: world, starting: first, [opens("Zoom"), opens("Zoom"), opens("Zoom"), waitedAppOpens])
        #expect(run.result.placed == 4 && world.system.windows.count == 4, "\(run.presentation.message)")
        #expect(world.launcher.launches + world.newWindows == [])
    }

    /// Calendar can fill the pane that waits for Notes, or let Mail go there. Apply brings the new Calendar
    /// window from every place where it brings one that was there before.
    @Test(arguments: [("here", ""), ("on another desktop", ""), ("on the other display", ""), ("behind the other display’s desktop", ""),
                      ("in the Dock", ""), ("hidden", ""), ("on another desktop", "during the menu"), ("on the other display", "during the menu"),
                      ("on the other display", "with Mail chosen"), ("on the other display", "with a confirmation"),
                      ("here", "for the pane of Mail"), ("on the other display", "for the pane of Mail")])
    func anAlternativeCanArriveAnywhere(_ place: String, _ moment: String) async throws {
        let duringMenu = moment == "during the menu"
        let world = try await makeWorld(here: duringMenu ? ["Mail", "Notes", "Calendar"] : ["Mail"], closed: duringMenu ? [] : ["Calendar"], twoDisplays: true)
        defer { world.close() }
        // Notes started a few seconds ago, so Apply asks it for a window soon.
        world.launcher.started["com.example.Notes"] = world.model.clock.now - .seconds(7)
        let layout = duringMenu ? DesktopWorld.columns("Mail", "Notes", "Calendar", "Notes|Calendar")
            : moment == "for the pane of Mail" ? DesktopWorld.columns("Mail|Calendar", "Notes|Mail") : DesktopWorld.columns("Mail", "Notes|Calendar")
        var calendar: WindowID?
        let arrives: @MainActor (DesktopWorld) -> Void = { world in
            world.launcher.quit = []
            let spaces: [String: UInt64] = ["on another desktop": 2, "on the other display": 5, "behind the other display’s desktop": 6]
            let id = world.add("Calendar", on: spaces[place] ?? 1, process: 884)
            world.send(.created, id)
            if place == "in the Dock" { world.minimize(id) }
            if place == "hidden" { world.edit(id) { $0.isHidden = true } }
            calendar = id
        }
        if duringMenu { world.launcher.duringMenu = { [unowned world] in if calendar == nil { arrives(world) } } }
        let mail = try #require(world.system.windows.first?.id)
        let run = try await apply(layout, in: world, starting: [], chosen: moment == "with Mail chosen" ? mail : nil,
                                  confirmed: moment == "with a confirmation", duringMenu ? [] : [arrives])
        #expect(try world.place(#require(calendar)) == 1 && run.result.placed == layout.slots.count, "\(run.presentation.message)")
        #expect(world.launcher.launches + world.newWindows == [], "\(world.said)")
        #expect(world.shown(on: world.display(of: 5).id) == 5)
    }

    /// Calendar is already visible. macOS has not yet named the desktop of its new window.
    @Test func anAlternateWithNoDesktopEndsTheWait() async throws {
        let world = try await makeWorld(here: ["Mail"], closed: ["Calendar"])
        defer { world.close() }
        let layout = DesktopWorld.columns("Mail", "Notes|Calendar")
        let notes = "com.example.Notes"
        world.launcher.starting.insert(notes)
        var arrived: BetterTileClock.Instant?
        let run = try await apply(layout, in: world, starting: ["Notes"], [{ world in
            world.launcher.quit.remove("com.example.Calendar")
            let id = world.add("Calendar", on: 1, process: 884)
            world.unplace(id)
            world.send(.created, id)
            arrived = world.model.clock.now
        }])
        let interval = world.model.clock.now - (try #require(arrived))
        #expect(interval < .seconds(3), "\(interval)")
        #expect(run.result.placed == 2, "\(run.presentation.message)")
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
    }

    /// Notes brings back its second window by itself. Zoom fills two other panes
    /// meanwhile, and that does not end the time that Notes gets.
    @Test func anArrivalDoesNotCutShortTheWaitForAnotherWindow() async throws {
        let world = try await makeWorld(here: ["Notes"], closed: ["Zoom"])
        defer { world.close() }
        let run = try await apply(DesktopWorld.columns("Notes", "Notes", "Notes|Zoom", "Notes|Zoom"), in: world, starting: ["Notes"],
                                  [opens("Zoom"), opens("Zoom"), waitedAppOpens])
        #expect(run.result.placed == 4 && world.system.windows.count == 4, "\(run.presentation.message)")
        #expect(world.launcher.launches + world.newWindows == [], "\(world.said)")
    }

    /// Notes got the request to open and showed no window. Zoom fills two of the
    /// three panes. Then Notes gets a New Window request, not the same one again.
    @Test func anArrivalDoesNotRepeatARequest() async throws {
        let world = try await makeWorld(here: [], closed: ["Zoom"])
        defer { world.close() }
        world.launcher.opens = { [unowned world] app in if world.newWindows.last == app { world.open("Notes") } }
        let run = try await apply(DesktopWorld.columns("Notes|Zoom", "Notes|Zoom", "Notes"), in: world, starting: [], while: "Opening Notes",
                                  [opens("Zoom"), opens("Zoom")])
        #expect(run.result.placed == 3, "\(run.presentation.message)")
        #expect(world.launcher.launches == ["com.example.Notes"] && world.newWindows == ["com.example.Notes"], "\(world.said)")
    }

    /// Calendar shows windows that are gone before Apply counts again. That
    /// ends the wait for Notes twice at most, and then Notes gets its full time.
    @Test func windowsThatGoAwayAgainDoNotEndTheWait() async throws {
        let world = try await makeWorld(here: ["Mail"], closed: ["Calendar"])
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier), gather = try #require(applier.gather)
        applier.gather = { [unowned world] target, count in
            await gather(target) {
                for window in world.system.windows where window.bundleIdentifier == "com.example.Calendar" { world.remove(window.id) }
                return await count()
            }
        }
        let run = try await apply(DesktopWorld.columns("Mail", "Notes|Calendar"), in: world, starting: ["Notes"],
                                  [opens("Calendar"), opens("Calendar"), opens("Calendar"), opens("Calendar"), waitedAppOpens])
        #expect(run.result.placed == 2 && app(of: "pane-1", in: world) == "com.example.Notes", "\(run.presentation.message)")
        #expect(world.launcher.launches + world.newWindows == [])
    }
}
