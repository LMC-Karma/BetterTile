// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

extension SavedLayoutGatheringTests {
    /// BetterTile has read the windows of every desktop.
    private func sharedAppWorld(twoDisplays: Bool = false) throws -> (DesktopWorld, SavedLayoutApplier) {
        let world = try DesktopWorld(mode: .manual, twoDisplays: twoDisplays)
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.runtime.applyActions = { [unowned world] in world.actions }
        let applier = try #require(world.model.savedLayoutApplier)
        let read = applier.snapshot
        applier.snapshot = { [unowned world] in var state = try read(); state.knownWindows = world.system.windows; return state }
        return (world, applier)
    }

    /// Mail comes to one pane, and another pane names it after Notes. When Notes gives no window,
    /// that pane needs a second Mail window, so the confirmation has to say that Mail may be asked.
    @Test(arguments: [(UInt64(2), true), (2, false), (1, false)])
    func aBroughtAppThatAnotherPaneNamesCanBeAsked(space: UInt64, notesOpens: Bool) async throws {
        let (world, applier) = try sharedAppWorld()
        defer { world.close() }
        let mail = world.add("Mail", on: space)
        if space == 1 { world.minimize(mail) }
        await world.tour()
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { [unowned world] app in
            if app == "com.example.Notes", !notesOpens { world.launcher.quit.insert(app) }
            else { world.open(String(app.split(separator: ".").last!)) }
        }
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns("Mail", "Notes|Mail")
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        #expect(preview.steps == ["Brings Mail to this desktop.", "Opens Notes.",
                                  "If needed, BetterTile may ask Mail for another window."])
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        applier.start(document, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(world.place(mail) == 1 && applier.lastRun?.result.placed == 2, "\(applier.message ?? "-")")
        #expect(world.newWindows == (notesOpens ? [] : ["com.example.Mail"]))
        #expect(world.launcher.launches == ["com.example.Notes"])
    }

    /// Pages is preferred over Mail for one pane, and the only Mail window goes to the other pane.
    /// When Pages does not come, the first pane needs a Mail window of its own.
    @Test(arguments: [true, false])
    func aPaneCanAskTheAppThatTookItsWindowFromAnotherDisplay(_ group: Bool) async throws {
        let (world, applier) = try sharedAppWorld(twoDisplays: true)
        defer { world.close() }
        let mail = world.add("Mail", on: 5), pages = world.add("Pages", on: 2)
        await world.tour()
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { [unowned world] app in
            if app == "com.example.Notes" { world.launcher.quit.insert(app) }
            else { world.open(String(app.split(separator: ".").last!)) }
        }
        var document = DesktopWorld.columns("Pages|Mail", "Notes|Mail")
        await applier.prepareAppGroups()
        if group {
            try world.model.appGroupsStore.save(.init(groups: [.init(name: "Editors", apps: [
                .init(bundleID: "com.example.Pages"), .init(bundleID: "com.example.Mail")])]))
            document.slots[0].prefer = [.group("Editors")]
        }
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        #expect(preview.steps.contains("If needed, BetterTile may ask Notes for a window and Mail for another window."), "\(preview.steps)")
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        world.stuck = [pages]
        applier.start(document, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(world.place(mail) == 1 && applier.lastRun?.result.placed == 2, "\(applier.message ?? "-") \(preview.steps)")
        #expect(world.newWindows == ["com.example.Mail"])
    }

    /// Mail already has a window that stays in its pane: on this desktop, or visible on the other display.
    /// The other pane can only ask Mail for one more.
    @Test(arguments: [UInt64(1), 5], [true, false])
    func aWindowThatStaysAllowsOnlyAnotherOne(_ space: UInt64, notesOpens: Bool) async throws {
        let (world, applier) = try sharedAppWorld(twoDisplays: space == 5)
        defer { world.close() }
        let mail = world.add("Mail", on: space)
        await world.tour()
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { [unowned world] app in
            if app == "com.example.Notes", !notesOpens { world.launcher.quit.insert(app) }
            else { world.open(String(app.split(separator: ".").last!)) }
        }
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let preview = try applier.preview(DesktopWorld.columns("Mail", "Notes|Mail"), displayID: world.screen.id, reviewing: desktop)
        #expect(preview.steps == ["Opens Notes.", "If needed, BetterTile may ask Mail for another window."])
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        applier.start(DesktopWorld.columns("Mail", "Notes|Mail"), displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(world.place(mail) == 1 && applier.lastRun?.result.placed == 2, "\(applier.message ?? "-")")
        #expect(world.newWindows == (notesOpens ? [] : ["com.example.Mail"]))
        #expect(world.launcher.launches == ["com.example.Notes"])
    }

    /// Permission to request a second window depends on having the first one.
    /// It cannot replace a closed window or restart an app the user quit.
    @Test(arguments: ["in the Dock", "on another desktop", "here", "on the other display"],
          ["closed", "quit", "while Notes opens", "during menu lookup"])
    func askingForAnotherWindowCannotReplaceTheFirst(_ place: String, _ change: String) async throws {
        let (world, applier) = try sharedAppWorld(twoDisplays: place == "on the other display")
        defer { world.close() }
        let mail = world.add("Mail", on: place == "on another desktop" ? 2 : place == "on the other display" ? 5 : 1)
        if place == "in the Dock" { world.minimize(mail) }
        await world.tour()
        let app = "com.example.Mail", notes = "com.example.Notes"
        world.launcher.quit = [notes]
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns("Mail", "Notes|Mail")
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        try #require(approval.gatheringApps?.contains(app.lowercased()) == true)
        var closed = false
        let close = { [unowned world] in
            closed = true
            world.remove(mail)
            if change == "quit" { world.launcher.quit.insert(app) }
        }
        if change == "closed" || change == "quit" { close() }
        if change == "during menu lookup" { world.launcher.duringMenu = close }
        world.launcher.opens = { [unowned world] id in
            if id == notes, change == "during menu lookup" { world.launcher.quit.insert(id); return }
            if id == notes, change == "while Notes opens" { close() }
            world.open(id == notes ? "Notes" : "Mail")
        }
        applier.start(document, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(closed)
        #expect(world.launcher.launches == [notes] && world.newWindows.isEmpty, "\(world.launcher.launches) \(world.newWindows)")
        #expect(!world.system.windows.contains { $0.bundleIdentifier == app })
    }

    /// An App Group of one pane holds the app that comes to another pane. That is a fallback too.
    @Test(arguments: [UInt64(2), 5]) func aBroughtAppInAnotherPanesGroupCanBeAsked(_ space: UInt64) async throws {
        let (world, applier) = try sharedAppWorld(twoDisplays: space == 5)
        defer { world.close() }
        world.add("Mail", on: space)
        await world.tour()
        await applier.prepareAppGroups()
        try world.model.appGroupsStore.save(.init(groups: [.init(name: "Editors", apps: [
            .init(bundleID: "com.example.Notes"), .init(bundleID: "com.example.Mail")])]))
        var document = DesktopWorld.columns("Mail", "Notes")
        document.slots[1].prefer = [.group("Editors")]
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        #expect(preview.steps.contains("If needed, BetterTile may ask Mail for another window."), "\(preview.steps)")
        #expect(approval.gatheringApps?.contains("com.example.mail") == true && approval.requiredOpenWindows == ["com.example.mail": 1])
    }

    /// One Mail window stays and one comes. Closing either of them does not let Apply ask for a replacement.
    @Test(arguments: ["kept", "brought"]) func bothPromisedWindowsMustBeThere(_ closed: String) async throws {
        let (world, applier) = try sharedAppWorld()
        defer { world.close() }
        let kept = world.add("Mail", on: 1), brought = world.add("Mail", on: 2)
        await world.tour()
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { [unowned world] app in world.launcher.quit.insert(app) }
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns("Mail", "Mail", "Notes|Mail")
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        try #require(preview.steps == ["Brings Mail to this desktop.", "Opens Notes.",
                                       "If needed, BetterTile may ask Mail for another window."], "\(preview.steps)")
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        world.remove(closed == "kept" ? kept : brought)
        applier.start(document, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(world.newWindows.isEmpty, "\(world.newWindows)")
        #expect(world.launcher.launches == ["com.example.Notes"])
    }

    /// The second pane for Mail has no window, so Mail may open for it, also after it quit.
    @Test func aPaneWithoutAWindowKeepsItsOwnPermission() async throws {
        let (world, applier) = try sharedAppWorld(twoDisplays: true)
        defer { world.close() }
        let mail = world.add("Mail", on: 5)
        await world.tour()
        world.launcher.quit = ["com.example.Notes"]
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns("Mail", "Mail", "Notes|Mail")
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        try #require(preview.steps.first == "Opens another Mail window and Notes.", "\(preview.steps)")
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        world.remove(mail)
        world.launcher.quit.insert("com.example.Mail")
        applier.start(document, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(world.launcher.launches.contains("com.example.Mail"), "\(world.launcher.launches)")
    }

    /// Mail changes panes in the preview. Its one window is on the laptop.
    /// Explain the possible move once and distinguish it from a new window.
    @Test func theSourceOfOneWindowIsExplainedOnce() async throws {
        let (world, applier) = try sharedAppWorld(twoDisplays: true)
        defer { world.close() }
        world.add("Mail", on: 5)
        await world.tour()
        world.launcher.quit = ["com.example.Notes"]
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns("Mail|Notes", "Mail")
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        let lines = preview.steps(screenName: { _ in "Laptop" })
        #expect(lines.first == "Brings Mail to this desktop, possibly from Laptop.", "\(lines)")
        #expect(!lines.contains("Mail may move from Laptop."))
        #expect(lines.contains("Opens Notes."))
    }
}
