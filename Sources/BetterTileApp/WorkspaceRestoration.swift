// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS

/// Restores the saved desktops one after another. For each one it brings the
/// windows that are missing there, then applies the saved layout. A window or
/// a desktop that does not work out is skipped, and the others go on. When the
/// user clicks or types, Restore waits and then continues.
@MainActor final class WorkspaceRestoration {
    typealias Target = WorkspaceRestoreTarget
    typealias Problem = WorkspaceSetupCapture.Problem

    /// Everything that reaches beyond this desktop's layout. Tests replace it.
    @MainActor struct Actions {
        var present: (WorkspacePrompt) -> NSApplication.ModalResponse
        var input: (TimeInterval) -> WindowCoordinator.WorkspaceInput
        /// A yes or no answer can never establish that only a modifier is down.
        var inputIsQuiet: (TimeInterval) -> Bool {
            get { { [input] in input($0) == .quiet } }
            set { input = { newValue($0) ? .quiet : .busy } }
        }
        var visit: @MainActor (SavedLayoutDesktop, NativeSpaceID, TimeInterval, () -> Bool)
            async -> BetterTileModel.WorkspaceArrival?
        /// Whether the user stopped the last visit. The keys of a visit hide that from `inputIsQuiet`.
        var wasStopped: @MainActor () -> Bool
        /// Whether the user lets BetterTile press the desktop shortcuts.
        var carries: @MainActor () -> Bool
        /// Takes a window along to another desktop of its display. The flag asks for the other kind of shortcut.
        var carry: @MainActor (WindowID, SavedLayoutDesktop, NativeSpaceID, TimeInterval, Bool, @escaping () -> Bool)
            async -> BetterTileModel.WorkspaceCarry
        var unminimize: @MainActor (WindowSnapshot, SavedLayoutDesktop) async -> Bool
        var show: @MainActor (ApplicationChoice) async -> Bool
        var newWindow: @MainActor (ApplicationChoice, PaneApplicationInstance, @escaping @MainActor @Sendable () -> Bool) async -> Bool
        /// Takes the keyboard from a password field that nobody uses.
        var takeKeyboard: @MainActor (TimeInterval) async -> Bool
        /// Shows an ordinary desktop instead of a full-screen app. It presses a desktop shortcut.
        var leaveFullScreen: @MainActor (DisplayID, TimeInterval) async -> TimeInterval?
        func showDesktop(on display: DisplayID, since: TimeInterval) async -> TimeInterval? {
            carries() ? await leaveFullScreen(display, since) : nil
        }
        var wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// Desktop visits use the ordinary delay. A caller can supply one
        /// pause for all checks, or a clock that honors the requested delay.
        var pause: () async throws -> Void {
            get { { [wait] in try await wait(.milliseconds(350)) } }
            set { wait = { _ in try await newValue() } }
        }

        init(runtime: WorkspaceRuntime) {
            let model = runtime.model
            present = runtime.present
            input = WindowCoordinator.workspaceInput(since:)
            var stopped = false
            wasStopped = { stopped }
            visit = {
                // macOS switches the desktops of the display with the pointer.
                model.keepPointer(on: $0.displayID)
                stopped = false
                let display = $0.displayID
                runtime.noteStep(on: display, from: $0.spaceID, to: nil)
                var travel = model.desktopTravel(shortcuts: runtime.switching.desktopShortcuts).reporting { stopped = true }
                // The user can turn the shortcuts off on the way.
                if let step = travel.step {
                    travel.step = { route, space, since, allowed in
                        let result = await step(route, space, since) { allowed() && runtime.switching.desktopShortcuts }
                        switch result {
                        case let .posted(next, _): runtime.noteStep(on: display, from: space, to: next)
                        // An app takes the whole trip at once.
                        case .unavailable: runtime.noteStep(on: display, from: space, to: route.destination)
                        case .interrupted: break
                        }
                        return result
                    }
                } else { runtime.noteStep(on: display, from: $0.spaceID, to: $1) }
                return await model.navigateWorkspace(from: $0, to: $1, started: $2, travel: travel, authorized: $3)
            }
            carries = { runtime.switching.desktopShortcuts }
            carry = {
                guard runtime.switching.desktopShortcuts else { return .refused }
                let display = $1.displayID, allowed = $5
                runtime.noteStep(on: display, from: $1.spaceID, to: nil)
                return await model.carryWorkspaceWindow($0, from: $1, to: $2, started: $3, otherShortcuts: $4,
                                                        stepping: { runtime.noteStep(on: display, from: $0, to: $1) }) {
                    allowed() && runtime.switching.desktopShortcuts
                }
            }
            unminimize = { await model.unminimizeWorkspaceWindow($0, on: $1) }
            show = { await model.showWorkspaceApplication($0.id) }
            takeKeyboard = { await model.takeKeyboardFromPasswordField(waitingSince: $0) }
            leaveFullScreen = {
                stopped = false
                return await model.leaveFullScreen(on: $0, since: $1) { runtime.switching.desktopShortcuts }
            }
            newWindow = { await model.openWorkspaceWindow(of: $0.id, process: $1.processIdentifier, authorized: $2) }
        }
    }

