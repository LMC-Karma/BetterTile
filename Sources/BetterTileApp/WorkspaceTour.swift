// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation

/// Goes from desktop to desktop for Save, Restore and Apply. It waits while the
/// user clicks or types and then goes on from the desktop that shows.
@MainActor final class WorkspaceTour {
    typealias Problem = WorkspaceSetupCapture.Problem
    let screens: [DisplaySnapshot]
    /// Where the command began, on each display. It ends there too.
    private(set) var starts: [SavedLayoutDesktop] = []
    /// Displays that macOS keeps in a full-screen app. The command does not go there.
    var leftAlone = Set<DisplayID>()
    /// Where the user chose the command, when another desktop shows as it begins.
    var missedHomes: [DisplayID: SavedLayoutDesktop] = [:]
    private let runtime: WorkspaceRuntime
    private let actions: WorkspaceRestoration.Actions
    private let command: String
    /// The revision of the saved setup. Nil for a command that does not use the setup.
    private let revision: Int?
    private var model: BetterTileModel { runtime.model }
    /// The last action of BetterTile or of the user. Later input is the user's.
    var since: TimeInterval
    /// Pauses that are left for a user who keeps working.
    private var patience = 120
    /// Save can need several visits. A single hold gets one wait across them.
    private var wait = WorkspaceRuntime.Wait()
    private var modifierBlockedVisit = false
    /// The desktops that showed while the user clicked or typed. What changed there since is the user's wish.
    var usedByUser = Set<SavedLayoutDesktop>()

    init(runtime: WorkspaceRuntime, actions: WorkspaceRestoration.Actions, command: String, since: TimeInterval,
         usesSetup: Bool = true) {
        self.runtime = runtime
        self.actions = actions
        self.command = command
        self.since = since
        screens = runtime.model.connectedDisplays()
        revision = usesSetup ? runtime.setup.revision : nil
    }

    /// The setup file, the displays and the request are still the ones that the user chose.
    var isCurrent: Bool {
        !Task.isCancelled && displaysAreTheSame && setupIsTheSame
    }

    private var setupIsTheSame: Bool { revision.map { runtime.setup.revision == $0 && runtime.setupFileIsCurrent } ?? true }

    /// The Dock can change a work area at any time. That is no reason to stop.
    private var displaysAreTheSame: Bool {
        let now = model.connectedDisplays()
        return now.count == screens.count && screens.allSatisfy { screen in
            now.contains { $0.id == screen.id && $0.frame == screen.frame && $0.persistentIdentifier == screen.persistentIdentifier }
        }
    }

    var inputIsQuiet: Bool { actions.inputIsQuiet(since) }

    func check() throws {
        try Task.checkCancellation()
        guard !isCurrent else { return }
        throw Problem("\(command) stopped because " + (displaysAreTheSame ? "the saved setup changed."
            : "a display was connected or disconnected."))
    }

    static let passwordWait = "Waiting because a password field is active…"

    /// Waits for the user to finish, and for the desktop to settle.
    func ready(for destination: SavedLayoutDesktop? = nil) async throws {
        try check()
        let earlier = runtime.setup.progress, start = since
        var waited = false
        while true {
            let input = actions.input(since)
            if input == .quiet && !wasStopped {
                wait = .init()
                break
            }
            // Only Save reads a setup. Let it check the windows in place.
            // A different desktop still needs a quiet keyboard and mouse.
            if needsPlaces, !wasStopped, input == .modifier,
               destination.map({ here(on: $0.displayID) == $0 }) ?? true { break }
            // Let Adaptive respond normally if the user takes over during Restore.
            if !model.restoringDesktops.isEmpty { model.resumeAdaptiveSweeps() }
            wasStopped = false
            let isPassword = runtime.passwordFieldIsActive
            if input == .modifier, wait.modifierExpired {
                if needsPlaces, destination != nil {
                    modifierBlockedVisit = true
                    noteWait(forUser: false)
                    return
                }
                throw Problem("\(command) stopped because \(WorkspaceRuntime.Wait.modifierReason)")
            }
            wait.note(input, isPassword: isPassword, pauses: 4)
            guard patience > 0 else {
                throw Problem("\(command) stopped because " + (isPassword ? "a password field stayed active." : "the Mac stayed in use."))
            }
            waited = true
            if input != .modifier {
                userWasActive = true
                if !isPassword { usedByUser.formUnion(shownDesktops) }
            }
            show(on: shown ?? screens.first?.id)
            if isPassword { say(Self.passwordWait, waitsForUser: true) }
            else if input == .modifier { say("Waiting for the modifier keys to be released…", waitsForUser: true) }
            else { say("Waiting while you type or click…", waitsForUser: true) }
            // A desktop can show a password field that nobody uses now.
            if input == .busy { _ = await actions.takeKeyboard(start) }
            since = ProcessInfo.processInfo.systemUptime
            for _ in 0..<4 { patience -= 1; try await actions.pause() }
            try check()
        }
        if waited {
            patience = 120
            if let earlier { say(earlier) }
        }
        try await settle()
        noteUser()
        // Another command, or a visit to end Focus mode, can have left another desktop on the screen.
        if starts.isEmpty { starts = revision == nil ? shownDesktops : shownDesktops.map(runtime.applyHome) }
    }

