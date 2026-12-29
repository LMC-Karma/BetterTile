// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing

@Suite struct WorkspaceBindingsTests {
    private let desk = DisplayID(rawValue: "desk")
    private let laptop = DisplayID(rawValue: "laptop")
    private let first = NativeSpaceID(rawValue: 1)
    private let second = NativeSpaceID(rawValue: 2)
    private let fullscreen = NativeSpaceID(rawValue: 3)
    private let other = NativeSpaceID(rawValue: 4)

    private var current: SavedLayoutDesktop { .init(displayID: desk, spaceID: first) }
    private var next: SavedLayoutDesktop { .init(displayID: desk, spaceID: second) }
    private var external: SavedLayoutDesktop { .init(displayID: laptop, spaceID: other) }
    private var observation: NativeDesktopObservation {
        .init(currentSpaceByDisplay: [desk: first, laptop: other],
              knownSpacesByDisplay: [desk: [first, second, fullscreen], laptop: [other]],
              fullscreenSpaceIDs: [fullscreen])
    }

    @Test func renamePreservesIdentityOrderAndDefault() throws {
        var bindings = WorkspaceBindings()
        let work = try bindings.requireAssignment("  Work\n", to: current, observation: observation)
        let home = try bindings.requireAssignment("Home", to: external, observation: observation)
        #expect(bindings.entry(for: current)?.name == "Work")
        let assigned = bindings.setDefault("Focus.json", for: work, library: ["Focus.json"])
        #expect(assigned)
        #expect(bindings.assign(name: "Development", to: current, observation: observation) == work)
        #expect(bindings.catalog.entries.map(\.id) == [work, home])
        #expect(bindings.entry(for: current)?.name == "Development")
        #expect(bindings.desktop(for: work) == current)
        let missing = bindings.setDefault("Absent.json", for: work, library: [])
        #expect(!missing)
        let invalid = bindings.setDefault("../File.json", for: work, library: ["../File.json"])
        #expect(!invalid)
        #expect(bindings.entry(for: current)?.defaultLayoutFile == "Focus.json")
        let cleared = bindings.setDefault(nil, for: work, library: [])
        #expect(cleared)
        #expect(bindings.entry(for: current)?.defaultLayoutFile == nil)
    }

    @Test func ambiguousNamesCannotCreateOrRenameAnotherWorkspace() throws {
        var bindings = WorkspaceBindings()
        let work = try bindings.requireAssignment("Café", to: current, observation: observation)
        #expect(bindings.assign(name: "  CAFE ", to: external, observation: observation) == nil)
        #expect(bindings.assign(name: "\n \t", to: external, observation: observation) == nil)
        let home = try bindings.requireAssignment("Home", to: external, observation: observation)
        #expect(bindings.assign(name: "home", to: current, observation: observation) == nil)
        #expect(bindings.assign(name: "CAFÉ", to: current, observation: observation) == work)
        #expect(bindings.entry(for: external)?.id == home)
        #expect(bindings.catalog.entries.map(\.name) == ["CAFÉ", "Home"])
    }

    @Test func onlyTheVerifiedCurrentOrdinaryDesktopCanBeNamed() {
        var bindings = WorkspaceBindings()
        var invalid = observation
        invalid.knownSpacesByDisplay[desk] = [second]
        let zero = SavedLayoutDesktop(displayID: desk, spaceID: .init(rawValue: 0))
        let malformed = NativeDesktopObservation(currentSpaceByDisplay: [desk: zero.spaceID],
                                                 knownSpacesByDisplay: [desk: [zero.spaceID]])
        var full = observation
        full.currentSpaceByDisplay[desk] = fullscreen
        let fullDesktop = SavedLayoutDesktop(displayID: desk, spaceID: fullscreen)
        #expect(bindings.assign(name: "Hidden", to: next, observation: observation) == nil)
        #expect(bindings.assign(name: "Unknown", to: current, observation: invalid) == nil)
        #expect(bindings.assign(name: "Zero", to: zero, observation: malformed) == nil)
        #expect(bindings.assign(name: "Full", to: fullDesktop, observation: full) == nil)
        #expect(bindings.catalog.entries.isEmpty)
    }

    @Test func switchingSpacesPreservesBindingsUntilTheSpaceDisappears() throws {
        var bindings = WorkspaceBindings()
        let a = try bindings.requireAssignment("A", to: current, observation: observation)
        var switched = observation
        switched.currentSpaceByDisplay[desk] = second
        let b = try bindings.requireAssignment("B", to: next, observation: switched)
        #expect(bindings.desktop(for: a) == current)
        switched.knownSpacesByDisplay[desk] = [second]
        bindings.reconcile(switched)
        bindings.reconcile(observation)
        #expect(bindings.desktop(for: a) == nil)
        #expect(bindings.entry(for: current) == nil)
        #expect(bindings.desktop(for: b) == next)
        #expect(bindings.catalog.entries.map(\.id) == [a, b])
    }

