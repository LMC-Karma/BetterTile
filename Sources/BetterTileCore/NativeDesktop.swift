/// Process-local identity for one native macOS Space. SkyLight identities are
/// not a persistence contract, so BetterTile never encodes this value.
public struct NativeSpaceID: RawRepresentable, Hashable, Sendable, Comparable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static func < (lhs: NativeSpaceID, rhs: NativeSpaceID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// What the windows on screen say while macOS still names the desktop that the user leaves.
public enum NativeDesktopMotion: Hashable, Sendable {
    /// A window of the incoming desktop is visible, or the windows of the departing desktop have left the screen.
    case sliding
    /// No window of the desktop is on screen. It is empty, or an empty desktop takes its place.
    case unclear
}

/// Validated, all-or-nothing native desktop topology for one observation.
public struct NativeDesktopObservation: Hashable, Sendable {
    public var currentSpaceByDisplay: [DisplayID: NativeSpaceID]
    public var knownSpacesByDisplay: [DisplayID: Set<NativeSpaceID>]
    /// The full Mission Control sequence of ordinary and full-screen Spaces.
    /// Unknown Space kinds and shared display lists have no verified order.
    public var desktopOrder: [DisplayID: [NativeSpaceID]] = [:]
    /// Missing entries mean unknown. Empty memberships are never stored.
    public var windowMembership: [WindowID: Set<NativeSpaceID>]
    public var fullscreenSpaceIDs: Set<NativeSpaceID>

    public init(
        currentSpaceByDisplay: [DisplayID: NativeSpaceID],
        knownSpacesByDisplay: [DisplayID: Set<NativeSpaceID>],
        windowMembership: [WindowID: Set<NativeSpaceID>] = [:],
        fullscreenSpaceIDs: Set<NativeSpaceID> = []
    ) {
        self.currentSpaceByDisplay = currentSpaceByDisplay
        self.knownSpacesByDisplay = knownSpacesByDisplay
        self.windowMembership = windowMembership.filter { !$0.value.isEmpty }
        self.fullscreenSpaceIDs = fullscreenSpaceIDs
    }

    public func currentSpace(on displayID: DisplayID) -> NativeSpaceID? {
        currentSpaceByDisplay[displayID]
    }

    public func isFullscreenSpace(on displayID: DisplayID) -> Bool {
        currentSpaceByDisplay[displayID].map(fullscreenSpaceIDs.contains) ?? false
    }

    public func allowsAutomaticLayout(on displayID: DisplayID) -> Bool {
        !isFullscreenSpace(on: displayID)
    }

    /// macOS names the next desktop only when it stands still, about half a second after the keys or the swipe.
    /// The windows on screen change at once. A display that is missing here shows the desktop that macOS names.
    /// - Parameter windows: The desktops of each window on screen.
    public func motion(ofWindowsOnScreen windows: [Set<NativeSpaceID>]) -> [DisplayID: NativeDesktopMotion] {
        let shown = Set(currentSpaceByDisplay.values)
        let coming = windows.filter { $0.isDisjoint(with: shown) }.reduce(into: Set<NativeSpaceID>()) { $0.formUnion($1) }
        return currentSpaceByDisplay.reduce(into: [:]) { motion, item in
            if knownSpacesByDisplay[item.key]?.isDisjoint(with: coming) == false { motion[item.key] = .sliding }
            // A window on every desktop says nothing about this one.
            else if !windows.contains([item.value]) { motion[item.key] = .unclear }
        }
    }

    /// A switch to an empty desktop has no incoming windows. Only a window that should still be on
    /// screen can show that the previous desktop is leaving. A sticky window cannot identify it.
    public func checkingForDepartures(_ motion: [DisplayID: NativeDesktopMotion],
                                      isMissing: (WindowID) -> Bool) -> [DisplayID: NativeDesktopMotion] {
        var result = motion
        for (display, state) in motion where state == .unclear {
            if exclusiveWindowIDs(on: display).contains(where: isMissing) { result[display] = .sliding }
        }
        return result
    }

    /// Live members of this desktop. Sticky and unknown memberships cannot
    /// corroborate a pane's presence in one particular layout session.
    public func exclusiveWindowIDs(on displayID: DisplayID) -> Set<WindowID> {
        guard let space = currentSpace(on: displayID) else { return [] }
        return Set(windowMembership.compactMap { id, spaces in
            spaces == [space] ? id : nil
        })
    }

    /// Removes windows that are known to belong to another Space. A window on
    /// several Spaces is sticky and therefore floats instead of joining Bento.
    /// Missing membership remains unknown and preserves the public-API result.
    ///
    /// With separate Spaces per display, a window's center can cross to a
    /// neighbouring display while the window still belongs to the current
    /// Space of the display it came from, for example during a drag. That
    /// window is on screen on a current Space, so it is kept and reported on
    /// its Space's display. Only a window whose Space is current on no display
    /// is removed.
    public func windowsOnCurrentSpaces(_ windows: [WindowSnapshot]) -> [WindowSnapshot] {
        windows.compactMap { window in
            guard let membership = windowMembership[window.id], !membership.isEmpty else {
                return window
            }
            guard membership.count == 1 else {
                var floating = window
                floating.isFloating = true
                return floating
            }
            if let current = currentSpaceByDisplay[window.displayID], membership.contains(current) {
                return window
            }
            guard let spaceDisplay = currentSpaceByDisplay.keys.sorted().first(where: {
                membership.contains(currentSpaceByDisplay[$0]!)
            }) else { return nil }
            var placed = window
            placed.displayID = spaceDisplay
            return placed
        }
    }
}
