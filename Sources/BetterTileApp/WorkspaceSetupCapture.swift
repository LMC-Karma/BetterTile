// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation

/// Build a single transient draft for all connected displays. No disk writes
/// and no change to the workspace catalog until the entire draft is verified.
@MainActor final class WorkspaceSetupCapture {
    struct Desktop: Equatable {
        let mode: WorkspaceDefaultMode
        let document: SavedLayoutDocument?
        let ids: Set<WindowID>
    }

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    typealias Draft = [SavedLayoutDesktop: Desktop]
    private typealias Item = WorkspaceSetupMap.Item
    private let runtime: WorkspaceRuntime
    private let staged: WorkspaceBindings
    private let revision: Int
    private var model: BetterTileModel { runtime.model }
    private let map: WorkspaceSetupMap
    private let actions: WorkspaceRestoration.Actions
    private var since: TimeInterval
    private var generation: Int
    private let changed = Problem("The desktops or windows changed. Let them settle, then save again.")

    init(runtime: WorkspaceRuntime, map: WorkspaceSetupMap, staged: WorkspaceBindings, actions: WorkspaceRestoration.Actions,
         generation: Int, since: TimeInterval) {
        self.runtime = runtime
        self.staged = staged
        self.revision = runtime.setup.revision
        self.map = map
        self.actions = actions
        self.since = since
        self.generation = generation
    }

    // Visits and confirmations advance this boundary. The final save
    // must check the latest one, after the last display and topology reads.
    var inputIsQuiet: Bool { actions.inputIsQuiet(since) }

    private var unchanged: Bool {
        !Task.isCancelled && inputIsQuiet && model.isWorkspaceCurrent(generation)
            && WorkspaceSetupMap.sameDisplays(map.screens, model.workspaceDisplays())
    }

    private var current: Bool { unchanged && model.canRememberWorkspaceChanges }

    private func settle() async throws {
        // A Space can finish switching before Adaptive has finished its writes.
        for _ in 0..<6 {
            guard unchanged else { throw changed }
            if model.canRememberWorkspaceChanges { return }
            try await actions.pause()
        }
        guard current else { throw changed }
    }

    /// WindowServer-only rows may justify visiting a desktop. Never save
    /// their frames or treat a missing Accessibility row as an empty desktop.
    private func read(visiting desktop: SavedLayoutDesktop? = nil) throws -> WorkspaceObservation {
        guard current, let source = model.observeWorkspace(), let topology = source.desktop,
              source.generation == generation, current,
              map.agrees(with: topology, visiting: desktop),
              Set(source.windows.map(\.id)).count == source.windows.count else { throw changed }
        guard model.workspaceReadIsComplete else {
            throw Problem(model.workspaceReadAdvice() + " Your last save is unchanged.")
        }
        let observed = Set(source.windows.map(\.id))
        let destinations = Set(map.items.map(\.desktop))
        let regular = Set(destinations.map(\.spaceID))
        // A frame can belong to a different screen than its Space, for
        // example after a display change. Per-screen filtering alone would
        // let every desktop omit that window on both verification reads.
        for window in source.windows where model.isWorkspaceLayoutWindow(window) {
            guard let spaces = topology.windowMembership[window.id], spaces.count == 1,
                  let space = spaces.first else {
                throw Problem("A window is shared or has no verified desktop. Give it one desktop before saving.")
            }
            guard !topology.fullscreenSpaceIDs.contains(space) else { continue }
            guard destinations.contains(.init(displayID: window.displayID, spaceID: space)) else {
                throw Problem("A window and its desktop point to different displays. Check the displays before saving.")
            }
        }
        guard topology.windowMembership.allSatisfy({ id, spaces in
            spaces.isDisjoint(with: regular) || observed.contains(id)
        }) else { throw Problem("An app didn’t report all of its windows. Check the desktops before saving.") }
        return source
    }