    @Test func aDesktopThatIsGoneGivesUpItsName() throws {
        var bindings = WorkspaceBindings()
        let a = try bindings.requireAssignment("Play", to: current, observation: observation)
        bindings.releaseName(of: a)
        #expect(bindings.catalog.entries.map(\.name) == ["Play"], "It is still here")
        for name in ["Play (earlier)", "Play (earlier 2)"] {
            bindings.reconcile(nil)
            bindings.releaseName(of: try #require(bindings.catalog.entries.first { $0.hasName("play") }).id)
            #expect(bindings.catalog.entries.last?.name == name)
            _ = try bindings.requireAssignment("Play", to: current, observation: observation)
        }
        #expect(bindings.catalog.entries.first?.id == a)
        // The longest name that a file can hold.
        var long = WorkspaceBindings(entries: [.init(name: String(repeating: "é", count: 128))])
        long.releaseName(of: long.catalog.entries[0].id)
        #expect(long.catalog.entries[0].name.utf8.count <= 256 && long.catalog.entries[0].name.hasSuffix("é (earlier)"))
    }

    @Test func lossOfEvidenceInvalidatesOnlyAffectedBindings() throws {
        var original = WorkspaceBindings()
        let a = try original.requireAssignment("A", to: current, observation: observation)
        let b = try original.requireAssignment("B", to: external, observation: observation)
        var offline = observation
        offline.currentSpaceByDisplay[desk] = nil
        offline.knownSpacesByDisplay[desk] = nil
        var invalid = observation
        invalid.currentSpaceByDisplay[desk] = other
        var full = observation
        full.fullscreenSpaceIDs.insert(first)
        for changed in [offline, invalid, full] {
            var bindings = original
            bindings.reconcile(changed)
            #expect(bindings.desktop(for: a) == nil)
            #expect(bindings.desktop(for: b) == external)
        }
        original.reconcile(nil)
        #expect(original.desktop(for: a) == nil)
        #expect(original.desktop(for: b) == nil)
        #expect(original.catalog.entries.map(\.id) == [a, b])
    }

    @Test func explicitRebindingRequiresAnUnboundIDAndFreeCurrentDesktop() throws {
        var bindings = WorkspaceBindings()
        let a = try bindings.requireAssignment("A", to: current, observation: observation)
        let assigned = bindings.setDefault("Work.json", for: a, library: ["Work.json"])
        #expect(assigned)
        let moved = bindings.rebind(a, to: external, observation: observation)
        #expect(!moved)
        bindings.reconcile(nil)
        #expect(bindings.assign(name: "a", to: external, observation: observation) == nil)
        let hidden = bindings.rebind(a, to: next, observation: observation)
        #expect(!hidden)
        let unknown = bindings.rebind(WorkspaceID(), to: external, observation: observation)
        #expect(!unknown)
        let b = try bindings.requireAssignment("B", to: current, observation: observation)
        let occupied = bindings.rebind(a, to: current, observation: observation)
        #expect(!occupied)
        let rebound = bindings.rebind(a, to: external, observation: observation)
        #expect(rebound)
        #expect(bindings.entry(for: current)?.id == b)
        #expect(bindings.entry(for: external)?.id == a)
        #expect(bindings.entry(for: external)?.defaultLayoutFile == "Work.json")
    }

    @Test func sharedSpaceCannotBeClaimedFromAnotherDisplay() throws {
        var bindings = WorkspaceBindings()
        let a = try bindings.requireAssignment("A", to: current, observation: observation)
        let b = try bindings.requireAssignment("B", to: external, observation: observation)
        var shared = observation
        shared.currentSpaceByDisplay[laptop] = first
        shared.knownSpacesByDisplay[laptop] = shared.knownSpacesByDisplay[desk]
        let alias = SavedLayoutDesktop(displayID: laptop, spaceID: first)
        #expect(bindings.assign(name: "C", to: alias, observation: shared) == nil)
        let claimed = bindings.rebind(b, to: alias, observation: shared)
        #expect(!claimed)
        #expect(bindings.entry(for: alias) == nil)
        #expect(bindings.entry(for: current)?.id == a)
        #expect(bindings.desktop(for: b) == nil)
    }

}

private extension WorkspaceBindings {
    mutating func requireAssignment(
        _ name: String, to desktop: SavedLayoutDesktop, observation: NativeDesktopObservation
    ) throws -> WorkspaceID {
        let id = assign(name: name, to: desktop, observation: observation)
        return try #require(id)
    }
}
