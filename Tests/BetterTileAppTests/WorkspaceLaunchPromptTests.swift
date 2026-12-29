// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication)
struct WorkspaceLaunchPromptTests {
    private let key = "BetterTileRestoreOnLaunch"

    @Test(arguments: ["default", "ask", "last"])
    func asksImmediatelyEvenDuringInput(_ mode: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        #expect(!world.runtime.setup.restoreOnLaunch)
        world.add("Mail", on: 1)
        try #require(await world.save() == nil)
        #expect(world.runtime.setup.restoreOnLaunch)
        if mode != "default" { world.defaults.set(mode, forKey: key) }
        let next = try DesktopWorld(mode: .manual, after: world)
        defer { next.close() }
        let runtime = next.runtime
        next.passwords.stay = true
        next.clicks = 10
        next.model.beginActiveSpaceStabilization()
        runtime.runSetup = { _, _ in Issue.record("Restored without a click"); return nil }
        var offers = 0
        runtime.reviewLaunch(launchedAtLogin: mode == "last") { _ in offers += 1 }
        let panel = try #require(runtime.launchPanel)
        #expect(offers == 1 && !panel.canBecomeKey && !panel.isKeyWindow && NSApp.modalWindow !== panel)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        next.model.beginActiveSpaceStabilization()
        next.passwords.stay = false
        next.clicks = 0
        await next.settle()
        let window = next.add("Mail", on: 1)
        await next.click(window)
        let before = next.frame(window)
        next.model.perform(.maximize)
        await next.settle()
        #expect(next.frame(window) != before && runtime.canCheckDesktops)
        #expect(runtime.launchPanel === panel)
        panel.cancelOperation(nil)
        #expect(runtime.launchPanel === panel)
        panel.finish(.cancel)
        runtime.reviewLaunch(launchedAtLogin: false) { _ in offers += 1 }
        #expect(runtime.launchPanel == nil && offers == 1)
        #expect(next.defaults.string(forKey: key) == (mode == "default" ? nil : mode))
    }

    @Test(arguments: ["off", "no save", "earlier", "unreadable", "permission", "disabled",
                      "--diagnostic-open-settings", "--preview-workspaces", "--fixture"])
    func needsAReadableSaveAndANormalLaunch(_ cause: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        if cause != "no save" { try #require(await world.save() == nil) }
        let url = world.root.appendingPathComponent("Workspaces.json")
        switch cause {
        case "off": world.runtime.setRestoreOnLaunch(false)
        case "disabled": world.defaults.removeObject(forKey: "BetterTileKeepWorkspaces")
        case "unreadable": try Data("bad".utf8).write(to: url)
        case "earlier":
            let store = WorkspaceStore(url: url)
            var records = store.load()
            for i in records.indices { records[i].setupMode = nil }
            try #require(store.save(records))
        default: break
        }
        let next = try DesktopWorld(mode: .manual, after: world)
        defer { next.close() }
        if cause == "permission" { next.model.hasAccessibilityPermission = false }
        next.runtime.reviewLaunch(launchedAtLogin: false, arguments: [cause]) { _ in Issue.record("Unexpected offer") }
        #expect(next.runtime.launchPanel == nil)
        if cause == "unreadable" {
            #expect(next.runtime.setup.restoreOnLaunch)
            next.runtime.setRestoreOnLaunch(false)
            #expect(next.defaults.string(forKey: key) == "off")
        }
    }

    @Test(arguments: [false, true], [false, true])
    func onlyRestoreRunsTheCommand(restore: Bool, stopAsking: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        try #require(await world.save() == nil)
        let runtime = world.runtime
        var starts = [Int]()
        runtime.runSetup = { saving, revision in
            #expect(!saving)
            starts.append(revision)
            return WorkspaceRuntime.busy
        }
        runtime.reviewLaunch(launchedAtLogin: true) { _ in }
        let panel = try #require(runtime.launchPanel)
        panel.prompt.dontAskAgain = stopAsking
        #expect(world.defaults.object(forKey: key) == nil && starts.isEmpty)
        panel.finish(restore ? .alertFirstButtonReturn : .cancel)
        panel.finish(.alertFirstButtonReturn)
        #expect(runtime.launchPanel == nil && starts == (restore ? [runtime.setup.revision] : []))
        #expect(runtime.setup.problem == (restore ? WorkspaceRuntime.busy : nil))
        #expect(world.defaults.string(forKey: key) == (stopAsking ? "off" : nil))
    }

    @Test(arguments: ["save", "restore", "forget", "off", "permission", "reload"])
    func closesWithoutAcceptingStaleAnswers(_ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        try #require(await world.save() == nil)
        let runtime = world.runtime
        runtime.runSetup = { _, _ in Issue.record("Accepted an old answer"); return nil }
        runtime.reviewLaunch(launchedAtLogin: false) { _ in }
        let panel = try #require(runtime.launchPanel)
        panel.prompt.dontAskAgain = true
        switch change {
        case "save": #expect(await world.save() == nil)
        case "restore": #expect(await world.restore() == nil)
        case "forget": #expect(runtime.setPersistence(false))
        case "off": runtime.setRestoreOnLaunch(false)
        case "permission":
            world.model.hasAccessibilityPermission = false
            world.model.workspaceInterrupted?(true)
        default:
            let store = WorkspaceStore(url: world.root.appendingPathComponent("Workspaces.json"))
            _ = store.load()
            try #require(store.save([]))
            #expect(runtime.reloadSetupIfChanged() == nil)
        }
        #expect(runtime.launchPanel == nil)
        panel.finish(.alertFirstButtonReturn)
        #expect(world.defaults.string(forKey: key) == (change == "off" ? "off" : nil))
    }

    /// Another program replaced the file while the question was open. Nothing moves, and BetterTile says why.
    @Test func aReplacedFileIsNotRestored() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let window = world.add("Mail", on: 1)
        try #require(await world.save() == nil)
        let before = world.frame(window)
        world.runtime.reviewLaunch(launchedAtLogin: false) { _ in }
        let panel = try #require(world.runtime.launchPanel)
        let store = WorkspaceStore(url: world.root.appendingPathComponent("Workspaces.json"))
        _ = store.load()
        try #require(store.save([]))
        panel.finish(.alertFirstButtonReturn)
        await world.settle()
        #expect(world.runtime.launchPanel == nil && !world.runtime.setup.busy && world.frame(window) == before)
        #expect(world.runtime.setup.problem?.contains("changed") == true, "\(world.runtime.setup.problem ?? "")")
    }
}