    private func desktop(_ item: Item, from source: WorkspaceObservation) throws -> Desktop? {
        let target = item.desktop
        let display = target.displayID
        guard let screen = map.screens.first(where: { $0.id == display }),
              let topology = source.desktop, let visible = topology.currentSpace(on: display) else { throw changed }
        let local = visible == target.spaceID
        let label = "Desktop \(item.slot.position)"
        if source.unresolvedPickerSpaces.values.contains(target.spaceID) {
            guard local else { return nil }
            throw Problem("An app on \(label) didn’t report all of its windows. Your previous setup is unchanged.")
        }
        let layout = model.desktopBarSessions(on: display).filter {
            $0.nativeSpaceID == target.spaceID || (local && $0.nativeSpaceID == nil)
        }
        guard layout.count <= 1, layout.first?.automaticWritesSuspended != true else {
            throw Problem("Check the layout on \(label) before saving.")
        }
        let session: SavedLayoutSession
        if let owner = layout.first, owner.mode == .tabbed, let tabs = owner.tabbedState {
            session = .tabbed(tabs)
        } else if let owner = layout.first, owner.mode == .bento {
            session = .bento(owner.bentoState)
        } else { session = .manual }
        let rows = Dictionary(uniqueKeysWithValues: source.inventory.rows.map { ($0.id, $0) })
        var windows: [SavedLayoutEligibleWindow] = []
        for window in source.windows where window.displayID == display && model.isWorkspaceLayoutWindow(window) {
            guard let spaces = topology.windowMembership[window.id], spaces == [target.spaceID] else { continue }
            guard let row = rows[window.id], row.spaces == spaces, row.processIdentifier == window.processIdentifier,
                  row.displayID == display, row.location == (local ? .visible : .remote),
                  row.hasLayoutEvidence, let bundle = window.bundleIdentifier, row.bundleIdentifier == bundle,
                  !bundle.isEmpty else {
                if !local { return nil }
                throw Problem("An app on \(label) hasn’t supplied a complete window. Try saving again.")
            }
            windows.append(.init(id: window.id, bundleID: bundle, frame: window.frame,
                                 constraints: window.constraints, frontRank: .max))
        }
        let ids = Set(windows.map(\.id))
        if session.mode != .manual, let owner = layout.first,
           !owner.bentoState.floatingWindowIDs.isDisjoint(with: ids)
            || !owner.automaticallyFloatingWindowIDs.isDisjoint(with: ids)
            || owner.tabbedState?.floatingWindowIDs.isDisjoint(with: ids) == false {
            throw Problem("A window on \(label) is floating. Return it to the layout or switch to Manual before saving.")
        }
        let members = SavedLayoutCaptureSelection.members(of: session)
        guard members.isSubset(of: ids) else {
            if !local { return nil }
            throw Problem("A window is missing from the layout on \(label). Check the layout before saving.")
        }
        guard !ids.isEmpty else {
            // A change to the starting mode does not switch the current
            // desktop. On an unvisited desktop there is no live state to
            // preserve, so use the default being saved in this same edit.
            let wasVisible = map.navigation[display]?.current == target.spaceID
            let defaults = wasVisible ? runtime.bindings : staged
            let mode = layout.first?.mode ?? defaults.entry(for: target)?.defaultMode?.mode
                ?? model.configuration.defaultLayoutMode
            return Desktop(mode: .init(saved: mode), document: nil, ids: [])
        }
        if session.mode != .manual && members != ids {
            if !local { return nil }
            throw Problem("Finish arranging the windows on \(label) before saving.")
        }
        let document = try SavedLayoutCaptureSelection.capture(name: "Workspace", session: session, windows: windows,
                                                               checked: ids, workArea: screen.visibleFrame)
        guard document.slots.count == ids.count else { throw changed }
        return Desktop(mode: .init(saved: document.mode), document: document, ids: ids)
    }

    private func visit(_ next: SavedLayoutDesktop, from origin: SavedLayoutDesktop) async throws {
        func approved() -> Bool {
            !Task.isCancelled && runtime.setup.revision == revision && runtime.setupFileIsCurrent
                && WorkspaceSetupMap.sameDisplays(map.screens, model.workspaceDisplays())
        }
        guard current, approved(), let reached = await actions.visit(origin, next.spaceID, since, approved),
              approved(), reached.desktop == next, map.agrees(with: reached.observation, visiting: next)
        else { throw Problem("Couldn’t verify the desktop switch. \(WorkspaceRuntime.desktopVisitAdvice)") }
        generation = reached.generation
        since = reached.inputSince
    }

