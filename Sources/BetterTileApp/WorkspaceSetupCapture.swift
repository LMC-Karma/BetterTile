// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation

/// Reads all connected desktops into one draft. It writes nothing. A window
/// or a desktop that does not work out is left out, and the others are saved.
@MainActor final class WorkspaceSetupCapture {
    struct Desktop {
        let mode: WorkspaceDefaultMode
        let document: SavedLayoutDocument?
        /// The open window of each slot.
        let windows: [String: WindowID]
        /// The slots that float because no pane had room for them.
        var automaticFloats: Set<String>?
        /// Restore compares against the same read that supplied the saved frames.
        var look: WorkspaceRuntime.AdaptiveLook?
        var ids: Set<WindowID> { Set(windows.values) }

        /// Some apps adjust their frames by a point between reads.
        func agrees(with earlier: Desktop?, in area: BTRect) -> Bool {
            guard let earlier, mode == earlier.mode, windows == earlier.windows,
                  automaticFloats == earlier.automaticFloats else { return false }
            if document == earlier.document { return true }
            guard var now = document, let before = earlier.document else { return false }
            let frames = now.windows + now.floats, saved = before.windows + before.floats
            guard frames.count == saved.count, zip(frames, saved).allSatisfy({ a, b in
                a.slot == b.slot && a.rect.frame(in: area).approximatelyEquals(b.rect.frame(in: area), tolerance: 2)
            }) else { return false }
            now.windows = before.windows
            now.floats = before.floats
            return now == before
        }
    }

    struct Problem: LocalizedError {
        let lines: [String]
        var errorDescription: String? { lines.joined(separator: " ") }
        init(_ message: String) { lines = [message] }
        init(_ lines: [String]) { self.lines = lines }
    }

    typealias Draft = [SavedLayoutDesktop: Desktop]
    private typealias Item = WorkspaceSetupMap.Item
    private let runtime: WorkspaceRuntime
    private let staged: WorkspaceBindings
    /// The windows that were minimized only because of Focus mode.
    private let focusWindows: [WindowID: SavedLayoutDesktop]
    /// These desktops still have windows minimized by Focus mode. Neither
    /// a remote read nor a visit can replace their earlier save.
    private let keptFocusModes: Set<SavedLayoutDesktop>
    private var model: BetterTileModel { runtime.model }
    private let map: WorkspaceSetupMap
    private let actions: WorkspaceRestoration.Actions
    private let tour: WorkspaceTour
    private let launcher: any PaneApplicationLaunching

    /// What was left out. The user has nothing to do for it.
    private(set) var notes: [String] = []
    /// A window can be missing, or the starting desktop did not come back.
    private(set) var hasWarning = false
    /// Desktops that keep their earlier save, with the reason.
    var failures: [String] {
        let focused: [WorkspaceTour.Failure] = map.items.filter { keptFocusModes.contains($0.desktop) }.map {
            (tour.name($0.desktop), "BetterTile couldn’t end Focus mode there.")
        }
        return WorkspaceTour.sentences(runtime.leftOut(of: map) + focused + failed, done: "saved")
    }
    private var failed: [WorkspaceTour.Failure] = []
    private(set) var looks: [SavedLayoutDesktop: WorkspaceRuntime.AdaptiveLook] = [:]

    init(runtime: WorkspaceRuntime, map: WorkspaceSetupMap, staged: WorkspaceBindings, focusWindows: [WindowID: SavedLayoutDesktop], actions: WorkspaceRestoration.Actions,
         launcher: any PaneApplicationLaunching, since: TimeInterval) {
        self.runtime = runtime
        self.staged = staged
        self.focusWindows = focusWindows
        keptFocusModes = runtime.model.keptFocusModes
        self.map = map
        self.actions = actions
        self.launcher = launcher
        tour = WorkspaceTour(runtime: runtime, actions: actions, command: "Save", since: since)
        tour.leftAlone = map.excluded
        tour.needsPlaces = true
    }

    private let unreadable = Problem("BetterTile couldn’t read the open windows.")

    func collect() async throws -> Draft { try await tour.run { try await readAll() } }

    /// A display may have been replaced while the question was open, even
    /// if macOS reused its display number and the desktops look the same.
    func checkBeforeSaving() throws { try tour.check() }

