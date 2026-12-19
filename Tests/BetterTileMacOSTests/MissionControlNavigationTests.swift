// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication)
struct MissionControlNavigationTests {
    private let display = DisplayID(rawValue: "1")
    private let home = NativeSpaceID(rawValue: 6)
    private let new = NativeSpaceID(rawValue: 12)

    private func read(_ values: [UInt64], current: UInt64 = 6) -> DesktopNavigation? {
        let ids = values.map(NativeSpaceID.init(rawValue:))
        var observation = NativeDesktopObservation(currentSpaceByDisplay: [display: .init(rawValue: current)],
                                                   knownSpacesByDisplay: [display: Set(ids)])
        observation.desktopOrder[display] = ids
        return DesktopNavigation(observation, display: display)
    }

    @Test func addsOnceAndSelectsTheVerifiedInsertionThenConfirmsArrival() async {
        var live = read([6, 4])
        var sent: [MissionControlNavigation.Button] = []
        var loading = true
        let operation = MissionControlNavigation(snapshot: { live }, open: { true }, press: { button, _ in
            if loading { loading = false; return .loading }
            sent.append(button)
            if button == .add { live = read([6, 12, 4]) }
            if button == .desktop(1) { live = read([12, 6, 4], current: 12) }
            return .issued
        }, pause: {})
        #expect(await operation.run(from: home, destination: nil) == new)
        #expect(sent == [.add, .desktop(1)])
    }

    @Test func visitsOrdinaryDesktopAfterFullScreenWithoutRenumberingButtons() async throws {
        let full = NativeSpaceID(rawValue: 7)
        let ids = [home, full, new]
        var observation = NativeDesktopObservation(currentSpaceByDisplay: [display: home],
            knownSpacesByDisplay: [display: Set(ids)], fullscreenSpaceIDs: [full])
        observation.desktopOrder[display] = ids
        let proof = try #require(DesktopNavigation(observation, display: display))
        #expect(proof.order == [home, new])
        #expect(!proof.canAdd)
        let entry = WorkspaceCatalog.Entry(name: "Research")
        #expect(WorkspacePreparation(baseline: proof, positions: [entry.id: 2], bindings: .init(entries: [entry])) == nil)
        var sent: [MissionControlNavigation.Button] = []
        let operation = MissionControlNavigation(snapshot: { DesktopNavigation(observation, display: display) },
            open: { true }, press: { button, _ in
                sent.append(button)
                observation.currentSpaceByDisplay[display] = new
                return .issued
            }, pause: {})
        #expect(await operation.run(from: home, destination: full) == nil)
        #expect(await operation.run(from: home, destination: new) == new)
        #expect(sent == [.desktop(2)])
        observation.currentSpaceByDisplay[display] = full
        #expect(DesktopNavigation(observation, display: display) == nil)
    }

    @Test func aMissingTransitionSampleAfterSelectionDoesNotRepeatThePress() async {
        var reads = 0
        var presses = 0
        let operation = MissionControlNavigation(snapshot: {
            reads += 1
            if reads == 3 { return nil }
            return read([6, 12], current: reads < 4 ? 6 : 12)
        }, open: { true }, press: { button, _ in
            #expect(button == .desktop(1))
            presses += 1
            return .issued
        }, pause: {})
        #expect(await operation.run(from: home, destination: new) == new)
        #expect(presses == 1)
    }

    @Test func existingVisitDoesNotAddOrRetry() async {
        var sent: [MissionControlNavigation.Button] = []
        let operation = MissionControlNavigation(snapshot: { read([6, 4, 12]) }, open: { true }, press: { button, _ in
            sent.append(button)
            return .issued
        }, pause: {})
        #expect(await operation.run(from: home, destination: new) == nil)
        #expect(sent == [.desktop(2)])
    }

    @Test(arguments: [[6, 4], [6, 12, 4, 14], [4, 6, 12], [6, 12], [6, 12, 12]])
    func uncertainCreationNeverRepeatsOrSelects(values: [UInt64]) async {
        var live = read([6, 4])
        var sent: [MissionControlNavigation.Button] = []
        let operation = MissionControlNavigation(snapshot: { live }, open: { true }, press: { button, _ in
            sent.append(button)
            live = read(values)
            return .issued
        }, pause: {})
        #expect(await operation.run(from: home, destination: nil) == nil)
        #expect(sent == [.add])
    }

