// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore

/// One complete picker read. A visit reservation binds the same opaque ID
/// to a launch and window number, but can only supply a choice for review.
struct WorkspaceRestoreInventory {
    let candidates: [WorkspaceRestorePlan.Candidate]
    let desktop: NativeDesktopObservation
    let source: WorkspaceObservation

    private let navigation: DesktopNavigation
    let provisional: Set<WindowID>
    enum Obstacle {
        case unreadable, shared, floating, protected, suspended

        func message(on name: String) -> String {
            switch self {
            case .unreadable: "An app on \(name) didn’t report all of its windows. Check the app and try again."
            case .shared: "A window on \(name) is shared across desktops. Give it one desktop before restoring."
            case .floating: "A window on \(name) is floating. Return it to the layout before restoring."
            case .protected: "Finish arranging the windows on \(name) before restoring."
            case .suspended: "Use Repair Layout on \(name) before restoring."
            }
        }
    }

    let obstacles: [NativeSpaceID: Obstacle]
    private var blocked: Dictionary<NativeSpaceID, Obstacle>.Keys { obstacles.keys }

    init?(_ source: WorkspaceObservation, on display: DisplayID, sessions: [LayoutSession],
          restoring: Set<NativeSpaceID> = [], completedTabs: [NativeSpaceID: Set<WindowID>] = [:],
          eligible: (WindowSnapshot) -> Bool = { $0.isEligible && !$0.isFloating }) {
        guard let desktop = source.desktop, let navigation = DesktopNavigation(desktop, display: display),
              !display.rawValue.isEmpty else { return nil }
        let observed = Set(source.windows.map(\.id))
        guard observed.count == source.windows.count else { return nil }
        let ordinary = Set(navigation.order)
        let rows = Dictionary(uniqueKeysWithValues: source.inventory.rows.map { ($0.id, $0) })
        var floating = Set<WindowID>()
        var protected = Set<WindowID>()
        var fixedTabs = [NativeSpaceID: Set<WindowID>]()
        var suspended = Set<NativeSpaceID>()
        for session in sessions {
            if session.automaticWritesSuspended && session.displayID == display {
                suspended.insert(session.nativeSpaceID ?? navigation.current)
            }
            floating.formUnion(session.bentoState.floatingWindowIDs)
            floating.formUnion(session.tabbedState?.floatingWindowIDs ?? [])
            floating.formUnion(session.automaticallyFloatingWindowIDs)
            protected.formUnion(session.excludedFocusWindowIDs)
            if session.mode == .tabbed {
                let members = session.windowIDs.union(session.tabbedState?.windowIDs ?? [])
                if let space = session.nativeSpaceID, session.displayID == display, restoring.contains(space),
                   fixedTabs[space] == nil, session.tabbedState != nil, !members.isEmpty,
                   members.allSatisfy({ desktop.windowMembership[$0] == [space] && observed.contains($0) }) {
                    // Keep an exact local tab in its own pane.
                    fixedTabs[space] = members
                } else {
                    protected.formUnion(members)
                }
            }
        }

        guard completedTabs.allSatisfy({ fixedTabs[$0.key] == $0.value }) else { return nil }

        // A retained membership with no picker read cannot prove an empty
        // target. Keep unrelated desktops available for an independent Restore.
        var obstacles = [NativeSpaceID: Obstacle]()
        for space in source.unresolvedPickerSpaces.values where ordinary.contains(space) {
            obstacles[space] = .unreadable
        }
        for (id, spaces) in desktop.windowMembership where !observed.contains(id) {
            for space in spaces.intersection(ordinary) { obstacles[space] = .unreadable }
        }

        var candidates: [WorkspaceRestorePlan.Candidate] = []
        var provisional = Set<WindowID>()
        for window in source.windows where eligible(window) {
            let id = window.id
            let spaces = desktop.windowMembership[id] ?? []
            guard spaces.count == 1, let space = spaces.first else {
                if spaces.isEmpty && window.displayID == display { return nil }
                for space in spaces.intersection(ordinary) { obstacles[space] = .shared }
                continue
            }
            guard ordinary.contains(space) else {
                if window.displayID == display && !desktop.fullscreenSpaceIDs.contains(space) { return nil }
                continue
            }

            guard !suspended.contains(space) else { continue }
            let inPlace = fixedTabs[space]?.contains(id) == true
            // Apply could otherwise pick up an unreviewed extra on arrival.
            guard window.displayID == display, !floating.contains(id), !protected.contains(id),
                  let row = rows[id], row.displayID == display, row.spaces == spaces,
                  row.location == (space == navigation.current ? .visible : .remote),
                  inPlace ? row.hasLayoutEvidence : row.canShowPicture,
                  row.processIdentifier == window.processIdentifier,
                  let bundle = row.bundleIdentifier, bundle == window.bundleIdentifier,
                  bundle.contains(where: { !$0.isWhitespace }),
                  !row.requiresVisit || source.bindingRevision > 0 else {
                obstacles[space] = floating.contains(id) ? .floating : protected.contains(id) ? .protected : .unreadable
                continue
            }
            if row.requiresVisit { provisional.insert(id) }
            candidates.append(.init(id: id, bundleID: bundle, desktop: .init(displayID: display, spaceID: space)))
        }
        for space in suspended.intersection(ordinary) { obstacles[space] = .suspended }
        self.source = source
        self.desktop = desktop
        self.navigation = navigation
        self.candidates = candidates
        self.provisional = provisional
        self.obstacles = obstacles
    }