    private func readAll() async throws -> Draft {
        try await tour.ready()
        let starts = tour.starts
        var draft = Draft()
        /// The desktops that were read without a visit. One look does not show that their windows stand still.
        var unvisited = Set<SavedLayoutDesktop>()
        /// Two looks from another desktop differed. The last round goes there, because a visit shows more.
        var doubtful = Set<SavedLayoutDesktop>()
        var last: WorkspaceObservation?
        // A window can move while BetterTile looks at another desktop. Look at those two desktops again.
        for round in 0..<3 {
            var pending = [Item]()
            guard let source = try await tour.observe() else { throw unreadable }
            for item in map.items where draft[item.desktop] == nil && !keptFocusModes.contains(item.desktop) {
                // One look does not prove that a window is closed. The desktops that show get a longer one below.
                // A saved window can be missing only because its app does not answer. A visit asks again.
                if !starts.contains(item.desktop), round < 2 || !doubtful.contains(item.desktop), var value = desktop(item, from: source),
                   unanswered(item, value, among: silent(in: source)) == nil {
                    value.look = runtime.look(at: item.desktop, in: source)
                    draft[item.desktop] = value
                    unvisited.insert(item.desktop)
                } else { pending.append(item) }
            }
            (failed, notes) = ([], [])
            for item in pending.filter({ !starts.contains($0.desktop) }) + pending.filter({ starts.contains($0.desktop) }) {
                draft[item.desktop] = try await visit(item, starts: starts, from: source)
                unvisited.remove(item.desktop)
            }
            for start in starts where try await !tour.arrive(at: start) {
                notes.append("BetterTile couldn’t return to \(tour.name(start)), where you started.")
            }
            // Two looks without time between them show nothing about a window that moves.
            if pending.isEmpty { try await actions.pause() }
            last = try await tour.observe()
            guard let last else { throw unreadable }
            let silent = silent(in: last)
            let restless = Set(map.items.filter { item in
                guard unvisited.contains(item.desktop) else { return false }
                guard let seen = desktop(item, from: last), unanswered(item, seen, among: silent) == nil,
                      let area = map.screens.first(where: { $0.id == item.desktop.displayID })?.visibleFrame else { return true }
                return !seen.agrees(with: draft[item.desktop], in: area)
            }.map(\.desktop))
            doubtful.formUnion(restless)
            let closed = draft.filter { hasClosedWindow($0.value, in: last) }.keys
            let changed = changedDesktops(in: draft, at: last).union(restless).union(closed)
            var hidden = desktopsWithHiddenApps(draft, at: last)
            let moved = draft.filter {
                changed.contains($0.key) || hidden.contains($0.key) || !agrees($0.value, on: $0.key, with: last)
            }.keys
            // A desktop that did not show, or an app that did not answer, gets a second chance.
            guard round < 2, !moved.isEmpty || (round == 0 && !failed.isEmpty) else {
                // No round is left to read these again. One look can show Hide for an app that only did not
                // answer, so it takes two.
                if !hidden.isEmpty {
                    try await actions.pause()
                    hidden.formIntersection(desktopsWithHiddenApps(draft, at: last))
                }
                for item in map.items where changed.contains(item.desktop) || hidden.contains(item.desktop) {
                    draft[item.desktop] = nil
                    fail(tour.name(item.desktop), "The windows kept changing.")
                }
                break
            }
            for desktop in moved { draft[desktop] = nil }
        }
        // A window that never stopped moving counts once.
        var seen = Set<WindowID>()
        for item in map.items {
            guard let found = draft[item.desktop] else { continue }
            if seen.isDisjoint(with: found.ids) { seen.formUnion(found.ids) } else {
                draft[item.desktop] = nil
                fail(tour.name(item.desktop), "The windows kept changing.")
            }
        }
        report(last, draft)
        looks = draft.compactMapValues(\.look)
        return draft
    }

    /// Nothing is open on any desktop, but an earlier save has windows. This can be a mistake.
    func confirmEmptyReplacement() throws {
        let prompt = WorkspacePrompt("Replace the saved windows?",
            detail: "No windows were found on the \(failures.isEmpty ? "connected displays" : "desktops that BetterTile could read"). Saving now removes their saved app positions.",
            icon: "rectangle.stack.badge.minus", action: "Save Empty Setup")
        prompt.destructive = true
        guard actions.present(prompt) == .alertFirstButtonReturn else { throw CancellationError() }
    }

