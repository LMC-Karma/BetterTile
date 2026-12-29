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

    public mutating func setDefaultMode(_ mode: WorkspaceDefaultMode?, for id: WorkspaceID) {
        guard var entry = catalog.entries.first(where: { $0.id == id }) else { return }
        entry.defaultMode = mode
        catalog.set(entry)
    }

    /// Inactive desktops need the exact display map that the user selected
    /// from. An ordinary command without a map still requires the current desktop.
    @discardableResult
    public mutating func assign(
        name: String, to desktop: SavedLayoutDesktop, observation: NativeDesktopObservation,
        selection: DesktopNavigation? = nil
    ) -> WorkspaceID? {
        reconcile(observation)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let selection {
            guard selection == DesktopNavigation(observation, display: desktop.displayID),
                  selection.order.contains(desktop.spaceID) else { return nil }
        } else if !observation.isCurrentOrdinaryDesktop(desktop) { return nil }

        let existing = entry(for: desktop)
        guard !catalog.entries.contains(where: { $0.id != existing?.id && $0.hasName(name) }) else { return nil }

        if var existing {
            existing.name = name
            existing.usesDesktopNumber = false
            catalog.set(existing)
            return existing.id
        }
        guard !isClaimed(desktop.spaceID) else { return nil }
        let entry = WorkspaceCatalog.Entry(name: name)
        catalog.set(entry)
        desktops[entry.id] = desktop
        return entry.id
    }

    /// Empty names use the verified desktop number. The stored fallback
    /// stays unique even when multiple displays each have a Desktop 1.
    public mutating func assignWorkspace(
        name: String, to desktop: SavedLayoutDesktop, observation: NativeDesktopObservation,
        selection: DesktopNavigation?, displayNumber: Int
    ) -> WorkspaceID? {
        let numbered = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var stored = name
        if numbered {
            guard let index = selection?.order.firstIndex(of: desktop.spaceID) else { return nil }
            let base = "Desktop \(index + 1)"
            let current = entry(for: desktop)?.id
            stored = base
            var suffix = 1
            while catalog.entries.contains(where: { $0.id != current && $0.hasName(stored) }) {
                stored = "\(base) · Display \(displayNumber)" + (suffix == 1 ? "" : " (\(suffix))")
                suffix += 1
            }
        }
        guard let id = assign(name: stored, to: desktop, observation: observation, selection: selection),
              var entry = entry(for: desktop) else { return nil }
        entry.usesDesktopNumber = numbered
        catalog.set(entry)
        return id
    }

    /// Another desktop takes the name of one that is gone. The settings of the one that is gone stay under a name that tells them apart.
    public mutating func releaseName(of id: WorkspaceID) {
        guard desktops[id] == nil, var entry = catalog.entries.first(where: { $0.id == id }) else { return }
        var base = entry.name, number = 1
        repeat {
            let suffix = number == 1 ? " (earlier)" : " (earlier \(number))"
            while base.utf8.count + suffix.utf8.count > 256 { base.removeLast() }
            entry.name = base + suffix
            number += 1
        } while catalog.entries.contains { $0.id != id && $0.hasName(entry.name) }
        catalog.set(entry)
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

    /// A live binding, including an explicit relink, takes priority over
    /// position. If a neighbor moved into a missing desktop’s slot, leave
    /// the missing workspace unpaired and reconnect the other displays.
    public mutating func connectExisting(_ positions: [WorkspaceID: WorkspaceReservation],
                                         in map: WorkspaceSetupMap) -> Bool {
        let available = Dictionary(uniqueKeysWithValues: map.items.map { ($0.slot, $0.desktop) })
        guard Set(positions.values).count == positions.count else { return false }
        var next = desktops
        for (id, slot) in positions {
            guard catalog.entries.contains(where: { $0.id == id && !$0.remindAtSignIn }) else { return false }
            if let owner = next[id] {
                guard map.items.contains(where: { $0.desktop == owner }) || map.excluded.contains(owner.displayID) else { return false }
                continue
            }
            guard let desktop = available[slot], !next.values.contains(desktop) else { continue }
            next[id] = desktop
        }
        desktops = next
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
