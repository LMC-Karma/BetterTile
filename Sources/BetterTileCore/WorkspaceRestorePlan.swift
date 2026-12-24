// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// A review of remembered windows. The caller supplies the complete eligible
/// inventory after verifying identities, visibility and single-Space ownership.
/// A window can fill only a position on its own desktop. A complete review
/// still needs approval and fresh validation before any layout is applied.
public struct WorkspaceRestorePlan: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        public let id: WorkspaceID
        public let desktop: SavedLayoutDesktop
        public let capture: SavedLayoutDocument

        public init(id: WorkspaceID, desktop: SavedLayoutDesktop, capture: SavedLayoutDocument) {
            self.id = id
            self.desktop = desktop
            self.capture = capture
        }
    }

    public struct Slot: Hashable, Sendable {
        public let workspace: WorkspaceID
        public let role: String

        public init(workspace: WorkspaceID, role: String) {
            self.workspace = workspace
            self.role = role
        }
    }

    public struct Candidate: Equatable, Sendable {
        public let id: WindowID
        public let bundleID: String
        public let desktop: SavedLayoutDesktop

        public init(id: WindowID, bundleID: String, desktop: SavedLayoutDesktop) {
            self.id = id
            self.bundleID = bundleID
            self.desktop = desktop
        }
    }

    public private(set) var assignments: [Slot: WindowID] = [:]
    public private(set) var choicesNeeded: [Slot: [WindowID]] = [:]
    /// One entry per shortfall. When siblings compete for too few windows,
    /// later roles count as missing but can still be chosen for a window.
    public private(set) var missing: [Slot: String] = [:]
    public private(set) var isComplete = false

    public init?(targets: [Target], windows: [Candidate], choices: [Slot: WindowID] = [:]) {
        let desktops = Set(targets.map(\.desktop))
        guard !targets.isEmpty, Set(targets.map(\.id)).count == targets.count,
              Set(targets.map(\.desktop.spaceID)).count == targets.count else { return nil }

        var roles: [Role] = []
        for target in targets.sorted(by: { $0.desktop.spaceID < $1.desktop.spaceID }) {
            guard target.desktop.spaceID.rawValue > 0, !target.desktop.displayID.rawValue.isEmpty,
                  (try? WorkspaceContinuityRecovery(restoring: target.capture)) != nil else { return nil }
            for slot in target.capture.slots {
                guard case let .app(app) = slot.prefer.first else { return nil }
                roles.append(Role(slot: Slot(workspace: target.id, role: slot.id),
                                  desktop: target.desktop, bundleID: app))
            }
        }

        var known = Set<WindowID>()
        for window in windows {
            guard window.id.rawValue.contains(where: { !$0.isWhitespace }),
                  window.bundleID.contains(where: { !$0.isWhitespace }),
                  known.insert(window.id).inserted else { return nil }
        }

        let available = Dictionary(grouping: windows) { App(desktop: $0.desktop, id: $0.bundleID.lowercased()) }
        let requests = Dictionary(grouping: roles) { App(desktop: $0.desktop, id: $0.bundleID.lowercased()) }
        var pending = choices
        for (app, group) in requests {
            guard review(group, windows: available[app] ?? [], pending: &pending) else { return nil }
        }
        guard pending.isEmpty else { return nil }

        // Apply would also arrange any eligible extra left on a target.
        let claimed = Set(assignments.values)
        isComplete = assignments.count == roles.count && windows.allSatisfy {
            !desktops.contains($0.desktop) || claimed.contains($0.id)
        }
    }

    private mutating func review(
        _ group: [Role], windows: [Candidate], pending: inout [Slot: WindowID]
    ) -> Bool {
        var free = group
        var candidates = windows.map(\.id).sorted()
        for role in group {
            guard let id = pending.removeValue(forKey: role.slot) else { continue }
            guard let index = candidates.firstIndex(of: id) else { return false }
            assignments[role.slot] = id
            candidates.remove(at: index)
            free.removeAll { $0.slot == role.slot }
        }

        // Count the shortage without assigning any sibling by order.
        for role in free.dropFirst(candidates.count) { missing[role.slot] = role.bundleID }
        guard !candidates.isEmpty else { return true }
        // A single option can still be shared by several unfilled roles.
        if free.count == 1, candidates.count == 1 {
            assignments[free[0].slot] = candidates[0]
        } else {
            for role in free { choicesNeeded[role.slot] = candidates }
        }
        return true
    }

    private struct Role {
        let slot: Slot
        let desktop: SavedLayoutDesktop
        let bundleID: String
    }

    private struct App: Hashable {
        let desktop: SavedLayoutDesktop
        let id: String
    }
}
