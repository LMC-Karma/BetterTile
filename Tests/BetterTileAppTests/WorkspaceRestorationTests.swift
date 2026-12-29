// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// What a restore checks while it places the windows of one desktop.
@MainActor @Suite(.appTestApplication) struct WorkspaceRestorationTests {
    typealias Operation = WorkspaceRestoration
    private let here = NativeSpaceID(rawValue: 2)
    private let away = NativeSpaceID(rawValue: 3)

    private func operation(_ runtime: WorkspaceRuntime, _ targets: [Operation.Target],
                           visit: @escaping @MainActor (SavedLayoutDesktop, NativeSpaceID, TimeInterval, () -> Bool)
                               async -> BetterTileModel.WorkspaceArrival? = { _, _, _, _ in Issue.record("Unexpected desktop visit"); return nil }) -> Operation {
        var actions = Operation.Actions(runtime: runtime)
        actions.inputIsQuiet = { _ in true }
        actions.pause = { await Task.yield() }
        actions.visit = visit
        actions.present = { _ in Issue.record("Unexpected confirmation"); return .alertSecondButtonReturn }
        return Operation(runtime: runtime, targets: targets,
                         since: ProcessInfo.processInfo.systemUptime, actions: actions) // real-time: the fake input ignores it
    }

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
        let (runtime, targets) = try savedTargets(f, modes: [.manual])
        let target = targets[0]
        let area = try #require(f.system.availableDisplays.first { $0.id == f.other.id }).visibleFrame
        var window = f.system.windows[0]
        window.frame = NormalizedRect(x: 0.1, y: 0.1, width: 0.5, height: 0.6).frame(in: area)
        let before = BTRect(x: 1100, y: 80, width: 400, height: 480)
        f.system.windows[0].frame = before
        var sibling = window
        sibling.id = .init(rawValue: "42:1:93")
        sibling.frame.origin.y += 200
        var checked = false
        f.model.savedLayoutInputCheckpoint = {
            guard f.system.frameWriteCounts[window.id] != nil, !checked || change != "extra sibling" else { return true }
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
        let operation = operation(runtime, [target])
        try await operation.run()
        #expect(checked && f.system.frameWriteCounts[sibling.id] == nil)
        if change == "complete" { #expect(f.system.restoreSweepCount >= 2) }
        if ["complete", "omitted sibling", "extra sibling"].contains(change) {
            // An app that hangs, or a new window, does not stop the others.
            #expect(operation.restored == [target.id] && operation.failures.isEmpty)
            #expect(f.system.windows[0].frame == window.frame)
        } else {
            #expect(operation.restored.isEmpty)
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
            guard preparations == 1 else { return }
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
            let operation = operation(runtime, targets)
            try await operation.run()
            // A new window needs a second look. The same app in a new window fits the same plan.
            #expect(preparations == (change == "sibling" ? 2 : 1) && operation.restored == [target.id])
            return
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
        let operation = operation(runtime, targets) { from, to, stamp, _ in
            f.system.desktopObservation?.currentSpaceByDisplay[from.displayID] = to
            f.model.beginActiveSpaceStabilization()
            await f.system.advance(by: .milliseconds(350))
            guard await f.system.waitFor({ !f.model.isStabilizingSpace }),
                  let source = f.model.observeWorkspace(), let observation = source.desktop else { return nil }
            return .init(desktop: .init(displayID: from.displayID, spaceID: to), observation: observation,
                         generation: source.generation, inputSince: stamp)
        }
        try await operation.run()
        #expect(operation.restored == targets.reversed().map(\.id) && operation.failures.isEmpty)
        #expect(f.model.activeMode(for: f.other.id) == last)
    }
}