    /// The new save leaves out windows that the earlier one has, for example right after a restart.
    /// - Parameter lost: One line for each desktop that would lose saved positions.
    func confirmLoss(_ lost: [String]) throws {
        let prompt = WorkspacePrompt("Replace saved window positions?",
            detail: "Your saved setup has windows that this save would leave out. Saving removes their saved positions. To bring them back instead, choose Cancel, then Restore Setup.\nMinimized windows and hidden apps are not part of a setup.",
            icon: "rectangle.stack.badge.minus", action: "Replace Saved Setup")
        prompt.destructive = true
        prompt.list(lost + failures + notes, rowHeight: 42)
        guard actions.present(prompt) == .alertFirstButtonReturn else { throw CancellationError() }
    }

    /// The name of an app for the user, and whether Hide keeps its windows out of the save.
    func describe(_ bundle: String) -> String { title(bundle) + (isHidden(bundle) ? " (hidden)" : "") }

    // MARK: One desktop

    private func visit(_ item: Item, starts: [SavedLayoutDesktop], from source: WorkspaceObservation) async throws -> Desktop? {
        let known = source.windows.filter {
            $0.displayID == item.desktop.displayID && isSavable($0)
                && source.desktop?.windowMembership[$0.id] == [item.desktop.spaceID]
        }
        let name = tour.begin(item.desktop, applications: known.compactMap(\.bundleIdentifier))
        tour.say("Checking \(name)…")
        // Do not leave a desktop that a visit could not return to. Without a
        // desktop shortcut, no app can show an empty one.
        if let start = starts.first(where: { $0.displayID == item.desktop.displayID }), start != item.desktop,
           !runtime.canReturn(to: start, from: item.desktop.spaceID, in: source) {
            fail(name, "There is no way back from there. \(runtime.unreachableReason)")
            return nil
        }
        // An app can need a moment here. Two equal looks end the wait.
        var checked: Desktop?, isSettled = false
        var missing = Set<String>(), ghosts = Set<String>(), named = Set<String>()
        for look in 0..<8 {
            guard try await tour.arrive(at: item.desktop) else { fail(name, tour.unreachableReason); return nil }
            if look > 0 { try await actions.pause() }
            guard let source = try await tour.observe() else { continue }
            // Later looks accept that an app does not answer.
            guard var seen = desktop(item, from: source, complete: look >= 5 || model.workspaceReadIsComplete) else { continue }
            let closed = seen.ids.union(model.closedWorkspaceWindows)
            // A window that the user closed or moved during the save is not lost. macOS still lists the window of an app that hangs.
            let lost = known.filter { window in
                !closed.contains(window.id) && source.windows.first { $0.id == window.id }?.isMinimized != true
                    && source.desktop?.windowMembership[window.id]?.contains(item.desktop.spaceID) == true
            }
            guard look >= 5 || lost.isEmpty else { checked = nil; continue }
            tour.found((seen.document?.slots ?? []).compactMap(\.bundleIdentifier), on: item.desktop)
            missing = Set(lost.compactMap(\.bundleIdentifier)).union(model.silentWorkspaceApplications)
            if missing.isEmpty, !model.workspaceReadIsComplete { missing.insert("") }
            ghosts = Set(model.silentWorkspaceWindows(in: source).filter { $0.desktop == item.desktop }.map { $0.app ?? "" })
            named = silent(in: source)
            missing = missing.filter { named.contains($0) || !isHidden($0) }
            guard let area = map.screens.first(where: { $0.id == item.desktop.displayID })?.visibleFrame else { continue }
            isSettled = seen.agrees(with: checked, in: area)
            if isSettled { break }
            seen.look = runtime.look(at: item.desktop, in: source)
            checked = seen
        }
        guard let checked, isSettled else { fail(name, "The windows kept changing."); return nil }
        // An app that hangs must not cost the user its saved windows.
        if let app = unanswered(item, checked, among: named, or: missing.union(ghosts)) {
            fail(name, "BetterTile couldn’t read all windows of \(title(app)).")
            return nil
        }
        // An app with an open dialog also counts as silent. Its window is in the setup.
        let read = Set((checked.document?.slots ?? []).compactMap(\.app))
        silent[item.desktop] = Set(missing.filter { !read.contains($0.lowercased()) }.map { $0.isEmpty ? "An app" : title($0) })
        return checked
    }

