// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication)
struct FullWorkspaceSetupTests {
    @MainActor private final class Fixture {
        let app: SavedLayoutActionFixture
        let defaults = MemoryDefaults()
        let primary = NativeSpaceID(rawValue: 1)
        let secondary = NativeSpaceID(rawValue: 2)
        let extra = NativeSpaceID(rawValue: 3)
        let firstUUID = UUID()
        let secondUUID = UUID()
        var system: FakeAppWindowSystem { app.system }
        var url: URL { app.root.appendingPathComponent("Workspaces.json") }
        var visits = [NativeSpaceID]()
        var prompts = [String](), titles = [String]()
        var answer = NSApplication.ModalResponse.alertSecondButtonReturn

        init() throws {
            app = try SavedLayoutActionFixture(system: makeManualWindowSystem(drivingPolicyDeadlines: true))
            app.model.configuration.defaultLayoutMode = .manual
            app.model.primaryButtonIsPressed = { false }
            app.model.savedLayoutApplier?.observesKeyboard = false
            system.availableDisplays[0].persistentIdentifier = firstUUID.uuidString
            system.availableDisplays[1].persistentIdentifier = secondUUID.uuidString
            system.desktopObservation?.desktopOrder = [system.mainDisplay.id: [primary], app.other.id: [secondary, extra]]
            system.desktopObservation?.knownSpacesByDisplay[app.other.id] = [secondary, extra]
        }

        func launch() -> WorkspaceRuntime {
            WorkspaceRuntime(model: app.model, defaults: defaults, store: WorkspaceStore(url: url))
        }

        func addWindow(on space: NativeSpaceID) {
            var added = system.windows[0]
            added.id = .init(rawValue: "68:2:\(space.rawValue)")
            added.processIdentifier = 68
            added.bundleIdentifier = "com.example.Notes"
            added.title = "Private title never stored"
            if space == primary {
                added.displayID = system.mainDisplay.id
                added.frame = .init(x: 90, y: 40, width: 600, height: 420)
            } else {
                added.frame = .init(x: 1300, y: 50, width: 400, height: 480)
            }
            system.windows.append(added)
            system.desktopObservation?.windowMembership[added.id] = [space]
        }

        func addApp(_ number: Int, on space: NativeSpaceID) {
            var added = system.windows[0]
            added.id = .init(rawValue: "\(70 + number):2:1")
            added.processIdentifier = Int32(70 + number)
            added.bundleIdentifier = "com.example.App\(number)"
            system.windows.append(added)
            system.desktopObservation?.windowMembership[added.id] = [space]
        }

        func session(on space: NativeSpaceID) -> LayoutSession? {
            app.model.desktopBarSessions(on: app.other.id).first { $0.nativeSpaceID == space }
        }

        /// - Parameter answers: False if BetterTile knows the window, but no app
        ///   returns it. True if only the window server knows it, as before the first visit.
        func addClosedWindow(on space: NativeSpaceID, answers: Bool = true) -> WindowID {
            let id = WindowID(rawValue: "68:2:closed")
            let membership = system.desktopObservation?.windowMembership ?? [:]
            addWindow(on: space)
            system.windows[system.windows.count - 1].id = id
            system.desktopObservation?.windowMembership = membership.merging([id: [space]]) { $1 }
            if answers { system.pickerVisitSpaces[id] = space }
            system.pickerBindingRevision = 1
            system.closedWindowsAnswer = answers
            system.keptClosedWindowIDs.insert(id)
            return id
        }

        func actions(_ runtime: WorkspaceRuntime) -> WorkspaceRestoration.Actions {
            var result = WorkspaceRestoration.Actions(runtime: runtime)
            result.inputIsQuiet = { _ in true }
            result.pause = { await Task.yield() }
            result.present = { [self] prompt in prompts.append(prompt.action); titles.append(prompt.title); return answer }
            result.visit = { [self] from, space, stamp, _ in
                #expect(system.desktopObservation?.currentSpace(on: from.displayID) == from.spaceID)
                visits.append(space)
                system.desktopObservation?.currentSpaceByDisplay[from.displayID] = space
                system.pickerVisitSpaces = system.pickerVisitSpaces.filter { $0.value != space }
                app.model.beginActiveSpaceStabilization()
                await system.advance(by: .milliseconds(350))
                guard await system.waitFor({ !self.app.model.isStabilizingSpace }),
                      let state = app.model.observeWorkspace(), let desktop = state.desktop else { return nil }
                return .init(desktop: .init(displayID: from.displayID, spaceID: space), observation: desktop,
                             generation: state.generation, inputSince: stamp)
            }
            return result
        }

        func run(_ command: WorkspaceRuntime.SetupCommand, on runtime: WorkspaceRuntime,
                 actions custom: WorkspaceRestoration.Actions? = nil,
                 launcher: any PaneApplicationLaunching = WorkspacePaneApplicationLauncher()) async throws {
            let problem = runtime.beginSetup(command, revision: runtime.setup.revision,
                                             actions: { custom ?? self.actions(runtime) }, launcher: launcher)
            try #require(problem == nil, "\(problem ?? "")")
            for _ in 0..<5000 where runtime.setup.busy { await Task.yield() }
            // Adaptive waits on the clock for the size of each window.
            if runtime.setup.busy { _ = await system.waitFor { !runtime.setup.busy } }
            try #require(!runtime.setup.busy, "Expected completion")
        }

        func save(_ runtime: WorkspaceRuntime, editing: WorkspaceContinuitySettings? = nil) async throws {
            try await run(.save(editing), on: runtime)
            try #require(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        }
    }

    /// A replacement during an app activation must stop the restore on arrival.
    @Test(arguments: [false, true])
    func restoreStopsAfterAVisitWhenTheSavedSetupChanged(replaced: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let other = f.app.other.id
        let id = f.system.windows[0].id
        f.system.desktopObservation?.windowMembership[id] = [f.extra]
        // The window on the first desktop brings that desktop back.
        f.addWindow(on: f.secondary)
        let home = f.system.windows[1]
        let source = f.launch()
        try await f.save(source)
        let saved = f.system.windows
        for i in f.system.windows.indices { f.system.windows[i].frame.origin.y += 35 }
        let atLaunch = f.system.windows
        let runtime = f.launch()

        // A valid replacement written by something other than this runtime.
        let store = WorkspaceStore(url: f.url)
        var records = store.load()
        records[0].name = "Changed setup"
        let replacement = records
        var changed = false
        f.system.frontmostOverride = home.processIdentifier
        f.system.onApplicationActivation = { pid in
            if replaced { changed = store.save(replacement) }
            f.system.frontmostOverride = pid
            f.system.desktopObservation?.currentSpaceByDisplay[other] = pid == home.processIdentifier ? f.secondary : f.extra
            f.app.model.beginActiveSpaceStabilization()
            Task { await f.system.advance(by: .milliseconds(350)) }
        }

        let launcher = Launcher()
        var entryApprovals: [Bool] = []
        var approvedAfterVisit: Bool?
        var restore = f.actions(runtime)
        restore.visit = { from, to, since, approved in
            f.visits.append(to)
            entryApprovals.append(approved())
            let arrival = await f.app.model.navigateWorkspace(from: from, to: to, started: since,
                                                             travel: .init(inputIsQuiet: { _ in true }), authorized: approved)
            approvedAfterVisit = approved()
            return arrival
        }
        try await f.run(.restore, on: runtime, actions: restore, launcher: launcher)

        #expect(f.prompts.isEmpty && launcher.attempts.isEmpty && launcher.reopens.isEmpty)
        if replaced {
            #expect(changed && !runtime.setupFileIsCurrent)
            // One activation only. No second visit or placement.
            #expect(f.system.applicationActivations == [saved[0].processIdentifier])
            #expect(f.visits == [f.extra] && entryApprovals == [true] && approvedAfterVisit == false)
            #expect(runtime.setup.problem != nil)
            #expect(f.system.frameWriteCounts.isEmpty && f.system.windows == atLaunch)
        } else {
            #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
            #expect(f.system.applicationActivations == [saved[0].processIdentifier, home.processIdentifier])
            #expect(f.visits == [f.extra, f.secondary] && entryApprovals == [true, true])
            #expect(f.system.desktopObservation?.currentSpace(on: other) == f.secondary)
            #expect(f.system.windows == saved)
        }
    }

    @Test func aFailedForgetKeepsTheOfferUntilAConfirmedForgetRemovesIt() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        runtime.setRestoreOnLaunch(false)
        let saved = try Data(contentsOf: f.url)
        try Data("different".utf8).write(to: f.url)
        #expect(!runtime.setPersistence(false))
        #expect(!runtime.setup.restoreOnLaunch && runtime.keepsWorkspaces)
        #expect(f.defaults.string(forKey: "BetterTileRestoreOnLaunch") == "off")
        try saved.write(to: f.url)
        #expect(runtime.setPersistence(false))
        #expect(f.defaults.object(forKey: "BetterTileRestoreOnLaunch") == nil)
        #expect(!runtime.keepsWorkspaces && !runtime.setup.restoreOnLaunch)
        try await f.save(runtime)
        #expect(f.launch().setup.restoreOnLaunch)
    }

    @MainActor private final class Launcher: PaneApplicationLaunching {
        var attempts = [String]()
        var processes = [String: PaneApplicationInstance]()
        var onLaunch: (String) -> Void = { _ in }
        var noLaunchReply = false
        var reopens = [String]()
        var canReopen = false
        var hidden = Set<String>()
        func isHidden(_ app: ApplicationChoice) -> Bool { hidden.contains(app.id) }
        var cancelAfterRequest = false
        func setupOpening(for app: ApplicationChoice) -> SetupAppOpening? {
            guard let instance = processes[app.id] else { return .start }
            return canReopen ? .reopen(instance) : nil
        }
        func reopen(_ app: ApplicationChoice, instance: PaneApplicationInstance,
                    activating: Bool, timeout: TimeInterval) async throws {
            #expect(!activating && timeout > 0)
            #expect(instance == processes[app.id])
            reopens.append(app.id)
            if cancelAfterRequest { throw CancellationError() }
            onLaunch(app.id)
        }
        func runningApplicationBundleIdentifiers() -> Set<String> { Set(processes.keys) }
        func runningInstances(of app: ApplicationChoice) -> [PaneApplicationInstance] {
            processes[app.id].map { [$0] } ?? []
        }
        func isAlive(_ process: PaneApplicationInstance, of app: ApplicationChoice) -> Bool {
            processes[app.id] == process
        }
        func launch(_ app: ApplicationChoice) async throws -> PaneApplicationInstance {
            attempts.append(app.id)
            if noLaunchReply {
                _ = try await ApplicationReopenCompletion.open(timeout: 10, wait: { _ in }) { _ in }
            }
            let process = PaneApplicationInstance(processIdentifier: app.id == "com.example.Test" ? 42 : 68,
                                                  launchDate: Date(timeIntervalSinceReferenceDate: 12))
            processes[app.id] = process
            onLaunch(app.id)
            return process
        }
    }

