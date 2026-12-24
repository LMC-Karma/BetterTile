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
        var prompts = [String]()

        init() throws {
            app = try SavedLayoutActionFixture(system: makeManualWindowSystem(drivingPolicyDeadlines: true))
            app.model.configuration.defaultLayoutMode = .manual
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

        func launchActions() -> WorkspaceLaunchReview.Actions {
            .init(now: { [instant = system.clock.now] in instant })
        }

        func actions(_ runtime: WorkspaceRuntime) -> WorkspaceRestoration.Actions {
            var result = WorkspaceRestoration.Actions(runtime: runtime)
            result.inputIsQuiet = { _ in true }
            result.pause = { await Task.yield() }
            result.present = { [self] prompt in prompts.append(prompt.action); return .alertSecondButtonReturn }
            result.match = { _, _, _, _ in Issue.record("Unexpected matching dialog"); return nil }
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
            try #require(!runtime.setup.busy, "Expected completion")
        }

        func save(_ runtime: WorkspaceRuntime, editing: WorkspaceContinuitySettings? = nil) async throws {
            try await run(.save(editing), on: runtime)
            try #require(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
        }
    }

    @Test(arguments: ["absent", "number", "unknown", "last"])
    func restoreOnLaunchDefaultsFailClosed(_ source: String) {
        let defaults = MemoryDefaults()
        let key = "BetterTileRestoreOnLaunch"
        switch source {
        case "number": defaults.set(1, forKey: key)
        case "unknown": defaults.set("always", forKey: key)
        case "last": defaults.set("last", forKey: key)
        default: break
        }
        #expect(RestoreOnLaunch.choiceWhileUnreadable(defaults) == .off)
        #expect(RestoreOnLaunch.read(defaults) == .off)
    }

    @Test(arguments: [false, true], [false, true])
    func launchAsksOnceAndOnlyRestoreStartsTheSavedOperation(login: Bool, accept: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let saved = f.system.windows
        let source = f.launch()
        try await f.save(source)
        source.setRestoreOnLaunch(.ask)
        let contents = try Data(contentsOf: f.url)
        for i in f.system.windows.indices { f.system.windows[i].frame.origin.y += 75 }
        let atLaunch = f.system.windows
        let runtime = f.launch()
        let launcher = Launcher()
        var observations = 0
        var prompts = 0
        var starts = 0
        var actions = f.launchActions()
        actions.pause = { _ in observations += 1 }
        actions.inputIsQuiet = { _ in true }
        actions.offer = { current, prompt in
            prompts += 1
            #expect(current === runtime && observations == 2)
            #expect(prompt.action == "Restore" && prompt.cancelLabel == "Not Now")
            #expect(prompt.detail.contains("2 displays · 3 desktops · 2 windows"))
            #expect(!prompt.detail.contains("Private title"))
            #expect(f.system.windows == atLaunch && f.system.frameWriteCounts.isEmpty)
            #expect(current.reviewLaunch(launchedAtLogin: !login) == nil)
            return accept ? .alertFirstButtonReturn : .cancel
        }
        actions.restore = { current, approval in
            starts += 1
            return current.beginSetup(.restore, revision: approval.revision, launch: approval,
                                      actions: { f.actions(current) }, launcher: launcher)
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: login, actions: actions))
        #expect(runtime.reviewLaunch(launchedAtLogin: login) == nil)
        await task.value
        for _ in 0..<5000 where runtime.setup.busy { await Task.yield() }
        #expect(!runtime.setup.busy && runtime.setup.problem == nil)
        #expect(prompts == 1 && starts == (accept ? 1 : 0))
        #expect(f.system.windows == (accept ? saved : atLaunch))
        #expect(f.system.frameWriteCounts.count == (accept ? 2 : 0))
        #expect(launcher.attempts.isEmpty && launcher.reopens.isEmpty && f.prompts.isEmpty && f.visits.isEmpty)
        #expect(try Data(contentsOf: f.url) == contents)
        #expect(runtime.setup.restoreOnLaunch == .ask)
        runtime.resumeBindings()
        #expect(runtime.reviewLaunch(launchedAtLogin: !login) == nil)
    }

    @Test(arguments: [false, true])
    func restoreLastRequiresOptInAndUsesOnlyTheLatestExplicitSave(login: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let last = RestoreOnLaunch.last
        let source = f.launch()
        source.setRestoreOnLaunch(last)
        #expect(source.setup.restoreOnLaunch == .off)
        f.addWindow(on: f.primary)
        try await f.save(source)
        #expect(source.setup.restoreOnLaunch == .off)
        source.setRestoreOnLaunch(last)
        #expect(f.defaults.string(forKey: "BetterTileRestoreOnLaunch") == "last")
        #expect(f.launch().setup.restoreOnLaunch == last)
        for i in f.system.windows.indices { f.system.windows[i].frame.origin.y += 23 }
        try await f.save(source)
        let saved = f.system.windows
        let contents = try Data(contentsOf: f.url)
        for i in f.system.windows.indices { f.system.windows[i].frame.origin.y += 40 }
        source.finishBeforeQuit()
        let runtime = f.launch()
        #expect(runtime.setup.restoreOnLaunch == last)
        let launcher = Launcher()
        var observations = 0
        var starts = 0
        var activity: [TimeInterval] = []
        var actions = f.launchActions()
        actions.pause = { _ in observations += 1 }
        actions.inputIsQuiet = { activity.append($0); return true }
        actions.offer = { _, _ in Issue.record("Opt-in skips the initial offer"); return .cancel }
        actions.restore = { current, approval in
            starts += 1
            #expect(observations == 2 && !activity.isEmpty && activity.allSatisfy { $0 == approval.acceptedAt })
            #expect(current === runtime && current.reviewLaunch(launchedAtLogin: !login) == nil)
            return current.beginSetup(.restore, revision: approval.revision, launch: approval,
                                      actions: { f.actions(current) }, launcher: launcher)
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: login, actions: actions))
        #expect(runtime.reviewLaunch(launchedAtLogin: !login) == nil)
        await task.value
        for _ in 0..<5000 where runtime.setup.busy { await Task.yield() }
        #expect(!runtime.setup.busy && runtime.setup.problem == nil)
        #expect(starts == 1 && f.system.windows == saved)
        #expect(!runtime.launchNeedsReview)
        #expect(f.system.frameWriteCounts.count == 2 && f.visits.isEmpty && f.prompts.isEmpty)
        #expect(launcher.attempts.isEmpty && launcher.reopens.isEmpty)
        #expect(try Data(contentsOf: f.url) == contents)
        runtime.resumeBindings()
        #expect(runtime.reviewLaunch(launchedAtLogin: login) == nil)
    }

    @Test(arguments: ["ask", "last"], [false, true])
    func launchNeedsSeparateApprovalBeforeOpeningOrReopeningAnApp(mode: String, running: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let saved = f.launch()
        try await f.save(saved)
        saved.setRestoreOnLaunch(try #require(RestoreOnLaunch(rawValue: mode)))
        let missing = f.system.windows.removeFirst()
        let bundle = try #require(missing.bundleIdentifier)
        f.system.desktopObservation?.windowMembership[missing.id] = nil
        let root = f.app.root
        f.app.model.savedLayoutApplier?.application = {
            ApplicationChoice(bundleIdentifier: $0, name: "Editor", url: root.appendingPathComponent("Editor.app"))
        }
        let launcher = Launcher()
        if running {
            launcher.processes[bundle] = .init(processIdentifier: missing.processIdentifier,
                                               launchDate: Date(timeIntervalSinceReferenceDate: 9))
            launcher.canReopen = true
        }
        let runtime = f.launch()
        var actions = f.launchActions()
        actions.pause = { _ in }
        actions.inputIsQuiet = { _ in true }
        var offers = 0
        actions.offer = { _, _ in offers += 1; return .alertFirstButtonReturn }
        actions.restore = { current, approval in
            var restore = f.actions(current)
            restore.launchDisplay = { f.app.other.id }
            return current.beginSetup(.restore, revision: approval.revision, launch: approval,
                                      actions: { restore }, launcher: launcher)
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: false, actions: actions))
        await task.value
        for _ in 0..<5000 where runtime.setup.busy { await Task.yield() }
        #expect(!runtime.setup.busy && offers == (mode == "ask" ? 1 : 0))
        #expect(f.prompts == ["Open & Review"])
        #expect(launcher.attempts.isEmpty && launcher.reopens.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty && f.visits.isEmpty)
    }

    @Test(arguments: [false, true], ["ready", "timeout", "takeover", "disabled"])
    func launchAllowsWindowsToSettleBeforeStartingItsTwoObservations(automatic: Bool, condition: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let saved = f.launch()
        try await f.save(saved)
        saved.setRestoreOnLaunch(automatic ? .last : .ask)
        let runtime = f.launch()
        f.app.model.beginActiveSpaceStabilization()
        try #require(f.app.model.isStabilizingSpace)
        var pauses = 0, prompts = 0, starts = 0
        var actions = f.launchActions()
        actions.inputIsQuiet = { _ in condition != "takeover" || pauses < 2 }
        actions.pause = { _ in
            pauses += 1
            if condition == "disabled" && pauses == 2 { runtime.setRestoreOnLaunch(.off) }
            if condition == "ready" && pauses == 4 {
                await f.system.advance(by: .milliseconds(350))
                try #require(await f.system.waitFor { !f.app.model.isStabilizingSpace })
            }
        }
        actions.offer = { _, _ in prompts += 1; return .cancel }
        actions.restore = { _, _ in starts += 1; return nil }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: true, actions: actions))
        await task.value
        #expect(prompts == (condition == "ready" && !automatic ? 1 : 0))
        #expect(starts == (condition == "ready" && automatic ? 1 : 0))
        #expect(pauses == (condition == "ready" ? 5 : condition == "timeout" ? 12 : 2))
        if condition == "timeout" {
            #expect(f.app.model.statusMessage?.contains("didn’t settle") == true)
            #expect(f.app.model.lastActionFeedback?.message == "Restore skipped")
        }
        #expect(runtime.reviewLaunch(launchedAtLogin: false, actions: actions) == nil)
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty)
    }

    @Test(arguments: [false, true], ["second pause", "last check", "short pause", "just in time"])
    func launchMustOfferOrStartAnAutomaticRestoreBeforeSixSeconds(automatic: Bool, timing: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let saved = f.launch()
        try await f.save(saved)
        saved.setRestoreOnLaunch(automatic ? .last : .ask)
        let runtime = f.launch()
        let clock = ManualClock()
        let deadline = clock.now.advanced(by: .seconds(6))
        let timely = timing == "just in time"
        var pauses = 0, offers = 0, starts = 0
        var actions = f.launchActions()
        actions.now = { clock.now }
        actions.pause = { wake in
            pauses += 1
            #expect(wake == min(clock.now + .milliseconds(500), deadline))
            clock.advance(by: clock.now.duration(to: wake))
            if pauses == 1 && timing == "short pause" { clock.advance(by: .milliseconds(5300)) }
            if pauses == 2 && timing == "second pause" { clock.advance(by: .milliseconds(5001)) }
        }
        var checks = 0
        actions.inputIsQuiet = { _ in
            // The second check after the second pause comes before the offer.
            if pauses == 2 { checks += 1 }
            if checks == 2 {
                if timing == "last check" { clock.advance(by: .seconds(5)) }
                if timely { clock.advance(by: .milliseconds(4999)) }
            }
            return true
        }
        actions.offer = { _, _ in
            offers += 1
            #expect(clock.now < deadline)
            // The deadline limits presentation, not the time the user takes to answer.
            clock.advance(by: .seconds(10))
            return .alertFirstButtonReturn
        }
        actions.restore = { _, approval in
            starts += 1
            #expect(approval.choice == (automatic ? .last : .ask))
            #expect(automatic ? clock.now < deadline : clock.now > deadline)
            return nil
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: false, actions: actions))
        await task.value
        #expect(pauses == 2)
        #expect(offers == (timely && !automatic ? 1 : 0))
        #expect(starts == (timely ? 1 : 0))
        if !timely {
            #expect(clock.now >= deadline)
            #expect(runtime.model.statusMessage?.contains("didn’t settle") == true)
            #expect(!runtime.setup.busy && !runtime.launchNeedsReview)
            #expect(f.visits.isEmpty && f.prompts.isEmpty && f.system.frameWriteCounts.isEmpty)
        }
    }

    private static func bindingEntries(_ runtime: WorkspaceRuntime) -> [WorkspaceCatalog.Entry] {
        runtime.bindings.catalog.entries
    }

    private static func bindingDesktops(_ runtime: WorkspaceRuntime) -> [WorkspaceID: SavedLayoutDesktop?] {
        Dictionary(uniqueKeysWithValues: runtime.bindings.catalog.entries.map { ($0.id, runtime.bindings.desktop(for: $0.id)) })
    }

    /// The approval is checked when the click or launch queues the restore.
    /// The queued task must check it again before it binds desktops, marks
    /// a start or moves a window.
    @Test(arguments: ["consent", "mode", "persistence", "interrupted", "generation",
                      "reviewed mode", "reviewed persistence", "reviewed generation"])
    func aLaunchApprovalThatChangesWhileTheRestoreIsQueuedNeverStartsIt(_ change: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let consentKey = "BetterTileRestoreLastSetup"
        let modeKey = "BetterTileRestoreOnLaunch"
        let markerKey = "BetterTileLaunchRestoreInProgress"
        let keepKey = "BetterTileKeepWorkspaces"
        let reviewed = change.hasPrefix("reviewed")
        let source = f.launch()
        try await f.save(source)
        source.setRestoreOnLaunch(reviewed ? .ask : .last)
        let contents = try Data(contentsOf: f.url)
        f.system.windows[0].frame.origin.y += 35
        let moved = f.system.windows
        let runtime = f.launch()
        let clock = ManualClock()
        let launcher = Launcher()
        var offers = 0, starts = 0, queued = false, markerSeen = false
        var revision = 0
        var entries: [WorkspaceCatalog.Entry] = []
        var desktops: [WorkspaceID: SavedLayoutDesktop?] = [:]
        var actions = f.launchActions()
        actions.now = { clock.now }
        actions.pause = { _ in clock.advance(by: .milliseconds(500)) }
        actions.inputIsQuiet = { _ in true }
        actions.offer = { _, _ in offers += 1; return .alertFirstButtonReturn }
        actions.restore = { current, approval in
            starts += 1
            revision = current.setup.revision
            entries = Self.bindingEntries(current)
            desktops = Self.bindingDesktops(current)
            var restore = f.actions(current)
            restore.inputIsQuiet = { _ in
                // A forced marker is the change itself. Any other marker
                // means the queued task recorded an unattended start.
                if change != "interrupted", f.defaults.object(forKey: markerKey) != nil { markerSeen = true }
                return true
            }
            let error = current.beginSetup(.restore, revision: approval.revision, launch: approval,
                                           actions: { restore }, launcher: launcher)
            #expect(error == nil, "The approval was valid when the restore was queued")
            guard error == nil else { return error }
            // The task is queued but has not run.
            #expect(current.setup.busy && f.system.frameWriteCounts.isEmpty)
            #expect(Self.bindingEntries(current) == entries && Self.bindingDesktops(current) == desktops)
            #expect(f.defaults.object(forKey: markerKey) == nil)
            queued = true
            switch change {
            case "consent": f.defaults.removeObject(forKey: consentKey)
            case "mode", "reviewed mode": f.defaults.set(reviewed ? "off" : "ask", forKey: modeKey)
            case "persistence", "reviewed persistence": f.defaults.removeObject(forKey: keepKey)
            case "interrupted": RestoreOnLaunch.markStarted(in: f.defaults)
            case "generation", "reviewed generation": f.app.model.beginActiveSpaceStabilization()
            default: Issue.record("Unknown change \(change)")
            }
            return nil
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: false, actions: actions))
        await task.value
        for _ in 0..<5000 where runtime.setup.busy { await Task.yield() }
        #expect(!runtime.setup.busy && starts == 1 && queued)
        #expect(offers == (reviewed ? 1 : 0))
        // Nothing was placed, visited, opened or reopened.
        #expect(f.system.windows == moved && f.system.frameWriteCounts.isEmpty)
        #expect(f.visits.isEmpty && f.prompts.isEmpty)
        #expect(launcher.attempts.isEmpty && launcher.reopens.isEmpty)
        #expect(Self.bindingEntries(runtime) == entries && Self.bindingDesktops(runtime) == desktops)
        #expect(runtime.setup.revision == revision)
        #expect(!markerSeen)
        #expect(try Data(contentsOf: f.url) == contents)
        switch change {
        case "interrupted":
            // The forced interruption must survive for the next launch to review.
            #expect(f.defaults.object(forKey: markerKey) != nil)
            #expect(runtime.launchNeedsReview)
        case "consent":
            #expect(f.defaults.object(forKey: consentKey) == nil)
            #expect(f.defaults.object(forKey: markerKey) == nil)
        case "mode", "reviewed mode":
            #expect(f.defaults.string(forKey: modeKey) != "last")
            #expect(f.defaults.object(forKey: markerKey) == nil)
        case "persistence", "reviewed persistence":
            #expect(!f.defaults.bool(forKey: keepKey))
            #expect(f.defaults.object(forKey: markerKey) == nil)
        default:
            #expect(f.defaults.object(forKey: markerKey) == nil)
        }
    }

    @Test(arguments: [false, true])
    func onlyAnExplicitSaveRenewsRestoreLastWithoutAWarning(explicit: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        runtime.setRestoreOnLaunch(.last)
        let original = runtime.setup.saveID
        let desktop = SavedLayoutDesktop(displayID: f.app.other.id, spaceID: f.secondary)
        let workspace = try #require(runtime.bindings.entry(for: desktop)?.id)
        f.system.windows[0].frame.origin.x += 64
        if explicit { try await f.save(runtime) }
        else { try #require(runtime.remember(workspace, on: desktop)) }
        #expect(runtime.setup.saveID != original)
        #expect(runtime.setup.restoreOnLaunch == (explicit ? .last : .off))
        #expect(runtime.setup.problem == (explicit ? nil : "Restore Last turned off because the saved setup changed."))
        #expect(f.launch().setup.restoreOnLaunch == runtime.setup.restoreOnLaunch)
    }

    @Test(arguments: ["reload", "relaunch", "changed", "deleted"])
    func aFailedReadSuspendsRestoreLastWithoutErasingAValidConsent(_ recovery: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let first = f.launch()
        try await f.save(first)
        first.setRestoreOnLaunch(.last)
        RestoreOnLaunch.markStarted(in: f.defaults)
        let original = try Data(contentsOf: f.url)
        let consent = try #require(f.defaults.object(forKey: "BetterTileRestoreLastSetup") as? NSDictionary)
        try Data("incomplete".utf8).write(to: f.url)
        let waiting = f.launch()
        #expect(waiting.setup.restoreOnLaunch == .off)
        #expect(!waiting.setup.hasExplicitSave && waiting.setup.problem?.contains("couldn’t read") == true)
        #expect(waiting.setup.choiceWhileUnreadable == .last)
        #expect(waiting.reviewLaunch(launchedAtLogin: true, actions: f.launchActions()) == nil)
        #expect(f.defaults.object(forKey: "BetterTileRestoreOnLaunch") as? String == "last")
        #expect((f.defaults.object(forKey: "BetterTileRestoreLastSetup") as? NSDictionary) == consent)
        #expect(f.defaults.object(forKey: "BetterTileLaunchRestoreInProgress") != nil)
        if recovery == "deleted" {
            try FileManager.default.removeItem(at: f.url)
        } else {
            try original.write(to: f.url)
            if recovery == "changed" {
                let store = WorkspaceStore(url: f.url)
                var records = store.load()
                let index = try #require(records.firstIndex { $0.checkpoint == nil })
                records[index].setupMode = .adaptive
                try #require(store.save(records))
            }
        }
        if recovery == "reload" { #expect(waiting.reloadSetupIfChanged() == nil) }
        let next = recovery == "reload" ? waiting : f.launch()
        #expect(next.setup.choiceWhileUnreadable == nil)
        if recovery == "changed" || recovery == "deleted" {
            #expect(next.setup.restoreOnLaunch == .off)
            #expect(f.defaults.object(forKey: "BetterTileRestoreLastSetup") == nil)
        } else {
            #expect(next.setup.restoreOnLaunch == .last && next.setup.saveID == first.setup.saveID)
            #expect(next.launchNeedsReview)
        }
        #expect(f.system.frameWriteCounts.isEmpty && f.visits.isEmpty && f.prompts.isEmpty)
    }

    @Test(arguments: ["replaced", "reload", "forget", "off", "failed save", "name", "legacy value"])
    func restoreLastIsBoundToTheSavedContentAndClearedOnForget(_ change: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        runtime.setRestoreOnLaunch(.last)
        let before = try Data(contentsOf: f.url)
        let store = WorkspaceStore(url: f.url)
        var records = store.load()
        switch change {
        case "replaced", "reload":
            let empty = try #require(records.firstIndex { $0.checkpoint == nil })
            records[empty].setupMode = .adaptive
            try #require(store.save(records))
            if change == "reload" {
                #expect(runtime.reloadSetupIfChanged() == nil)
                #expect(runtime.setup.restoreOnLaunch == .off)
                #expect(runtime.setup.problem == "Restore Last turned off because the saved setup changed.")
                try before.write(to: f.url)
            }
        case "failed save":
            var blocked = f.actions(runtime)
            blocked.inputIsQuiet = { _ in false }
            #expect(runtime.beginSetup(.save(nil), revision: runtime.setup.revision, actions: { blocked }) != nil)
            #expect(try Data(contentsOf: f.url) == before)
        case "name":
            records[0].name = "Changed name"
            try #require(store.save(records))
        case "forget":
            #expect(runtime.setPersistence(false))
            try await f.save(runtime)
        case "off", "legacy value":
            runtime.setRestoreOnLaunch(.off)
            if change == "legacy value" { f.defaults.set("last", forKey: "BetterTileRestoreOnLaunch") }
        default: break
        }
        let after = f.launch()
        let shouldKeep = change == "name" || change == "failed save"
        #expect(after.setup.restoreOnLaunch == (shouldKeep ? .last : .off))
        let notice = "Restore Last turned off because the saved setup changed."
        #expect(after.setup.problem == (change == "replaced" ? notice : nil))
        if !shouldKeep {
            #expect(f.defaults.object(forKey: "BetterTileRestoreLastSetup") == nil)
            #expect(after.reviewLaunch(launchedAtLogin: false) == nil)
        }
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty)
    }

    @Test func restoreLastLeavesAWindowOnAnotherDesktopAlone() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let saved = f.launch()
        try await f.save(saved)
        saved.setRestoreOnLaunch(.last)
        f.system.desktopObservation?.windowMembership[f.system.windows[0].id] = [f.extra]
        let atLaunch = f.system.windows
        let runtime = f.launch()
        let launcher = Launcher()
        var actions = f.launchActions()
        actions.pause = { _ in }
        actions.inputIsQuiet = { _ in true }
        actions.offer = { _, _ in Issue.record("Unexpected initial question"); return .cancel }
        actions.restore = { current, approval in
            current.beginSetup(.restore, revision: approval.revision, launch: approval,
                               actions: { f.actions(current) }, launcher: launcher)
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: true, actions: actions))
        await task.value
        for _ in 0..<5000 where runtime.setup.busy { await Task.yield() }
        #expect(!runtime.setup.busy && runtime.setup.problem != nil)
        #expect(!runtime.launchNeedsReview, "A finished restore with notes was not interrupted")
        #expect(f.system.windows == atLaunch && f.system.frameWriteCounts.isEmpty)
        #expect(f.visits.isEmpty && f.prompts.isEmpty && launcher.attempts.isEmpty && launcher.reopens.isEmpty)
    }

    /// After an unfinished Restore Last, the next normal launch must ask.
    /// Not Now leaves every window, app, file and the marker unchanged.
    private func expectNextLaunchAsks(_ f: Fixture, launcher: Launcher) async throws {
        let windows = f.system.windows
        let writes = f.system.frameWriteCounts
        let attempts = launcher.attempts
        let contents = try Data(contentsOf: f.url)
        let restarted = f.launch()
        #expect(restarted.setup.restoreOnLaunch == .last)
        #expect(restarted.launchNeedsReview)
        var actions = f.launchActions()
        actions.pause = { _ in }
        actions.inputIsQuiet = { _ in true }
        var offers = 0
        actions.offer = { current, prompt in
            offers += 1
            #expect(current === restarted)
            #expect(prompt.action == "Restore" && prompt.cancelLabel == "Not Now")
            return .cancel
        }
        actions.restore = { _, _ in Issue.record("An unfinished restore must not restart unattended"); return nil }
        let task = try #require(restarted.reviewLaunch(launchedAtLogin: false, actions: actions))
        await task.value
        #expect(offers == 1 && !restarted.setup.busy)
        #expect(f.system.windows == windows && f.system.frameWriteCounts == writes)
        #expect(launcher.attempts == attempts && launcher.reopens.isEmpty)
        #expect(try Data(contentsOf: f.url) == contents)
        #expect(restarted.launchNeedsReview)
    }

    @Test(arguments: ["input", "cancel"])
    func restoreLastInterruptedBetweenDisplaysAsksUntilARestoreFinishes(_ interruption: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let source = f.launch()
        try await f.save(source)
        source.setRestoreOnLaunch(.last)
        let saved = f.system.windows
        for i in f.system.windows.indices { f.system.windows[i].frame.origin.y += 35 }
        let atLaunch = f.system.windows
        let runtime = f.launch()
        #expect(runtime.setup.restoreOnLaunch == .last && !runtime.launchNeedsReview)
        let applier = try #require(f.app.model.savedLayoutApplier)
        let finish = applier.didFinish
        let launcher = Launcher()
        var applied = 0
        var typed = false
        var actions = f.launchActions()
        actions.pause = { _ in }
        actions.inputIsQuiet = { _ in true }
        actions.offer = { _, _ in Issue.record("Restore Last skips the first offer"); return .cancel }
        actions.restore = { current, approval in
            var restore = f.actions(current)
            restore.inputIsQuiet = { _ in !typed }
            // The first display's layout transaction has ended. The
            // other display has not been checked or written yet.
            applier.didFinish = {
                finish()
                applied += 1
                guard applied == 1 else { return }
                if interruption == "cancel" { current.cancelSetup() } else { typed = true }
            }
            return current.beginSetup(.restore, revision: approval.revision, launch: approval,
                                      actions: { restore }, launcher: launcher)
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: false, actions: actions))
        await task.value
        for _ in 0..<5000 where runtime.setup.busy { await Task.yield() }
        applier.didFinish = finish
        try #require(!runtime.setup.busy)
        #expect(applied == 1 && runtime.setup.problem != nil)
        let written = Set(f.system.frameWriteCounts.keys)
        #expect(written.count == 1)
        for (index, window) in f.system.windows.enumerated() {
            #expect(window == (written.contains(window.id) ? saved[index] : atLaunch[index]))
        }
        #expect(launcher.attempts.isEmpty && f.prompts.isEmpty && f.visits.isEmpty)
        #expect(runtime.launchNeedsReview)
        try await expectNextLaunchAsks(f, launcher: launcher)

        // Only a fully successful restore clears the marker.
        let resumed = f.launch()
        var accepted = f.launchActions()
        accepted.pause = { _ in }
        accepted.inputIsQuiet = { _ in true }
        var offers = 0
        accepted.offer = { _, prompt in
            offers += 1
            #expect(prompt.action == "Restore")
            return .alertFirstButtonReturn
        }
        accepted.restore = { current, approval in
            current.beginSetup(.restore, revision: approval.revision, launch: approval,
                               actions: { f.actions(current) }, launcher: launcher)
        }
        let again = try #require(resumed.reviewLaunch(launchedAtLogin: false, actions: accepted))
        await again.value
        for _ in 0..<5000 where resumed.setup.busy { await Task.yield() }
        #expect(!resumed.setup.busy && resumed.setup.problem == nil, "\(resumed.setup.problem ?? "")")
        #expect(offers == 1 && f.system.windows == saved)
        #expect(!resumed.launchNeedsReview)
        let next = f.launch()
        var starts = 0
        accepted.offer = { _, _ in Issue.record("A finished restore needs no new offer"); return .cancel }
        accepted.restore = { _, _ in starts += 1; return nil }
        let last = try #require(next.reviewLaunch(launchedAtLogin: false, actions: accepted))
        await last.value
        #expect(starts == 1 && launcher.attempts.isEmpty)
    }

    /// Restore Last visits the desktop of a saved window by the model's real
    /// route. A setup replaced on the way must stop the restore on arrival.
    @Test(arguments: [false, true])
    func restoreLastStopsAfterAVisitWhenTheSavedSetupChanged(replaced: Bool) async throws {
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
        source.setRestoreOnLaunch(.last)
        let saved = f.system.windows
        for i in f.system.windows.indices { f.system.windows[i].frame.origin.y += 35 }
        let atLaunch = f.system.windows
        let runtime = f.launch()
        try #require(runtime.setup.restoreOnLaunch == .last && !runtime.launchNeedsReview)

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
        var actions = f.launchActions()
        actions.pause = { _ in }
        actions.inputIsQuiet = { _ in true }
        actions.offer = { _, _ in Issue.record("Restore Last skips the first offer"); return .cancel }
        actions.restore = { current, approval in
            var restore = f.actions(current)
            restore.visit = { from, to, since, approved in
                f.visits.append(to)
                entryApprovals.append(approved())
                let arrival = await f.app.model.navigateWorkspace(from: from, to: to, started: since,
                                                                 inputIsQuiet: { _ in true }, authorized: approved)
                approvedAfterVisit = approved()
                return arrival
            }
            return current.beginSetup(.restore, revision: approval.revision, launch: approval,
                                      actions: { restore }, launcher: launcher)
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: false, actions: actions))
        await task.value
        for _ in 0..<5000 where runtime.setup.busy { await Task.yield() }
        try #require(!runtime.setup.busy)

        #expect(f.prompts.isEmpty && launcher.attempts.isEmpty && launcher.reopens.isEmpty)
        if replaced {
            #expect(changed && !runtime.setupFileIsCurrent)
            // One activation only. No second visit or placement.
            #expect(f.system.applicationActivations == [saved[0].processIdentifier])
            #expect(f.visits == [f.extra] && entryApprovals == [true] && approvedAfterVisit == false)
            #expect(runtime.setup.problem != nil)
            #expect(f.system.frameWriteCounts.isEmpty && f.system.windows == atLaunch)
            // The unfinished Restore Last keeps its recovery marker.
            #expect(runtime.launchNeedsReview)
            #expect(f.defaults.object(forKey: "BetterTileLaunchRestoreInProgress") != nil)
        } else {
            #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
            #expect(f.system.applicationActivations == [saved[0].processIdentifier, home.processIdentifier])
            #expect(f.visits == [f.extra, f.secondary] && entryApprovals == [true, true])
            #expect(f.system.desktopObservation?.currentSpace(on: other) == f.secondary)
            #expect(f.system.windows == saved)
            #expect(!runtime.launchNeedsReview)
        }
    }

    @Test(arguments: ["approved", "extra field", "interrupted", "missing proof", "bad setup type"])
    func restoreLastDoesNotAcquireNewLaunchAuthority(_ reason: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let source = f.launch()
        try await f.save(source)
        source.setRestoreOnLaunch(.last)
        // An explicit resave keeps the choice.
        try await f.save(source)
        let key = "BetterTileRestoreLastSetup", id = try #require(source.setup.saveID)
        switch reason {
        case "extra field": f.defaults.set(["setup": id, "other": true] as [String: Any], forKey: key)
        case "interrupted": RestoreOnLaunch.markStarted(in: f.defaults)
        case "missing proof": f.defaults.removeObject(forKey: key)
        case "bad setup type": f.defaults.set(["setup": 1], forKey: key)
        default: break
        }
        let runtime = f.launch()
        var offers = 0, starts = 0
        var actions = f.launchActions()
        actions.pause = { _ in }
        actions.inputIsQuiet = { _ in true }
        actions.offer = { _, _ in offers += 1; return .cancel }
        actions.restore = { _, _ in starts += 1; return nil }
        let task = runtime.reviewLaunch(launchedAtLogin: false, actions: actions)
        await task?.value
        let rejected = reason == "missing proof" || reason == "bad setup type"
        #expect((task == nil) == rejected)
        #expect(runtime.setup.restoreOnLaunch == (rejected ? .off : .last))
        #expect(offers == (reason == "interrupted" ? 1 : 0))
        #expect(starts == (reason == "approved" || reason == "extra field" ? 1 : 0))
        #expect(f.system.frameWriteCounts.isEmpty && f.visits.isEmpty)
    }

    @Test(arguments: ["off", "last", "empty", "earlier", "corrupt", "deleted", "disabled", "busy",
                      "permission", "--preview-workspaces", "--diagnostic-menu-bar-update-dot", "--fixture"])
    func launchNeedsAnEligibleExplicitSaveAndAnIdleNormalStart(_ cause: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let source = f.launch()
        source.setRestoreOnLaunch(.ask)
        #expect(source.setup.restoreOnLaunch == .off)
        try await f.save(source)
        if cause != "off" { source.setRestoreOnLaunch(.ask) }
        switch cause {
        case "last": f.defaults.set("last", forKey: "BetterTileRestoreOnLaunch")
        case "disabled": f.defaults.removeObject(forKey: "BetterTileKeepWorkspaces")
        case "corrupt": try Data("bad".utf8).write(to: f.url)
        case "deleted": try FileManager.default.removeItem(at: f.url)
        case "empty", "earlier":
            let store = WorkspaceStore(url: f.url)
            var records = store.load()
            for i in records.indices { records[i].setupMode = nil }
            try #require(store.save(cause == "empty" ? [] : records))
        default: break
        }
        let runtime = f.launch()
        if cause == "busy" { runtime.setup.busy = true }
        if cause == "permission" { f.app.model.hasAccessibilityPermission = false }
        if cause == "earlier" { #expect(runtime.setup.summary != nil && !runtime.setup.hasExplicitSave) }
        var actions = f.launchActions()
        actions.pause = { _ in Issue.record("Unexpected launch timer"); throw CancellationError() }
        actions.offer = { _, _ in Issue.record("Unexpected offer"); return .cancel }
        let task = runtime.reviewLaunch(launchedAtLogin: false, arguments: [cause], actions: actions)
        #expect(task == nil)
        await task?.value
        runtime.setup.busy = false
        #expect(runtime.reviewLaunch(launchedAtLogin: false, actions: actions) == nil)
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty && f.visits.isEmpty)
    }

    @Test(arguments: ["input", "settings", "busy", "stop", "changed file", "lost access", "unknown display",
                      "unsteady", "changed revision", "preference", "stale then stable"], [false, true])
    func launchStopsOnTakeoverOrStaleEvidenceBeforeAsking(_ reason: String, automatic: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let saved = f.launch()
        try await f.save(saved)
        saved.setRestoreOnLaunch(automatic ? .last : .ask)
        let runtime = f.launch()
        var observations = 0
        var offers = 0
        var starts = 0
        var actions = f.launchActions()
        actions.pause = { _ in
            observations += 1
            switch reason {
            case "settings": runtime.cancelLaunchOffer()
            case "busy": runtime.setup.busy = true
            case "stop": runtime.stop(preservingDesktops: true)
            case "changed file": try Data("changed".utf8).write(to: f.url)
            case "lost access": f.app.model.hasAccessibilityPermission = false
            case "unknown display": f.system.availableDisplays[0].persistentIdentifier = nil
            case "changed revision": runtime.setup.revision += 1
            case "unsteady", "stale then stable":
                if reason == "unsteady" || observations == 2 {
                    let display = f.app.other.id
                    f.system.desktopObservation?.currentSpaceByDisplay[display] = observations.isMultiple(of: 2)
                        ? f.extra : f.secondary
                }
            case "preference": runtime.setRestoreOnLaunch(.off)
            default: break
            }
        }
        actions.inputIsQuiet = { _ in reason != "input" || observations < 2 }
        actions.offer = { _, _ in offers += 1; return .cancel }
        actions.restore = { _, _ in starts += 1; return nil }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: false, actions: actions))
        await task.value
        #expect(offers == (!automatic && reason == "stale then stable" ? 1 : 0))
        #expect(starts == (automatic && reason == "stale then stable" ? 1 : 0))
        if reason == "stale then stable" { #expect(observations == 3) }
        if reason == "busy" && automatic {
            #expect(runtime.model.statusMessage == "Restore skipped because another action was in progress.")
        }
        if reason == "input" && automatic {
            #expect(runtime.model.statusMessage == "Restore skipped because of input or a secure field.")
            #expect(runtime.model.lastActionFeedback?.message == "Restore skipped")
        }
        if reason == "lost access" && automatic {
            #expect(runtime.model.statusMessage == "Restore skipped because Accessibility access is off.")
        }
        if reason == "unsteady" || reason == "unknown display" {
            #expect(observations == 12)
            #expect(runtime.model.statusMessage?.contains("didn’t settle") == true)
        }
        #expect(runtime.reviewLaunch(launchedAtLogin: true, actions: actions) == nil)
        #expect(f.visits.isEmpty && f.prompts.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: ["input", "late input", "busy", "revision", "file", "reload", "current space",
                      "screen order", "scale", "permission", "workspace off", "setting off", "reset", "cancel",
                      "change to last"])
    func launchAcceptanceChecksTheSameSetupAndDisplaysAfterTheModalPanel(_ change: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let saved = f.launch()
        try await f.save(saved)
        saved.setRestoreOnLaunch(.ask)
        let runtime = f.launch()
        f.system.windows[0].frame.origin.y += 60
        let original = f.system.windows
        let launcher = Launcher()
        var actions = f.launchActions()
        var offers = 0
        var started: [TimeInterval] = []
        actions.pause = { _ in }
        actions.inputIsQuiet = { since in
            started.append(since)
            return change != "input" || offers == 0
        }
        actions.offer = { current, _ in
            offers += 1
            switch change {
            case "busy": current.setup.busy = true
            case "revision": current.setup.revision += 1
            case "file", "reload":
                let other = WorkspaceStore(url: f.url)
                var records = other.load()
                records[0].name = "Changed setup"
                #expect(other.save(records))
                if change == "reload" { #expect(current.reloadSetupIfChanged() == nil) }
            case "current space": f.system.desktopObservation?.currentSpaceByDisplay[f.app.other.id] = f.extra
            case "screen order": f.system.availableDisplays.reverse()
            case "scale": f.system.availableDisplays[0].scaleFactor += 1
            case "permission": f.app.model.hasAccessibilityPermission = false
            case "workspace off": #expect(current.setPersistence(false))
            case "setting off": current.setRestoreOnLaunch(.off)
            case "change to last": current.setRestoreOnLaunch(.last)
            case "reset": f.defaults.removeObject(forKey: "BetterTileKeepWorkspaces")
            case "cancel": current.cancelLaunchOffer()
            default: break
            }
            return .alertFirstButtonReturn
        }
        actions.restore = { current, approval in
            var restore = f.actions(current)
            var checks = 0
            restore.inputIsQuiet = { stamp in
                #expect(stamp == approval.acceptedAt && stamp == started.last)
                checks += 1
                return change != "late input" || checks == 1
            }
            let problem = current.beginSetup(.restore, revision: approval.revision, launch: approval,
                                             actions: { restore }, launcher: launcher)
            #expect(problem != nil)
            return problem
        }
        let task = try #require(runtime.reviewLaunch(launchedAtLogin: true, actions: actions))
        await task.value
        #expect(offers == 1)
        if change == "input" || change == "late input" { #expect(started.last != started.first) }
        #expect(!runtime.setup.busy || change == "busy")
        #expect(launcher.attempts.isEmpty && launcher.reopens.isEmpty && f.prompts.isEmpty && f.visits.isEmpty)
        #expect(f.system.windows == original && f.system.frameWriteCounts.isEmpty)
    }

    @Test func aFailedForgetKeepsTheOfferUntilAConfirmedForgetRemovesIt() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        runtime.setRestoreOnLaunch(.ask)
        let saved = try Data(contentsOf: f.url)
        try Data("different".utf8).write(to: f.url)
        #expect(!runtime.setPersistence(false))
        #expect(runtime.setup.restoreOnLaunch == .ask && runtime.keepsWorkspaces)
        #expect(f.defaults.string(forKey: "BetterTileRestoreOnLaunch") == "ask")
        try saved.write(to: f.url)
        #expect(runtime.setPersistence(false))
        #expect(f.defaults.object(forKey: "BetterTileRestoreOnLaunch") == nil)
        #expect(!runtime.keepsWorkspaces && runtime.setup.restoreOnLaunch == .off)
        try await f.save(runtime)
        #expect(f.launch().setup.restoreOnLaunch == .off)
    }

    @MainActor private final class Launcher: PaneApplicationLaunching {
        var attempts = [String]()
        var processes = [String: PaneApplicationInstance]()
        var onLaunch: (String) -> Void = { _ in }
        var reopens = [String]()
        var canReopen = false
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
            let process = PaneApplicationInstance(processIdentifier: app.id == "com.example.Test" ? 42 : 68,
                                                  launchDate: Date(timeIntervalSinceReferenceDate: 12))
            processes[app.id] = process
            onLaunch(app.id)
            return process
        }
    }

    @Test(arguments: ["focused", "no owner", "fallback", "hidden", "no window", "popup", "stale owner", "disconnected", "other desktop", "not visible"])
    func onlyAConfirmedKeyWindowCanIdentifyTheLaunchDisplay(_ state: String) throws {
        let f = try Fixture()
        defer { f.app.close() }
        let system = f.system
        switch state {
        case "no owner": system.frontmostIsUnknown = true
        case "fallback": system.focusedWindowIsFallback = true
        case "hidden": system.windows[0].isHidden = true
        case "no window": system.focusedWindowIsDesktop = true
        case "popup": system.transientPopupIDs = [system.windows[0].id]
        case "stale owner": system.frontmostOverride = system.windows[0].processIdentifier + 1
        case "disconnected": system.availableDisplays.removeLast()
        case "other desktop": system.desktopObservation?.windowMembership[system.windows[0].id] = [f.extra]
        case "not visible": system.offscreenWindowIDs.insert(system.windows[0].id)
        default: break
        }
        #expect(f.app.model.workspaceLaunchDisplay() == (state == "focused" ? f.app.other.id : nil))
        #expect(system.frameWriteCounts.isEmpty)
    }

    @Test(arguments: ["other display", "no provider", "unknown", "changed", "focused", "misplaced", "started"])
    func aCurrentDesktopNeedsLaunchFocusOnItsDisplay(_ condition: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let runtime = f.launch()
        try await f.save(runtime)
        let missing = f.system.windows.removeFirst()
        let bundle = try #require(missing.bundleIdentifier)
        f.system.desktopObservation?.windowMembership[missing.id] = nil
        let original = f.system.windows[0]
        f.system.windows[0].frame.origin.y += 45
        let root = f.app.root
        f.app.model.savedLayoutApplier?.application = { id in
            ApplicationChoice(bundleIdentifier: id, name: "Editor", url: root.appendingPathComponent("Editor.app"))
        }
        var actions = f.actions(runtime)
        let launcher = Launcher()
        var checks = 0
        actions.launchDisplay = {
            checks += 1
            if condition == "started", checks == 2 {
                launcher.processes[bundle] = .init(processIdentifier: 42, launchDate: Date(timeIntervalSinceReferenceDate: 9))
            }
            if condition == "unknown" { return nil }
            if condition == "other display" || (condition == "changed" && checks > 1) {
                return f.system.mainDisplay.id
            }
            return f.app.other.id
        }
        if condition == "no provider" { actions.launchDisplay = nil }
        var waits = 0
        actions.pause = { waits += 1 }
        launcher.onLaunch = { _ in
            var window = missing
            if condition != "focused" {
                window.displayID = f.system.mainDisplay.id
                window.frame.origin.x = 100
            }
            f.system.windows.append(window)
            f.system.desktopObservation?.windowMembership[window.id] = [condition == "focused" ? f.secondary : f.primary]
        }
        try await f.run(.restore, on: runtime, actions: actions, launcher: launcher)
        #expect(f.system.windows[0] == original)
        #expect(f.visits.isEmpty && f.prompts.isEmpty && launcher.reopens.isEmpty)
        if condition == "focused" {
            #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
            #expect(launcher.attempts == [bundle] && checks >= 2)
            return
        }
        let reason = try #require(runtime.setup.problem)
        if condition == "started" {
            #expect(checks == 2 && launcher.attempts.isEmpty && waits == 0)
            #expect(f.system.frameWriteCounts[missing.id] == nil)
            return
        }
        #expect(reason.contains("Editor") && reason.contains("Display 2"), "\(reason)")
        #expect(f.system.frameWriteCounts[missing.id] == nil)
        if condition == "misplaced" {
            #expect(reason.contains("opened on Display 1"), "\(reason)")
            #expect(launcher.attempts == [bundle])
            #expect(waits == 1)
        } else {
            #expect(launcher.attempts.isEmpty && waits == 0)
            if condition == "changed" { #expect(checks >= 2) }
        }
    }

    @Test(arguments: ["ready", "no window", "unverified", "changed process", "existing window", "window appeared",
                      "during focus", "cancel window", "cancel inventory", "cancel request"])
    func setupReopensOneVerifiedWindowlessProcessOnlyOnce(_ condition: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.extra)
        let other = f.system.windows.removeFirst()
        f.system.desktopObservation?.windowMembership[other.id] = nil
        let runtime = f.launch()
        try await f.save(runtime)
        f.visits.removeAll()
        let original = try #require(f.system.windows.first)
        let bundle = try #require(original.bundleIdentifier)
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let root = f.app.root
        f.app.model.savedLayoutApplier?.application = { id in
            ApplicationChoice(bundleIdentifier: id, name: "Notes", url: root.appendingPathComponent("Notes.app"))
        }
        let launcher = Launcher()
        launcher.canReopen = condition != "unverified"
        launcher.cancelAfterRequest = condition == "cancel request"
        launcher.processes[bundle] = .init(processIdentifier: original.processIdentifier,
                                           launchDate: Date(timeIntervalSinceReferenceDate: 9))
        if condition == "existing window" {
            var minimized = original
            minimized.isMinimized = true
            f.system.windows = [minimized]
            f.system.desktopObservation?.windowMembership[minimized.id] = [f.secondary]
        }
        var actions = f.actions(runtime)
        if condition == "during focus" {
            actions.launchDisplay = {
                launcher.canReopen = false
                return f.app.other.id
            }
        }
        let visit = actions.visit
        actions.visit = { from, to, since, approved in
            let result = await visit(from, to, since, approved)
            if condition == "changed process" {
                launcher.processes[bundle] = .init(processIdentifier: original.processIdentifier,
                                                   launchDate: Date(timeIntervalSinceReferenceDate: 34))
            }
            if condition == "window appeared" {
                f.system.windows = [original]
                f.system.desktopObservation?.windowMembership[original.id] = [f.extra]
            }
            return result
        }
        var samples = 0
        actions.pause = {
            samples += 1
            if (condition == "cancel window" && samples == 1) || (condition == "cancel inventory" && samples == 5) {
                throw CancellationError()
            }
            if samples == 3 && ["ready", "cancel inventory"].contains(condition) {
                var window = original
                window.frame.origin.x += 55
                f.system.windows = [window]
                f.system.desktopObservation?.windowMembership[window.id] = [f.extra]
            }
        }
        try await f.run(.restore, on: runtime, actions: actions, launcher: launcher)
        #expect(launcher.attempts.isEmpty && f.prompts.isEmpty)
        if condition == "during focus" { #expect(!launcher.canReopen && samples == 0) }
        let cancelled = condition.hasPrefix("cancel ")
        #expect(launcher.reopens == (["ready", "no window"].contains(condition) || cancelled ? [bundle] : []))
        if condition == "cancel request" {
            #expect(runtime.setup.problem?.hasPrefix("Restore cancelled.") == true)
            #expect(runtime.setup.problem?.contains("Check Notes") == true)
            #expect(runtime.setup.problem?.contains("1 app opened") == false && samples == 0)
        } else if cancelled {
            #expect(runtime.setup.problem == "Restore cancelled. 1 app opened.")
            #expect(samples == (condition == "cancel window" ? 1 : 5))
        }
        if condition == "ready" {
            #expect(runtime.setup.problem == nil, "\(runtime.setup.problem ?? "")")
            #expect(f.system.windows == [original])
            #expect(samples >= 4)
        } else {
            #expect(runtime.setup.problem != nil && f.system.frameWriteCounts.isEmpty)
            if ["no window", "unverified"].contains(condition) {
                #expect(runtime.setup.problem?.contains("Notes") == true)
                #expect(runtime.setup.problem?.contains("Desktop 2") == true)
            }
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
            #expect(f.system.desktopObservation?.currentSpaceByDisplay == [main: fourth, other: f.secondary])
            let problem = try #require(runtime.setup.problem)
            #expect(problem.contains("empty desktop") && problem.contains("4 desktops restored"), "\(problem)")
            return
        }
        let finished = event == "both"
        #expect((runtime.setup.problem == nil) == finished, "\(runtime.setup.problem ?? "")")
        #expect(f.visits == (finished ? [fourth, f.primary, f.extra, f.secondary] : [fourth, f.primary]))
        if event == "cancel" { #expect(runtime.setup.problem?.hasPrefix("Restore cancelled.") == true) }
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

    @Test(arguments: ["delayed", "no window", "changed file", "edited before launch"])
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
        var pending: String?
        var samples = 0
        var actions = f.actions(runtime)
        actions.launchDisplay = { f.app.other.id }
        let visit = actions.visit
        actions.visit = { from, to, since, approved in
            #expect(pending == nil)
            let arrival = await visit(from, to, since, approved)
            if condition == "changed file", launcher.attempts.count == 1 {
                try? Data("external change".utf8).write(to: f.url)
            }
            return arrival
        }
        launcher.onLaunch = { bundle in
            #expect(pending == nil)
            pending = bundle
            samples = 0
        }
        actions.pause = {
            guard let bundle = pending else { return }
            let target = bundle == "com.example.Test" ? f.secondary : f.extra
            #expect(f.system.desktopObservation?.currentSpace(on: f.app.other.id) == target)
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
            #expect(launcher.attempts.isEmpty && f.prompts == ["Open & Review"])
            #expect(f.visits.isEmpty && f.system.frameWriteCounts.isEmpty)
        default:
            #expect(runtime.setup.problem != nil)
            #expect(launcher.attempts.count == 1 && f.system.frameWriteCounts.isEmpty)
            #expect(f.prompts.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aFailedReloadKeepsTheLaunchChoiceRevocable(turnOff: Bool) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        runtime.setRestoreOnLaunch(.last)
        let saved = try Data(contentsOf: f.url)
        try Data("incomplete".utf8).write(to: f.url)
        #expect(runtime.reloadSetupIfChanged() != nil)
        #expect(runtime.setup.choiceWhileUnreadable == .last)
        #expect(runtime.setup.restoreOnLaunch == .off && runtime.setup.hasExplicitSave)
        #expect(runtime.reviewLaunch(launchedAtLogin: false, actions: f.launchActions()) == nil)
        if turnOff { runtime.setRestoreOnLaunch(.off) }
        try saved.write(to: f.url)
        #expect(runtime.reloadSetupIfChanged() == nil)
        #expect(runtime.setup.choiceWhileUnreadable == nil)
        let expected: RestoreOnLaunch = turnOff ? .off : .last
        #expect(runtime.setup.restoreOnLaunch == expected)
        #expect(f.launch().setup.restoreOnLaunch == expected)
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty && f.visits.isEmpty)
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
        #expect(f.app.model.activeMode(for: display) == .manual)
        let inactive = f.app.model.desktopBarSessions(on: f.app.other.id).first { $0.nativeSpaceID == f.extra }
        #expect(inactive?.mode == .manual)
        let saved = try #require(runtime.continuitySettings(on: display))
        #expect(saved.defaultMode == .adaptive)
        #expect(runtime.perform(.useMode, for: saved) == nil)
        #expect(f.app.model.activeMode(for: display) == .bento)
        #expect(f.system.frameWriteCounts.isEmpty && f.visits.isEmpty && f.prompts.isEmpty)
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

    @Test func openingANewWindowOnASavedEmptyDesktopDoesNotMoveItOrApplyItsOldMode() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        f.addWindow(on: f.primary)
        let newWindow = f.system.windows[1]
        try await f.run(.restore, on: runtime)
        #expect(runtime.setup.problem?.contains("no longer empty") == true)
        #expect(f.system.windows[1] == newWindow && f.system.frameWriteCounts[newWindow.id] == nil)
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
            #expect(runtime.setup.problem != nil)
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
            #expect(runtime.setup.problem != nil)
            #expect(try Data(contentsOf: f.url) == original)
        }
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty && f.visits.isEmpty)
    }

    @Test func aKeystrokeDuringPreparationStopsRestore() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        try await f.save(runtime)
        let issue = runtime.beginSetup(.restore, revision: runtime.setup.revision, actions: {
            let input = ProcessInfo.processInfo.systemUptime // real-time: compare the command and preparation boundaries
            var actions = f.actions(runtime)
            actions.inputIsQuiet = { since in since > input }
            return actions
        })
        #expect(issue != nil && !runtime.setup.busy)
        #expect(f.system.frameWriteCounts.isEmpty && f.visits.isEmpty)
    }

    @Test func protectedInputRefusesSetupBeforeAnyVisitOrStateChange() throws {
        let f = try Fixture()
        defer { f.app.close() }
        let runtime = f.launch()
        var actions = f.actions(runtime)
        actions.inputIsQuiet = { _ in false }
        let result = runtime.beginSetup(.save(nil), revision: runtime.setup.revision, actions: { actions })
        #expect(result?.contains("secure field") == true)
        #expect(!runtime.setup.busy && f.visits.isEmpty && f.prompts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.url.path))
    }

    @Test(arguments: ["extra", "excluded", "window elsewhere", "unfocused", "interrupted"])
    func aLocalRefusalLeavesOtherDisplaysAvailableUnlessInterrupted(_ condition: String) async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let original = f.system.windows[0]
        let runtime = f.launch()
        try await f.save(runtime)
        let first = try #require(f.system.availableDisplays.first)
        try #require(first.id == f.system.mainDisplay.id)
        f.system.windows[0].frame.origin.x += 80
        let notes = f.system.windows[1]
        let bundle = try #require(notes.bundleIdentifier)
        let root = f.app.root
        let launcher = Launcher()
        var actions = f.actions(runtime)
        var interruption = false
        actions.inputIsQuiet = { _ in !interruption }
        f.app.model.savedLayoutApplier?.application = { id in
            if condition == "interrupted" && id == bundle { interruption = true }
            return ApplicationChoice(bundleIdentifier: id, name: "Notes", url: root.appendingPathComponent("Notes.app"))
        }
        switch condition {
        case "extra", "interrupted":
            var extra = notes
            extra.id = .init(rawValue: "68:2:4")
            f.system.windows.append(extra)
            f.system.desktopObservation?.windowMembership[extra.id] = [f.primary]
        case "excluded", "unfocused":
            f.system.windows.removeLast()
            f.system.desktopObservation?.windowMembership[notes.id] = nil
            if condition == "excluded" { f.app.model.configuration.applicationRules.set(.ignoreEverywhere, for: bundle) }
            actions.launchDisplay = { f.app.other.id }
        default:
            f.system.windows.removeLast()
            f.system.desktopObservation?.windowMembership[notes.id] = nil
            launcher.processes[bundle] = .init(processIdentifier: notes.processIdentifier,
                                                launchDate: Date(timeIntervalSinceReferenceDate: 12))
        }
        try await f.run(.restore, on: runtime, actions: actions, launcher: launcher)
        let reason = try #require(runtime.setup.problem)
        #expect(launcher.attempts.isEmpty && launcher.reopens.isEmpty && f.prompts.isEmpty)
        #expect(f.system.frameWriteCounts[notes.id] == nil)
        if condition == "interrupted" {
            #expect(interruption && f.system.frameWriteCounts.isEmpty)
        } else {
            #expect(reason.contains("Display 1") && reason.contains("Notes"), "\(reason)")
            #expect(reason.contains("2 desktops restored"), "\(reason)")
            #expect(f.system.windows[0] == original)
        }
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

    @Test func clearingOneDesktopNeedsReviewEvenWhenAnotherDisplayStillHasWindows() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
        let runtime = f.launch()
        try await f.save(runtime)
        let before = try Data(contentsOf: f.url)
        let removed = f.system.windows.removeLast()
        f.system.desktopObservation?.windowMembership[removed.id] = nil
        try await f.run(.save(nil), on: runtime)
        #expect(f.prompts == ["Update Setup"])
        #expect(try Data(contentsOf: f.url) == before)
        var accepted = f.actions(runtime)
        accepted.present = { _ in .alertFirstButtonReturn }
        try await f.run(.save(nil), on: runtime, actions: accepted)
        #expect(runtime.setup.problem == nil)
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
        #expect(fresh.setup.summary != nil && fresh.keepsWorkspaces && fresh.setup.restoreOnLaunch == .off)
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
        #expect(runtime.setup.problem?.contains("Missing") == true)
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
        let original = try Data(contentsOf: f.url)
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
        try await f.run(.save(nil), on: runtime, actions: actions)
        if result == "recovered" {
            #expect(runtime.setup.problem == nil)
            #expect(f.visits == [f.extra, f.secondary])
            #expect(WorkspaceStore(url: f.url).load().compactMap(\.checkpoint).count == 2)
        } else {
            #expect(runtime.setup.problem != nil)
            #expect(try Data(contentsOf: f.url) == original)
        }
        if result == "empty start" { #expect(f.visits.isEmpty, "A save must not leave a desktop it cannot return to") }
        #expect(f.system.frameWriteCounts.isEmpty && f.prompts.isEmpty)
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
        runtime.setRestoreOnLaunch(.ask)
        let restarted = f.launch()
        #expect(restarted.setup.restoreOnLaunch == .ask && restarted.setup.summary == runtime.setup.summary)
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
        #expect(restarted.setup.restoreOnLaunch == .off)
    }

    @Test(arguments: ["changed", "missing", "interrupted", "moved", "rebound", "unknown", "write conflict"])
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
            case "missing": f.system.availableDisplays.removeLast()
            case "interrupted": runtime.cancelSetup()
            case "moved": f.system.windows[0].frame.origin.x += 20
            case "rebound":
                f.system.pickerBindingRevision += 1
                f.system.pickerReboundAt[f.system.windows[0].id] = f.system.pickerBindingRevision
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

    @Test func aDisconnectedScreenIsRetainedAcrossSaveAndReportedByRestore() async throws {
        let f = try Fixture()
        defer { f.app.close() }
        f.addWindow(on: f.primary)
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
        f.system.windows[0].frame.origin.x += 60
        try await f.run(.restore, on: restarted)
        #expect(restarted.setup.problem?.contains("unavailable") == true)
        #expect(f.system.windows[0].frame.origin.x == 90)
        #expect(f.visits.isEmpty && f.prompts.isEmpty)
    }
}