    /// The apps with an open window whose desktop macOS does not tell.
    private func unplaced(in source: WorkspaceObservation) -> Set<String> {
        Set(source.windows.filter { !$0.isMinimized && !$0.isHidden && source.desktop?.windowMembership[$0.id]?.isEmpty != false }.compactMap(\.bundleIdentifier))
    }

    /// The apps that can have a window on a desktop where BetterTile does not see it from another one.
    /// A read names an app only for a process without Hide.
    private func silent(in source: WorkspaceObservation) -> Set<String> { model.silentWorkspaceApplications.union(unplaced(in: source)) }

    /// An app that did not answer and has fewer windows here than in the earlier save.
    /// - Parameters:
    ///   - named: The apps that the last read names, from `silent(in:)`. An empty name is an unknown app.
    ///   - others: Apps whose windows are missing for a reason that can be Hide.
    private func unanswered(_ item: Item, _ now: Desktop, among named: Set<String>, or others: Set<String> = []) -> String? {
        guard !named.isEmpty || !others.isEmpty, let earlier = staged.entry(for: item.desktop).flatMap({ runtime.savedCapture($0.id) }) else { return nil }
        func count(_ document: SavedLayoutDocument?) -> [String: Int] {
            (document?.slots ?? []).compactMap(\.app).reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        let here = count(now.document), before = count(earlier)
        let named = Set(named.map { $0.lowercased() }), silent = named.union(others.map { $0.lowercased() })
        return earlier.slots.compactMap { if case let .app(app)? = $0.prefer.first { app } else { nil } }.filter { app in
            let key = app.lowercased()
            guard before[key, default: 0] > here[key, default: 0], silent.contains(key) || silent.contains(""),
                  model.configuration.applicationRules.rule(for: app).allowsBentoParticipation else { return false }
            // The windows of a hidden app are not part of a setup. Nobody waits for them.
            // When a read names the app, one of its processes is not hidden. Hide on another copy explains nothing.
            return named.contains(key) || !isHidden(app)
        }.min()
    }

    /// Whether the setup can hold this window. A few apps have no identifier, or one that no layout file can hold.
    private func isSavable(_ window: WindowSnapshot) -> Bool {
        model.isWorkspaceLayoutWindow(window) && window.bundleIdentifier.map(SavedLayoutValidator.isBundleIdentifier) == true
    }

    private func isHidden(_ bundle: String) -> Bool { !bundle.isEmpty && model.savedLayoutApplier?.application(bundle).map(launcher.isHidden) == true }
    private func title(_ bundle: String) -> String { model.savedLayoutApplier?.application(bundle)?.name ?? bundle }

    private func fail(_ name: String, _ reason: String) { failed.append((name, reason)) }

    /// The windows of a desktop are still the ones in the draft. The others
    /// have no number yet, or their apps keep them after the user closed them.
    private func agrees(_ saved: Desktop, on desktop: SavedLayoutDesktop, with source: WorkspaceObservation) -> Bool {
        guard let topology = source.desktop else { return true }
        return saved.ids.allSatisfy { id in topology.windowMembership[id].map { $0 == [desktop.spaceID] } != false }
    }

    /// The desktops with a window that this read does not list, of an app with Hide on. A listed window
    /// shows its own Hide, and another copy of its app can be the hidden one.
    private func desktopsWithHiddenApps(_ draft: Draft, at source: WorkspaceObservation) -> Set<SavedLayoutDesktop> {
        let listed = Set(source.windows.map(\.id))
        return Set(draft.filter { _, saved in
            saved.document?.slots.contains { slot in
                guard let id = saved.windows[slot.id], !listed.contains(id),
                      case let .app(app)? = slot.prefer.first else { return false }
                return isHidden(app)
            } == true
        }.keys)
    }

    /// A confirmed move can invalidate two snapshots. A missing desktop number proves no move.
    private func changedDesktops(in draft: Draft, at source: WorkspaceObservation) -> Set<SavedLayoutDesktop> {
        let away = Set(source.windows.filter { $0.isMinimized || $0.isHidden || $0.isFullScreen }.map(\.id))
        let rules = model.configuration.applicationRules
        var changed = Set<SavedLayoutDesktop>(), kept = model.closedWorkspaceWindows
        for (desktop, saved) in draft {
            // The user can have ruled an app out of layouts since this desktop was read.
            if saved.document?.slots.contains(where: { slot in
                if case let .app(app)? = slot.prefer.first { !rules.rule(for: app).allowsBentoParticipation } else { false }
            }) == true { changed.insert(desktop) }
            for id in saved.ids {
                let spaces = source.desktop?.windowMembership[id] ?? []
                if away.contains(id) || !spaces.isEmpty && spaces != [desktop.spaceID] {
                    changed.insert(desktop)
                } else { kept.insert(id) }
            }
        }
        for window in source.windows where !kept.contains(window.id) && isSavable(window) {
            guard let spaces = source.desktop?.windowMembership[window.id], spaces.count == 1,
                  let space = spaces.first else { continue }
            // The display and desktop must agree before an arrival can invalidate a draft.
            let destination = SavedLayoutDesktop(displayID: window.displayID, spaceID: space)
            if draft[destination] != nil { changed.insert(destination) }
        }
        return changed
    }

    /// The user closed a window after its desktop was read. An app that does not answer says nothing about its windows.
    private func hasClosedWindow(_ saved: Desktop, in source: WorkspaceObservation) -> Bool {
        guard let topology = source.desktop, model.workspaceReadIsComplete else { return false }
        return saved.ids.contains { id in topology.windowMembership[id] == nil && !source.windows.contains { $0.id == id } }
    }

    /// Apps that did not answer when their desktop was read last.
    private var silent: [SavedLayoutDesktop: Set<String>] = [:]

    /// Names the open windows that no desktop could keep.
    private func report(_ source: WorkspaceObservation?, _ draft: Draft) {
        func list(_ apps: Set<String>) -> String { ListFormatter.localizedString(byJoining: apps.sorted()) }
        let saved = draft.values.reduce(into: Set<WindowID>()) { $0.formUnion($1.ids) }
        var unnamed = Set<String>(), unplaced = Set<String>(), small = Set<String>(), minimized = Set<String>(), away = Set<String>()
        if let source, let topology = source.desktop {
            let left = Set(map.items.map(\.desktop).filter { draft[$0] == nil }.map(\.spaceID)).union(topology.fullscreenSpaceIDs)
                .union(map.excluded.flatMap { topology.knownSpacesByDisplay[$0] ?? [] })
            for window in source.windows where model.isWorkspaceLayoutWindow(window) && !window.isMinimized && !saved.contains(window.id) {
                let spaces = topology.windowMembership[window.id] ?? []
                // A window on every desktop has no saved place, and needs none.
                guard spaces.count < 2, spaces.isDisjoint(with: left) else { continue }
                if isSavable(window) { unplaced.insert(window.bundleIdentifier.map(title) ?? "an app") } else {
                    unnamed.insert(model.savedLayoutApplier?.windowApplicationName(window) ?? "An app")
                }
            }
            for window in source.windows where window.isMinimized && focusWindows[window.id].map({ draft[$0] != nil }) == true {
                minimized.insert(window.bundleIdentifier.map(title) ?? "an app")
            }
            // An app with a window only in the Dock can look open to the user.
            let found = Set(source.windows.filter { saved.contains($0.id) || focusWindows[$0.id] != nil }.compactMap(\.bundleIdentifier))
            for window in source.windows where window.isMinimized && model.isWorkspaceLayoutWindow(window.whenOpen) {
                guard let app = window.bundleIdentifier, !found.contains(app), topology.windowMembership[window.id]?.isDisjoint(with: left) != false else { continue }
                away.insert(title(app))
            }
            // An app with only a dialog or a small panel looks open, but no layout has a place for it.
            let kept = Set(source.windows.filter { saved.contains($0.id) || $0.isMinimized || model.isWorkspaceLayoutWindow($0) }.compactMap(\.bundleIdentifier))
            let places = Set(draft.keys.map(\.spaceID))
            for window in source.windows where window.isEligible && window.isFloating && !window.isHidden {
                guard let app = window.bundleIdentifier, !kept.contains(app), app != Bundle.main.bundleIdentifier,
                      model.configuration.applicationRules.rule(for: app).allowsBentoParticipation,
                      let spaces = topology.windowMembership[window.id], spaces.count == 1, spaces.isSubset(of: places) else { continue }
                small.insert(title(app))
            }
        }
        hasWarning = !notes.isEmpty || !minimized.isEmpty || !unplaced.isEmpty || !unnamed.isEmpty || !silent.values.allSatisfy(\.isEmpty)
        if !small.isEmpty {
            notes.append("\(list(small)) \(small.count == 1 ? "has" : "have") no window that fits a layout, so \(small.count == 1 ? "it isn’t" : "they aren’t") in the setup.")
        }
        if !unnamed.isEmpty { notes.append("BetterTile couldn’t identify \(list(unnamed)), so \(unnamed.count == 1 ? "it isn’t" : "they aren’t") in the setup.") }
        away.subtract(unplaced)
        if !away.isEmpty { notes.append("\(list(away)) \(away.count == 1 ? "is minimized, so it isn’t" : "are minimized, so they aren’t") in the setup.") }
        if !minimized.isEmpty { notes.append("A window of \(list(minimized)) stayed minimized, so it isn’t in the setup.") }
        if !unplaced.isEmpty { notes.append("BetterTile couldn’t tell the desktop of a window of \(list(unplaced)), so it isn’t in the setup.") }
        let silent = silent.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        if !silent.isEmpty { notes.append("\(list(silent)) didn’t answer, so \(silent.count == 1 ? "its" : "their") windows can be missing from the setup.") }
    }

    /// - Parameter complete: The apps answered, or BetterTile does not wait for them any longer.
    /// - Returns: Nil when only a visit, or another look, can tell.
    private func desktop(_ item: Item, from source: WorkspaceObservation, complete: Bool = false) -> Desktop? {
        let target = item.desktop
        let display = target.displayID
        guard let area = model.connectedDisplays().first(where: { $0.id == display })?.visibleFrame,
              let topology = source.desktop, let visible = topology.currentSpace(on: display) else { return nil }
        let local = visible == target.spaceID
        guard local ? complete : !source.unresolvedPickerSpaces.values.contains(target.spaceID) else { return nil }
        let observed = Set(source.windows.map(\.id))
        if !local, topology.windowMembership.contains(where: { $0.value.contains(target.spaceID) && !observed.contains($0.key) }) {
            return nil
        }
        // A session without a desktop can stay from before the first read. It
        // only counts when this desktop has no session of its own.
        let sessions = model.desktopBarSessions(on: display)
        let own = sessions.filter { $0.nativeSpaceID == target.spaceID }
        let layout = own.isEmpty && local ? sessions.filter { $0.nativeSpaceID == nil } : own
        var session: SavedLayoutSession
        if let owner = layout.first, owner.mode == .tabbed, let tabs = owner.tabbedState {
            session = .tabbed(tabs)
        } else if let owner = layout.first, owner.mode == .bento {
            session = .bento(owner.bentoState)
        } else { session = .manual }
        let rows = Dictionary(source.inventory.rows.map { ($0.id, $0) }) { first, _ in first }
        var windows: [SavedLayoutEligibleWindow] = []
        for window in source.windows where window.displayID == display && isSavable(window) {
            guard let spaces = topology.windowMembership[window.id], spaces == [target.spaceID],
                  let bundle = window.bundleIdentifier else { continue }
            guard let row = rows[window.id], row.spaces == spaces, row.processIdentifier == window.processIdentifier,
                  row.displayID == display, row.location == (local ? .visible : .remote),
                  row.hasLayoutEvidence, row.bundleIdentifier == bundle else {
                if !local { return nil }
                continue
            }
            windows.append(.init(id: window.id, bundleID: bundle, frame: window.frame.kept(in: area),
                                 constraints: window.constraints, frontRank: .max))
        }
        let ids = Set(windows.map(\.id))
        // The user can have closed a window here that its app keeps. Look again before saving it.
        if !local, !ids.isDisjoint(with: model.suspectedWorkspaceWindows) { return nil }
        // BetterTile has not shown this desktop yet, so its mode did not start.
        // The visit starts it. Without a visit, a save would record Manual.
        if !local, layout.isEmpty, !ids.isEmpty,
           (runtime.bindings.entry(for: target)?.defaultMode?.mode ?? model.configuration.defaultLayoutMode) != .manual { return nil }
        if !SavedLayoutCaptureSelection.members(of: session).isSubset(of: ids) {
            guard local else { return nil }
            // The layout can keep a place for a window that is hidden, closed or on
            // another desktop now. Save what this desktop shows.
            session = session.keeping(ids)
        }
        guard !ids.isEmpty else {
            // A change to the starting mode does not switch the current
            // desktop. On an unvisited desktop there is no live state to
            // preserve, so use the default being saved in this same edit.
            let wasVisible = map.navigation[display]?.current == target.spaceID
            let defaults = wasVisible ? runtime.bindings : staged
            let mode = layout.first?.mode ?? defaults.entry(for: target)?.defaultMode?.mode
                ?? model.configuration.defaultLayoutMode
            return Desktop(mode: .init(saved: mode), document: nil, windows: [:])
        }
        var automatic = layout.first.map { $0.automaticallyFloatingWindowIDs.union($0.tabbedState?.automaticallyFloatingWindowIDs ?? []) } ?? []
        if session.mode != .manual, let owner = layout.first {
            // Every window outside the panes keeps its place beside them.
            var floating = owner.bentoState.floatingWindowIDs.union(owner.automaticallyFloatingWindowIDs)
                .union(owner.tabbedState?.floatingWindowIDs ?? [])
            if case var .bento(state) = session {
                // Adaptive never puts a window with a fixed size in a pane.
                let tiled = windows.filter { $0.constraints.isResizable && $0.constraints.isMovable }
                floating.formUnion(ids.subtracting(tiled.map(\.id)))
                // It places a window that is alone without a pane, and the user can resize that
                // window. Save it where it is.
                if tiled.count == 1, let lone = tiled.first,
                   state.placements(in: area, constraints: [lone.id: lone.constraints])
                    .first(where: { $0.windowID == lone.id })?.frame.approximatelyEquals(lone.frame, tolerance: 2) != true {
                    state.root = nil
                    floating.insert(lone.id)
                }
                // Windows can need more room than the display has. Panes that cannot
                // hold them would stop every restore.
                if state.root != nil, BentoConstraintSolver().solve(state: state, in: area,
                    constraints: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.constraints) })) == nil {
                    guard local else { return nil }
                    automatic.formUnion(state.root?.windowIDs ?? [])
                    state.root = nil
                }
                if state.root?.windowIDs.isEmpty != false {
                    // Keep the mode and one empty pane.
                    state.root = .vacant(UUID())
                    state.metrics = .init(paneGap: owner.paneGap(configured: model.paneGapForLayout))
                }
                session = .bento(state)
            }
            // A visit arranges a new window. One that has no pane after that keeps its place.
            guard local || ids.subtracting(SavedLayoutCaptureSelection.members(of: session)).isSubset(of: floating)
            else { return nil }
        }
        func capture(_ session: SavedLayoutSession) -> (document: SavedLayoutDocument, windows: [String: WindowID])? {
            let result = try? SavedLayoutCaptureSelection.captureWithWindows(name: "Workspace", session: session, windows: windows,
                                                                             checked: ids, workArea: area)
            return result?.windows.count == ids.count ? result : nil
        }
        // Panes that cannot be written still have windows with places.
        guard let saved = capture(session) ?? (local ? capture(.manual) : nil) else { return nil }
        // Another app can have exchanged two windows in their panes. The places on the screen count.
        let seen = saved.document.mode == .bento ? SavedLayoutPlanner.matches(saved.document, in: area, windows: windows) : [:]
        let places = seen.count == ids.count ? seen : saved.windows
        let floats = saved.document.floats.map(\.slot)
        return Desktop(mode: .init(saved: saved.document.mode), document: saved.document, windows: places,
                       automaticFloats: floats.isEmpty ? nil : Set(floats.filter { places[$0].map(automatic.contains) == true }))
    }
}

