/// A transient observation shared by the switcher and Dock. Only the caller's
/// verified live windows can create rows. A remembered tab cannot create one.
public struct WindowInventory: Sendable {
    public enum Location: Equatable, Sendable {
        case visible
        case remote
        case unknown
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public let id: WindowID
        public let processIdentifier: Int32
        public let bundleIdentifier: String?
        /// For presentation during this observation only.
        public let title: String
        public let displayID: DisplayID
        public let spaces: Set<NativeSpaceID>
        public let location: Location
        public let isHiddenTab: Bool
        fileprivate let hasActionEvidence: Bool

        /// WindowServer can confirm a window on another desktop before its
        /// app provides an Accessibility element. Only a visit can reveal it.
        public let requiresVisit: Bool
        public var canCloseOrMinimize: Bool { canShowPicture && !requiresVisit }
        /// An existing layout can verify its own tab without revealing its
        /// picture or granting it an action in a picker.
        public var hasLayoutEvidence: Bool { hasActionEvidence && !requiresVisit && !requiresManualSelection }
        public var canShowPicture: Bool { hasActionEvidence && !isHiddenTab && !requiresManualSelection }
        public let isMinimized: Bool
        public let isFullScreen: Bool
        public let isHidden: Bool
        fileprivate let sessionID: DesktopSessionID?
        fileprivate let currentSpace: NativeSpaceID?

        fileprivate var requiresManualSelection: Bool {
            isMinimized || isFullScreen || isHidden
        }

        /// A visit reaches a desktop by activating an app with such a window there.
        public func canShow(_ desktop: SavedLayoutDesktop) -> Bool {
            displayID == desktop.displayID && spaces == [desktop.spaceID] && !requiresManualSelection && !isHiddenTab
        }
    }

    public enum Decision: Equatable, Sendable {
        case focus(WindowID)
        case selectTab(WindowID)
        case visitAndRecheck(displayID: DisplayID, spaceID: NativeSpaceID)
        case manual
        case cancel
    }

    public let revision: UInt64
    public let rows: [Row]

    /// Supply windows in recency order, using launch-bound WindowIDs. Pass
    /// on-screen evidence separately so missing native membership never makes
    /// a window on an unknown desktop appear local. Advance revision on each
    /// new observation, including a fresh read after visiting a Space.
    /// Offscreen evidence must come from a matching WindowServer owner.
    /// Absence from the visible set alone never authorizes an action.
    /// A public-API fallback can still offer focus without exact visibility.
    public init(
        revision: UInt64,
        verifiedWindows: [WindowSnapshot],
        visibleWindowIDs: Set<WindowID>,
        confirmedOffscreenIDs: Set<WindowID> = [],
        visitOnlyIDs: Set<WindowID> = [],
        hasExactVisibility: Bool = true,
        desktop: NativeDesktopObservation? = nil,
        sessions: LayoutSessionStore = LayoutSessionStore()
    ) {
        self.revision = revision
        let active = sessions.sessions
        var hidden: [DesktopSessionID: Set<WindowID>] = [:]
        var owners: [SavedLayoutDesktop: DesktopSessionID] = [:]
        for display in active.keys {
            for session in sessions.allSessions(for: display) {
                if let space = session.nativeSpaceID {
                    owners[SavedLayoutDesktop(displayID: display, spaceID: space)] = session.id
                } else if active[display]?.id != session.id {
                    continue
                }
                if session.mode == .tabbed {
                    hidden[session.id] = session.tabbedState?.hiddenWindowIDs
                }
            }
        }

        rows = Self.uniqueWindows(verifiedWindows).compactMap { window in
            let spaces = desktop?.windowMembership[window.id] ?? []
            let (display, observed) = Self.locate(
                window.displayID, spaces: spaces, visible: visibleWindowIDs.contains(window.id), desktop: desktop
            )
            let current = desktop?.currentSpace(on: display)
            let exclusive = spaces.count == 1 ? spaces.first : nil
            var sessionID = exclusive.flatMap { owners[SavedLayoutDesktop(displayID: display, spaceID: $0)] }
            var location = observed
            if observed == .visible, spaces.count <= 1, let session = active[display] {
                // A native switch may arrive before the layout store catches up.
                if let expected = session.nativeSpaceID, let current, expected != current {
                    location = .unknown
                } else if let owner = sessionID, owner != session.id {
                    location = .unknown
                } else {
                    sessionID = session.id
                }
            }
            let windowSpace = exclusive ?? (observed == .visible ? current : nil)
            let fullscreen = windowSpace.map { desktop?.fullscreenSpaceIDs.contains($0) == true } ?? false
            let visitOnly = visitOnlyIDs.contains(window.id)
            if visitOnly && (location != .remote || !hasExactVisibility || !confirmedOffscreenIDs.contains(window.id)
                || fullscreen || exclusive == nil) { return nil }
            return Row(
                id: window.id, processIdentifier: window.processIdentifier,
                bundleIdentifier: window.bundleIdentifier, title: window.title,
                displayID: display, spaces: spaces, location: location,
                isHiddenTab: sessionID.flatMap { hidden[$0] }?.contains(window.id) == true,
                hasActionEvidence: hasExactVisibility && (
                    (location == .visible && visibleWindowIDs.contains(window.id))
                    || (location == .remote && exclusive != nil && confirmedOffscreenIDs.contains(window.id))
                ),
                requiresVisit: visitOnly, isMinimized: window.isMinimized,
                isFullScreen: window.isFullScreen || fullscreen, isHidden: window.isHidden,
                sessionID: sessionID, currentSpace: current
            )
        }
    }

