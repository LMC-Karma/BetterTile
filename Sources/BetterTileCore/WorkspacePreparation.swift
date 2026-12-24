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

public struct WorkspaceSetupMap: Equatable, Sendable {
    /// AppKit's main screen follows the key window during a desktop switch.
    /// Keep the same physical displays, order, scale and work areas.
    public static func sameDisplays(_ expected: [DisplaySnapshot], _ current: [DisplaySnapshot]) -> Bool {
        !expected.isEmpty && expected.elementsEqual(current) { before, after in
            var comparable = before
            comparable.isMain = after.isMain
            return comparable == after
        }
    }
}