    /// The user stopped a visit or a carry. A desktop switch of theirs takes about half a second.
    var wasStopped = false
    /// The user was active, and what shows next can be their choice.
    private var userWasActive = false
    private func noteUser() {
        if userWasActive { runtime.noteUserDesktops(shownDesktops) }
        userWasActive = false
    }

    /// A desktop can still be arranging its windows. Wait only while it is busy.
    func settle() async throws {
        // A visit during Restore often has only the last window event left.
        // Check that event promptly. Keep the same limit for a busy desktop.
        var remaining = Duration.milliseconds(5_250)
        var delay = Duration.milliseconds(model.restoringDesktops.isEmpty ? 350 : 50)
        while remaining > .zero, !model.canRememberWorkspaceChanges && leftAlone.isSuperset(of: model.fullScreenDisplays)
                || model.expectsLayoutSweep && !restless.isSuperset(of: workplaces) || userGoesOn {
            try check()
            let pause = min(delay, remaining)
            try await actions.wait(pause)
            remaining -= pause
            delay = min(delay * 2, .milliseconds(350))
        }
        if remaining == .zero, !userGoesOn { restless.formUnion(workplaces) }
        try check()
    }
    /// The user interrupted the command, and macOS can still have a slide of theirs to show. The next keys of the command
    /// could lead to the same desktop, and then nobody can tell whose slide shows. A queued command knows when it ends.
    private var userGoesOn: Bool { userWasActive && runtime.followsUserKeys }
    /// Adaptive tries again and again on a desktop where an app refuses its pane. One wait there is enough.
    private var restless = Set<SavedLayoutDesktop>()
    /// The display of the last visit.
    private var visited: DisplayID?
    /// The desktop that the command works on. Before the first visit, every one that shows.
    private var workplaces: [SavedLayoutDesktop] { visited.flatMap(here).map { [$0] } ?? shownDesktops }

    private var shownDesktops: [SavedLayoutDesktop] { screens.filter { !leftAlone.contains($0.id) }.compactMap { here(on: $0.id) } }

    func here(on display: DisplayID) -> SavedLayoutDesktop? {
        model.workspaceTopology()?.currentSpace(on: display).map { .init(displayID: display, spaceID: $0) }
    }

    /// Why the last desktop did not show.
    var unreachableReason: String {
        if modifierBlockedVisit { return WorkspaceRuntime.Wait.modifierReason }
        return wasInterrupted ? "The desktop switch was interrupted." : runtime.unreachableReason
    }
    private var wasInterrupted = false

    /// Goes to a desktop. After an interruption it starts again from the
    /// desktop that shows then.
    /// - Parameter yields: Whether another desktop that the user chose meanwhile stays.
    func arrive(at desktop: SavedLayoutDesktop, yields: Bool = false) async throws -> Bool {
        var refusals = 0, missingLists = 0
        wasInterrupted = false
        modifierBlockedVisit = false
        visited = desktop.displayID
        for _ in 0..<8 where refusals < 2 {
            try await ready(for: desktop)
            guard !modifierBlockedVisit else { return false }
            let list = model.workspaceTopology()
            missingLists = list == nil ? missingLists + 1 : 0
            guard let space = list?.currentSpace(on: desktop.displayID) else { try await actions.pause(); continue }
            let origin = SavedLayoutDesktop(displayID: desktop.displayID, spaceID: space)
            if origin == desktop || yields && runtime.isUserChoice(origin) { return true }
            // The desktop can change during settle(), after a read was allowed.
            if needsPlaces && !inputIsQuiet {
                (wasInterrupted, wasStopped) = (true, true)
                continue
            }
            runtime.noteSetupTrip(to: desktop)
            show(on: desktop.displayID)
            if await go(from: origin, to: desktop, while: { [self] in isCurrent }) { try await settle() } else {
                // The keys of this visit are not the user's. Without a user it was macOS that
                // stayed. One more try, then this desktop is out of reach.
                since = ProcessInfo.processInfo.systemUptime
                let wasStopped = actions.wasStopped()
                try await actions.pause()
                if wasStopped || !inputIsQuiet || here(on: desktop.displayID).map(runtime.isUserChoice) == true {
                    (wasInterrupted, userWasActive, self.wasStopped) = (true, true, true)
                } else { refusals += 1 }
                if wasStopped { usedByUser.formUnion(shownDesktops) }
            }
        }
        if refusals == 2 { wasInterrupted = false }
        // Retry a short loss here. Repeating that wait for every remaining desktop cannot help when the entire list is gone.
        let list = model.workspaceTopology()
        if missingLists >= 6, list == nil {
            lastFailedObservation = model.clock.now
            throw Problem("BetterTile couldn’t read your desktops, so \(command) stopped.")
        }
        return list?.currentSpace(on: desktop.displayID) == desktop.spaceID
    }