    private let runtime: WorkspaceRuntime
    private var model: BetterTileModel { runtime.model }
    private let targets: [Target]
    private let actions: Actions
    private let tour: WorkspaceTour
    private let gathering: WindowGathering

    private(set) var restored: [WorkspaceID] = []
    var openedAppCount: Int { gathering.openedAppCount }
    var unconfirmedOpen: String? { gathering.unconfirmedOpen }
    /// What was left out. The user has nothing to do for it.
    private(set) var notes: [String] = []
    /// Apps with a window that did not come back, one entry for each app, in desktop order.
    /// The bundle ID is in lowercase. A last correction of a window knows only the name.
    private(set) var missedApplications: [(bundleID: String?, name: String)] = []
    /// The name in a note for a window whose app is unknown.
    private static let unnamed = "An app"
    /// Desktops that are not restored, with the reason.
    var failures: [String] {
        let gone = targets.count { outcomes[$0.id]?.isGone == true }
        return WorkspaceTour.sentences(targets.compactMap { outcomes[$0.id]?.failure }, done: "restored")
            + (gone == 0 ? [] : [gone == 1 ? "A saved desktop no longer exists." : "\(gone) saved desktops no longer exist."])
    }

    /// What the last round did on a desktop.
    private struct Outcome {
        var failure: WorkspaceTour.Failure?
        /// macOS has no such desktop any more.
        var isGone = false
        var skipped: [WindowGathering.Skipped] = []
        /// The windows of the desktop and their places when it was done.
        var windows: [WindowID: BTRect]?
    }
    private var outcomes: [WorkspaceID: Outcome] = [:]
    /// The windows that each desktop showed before Restore brought any.
    private var settled: [SavedLayoutDesktop: Set<WindowID>] = [:]

    /// - Parameter allowed: The apps that may open, in lowercase. Nil for all.
    /// - Parameter leaving: Displays that stay in a full-screen app.
    /// - Parameter kept: Reserve these desktops’ windows without restoring the desktops.
    init(runtime: WorkspaceRuntime, targets: [Target], allowed: Set<String>? = nil, leaving: Set<DisplayID> = [],
         keepingFocusOn kept: Set<SavedLayoutDesktop> = [], since: TimeInterval,
         launcher: (any PaneApplicationLaunching)? = nil, actions: Actions? = nil) {
        self.runtime = runtime
        self.targets = targets.filter { !kept.contains($0.desktop) }
        let actions = actions ?? Actions(runtime: runtime)
        self.actions = actions
        tour = WorkspaceTour(runtime: runtime, actions: actions, command: "Restore", since: since)
        tour.leftAlone = leaving
        gathering = WindowGathering(tour: tour, model: runtime.model, actions: actions, launcher: launcher ?? runtime.model.setupApplicationLauncher,
            apps: targets.flatMap(\.capture.slots).compactMap { if case let .app(app)? = $0.prefer.first { app } else { nil } },
            needs: WorkspaceWindowSupply.needs(of: targets), keepingFocusOn: kept)
        gathering.allowed = allowed
    }

    func run() async throws { try await tour.run { try await restoreAll() } }

    /// Let a window list settle once after the last desktop switch. All
    /// unverified desktops share this pause. Do not visit them or wait for input.
    func waitToRecheckEmptyDesktops() async throws -> Bool {
        try tour.check()
        guard tour.inputIsQuiet else { return false }
        try await actions.wait(.milliseconds(80))
        try tour.check()
        return tour.inputIsQuiet && model.workspaceAvailable
    }

