// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// The user reserves a numbered position, never a Space identity. Only an
/// explicit reservation permits using an existing desktop without visiting it.
public struct WorkspaceReservation: Hashable, Codable, Sendable {
    public let display: UUID
    public let position: Int

    public init(display: UUID, position: Int) {
        self.display = display
        self.position = position
    }
}

public struct WorkspacePreparation: Sendable {
    public let baseline: DesktopNavigation
    public let existing: [WorkspaceID: NativeSpaceID]
    public let missing: [WorkspaceID]

    public init?(baseline: DesktopNavigation, positions: [WorkspaceID: Int], bindings: WorkspaceBindings) {
        var available = Set(baseline.order)
        var existing: [WorkspaceID: NativeSpaceID] = [:]
        var missing: [WorkspaceID] = []
        guard baseline.order == baseline.missionControlOrder, !positions.isEmpty,
              Set(positions.values).count == positions.count else { return nil }
        for (id, position) in positions.sorted(by: { $0.value < $1.value }) {
            guard (1...16).contains(position),
                  bindings.catalog.entries.contains(where: { $0.id == id && !$0.remindAtSignIn }) else { return nil }
            if let bound = bindings.desktop(for: id) {
                guard bound.displayID == baseline.display, available.remove(bound.spaceID) != nil else { return nil }
                existing[id] = bound.spaceID
            } else if position <= baseline.order.count {
                let space = baseline.order[position - 1]
                let desktop = SavedLayoutDesktop(displayID: baseline.display, spaceID: space)
                guard bindings.entry(for: desktop) == nil, available.remove(space) != nil else { return nil }
                existing[id] = space
            } else {
                missing.append(id)
            }
        }
        guard baseline.order.count + missing.count <= 16 else { return nil }
        self.baseline = baseline
        self.existing = existing
        self.missing = missing
    }
}

/// A verified map for one explicit Save or Restore. Only UUIDs and ordinal
/// positions may be persisted. Full-screen Spaces never consume a position.
public struct WorkspaceSetupMap: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let desktop: SavedLayoutDesktop
        public let slot: WorkspaceReservation
        public let displayNumber: Int
    }

    public let screens: [DisplaySnapshot]
    public let items: [Item]
    public let navigation: [DisplayID: DesktopNavigation]
    /// Displays that stay in a full-screen app. Save and Restore leave them as they are.
    public let excluded: Set<DisplayID>

    public init?(screens: [DisplaySnapshot], observation: NativeDesktopObservation, leaving excluded: Set<DisplayID> = []) {
        guard !screens.isEmpty, Set(screens.map(\.id)).count == screens.count,
              Set(screens.map(\.id)) == Set(observation.currentSpaceByDisplay.keys),
              Set(observation.knownSpacesByDisplay.keys) == Set(observation.currentSpaceByDisplay.keys)
        else { return nil }
        var seen = Set<UUID>()
        var items = [Item]()
        var proofs = [DisplayID: DesktopNavigation]()
        for (index, screen) in screens.enumerated() {
            guard let uuid = screen.persistentIdentifier.flatMap(UUID.init(uuidString:)),
                  seen.insert(uuid).inserted, !screen.visibleFrame.isEmpty else { return nil }
            guard !excluded.contains(screen.id) else { continue }
            guard let proof = DesktopNavigation(observation, display: screen.id) else { return nil }
            proofs[screen.id] = proof
            for (number, space) in proof.order.enumerated() {
                items.append(Item(desktop: .init(displayID: screen.id, spaceID: space),
                                  slot: .init(display: uuid, position: number + 1), displayNumber: index + 1))
            }
        }
        self.screens = screens
        self.items = items
        self.navigation = proofs
        self.excluded = excluded
    }

    /// AppKit's main screen follows the key window during a desktop switch.
    /// Keep the same physical displays, order, scale and work areas.
    public static func sameDisplays(_ expected: [DisplaySnapshot], _ current: [DisplaySnapshot]) -> Bool {
        !expected.isEmpty && expected.elementsEqual(current) { before, after in
            var comparable = before
            comparable.isMain = after.isMain
            return comparable == after
        }
    }

    /// Visiting one display cannot change the order or current desktop on
    /// any of its neighbours.
    public func agrees(with observation: NativeDesktopObservation, visiting desktop: SavedLayoutDesktop? = nil) -> Bool {
        guard let fresh = WorkspaceSetupMap(screens: screens, observation: observation, leaving: excluded), items == fresh.items else {
            return false
        }
        if let desktop {
            guard let original = navigation[desktop.displayID], let live = fresh.navigation[desktop.displayID] else { return false }
            return original.arrived(at: desktop.spaceID, in: live)
                && navigation.allSatisfy { fresh.navigation[$0.key]?.missionControlOrder == $0.value.missionControlOrder }
        }
        return navigation == fresh.navigation
    }
}
