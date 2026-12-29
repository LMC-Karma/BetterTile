// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// Immutable evidence for one trip. Desktop numbers skip full-screen Spaces,
/// while the system's next and previous commands include them.
public struct DesktopRoute: Equatable, Sendable {
    public let origin: SavedLayoutDesktop
    public let destination: NativeSpaceID
    public let stops: [NativeSpaceID]
    public let systemNumber: Int?

    private let initial: NativeDesktopObservation
    /// Every Space of the display in system order, full-screen ones included.
    private let order: [NativeSpaceID]
    /// The desktops that system numbers count. Empty with several displays.
    private let numbered: [NativeSpaceID]

    public init?(from origin: SavedLayoutDesktop, to destination: NativeSpaceID,
                 observation: NativeDesktopObservation) {
        let display = origin.displayID
        guard let navigation = DesktopNavigation(observation, display: display),
              navigation.current == origin.spaceID, destination != origin.spaceID,
              let number = navigation.order.firstIndex(of: destination),
              let start = navigation.missionControlOrder.firstIndex(of: origin.spaceID),
              let end = navigation.missionControlOrder.firstIndex(of: destination),
              Set(observation.currentSpaceByDisplay.keys) == Set(observation.knownSpacesByDisplay.keys),
              observation.currentSpaceByDisplay.allSatisfy({ key, current in
                  observation.knownSpacesByDisplay[key]?.contains(current) == true
                      && (key == display || !navigation.missionControlOrder.contains(current))
              }) else { return nil }
        self.origin = origin
        self.destination = destination
        stops = stride(from: start, through: end, by: end > start ? 1 : -1).map { navigation.missionControlOrder[$0] }
        // System numbering spans displays. A display-local label is only
        // an unambiguous global shortcut number with a single display.
        systemNumber = observation.currentSpaceByDisplay.count == 1 ? number + 1 : nil
        order = navigation.missionControlOrder
        numbered = systemNumber == nil ? [] : navigation.order
        var topology = observation
        topology.windowMembership = [:]
        initial = topology
    }

    public func agrees(with observation: NativeDesktopObservation, at current: NativeSpaceID) -> Bool {
        guard stops.contains(current) || isCloser(current), initial.desktopOrder == observation.desktopOrder,
              initial.knownSpacesByDisplay == observation.knownSpacesByDisplay,
              initial.fullscreenSpaceIDs == observation.fullscreenSpaceIDs else { return false }
        var expected = initial.currentSpaceByDisplay
        expected[origin.displayID] = current
        return expected == observation.currentSpaceByDisplay
    }

    /// The next Space toward the destination, also from just past it.
    public func next(after current: NativeSpaceID) -> NativeSpaceID? {
        guard stops.contains(current) || isCloser(current), let place = order.firstIndex(of: current),
              let end = order.firstIndex(of: destination), place != end else { return nil }
        return order[place + (end > place ? 1 : -1)]
    }

    /// Whether single steps would show a full-screen app.
    public var crossesFullScreen: Bool { !initial.fullscreenSpaceIDs.isDisjoint(with: stops) }

    public func goesRight(from current: NativeSpaceID) -> Bool {
        guard let place = order.firstIndex(of: current), let end = order.firstIndex(of: destination) else { return true }
        return end > place
    }

    /// The desktop to reach by its system number before the steps that are
    /// left. Nil when single steps are as short. A desktop on the way wins
    /// over one just past the destination.
    public func stopover(from current: NativeSpaceID, hasShortcut: (Int) -> Bool) -> (space: NativeSpaceID, number: Int)? {
        let choices = numbered.enumerated().filter { savesSteps($0.element, from: current) && hasShortcut($0.offset + 1) }
        let best = choices.min { a, b in
            let (near, far) = (distance(a.element), distance(b.element))
            return near == far ? goesRight(from: a.element) == goesRight(from: current)
                && goesRight(from: b.element) != goesRight(from: current) : near < far
        }
        return best.map { ($0.element, $0.offset + 1) }
    }

    /// Whether one move of this trip may end there.
    public func allows(_ next: NativeSpaceID, from current: NativeSpaceID) -> Bool {
        next == destination || next == self.next(after: current) || savesSteps(next, from: current)
    }

    /// Reaching the desktop takes one move. The steps after it must still
    /// make the whole trip shorter.
    private func savesSteps(_ space: NativeSpaceID, from current: NativeSpaceID) -> Bool {
        space != destination && numbered.contains(space) && distance(space) + 1 < distance(current)
    }

    /// Only a system number leads past the destination. The steps back can
    /// then cross a full-screen Space, which has no number.
    private func isCloser(_ space: NativeSpaceID) -> Bool {
        !numbered.isEmpty && distance(space) < stops.count - 1
    }

    private func distance(_ space: NativeSpaceID) -> Int {
        guard let place = order.firstIndex(of: space), let end = order.firstIndex(of: destination) else { return .max / 2 }
        return abs(end - place)
    }
}