    private func restoreAll() async throws {
        try await tour.ready()
        guard let first = try await gathering.look() else { throw Problem("BetterTile couldn’t read the open windows. Nothing was moved.") }
        settled = Dictionary(grouping: first.windows.filter { !$0.isMinimized }, by: \.desktop).mapValues { Set($0.map(\.id)) }
        // One saved window has no split. Keep the automatic pass if it
        // already has neighbours. Otherwise a window in transit can cause
        // Adaptive to split the desktop just before Restore puts it back.
        model.restoringDesktops = Set(targets.filter { target in
            guard target.capture.mode == .bento else { return false }
            return target.capture.slots.count > 1 || (settled[target.desktop]?.count ?? 0) <= 1
        }.map(\.desktop))
        defer { model.resumeAdaptiveSweeps() }
        let starts = tour.starts
        var pending = targets
        for round in 0..<3 {
            for screen in tour.screens {
                let start = starts.first { $0.displayID == screen.id }
                let own = pending.filter { $0.desktop.displayID == screen.id }
                // The desktop where the user started comes last, so Restore ends there.
                for target in own.filter({ $0.desktop != start }) + own.filter({ $0.desktop == start }) { try await restore(target) }
                if let start, !own.isEmpty { _ = try await tour.arrive(at: start) }
            }
            guard round < 2 else { break }
            pending = try await unfinished(after: round)
            guard !pending.isEmpty else { break }
        }
        // The user worked there, so no round changes it. Adaptive closes the gap when the desktop shows.
        for target in targets where target.capture.mode == .bento && gathering.reduced.contains(target.desktop) && welcome(on: target) != nil {
            _ = try await tour.arrive(at: target.desktop)
        }
        for start in starts where try await !tour.arrive(at: start) {
            notes.append("BetterTile couldn’t return to \(name(start)), where you started.")
        }
        report()
    }

    // MARK: One desktop

    /// The desktops that need another round. What was in the way of a desktop can
    /// be over. A desktop that was done changes when a window goes from there to
    /// another desktop, or when an app opens its window late.
    private func unfinished(after round: Int) async throws -> [Target] {
        try await tour.ready()
        guard let supply = try await gathering.look(), let state = try await tour.observe() else { return [] }
        return targets.filter { target in
            guard let outcome = outcomes[target.id] else { return false }
            guard outcome.failure == nil, !outcome.isGone else { return round == 0 }
            let welcome = welcome(on: target)
            if welcome == nil, target.capture.mode == .tabbed, gathering.disturbed.contains(target.desktop) { return true }
            if outcome.skipped.contains(where: { $0.reason == .stillStarting && $0.app.map(gathering.canStartOver) == true }) { return true }
            return gathering.canBring(welcome, to: target.desktop, from: supply) || outcome.windows.map { before in
                guard let welcome else { return !agrees(before, on: target, in: state) }
                // The window that never came opened there by itself.
                let now = windows(on: target.desktop, in: state)
                return state.windows.contains { window in
                    before[window.id] == nil && now[window.id] != nil && window.bundleIdentifier.map { welcome.contains($0.lowercased()) } == true
                }
            } == true
        }
    }

    /// The apps that may still bring a window. When the user works on a desktop that is done,
    /// only the ones whose window never came. Nil for all.
    private func welcome(on target: Target) -> Set<String>? {
        guard tour.usedByUser.contains(target.desktop), let outcome = outcomes[target.id], outcome.failure == nil, !outcome.isGone else { return nil }
        return Set(outcome.skipped.compactMap(\.app))
    }

    private func windowsNow(on desktop: SavedLayoutDesktop) async throws -> [WindowID: BTRect]? {
        try await tour.observe().map { windows(on: desktop, in: $0) }
    }

    private func windows(on desktop: SavedLayoutDesktop, in state: WorkspaceObservation) -> [WindowID: BTRect] {
        runtime.layoutFrames(on: desktop, in: state)
    }

