// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor struct WorkspacePageFeedbackTests {
    /// An incomplete read only blocks a desktop whose saved mode differs.
    private func changeEmptyModes(in world: DesktopWorld, on spaces: [UInt64]) async throws {
        for space in spaces {
            try #require(await world.go(to: space))
            world.model.setActiveMode(.bento, on: world.display(of: space).id)
            await world.settle()
            try #require(world.session(space)?.mode == .bento)
        }
    }

    /// A Restore from the menu leaves its result for the page. It must not read as news when the page opens later.
    @Test(.appTestApplication, .settingsUI) func aResultFromBeforeThePageOpenedIsMarkedAsEarlier() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        try #require(await world.restore() == nil)
        try #require(world.runtime.setup.outcome != nil)
        let rows = SettingsRowProbe()
        let host = try SettingsSnapshotHost(WorkspaceSettingsPage(runtime: world.runtime, editor: WorkspaceSettingsEditor())
                                                .environment(\.settingsRowProbe, rows),
                                            dark: true, width: 770, height: 760, fitHeight: false)
        defer { host.close() }
        host.settle()
        #expect(rows.titles.contains("earlier outcome"), "\(rows.titles.sorted())")
        #expect(!rows.titles.contains("outcome"))
        // A command that runs while the page is open reports a new result, even with the same words.
        try #require(await world.restore() == nil)
        host.settle()
        #expect(rows.titles.contains("outcome"), "\(rows.titles.sorted())")
    }

    /// A partial Restore can leave one desktop occupied and two others unconfirmed for different reasons.
    /// Each reason gets the width below the buttons. The next Restore replaces them all.
    @Test(.appTestApplication, .settingsUI, arguments: [673, 791])
    func restoreDetailsUseTheWidthBelowTheButtons(width: Int) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.model.hasAccessibilityPermission = true
        await world.tour()
        try #require(await world.save() == nil)
        try await changeEmptyModes(in: world, on: [6, 5, 3, 4, 1])
        let mail = world.add("Mail", on: 2)
        world.system.unreadVisibleApplicationBundles = ["com.example.Radio"]
        world.system.unreadApplicationsOnlyOnScreen = ["com.example.Radio"]
        world.system.unresolvedPickerSpaces[.init(rawValue: "unidentified")] = .init(rawValue: 6)
        try #require(await world.restore() == nil)
        let setup = world.runtime.setup, frames = SettingsFrameProbe()
        let message = try #require(setup.outcome)
        #expect(message.contains("has windows now") && message.contains("of Radio.") && message.contains("couldn’t confirm"))
        let host = try SettingsSnapshotHost(WorkspaceSettingsPage(runtime: world.runtime, editor: WorkspaceSettingsEditor())
                                                .environment(\.settingsFrameProbe, frames),
                                            dark: width == 673, width: Double(width), height: 760, fitHeight: false)
        defer { host.close() }
        host.settle()
        let buttons = try #require(frames.frames["setup-buttons"])
        let pictures = try #require(frames.frames["desktop-pictures"])
        var bottom = buttons.maxY
        for index in 1...3 {
            let note = try #require(frames.frames["setup-note-\(index)"])
            #expect(note.minY >= bottom && note.maxY <= pictures.minY)
            #expect(note.width > pictures.width * 0.9)
            bottom = note.maxY
        }

        world.remove(mail)
        world.system.unreadVisibleApplicationBundles = []
        world.system.unreadApplicationsOnlyOnScreen = []
        world.system.unresolvedPickerSpaces = [:]
        try #require(await world.restore() == nil)
        host.settle()
        #expect(setup.outcome == "Setup restored on 6 desktops.")
        let refreshed = try #require(frames.frames["desktop-pictures"])
        #expect(refreshed.minY < pictures.minY)
        #expect(frames.frames["setup-buttons"]?.midY == buttons.midY)
    }

    /// A failed Restore can leave every desktop untouched for more than one reason.
    @Test(.appTestApplication, .settingsUI, arguments: [673, 791])
    func aFailedRestoreListsTheReasonsBelowTryAgain(width: Int) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.model.hasAccessibilityPermission = true
        await world.tour()
        try #require(await world.save() == nil)
        try await changeEmptyModes(in: world, on: [6, 5, 3, 4, 1])
        let mail = world.add("Mail", on: 2)
        world.system.unreadVisibleApplicationBundles = ["com.example.Radio"]
        let message = try #require(await world.restore())
        let setup = world.runtime.setup, frames = SettingsFrameProbe()
        #expect(message.hasPrefix("Nothing was restored.") && message.contains("has windows now") && message.contains("of Radio."), "\(message)")
        #expect(setup.failed == .restore && setup.problem == message)
        let host = try SettingsSnapshotHost(WorkspaceSettingsPage(runtime: world.runtime, editor: WorkspaceSettingsEditor())
                                                .environment(\.settingsFrameProbe, frames),
                                            dark: width == 673, width: Double(width), height: 760, fitHeight: false)
        defer { host.close() }
        host.settle()
        let banner = try #require(frames.frames["workspace-problem"])
        let pictures = try #require(frames.frames["desktop-pictures"])
        var bottom = banner.maxY
        for index in 1...2 {
            let note = try #require(frames.frames["setup-note-\(index)"])
            #expect(note.minY >= bottom && note.maxY <= pictures.minY)
            #expect(note.width > pictures.width * 0.9)
            bottom = note.maxY
        }

        world.remove(mail)
        world.system.unreadVisibleApplicationBundles = []
        try #require(await world.restore() == nil)
        host.settle()
        #expect(setup.problem == nil && setup.failed == nil)
        #expect(setup.outcome == "Setup restored on 6 desktops.")
        let refreshed = try #require(frames.frames["desktop-pictures"])
        #expect(refreshed.minY < banner.maxY)
    }

    /// The warning can combine a display that stayed in full screen and a desktop that macOS did not show.
    @Test(.appTestApplication) func eachRestoreFailureHasItsOwnLine() async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.add("Notes", on: 1)
        world.add("Pages", on: 2)
        world.add("Mail", on: 5)
        await world.tour()
        try #require(await world.save() == nil)
        world.closedDesktops = [2]
        world.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 9)]
        world.system.desktopObservation?.currentSpaceByDisplay[world.system.availableDisplays[1].id] = .init(rawValue: 9)
        world.staysFullScreen = true
        let message = try #require(await world.restore())
        let lines = world.runtime.setup.problemLines
        #expect(lines.contains { $0.contains("full-screen") && !$0.contains("switch") }, "\(lines)")
        #expect(lines.contains { $0.contains("switch") && !$0.contains("full-screen") }, "\(lines)")
        #expect(message == lines.joined(separator: " "))
    }

    /// Two desktops that used to be empty are now in use. A third app's window has no known desktop.
    @Test(.appTestApplication) func retryRestoresEightDesktopsAndLeavesTheTwoInUseAlone() async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.model.configuration.resultPills = .never
        world.model.hasAccessibilityPermission = true
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.system.showsEmptyDesktops = true
        for (index, display) in world.system.availableDisplays.enumerated() {
            let desktops = (index == 0 ? 1...8 : 9...10).map { NativeSpaceID(rawValue: UInt64($0)) }
            world.system.desktopObservation?.currentSpaceByDisplay[display.id] = desktops.first
            world.system.desktopObservation?.knownSpacesByDisplay[display.id] = Set(desktops)
            world.system.desktopObservation?.desktopOrder[display.id] = desktops
        }
        for space: UInt64 in [10, 9, 2, 3, 4, 5, 6, 7, 8, 1] {
            try #require(await world.go(to: space))
            await world.settle()
        }
        try #require(await world.save() == nil)
        await world.finishCommand()
        let file = world.root.appendingPathComponent("Workspaces.json")
        let saved = try Data(contentsOf: file)
        try await changeEmptyModes(in: world, on: [10, 9, 2, 4, 5, 7, 8, 1])
        let safari = world.add("Safari", on: 3)
        let notes = world.add("Notes", on: 6)
        world.edit(safari) { $0.bundleIdentifier = "com.apple.Safari" }
        world.edit(notes) { $0.bundleIdentifier = "com.apple.Notes" }
        let frames = world.frames
        world.system.unlocatedPickerBundles = ["com.example.TextEdit"]
        _ = await world.restore()
        await world.finishCommand()
        let setup = world.runtime.setup
        let first = try #require(setup.problem, Comment(rawValue: setup.outcome ?? "No result"))
        #expect(first.hasPrefix("Nothing was restored.") && first.contains("couldn’t confirm"))
        #expect(setup.failed == .restore)
        #expect(world.frames == frames && world.place(safari) == 3 && world.place(notes) == 6)
        #expect(try Data(contentsOf: file) == saved)

        // Try Again uses the same saved setup. Only the missing window information has changed.
        world.system.unlocatedPickerBundles = []
        let editor = WorkspaceSettingsEditor()
        editor.restoreSetup(revision: setup.revision) { revision in
            world.runtime.beginSetup(.restore, revision: revision, actions: { world.actions }, launcher: world.launcher)
        }
        try #require(editor.error == nil)
        await world.finishCommand()
        let result = try #require(setup.outcome)
        #expect(setup.failed == nil && setup.problem == nil)
        #expect(result.hasPrefix("Setup restored on 8 desktops."))
        #expect(result.contains("Display 1 — Desktop 3 and Display 1 — Desktop 6"))
        #expect(!result.contains("couldn’t confirm"))
        #expect(world.frames == frames && world.place(safari) == 3 && world.place(notes) == 6)
        #expect(try Data(contentsOf: file) == saved)

        world.remove(safari)
        world.remove(notes)
        await world.settle()
        try #require(await world.restore() == nil)
        await world.finishCommand()
        #expect(setup.outcome == "Setup restored on 10 desktops.")
        #expect(try Data(contentsOf: file) == saved)
    }

    @Test func dismissingASaveProblemKeepsTheOtherNotesSeparate() {
        let setup = WorkspaceSetupStatus()
        let failures = ["Desktop 2 was skipped.", "Desktop 4 was skipped."]
        let notes = ["Music was hidden.", "Notes was minimized."]
        setup.outcomeLines = ["Setup saved."] + failures + notes
        setup.problemLines = failures
        setup.failed = .save
        #expect(setup.problem == failures.joined(separator: " "))
        #expect(setup.pageOutcome == "Setup saved. Music was hidden. Notes was minimized.")
        setup.dismissProblem()
        #expect(setup.problem == nil && setup.failed == nil)
        #expect(setup.outcomeLines == ["Setup saved."] + notes)
    }

    /// On a Mac with many desktops, the pictures can fill the whole window.
    @Test(.appTestApplication, .settingsUI, arguments: ["Save", "Restore", "refused", "editor"])
    func setupErrorsStayNearTheCommandThatFailed(_ source: String) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.model.hasAccessibilityPermission = true
        await world.tour()
        let frames = SettingsFrameProbe(), editor = WorkspaceSettingsEditor()
        let host = try SettingsSnapshotHost(WorkspaceSettingsPage(runtime: world.runtime, editor: editor)
                                                .environment(\.settingsFrameProbe, frames),
                                            dark: true, width: 673, height: 760, fitHeight: false)
        defer { host.close() }
        host.settle()
        let setup = world.runtime.setup
        switch source {
        case "editor": editor.error = "The name is taken."
        case "refused": editor.saveSetup(revision: setup.revision) { _, _ in WorkspaceRuntime.busy }
        default:
            setup.problem = "The display changed."
            setup.failed = source == "Save" ? .save : .restore
        }
        host.settle()
        let problem = try #require(frames.frames["workspace-problem"])
        let pictures = try #require(frames.frames["desktop-pictures"])
        if source == "editor" {
            #expect(problem.minY >= pictures.maxY)
        } else {
            #expect(problem.maxY <= pictures.minY)
            #expect(problem.minY >= 0 && problem.maxY <= 760)
        }
    }

    /// A command replaces the hint with its progress and then with its result. The desktop pictures stay where
    /// they are, also on the narrowest page, where the hint takes two lines.
    @Test(.appTestApplication, .settingsUI, arguments: [true, false])
    func theDesktopPicturesStayWhileACommandRuns(_ saved: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 2)
        await world.tour()
        if saved { try #require(await world.save() == nil) }
        world.runtime.setup.outcome = nil
        let frames = SettingsFrameProbe()
        // The smallest Settings window with its widest sidebar leaves the page about this much.
        let host = try SettingsSnapshotHost(WorkspaceSettingsPage(runtime: world.runtime, editor: WorkspaceSettingsEditor())
                                                .environment(\.settingsFrameProbe, frames),
                                            dark: true, width: 738, height: 900, fitHeight: false)
        defer { host.close() }
        host.settle()
        let idle = try #require(frames.frames["desktop-pictures"]).minY
        world.runtime.setup.busy = true
        world.runtime.setup.progress = "Waiting for your windows to settle…"
        host.settle()
        #expect(frames.frames["desktop-pictures"]?.minY == idle)
        world.runtime.setup.busy = false
        world.runtime.setup.progress = nil
        world.runtime.setup.outcome = "Setup saved."
        host.settle()
        #expect(frames.frames["desktop-pictures"]?.minY == idle)
    }
}