/// The saved windows that a new save would drop.
struct WorkspaceSetupLoss {
    struct Desktop: Equatable {
        let id: WorkspaceID
        let before: Int, now: Int
        /// The bundle identifiers of the missing windows, as the earlier save spelled them.
        let applications: [String]
    }
    let desktops: [Desktop]

    /// First reserve every move of the same app, including copies of
    /// that app on different desktops. Only a net new window can take
    /// the place of a net loss, and only on the same desktop.
    /// - Parameter counts: Ignore an app that the user turned off in both saves.
    init(from before: [WorkspaceID: SavedLayoutDocument], to after: [WorkspaceID: SavedLayoutDocument],
         order: [WorkspaceID], counts: (String) -> Bool) {
        func apps(_ document: SavedLayoutDocument) -> [String] { document.slots.compactMap(\.bundleIdentifier).filter(counts) }
        let saved = before.mapValues(apps), current = after.mapValues(apps)
        var change = [WorkspaceID: [String: Int]](), total = [String: Int]()
        for id in order {
            var local = [String: Int]()
            for app in saved[id] ?? [] { local[app.lowercased(), default: 0] -= 1 }
            for app in current[id] ?? [] { local[app.lowercased(), default: 0] += 1 }
            change[id] = local
            for (app, delta) in local { total[app, default: 0] += delta }
        }

        // A path joins a lost app to a new one through a desktop where
        // both changes occurred. Capacities reserve moves before matching
        // replacements. Reassigning a previous choice makes the result
        // independent of which of two identical windows was listed first.
        var replacements = Replacements()
        for app in total.keys.sorted() {
            let delta = total[app, default: 0]
            if delta < 0 { replacements.allow(.lost, .app(app), -delta) }
            if delta > 0 { replacements.allow(.app(app), .added, delta) }
        }
        for id in order {
            for (app, delta) in (change[id] ?? [:]).sorted(by: { $0.key < $1.key }) {
                let net = total[app, default: 0]
                if delta < 0, net < 0 { replacements.allow(.app(app), .desktop(id), -delta) }
                if delta > 0, net > 0 { replacements.allow(.desktop(id), .app(app), delta) }
            }
        }
        replacements.match()
        desktops = order.compactMap { id in
            let old = saved[id] ?? []
            let lost = old.filter { replacements.takeMissing($0.lowercased(), on: id) }
            guard !lost.isEmpty else { return nil }
            return .init(id: id, before: before[id]?.slots.count ?? 0, now: after[id]?.slots.count ?? 0,
                         applications: lost)
        }
    }