    /// Whether a desktop still has the windows that it had, in their places. An app that
    /// does not answer leaves its windows out, but macOS still knows their desktop.
    /// In Manual mode no window moves up when another one goes to another desktop.
    /// `canBring` finds a window that is missing here.
    private func agrees(_ before: [WindowID: BTRect], on target: Target, in state: WorkspaceObservation) -> Bool {
        let now = windows(on: target.desktop, in: state), isManual = target.capture.mode == .manual
        return now.keys.allSatisfy { before[$0] != nil } && before.allSatisfy { id, frame in
            now[id].map { $0.approximatelyEquals(frame, tolerance: 4) }
                ?? state.desktop?.windowMembership[id].map { $0 == [target.desktop.spaceID] || isManual } ?? false
        }
    }

    private func restore(_ target: Target) async throws {
        var reason = "The windows kept changing."
        var found = Found()
        var attempt = 0, interruptions = 0
        let welcome = welcome(on: target)
        // An app that is off in Per-App Rules stays where it is.
        let applications = target.capture.slots.compactMap(\.bundleIdentifier).filter {
            model.configuration.applicationRules.rule(for: $0).allowsBentoParticipation
        }
        while attempt < Self.tries {
            tour.say("Restoring \(tour.begin(target.desktop, applications: applications))…")
            guard runtime.restoreTarget(target.id) == target else { reason = "The saved setup changed."; break }
            guard try await tour.arrive(at: target.desktop) else { reason = tour.unreachableReason; break }
            guard let left = try await gathering.fill(target.desktop, only: welcome) else {
                reason = tour.unreachableReason
                try await actions.pause()
                attempt += 1
                continue
            }
            guard try await tour.arrive(at: target.desktop) else { reason = tour.unreachableReason; break }
            switch try await place(target, attempt: attempt, found: &found) {
            case let .placed(open):
                if !restored.contains(target.id) { restored.append(target.id) }
                // What the user did there still counts in the next round.
                if welcome == nil { tour.usedByUser.remove(target.desktop) }
                gathering.disturbed.remove(target.desktop)
                gathering.reduced.remove(target.desktop)
                try await tour.settle()
                outcomes[target.id] = Outcome(skipped: reasons(left, open), windows: try await windowsNow(on: target.desktop))
                return
            case .nothing:
                // The only window of a desktop can still open late.
                outcomes[target.id] = Outcome(skipped: reasons(left, apps(of: target.capture.slots)),
                                              windows: try await windowsNow(on: target.desktop))
                return
            case let .failed(detail):
                if tour.inputIsQuiet { reason = detail ?? "The windows kept changing." }
                else {
                    // The desktop did nothing wrong. Try again when the user is done.
                    reason = "The Mac was in use."
                    if interruptions < 12 { interruptions += 1; attempt -= 1 }
                }
            }
            attempt += 1
            try await actions.pause()
        }
        _ = gathering.takeReasons()
        // An earlier round did this desktop. This one was for a change that came later.
        guard !restored.contains(target.id) else { return }
        let exists = model.workspaceTopology()?.desktopOrder[target.desktop.displayID]?.contains(target.desktop.spaceID) != false
        outcomes[target.id] = exists ? Outcome(failure: (name(target.desktop), reason)) : Outcome(isGone: true)
    }

    /// With `placed`, the apps of the places that stay open.
    private enum Placement { case placed(Set<String>), nothing, failed(String?) }

    private static let tries = 4

    /// What the tries of one desktop showed about its windows. The next try plans with it.
    private struct Found {
        /// Windows that no app lets BetterTile move. The others take their places.
        var fixed = Set<WindowID>()
        /// A window moved since the review. Even a correction at the display edge must leave it alone.
        var moved = Set<WindowID>()
        /// Windows that became larger than their pane.
        var larger = Set<WindowID>()
    }

    private func apps(of slots: [SavedLayoutSlot]) -> Set<String> { Set(slots.compactMap { $0.app?.lowercased() }) }