    func confirmEmptyReplacement(of draft: Draft, workspaces: [String]) async throws {
        let empty = draft.values.allSatisfy { $0.ids.isEmpty }
        let names = workspaces.prefix(4).joined(separator: ", ") + (workspaces.count > 4 ? "…" : "")
        let detail = empty
            ? "No windows were found on the connected displays. Saving now removes their saved app positions."
            : "No eligible windows were found for \(names). Updating the setup removes the saved app positions for these desktops."
        let prompt = WorkspacePrompt("Replace the saved windows?", detail: detail,
            icon: "rectangle.stack.badge.minus", action: empty ? "Save Empty Setup" : "Update Setup")
        prompt.destructive = true
        guard actions.present(prompt) == .alertFirstButtonReturn else { throw CancellationError() }
        since = ProcessInfo.processInfo.systemUptime
        guard try await collect() == draft else { throw changed }
    }

    func collect() async throws -> Draft {
        let first = try read()
        let provisional = Set(first.inventory.rows.filter(\.requiresVisit).map(\.id))
            .union(first.unresolvedPickerSpaces.keys)
        var draft = Draft()
        var pending = [Item]()
        for item in map.items {
            if let value = try desktop(item, from: first) { draft[item.desktop] = value }
            else { pending.append(item) }
        }
        // No app can show an empty desktop. Do not leave one that a visit
        // could not return to.
        for item in pending {
            guard let home = map.navigation[item.desktop.displayID]?.current else { throw changed }
            let origin = SavedLayoutDesktop(displayID: item.desktop.displayID, spaceID: home)
            guard first.inventory.rows.contains(where: { $0.canShow(origin) }) else {
                throw Problem("The desktop on Display \(item.displayNumber) has no window that BetterTile can return to. "
                    + "Switch to a desktop with a window there, then save again.")
            }
        }
        for item in pending {
            guard let home = map.navigation[item.desktop.displayID]?.current else { throw changed }
            let origin = SavedLayoutDesktop(displayID: item.desktop.displayID, spaceID: home)
            runtime.setup.progress = "Checking Desktop \(item.slot.position)…"
            try await visit(item.desktop, from: origin)
            do {
                try await settle()
                let required = Set(first.unresolvedPickerSpaces.filter { $0.value == item.desktop.spaceID }.keys)
                    .union(first.windows.filter {
                        $0.displayID == item.desktop.displayID && model.isWorkspaceLayoutWindow($0)
                            && first.desktop?.windowMembership[$0.id] == [item.desktop.spaceID]
                    }.map(\.id))
                guard let checked = try desktop(item, from: read(visiting: item.desktop)),
                      required.isSubset(of: checked.ids) else {
                    throw Problem("An app didn’t report the same windows on Desktop \(item.slot.position). Your previous setup is unchanged.")
                }
                try await actions.pause()
                guard try desktop(item, from: read(visiting: item.desktop)) == checked else { throw changed }
                draft[item.desktop] = checked
            } catch {
                // Only leave a confirmed destination. Never send another
                // shortcut after an uncertain arrival, input or topology change.
                if current, let live = model.workspaceTopology(), map.agrees(with: live, visiting: item.desktop) {
                    try await visit(origin, from: item.desktop)
                }
                throw error
            }
            try await visit(origin, from: item.desktop)
            try await settle()
        }
        try await actions.pause()
        let last = try read()
        guard first.inventory.revision < last.inventory.revision else { throw changed }
        var checkedIDs = Set<WindowID>()
        for item in map.items {
            guard let captured = draft[item.desktop],
                  checkedIDs.isDisjoint(with: captured.ids) else { throw changed }
            checkedIDs.formUnion(captured.ids)
            if let refreshed = try desktop(item, from: last) {
                guard captured == refreshed else { throw changed }
            } else {
                // A visited window can become a visit-only row again after
                // leaving. Require the very same numbered members.
                let ids = Set(last.windows.filter {
                    $0.displayID == item.desktop.displayID && model.isWorkspaceLayoutWindow($0)
                        && last.desktop?.windowMembership[$0.id] == [item.desktop.spaceID]
                }.map(\.id))
                let verified = ids.union(last.unresolvedPickerSpaces.filter { $0.value == item.desktop.spaceID }.keys)
                guard pending.contains(item), !verified.isEmpty, verified == captured.ids else { throw changed }
            }
        }
        guard model.workspaceBindingsAreCurrent(checkedIDs, asOf: first.bindingRevision, visits: provisional),
              current else { throw changed }
        return draft
    }
}

extension WorkspaceDefaultMode {
    init(saved mode: LayoutMode) {
        switch mode {
        case .bento: self = .adaptive
        case .tabbed: self = .tabbed
        case .manual, .linked: self = .manual
        }
    }
}