    func agrees(with fresh: Self, targets: [WorkspaceRestorePlan.Target],
                assignments: [WorkspaceRestorePlan.Slot: WindowID], current: NativeSpaceID) -> Bool {
        let spaces = Set(targets.map(\.desktop.spaceID))
        guard fresh.source.inventory.revision > source.inventory.revision,
              fresh.source.bindingRevision >= source.bindingRevision,
              navigation.arrived(at: current, in: fresh.navigation), fresh.navigation.current == current,
              desktop.desktopOrder == fresh.desktop.desktopOrder,
              targets.allSatisfy({ $0.desktop.displayID == navigation.display }),
              spaces.isSubset(of: navigation.order), spaces.isDisjoint(with: blocked),
              spaces.isDisjoint(with: fresh.blocked),
              let plan = WorkspaceRestorePlan(targets: targets, windows: candidates, choices: assignments),
              plan.isComplete, plan.assignments == assignments else { return false }

        let selected = Set(assignments.values)
        let processes = Set(source.windows.filter { selected.contains($0.id) }.map(\.processIdentifier))
        let expected = desktop.windowMembership
        let onTargets = expected.filter { !spaces.isDisjoint(with: $0.value) }
        guard onTargets == fresh.desktop.windowMembership.filter({ !spaces.isDisjoint(with: $0.value) })
        else { return false }

        // Include siblings on other screens and every occupant of a target,
        // even when the picker excluded it from the list of candidates.
        func reviewed(_ window: WindowSnapshot) -> Bool {
            processes.contains(window.processIdentifier) || onTargets[window.id] != nil
        }
        let initial = source.windows.filter(reviewed)
        let live = fresh.source.windows.filter(reviewed)
        let byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        guard initial.count == live.count, initial.allSatisfy({ window in
            guard let live = byID[window.id] else { return false }
            return live.processIdentifier == window.processIdentifier && live.bundleIdentifier == window.bundleIdentifier
                && expected[window.id] == fresh.desktop.windowMembership[window.id]
        }) else { return false }

        let occupants = fresh.candidates.filter { spaces.contains($0.desktop.spaceID) || selected.contains($0.id) }
        let pendingVisits = fresh.provisional.intersection(selected)
        return Set(occupants.map(\.id)) == selected
            && pendingVisits.isSubset(of: provisional)
    }
}