    /// One step to a desktop. An app can open in full screen, or the user can go to one.
    /// From there it first goes to the desktop beside it.
    private func go(from origin: SavedLayoutDesktop, to desktop: SavedLayoutDesktop, while allowed: () -> Bool) async -> Bool {
        if model.fullScreenDisplays.contains(origin.displayID) {
            guard let left = await actions.showDesktop(on: origin.displayID, since: since) else { return false }
            since = left
        } else {
            guard let arrival = await actions.visit(origin, desktop.spaceID, since, allowed) else { return false }
            since = arrival.inputSince
        }
        return true
    }

    /// Shows a desktop again that the command left. macOS can refuse some steps in a row, so this takes more tries.
    /// - Returns: Nil when the desktop shows, or what to tell the user.
    func goBack(to start: SavedLayoutDesktop) async throws -> String? {
        for _ in 0..<3 where try await arrive(at: start, yields: true) { return nil }
        return "BetterTile couldn’t return to \(name(start)). \(unreachableReason)"
    }

    /// Runs the command. When it stops early, it goes back to the desktops where it began.
    /// A setup that something else replaced ends every step.
    /// - Parameter undoing: What it has to put right first.
    func run<Value>(_ body: () async throws -> Value, undoing: @escaping @MainActor () async -> Void = {}) async throws -> Value {
        do { return try await body() } catch {
            runtime.leaveSetupApplications()
            noteWait(forUser: false)
            guard setupIsTheSame else { throw error }
            // A cancelled task cannot wait any more.
            await Task {
                await undoing()
                await comeBack(to: revision == nil ? starts.map(runtime.applyHome) : starts)
                var notes = lostWindows
                if let broughtNote { notes.append(broughtNote) }
                runtime.lostWindow = notes.isEmpty ? nil : notes.joined(separator: " ")
            }.value
            throw error
        }
    }

