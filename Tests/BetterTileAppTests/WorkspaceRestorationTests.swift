// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor private final class RestoreLauncher: PaneApplicationLaunching {
    var launches: [String] = []
    var launched: (() -> Void)?
    var running = Set<String>()
    var alive = true
    var instance = PaneApplicationInstance(processIdentifier: 42, launchDate: Date(timeIntervalSinceReferenceDate: 12))
    func runningApplicationBundleIdentifiers() -> Set<String> { running }
    func runningInstances(of application: ApplicationChoice) -> [PaneApplicationInstance] {
        running.contains(application.id) ? [instance] : []
    }
    func isAlive(_ instance: PaneApplicationInstance, of application: ApplicationChoice) -> Bool {
        alive && running.contains(application.id) && instance == self.instance
    }
    func launch(_ application: ApplicationChoice) async throws -> PaneApplicationInstance {
        launches.append(application.id)
        running.insert(application.id)
        launched?()
        return instance
    }
}

@MainActor @Suite(.appTestApplication) struct WorkspaceRestorationTests {
    typealias Operation = WorkspaceRestoration
    private let here = NativeSpaceID(rawValue: 2)
    private let away = NativeSpaceID(rawValue: 3)

    private func prepare(_ f: SavedLayoutActionFixture) -> WorkspaceRuntime {
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, away]
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, away]
        let runtime = WorkspaceRuntime(model: f.model)
        return runtime
    }

    private func remember(_ runtime: WorkspaceRuntime, name: String = "Library") throws -> Operation.Target {
        let (desktop, observation) = try #require(runtime.model.workspaceDesktop(on: .init(rawValue: "other")))
        let assignment = runtime.bindings.assign(name: name, to: desktop, observation: observation)
        let owner = try #require(assignment)
        try #require(runtime.remember(owner, on: desktop))
        return try #require(runtime.restoreTarget(owner))
    }

    private func actions(_ runtime: WorkspaceRuntime) -> Operation.Actions {
        var actions = Operation.Actions(runtime: runtime)
        actions.inputIsQuiet = { _ in true }
        actions.pause = { await Task.yield() }
        actions.visit = { _, _, _, _ in Issue.record("Unexpected desktop visit"); return nil }
        actions.present = { _ in Issue.record("Unexpected confirmation"); return .alertSecondButtonReturn }
        actions.match = { _, _, _, _ in Issue.record("Unexpected match"); return nil }
        return actions
    }

    @Test(arguments: ["confirm", "cancel", "interrupted", "topology", "replace", "new sibling"])
    func rechecksTheReviewBeforeApplyingPositions(_ change: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = prepare(f)
        let target = try remember(runtime)
        let original = f.system.windows[0].frame
        f.system.windows[0].frame = .init(x: 1100, y: 80, width: 400, height: 480)
        var quiet = true
        var steps = [String]()
        var actions = actions(runtime)
        actions.inputIsQuiet = { _ in quiet }
        actions.present = { prompt in
            #expect(f.system.frameWriteCounts.isEmpty)
            steps.append(prompt.action)
            switch change {
            case "cancel": return .alertSecondButtonReturn
            case "interrupted": quiet = false
            case "topology": f.system.desktopObservation?.desktopOrder[f.other.id] = [away, here]
            case "replace", "new sibling":
                var extra = f.system.windows[0]
                extra.id = .init(rawValue: "42:99:2")
                if change == "replace" {
                    f.system.windows = []
                    f.system.desktopObservation?.windowMembership = [:]
                }
                f.system.windows.append(extra)
                f.system.desktopObservation?.windowMembership[extra.id] = [here]
            default: break
            }
            return .alertFirstButtonReturn
        }
        let operation = try #require(Operation(runtime: runtime, targets: [target], actions: actions))
        let outcome = await operation.run()
        #expect(steps == ["Restore"])
        if change == "confirm" {
            #expect(outcome == .restored)
            #expect(operation.restored == [target.id])
            #expect(f.system.windows[0].frame == original)
            #expect(f.model.savedLayoutApplier?.lastPlan?.targetSession.mode == target.capture.mode)
        } else {
            if change == "cancel" { #expect(outcome == .cancelled) }
            #expect(outcome != .restored && operation.restored.isEmpty)
            #expect(f.system.frameWriteCounts.isEmpty)
        }
    }

    @Test(arguments: ["restore", "cancel open", "cancel restore", "stopped app", "wrong process", "already running",
                      "unknown launch", "cancel during approval"])
    func opensOnceAndWaitsForTheReviewedProcess(_ change: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = prepare(f)
        let target = try remember(runtime)
        var window = f.system.windows[0]
        window.frame = .init(x: 1140, y: 100, width: 400, height: 420)
        let bundle = try #require(window.bundleIdentifier)
        let app = ApplicationChoice(bundleIdentifier: bundle, name: "Editor", url: f.root.appendingPathComponent("Editor.app"))
        f.model.savedLayoutApplier?.application = { _ in app }
        f.system.windows = []
        f.system.desktopObservation?.windowMembership = [:]
        let launcher = RestoreLauncher()
        launcher.instance = .init(processIdentifier: window.processIdentifier + (change == "wrong process" ? 1 : 0),
                                  launchDate: change == "unknown launch" ? nil : Date(timeIntervalSinceReferenceDate: 12))
        if change == "already running" { launcher.running.insert(bundle) }
        launcher.launched = {
            f.system.windows = [window]
            f.system.desktopObservation?.windowMembership = [window.id: [here]]
        }
        var actions = actions(runtime)
        var steps = [String]()
        var samples = 0
        actions.pause = { samples += 1 }
        actions.present = { prompt in
            steps.append(prompt.action)
            #expect(prompt.detail.contains("Display 2"))
            #expect(f.system.frameWriteCounts.isEmpty)
            if steps.count == 2 {
                #expect(samples >= 2)
                if change == "stopped app" { launcher.alive = false }
                if change == "cancel restore" { return .alertSecondButtonReturn }
            } else if change == "cancel open" { return .alertSecondButtonReturn }
            if change == "cancel during approval" { withUnsafeCurrentTask { $0?.cancel() } }
            return .alertFirstButtonReturn
        }
        let operation = try #require(Operation(runtime: runtime, targets: [target], launcher: launcher, actions: actions))
        let outcome = await Task { @MainActor in await operation.run() }.value
        if change == "cancel during approval" {
            #expect(outcome == .cancelled)
            #expect(launcher.launches.isEmpty && steps == ["Open & Review"] && f.system.frameWriteCounts.isEmpty)
            return
        }
        #expect(launcher.launches == (["cancel open", "already running"].contains(change) ? [] : [bundle]))
        if ["unknown launch", "wrong process"].contains(change) { #expect(steps == ["Open & Review"]) }
        if change == "restore" {
            #expect(steps == ["Open & Review", "Restore"])
            #expect(outcome == .restored)
        } else {
            #expect(outcome != .restored && f.system.frameWriteCounts.isEmpty)
        }
    }
}

extension WorkspaceRestorationTests {
    @Test(arguments: ["success", "wrong destination", "changed membership", "second visit failed", "display changed"])
    func visitsTheOtherWorkspaceFirstAndReportsOnlyCompletedWork(_ change: String) async throws {
        let f = try SavedLayoutActionFixture(system: makeManualWindowSystem(drivingPolicyDeadlines: true))
        f.model.configuration.defaultLayoutMode = .manual
        defer { f.close() }
        let runtime = prepare(f)
        let first = try remember(runtime)
        let local = f.system.windows[0]
        var remote = local
        remote.id = .init(rawValue: "42:1:2")
        remote.frame = .init(x: 1010, y: 100, width: 460, height: 640)
        f.system.windows.append(remote)
        f.system.desktopObservation?.windowMembership[remote.id] = [away]
        f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = away
        let second = try remember(runtime, name: "Writing")
        f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = here
        f.system.windows[0].frame = .init(x: 1130, y: 140, width: 430, height: 400)
        f.system.windows[1].frame = .init(x: 1140, y: 170, width: 500, height: 460)
        var actions = actions(runtime)
        var visits = [NativeSpaceID]()
        var confirmed = 0
        actions.present = { prompt in
            #expect(prompt.action == "Restore" && prompt.title == "Restore 2 workspaces?")
            confirmed += 1
            return .alertFirstButtonReturn
        }
        actions.visit = { from, to, stamp, _ in
            guard let source = f.model.observeWorkspace() else { return nil }
            #expect(from.spaceID == source.desktop?.currentSpace(on: from.displayID))
            #expect(confirmed == 1)
            visits.append(to)
            if visits.count == 2 && change == "second visit failed" { return nil }
            if change == "display changed" { f.system.availableDisplays.removeLast() }
            if change == "changed membership" { f.system.desktopObservation?.windowMembership[local.id] = [to] }
            if change != "wrong destination" { f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = to }
            f.model.beginActiveSpaceStabilization()
            await f.system.advance(by: .milliseconds(350))
            guard await f.system.waitFor({ !f.model.isStabilizingSpace }),
                  let arrival = f.model.observeWorkspace(), let desktop = arrival.desktop else { return nil }
            return .init(desktop: .init(displayID: from.displayID, spaceID: to), observation: desktop,
                         generation: arrival.generation, inputSince: stamp)
        }
        let operation = try #require(Operation(runtime: runtime, targets: [first, second], actions: actions))
        let result = await operation.run()
        #expect(confirmed == 1)
        if change == "success" {
            #expect(result == .restored)
            #expect(visits == [away, here] && operation.restored == [second.id, first.id])
            #expect(f.system.windows == [local, remote])
        } else if change == "second visit failed" {
            #expect(result != .restored && operation.restored == [second.id])
            #expect(visits == [away, here])
            #expect(f.system.windows[1].frame == remote.frame)
            #expect(f.system.frameWriteCounts[local.id] == nil)
        } else {
            #expect(visits == [away])
            #expect(result != .restored && operation.restored.isEmpty)
            #expect(f.system.frameWriteCounts.isEmpty)
        }
    }

    @Test func aMatchNeedsADifferentOfferedWindowForEachPosition() {
        let a = WindowID(rawValue: "a"), b = WindowID(rawValue: "b"), c = WindowID(rawValue: "c")
        let review = Operation.MatchReview(candidates: ["slot-1": [a, b], "slot-2": [a, b]])
        #expect(review.options(for: "slot-1", selections: [:]) == [a, b])
        #expect(review.options(for: "slot-2", selections: ["slot-1": b]) == [a])
        #expect(review.canSubmit(["slot-1": b, "slot-2": a]))
        for selection in [["slot-1": b], ["slot-1": b, "slot-2": b], ["slot-1": b, "slot-2": c]] {
            #expect(!review.canSubmit(selection))
        }
    }

    @Test(arguments: ["swap", "cancel", "duplicate", "replace while choosing"])
    func requiresDistinctReviewedChoicesForSimilarWindows(_ change: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = prepare(f)
        f.system.windows[0].title = "Draft"
        let a = f.system.windows[0]
        var b = a
        b.id = .init(rawValue: "42:1:2")
        b.frame = .init(x: 1020, y: 240, width: 480, height: 420)
        f.system.windows.append(b)
        f.system.desktopObservation?.windowMembership[b.id] = [here]
        let target = try remember(runtime)
        var actions = actions(runtime)
        var events: [String] = []
        actions.match = { document, review, rows, name in
            let candidates = review.candidates
            #expect(document == target.capture && name.contains("Library"))
            #expect(name.contains("Display 2"))
            #expect(candidates.count == 2 && candidates.values.allSatisfy { Set($0) == [a.id, b.id] })
            #expect(Set(rows.map(\.id)) == [a.id, b.id] && f.system.frameWriteCounts.isEmpty)
            #expect(Set(rows.map(\.displayTitle)).count == 2)
            #expect(rows.allSatisfy { $0.displayTitle.contains("Draft") })
            #expect(rows.first { $0.id == b.id }?.displayTitle.contains("Left · 480 × 420") == true)
            events.append("match")
            if change == "cancel" { return nil }
            if change == "replace while choosing" { f.system.windows[1].processIdentifier += 1 }
            // Capture assigns slot-1 to b, the first ID in lexical order.
            return ["slot-1": a.id, "slot-2": change == "duplicate" ? a.id : b.id]
        }
        actions.present = { prompt in
            #expect(f.system.frameWriteCounts.isEmpty)
            events.append(prompt.action)
            return .alertFirstButtonReturn
        }
        let operation = try #require(Operation(runtime: runtime, targets: [target], actions: actions))
        let outcome = await operation.run()
        #expect(events.first == "match")
        if change == "cancel" { #expect(outcome == .cancelled) }
        if change == "duplicate" {
            guard case .stopped(let problem) = outcome else { Issue.record("Invalid choices must explain why Restore stopped"); return }
            #expect(problem.contains("window"))
        }
        if change == "swap" {
            #expect(events == ["match", "Restore"])
            #expect(outcome == .restored)
            #expect(f.system.windows[0].frame == b.frame)
            #expect(f.system.windows[1].frame == a.frame)
        } else {
            #expect(outcome != .restored && f.system.frameWriteCounts.isEmpty)
        }
    }
}

extension WorkspaceRestorationTests {
    private func savedTargets(_ f: SavedLayoutActionFixture, modes: [LayoutMode]) throws -> (WorkspaceRuntime, [Operation.Target]) {
        let store = WorkspaceStore(url: f.root.appendingPathComponent("Workspaces.json"))
        let slots = [SavedLayoutSlot(id: "slot-1", bundleID: "com.example.Test")]
        let tabbed = SavedLayoutDocument(name: "Workspace", mode: .tabbed, layout: .group("group-1"),
            slots: slots, groups: [.init(id: "group-1", slots: ["slot-1"], selected: "slot-1")])
        let manual = SavedLayoutDocument(name: "Workspace", mode: .manual, slots: slots,
            windows: [.init(slot: "slot-1", rect: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.6))])
        let records = modes.enumerated().map { i, mode in
            WorkspaceStore.Record(id: UUID(), name: "Desktop \(i+1)", remindAtSignIn: false,
                checkpoint: mode == .tabbed ? tabbed : manual)
        }
        let defaults = MemoryDefaults()
        defaults.set(true, forKey: "BetterTileKeepWorkspaces")
        try #require(store.save(records))
        let runtime = WorkspaceRuntime(model: f.model, defaults: defaults, store: store)
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, away]
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, away]
        var result = [Operation.Target]()
        for (space, record) in zip([here, away], records) {
            let id = WorkspaceID(rawValue: record.id)
            f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = space
            let obs = try #require(f.system.desktopObservation)
            let rebound = runtime.bindings.rebind(id, to: .init(displayID: f.other.id, spaceID: space), observation: obs)
            try #require(rebound)
            result.append(try #require(runtime.restoreTarget(id)))
        }
        f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = here
        return (runtime, result)
    }

    @Test(arguments: ["lost membership", "extra sibling", "omitted sibling", "late rebound", "complete"])
    func restoreRechecksOccupantsAndExactMembershipAfterWriting(_ change: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = prepare(f)
        let target = try remember(runtime)
        let window = f.system.windows[0]
        let before = BTRect(x: 1100, y: 80, width: 400, height: 480)
        f.system.windows[0].frame = before
        var sibling = window
        sibling.id = .init(rawValue: "42:1:93")
        var checked = false
        f.model.savedLayoutInputCheckpoint = {
            guard f.system.frameWriteCounts[window.id] != nil else { return true }
            checked = true
            if change == "lost membership" {
                f.system.desktopObservation?.windowMembership[window.id] = nil
            } else if change == "late rebound" {
                f.system.pickerBindingRevision += 1
                f.system.pickerReboundAt[window.id] = f.system.pickerBindingRevision
            } else if change == "omitted sibling" {
                f.system.omittedVisibleBundles = [window.bundleIdentifier ?? ""]
            } else if change == "extra sibling" {
                f.system.windows.append(sibling)
                f.system.desktopObservation?.windowMembership[sibling.id] = [here]
            }
            return true
        }
        var actions = actions(runtime)
        actions.present = { _ in .alertFirstButtonReturn }
        let operation = try #require(Operation(runtime: runtime, targets: [target], actions: actions))
        let result = await operation.run()
        #expect(checked && f.system.frameWriteCounts[sibling.id] == nil)
        if change == "complete" { #expect(f.system.restoreSweepCount >= 2) }
        if change == "complete" {
            #expect(result == .restored && operation.restored == [target.id])
            #expect(f.system.windows[0].frame == window.frame)
        } else {
            #expect(result != .restored && operation.restored.isEmpty)
            if change == "late rebound" {
                // The logical ID was reused. Never roll back onto the replacement.
                #expect(f.system.frameWriteCounts[window.id] == 1)
                #expect(f.system.windows[0].frame == window.frame)
            } else {
                #expect(f.system.windows[0].frame == before)
            }
        }
    }

    @Test(arguments: [true, false], ["sibling", "reassigned", "returned"])
    func restoreRejectsAnUnreviewedWindowDuringAsyncPreparation(local: Bool, change: String) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let (runtime, targets) = try savedTargets(f, modes: [.tabbed])
        let target = targets[0]
        let original = f.system.windows[0]
        var preparations = 0
        f.model.savedLayoutApplier?.prepareAppGroups = {
            preparations += 1
            if change == "sibling" {
                var extra = original
                extra.id = .init(rawValue: "42:1:87")
                f.system.windows.append(extra)
                f.system.desktopObservation?.windowMembership[extra.id] = [here]
            } else {
                f.system.pickerBindingRevision += change == "returned" ? 2 : 1
                f.system.pickerReboundAt[original.id] = f.system.pickerBindingRevision
            }
        }
        if local {
            try #require(runtime.restore(target.id, on: target.desktop))
            await f.finish()
        } else {
            var actions = actions(runtime)
            actions.present = { _ in .alertFirstButtonReturn }
            let operation = try #require(Operation(runtime: runtime, targets: targets, actions: actions))
            let outcome = await operation.run()
            #expect(outcome != .restored && operation.restored.isEmpty)
        }
        #expect(preparations == 1)
        #expect(f.system.frameWriteCounts.isEmpty && f.system.raiseRequests.isEmpty)
        #expect(f.model.savedLayoutApplier?.lastPlan == nil)
        #expect(f.model.activeMode(for: f.other.id) != .tabbed)
    }

    @Test(arguments: [LayoutMode.manual, .tabbed])
    func committedTabbedWorkspaceRemainsVerifiedOnTheNextVisit(_ last: LayoutMode) async throws {
        let f = try SavedLayoutActionFixture(system: makeManualWindowSystem(drivingPolicyDeadlines: true))
        defer { f.close() }
        f.model.configuration.defaultLayoutMode = .manual
        let (runtime, targets) = try savedTargets(f, modes: [last, .tabbed])
        var other = f.system.windows[0]
        other.id = .init(rawValue: "42:1:7")
        f.system.windows.append(other)
        f.system.desktopObservation?.windowMembership[other.id] = [away]
        var actions = actions(runtime)
        actions.present = { _ in .alertFirstButtonReturn }
        actions.visit = { from, to, stamp, _ in
            f.system.desktopObservation?.currentSpaceByDisplay[from.displayID] = to
            f.model.beginActiveSpaceStabilization()
            await f.system.advance(by: .milliseconds(350))
            guard await f.system.waitFor({ !f.model.isStabilizingSpace }),
                  let source = f.model.observeWorkspace(), let observation = source.desktop else { return nil }
            return .init(desktop: .init(displayID: from.displayID, spaceID: to), observation: observation,
                         generation: source.generation, inputSince: stamp)
        }
        let operation = try #require(Operation(runtime: runtime, targets: targets, actions: actions))
        let result = await operation.run()
        #expect(operation.restored == targets.reversed().map(\.id))
        #expect(result == .restored)
        #expect(f.model.activeMode(for: f.other.id) == last)
    }

}