    @Test(arguments: ["both", "failed visit", "cancel", "empty start"])
    func restoreOfTwoInactiveDesktopsComesHomeOnEachDisplay(_ event: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let main = f.system.mainDisplay.id
        let other = f.app.other.id
        let fourth = NativeSpaceID(rawValue: 4)
        f.system.desktopObservation?.desktopOrder[main] = [f.primary, fourth]
        f.system.desktopObservation?.knownSpacesByDisplay[main] = [f.primary, fourth]
        f.addWindow(on: f.primary)
        f.system.desktopObservation?.windowMembership[f.system.windows[0].id] = [f.extra]
        f.system.desktopObservation?.windowMembership[f.system.windows[1].id] = [fourth]
        let runtime = f.launch()
        try await f.save(runtime)
        try #require(f.visits.isEmpty)
        var actions = f.actions(runtime)
        let visit = actions.visit
        actions.visit = { from, to, since, approved in
            if from.displayID == other {
                if event == "failed visit" { return nil }
                if event == "cancel" { runtime.cancelSetup(); return nil }
            }
            // No app can show the first desktop again.
            if event == "empty start", to == f.primary { return nil }
            return await visit(from, to, since, approved)
        }
        try await f.run(.restore, on: runtime, actions: actions)
        if event == "empty start" {
            #expect(f.visits == [fourth, f.extra, f.secondary])
            #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
            #expect(f.system.desktopObservation?.currentSpaceByDisplay == [main: fourth, other: f.secondary])
            #expect(f.app.model.statusMessage?.contains("couldn’t return to Display 1 — Desktop 1, where you started") == true,
                    "\(f.app.model.statusMessage ?? "")")
            return
        }
        let finished = event == "both"
        #expect((runtime.setup.problem == nil) == finished, "\(runtime.setup.problem ?? "")")
        #expect(f.visits == (finished ? [fourth, f.primary, f.extra, f.secondary] : [fourth, f.primary]))
        if event == "cancel" {
            #expect(runtime.setup.problem?.hasPrefix("Restore cancelled.") == true)
            let notice = WorkspaceSettingsPage.notice(runtime.setup.problem ?? "", after: runtime.setup.failed)
            #expect(notice.kind == .warning && notice.title == "Restore cancelled" && notice.message?.contains("cancelled") != true, "Escape is no failure")
        }
        #expect(f.system.desktopObservation?.currentSpaceByDisplay == [main: f.primary, other: f.secondary])
        #expect(f.prompts.isEmpty)
    }

    /// A dialog runs its own event loop, so a restore can end while it is open.
    @Test func switchingReturnsAfterARestoreEndsUnderADialog() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let runtime = f.launch()
        try await f.save(runtime)
        var actions = f.actions(runtime)
        let visit = actions.visit
        var held: CheckedContinuation<Void, Never>?
        actions.visit = { from, to, since, approved in
            if to == f.extra { await withCheckedContinuation { held = $0 } }
            return await visit(from, to, since, approved)
        }
        runtime.presentDialog = { _ in
            held?.resume()
            for _ in 0..<5000 where runtime.setup.busy { RunLoop.main.run(mode: .default, before: .distantPast) }
            return .cancel
        }
        try #require(runtime.beginSetup(.restore, revision: runtime.setup.revision, actions: { actions }) == nil)
        for _ in 0..<5000 where held == nil { await Task.yield() }
        try #require(held != nil)
        await withCheckedContinuation { closed in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    _ = runtime.present(WorkspacePrompt("Remove?", detail: "", icon: "trash", action: "Remove"))
                }
                closed.resume()
            }
        }
        try #require(!runtime.setup.busy)
        try await f.save(runtime)
    }

    @Test(arguments: ["delayed", "no window", "no reply", "changed file", "edited before launch"])
    func reopensOnlyTheSavedAppsAndStaysUntilTheirWindowsAreReady(_ condition: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let original = f.system.windows
        try await f.save(f.launch())
        if condition == "edited before launch" {
            let store = WorkspaceStore(url: f.url)
            var changed = store.load()
            let index = try #require(changed.firstIndex { $0.checkpoint != nil })
            changed[index].checkpoint?.slots[0].prefer = [.app("com.example.Other")]
            try #require(store.save(changed))
        }
        let runtime = f.launch()
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let root = f.app.root
        f.app.model.savedLayoutApplier?.application = { bundle in
            ApplicationChoice(bundleIdentifier: bundle, name: bundle, url: root.appendingPathComponent("\(bundle).app"))
        }
        let launcher = Launcher()
        launcher.noLaunchReply = condition == "no reply"
        var pending: String?
        var samples = 0
        var actions = f.actions(runtime)
        let visit = actions.visit
        actions.visit = { from, to, since, approved in
            #expect(pending == nil)
            let arrival = await visit(from, to, since, approved)
            if condition == "changed file", launcher.attempts.count == 1 {
                try? Data("external change".utf8).write(to: f.url)
            }
            return arrival
        }
        runtime.canStepToDesktop = { _ in true }
        launcher.onLaunch = { bundle in
            #expect(pending == nil)
            pending = bundle
            samples = 0
        }
        actions.pause = {
            guard let bundle = pending else { return }
            let target = bundle == "com.example.Test" ? f.secondary : f.extra
            #expect(f.system.desktopObservation?.currentSpace(on: f.app.other.id) == target)
            #expect(runtime.setup.progress == "Opening \(bundle)…")
            samples += 1
            if samples == 2, condition != "no window", var window = original.first(where: { $0.bundleIdentifier == bundle }) {
                window.frame.origin.y += 50
                f.system.windows.append(window)
                f.system.desktopObservation?.windowMembership[window.id] = [target]
            }
            if samples == 3 { pending = nil }
        }
        try await f.run(.restore, on: runtime, actions: actions, launcher: launcher)
        switch condition {
        case "delayed":
            #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
            #expect(Set(launcher.attempts) == ["com.example.Test", "com.example.Notes"] && launcher.attempts.count == 2)
            #expect(f.prompts.isEmpty && pending == nil)
            #expect(f.system.windows.sorted { $0.id < $1.id } == original.sorted { $0.id < $1.id })
            #expect(f.system.desktopObservation?.currentSpace(on: f.app.other.id) == f.secondary)
        case "edited before launch":
            #expect(launcher.attempts.isEmpty && f.prompts == ["Restore"])
            #expect(f.titles == ["Restore these desktops?"], "The question at launch has other words.")
            #expect(f.visits.isEmpty && f.system.frameWriteCounts.isEmpty)
        case "no window":
            // One app without a window does not keep the others closed.
            #expect(launcher.attempts.count == 2 && f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty)
            #expect(runtime.setup.problem == "No windows were restored. BetterTile couldn’t open windows of com.example.Test and com.example.Notes.",
                    "\(runtime.setup.problem ?? "")")
            #expect(f.system.desktopObservation?.currentSpace(on: f.app.other.id) == f.secondary, "Back where it started")
        case "no reply":
            let setupLauncher = try #require(f.app.model.setupApplicationLauncher as? WorkspacePaneApplicationLauncher)
            #expect(setupLauncher.launchTimeout == 10)
            #expect(launcher.attempts.count == 2 && Set(launcher.attempts).count == 2 && launcher.reopens.isEmpty)
            #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty)
            let message = try #require(runtime.setup.problem)
            #expect(message.contains("com.example.Test") && message.contains("com.example.Notes"))
            #expect(message.contains("may still open"), "\(message)")
            #expect(f.system.desktopObservation?.currentSpace(on: f.app.other.id) == f.secondary)
        default:
            #expect(runtime.setup.problem != nil)
            #expect(launcher.attempts == ["com.example.Notes"])
            #expect(f.system.frameWriteCounts.keys.allSatisfy { id in f.system.windows.first { $0.id == id }?.bundleIdentifier == "com.example.Notes" })
            #expect(f.prompts.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aFailedReloadKeepsTheLaunchChoiceRevocable(turnOff: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        let saved = try Data(contentsOf: f.url)
        try Data("incomplete".utf8).write(to: f.url)
        #expect(runtime.reloadSetupIfChanged() != nil)
        #expect(runtime.setup.unreadable && runtime.setup.restoreOnLaunch)
        if turnOff { runtime.setRestoreOnLaunch(false) }
        try saved.write(to: f.url)
        #expect(runtime.reloadSetupIfChanged() == nil)
        #expect(!runtime.setup.unreadable)
        let expected = !turnOff
        #expect(runtime.setup.restoreOnLaunch == expected)
        #expect(f.launch().setup.restoreOnLaunch == expected)
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty && f.visits.isEmpty)
    }

    /// No save replaces a file that BetterTile cannot read. After the user moves it, a new setup can start.
    @Test(arguments: [false, true]) func anUnreadableFileIsOnlyMovedByTheUser(forgotten: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let damaged = Data("incomplete".utf8), kept = f.app.root.appendingPathComponent("Kept.json")
        try await f.save(f.launch())
        try damaged.write(to: f.url)
        if forgotten { f.defaults.removeObject(forKey: "BetterTileKeepWorkspaces") }
        let runtime = f.launch()
        #expect(runtime.reloadSetupIfChanged() != nil && runtime.setup.unreadable)
        #expect(runtime.saveCurrentSetup(revision: runtime.setup.revision, editing: nil)?.contains("couldn’t read") == true)
        #expect(!runtime.setup.busy && !runtime.saveWorkspaces() || forgotten)
        #expect(try Data(contentsOf: f.url) == damaged)
        try FileManager.default.moveItem(at: f.url, to: kept)
        #expect(runtime.reloadSetupIfChanged() == nil && !runtime.setup.unreadable)
        try await f.save(runtime)
        #expect(!WorkspaceStore(url: f.url).load().isEmpty && f.prompts.isEmpty)
        #expect(try Data(contentsOf: kept) == damaged)
    }

    @Test func reloadAcceptsOnlyValidFilesAndInvalidatesOlderMenuCommands() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        let revision = runtime.setup.revision
        let file = try Data(contentsOf: f.url)
        let summary = runtime.setup.summary
        try Data("broken".utf8).write(to: f.url)
        #expect(runtime.reloadSetupIfChanged() != nil)
        #expect(runtime.setup.summary == summary && runtime.setup.revision == revision)
        #expect(runtime.restoreSetup(revision: revision) != nil)
        try file.write(to: f.url)
        let other = WorkspaceStore(url: f.url)
        var records = other.load()
        let index = try #require(records.firstIndex { $0.checkpoint != nil })
        records[index].name = "From disk"
        try #require(other.save(records))
        #expect(runtime.reloadSetupIfChanged() == nil)
        #expect(runtime.restoreSetup(revision: revision) != nil)
        let edit = try #require(runtime.continuitySettings(on: f.app.other.id))
        #expect(edit.name == "From disk")
        #expect(runtime.savedDesktop(edit.desktop)?.document == records[index].checkpoint)
        #expect(f.visits.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func savingOverTheLastPopulatedDesktopNeedsAnExplicitChoice() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        let before = try Data(contentsOf: f.url)
        f.system.windows.removeAll()
        f.system.desktopObservation?.windowMembership = [:]
        try await f.run(.save(nil), on: runtime)
        #expect(f.prompts == ["Save Empty Setup"])
        #expect(try Data(contentsOf: f.url) == before)
        var accepted = f.actions(runtime)
        accepted.present = { _ in .alertFirstButtonReturn }
        try await f.run(.save(nil), on: runtime, actions: accepted)
        #expect(runtime.setup.problem == nil)
        #expect(WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).isEmpty)
    }

    @Test func aSetupThatChangesDuringTheWindowReadStopsTheRestore() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        f.system.windows[0].frame.origin.y += 35
        let moved = f.system.windows
        var changed = false
        defer { f.system.onVisibleWindowSweep = nil }
        f.system.onVisibleWindowSweep = { _ in
            guard !changed else { return }
            do {
                try Data("external change".utf8).write(to: f.url, options: .atomic)
                changed = true
            } catch { Issue.record(error) }
        }
        try await f.run(.restore, on: runtime)
        #expect(changed && !runtime.setupFileIsCurrent)
        #expect(runtime.setup.problem != nil)
        #expect(f.system.windows == moved && f.system.frameWriteCounts.isEmpty && f.visits.isEmpty)
    }

    @Test func restoreAppliesSavedModesToEmptyDesktopsWithoutChangingTheirDefaults() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let display = f.system.mainDisplay.id
        let edit = try #require(runtime.continuitySettings(on: display))
        edit.name = "Browse"
        edit.defaultMode = .adaptive
        try await f.save(runtime, editing: edit)
        f.app.model.applyStartingMode(.bento)
        #expect(f.app.model.activeMode(for: display) == .bento)
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(runtime.setup.outcome == "Setup restored on 3 desktops.", "\(runtime.setup.outcome ?? "")")
        #expect(f.app.model.activeMode(for: display) == .manual)
        let inactive = f.app.model.desktopBarSessions(on: f.app.other.id).first { $0.nativeSpaceID == f.extra }
        #expect(inactive?.mode == .manual)
        let saved = try #require(runtime.continuitySettings(on: display))
        #expect(saved.defaultMode == .adaptive)
        #expect(runtime.perform(.useMode, for: saved) == nil)
        #expect(f.app.model.activeMode(for: display) == .bento)
        #expect(f.system.frameWriteCounts.isEmpty && f.visits.isEmpty && f.prompts.isEmpty)
    }

    /// An app that did not answer can have a window on any desktop. A window that
    /// the read missed on screen can only be on a desktop that shows.
    @Test(arguments: ["no answer", "no desktop", "missed on screen", "excluded app"])
    func anIncompleteReadKeepsTheModeOfAnEmptyDesktop(read: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let unread = f.system.windows[0]
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let runtime = f.launch()
        try await f.save(runtime)
        f.app.model.applyStartingMode(.bento)
        switch read {
        case "no answer": f.system.unreadVisibleApplicationBundles = ["com.example.Radio"]
        case "missed on screen":
            f.system.windows = [unread]
            f.system.offscreenWindowIDs = [unread.id]
            f.system.omittedButOnScreenWindowIDs = [unread.id]
        default: f.system.unlocatedPickerBundles = ["com.example.Radio"]
        }
        if read == "excluded app" { f.app.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Radio") }
        try await f.run(.restore, on: runtime)
        let all = "BetterTile couldn’t confirm that Display 1 — Desktop 1, Display 2 — Desktop 1, and Display 2 — Desktop 2 are empty, "
            + "so it didn’t restore their modes."
        let status = switch read {
        case "missed on screen": "Setup restored on 1 desktop. BetterTile couldn’t confirm that Display 1 — Desktop 1 and Display 2 — Desktop 1 "
            + "are empty, so it didn’t restore their modes."
        case "excluded app": "Setup restored on 3 desktops."
        default: "Nothing was restored. " + all
        }
        #expect(f.app.model.statusMessage == status, "\(f.app.model.statusMessage ?? "")")
        // "Only problems" hides a success pill.
        let kind: ResultPillFeedback.Kind = switch read {
        case "missed on screen": .warning
        case "excluded app": .success
        default: .failure
        }
        #expect(f.app.model.lastActionFeedback?.kind == kind)
        #expect(f.app.model.activeMode(for: f.system.mainDisplay.id) == (read == "excluded app" ? .manual : .bento))
        #expect(f.session(on: f.extra)?.mode == (read == "excluded app" || read == "missed on screen" ? .manual : nil))
    }

    @Test func anUnvisitedEmptyDesktopUsesItsOwnDefaultWithoutWaiting() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let runtime = f.launch()
        let settings = try #require(runtime.continuitySettings(on: f.app.other.id, selecting: f.extra))
        settings.defaultMode = .adaptive
        try #require(runtime.saveContinuity(settings, name: "Focus", defaultFile: nil) == nil)
        try await f.save(runtime)
        try #require(f.session(on: f.extra) == nil && f.app.model.configuration.defaultLayoutMode == .manual)
        let record = try #require(WorkspaceStore(url: f.url).load().first { $0.reservation?.position == 2 })
        try #require(record.setupMode == .adaptive && record.defaultMode == .adaptive)
        f.system.unresolvedPickerSpaces[.init(rawValue: "missing")] = f.extra
        var actions = f.actions(runtime)
        actions.wait = { _ in Issue.record("A matching mode needs no pause") }
        try await f.run(.restore, on: runtime, actions: actions)
        #expect(runtime.setup.outcome == "Setup restored on 3 desktops.")
        #expect(f.session(on: f.extra) == nil && f.visits.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    /// All three desktops need a mode change. The last window read is
    /// incomplete just as Restore finishes returning to the starting desktop.
    @Test(arguments: ["answers", "window opens", "still missing", "cancel", "user returns", "display removed"])
    func oneRecheckForAllEmptyDesktops(_ event: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let window = f.system.windows[0]
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let runtime = f.launch()
        try await f.save(runtime)
        let original = try Data(contentsOf: f.url)
        f.app.model.applyStartingMode(.bento)
        f.system.unlocatedPickerBundles = ["com.example.Reader"]
        var waits = [Duration]()
        var actions = f.actions(runtime)
        actions.inputIsQuiet = { _ in event != "user returns" || waits.isEmpty }
        actions.wait = { delay in
            waits.append(delay)
            if event != "still missing" { f.system.unlocatedPickerBundles = [] }
            if event == "window opens" {
                f.system.windows = [window]
                f.system.desktopObservation?.windowMembership[window.id] = [f.secondary]
            }
            if event == "cancel" { runtime.cancelSetup() }
            if event == "display removed" { f.system.availableDisplays.removeLast() }
            await Task.yield()
        }
        try await f.run(.restore, on: runtime, actions: actions)
        #expect(waits.count == 1 && waits.allSatisfy { $0 > .zero && $0 <= .milliseconds(100) })
        let changed = event == "answers" || event == "window opens"
        #expect(f.app.model.activeMode(for: f.system.mainDisplay.id) == (changed ? .manual : .bento))
        #expect(f.app.model.activeMode(for: f.app.other.id) == (event == "answers" ? .manual : .bento))
        #expect(f.session(on: f.extra)?.mode == (changed ? .manual : nil))
        switch event {
        case "answers": #expect(runtime.setup.outcome == "Setup restored on 3 desktops.")
        case "window opens":
            #expect(runtime.setup.outcome?.contains("Display 2 — Desktop 1 was saved empty but has windows now") == true)
            #expect(f.system.windows == [window])
        case "cancel": #expect(runtime.setup.problem?.hasPrefix("Restore cancelled.") == true)
        case "display removed": #expect(runtime.setup.problem?.contains("a display was connected or disconnected") == true)
        default: #expect(runtime.setup.problem?.contains("couldn’t confirm") == true)
        }
        #expect(f.system.frameWriteCounts.isEmpty && f.visits.isEmpty && f.prompts.isEmpty)
        #expect(try Data(contentsOf: f.url) == original)
    }

    @Test(arguments: [false, true])
    func aLongRestoreMessageKeepsNamesAndGroupsConsecutiveDesktopNumbers(named: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let display = f.system.mainDisplay.id
        let eight = [f.primary] + (4...10).map { NativeSpaceID(rawValue: UInt64($0)) }
        f.system.desktopObservation?.desktopOrder[display] = eight
        f.system.desktopObservation?.knownSpacesByDisplay[display] = Set(eight)
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let runtime = f.launch()
        let edit = try #require(runtime.continuitySettings(on: display))
        if named { edit.name = "Research" }
        try await f.save(runtime, editing: named ? edit : nil)
        // The warning applies only when Restore still needs to change the mode.
        f.app.model.applyStartingMode(.bento)
        f.system.unlocatedPickerBundles = ["com.example.Radio"]
        try await f.run(.restore, on: runtime)
        let names = named
            ? "Display 1 — Research · Desktop 1, Display 1 — Desktops 2–8, and Display 2 — Desktops 1–2"
            : "Display 1 — Desktops 1–8 and Display 2 — Desktops 1–2"
        let expected = "Nothing was restored. BetterTile couldn’t confirm that \(names) are empty, so it didn’t restore their modes."
        #expect(runtime.setup.problem == expected, "\(runtime.setup.problem ?? "")")
    }

    @Test(arguments: ["missing", "incomplete", "shared"])
    func anUnknownDesktopOrderKeepsTheModeOfAnEmptyDesktop(order: String) throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let runtime = f.launch()
        let desktop = SavedLayoutDesktop(displayID: f.system.mainDisplay.id, spaceID: f.primary)
        switch order {
        case "incomplete":
            f.system.desktopObservation?.desktopOrder[desktop.displayID] = [f.extra]
        case "shared":
            f.system.desktopObservation?.knownSpacesByDisplay[f.app.other.id]?.insert(f.primary)
        default:
            f.system.desktopObservation?.desktopOrder = [:]
        }
        let checked = runtime.restoreEmptyDesktops([desktop: .adaptive])
        #expect(checked.restored.isEmpty)
        #expect(checked.gone.isEmpty)
        #expect(f.app.model.activeMode(for: desktop.displayID) != .bento)
    }

    @Test func theAppDefaultLeavesAnExplicitWorkspaceModeAloneEvenWhenItWasTheOldDefault() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        let edit = try #require(runtime.continuitySettings(on: f.app.other.id))
        edit.name = "Writing"
        edit.defaultMode = .manual
        try await f.save(runtime, editing: edit)
        f.app.model.applyStartingMode(.bento)
        #expect(f.app.model.configuration.defaultLayoutMode == .bento)
        #expect(f.app.model.activeMode(for: f.app.other.id) == .manual)
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: [true, false])
    func openingANewWindowOnASavedEmptyDesktopDoesNotMoveItOrApplyItsOldMode(knowsDesktop: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        f.addWindow(on: f.primary)
        let newWindow = f.system.windows[1]
        if !knowsDesktop { f.system.desktopObservation?.windowMembership[newWindow.id] = nil }
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.system.windows[1] == newWindow && f.system.frameWriteCounts[newWindow.id] == nil)
        let note = knowsDesktop
            ? "Display 1 — Desktop 1 was saved empty but has windows now, so BetterTile didn’t restore its mode."
            : "BetterTile couldn’t confirm that Display 1 — Desktop 1 is empty, so it didn’t restore its mode."
        #expect(runtime.setup.outcome == "Setup restored on 2 desktops. " + note, "\(runtime.setup.outcome ?? "")")
        #expect(f.app.model.lastActionFeedback?.kind == (knowsDesktop ? .success : .warning))
    }

    @Test func theFirstSessionUsesTheSavedModeBeforeAnyAppDefaultCanMoveWindows() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        let edit = try #require(runtime.continuitySettings(on: f.app.other.id))
        edit.name = "Writing"
        edit.defaultMode = .adaptive
        try await f.save(runtime, editing: edit)
        f.system.permission = false
        var launched: WorkspaceRuntime?
        let fresh = makeOffscreenModel(store: .init(fileURL: f.app.root.appendingPathComponent("fresh.json")),
                                       system: f.system, prepareWorkspaces: {
            launched = WorkspaceRuntime(model: $0, defaults: f.defaults, store: WorkspaceStore(url: f.url))
        })
        defer { fresh.shutdown() }
        #expect(fresh.configuration.defaultLayoutMode == .manual)
        f.system.permission = true
        #expect(fresh.refreshPermission())
        #expect(fresh.workspaceRuntime === launched && launched != nil)
        #expect(fresh.startingMode(on: f.app.other.id, observation: f.system.desktopObservation) == .bento)
        #expect(fresh.activeMode(for: f.app.other.id) == .bento)
    }

    @Test(arguments: [false, true])
    func aFailedFirstReadOfAVisibleAppCannotReplaceAGoodSetup(excluded: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.secondary)
        let runtime = f.launch()
        try await f.save(runtime)
        let before = try Data(contentsOf: f.url)
        let missing = f.system.windows.removeLast()
        let bundle = try #require(missing.bundleIdentifier)
        f.system.desktopObservation?.windowMembership[missing.id] = nil
        f.system.unreadVisibleApplicationBundles = [bundle]
        if excluded { f.app.model.configuration.applicationRules.set(.ignoreEverywhere, for: bundle) }
        try await f.run(.save(nil), on: runtime)
        if excluded {
            #expect(runtime.setup.problem == nil)
            #expect(runtime.setup.summary?.contains("1 window") == true)
        } else {
            #expect(runtime.setup.problem?.contains("couldn’t read all windows of com.example.Notes.") == true, "\(runtime.setup.problem ?? "")")
            #expect(try Data(contentsOf: f.url) == before)
            #expect(f.prompts.isEmpty && f.visits.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func missingMembershipOnAPopulatedRemoteDesktopCannotReplaceASave(excluded: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        var second = try #require(f.system.windows.last)
        second.id = .init(rawValue: "69:2:3")
        second.processIdentifier = 69
        second.bundleIdentifier = "com.example.Editor"
        second.frame.origin.y += 35
        f.system.windows.append(second)
        f.system.desktopObservation?.windowMembership[second.id] = [f.extra]
        let runtime = f.launch()
        try await f.save(runtime)
        let original = try Data(contentsOf: f.url)
        f.system.windows.removeLast()
        f.system.desktopObservation?.windowMembership[second.id] = nil
        f.system.unlocatedPickerBundles = ["com.example.Editor"]
        if excluded { f.app.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Editor") }
        try await f.run(.save(nil), on: runtime)
        if excluded {
            #expect(runtime.setup.problem == nil)
        } else {
            #expect(runtime.setup.problem?.contains("couldn’t read all windows of com.example.Editor.") == true, "\(runtime.setup.problem ?? "")")
            #expect(try Data(contentsOf: f.url) == original)
        }
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty && f.visits == (excluded ? [] : [f.extra, f.secondary, f.extra, f.secondary]),
                "The app gets a second chance")
    }

    /// An app can keep a window that the user closed. From another desktop it
    /// looks open, and it is gone when a save visits its desktop.
    @Test(arguments: [true, false], [true, false])
    func aSaveLeavesOutAClosedWindowThatItsAppKeeps(besideAnOpenWindow: Bool, answers: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let closed = f.addClosedWindow(on: f.extra, answers: answers)
        if besideAnOpenWindow {
            f.addWindow(on: f.extra)
            f.system.pickerVisitSpaces[try #require(f.system.windows.last).id] = f.extra
        }
        let runtime = f.launch()
        try await f.save(runtime)
        #expect(f.visits == [f.extra, f.secondary])
        #expect(f.system.closedWindowIDs == [closed])
        let saved = WorkspaceStore(url: f.url).load().compactMap(\.checkpoint)
        #expect(saved.count == (besideAnOpenWindow ? 2 : 1) && saved.allSatisfy { $0.slots.count == 1 })
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty)
        // The visit answered it. The next save stays where it is.
        f.visits = []
        f.system.pickerVisitSpaces = [:]
        try await f.save(runtime)
        #expect(f.visits.isEmpty)
    }

    /// BetterTile knows this window and its app still answers for it, so a
    /// save could take it without a visit.
    @Test(arguments: [true, false]) func aKnownWindowThatLookedClosedNeedsAVisit(isClosed: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let id = try #require(f.system.windows.last).id
        let runtime = f.launch()
        try await f.save(runtime)
        #expect(f.visits.isEmpty, "The control needs no visit")
        f.system.suspectedClosedWindowIDs = [id]
        if isClosed { f.system.keptClosedWindowIDs = [id] }
        var actions = f.actions(runtime)
        actions.present = { _ in .alertFirstButtonReturn } // The desktop is empty now. Replace its windows.
        try await f.run(.save(nil), on: runtime, actions: actions)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(Array(f.visits.prefix(2)) == [f.extra, f.secondary])
        let saved = WorkspaceStore(url: f.url).load().compactMap(\.checkpoint)
        #expect(saved.count == (isClosed ? 1 : 2), "Only a visit leaves the window out")
    }

    /// Known, on another desktop and still without an answer after a visit there.
    @Test(arguments: [true, false]) func aWindowThatNoAppReportsStopsNothing(saving: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let runtime = f.launch()
        try await f.save(runtime)
        f.visits = []
        f.system.desktopObservation?.windowMembership[.init(rawValue: "68:2:silent")] = [f.extra]
        try await f.run(saving ? .save(nil) : .restore, on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).count == 2)
        #expect(f.visits == [f.extra, f.secondary] && f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: [true, false]) func aClosedWindowThatItsAppKeepsIsNotAnExtraWindow(answers: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let runtime = f.launch()
        try await f.save(runtime)
        f.visits = []
        let closed = f.addClosedWindow(on: f.extra, answers: answers)
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.system.closedWindowIDs == [closed])
        #expect(f.visits.first == f.extra && f.visits.last == f.secondary && f.prompts.isEmpty)
    }

    /// A window without a clear place is named, and the others are saved.
    @Test(arguments: ["no desktop", "other display"]) func aSaveNamesAWindowWithoutADesktop(_ state: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.secondary)
        let runtime = f.launch()
        let id = f.system.windows[1].id
        if state == "no desktop" { f.system.desktopObservation?.windowMembership[id] = [] }
        else { f.system.windows[1].displayID = f.system.mainDisplay.id }
        try await f.run(.save(nil), on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.app.model.statusMessage?.contains("couldn’t tell the desktop of a window of com.example.Notes") == true,
                "\(f.app.model.statusMessage ?? "")")
        #expect(f.visits.isEmpty && WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).map(\.slots.count) == [1])
    }

    /// A small settings window or a seventh window floats beside the panes. It belongs to the setup.
    @Test(arguments: [LayoutMode.bento, .tabbed], [true, false])
    func aFloatingWindowIsSavedAndRestoredInItsMode(_ mode: LayoutMode, besideAPane: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.secondary)
        let slots = f.system.windows.enumerated().map { SavedLayoutSlot(id: "slot-\($0 + 1)", bundleID: $1.bundleIdentifier ?? "") }
        var layout = SavedLayoutDocument(name: "Floats", mode: mode, layout: .empty, slots: slots)
        if mode == .tabbed {
            layout.layout = .group("group-1")
            layout.groups = [.init(id: "group-1", slots: besideAPane ? ["slot-1"] : [], selected: besideAPane ? "slot-1" : nil)]
        } else if besideAPane { layout.layout = .slot("slot-1") }
        for slot in slots.dropFirst(besideAPane ? 1 : 0) {
            layout.floats.append(.init(slot: slot.id, rect: .init(x: 0.2, y: 0.1, width: 0.3, height: 0.5)))
        }
        let applier = try #require(f.app.model.savedLayoutApplier)
        applier.start(layout, displayID: f.app.other.id)
        try #require(await f.system.waitFor { applier.lastRun != nil && !applier.isBusy })
        try #require(applier.lastRun?.result.unplaced == 0, "\(applier.message ?? "")")
        try await expectFloats(layout.floats.count, in: mode, f)
    }

    /// Adaptive has six panes. It floats the seventh window itself, and takes it in when a pane closes.
    @Test func aWindowThatAdaptiveFloatsItselfIsSavedAndRestored() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        for number in 1...6 { f.addApp(number, on: f.secondary) }
        f.app.model.applyStartingMode(.bento)
        try await expectFloats(1, in: .bento, f)
        let session = try #require(f.session(on: f.secondary))
        let float = try #require(session.automaticallyFloatingWindowIDs.first, "Restore made it a float of the user")
        let closing = try #require(f.system.windows.first { $0.id != float })
        f.system.windows.removeAll { $0.id == closing.id }
        f.system.desktopObservation?.windowMembership[closing.id] = nil
        f.system.eventHandler?(.init(kind: .destroyed, windowID: closing.id, processIdentifier: closing.processIdentifier))
        #expect(await f.system.waitFor { f.session(on: f.secondary)?.bentoState.root?.contains(windowID: float) == true })
    }

    /// After a relaunch of the apps, every window has a new identity. The seventh
    /// one still takes a pane when one is free, and a float that fits stays a float.
    @Test(arguments: [7, 2]) func aFloatKeepsItsReasonAfterTheAppsRelaunch(_ count: Int) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        for number in 1..<count { f.addApp(number, on: f.secondary) }
        if count == 7 { f.app.model.applyStartingMode(.bento) } else {
            var layout = SavedLayoutDocument(name: "Float", mode: .bento, layout: .slot("slot-1"), slots: [
                .init(id: "slot-1", bundleID: f.system.windows[0].bundleIdentifier!), .init(id: "slot-2", bundleID: "com.example.App1")
            ])
            layout.floats = [.init(slot: "slot-2", rect: .init(x: 0.2, y: 0.1, width: 0.3, height: 0.5))]
            let applier = try #require(f.app.model.savedLayoutApplier)
            applier.start(layout, displayID: f.app.other.id)
            try #require(await f.system.waitFor { applier.lastRun != nil && !applier.isBusy })
        }
        await f.system.advance(by: .milliseconds(700))
        let runtime = f.launch()
        try await f.save(runtime)
        let old = f.system.windows
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        for window in old { f.system.eventHandler?(.init(kind: .destroyed, windowID: window.id, processIdentifier: window.processIdentifier)) }
        await f.system.advance(by: .seconds(2))
        for var window in old {
            window.id = .init(rawValue: window.id.rawValue + "1")
            window.processIdentifier += 500
            f.system.windows.append(window)
            f.system.desktopObservation?.windowMembership[window.id] = [f.secondary]
        }
        await f.system.advance(by: .seconds(2))
        var actions = f.actions(runtime)
        actions.pause = { await f.system.advance(by: .milliseconds(350)) }
        try await f.run(.restore, on: runtime, actions: actions)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        let session = try #require(f.session(on: f.secondary))
        #expect(session.bentoState.floatingWindowIDs.count == 1 && session.bentoState.root?.windowIDs.count == count - 1)
        #expect(session.automaticallyFloatingWindowIDs == (count == 7 ? session.bentoState.floatingWindowIDs : []))
    }

    /// Adaptive has no pane for a window that is alone, and never one for a window
    /// with a fixed size. Most desktops look like this, and nothing on them needs arranging.
    @Test(arguments: [LayoutMode.bento, .tabbed],
          ["alone", "alone, resized", "beside a fixed size", "only a fixed size", "two and a fixed size"].flatMap { [($0, true), ($0, false)] })
    func ordinaryDesktopsSaveAndRestoreEveryWindow(_ mode: LayoutMode, desktop: (windows: String, needsVisit: Bool)) async throws {
        let (windows, needsVisit) = desktop
        let f = try Fixture()
        defer { f.app.close() }
        let space = needsVisit ? f.extra : f.secondary
        if needsVisit { f.addApp(1, on: space) }
        else { f.system.windows[0].bundleIdentifier = "com.example.App1" }
        let first = f.system.windows.count - 1
        if windows.hasPrefix("two") { f.addApp(2, on: space) }
        if windows.contains("beside") || windows.hasPrefix("two") { f.addApp(3, on: space) }
        if windows.contains("fixed") {
            let last = f.system.windows.count - 1
            f.system.windows[last].constraints.isResizable = false
            f.system.windows[last].frame = .init(x: 1300, y: 90, width: 230, height: 408)
        }
        let ids = Set(f.system.windows[first...].map(\.id))
        f.addWindow(on: f.primary) // A window on the other display never counts here.
        if needsVisit {
            for id in ids { f.system.pickerVisitSpaces[id] = space }
            f.system.pickerBindingRevision = 1
        }
        f.app.model.applyStartingMode(mode)
        await f.system.advance(by: .milliseconds(700))
        if windows == "alone, resized", !needsVisit {
            f.system.windows[first].frame = .init(x: 1250, y: 120, width: 500, height: 420)
            f.system.eventHandler?(.init(kind: .resized, windowID: f.system.windows[first].id, processIdentifier: 42))
            await f.system.advance(by: .milliseconds(700))
        }
        let runtime = f.launch()
        // Adaptive arranges a desktop on arrival. A pause takes the time that it takes in the app.
        var actions = f.actions(runtime)
        var pauses = 0
        actions.pause = { pauses += 1; await f.system.advance(by: .milliseconds(350)) }
        try await f.run(.save(nil), on: runtime, actions: actions)
        #expect(runtime.setup.problem == nil && pauses < 10, "\(runtime.setup.problem ?? "") \(pauses)")
        #expect(f.visits == (needsVisit ? [f.extra, f.secondary] : []))
        func saved() -> [SavedLayoutDocument] {
            WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).filter { $0.slots.contains { $0.prefer.first == .app("com.example.App1") } }
        }
        let checkpoint = try #require(saved().first)
        #expect(checkpoint.mode == mode && checkpoint.slots.count == ids.count)
        let places = f.system.windows.filter { ids.contains($0.id) }.map(\.frame)
        for index in f.system.windows.indices where ids.contains(f.system.windows[index].id) {
            f.system.windows[index].frame.origin.x += 35
        }
        for _ in 0..<2 {
            try await f.run(.restore, on: runtime, actions: actions)
            #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
            await f.system.advance(by: .seconds(2))
            #expect(f.system.windows.filter { ids.contains($0.id) }.map(\.frame) == places)
            #expect(f.session(on: space)?.mode == mode && f.prompts.isEmpty)
        }
        try await f.run(.save(nil), on: runtime, actions: actions)
        #expect(saved() == [checkpoint], "A restored setup saves the same way")
        guard mode == .bento, !needsVisit, windows.hasPrefix("alone") || windows.contains("beside") else { return }
        // The next window still makes panes for both.
        f.addApp(4, on: space)
        let next = try #require(f.system.windows.last)
        #expect(f.session(on: space)?.bentoState == BentoLayoutState(metrics: .init(paneGap: f.app.model.paneGapForLayout)))
        f.system.eventHandler?(.init(kind: .created, windowID: next.id, processIdentifier: next.processIdentifier))
        #expect(await f.system.waitFor { f.session(on: space)?.bentoState.root?.windowIDs.count == 2 })
    }

    /// Adaptive fills the display again when one of two windows closes. A desktop
    /// that was in Tabbed before must not save an empty half beside that window.
    @Test(arguments: ["kept", "gone", "minimized"], [false, true])
    func aClosedNeighbourLeavesNoEmptyHalf(_ how: String, wasTabbed: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.system.windows[0].bundleIdentifier = "com.example.App1"
        f.addApp(2, on: f.secondary)
        let area = f.app.other.visibleFrame
        for (index, x) in [0.0, 0.5].enumerated() {
            f.system.windows[index].frame = .init(x: area.minX + x * area.size.width, y: area.minY, width: area.size.width / 2, height: area.size.height)
        }
        for mode in wasTabbed ? [LayoutMode.bento, .tabbed, .manual, .bento] : [.bento] {
            f.app.model.setActiveMode(mode, on: f.app.other.id)
            await f.system.advance(by: .milliseconds(1500))
        }
        try #require(f.session(on: f.secondary)?.bentoState.root?.windowIDs.count == 2)
        let runtime = f.launch()
        var actions = f.actions(runtime)
        actions.pause = { await f.system.advance(by: .milliseconds(350)) }
        func close(_ index: Int) async {
            let closed = f.system.windows[index]
            switch how {
            case "kept": f.system.keptClosedWindowIDs.insert(closed.id)
            case "minimized": f.system.windows[index].isMinimized = true
            default: f.system.windows.remove(at: index)
            }
            if how == "gone" { f.system.desktopObservation?.windowMembership[closed.id] = nil }
            f.system.eventHandler?(.init(kind: how == "minimized" ? .minimized : .destroyed, windowID: closed.id, processIdentifier: closed.processIdentifier))
            await f.system.advance(by: .seconds(4))
        }
        await close(1)
        let lone = f.system.windows[0]
        #expect(lone.frame.approximatelyEquals(area, tolerance: 2))
        let applier = try #require(f.app.model.savedLayoutApplier)
        let document = try SavedLayoutQuickCapture.document(from: applier.captureSetup(displayID: f.app.other.id), existingNames: [])
        #expect(document.mode == .bento && document.slots.count == 1 && document.floats.isEmpty)
        #expect(document.layout == .slot(document.slots[0].id), "One pane: \(String(describing: document.layout))")
        #expect(document.paneGap == f.app.model.paneGapForLayout)
        try await f.run(.save(nil), on: runtime, actions: actions)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        f.system.windows[0].frame.origin.x += 40
        try await f.run(.restore, on: runtime, actions: actions)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.system.windows[0].frame == lone.frame, "The window fills the display again")
        await close(0)
        #expect(throws: SavedLayoutQuickCapture.NothingToSave.self, "An empty desktop holds no layout") {
            try SavedLayoutQuickCapture.document(from: applier.captureSetup(displayID: f.app.other.id), existingNames: [])
        }
    }

    /// A desktop that did not show since BetterTile started has no mode yet. Its
    /// default starts on the first visit, so a save must not record Manual for it.
    @Test(arguments: ["app default", "workspace default", "Manual"]) func aDesktopThatNeverShowedIsSavedInItsMode(_ source: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        for number in 1...2 { f.addApp(number, on: f.extra) }
        if source == "app default" { f.app.model.applyStartingMode(.bento) }
        await f.system.advance(by: .milliseconds(700))
        let runtime = f.launch()
        try #require(f.session(on: f.extra) == nil)
        if source == "workspace default" {
            let settings = try #require(runtime.continuitySettings(on: f.app.other.id, selecting: f.extra))
            settings.name = "Focus"
            settings.defaultMode = .adaptive
            #expect(runtime.saveContinuity(settings, name: "Focus", defaultFile: nil) == nil)
        }
        var actions = f.actions(runtime)
        actions.pause = { await f.system.advance(by: .milliseconds(350)) }
        try await f.run(.save(nil), on: runtime, actions: actions)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        let saved = WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).first { $0.slots.count == 2 }
        #expect(saved?.mode == (source == "Manual" ? .manual : .bento))
        #expect(f.visits == (source == "Manual" ? [] : [f.extra, f.secondary]))
    }

    /// A user who does not stop keeps the Mac, and learns why nothing more happened.
    @Test(arguments: [true, false]) func aClickDuringSetupIsNamedAsTheReason(saving: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let runtime = f.launch()
        try await f.save(runtime)
        f.system.pickerVisitSpaces[f.system.windows[1].id] = f.extra
        f.system.pickerBindingRevision = 1
        f.system.windows[1].frame.origin.x += 30
        var clicked = false
        var actions = f.actions(runtime)
        actions.inputIsQuiet = { _ in !clicked }
        let visit = actions.visit
        actions.visit = { from, to, since, approved in
            let result = await visit(from, to, since, approved)
            clicked = true
            return result
        }
        try await f.run(saving ? .save(nil) : .restore, on: runtime, actions: actions)
        let problem = try #require(runtime.setup.problem)
        #expect(problem.hasPrefix("\(saving ? "Save" : "Restore") stopped because the Mac stayed in use."), "\(problem)")
        #expect(f.visits == [f.extra], "It never works against the user")
    }

    private func expectFloats(_ count: Int, in mode: LayoutMode, _ f: Fixture) async throws {
        await f.system.advance(by: .milliseconds(700))
        try #require(await f.system.waitFor { f.app.model.canRememberWorkspaceChanges })
        func floating() -> Set<WindowID> {
            let session = f.session(on: f.secondary)
            #expect(session?.mode == mode)
            return (session?.bentoState.floatingWindowIDs ?? []).union(session?.tabbedState?.floatingWindowIDs ?? [])
                .union(session?.automaticallyFloatingWindowIDs ?? [])
        }
        let floats = floating()
        try #require(floats.count == count)
        let runtime = f.launch()
        try await f.save(runtime)
        let saved = WorkspaceStore(url: f.url).load().compactMap(\.checkpoint)
        #expect(saved.map(\.mode) == [mode] && saved.map(\.slots.count) == [f.system.windows.count] && saved.map(\.floats.count) == [count])
        let index = try #require(f.system.windows.firstIndex { floats.contains($0.id) })
        let place = f.system.windows[index].frame
        f.system.windows[index].frame.origin.x += 60
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.system.windows[index].frame == place && floating() == floats)
        #expect(f.prompts.isEmpty && f.visits.isEmpty)
        try await f.save(runtime)
        #expect(WorkspaceStore(url: f.url).load().compactMap(\.checkpoint) == saved, "A restored setup saves the same way")
    }

    /// Closing the only window of an app and restoring is the first thing to try.
    @Test(arguments: [true, false]) func restoreReopensAnAppWhoseWindowWasClosedButKept(answers: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let window = try #require(f.system.windows.last)
        let bundle = try #require(window.bundleIdentifier)
        let runtime = f.launch()
        try await f.save(runtime)
        f.system.keptClosedWindowIDs = [window.id]
        f.system.closedWindowsAnswer = answers
        let root = f.app.root
        f.app.model.savedLayoutApplier?.application = { id in
            ApplicationChoice(bundleIdentifier: id, name: "Notes", url: root.appendingPathComponent("Notes.app"))
        }
        let launcher = Launcher()
        launcher.canReopen = true
        launcher.processes[bundle] = .init(processIdentifier: window.processIdentifier,
                                           launchDate: Date(timeIntervalSinceReferenceDate: 9))
        launcher.onLaunch = { _ in
            var next = window
            next.id = .init(rawValue: "68:2:reopened")
            f.system.windows.append(next)
            f.system.desktopObservation?.windowMembership[next.id] = [f.extra]
        }
        var actions = f.actions(runtime)
        try await f.run(.restore, on: runtime, actions: actions, launcher: launcher)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(launcher.reopens == [bundle] && launcher.attempts.isEmpty && f.prompts.isEmpty)
    }

    @Test func aStoppedSaveNamesItselfAndKeepsTheFirstSaveQuiet() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        let topology = f.system.desktopObservation
        f.system.desktopObservation?.windowMembership = [:]
        try await f.run(.save(nil), on: runtime)
        #expect(runtime.setup.failed == .save)
        #expect(runtime.setup.problem?.contains("last save") == false, "Nothing was saved before")
        f.system.desktopObservation = topology
        try await f.save(runtime)
        #expect(runtime.setup.failed == nil)
        f.system.desktopObservation?.windowMembership = [:]
        try await f.run(.save(nil), on: runtime)
        #expect(runtime.setup.problem?.hasSuffix("Your last save is unchanged.") == true)
        let notice = WorkspaceSettingsPage.notice(runtime.setup.problem ?? "", after: .save)
        #expect(notice.kind == .problem && notice.title == "Couldn’t finish saving your setup" && notice.message == runtime.setup.problem)
        runtime.setup.problem = "Another problem"
        #expect(runtime.setup.failed == nil, "Try Again belongs to one problem only")
    }

    @Test func setupWaitsForInputBeforeAnyVisitOrStateChange() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        var actions = f.actions(runtime)
        actions.inputIsQuiet = { _ in false }
        try await f.run(.save(nil), on: runtime, actions: actions)
        #expect(runtime.setup.problem?.contains("Nothing was changed.") == true)
        #expect(!runtime.setup.busy && f.visits.isEmpty && f.prompts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.url.path))
    }

    /// Something that Restore leaves alone on one display does not stop the other display.
    @Test(arguments: ["extra", "excluded"]) func whatOneDisplayLeavesOutDoesNotStopTheOther(_ condition: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let original = f.system.windows[0]
        let runtime = f.launch()
        try await f.save(runtime)
        f.system.windows[0].frame.origin.x += 80
        var notes = f.system.windows[1]
        let bundle = try #require(notes.bundleIdentifier)
        if condition == "extra" {
            notes.id = .init(rawValue: "68:2:4")
            f.system.windows.append(notes)
            f.system.desktopObservation?.windowMembership[notes.id] = [f.primary]
        } else {
            f.system.windows.removeLast()
            f.system.desktopObservation?.windowMembership[notes.id] = nil
            f.app.model.configuration.applicationRules.set(.ignoreEverywhere, for: bundle)
        }
        let launcher = Launcher()
        try await f.run(.restore, on: runtime, launcher: launcher)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.app.model.statusMessage?.contains("off in Per-App Rules") == (condition == "excluded"))
        #expect(launcher.attempts.isEmpty && launcher.reopens.isEmpty && f.prompts.isEmpty)
        #expect(f.system.windows[0] == original && f.system.frameWriteCounts[notes.id] == nil)
    }

    /// A window that went to another display comes back. A window belongs to the desktop that its display shows.
    @Test(arguments: [true, false]) func aWindowComesBackFromAnotherDisplay(_ fromAnInactiveDesktop: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let notes = f.system.windows[1]
        let runtime = f.launch()
        try await f.save(runtime)
        f.system.windows[1].displayID = f.app.other.id
        f.system.windows[1].frame = .init(x: 1250, y: 90, width: 500, height: 400)
        f.system.desktopObservation?.windowMembership[notes.id] = [fromAnInactiveDesktop ? f.extra : f.secondary]
        f.system.frameReadbackTransform = { id, frame in
            guard id == notes.id, let screen = f.system.availableDisplays.first(where: { ($0.frame.intersection(frame)?.area ?? 0) > frame.area / 2 })
            else { return frame }
            let shown = f.system.desktopObservation?.currentSpace(on: screen.id)
            f.system.desktopObservation?.windowMembership[id] = shown.map { [$0] }
            return frame
        }
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.app.model.statusMessage?.contains("couldn’t") == false, "\(f.app.model.statusMessage ?? "")")
        #expect(f.system.windows[1] == notes && f.system.desktopObservation?.windowMembership[notes.id] == [f.primary])
        #expect(f.system.desktopObservation?.currentSpaceByDisplay == [f.system.mainDisplay.id: f.primary, f.app.other.id: f.secondary])
    }

    @Test func anUnnamedDesktopCanKeepItsOwnStartingMode() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        let draft = try #require(runtime.continuitySettings(on: f.app.other.id))
        draft.defaultMode = .adaptive
        let editor = WorkspaceSettingsEditor()
        editor.open(draft)
        try #require(editor.canSaveDefaults)
        editor.save(in: runtime)
        #expect(editor.error == nil && editor.saved)
        let saved = try #require(editor.draft)
        #expect(saved.name.isEmpty && saved.defaultMode == .adaptive && !saved.hasChanges)
        try await f.save(runtime)
        let restarted = f.launch()
        let latest = try #require(restarted.continuitySettings(on: f.app.other.id))
        #expect(latest.entry?.usesDesktopNumber == true && latest.name.isEmpty)
        #expect(latest.defaultMode == .adaptive && latest.desktops.allSatisfy { $0.name == nil })
        #expect(f.visits.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func aClearedDesktopIsSavedAsItIs() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let runtime = f.launch()
        try await f.save(runtime)
        let removed = f.system.windows.removeLast()
        f.system.desktopObservation?.windowMembership[removed.id] = nil
        f.answer = .alertFirstButtonReturn
        try await f.run(.save(nil), on: runtime)
        #expect(f.prompts == ["Replace Saved Setup"] && runtime.setup.problem == nil)
        #expect(WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).count == 1)
    }

    @Test func unapprovedNonemptyDataIsNeverOverwrittenByAnInitialSave() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        try await f.save(f.launch())
        let original = try Data(contentsOf: f.url)
        let noConsent = WorkspaceRuntime(model: f.app.model, defaults: MemoryDefaults(), store: WorkspaceStore(url: f.url))
        #expect(noConsent.setup.summary == nil)
        let issue = noConsent.beginSetup(.save(nil), revision: noConsent.setup.revision, actions: { f.actions(noConsent) })
        #expect(issue != nil && !noConsent.setup.busy)
        #expect(try Data(contentsOf: f.url) == original)
    }

    @Test(arguments: [ApplicationRule.excludeFromBento, .ignoreEverywhere])
    func exclusionsSurviveSavingMatchingAndPlacement(_ rule: ApplicationRule) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.secondary)
        f.app.model.configuration.applicationRules.set(rule, for: "com.example.Notes")
        let runtime = f.launch()
        let original = f.system.windows[0]
        let excluded = f.system.windows[1]
        try await f.save(runtime)
        #expect(WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).flatMap(\.slots).count == 1)
        f.system.windows[0].frame.origin.y += 110
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.system.windows[0] == original)
        #expect(f.system.windows[1] == excluded && f.system.frameWriteCounts[excluded.id] == nil)
        #expect(f.visits.isEmpty && f.prompts.isEmpty)
    }

    @Test func aReturningDisplayUsesItsWorkspaceDefaultOnItsFirstRefresh() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        let id = f.app.other.id
        let edit = try #require(runtime.continuitySettings(on: id))
        edit.defaultMode = .adaptive
        try await f.save(runtime, editing: edit)
        let screens = f.system.availableDisplays
        let topology = f.system.desktopObservation
        let windows = f.system.windows
        f.system.availableDisplays.removeAll { $0.id == id }
        f.system.windows = []
        let main = f.system.mainDisplay.id
        f.system.desktopObservation = .init(currentSpaceByDisplay: [main: f.primary],
            knownSpacesByDisplay: [main: [f.primary]], windowMembership: [:])
        f.system.desktopObservation?.desktopOrder = [main: [f.primary]]
        var loaded: WorkspaceRuntime?
        let fresh = makeOffscreenModel(store: .init(fileURL: f.app.root.appendingPathComponent("fresh.json")),
                                       system: f.system, prepareWorkspaces: {
            loaded = WorkspaceRuntime(model: $0, defaults: f.defaults, store: WorkspaceStore(url: f.url))
        })
        defer { fresh.shutdown() }
        let desktop = SavedLayoutDesktop(displayID: id, spaceID: f.secondary)
        #expect(loaded?.bindings.entry(for: desktop) == nil)
        #expect(fresh.configuration.defaultLayoutMode == .manual)
        f.system.availableDisplays = screens
        f.system.windows = windows
        f.system.desktopObservation = topology
        fresh.scheduleDisplayRefresh()
        try #require(fresh.isHoldingDisplayChange)
        await f.system.advance(by: .seconds(6))
        try #require(await f.system.waitFor { !fresh.isHoldingDisplayChange })
        #expect(loaded?.bindings.entry(for: desktop)?.defaultMode == .adaptive)
        #expect(fresh.activeMode(for: id) == .bento)
    }

    @Test func doneOnANewDesktopKeepsItsDefaultsWithoutSavingItsWindows() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        let added = NativeSpaceID(rawValue: 99)
        let display = f.app.other.id
        f.system.desktopObservation?.desktopOrder[display]?.append(added)
        f.system.desktopObservation?.knownSpacesByDisplay[display]?.insert(added)
        let edit = try #require(runtime.continuitySettings(on: display, selecting: added))
        edit.name = "Sketching"
        edit.defaultMode = .tabbed
        let editor = WorkspaceSettingsEditor()
        editor.open(edit)
        editor.save(in: runtime)
        try #require(editor.saved && editor.error == nil)
        let reopened = f.launch()
        let draft = try #require(reopened.continuitySettings(on: display, selecting: added))
        #expect(draft.name == "Sketching" && draft.defaultMode == .tabbed)
        #expect(reopened.savedDesktop(draft.desktop) == nil)
        try await f.save(reopened)
        let saved = WorkspaceStore(url: f.url).load()
        #expect(saved.count == 4 && saved.filter { $0.name == "Sketching" }.count == 1)
        #expect(saved.first { $0.name == "Sketching" }?.setupMode != nil)
    }

    @Test func explicitReloadRecoversAValidFileAfterPreferencesAreReset() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        try await f.save(f.launch())
        let original = try Data(contentsOf: f.url)
        let reset = MemoryDefaults()
        func launch() -> WorkspaceRuntime {
            WorkspaceRuntime(model: f.app.model, defaults: reset, store: WorkspaceStore(url: f.url))
        }
        let fresh = launch()
        #expect(fresh.setup.summary == nil && !fresh.keepsWorkspaces)
        #expect(fresh.setup.problem?.contains("Reload") == true)
        #expect(fresh.reloadSetupIfChanged() == nil)
        #expect(fresh.setup.summary != nil && fresh.keepsWorkspaces && fresh.setup.restoreOnLaunch)
        #expect(launch().setup.summary != nil)
        #expect(try Data(contentsOf: f.url) == original)
        #expect(f.visits.isEmpty && f.prompts.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func aMissingMiddleDesktopCannotStealTheSurvivingDesktopOrBlockOtherDisplays() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let other = f.app.other.id
        let middle = NativeSpaceID(rawValue: 4)
        f.system.desktopObservation?.desktopOrder[other] = [f.secondary, middle, f.extra]
        f.system.desktopObservation?.knownSpacesByDisplay[other] = [f.secondary, middle, f.extra]
        let runtime = f.launch()
        let middleDraft = try #require(runtime.continuitySettings(on: other, selecting: middle))
        middleDraft.name = "Missing"
        try await f.save(runtime, editing: middleDraft)
        let original = f.system.windows
        let survivor = SavedLayoutDesktop(displayID: other, spaceID: f.extra)
        let lastID = try #require(runtime.bindings.entry(for: survivor)?.id)
        let lost = try #require(runtime.bindings.entry(for: .init(displayID: other, spaceID: middle))?.id)
        f.system.desktopObservation?.desktopOrder[other] = [f.secondary, f.extra]
        f.system.desktopObservation?.knownSpacesByDisplay[other] = [f.secondary, f.extra]
        for index in f.system.windows.indices { f.system.windows[index].frame.origin.y += 20 }
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem == nil && f.app.model.statusMessage?.contains("Missing stays saved.") == true)
        #expect(runtime.bindings.desktop(for: lost) == nil)
        #expect(runtime.bindings.desktop(for: lastID) == survivor)
        #expect(f.system.windows == original)
        try await f.save(runtime)
        let next = f.launch()
        let last = try #require(next.continuitySettings(on: other, selecting: f.extra))
        #expect(last.entry?.id == lastID && next.bindings.desktop(for: lost) == nil)
        #expect(next.unpairedWorkspaces.contains { $0.id == lost })
        let detached = try #require(WorkspaceStore(url: f.url).load().first { $0.id == lost.rawValue })
        #expect(detached.setupMode == nil && detached.reservation == nil && detached.checkpoint == nil)
        try await f.run(.restore, on: next)
        #expect(next.setup.problem == nil)
    }

    @Test(arguments: ["missing", "recovered", "new identity", "interrupted", "empty start"])
    func aFailedSupplementalReadCannotEraseASavedDesktop(_ result: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let runtime = f.launch()
        try await f.save(runtime)
        var remote = f.system.windows.removeLast()
        let id = remote.id
        f.system.desktopObservation?.windowMembership[id] = nil
        f.system.unresolvedPickerSpaces[id] = f.extra
        f.system.pickerBindingRevision = 2
        if result == "empty start" {
            let local = f.system.windows.removeLast()
            f.system.desktopObservation?.windowMembership[local.id] = nil
        }
        var actions = f.actions(runtime)
        let visit = actions.visit
        actions.visit = { here, next, stamp, approved in
            if result == "interrupted" { return nil }
            if next == f.extra {
                f.system.unresolvedPickerSpaces = [:]
                if result == "new identity" { remote.id = .init(rawValue: "68:2:new") }
                if result != "missing" {
                    remote.frame.origin.y += 10
                    f.system.windows.append(remote)
                    f.system.desktopObservation?.windowMembership[remote.id] = [next]
                }
            }
            return await visit(here, next, stamp, approved)
        }
        f.answer = .alertFirstButtonReturn
        try await f.run(.save(nil), on: runtime, actions: actions)
        if ["recovered", "new identity", "missing"].contains(result) {
            #expect(runtime.setup.problem == nil)
            #expect(f.visits == [f.extra, f.secondary])
            // The visit shows that the window is closed.
            #expect(WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).count == (result == "missing" ? 1 : 2))
        } else {
            #expect(runtime.setup.problem?.contains("Desktop 2 isn’t saved.") == true, "\(runtime.setup.problem ?? "")")
            let kept = WorkspaceStore(url: f.url).load().compactMap(\.checkpoint)
            #expect(kept.contains { $0.slots.map(\.prefer) == [[.app("com.example.Notes")]] })
            if result == "interrupted" { #expect(kept.count == 2) }
        }
        if result == "empty start" { #expect(f.visits.isEmpty, "A save must not leave a desktop it cannot return to") }
        #expect(f.system.frameWriteCounts.isEmpty)
        // One desktop lost its window for certain. The one that could not be read keeps it.
        #expect(f.prompts == (["missing", "empty start"].contains(result) ? ["Replace Saved Setup"] : []))
    }

    /// A save visits a desktop that it could not read. From an empty desktop,
    /// only a desktop shortcut brings the user back.
    @Test(arguments: [true, false], [true, false])
    func aSaveLeavesAnEmptyDesktopOnlyWithAShortcutBack(isOn: Bool, hasShortcut: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let local = f.system.windows.removeFirst()
        f.system.desktopObservation?.windowMembership[local.id] = nil
        // An unread window makes the save visit its desktop.
        f.system.pickerVisitSpaces[f.system.windows[0].id] = f.extra
        f.system.pickerBindingRevision = 1
        let runtime = f.launch()
        runtime.setDesktopShortcuts(isOn)
        var routes: [DesktopRoute] = []
        runtime.canStepToDesktop = { routes.append($0); return hasShortcut }
        try await f.run(.save(nil), on: runtime)
        let returns = isOn && hasShortcut
        #expect(f.visits == (returns ? [f.extra, f.secondary] : []))
        #expect((runtime.setup.problem == nil) == returns, "\(runtime.setup.problem ?? "")")
        #expect(routes.allSatisfy { $0.origin.spaceID == f.extra && $0.destination == f.secondary } && routes.isEmpty == !isOn)
    }

    /// With that macOS setting off, a window at home does not bring its desktop back.
    @Test(arguments: [true, false]) func aWindowIsAWayBackOnlyWhenMacOSFollowsItsApp(_ follows: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        f.system.pickerVisitSpaces[f.system.windows[1].id] = f.extra
        f.system.pickerBindingRevision = 1
        let runtime = f.launch()
        runtime.readFollowsApplications = { follows }
        runtime.canStepToDesktop = { _ in false }
        try await f.run(.save(nil), on: runtime)
        #expect(f.visits.isEmpty == !follows && (runtime.setup.problem == nil) == follows, "\(runtime.setup.problem ?? "")")
        // The window is there, so "no window" would be wrong advice.
        if !follows { #expect(runtime.setup.problem?.contains("There is no way back from there.") == true) }
    }

    /// "Use desktop shortcuts" also stops visits. A running save is not one.
    @Test func turningOffDesktopShortcutsLeavesARunningSaveAlone() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        f.system.pickerVisitSpaces[f.system.windows[1].id] = f.extra
        f.system.pickerBindingRevision = 1
        let runtime = f.launch()
        var actions = f.actions(runtime)
        let visit = actions.visit
        actions.visit = { from, space, stamp, allowed in
            runtime.setDesktopShortcuts(false)
            return await visit(from, space, stamp, allowed)
        }
        try await f.run(.save(nil), on: runtime, actions: actions)
        #expect(!f.visits.isEmpty && runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(runtime.setup.summary != nil && !runtime.switching.desktopShortcuts)
    }

    @Test func oneActionSavesBothDisplaysAndALaterClickRestoresWithoutDialogs() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let original = f.system.windows
        let runtime = f.launch()
        let edit = try #require(runtime.continuitySettings(on: f.app.other.id))
        edit.name = "Writing"
        edit.defaultMode = .adaptive
        edit.defaultFile = f.app.url.lastPathComponent
        let stale = runtime.setup.revision
        try await f.save(runtime, editing: edit)
        #expect(f.visits.isEmpty && f.prompts.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(runtime.setup.summary == "Saved on this Mac · 2 displays · 3 desktops · 2 windows")
        #expect(runtime.restoreSetup(revision: stale) != nil)
        let records = WorkspaceStore(url: f.url).load()
        #expect(records.count == 3)
        #expect(Set(records.compactMap(\.reservation)).count == 3)
        let named = try #require(records.first(where: { $0.name == "Writing" }))
        #expect(named.defaultMode == .adaptive && named.setupMode == .manual)
        #expect(named.defaultLayoutFile == f.app.url.lastPathComponent)
        #expect(records.filter { $0.checkpoint == nil && $0.setupMode != nil }.count == 1)
        let json = try String(contentsOf: f.url, encoding: .utf8)
        #expect(!json.contains("Private title") && !json.contains("68:2:") && !json.contains("spaceID"))
        let restarted = f.launch()
        #expect(restarted.setup.restoreOnLaunch && restarted.setup.summary == runtime.setup.summary)
        for index in f.system.windows.indices { f.system.windows[index].frame.origin.y += 90 }
        try await f.run(.restore, on: restarted)
        #expect(restarted.setup.problem == nil, "\(restarted.setup.problem ?? "")")
        #expect(f.system.windows == original)
        #expect(f.prompts.isEmpty && f.visits.isEmpty)
        #expect(f.system.frameWriteCounts.count == 2)
        #expect(try String(contentsOf: f.url, encoding: .utf8) == json)
        #expect(restarted.setPersistence(false))
        #expect(f.launch().setup.summary == nil)
        #expect(WorkspaceStore(url: f.url).load().isEmpty)
        #expect(!restarted.setup.restoreOnLaunch)
    }

    @Test(arguments: ["changed", "missing", "interrupted", "unknown", "write conflict"])
    func incompleteSaveKeepsTheLastGoodSetup(_ change: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        let revision = runtime.setup.revision
        let original = try Data(contentsOf: f.url)
        let edited = try #require(runtime.continuitySettings(on: f.app.other.id))
        edited.name = "Changed name"
        var actions = f.actions(runtime)
        actions.pause = {
            switch change {
            case "changed": f.system.desktopObservation?.desktopOrder[f.app.other.id] = [f.extra, f.secondary]
            case "missing": f.system.availableDisplays = Array(f.system.availableDisplays.prefix(1))
            case "interrupted": runtime.cancelSetup()
            case "unknown": f.system.desktopObservation?.windowMembership = [:]
            default: try Data("external change".utf8).write(to: f.url)
            }
        }
        try await f.run(.save(edited), on: runtime, actions: actions)
        #expect(runtime.setup.revision == revision && runtime.setup.problem != nil)
        #expect(!runtime.bindings.catalog.entries.contains(where: { $0.name == "Changed name" }))
        #expect(try Data(contentsOf: f.url) == (change == "write conflict" ? Data("external change".utf8) : original))
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test func aFileReplacedBeforeAVisitStopsTheSave() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        f.system.pickerVisitSpaces[f.system.windows[1].id] = f.extra
        f.system.pickerBindingRevision = 1
        let runtime = f.launch()
        let external = Data("other save".utf8)
        var actions = f.actions(runtime)
        var reviewed = false
        actions.visit = { _, _, _, approved in
            #expect(approved())
            do { try external.write(to: f.url) } catch { Issue.record(error); return nil }
            reviewed = true
            #expect(!approved())
            return nil
        }
        try await f.run(.save(nil), on: runtime, actions: actions)
        #expect(reviewed && runtime.setup.problem != nil)
        #expect(try Data(contentsOf: f.url) == external)
        #expect(f.system.frameWriteCounts.isEmpty && f.system.applicationActivations.isEmpty)
    }

    @Test(arguments: [false, true])
    func aProvisionalRemoteWindowIsVerifiedOnItsDesktopBeforeSaving(provisional: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        if provisional {
            f.system.pickerVisitSpaces[f.system.windows[1].id] = f.extra
            f.system.pickerBindingRevision = 1
        }
        let runtime = f.launch()
        let before = f.system.windows
        try await f.save(runtime)
        #expect(f.visits == (provisional ? [f.extra, f.secondary] : []))
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty)
        #expect(f.system.desktopObservation?.currentSpace(on: f.app.other.id) == f.secondary)
        #expect(WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).count == 2)
        f.visits.removeAll()
        f.system.windows[0].frame.origin.y += 20
        f.system.windows[1].frame.origin.x += 40
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        #expect(f.visits == [f.extra, f.secondary] && f.prompts.isEmpty)
        #expect(f.system.windows == before)
    }

    @Test(arguments: [false, true])
    func aDisconnectedScreenIsRetainedAcrossSaveAndReportedByRestore(localWindow: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        if localWindow { f.addWindow(on: f.primary) }
        let runtime = f.launch()
        try await f.save(runtime)
        let original = WorkspaceStore(url: f.url).load()
        f.system.availableDisplays.removeLast()
        f.system.desktopObservation?.currentSpaceByDisplay[f.app.other.id] = nil
        f.system.desktopObservation?.knownSpacesByDisplay[f.app.other.id] = nil
        f.system.desktopObservation?.desktopOrder[f.app.other.id] = nil
        f.system.desktopObservation?.windowMembership[f.system.windows[0].id] = nil
        f.system.windows.removeFirst()
        let restarted = f.launch()
        await restarted.prepareReservedWorkspaces()
        #expect(f.app.model.statusMessage?.contains("Reconnect the display") == true)
        #expect(f.app.model.statusMessage?.contains("Choose a desktop") == false)
        try await f.save(restarted)
        let connected = WorkspaceStore(url: f.url).load()
        #expect(connected.filter { $0.reservation?.display == f.secondUUID }
            == original.filter { $0.reservation?.display == f.secondUUID })
        #expect(f.prompts.isEmpty, "Even an empty connected screen keeps the saved windows of the unplugged display")
        guard localWindow else { return }
        f.system.windows[0].frame.origin.x += 60
        try await f.run(.restore, on: restarted)
        #expect(restarted.setup.problem == nil && f.app.model.statusMessage?.contains("saved. Its display or desktop isn’t here now.") == true
            || f.app.model.statusMessage?.contains("saved. Their display or desktop isn’t here now.") == true, "\(f.app.model.statusMessage ?? "")")
        #expect(f.app.model.lastActionFeedback?.kind == .success)
        #expect(f.system.windows[0].frame.origin.x == 90)
        #expect(f.visits.isEmpty && f.prompts.isEmpty)
    }
}
