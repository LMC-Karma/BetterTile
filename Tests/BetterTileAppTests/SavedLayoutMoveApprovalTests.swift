// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct SavedLayoutMoveApprovalTests {
    /// A new window can fill a local pane. Taking one from another desktop
    /// or display still needs an app named in the Apply Here confirmation.
    @Test(arguments: [UInt64(1), 2, 5, 6], ["before Apply", "while opening Notes", "in Dock", "hidden"])
    func aNewFallbackDoesNotAuthorizeAMove(_ space: UInt64, _ when: String) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.runtime.applyActions = { [unowned world] in world.actions }
        let applier = try #require(world.model.savedLayoutApplier)
        let pages = world.add("Pages", on: 1)
        let mail = "com.example.Mail", notes = "com.example.Notes"
        world.launcher.quit = [mail, notes]
        await world.tour()
        world.identifyAllWindows(for: applier)
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let layout = DesktopWorld.columns("Pages|Mail", "Notes")
        let preview = try applier.preview(layout, displayID: world.screen.id, reviewing: desktop)
        try #require(preview.steps == ["Opens Notes."])
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        var fallback: WindowID?
        func change(_ world: DesktopWorld) {
            world.remove(pages)
            world.launcher.quit.insert("com.example.Pages")
            world.launcher.quit.remove(mail)
            let id = world.add("Mail", on: space)
            world.system.applicationBundles[id] = mail
            world.send(.created, id)
            if when == "in Dock" { world.minimize(id) }
            if when == "hidden" { world.edit(id) { $0.isHidden = true } }
            fallback = id
        }
        if when != "while opening Notes" { change(world) }
        world.launcher.opens = { [unowned world] app in
            if app == notes, when == "while opening Notes" { change(world) }
            world.open(String(app.split(separator: ".").last!))
        }
        applier.start(layout, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        let id = try #require(fallback)
        let alreadyHere = space == 1 && when != "in Dock" && when != "hidden"
        let message = applier.message ?? "-"
        #expect(applier.lastRun?.result.placed == (alreadyHere ? 2 : 1), "\(message)")
        #expect(world.place(id) == (when == "hidden" || when == "in Dock" ? nil : space), "\(message)")
        #expect(world.launcher.launches == [notes] && world.newWindows.isEmpty)
        #expect(world.current == 1 && world.shown(on: world.display(of: 5).id) == 5)
    }

    /// A disclosed fallback move is allowed even without permission to open the app.
    @Test(arguments: [UInt64(5), 6], [false, true])
    func aNamedTransferCanMoveButCannotLaunch(_ source: UInt64, _ quits: Bool) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.runtime.applyActions = { [unowned world] in world.actions }
        let applier = try #require(world.model.savedLayoutApplier)
        let pages = world.add("Pages", on: 1), mail = world.add("Mail", on: source)
        world.launcher.quit = ["com.example.Notes"]
        await world.tour()
        world.identifyAllWindows(for: applier)
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let layout = DesktopWorld.columns("Pages|Mail", "Notes")
        let preview = try applier.preview(layout, displayID: world.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        try #require(preview.steps(screenName: { _ in "Laptop" }).contains("If needed, Mail may move from Laptop."))
        #expect(approval.gatheringApps == ["com.example.notes"])
        world.remove(pages)
        world.launcher.quit.insert("com.example.Pages")
        if quits {
            world.remove(mail)
            world.launcher.quit.insert("com.example.Mail")
        }
        applier.start(layout, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(world.place(mail) == (quits ? nil : 1))
        #expect(applier.lastRun?.result.placed == (quits ? 1 : 2), "\(applier.message ?? "-")")
        #expect(world.launcher.launches == ["com.example.Notes"] && world.newWindows.isEmpty)
        #expect(world.current == 1 && world.shown(on: world.display(of: 5).id) == 5)
    }
}
