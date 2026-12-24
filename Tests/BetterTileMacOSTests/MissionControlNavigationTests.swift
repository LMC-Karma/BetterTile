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

    @Test func existingAndFullScreenTargetsDoNotUseTheCreationControls() async throws {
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
        #expect(await operation.run(from: home, destination: new) == nil)
        #expect(sent.isEmpty)
        observation.currentSpaceByDisplay[display] = full
        #expect(DesktopNavigation(observation, display: display) == nil)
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

    @Test func anExistingChoiceDoesNotPressEvenWhenButtonsAreReady() async {
        let operation = MissionControlNavigation(snapshot: { read([6, 4, 7, 12]) },
            open: { Issue.record("Unexpected overview"); return true },
            press: { _, _ in Issue.record("Unexpected press"); return .issued }, pause: {})
        for value in [4, 6, 7, 12, 99] {
            let destination = NativeSpaceID(rawValue: UInt64(value))
            let result = await operation.run(from: home, destination: destination)
            #expect(result == (destination == home ? home : nil))
        }
    }
}
