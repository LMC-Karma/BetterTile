// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct SavedLayoutMenuObservationTests {
    /// A missing desktop read aborts discovery before any menu press.
    /// A later read can authorize the original request, never a second one.
    @Test(arguments: [true, false], ["one read", "window arrives", "rule changes", "two reads", "no response"])
    func aLostReadBeforeNewWindow(_ restore: Bool, _ event: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let app = "com.example.Notes"
        world.add("Notes", on: 1)
        let other = world.add("Notes", on: 1)
        await world.tour()
        if restore { try #require(await world.save() == nil) }
        world.remove(other)
        await world.settle()

        var menus = 0
        var waiting = false
        world.launcher.duringMenu = { [unowned world] in
            menus += 1
            if event == "no response" { return }
            if menus == 1 || event == "two reads" {
                world.hideDesktops(pauses: 1)
                waiting = true
            }
        }
        world.onPause = { [unowned world] in
            guard waiting else { return }
            waiting = false
            if event == "window arrives" { world.open("Notes") }
            if event == "rule changes" { world.model.configuration.applicationRules.set(.ignoreEverywhere, for: app) }
        }
        if event == "no response" { world.launcher.opens = { _ in } }
        let placed: Bool
        if restore {
            let problem = await world.restore()
            placed = problem == nil && !(world.model.statusMessage ?? "").contains("couldn’t open")
        } else {
            let run = try await world.apply(DesktopWorld.columns("Notes", "Notes"))
            placed = run.result.placed == 2
        }
        #expect(world.launcher.launches.isEmpty && world.current == 1)
        #expect(menus == (event == "one read" || event == "two reads" ? 2 : 1))
        let ready = event == "one read" || event == "window arrives"
        #expect(world.system.windows.count == (ready ? 2 : 1))
        #expect(world.newWindows == (event == "one read" || event == "no response" ? [app] : []))
        if ready { #expect(placed) }
    }

    /// A failed press can also mean the app stopped answering. Repeat only the
    /// checks we know prevented a press and never act on an expired choice.
    @Test(arguments: ["rejected", "choice closed", "cancelled", "different desktop", "quit"])
    func aRetryCannotRepeatAPressOrIgnoreAChange(_ event: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let mail = world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 1)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        var began = false, waiting = false, presses = 0
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            actions.newWindow = { [unowned world] _, _, authorized in
                guard authorized() else { return false }
                if !began, event != "rejected" {
                    world.hideDesktops(pauses: 1)
                    waiting = true
                }
                began = true
                if authorized() { presses += 1 }
                return false
            }
            return actions
        }
        world.onPause = { [unowned world, unowned applier] in
            guard waiting else { return }
            waiting = false
            switch event {
            case "choice closed": world.remove(mail)
            case "cancelled": applier.cancel()
            case "quit":
                world.launcher.quit.insert("com.example.Notes")
                world.remove(notes)
            default: await world.go(to: 2)
            }
        }
        let layout = DesktopWorld.columns("Mail", "Notes", "Notes")
        applier.start(layout, displayID: world.screen.id, choices: [layout.slots[0].id: mail])
        await world.finishCommand()
        #expect(began && !waiting)
        #expect(presses == (event == "rejected" ? 1 : 0))
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
    }
}
