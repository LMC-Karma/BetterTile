// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// Immutable evidence for one visit. Every other Space, desktop and display
/// must stay as it was when the visit began.
public struct DesktopRoute: Equatable, Sendable {
    public let origin: SavedLayoutDesktop
    public let destination: NativeSpaceID

    private let initial: NativeDesktopObservation

    public init?(from origin: SavedLayoutDesktop, to destination: NativeSpaceID,
                 observation: NativeDesktopObservation) {
        let display = origin.displayID
        guard let navigation = DesktopNavigation(observation, display: display),
              navigation.current == origin.spaceID, destination != origin.spaceID,
              navigation.order.contains(destination),
              Set(observation.currentSpaceByDisplay.keys) == Set(observation.knownSpacesByDisplay.keys),
              observation.currentSpaceByDisplay.allSatisfy({ key, current in
                  observation.knownSpacesByDisplay[key]?.contains(current) == true
                      && (key == display || !navigation.missionControlOrder.contains(current))
              }) else { return nil }
        self.origin = origin
        self.destination = destination
        var topology = observation
        topology.windowMembership = [:]
        initial = topology
    }

    /// `current` is the origin before the visit and the destination after it.
    public func agrees(with observation: NativeDesktopObservation, at current: NativeSpaceID) -> Bool {
        guard current == origin.spaceID || current == destination, initial.desktopOrder == observation.desktopOrder,
              initial.knownSpacesByDisplay == observation.knownSpacesByDisplay,
              initial.fullscreenSpaceIDs == observation.fullscreenSpaceIDs else { return false }
        var expected = initial.currentSpaceByDisplay
        expected[origin.displayID] = current
        return expected == observation.currentSpaceByDisplay
    }
}
