// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing

@Suite struct DesktopRouteTests {
    private let display = DisplayID(rawValue: "main"), other = DisplayID(rawValue: "other")
    private let a = NativeSpaceID(rawValue: 17), full = NativeSpaceID(rawValue: 5)
    private let c = NativeSpaceID(rawValue: 31), d = NativeSpaceID(rawValue: 3)

    /// Two desktops with a full-screen Space between them, and a second display.
    private var topology: NativeDesktopObservation {
        var value = NativeDesktopObservation(currentSpaceByDisplay: [display: a, other: d],
            knownSpacesByDisplay: [display: [a, full, c], other: [d]], fullscreenSpaceIDs: [full])
        value.desktopOrder = [display: [a, full, c], other: [d]]
        return value
    }

    private func route(to destination: NativeSpaceID, in observation: NativeDesktopObservation) -> DesktopRoute? {
        DesktopRoute(from: .init(displayID: display, spaceID: a), to: destination, observation: observation)
    }

    @Test func aRouteNeedsAnotherDesktopOnTheSameDisplay() {
        #expect(route(to: c, in: topology)?.destination == c)
        for destination in [a, full, d, .init(rawValue: 99)] { #expect(route(to: destination, in: topology) == nil) }
        var moved = topology
        moved.currentSpaceByDisplay[display] = c
        #expect(route(to: c, in: moved) == nil, "The origin must be the current desktop")
        var mixed = topology
        mixed.currentSpaceByDisplay[other] = c
        #expect(route(to: c, in: mixed) == nil, "A Space belongs to one display")
    }

    @Test func aRouteAgreesOnlyAtItsStopsWithNothingElseChanged() throws {
        let path = try #require(route(to: c, in: topology))
        var arrived = topology
        arrived.currentSpaceByDisplay[display] = c
        arrived.windowMembership = [.init(rawValue: "new"): [c]]
        #expect(path.agrees(with: topology, at: a) && path.agrees(with: arrived, at: c))
        #expect(!path.agrees(with: topology, at: c) && !path.agrees(with: arrived, at: a))
        var between = topology
        between.currentSpaceByDisplay[display] = full
        #expect(path.stops == [a, full, c] && path.agrees(with: between, at: full))
        #expect(path.crossesFullScreen)
        between.fullscreenSpaceIDs = []
        between.currentSpaceByDisplay[display] = a
        #expect(route(to: c, in: between)?.crossesFullScreen == false)
        between = topology
        between.currentSpaceByDisplay[display] = full
        #expect(!path.agrees(with: between, at: d), "A desktop of another display is no stop")
        let changes: [(inout NativeDesktopObservation) -> Void] = [
            { $0.desktopOrder[display] = [c, full, a] },
            { $0.knownSpacesByDisplay[display]?.remove(full) },
            { $0.fullscreenSpaceIDs = [] },
            { $0.currentSpaceByDisplay[other] = full }
        ]
        for change in changes {
            var live = arrived
            change(&live)
            #expect(!path.agrees(with: live, at: c))
        }
    }
}