    private func place(_ target: Target, attempt: Int, found: inout Found) async throws -> Placement {
        try await tour.ready()
        guard let applier = model.savedLayoutApplier, let state = try? applier.snapshot() else { return .failed(nil) }
        // A layout can move even an extra window. Leave the layout alone if
        // a window of a skipped desktop has moved here in the meantime.
        if !gathering.keptWindows.isEmpty, state.windows.contains(where: {
            gathering.keptWindows.contains($0.id) && state.observation.windowMembership[$0.id] == [target.desktop.spaceID]
        }) {
            return .failed("A window here belongs to a desktop still in Focus mode.")
        }
        let area = state.displays.first { $0.id == target.desktop.displayID }?.visibleFrame
        if let now = try await tour.observe(), runtime.isAsSaved(target, in: now) {
            runtime.startRestoring(target)
            let places = windows(on: target.desktop, in: now)
            for window in now.windows where places[window.id] != nil && !found.moved.contains(window.id) {
                try await keepInside(window, at: area.map(window.frame.moved(into:)), on: target.desktop, from: state)
            }
            runtime.finishRestoring(target, windows: Set(runtime.seats(of: target).values))
            return .placed([])
        }
        let seats = runtime.seats(of: target)
        // A window of another saved desktop only fills in here, and goes home later.
        let others = Set(targets.map(\.desktop)).subtracting([target.desktop])
        let guests = Set(runtime.homes.filter { others.contains($0.value) }.keys)
        for window in applier.windowsWithoutPane(for: target.capture, on: target.desktop, seats: seats, guests: guests, in: state) where found.fixed.insert(window.id).inserted {
            gathering.leave(applier.application(window.bundleID)?.name ?? Self.unnamed, .keepsPlace, of: window.bundleID.lowercased())
        }
        guard let review = applier.restoreReview(fitting: target.capture, on: target.desktop, leaving: found.fixed, seats: seats, guests: guests,
                                                   settled: outcomes[target.id]?.windows.map { Set($0.keys) } ?? settled[target.desktop] ?? [],
                                                   automaticFloats: target.automaticFloats, skipsUnknown: attempt >= 2, in: state)
        else { return .failed(nil) }
        for window in state.windows where review.unknown.contains(window.id) {
            leave(window.id, .unknownDesktop, in: state)
        }
        guard !review.plan.assignments.isEmpty else {
            for window in state.windows where review.withoutRoom.contains(window.id) {
                let reason = reason(for: window.id, in: review.plan)
                leave(window.id, reason, in: state)
                if reason == .floats { try await keepInside(window, at: area.map(window.inside), on: target.desktop, from: state) }
            }
            return .nothing
        }
        let own = review.plan.assignments.filter { !guests.contains($0.value) }
        // Adaptive saves no pane for a window that is alone. If a new one shares its desktop now, both are in place.
        if target.capture.mode == .bento, target.capture.slots.count == 1, let window = own.values.first,
           applier.hasPane(window, with: guests, on: target.desktop, in: state) {
            runtime.seat(own, in: target.capture, of: target.id)
            return .placed([])
        }
        runtime.startRestoring(target)
        let result = await applier.apply(review.document, displayID: target.desktop.displayID, choices: review.plan.assignments,
            requiring: target.desktop, reviewed: review, validating: { [self] in tour.inputIsQuiet && tour.isCurrent })
        applier.forgetWorkspaceUndo(on: target.desktop.displayID)
        try tour.check()
        guard result.placed > 0, result.unplaced == 0 else {
            if attempt > 0 {
                defer { tour.handles(nil); tour.refresh() }
                for placement in review.plan.placements {
                    try await tour.ready()
                    tour.handles(state.windows.first { $0.id == placement.windowID }?.bundleIdentifier)
                    tour.refresh()
                    switch await model.tryWorkspacePlacement(placement, on: target.desktop, from: state,
                        validating: { tour.inputIsQuiet && tour.isCurrent }, pause: actions.pause) {
                    case .placed: continue
                    case .changed: return .failed(nil)
                    case .moved: found.moved.insert(placement.windowID)
                    case let .refused(larger):
                        // It came, but it needs more room. The next try plans with that.
                        if larger, attempt + 1 < Self.tries, found.larger.insert(placement.windowID).inserted { continue }
                    }
                    found.fixed.insert(placement.windowID)
                    leave(placement.windowID, .keepsPlace, in: state)
                }
            }
            // The words for Apply are about a layout that the user chose.
            return .failed(result.issues.first { [.couldNotFit, .fixedSize, .stillMoving].contains($0.kind) }?.message)
        }
        // An app can show only now that it needs more room than its pane has, and then its neighbour can.
        // The next try plans with that.
        let after = try? applier.snapshot()
        let larger = Set((after?.windows ?? []).filter { window in
            review.plan.placements.contains { $0.windowID == window.id && window.isTooLarge(for: $0.frame) }
        }.map(\.id))
        let count = found.larger.count
        found.larger.formUnion(larger)
        if attempt + 1 < Self.tries, found.larger.count > count { return .failed(nil) }
        // Some windows have no place of their own, or need more room than it has. An earlier try, or a larger
        // display, can have left them past the edge. A hidden tab may be larger than its pane.
        var open = apps(of: target.capture.slots.filter { review.plan.assignments[$0.id] == nil })
        for window in after?.windows ?? [] where !found.moved.contains(window.id) {
            if larger.contains(window.id) {
                guard reason(for: window.id, in: review.plan) != .behindTab else { continue }
                leave(window.id, .noRoom, in: state)
                if let app = window.bundleIdentifier { open.insert(app.lowercased()) }
            } else if review.withoutRoom.contains(window.id) {
                let reason = reason(for: window.id, in: review.plan)
                leave(window.id, reason, in: state)
                guard reason == .floats else { continue }
            } else if !found.fixed.contains(window.id) { continue }
            // A fixed window has already been reported. A substitute can fill its saved place.
            // The app of a window that stays larger just refused less, so the window only moves.
            if let after {
                try await keepInside(window, at: area.map(larger.contains(window.id) ? window.frame.moved(into:) : window.inside),
                                     on: target.desktop, from: after, reportFailure: !found.fixed.contains(window.id))
            }
        }
        let complete = review.document.slots.count == target.capture.slots.count
        runtime.seat(own, in: target.capture, of: target.id)
        runtime.finishRestoring(target, windows: complete ? Set(review.plan.assignments.values) : nil)
        return .placed(open)
    }

