// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor struct WorkspaceSetupPageTests {
    private func draft(space: UInt64 = 1, entry: WorkspaceCatalog.Entry? = nil) -> WorkspaceContinuitySettings {
        WorkspaceContinuitySettings(
            desktop: .init(displayID: .init(rawValue: "Main"), spaceID: .init(rawValue: space)),
            entry: entry, navigation: nil, position: nil, originalPosition: nil,
            saved: entry != nil, following: false, paused: false, otherNames: ["Reading"]
        )
    }

    /// The Details button of a notice leads here. Another command can have replaced the status by then.
    @Test(.appTestApplication) func thePageKeepsWhatACommandLeftOut() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let runtime = WorkspaceRuntime(model: model)
        let shell = try ShellWindow(model: model, selection: .workspaces)
        defer { shell.close() }
        try await shell.waitFor("the page") { !shell.rows.titles.isEmpty }
        #expect(!shell.rows.titles.contains("outcome"))
        runtime.setup.outcome = "Setup restored on 2 desktops. BetterTile couldn’t open a window of Notes."
        model.statusMessage = nil
        try await shell.waitFor("the result") { shell.rows.titles.contains("outcome") }
    }

    @Test func onlyACommittedSetupClearsTheSubmittedDraft() {
        let editor = WorkspaceSettingsEditor()
        let edits = draft()
        edits.name = "  Writing "
        edits.defaultMode = .tabbed
        editor.open(edits)
        #expect(editor.canSaveSetup && editor.canSaveDefaults && !editor.canRestoreSetup)
        editor.saveSetup(revision: 4) { revision, submitted in
            #expect(revision == 4 && submitted === edits)
            return "The display changed."
        }
        #expect(editor.error == "The display changed." && editor.draft === edits)
        editor.saveSetup(revision: 4) { _, submitted in
            #expect(submitted === edits)
            return nil
        }
        #expect(editor.error == nil && editor.draft === edits)
        // The save is not committed yet. The page can read the desktop meanwhile, with a name from elsewhere.
        let earlier = draft(entry: .init(name: "Drafts"))
        editor.refreshDraft { earlier }
        #expect(editor.draft?.trimmedName == "Writing" && editor.draft?.defaultMode == .tabbed && editor.draft?.hasChanges == true)
        let entry = WorkspaceCatalog.Entry(name: "Writing", defaultMode: .tabbed)
        editor.refreshDraft { draft(space: 2, entry: entry) }
        #expect(editor.draft === earlier)
        let saved = draft(entry: entry)
        editor.refreshDraft { saved }
        #expect(editor.draft === saved && editor.canRestoreSetup && !editor.canSaveDefaults)
    }

    @Test func aNameThatCannotBeKeptStopsNoCommand() {
        let editor = WorkspaceSettingsEditor()
        // An established custom name cannot be cleared by a blank edit.
        let edits = draft(entry: .init(name: "Planning"))
        edits.defaultMode = .adaptive
        editor.open(edits)
        for name in ["", "  ", "READING", "Bad\nName"] {
            edits.name = name
            #expect(editor.canSaveSetup && editor.canRestoreSetup && !editor.canSaveDefaults)
            var submitted: [WorkspaceContinuitySettings?] = []
            editor.saveSetup(revision: 1) { submitted.append($1); return nil }
            #expect(submitted.count == 1 && submitted[0] == nil, "The save must keep the earlier name")
        }
        edits.name = "Writing"
        editor.open(draft(space: 2))
        #expect(!editor.canSaveSetup && !editor.canRestoreSetup && !editor.canSaveDefaults, "A question about the edits is open")
        editor.refreshDraft { draft() }
        #expect(editor.draft === edits && editor.pending?.desktop.spaceID.rawValue == 2)
    }

    // MARK: The page itself

    private func page(_ world: DesktopWorld, _ editor: WorkspaceSettingsEditor, _ frames: SettingsFrameProbe? = nil) throws -> SettingsSnapshotHost {
        // A test that clicks needs the whole page in the window.
        try SettingsSnapshotHost(WorkspaceSettingsPage(runtime: world.runtime, editor: editor)
                                    .environment(\.settingsFrameProbe, frames).environment(\.accessibilityEnabled, true),
                                 dark: true, width: 770, height: frames == nil ? 760 : 1500, fitHeight: false)
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private func type(_ name: String, in host: SettingsSnapshotHost) throws -> NSTextView {
        let field = try #require(views(NSTextField.self, in: host.view).first {
            ($0.placeholderAttributedString?.string ?? $0.placeholderString)?.hasPrefix("Desktop ") == true
        })
        host.window.makeFirstResponder(field)
        let text = try #require(field.currentEditor() as? NSTextView)
        text.selectAll(nil)
        if name.isEmpty { text.deleteBackward(nil) } else { text.insertText(name, replacementRange: text.selectedRange()) }
        host.settle()
        return text
    }

    /// Return, the end of the typing or another app keeps a name. There is no button for it.
    @Test(.appTestApplication, arguments: ["Return", "another field", "another app"]) func aTypedNameIsKept(_ end: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let editor = WorkspaceSettingsEditor(), host = try page(world, editor)
        defer { host.close() }
        host.settle()
        func finish(_ text: NSTextView) {
            switch end {
            case "Return": text.insertNewline(nil)
            case "another field": host.window.makeFirstResponder(nil)
            default: NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            }
            host.settle()
        }
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        finish(try type("Writing", in: host))
        #expect(world.runtime.bindings.entry(for: desktop)?.customName == "Writing" && editor.draft?.hasChanges == false)
        // Without a name the desktop shows its number again.
        finish(try type("", in: host))
        #expect(world.runtime.bindings.entry(for: desktop) != nil && world.runtime.bindings.entry(for: desktop)?.customName == nil)
        #expect(editor.draft?.hasChanges == false && editor.error == nil, "\(editor.error ?? "-")")
    }

    /// A name that another workspace has is not kept. The page says why, and the text stays.
    @Test(.appTestApplication) func aNameThatIsTakenIsNotKept() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let first = try #require(world.runtime.continuitySettings(on: world.screen.id))
        let second = try #require(world.runtime.continuitySettings(on: world.screen.id, selecting: first.desktops[1].id, in: first.navigation))
        #expect(world.runtime.saveContinuity(second, name: "Chat", defaultFile: nil) == nil)
        let editor = WorkspaceSettingsEditor(), host = try page(world, editor)
        defer { host.close() }
        host.settle()
        try type("Chat", in: host).insertNewline(nil)
        host.settle()
        #expect(editor.draft?.name == "Chat" && editor.draft?.nameProblem != nil)
        #expect(world.runtime.bindings.entry(for: first.desktop)?.customName == nil)
        // Save and Restore go on without it. The text stays, and the next name is kept. Other choices are kept too.
        editor.draft?.defaultMode = .tabbed
        editor.save(in: world.runtime)
        #expect(world.runtime.bindings.entry(for: first.desktop)?.defaultMode == .tabbed && editor.error == nil, "\(editor.error ?? "-")")
        #expect(world.runtime.bindings.entry(for: first.desktop)?.customName == nil && editor.draft?.name == "Chat")
        #expect(editor.canSaveSetup && editor.canRestoreSetup)
        #expect(await world.save() == nil)
        host.settle()
        #expect(editor.draft?.name == "Chat" && world.runtime.bindings.entry(for: first.desktop)?.customName == nil)
        #expect(await world.restore() == nil)
        host.settle()
        try type("Mail", in: host).insertNewline(nil)
        host.settle()
        #expect(world.runtime.bindings.entry(for: first.desktop)?.customName == "Mail" && editor.error == nil, "\(editor.error ?? "-")")
        // Another desktop needs no answer about such a text.
        try type("Chat", in: host)
        editor.open(try #require(world.runtime.continuitySettings(on: world.screen.id, selecting: second.desktop.spaceID)))
        #expect(editor.pending == nil && editor.draft?.desktop == second.desktop && editor.canSaveSetup)
        #expect(world.runtime.bindings.entry(for: first.desktop)?.customName == "Mail")
    }

    /// A repaired file must not discard an unfinished name or answer a pending desktop switch.
    @Test(.appTestApplication, .settingsUI) func reloadingARepairedSetupKeepsTheWorkspaceBeingEdited() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let editor = WorkspaceSettingsEditor(), frames = SettingsFrameProbe(), host = try page(world, editor, frames)
        defer { host.close() }
        host.settle()
        let draft = try #require(editor.draft)
        draft.name = "Writing"
        let second = try #require(draft.desktops.dropFirst().first)
        let other = try #require(world.runtime.continuitySettings(on: world.screen.id, selecting: second.id))
        editor.open(other)
        try #require(editor.pending != nil)
        let url = world.root.appendingPathComponent("Workspaces.json")
        let original = try Data(contentsOf: url)
        try Data("broken".utf8).write(to: url)
        try #require(world.runtime.reloadSetupIfChanged() != nil && world.runtime.setup.unreadable)
        try original.write(to: url)
        try await waitForSettingsUI("Reload after a read error", in: host.view) { frames.frames["reload-setup"] != nil }
        try click("reload-setup", frames, in: host)
        try #require(world.runtime.setup.unreadable)
        #expect(editor.draft === draft && editor.pending === other)
        editor.pending = nil
        try click("reload-setup", frames, in: host)
        #expect(!world.runtime.setup.unreadable)
        #expect(editor.draft?.desktop == draft.desktop && editor.draft?.name == "Writing" && editor.canSaveDefaults)
        #expect(try Data(contentsOf: url) == original)
    }

    /// The page says when the setup was saved, also after BetterTile opens again. Forget Setup forgets the time too.
    @Test(.appTestApplication) func thePageSaysWhenTheSetupWasSaved() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        await world.tour()
        #expect(world.runtime.setup.savedSummary == nil)
        try #require(await world.save() == nil)
        let saved = try #require(world.runtime.setup.savedSummary)
        #expect(saved.hasPrefix("Saved today at ") && saved.hasSuffix(world.runtime.setup.counts), "\(saved)")
        let next = WorkspaceRuntime(model: world.model, defaults: world.defaults, store: WorkspaceStore(url: world.root.appendingPathComponent("Workspaces.json")))
        #expect(next.setup.savedSummary == saved)
        #expect(world.runtime.setPersistence(false) && world.runtime.setup.savedAt == nil && world.runtime.setup.savedSummary == nil)
        #expect(world.defaults.object(forKey: "BetterTileSavedSetupTime") == nil)
    }

    /// An earlier save has no time.
    @Test func anOldSaveHasASummaryWithoutATime() {
        let setup = WorkspaceSetupStatus()
        setup.savedAt = .now
        #expect(setup.savedSummary == nil)
    }

    /// Before the first save, the pictures show the open windows with the icons of their apps.
    @Test(.appTestApplication) func thePicturesKnowTheAppsOfTheWindows() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        let item = try #require(world.runtime.continuitySettings(on: world.screen.id)?.desktops.first)
        #expect(Set(item.windows) == [mail, notes] && item.windows.count == item.frames.count)
        for (id, frame) in zip(item.windows, item.frames) { #expect(world.frame(id) == frame) }
        let apps = world.model.windowApps()
        #expect(apps[mail] == "com.example.Mail" && apps[notes] == "com.example.Notes")
    }

    /// The list under the selected desktop is what Restore Setup uses, not what is open now.
    @Test(.appTestApplication) func theSavedContentsComeFromTheSaveAlone() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1); world.add("Mail", on: 1)
        await world.tour()
        func contents(_ space: UInt64) throws -> WorkspaceSavedContents {
            try #require(world.runtime.continuitySettings(on: world.screen.id, selecting: .init(rawValue: space)))
                .savedContents(in: world.runtime)
        }
        #expect(try contents(1) == .nothingSaved)
        try #require(await world.save() == nil)
        world.add("Slides", on: 1)
        await world.tour()
        guard case let .windows(mode, apps, unnamed) = try contents(1) else {
            Issue.record("Desktop 1 has a save: \(try contents(1))")
            return
        }
        #expect(mode == .bento && unnamed == 0)
        #expect(apps.sorted { $0.name < $1.name } == [.init(name: "Mail", windows: 2), .init(name: "Notes")])
        #expect(try contents(2) == .empty(.bento))
        world.system.desktopObservation?.desktopOrder[world.screen.id]?.append(.init(rawValue: 5))
        world.system.desktopObservation?.knownSpacesByDisplay[world.screen.id]?.insert(.init(rawValue: 5))
        #expect(try contents(5) == .notLinked)
        // An app that is gone from this Mac is counted, and its bundle ID is not shown as a name.
        world.model.savedLayoutApplier?.application = { _ in nil }
        #expect(try contents(1) == .windows(.bento, apps: [], unnamed: 3))
    }

    // MARK: The page while something runs

    private func savedWorld(_ saved: Bool = true) async throws -> DesktopWorld {
        let world = try DesktopWorld(mode: .bento)
        world.model.hasAccessibilityPermission = true
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.add("Mail", on: 1); world.add("Notes", on: 2); world.add("Slides", on: 3)
        await world.tour()
        if saved { try #require(await world.save() == nil) }
        return world
    }
    private func firstName(_ world: DesktopWorld) -> String? {
        world.runtime.bindings.entry(for: .init(displayID: world.screen.id, spaceID: .init(rawValue: 1)))?.customName
    }

    /// Apply brings a window from another desktop. The pictures and the choices of the page stay, and show the new state.
    @Test(.appTestApplication, arguments: [true, false]) func thePageKeepsItsDesktopsAfterAnApply(_ onThePage: Bool) async throws {
        let world = try await savedWorld()
        defer { world.close() }
        var document = DesktopWorld.columns("Mail", "Notes")
        document.name = "Work"
        let file = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(document)).lastPathComponent
        world.model.savedLayoutActions.refresh()
        let now = try #require(world.runtime.continuitySettings(on: world.screen.id))
        try #require(world.runtime.saveContinuity(now, name: "", defaultFile: file) == nil)
        let editor = WorkspaceSettingsEditor(), host = try page(world, editor)
        defer { host.close() }
        host.settle()
        if onThePage { #expect(world.runtime.perform(.applyLayout, for: try #require(editor.draft)) == nil) }
        else { #expect(world.model.applySavedLayoutAction(file, display: world.screen.id)) }
        let applier = try #require(world.model.savedLayoutApplier)
        for _ in 0..<200 where applier.mustWait || applier.lastRun == nil {
            await world.system.advance(by: .milliseconds(100))
            host.settle()
        }
        host.settle()
        #expect(applier.lastRun?.layoutName == "Work" && editor.draft?.desktop.spaceID.rawValue == 1 && editor.error == nil)
    }

    /// A name belongs to the desktop for which the user typed it, whatever happens before Return.
    @Test(.appTestApplication, arguments: ["another desktop", "a new desktop", "the first save", "a restore"])
    func aNameStaysWithItsDesktop(_ meanwhile: String) async throws {
        let world = try await savedWorld(meanwhile != "the first save")
        defer { world.close() }
        let editor = WorkspaceSettingsEditor(), host = try page(world, editor)
        defer { host.close() }
        host.settle()
        let text = try type("Writing", in: host)
        switch meanwhile {
        case "another desktop":
            await world.go(to: 2)
            await world.settle(1)
        case "a new desktop":
            world.system.desktopObservation?.desktopOrder[world.screen.id]?.append(.init(rawValue: 5))
            world.system.desktopObservation?.knownSpacesByDisplay[world.screen.id]?.insert(.init(rawValue: 5))
        case "the first save": #expect(await world.save() == nil)
        default: #expect(await world.restore() == nil)
        }
        host.settle()
        text.insertNewline(nil)
        host.window.makeFirstResponder(nil)
        host.settle()
        #expect(firstName(world) == "Writing" && editor.error == nil && editor.draft?.hasChanges == false, "\(firstName(world) ?? "-") “\(editor.error ?? "-")”")
    }

    /// Return comes while a command runs. The page keeps the name when the command is over.
    @Test(.appTestApplication) func aNameTypedDuringACommandIsKeptAfterIt() async throws {
        let world = try await savedWorld()
        defer { world.close() }
        let editor = WorkspaceSettingsEditor(), host = try page(world, editor)
        defer { host.close() }
        host.settle()
        let text = try type("Writing", in: host)
        world.runtime.setup.busy = true
        text.insertNewline(nil)
        host.settle()
        #expect(firstName(world) == nil && editor.error == nil)
        world.runtime.setup.busy = false
        host.settle()
        #expect(firstName(world) == "Writing" && editor.error == nil && editor.draft?.hasChanges == false)
    }

    /// The user closes Settings while a command runs. No page is there to keep the name when the command is over.
    @Test(.appTestApplication) func aNameIsKeptWhenThePageClosesDuringACommand() async throws {
        let world = try await savedWorld()
        defer { world.close() }
        let editor = WorkspaceSettingsEditor()
        do {
            let host = try page(world, editor)
            defer { host.close() }
            host.settle()
            _ = try type("Writing", in: host)
            world.runtime.setup.busy = true
        }
        editor.keepsLater = true
        editor.keepWithoutPage(in: world.runtime)
        try await Task.sleep(for: .milliseconds(30)) // real-time: the command goes on after the page closed
        #expect(firstName(world) == nil)
        world.runtime.setup.busy = false
        for _ in 0..<150 where firstName(world) == nil {
            try await Task.sleep(for: .milliseconds(20)) // real-time: the editor looks four times a second
        }
        #expect(firstName(world) == "Writing" && editor.error == nil && !editor.keepsLater)
    }

    /// Save Setup waits for the user, who goes to another desktop. The name on the page is saved with its desktop.
    @Test(.appTestApplication) func aSaveThatWaitsKeepsTheNameOnThePage() async throws {
        let world = try await savedWorld()
        defer { world.close() }
        let edits = try #require(world.runtime.continuitySettings(on: world.screen.id))
        edits.name = "Writing"
        await world.go(to: 3)
        await world.settle(1)
        #expect(world.runtime.beginSetup(.save(edits), revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher) == nil)
        for _ in 0..<200 where world.runtime.setup.busy { await world.system.advance(by: .milliseconds(100)) }
        #expect(firstName(world) == "Writing" && world.runtime.setup.problem == nil, "\(world.runtime.setup.problem ?? "-")")
    }

    /// Return comes while the user holds a window. No notice says when the drag ends, so the page looks again by itself.
    @Test(.appTestApplication) func aNameTypedDuringADragIsKeptAfterIt() async throws {
        let world = try await savedWorld()
        defer { world.close() }
        let editor = WorkspaceSettingsEditor(), host = try page(world, editor)
        defer { host.close() }
        host.settle()
        let text = try type("Writing", in: host)
        let drag = world.model.dragSnapForTesting
        drag.setUsesSharedGestureEvents(true)
        drag.beginExposedWindowDrag(with: try #require(world.system.windows.first))
        try #require(!world.runtime.canReadDesktops)
        text.insertNewline(nil)
        host.settle()
        #expect(firstName(world) == nil && editor.error == nil)
        drag.handleSharedGestureEvent(.init(kind: .leftMouseUp, position: .init(x: 1, y: 1), button: 0, modifiers: [], timestamp: 2))
        try #require(world.runtime.canReadDesktops)
        for _ in 0..<150 where firstName(world) == nil {
            try await Task.sleep(for: .milliseconds(20)) // real-time: the page looks four times a second
            host.settle()
        }
        #expect(firstName(world) == "Writing" && editor.draft?.hasChanges == false)
    }

    // MARK: Double clicks

    private func click(_ name: String, count: Int = 1, _ frames: SettingsFrameProbe, in host: SettingsSnapshotHost) throws {
        host.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
        host.window.orderFront(nil)
        host.settle()
        let frame = try #require(frames.frames[name], "\(frames.frames.keys.sorted())")
        try performNativeMouseClick(at: host.view.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil), in: host.window, clickCount: count)
        host.settle()
    }

    /// Cancel takes the place of the button that started the command. The second click of a double click stops nothing.
    @Test(.appTestApplication, .settingsUI, arguments: [1, 2]) func aDoubleClickDoesNotCancel(_ count: Int) async throws {
        let world = try await savedWorld()
        defer { world.close() }
        let frames = SettingsFrameProbe(), host = try page(world, WorkspaceSettingsEditor(), frames)
        defer { host.close() }
        host.settle()
        // The command stays at its first pause until the click.
        var hasClicked = false
        world.onPause = { while !hasClicked { await Task.yield() } }
        #expect(world.runtime.beginSetup(.restore, revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher) == nil)
        host.settle()
        // Without a running command, Restore Setup is at this place. It would use the Mac of the test.
        try #require(world.runtime.setup.busy)
        try click("cancel-setup", count: count, frames, in: host)
        hasClicked = true
        await world.finishCommand()
        let outcome = world.runtime.setup.pageOutcome ?? world.model.statusMessage ?? "-"
        #expect(outcome.contains("cancelled") == (count == 1), "\(outcome)")
    }

    /// The first click starts Apply. The second one is no other choice and no problem.
    @Test(.appTestApplication, .settingsUI, arguments: [1, 2]) func aDoubleClickAppliesOnce(_ count: Int) async throws {
        let world = try await savedWorld()
        defer { world.close() }
        var document = DesktopWorld.columns("Mail", "Notes")
        document.name = "Work"
        let file = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(document)).lastPathComponent
        world.model.savedLayoutActions.refresh()
        let now = try #require(world.runtime.continuitySettings(on: world.screen.id))
        try #require(world.runtime.saveContinuity(now, name: "", defaultFile: file) == nil)
        let editor = WorkspaceSettingsEditor(), frames = SettingsFrameProbe(), host = try page(world, editor, frames)
        defer { host.close() }
        host.settle()
        try click("apply-layout", frames, in: host)
        try click("apply-layout", count: count, frames, in: host)
        #expect(editor.error == nil, "\(editor.error ?? "-")")
        await world.finishCommand()
        host.settle()
        #expect(world.model.savedLayoutApplier?.lastRun?.layoutName == "Work" && editor.error == nil, "\(editor.error ?? "-")")
    }

    @Test(.appTestApplication, .settingsUI, arguments: ["cancel", "apply", "moved"])
    func previewingTheLinkedLayoutLeavesTheChoiceWithTheUser(_ answer: String) async throws {
        let world = try await savedWorld()
        defer { world.close() }
        var document = DesktopWorld.columns("Mail", "Notes")
        document.name = "Editing"
        let file = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(document)).lastPathComponent
        world.model.savedLayoutActions.refresh()
        let draft = try #require(world.runtime.continuitySettings(on: world.screen.id))
        try #require(world.runtime.saveContinuity(draft, name: "Desk", defaultFile: file) == nil)
        let editor = WorkspaceSettingsEditor(), frames = SettingsFrameProbe(), host = try page(world, editor, frames)
        defer { host.close() }
        host.settle()
        let before = world.system.windows.map(\.frame)
        let visits = world.visits
        var asked = 0
        world.runtime.ask = { [unowned world] prompt in
            asked += 1
            #expect(prompt.title.contains("Editing") && prompt.action == "Apply Here")
            #expect(prompt.accessory != nil && prompt.isValid)
            #expect(world.visits == visits && world.system.windows.map(\.frame) == before)
            if answer == "moved" {
                world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 2)
            }
            return answer == "cancel" ? .alertSecondButtonReturn : .alertFirstButtonReturn
        }
        try click("preview-layout", frames, in: host)
        #expect(asked == 1, "\(editor.error ?? "")")
        await world.finishCommand()
        host.settle()
        if answer == "apply" {
            #expect(world.model.savedLayoutApplier?.lastRun?.layoutName == "Editing", "\(editor.error ?? "")")
        } else {
            #expect(world.model.savedLayoutApplier?.lastRun == nil && world.visits == visits)
            #expect(world.system.windows.map(\.frame) == before && world.newWindows.isEmpty)
            #expect((editor.error != nil) == (answer == "moved"))
        }
    }

    // MARK: Pictures and results

    /// A desktop needs a moment to settle after a switch. A click on a picture in that moment counts.
    @Test(.appTestApplication, .settingsUI) func aClickRightAfterASwitchOpensThatDesktop() async throws {
        let world = try await savedWorld()
        defer { world.close() }
        let editor = WorkspaceSettingsEditor(), frames = SettingsFrameProbe(), host = try page(world, editor, frames)
        defer { host.close() }
        host.settle()
        #expect(editor.draft?.desktop.spaceID.rawValue == 1)
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 2)
        world.model.beginActiveSpaceStabilization()
        try #require(!world.runtime.canReadDesktops)
        try click("desktop-3", frames, in: host)
        #expect(editor.draft?.desktop.spaceID.rawValue == 1, "The desktops cannot be read yet")
        await world.settle()
        try #require(world.runtime.canReadDesktops)
        host.settle()
        #expect(editor.draft?.desktop.spaceID.rawValue == 3)
        // The next refresh changes nothing.
        await world.go(to: 1)
        host.settle()
        #expect(editor.draft?.desktop.spaceID.rawValue == 3)
    }

    /// A result has no time. It stays while the page is open, and a problem stays until the next command.
    @Test(.appTestApplication, arguments: [false, true]) func aResultLeavesWithThePage(_ isProblem: Bool) async throws {
        let world = try await savedWorld()
        defer { world.close() }
        #expect(await world.restore() == nil)
        if isProblem { world.runtime.setup.problem = "The display changed." }
        try #require(world.runtime.setup.outcome != nil)
        let host = try page(world, WorkspaceSettingsEditor())
        host.settle()
        #expect(world.runtime.setup.outcome != nil)
        host.window.contentView = nil
        host.settle()
        #expect((world.runtime.setup.outcome != nil) == isProblem)
        host.close()
    }

    // MARK: One field for each desktop

    /// The user types in the field, also after a command that turned it off, and then chooses another desktop in the pictures.
    @Test(.appTestApplication) func theFieldShowsTheNameOfItsDesktop() async throws {
        let world = try await savedWorld()
        defer { world.close() }
        let editor = WorkspaceSettingsEditor(), host = try page(world, editor)
        defer { host.close() }
        host.settle()
        try type("Writing", in: host).insertNewline(nil)
        _ = try type("Writing", in: host)
        #expect(await world.save() == nil)
        host.settle()
        _ = try type("Writing", in: host)
        editor.save(in: world.runtime)
        editor.open(try #require(world.runtime.continuitySettings(on: world.screen.id, selecting: .init(rawValue: 2))))
        host.settle()
        #expect(firstName(world) == "Writing" && editor.draft?.name == "")
        let field = try #require(views(NSTextField.self, in: host.view).first {
            ($0.placeholderAttributedString?.string ?? $0.placeholderString)?.hasPrefix("Desktop ") == true
        })
        #expect(field.stringValue.isEmpty, "The field of Desktop 2 shows “\(field.stringValue)”")
    }

    /// The name of a desktop that the user removed is free again. A display that is away keeps its names.
    @Test(.appTestApplication, arguments: ["removed", "display away", "here"]) func theNameOfADesktopThatIsGone(_ how: String) async throws {
        let world = try DesktopWorld(mode: .bento, twoDisplays: how == "display away")
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let owner = try #require(world.system.availableDisplays.last).id
        let space = try #require(world.system.desktopObservation?.desktopOrder[owner]?.last)
        let old = try #require(world.runtime.continuitySettings(on: owner, selecting: space))
        #expect(world.runtime.saveContinuity(old, name: "Play", defaultFile: nil) == nil)
        switch how {
        case "removed":
            world.system.desktopObservation?.desktopOrder[owner]?.removeAll { $0 == space }
            world.system.desktopObservation?.knownSpacesByDisplay[owner]?.remove(space)
        case "display away":
            world.system.availableDisplays.removeLast()
            world.system.desktopObservation?.desktopOrder[owner] = nil
            world.system.desktopObservation?.knownSpacesByDisplay[owner] = nil
            world.system.desktopObservation?.currentSpaceByDisplay[owner] = nil
        default: break
        }
        let draft = try #require(world.runtime.continuitySettings(on: world.screen.id, selecting: .init(rawValue: 2)))
        draft.name = "play"
        guard how == "removed" else {
            #expect(draft.nameProblem == (how == "here" ? "That name is already in use." : "A desktop on a display that isn’t connected has this name."))
            return
        }
        #expect(draft.nameProblem == nil)
        draft.name = String(repeating: "a", count: 257)
        #expect(draft.nameProblem == "Choose a shorter name.")
        draft.name = "play"
        let editor = WorkspaceSettingsEditor()
        editor.replace(with: draft)
        editor.save(in: world.runtime)
        #expect(editor.error == nil, "\(editor.error ?? "-")")
        #expect(world.runtime.bindings.entry(for: draft.desktop)?.customName == "play")
        #expect(world.runtime.unpairedWorkspaces.map(\.name) == ["Play (earlier)"])
        #expect(await world.save() == nil)
    }
}