    /// App activation can reach this desktop only if every known window of
    /// this process is a verified member of that same inactive desktop.
    /// Keep windows rejected during inventory construction in the check.
    public func canActivateApplication(for id: WindowID, among windows: [WindowSnapshot],
                                       forDesktopOnly: Bool = false) -> Bool {
        guard let target = rows.first(where: { $0.id == id }), target.location == .remote,
              target.spaces.count == 1, let bundle = target.bundleIdentifier, !bundle.isEmpty else { return false }
        let process = target.processIdentifier
        let verified = Set(rows.lazy.filter { row in
            row.processIdentifier == process && row.bundleIdentifier == bundle && row.displayID == target.displayID
                && row.location == .remote && row.spaces == target.spaces && row.hasActionEvidence
                && (forDesktopOnly || !row.requiresVisit) && !row.requiresManualSelection && !row.isHiddenTab
        }.map(\.id))
        guard verified.contains(id) else { return false }
        let siblings = windows.filter { $0.processIdentifier == process }
        return siblings.count == verified.count && Set(siblings.map(\.id)) == verified
            && siblings.allSatisfy { $0.bundleIdentifier == bundle }
    }

    private static func locate(
        _ display: DisplayID, spaces: Set<NativeSpaceID>, visible: Bool, desktop: NativeDesktopObservation?
    ) -> (DisplayID, Location) {
        guard let desktop, !spaces.isEmpty else {
            return (display, visible ? .visible : .unknown)
        }
        guard spaces.count == 1, let space = spaces.first else {
            // Shared windows float. Never pick one of their Spaces to visit.
            guard visible, let current = desktop.currentSpace(on: display), spaces.contains(current)
            else { return (display, .unknown) }
            return (display, .visible)
        }

        // A window can straddle displays. Only a global Space can belong to
        // multiple displays, in which case the observed window display wins.
        let displays = desktop.knownSpacesByDisplay.compactMap { $0.value.contains(space) ? $0.key : nil }
        let owner = displays.count == 1 ? displays[0] : display
        guard displays.contains(owner), let current = desktop.currentSpace(on: owner),
              displays.allSatisfy({ desktop.currentSpace(on: $0) == current })
        else { return (display, .unknown) }
        if current == space { return (owner, .visible) }
        return (owner, visible ? .unknown : .remote)
    }

    /// First sighting sets the order and title. Contradictory identity or
    /// availability in one observation invalidates every copy of that ID.
    private static func uniqueWindows(_ windows: [WindowSnapshot]) -> [WindowSnapshot] {
        var seen: [WindowID: WindowSnapshot] = [:]
        var conflicts = Set<WindowID>()
        var ordered: [WindowID] = []
        for window in windows {
            if let first = seen[window.id] {
                if first.processIdentifier != window.processIdentifier ||
                    first.bundleIdentifier != window.bundleIdentifier ||
                    first.displayID != window.displayID ||
                    first.isMinimized != window.isMinimized ||
                    first.isFullScreen != window.isFullScreen ||
                    first.isHidden != window.isHidden {
                    conflicts.insert(window.id)
                }
            } else {
                seen[window.id] = window
                ordered.append(window.id)
            }
        }

        return ordered.compactMap { id in
            guard !id.rawValue.isEmpty, !conflicts.contains(id),
                  let window = seen[id], window.processIdentifier > 0 else { return nil }
            return window
        }
    }

    /// Resolve the original selection against a newer observation. After a
    /// visit, call this on the pre-visit inventory with the same ID and
    /// `afterVisit: true`. A failed arrival cannot request another visit.
    public func resolve(_ id: WindowID, in fresh: Self, afterVisit: Bool = false) -> Decision {
        guard fresh.revision > revision,
              let target = rows.first(where: { $0.id == id }),
              let current = fresh.rows.first(where: { $0.id == id }),
              current.processIdentifier == target.processIdentifier,
              current.bundleIdentifier == target.bundleIdentifier,
              current.displayID == target.displayID,
              current.spaces == target.spaces,
              current.sessionID == target.sessionID || (afterVisit && target.sessionID == nil)
        else { return .cancel }

        if afterVisit {
            guard target.location == .remote, current.location == .visible else { return .cancel }
        } else if target.currentSpace != current.currentSpace {
            return .cancel
        }
        guard target.location != .unknown, !target.requiresManualSelection,
              !current.requiresManualSelection else { return .manual }
        switch current.location {
        case .visible:
            return current.isHiddenTab ? .selectTab(id) : .focus(id)
        case .remote:
            guard let space = current.spaces.first else { return .manual }
            return .visitAndRecheck(displayID: current.displayID, spaceID: space)
        case .unknown:
            return .manual
        }
    }
}