    private func keepInside(_ window: WindowSnapshot, at frame: BTRect?, on desktop: SavedLayoutDesktop,
                            from state: SavedLayoutApplySnapshot, reportFailure: Bool = true) async throws {
        guard let frame, !frame.approximatelyEquals(window.frame) else { return }
        tour.handles(window.bundleIdentifier)
        tour.refresh()
        defer { tour.handles(nil); tour.refresh() }
        var interrupted = false
        func correct() async throws -> BetterTileModel.WorkspacePlacementResult {
            let result = await model.tryWorkspacePlacement(.init(windowID: window.id, frame: frame), on: desktop, from: state,
                validating: {
                    guard tour.isCurrent else { return false }
                    guard tour.inputIsQuiet else { interrupted = true; return false }
                    return true
                }, pause: actions.pause)
            try tour.check()
            return result
        }
        var result = try await correct()
        if interrupted {
            // A click is not a refusal. Check the same window against the original
            // review once more after input stops. A later move still wins.
            try await tour.ready()
            result = try await correct()
        }
        guard reportFailure else { return }
        // This is the last correction, even when every saved pane was filled.
        // A replacement in another pane cannot put this window back on screen.
        let reason: WindowGathering.Reason
        switch result {
        case .placed: return
        case .changed: reason = .changingWindows
        case .moved, .refused: reason = .keepsPlace
        }
        let name = window.bundleIdentifier.flatMap { model.savedLayoutApplier?.application($0)?.name }
        gathering.leave(name ?? Self.unnamed, reason)
    }

    private func leave(_ window: WindowID, _ reason: WindowGathering.Reason, in state: SavedLayoutApplySnapshot) {
        let app = state.windows.first { $0.id == window }?.bundleIdentifier
        gathering.leave(app.flatMap { model.savedLayoutApplier?.application($0)?.name } ?? Self.unnamed, reason, of: app?.lowercased())
    }

    /// Where a window went that does not fit its place.
    private func reason(for window: WindowID, in plan: SavedLayoutApplyPlan) -> WindowGathering.Reason {
        guard case let .tabbed(state) = plan.targetSession, let pane = state.pane(containing: window) else { return .floats }
        return pane.selected == window ? .noRoom : .behindTab
    }

    // MARK: What the user sees

    private func name(_ desktop: SavedLayoutDesktop) -> String { tour.name(desktop) }

    /// Keep the reasons of the desktop that is done now. An earlier try can have found another way,
    /// and another window of the app can have taken the place of one that does not move.
    private func reasons(_ left: Set<String>, _ open: Set<String>) -> [WindowGathering.Skipped] {
        gathering.takeReasons().compactMap { skipped in
            guard let app = skipped.app else { return skipped }
            if skipped.reason == .unknownDesktop { return left.union(open).contains(app) ? skipped : (.unknownExtra, skipped.name, app) }
            return (skipped.reason.requiresOpenPlace ? open : left).contains(app) ? skipped : nil
        }
    }