    /// - Parameter first: Something has to be put right there, before the way to the desktop of the user.
    func comeBack(to starts: [SavedLayoutDesktop], first: Bool = false) async {
        since = ProcessInfo.processInfo.systemUptime
        noteUser()
        defer { noteWait(forUser: false) }
        for start in first ? starts : starts.map({ runtime.lastChoice(on: $0.displayID) ?? $0 }) {
            // Input, also a second Escape, is no reason to leave the user on a desktop where only the command went.
            // A desktop switch of theirs gets the time to end first.
            var looks = 0, visits = 0, waits = 0, rest = 1
            while visits < 12, waits < 40 {
                guard (try? await actions.pause()) != nil, setupIsTheSame else { return }
                // Observation already retried the whole desktop list. Allow one more second across all displays.
                // No switch is safe without knowing which desktop shows.
                if let failed = lastFailedObservation {
                    if model.workspaceTopology() != nil { lastFailedObservation = nil }
                    else if model.clock.now - failed >= .seconds(1) { return }
                    else { continue }
                }
                let input = actions.input(since)
                guard input == .quiet else {
                    // A held modifier needs no second wait if there is no trip back.
                    if input == .modifier, here(on: start.displayID) == start, !runtime.isLeaving(start) { break }
                    noteWait(forUser: true)
                    (since, userWasActive, rest) = (ProcessInfo.processInfo.systemUptime, true, 3)
                    waits += 1
                    continue
                }
                guard let origin = here(on: start.displayID) else { waits += 1; continue }
                if looks < 8, runtime.isLeaving(origin) { looks += 1; continue }
                if origin == start { break }
                if rest > 0 { rest -= 1; continue }
                noteUser()
                // A desktop that the user chose meanwhile stays.
                if !model.fullScreenDisplays.contains(start.displayID) && runtime.isUserChoice(origin) { break }
                runtime.leaveSetupPlace()
                say("Stopping…")
                visits += 1
                if await takesAlong(from: origin, to: start) { continue }
                guard await !go(from: origin, to: start, while: { [self] in setupIsTheSame }) else { continue }
                if actions.wasStopped() { (userWasActive, rest) = (true, 3) }
                since = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    /// The windows that BetterTile began to take along and that did not arrive, with the desktop where each one was first.
    private struct Trip {
        let app: String
        let bundleID: String
        let binding: UInt64
        let from: SavedLayoutDesktop
        let to: SavedLayoutDesktop
    }
    private var taken: [WindowID: Trip] = [:]
    /// The last one.
    private var moving: WindowID?
    private var hasTakenAlong = false
    /// A stopped Apply can have brought windows to its desktop without arranging any of them.
    private var broughtTo: SavedLayoutDesktop?
    /// Gathering can finish before the user stops placement.
    var broughtNote: String? { broughtTo.map { "Windows brought to \(name($0)) stay there." } }

    func broughtWindow(to desktop: SavedLayoutDesktop) {
        if revision == nil { broughtTo = desktop }
    }

    private func stillTracks(_ id: WindowID, on trip: Trip) -> Bool {
        !model.closedWorkspaceWindows.contains(id) && model.workspaceBindingsAreCurrent([id], asOf: trip.binding)
    }

    func takes(_ window: WindowID, of app: String, bundleID: String, from: SavedLayoutDesktop, to: SavedLayoutDesktop) {
        moving = window
        let first = taken[window].flatMap { stillTracks(window, on: $0) ? $0.from : nil }
        taken[window] = Trip(app: app, bundleID: bundleID, binding: model.workspaceBindingRevision, from: first ?? from, to: to)
    }

    /// - Returns: The desktop where the window was first.
    func hasTaken(_ window: WindowID) -> SavedLayoutDesktop? {
        if moving == window { moving = nil }
        guard let trip = taken.removeValue(forKey: window), stillTracks(window, on: trip) else { return nil }
        if trip.from != trip.to { broughtWindow(to: trip.to) }
        return trip.from
    }

    /// The windows whose trip ended early although macOS had already taken them there, each with the desktop where it was first.
    func lateArrivals() -> [WindowID: SavedLayoutDesktop] {
        let places = model.workspaceTopology()?.windowMembership ?? [:]
        return Dictionary(uniqueKeysWithValues: taken.filter { places[$0.key] == [$0.value.to.spaceID] }.keys.compactMap { id in hasTaken(id).map { (id, $0) } })
    }

    /// A carry that stopped can leave its window on a desktop in between. It comes along when the way back ends where it began or was going.
    private func takesAlong(from origin: SavedLayoutDesktop, to start: SavedLayoutDesktop) async -> Bool {
        guard let moving, let trip = taken[moving], !hasTakenAlong, origin != trip.from, [trip.from, trip.to].contains(start),
              !model.fullScreenDisplays.contains(origin.displayID),
              let state = model.observeWorkspace(includeRemote: false, app: trip.bundleID),
              state.desktop?.windowMembership[moving] == [origin.spaceID],
              let window = state.windows.first(where: { $0.id == moving }), window.displayID == origin.displayID,
              window.bundleIdentifier?.lowercased() == trip.bundleID.lowercased(), model.isWorkspaceLayoutWindow(window),
              !window.isMinimized, !window.isHidden, !state.isFullScreen(window), stillTracks(moving, on: trip) else { return false }
        hasTakenAlong = true
        guard case let .arrived(arrival) = await actions.carry(moving, origin, start.spaceID, since, false, { [self] in
            setupIsTheSame && stillTracks(moving, on: trip) && model.configuration.applicationRules.rule(for: trip.bundleID).allowsBentoParticipation
        }) else {
            since = ProcessInfo.processInfo.systemUptime
            if actions.wasStopped() { userWasActive = true }
            return false
        }
        if start == trip.to, trip.from != start { broughtWindow(to: start) }
        since = arrival.inputSince
        return true
    }

    /// Names each window that BetterTile left on a desktop on the way.
    var lostWindows: [String] {
        let places = model.workspaceTopology()?.windowMembership ?? [:]
        return taken.sorted { $0.key < $1.key }.compactMap { id, window in
            guard stillTracks(id, on: window), let spaces = places[id], spaces.count == 1, let space = spaces.first,
                  space != window.from.spaceID, space != window.to.spaceID else { return nil }
            return "\(window.app) is on \(name(.init(displayID: window.to.displayID, spaceID: space))) now."
        }
    }

    /// The command opens or shows an app now.
    func opens() { runtime.noteOpening() }

    /// The display with the notice. Nil while the command does nothing that the user can see.
    var shown: DisplayID?

    /// The step to show again after Restore works on one app. Apply has its own progress.
    var setupStep: String? { revision == nil ? nil : runtime.setup.progress }

    /// Says what the command does now.
    /// - Parameters:
    ///   - app: The bundle identifier of the one app that this step is about. Nil keeps the last one.
    ///   - waitsForUser: Whether nothing goes on until the user is done. The next text ends that.
    func say(_ text: String, about app: String? = nil, opening: Bool = false, waitsForUser: Bool = false) {
        runtime.setup.progress = text
        if let app { runtime.noteSetupApplication(app, opening: opening) }
        runtime.noteSetupWait(waitsForUser)
        // The notice of Save and Restore can show before their first visit.
        show(on: shown ?? runtime.setupNoticeDisplay)
    }

    /// The app that the command opens, shows or moves now. The next text or `refresh` shows it.
    func handles(_ app: String?) { runtime.noteSetupApplication(app) }

    /// Shows a change of the apps that comes without a new text.
    func refresh() { runtime.refreshSetupNotice() }

    /// The user has to see the desktop while the command waits for them.
    func noteWait(forUser isWaiting: Bool) {
        runtime.noteSetupWait(isWaiting)
        refresh()
    }

    /// From here on the user sees a change without a click. Say why, and how to stop it.
    func show(on display: DisplayID?) {
        shown = display
        guard let display else { return }
        runtime.showProgress(on: display)
    }

    private var lastFailedObservation: BetterTileClock.Instant?

    /// All windows, once the desktops are readable. An app can need a moment before it answers.
    func observe() async throws -> WorkspaceObservation? {
        for look in 1...6 {
            try check()
            if let state = model.observeWorkspace(), let desktop = state.desktop {
                // Windows without any desktop mean that macOS did not answer yet.
                if !desktop.windowMembership.isEmpty { knowsNoPlaces = false } else if look == 6, !state.windows.isEmpty { knowsNoPlaces = true }
                if state.windows.isEmpty || !desktop.windowMembership.isEmpty || knowsNoPlaces && !needsPlaces {
                    lastFailedObservation = nil
                    return state
                }
            }
            // Escape can arrive during this pause. The return trip needs to know the last read failed.
            lastFailedObservation = model.clock.now
            try await actions.pause()
        }
        return nil
    }

    /// macOS told no desktop of any window for two seconds. After a login, the first window can be like that.
    /// It must not keep the other apps closed.
    private(set) var knowsNoPlaces = false
    /// Only setup capture can read in place with a modifier down. It must
    /// know the desktops of the windows or the save could leave them out.
    var needsPlaces = false

    /// Where each open window was saved. Empty for a command that does not use the setup: Apply takes the nearest window.
    var homes: [WindowID: SavedLayoutDesktop] { revision == nil ? [:] : runtime.homes }

    func name(_ desktop: SavedLayoutDesktop) -> String { runtime.setupName(of: desktop, among: screens) }
    /// Names the desktop that Save or Restore works on from here on. The notice shows its number and its apps too.
    func begin(_ desktop: SavedLayoutDesktop, applications: [String]) -> String {
        // A desktop on the next display can already be visible. No switch will move the notice for us.
        if shown != nil || runtime.setupNoticeDisplay != nil { shown = desktop.displayID }
        return runtime.setupName(workingOn: desktop, applications: applications, among: screens)
    }

    /// The last look showed these apps on the desktop that the command works on.
    func found(_ applications: [String], on desktop: SavedLayoutDesktop) {
        runtime.noteSetupApplications(applications, on: desktop)
        refresh()
    }

    /// A desktop that a command left out.
    typealias Failure = (name: String, reason: String)

    /// One sentence for all desktops with the same reason.
    static func sentences(_ failures: [Failure], done: String) -> [String] {
        var reasons: [String] = [], names: [String: [String]] = [:]
        for (name, reason) in failures where names[reason]?.contains(name) != true {
            if names[reason] == nil { reasons.append(reason) }
            names[reason, default: []].append(name)
        }
        return reasons.map { reason in
            let desktops = names[reason]!
            return "\(ListFormatter.localizedString(byJoining: desktops)) \(desktops.count == 1 ? "isn’t" : "aren’t") \(done). \(reason)"
        }
    }
}