    @Test func refusesStaleOriginMissingDestinationAndCapacityBeforeOpening() async {
        let operation = MissionControlNavigation(snapshot: { read(Array(1...16)) },
            open: { Issue.record("Unexpected open"); return false },
            press: { _, _ in Issue.record("Unexpected press"); return .cancelled }, pause: {})
        #expect(await operation.run(from: home, destination: nil) == nil)
        #expect(await operation.run(from: new, destination: home) == nil)
        #expect(await operation.run(from: home, destination: .init(rawValue: 33)) == nil)
        #expect(await operation.run(from: home, destination: home) == home)
    }

    @Test func stopsBeforePressIfObservationChangesOrAccessIsRevoked() async {
        var live = read([4, 6])
        let operation = MissionControlNavigation(snapshot: { live }, open: { true },
            press: { _, _ in Issue.record("Unexpected press"); return .cancelled }, pause: { live = nil })
        #expect(await operation.run(from: home, destination: nil) == nil)
        live = read([4, 6])
        var calls = 0
        let interrupted = MissionControlNavigation(snapshot: { live }, open: { true },
            press: { _, _ in calls += 1; return .cancelled }, pause: {})
        #expect(await interrupted.run(from: home, destination: nil) == nil)
        #expect(calls == 1)
    }
}

extension MissionControlNavigationTests {
    @Test func loginUsesOneAuthorizedSpareAddsOnlyOneAndKeepsCurrentDesktop() async throws {
        var live = try #require(read([6, 4, 7]))
        let entries = ["Open", "Spare", "New"].map { WorkspaceCatalog.Entry(name: $0) }
        var bindings = WorkspaceBindings(entries: entries)
        func observation(_ proof: DesktopNavigation) -> NativeDesktopObservation {
            var value = NativeDesktopObservation(currentSpaceByDisplay: [display: home],
                knownSpacesByDisplay: [display: Set(proof.order)])
            value.desktopOrder = [display: proof.order]
            return value
        }
        let paired = bindings.rebind(entries[0].id, to: .init(displayID: display, spaceID: home), observation: observation(live))
        #expect(paired)
        let positions = [entries[0].id: 1, entries[1].id: 3, entries[2].id: 5]
        let plan = try #require(WorkspacePreparation(baseline: live, positions: positions, bindings: bindings))
        #expect(plan.missing == [entries[2].id])
        var sent: [MissionControlNavigation.Button] = []
        let operation = MissionControlNavigation(snapshot: { live }, open: { true }, press: { button, _ in
            sent.append(button)
            if button == .add { live = read([6, 4, 7, 12])! }
            return .issued
        }, pause: {})
        let additions = try #require(await operation.prepare(plan))
        #expect(sent == [.add, .desktop(0)])
        let finished = bindings.finishPreparation(plan, additions: additions, observation: observation(live))
        #expect(finished)
        #expect(bindings.desktop(for: entries[2].id)?.spaceID == new)
        #expect(bindings.desktop(for: entries[1].id)?.spaceID.rawValue == 7)
        #expect(bindings.entry(for: .init(displayID: display, spaceID: .init(rawValue: 4))) == nil)
        let again = try #require(WorkspacePreparation(baseline: live, positions: positions, bindings: bindings))
        #expect(again.missing.isEmpty)
    }

    @Test(arguments: [[6, 4], [6, 4, 12, 13], [6, 12, 4], [4, 6, 12]])
    func loginStopsAfterAnUnverifiablePress(next: [UInt64]) async throws {
        var live = try #require(read([6, 4]))
        let item = WorkspaceCatalog.Entry(name: "Research")
        let plan = try #require(WorkspacePreparation(baseline: live, positions: [item.id: 3],
                                                      bindings: .init(entries: [item])))
        var sent: [MissionControlNavigation.Button] = []
        let operation = MissionControlNavigation(snapshot: { live }, open: { true }, press: { button, _ in
            sent.append(button)
            live = read(next)!
            return .issued
        }, pause: {})
        #expect(await operation.prepare(plan) == nil)
        #expect(sent == [.add])
    }
}