    /// A saved window, its place or the starting desktop did not come back.
    private(set) var hasWarning = false

    private func report() {
        var skipped: [WindowGathering.Reason: [String]] = [:]
        for item in targets.flatMap({ outcomes[$0.id]?.skipped ?? [] }) {
            let reason = gathering.lastReason(item)
            if skipped[reason]?.contains(item.name) != true { skipped[reason, default: []].append(item.name) }
            if reason.losesWindow { addMissedApplication(item.name, item.app) }
        }
        hasWarning = !notes.isEmpty || skipped.keys.contains(where: \.losesWindow)
        for (reason, apps) in skipped.sorted(by: { $0.key.rawValue < $1.key.rawValue }) { notes.append(reason.text(apps)) }
        notes += tour.lostWindows
    }

    private func addMissedApplication(_ name: String, _ bundleID: String?) {
        guard name != Self.unnamed else { return }
        if let index = missedApplications.firstIndex(where: { known in
            if let id = known.bundleID, let bundleID { return id == bundleID }
            return known.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            missedApplications[index].bundleID = missedApplications[index].bundleID ?? bundleID
        } else {
            missedApplications.append((bundleID, name))
        }
    }
}

extension WorkspaceObservation {
    func isFullScreen(_ window: WindowSnapshot) -> Bool {
        window.isFullScreen || desktop.map { !$0.fullscreenSpaceIDs.isDisjoint(with: $0.windowMembership[window.id] ?? []) } == true
    }

    /// The windows of these apps that belong to one desktop, the last used
    /// first. Every other window stays out of Restore's way.
    /// - Parameter sightings: Where a window was seen, for one whose desktop macOS does not tell.
    func restorableWindows(of apps: Set<String>, homes: [WindowID: SavedLayoutDesktop], sightings: [WindowID: SavedLayoutDesktop] = [:],
                           usable: (WindowSnapshot) -> Bool) -> [WorkspaceWindowSupply.Window] {
        guard let desktop else { return [] }
        return windows.compactMap { window in
            guard let app = window.bundleIdentifier?.lowercased(), apps.contains(app), !isFullScreen(window), !window.isHidden,
                  let spaces = desktop.windowMembership[window.id].flatMap({ $0.isEmpty ? nil : $0 }) ?? sightings[window.id].map({ [$0.spaceID] }),
                  spaces.count == 1, let space = spaces.first, desktop.desktopOrder[window.displayID]?.contains(space) == true
            else { return nil }
            guard usable(window.whenOpen) else { return nil }
            return .init(id: window.id, app: app, desktop: .init(displayID: window.displayID, spaceID: space), isMinimized: window.isMinimized,
                         home: homes[window.id])
        }
    }
}

extension WindowSnapshot {
    /// The window as it is outside the Dock. macOS calls every minimized window a dialog.
    var whenOpen: Self {
        guard isMinimized else { return self }
        var open = self
        open.isMinimized = false
        open.isFloating = false
        return open
    }

    func isLarger(than place: BTRect) -> Bool {
        frame.size.width > place.size.width + 2 || frame.size.height > place.size.height + 2
    }

    /// An app can keep its own size and move just far enough to stay inside the display.
    func tookPlace(at place: BTRect, in area: BTRect) -> Bool {
        if SteppedSizeAcceptance.keepsPlace(requested: place, actual: frame) { return true }
        let inside = BTRect(origin: place.origin, size: frame.size).moved(into: area)
        return isLarger(than: place) && SteppedSizeAcceptance.keepsPlace(requested: inside, actual: frame)
    }

    /// Larger than an app that resizes in steps can be there.
    func isTooLarge(for place: BTRect) -> Bool {
        isLarger(than: place) && SteppedSizeAcceptance.evaluate(requested: place, actual: frame, allowsGrowth: true) == .rejected
    }

    /// The window inside the display. One that is larger than the display gets as small as its app allows.
    func inside(_ area: BTRect) -> BTRect {
        let minimum = constraints.minimumSize
        let size = BTSize(width: min(frame.size.width, max(area.size.width, minimum.width)),
                          height: min(frame.size.height, max(area.size.height, minimum.height)))
        return BTRect(x: frame.minX, y: frame.minY, width: size.width, height: size.height).moved(into: area)
    }
}
