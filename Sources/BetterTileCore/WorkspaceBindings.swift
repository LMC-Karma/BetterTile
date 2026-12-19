// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// In-memory workspace names and defaults survive the loss of a desktop binding.
public struct WorkspaceBindings: Sendable {
    public private(set) var catalog = WorkspaceCatalog()
    private var desktops: [WorkspaceID: SavedLayoutDesktop] = [:]

    /// Startup restores the catalog only. Native Space IDs are session-local.
    public init(entries: [WorkspaceCatalog.Entry] = []) {
        catalog = WorkspaceCatalog(entries: entries)
    }

    public mutating func addUnbound(_ entry: WorkspaceCatalog.Entry) {
        guard !catalog.entries.contains(where: { $0.id == entry.id }) else { return }
        catalog.set(entry)
    }

    public mutating func setSignInReminder(_ enabled: Bool, for id: WorkspaceID) {
        guard var entry = catalog.entries.first(where: { $0.id == id }) else { return }
        entry.remindAtSignIn = enabled
        catalog.set(entry)
    }

    /// Name the current desktop or rename its workspace. An unbound name stays
    /// reserved until the user pairs that workspace by ID or removes it.
    @discardableResult
    public mutating func assign(
        name: String, to desktop: SavedLayoutDesktop, observation: NativeDesktopObservation
    ) -> WorkspaceID? {
        reconcile(observation)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, observation.isCurrentOrdinaryDesktop(desktop) else { return nil }

        let existing = entry(for: desktop)
        guard !catalog.entries.contains(where: {
            $0.id != existing?.id
                && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else { return nil }

        if var existing {
            existing.name = name
            catalog.set(existing)
            return existing.id
        }
        guard !isClaimed(desktop.spaceID) else { return nil }
        let entry = WorkspaceCatalog.Entry(name: name)
        catalog.set(entry)
        desktops[entry.id] = desktop
        return entry.id
    }

    /// Explicitly pair an unbound workspace with an unclaimed current desktop.
    @discardableResult
    public mutating func rebind(
        _ id: WorkspaceID, to desktop: SavedLayoutDesktop, observation: NativeDesktopObservation
    ) -> Bool {
        reconcile(observation)
        guard desktops[id] == nil, catalog.entries.contains(where: { $0.id == id }),
              observation.isCurrentOrdinaryDesktop(desktop), !isClaimed(desktop.spaceID) else { return false }
        desktops[id] = desktop
        return true
    }

    /// Commit a display as one unit. Never guess which Space another
    /// process added, reuse a claim or persist the resulting native IDs.
    public mutating func finishPreparation(
        _ plan: WorkspacePreparation, additions: [NativeSpaceID], observation: NativeDesktopObservation
    ) -> Bool {
        let display = plan.baseline.display
        guard let live = DesktopNavigation(observation, display: display), live.order == live.missionControlOrder,
              live.current == plan.baseline.current, additions.count == plan.missing.count,
              live.order == plan.baseline.order + additions else { return false }
        var next = self
        var pairs = plan.existing
        for (id, space) in zip(plan.missing, additions) { pairs[id] = space }
        for (id, space) in pairs {
            let desktop = SavedLayoutDesktop(displayID: display, spaceID: space)
            guard catalog.entries.contains(where: { $0.id == id && !$0.remindAtSignIn }) else { return false }
            if let existing = next.desktops[id] {
                guard existing == desktop else { return false }
            } else {
                guard !next.isClaimed(space) else { return false }
                next.desktops[id] = desktop
            }
        }
        self = next
        return true
    }

    public mutating func remove(_ id: WorkspaceID) {
        desktops[id] = nil
        catalog.remove(id)
    }

    @discardableResult
    public mutating func setDefault(_ file: String?, for id: WorkspaceID, library: Set<String>) -> Bool {
        guard var entry = catalog.entries.first(where: { $0.id == id }),
              entry.setDefaultLayoutFile(file, in: library) else { return false }
        catalog.set(entry)
        return true
    }

    public func desktop(for id: WorkspaceID) -> SavedLayoutDesktop? {
        desktops[id]
    }

    public func entry(for desktop: SavedLayoutDesktop) -> WorkspaceCatalog.Entry? {
        catalog.entries.first { desktops[$0.id] == desktop }
    }

    /// A hidden Space keeps its binding while the display still reports it.
    /// A later observation cannot restore an invalidated binding by itself.
    public mutating func reconcile(_ observation: NativeDesktopObservation?) {
        for (id, desktop) in desktops where observation?.verifiesOrdinaryDesktop(desktop) != true {
            desktops[id] = nil
        }
    }

    // A single native Space can appear on several displays.
    private func isClaimed(_ space: NativeSpaceID) -> Bool {
        desktops.values.contains { $0.spaceID == space }
    }
}

private extension NativeDesktopObservation {
    func isCurrentOrdinaryDesktop(_ desktop: SavedLayoutDesktop) -> Bool {
        currentSpace(on: desktop.displayID) == desktop.spaceID && verifiesOrdinaryDesktop(desktop)
    }

    func verifiesOrdinaryDesktop(_ desktop: SavedLayoutDesktop) -> Bool {
        guard desktop.spaceID.rawValue > 0,
              let current = currentSpace(on: desktop.displayID), current.rawValue > 0,
              let known = knownSpacesByDisplay[desktop.displayID] else { return false }
        return known.contains(current) && known.contains(desktop.spaceID) && !fullscreenSpaceIDs.contains(desktop.spaceID)
    }
}
