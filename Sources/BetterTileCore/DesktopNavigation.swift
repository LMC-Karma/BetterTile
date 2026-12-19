// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// A short-lived proof for a single Mission Control action. Reject unknown
/// ordering, shared desktops, and any unrelated Space change during creation.
public struct DesktopNavigation: Equatable, Sendable {
    public let display: DisplayID
    /// Only ordinary desktops receive numbers. Mission Control also has a
    /// button for each full-screen Space, including ones between desktops.
    public let order: [NativeSpaceID]
    public let missionControlOrder: [NativeSpaceID]
    public let current: NativeSpaceID
    private let active: [DisplayID: NativeSpaceID]
    private let known: [DisplayID: Set<NativeSpaceID>]
    private let fullscreen: Set<NativeSpaceID>

    public init?(_ observation: NativeDesktopObservation, display: DisplayID) {
        guard let buttons = observation.desktopOrder[display], buttons.count <= 256,
              let current = observation.currentSpace(on: display),
              let spaces = observation.knownSpacesByDisplay[display], buttons.count == spaces.count,
              Set(buttons) == spaces, !spaces.contains(where: { $0.rawValue == 0 }),
              observation.knownSpacesByDisplay.allSatisfy({ $0.key == display || spaces.isDisjoint(with: $0.value) })
        else { return nil }
        let order = buttons.filter { !observation.fullscreenSpaceIDs.contains($0) }
        guard order.contains(current), order.count <= 16 else { return nil }
        self.display = display
        self.order = order
        missionControlOrder = buttons
        self.current = current
        active = observation.currentSpaceByDisplay
        known = observation.knownSpacesByDisplay
        fullscreen = observation.fullscreenSpaceIDs
    }

    public var canAdd: Bool { order.count < 16 && order == missionControlOrder }

    public func addition(in next: Self) -> NativeSpaceID? {
        guard canAdd, display == next.display, active == next.active, fullscreen == next.fullscreen,
              known.keys == next.known.keys, known.allSatisfy({ $0.key == display || next.known[$0.key] == $0.value }),
              next.order.count == order.count + 1,
              let added = next.order.first(where: { !order.contains($0) }),
              next.order.filter({ $0 != added }) == order else { return nil }
        return added
    }

    public func arrived(at space: NativeSpaceID, in next: Self) -> Bool {
        var expected = active
        expected[display] = space
        return display == next.display && known == next.known && fullscreen == next.fullscreen
            && next.active == expected && order.contains(space)
    }
}