    /// Unit paths in the residual graph. Reverse edges let a later
    /// replacement move an earlier one to a different desktop.
    private struct Replacements {
        enum Node: Hashable { case lost, app(String), desktop(WorkspaceID), added }
        private var neighbours = [Node: [Node]]()
        private var capacity = [Node: [Node: Int]]()

        mutating func allow(_ from: Node, _ to: Node, _ count: Int) {
            neighbours[from, default: []].append(to)
            neighbours[to, default: []].append(from)
            capacity[from, default: [:]][to] = count
        }

        private func path() -> [Node: Node]? {
            var previous: [Node: Node] = [.lost: .lost], queue: [Node] = [.lost]
            var index = 0
            while index < queue.count {
                let node = queue[index]
                index += 1
                for next in neighbours[node] ?? [] where previous[next] == nil && (capacity[node]?[next] ?? 0) > 0 {
                    previous[next] = node
                    if next == .added { return previous }
                    queue.append(next)
                }
            }
            return nil
        }

        mutating func match() {
            while let previous = path() {
                var next = Node.added
                while next != .lost, let prior = previous[next] {
                    capacity[prior]?[next]? -= 1
                    capacity[next, default: [:]][prior, default: 0] += 1
                    next = prior
                }
            }
        }

        mutating func takeMissing(_ app: String, on id: WorkspaceID) -> Bool {
            guard (capacity[.lost]?[.app(app)] ?? 0) > 0, (capacity[.app(app)]?[.desktop(id)] ?? 0) > 0 else { return false }
            capacity[.lost]?[.app(app)]? -= 1
            capacity[.app(app)]?[.desktop(id)]? -= 1
            return true
        }
    }
}

extension SavedLayoutSlot {
    /// The app that a workspace saves for this window, in lowercase.
    var app: String? { bundleIdentifier?.lowercased() }
    /// The same app as its window spelled it.
    var bundleIdentifier: String? { if case let .app(app)? = prefer.first { app } else { nil } }
}

private extension BTRect {
    /// The same window inside the display. A window can stand partly or fully outside.
    func kept(in area: BTRect) -> BTRect {
        guard intersection(area) == nil else { return self }
        return clamped(to: area, minimumSize: .init(width: 0, height: 0))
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
