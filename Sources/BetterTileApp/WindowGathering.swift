// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS

/// Brings the windows that a desktop misses: out of the Dock, out of a hidden
/// app, from another desktop or display, or by opening the app. Restore Setup
/// and Apply share it. What does not work out is left, with the reason.
@MainActor final class WindowGathering {
    enum Reason: Int {
        case notInstalled, off, notAsked, noAnswer, noWindow, noCarry, stepsOff, inDock, covered, fullScreen, noFittingWindow, keepsPlace, noRoom, floats, behindTab, unknownDesktop
        /// The same for a window that no saved place needs.
        case unknownExtra
        case focusMode, changingWindows, stillStarting, noLaunchReply

        var issueKind: SavedLayoutIssueKind {
            switch self {
            case .notInstalled: .notInstalled
            case .noCarry, .stepsOff, .inDock, .covered, .fullScreen, .focusMode: .onAnotherDesktop
            default: .notRunning
            }
        }

        func text(_ apps: [String]) -> String {
            let names = ListFormatter.localizedString(byJoining: apps), one = apps.count == 1
            return switch self {
            case .notInstalled: "\(names) \(one ? "isn’t" : "aren’t") installed."
            case .off: "\(names) \(one ? "is" : "are") off in Per-App Rules."
            case .notAsked: "BetterTile didn’t ask \(names) for a new window."
            case .noAnswer: "\(names) \(one ? "isn’t" : "aren’t") responding."
            case .changingWindows: "The windows of \(names) kept changing."
            case .stillStarting: "\(names) \(one ? "was" : "were") still starting. Try again when \(one ? "it’s" : "they’re") ready."
            case .noLaunchReply: "macOS didn’t confirm the request. \(names) may still open."
            case .noWindow: "BetterTile couldn’t open \(one ? "a window" : "windows") of \(names)."
            case .noCarry: "BetterTile couldn’t move \(one ? "a window of \(names) to its desktop" : "windows of \(names) to their desktops")."
            case .stepsOff: "BetterTile couldn’t move \(one ? "a window of \(names) to its desktop" : "windows of \(names) to their desktops"), because Use desktop shortcuts is off."
            case .inDock: "\(one ? "A window" : "Windows") of \(names) stayed minimized."
            case .focusMode: "BetterTile skipped \(one ? "a window" : "windows") of \(names) because Focus mode stayed on."
            case .covered: "\(names) \(one ? "stays" : "stay") on another display, because a full-screen app is in front there."
            case .fullScreen: "\(names) \(one ? "stays" : "stay") in full screen."
            case .noFittingWindow: "\(names) \(one ? "has" : "have") no window that fits a layout."
            case .keepsPlace: "\(names) \(one ? "keeps its" : "keep their") own size or place."
            case .noRoom: "\(names) \(one ? "needs more room than its place has, so it stays larger" : "need more room than their places have, so they stay larger")."
            case .floats: "\(names) \(one ? "needs more room than its place has, so it floats" : "need more room than their places have, so they float")."
            case .behindTab: "\(names) \(one ? "needs more room than its place has, so it is behind another tab" : "need more room than their places have, so they are behind other tabs")."
            case .unknownDesktop, .unknownExtra: "macOS didn’t tell the desktop of a window of \(names), so it stayed where it was."
            }
        }

        /// Whether a window is missing on its desktop, and not only because the user or the app wants it so.
        var isMissing: Bool {
            [.notInstalled, .notAsked, .noAnswer, .changingWindows, .stillStarting, .noLaunchReply, .noWindow, .noCarry, .stepsOff, .inDock,
             .covered, .unknownDesktop, .focusMode].contains(self)
        }

        /// Whether a saved window or its place did not come back. Restore warns for these and names their apps.
        var losesWindow: Bool { self == .keepsPlace || isMissing }

        /// A substitute or a late window can still fill the saved place before Restore ends.
        var requiresOpenPlace: Bool {
            [.keepsPlace, .noRoom, .floats, .behindTab, .stillStarting, .noLaunchReply, .noWindow].contains(self)
        }
    }

    private let tour: WorkspaceTour
    private let model: BetterTileModel
    private let actions: WorkspaceRestoration.Actions
    private let launcher: any PaneApplicationLaunching
    /// The saved spelling of each app. Everything else compares in lowercase.
    private let spelling: [String: String]
    /// How many windows of each app a desktop needs.
    var needs: [SavedLayoutDesktop: [String: Int]]
    /// Only Restore leaves these desktops alone. Apply can end Focus mode to bring a window.
    private let keptFocusModes: Set<SavedLayoutDesktop>
    private(set) var keptWindows = Set<WindowID>()
    private var keptApps = Set<String>()
    /// The apps that may open, in lowercase. Nil for all.
    var allowed: Set<String>?
    /// Apply Here can bring windows only from the apps it named. Nil outside that confirmation.
    var bringingApps: Set<String>?
    /// Only after bringing the promised windows can Apply ask for another one.
    var requiredOpenWindows: [String: Int] = [:]
    /// The desktop of an Apply. It leaves a full-screen app on another display alone, so the windows of that display stay there.
    var applyDesktop: SavedLayoutDesktop?
    /// Apply will move these windows directly to the panes the user chose.
    var reserved = Set<WindowID>()
    /// A check can continue on the next desktop when a launch supplies its
    /// windows one at a time. Once it finishes, never repeat it for each pane.
    private enum Startup { case expectingMore, checked }
    private var startup: [String: Startup] = [:]

    /// The apps that this command launched or reopened.
    private var opened = Set<String>()
    private var answered = Set<String>()
    /// Count each app that supplied a window once, even if it appeared on a
    /// later desktop. macOS accepting a launch alone does not count.
    var openedAppCount: Int {
        answered.count { key in
            guard let instance = requested[key], let app = application(key) else { return false }
            return isRunning(instance, of: app)
        }
    }
    /// An app that got the request to open while the user cancelled.
    private(set) var unconfirmedOpen: String?
    /// How often each window was asked to move or to come back.
    private var tried: [WindowID: Int] = [:]
    /// How often a try did not count, because another window seemed to be there already.
    private var spared: [WindowID: Int] = [:]
    private var interruptions = 0
    /// Apps with a window that did not come although it had all its tries. Their other windows get two.
    private var stubborn: [String: Int] = [:]
    /// How often macOS took no window along, and the kinds of desktop shortcut that failed for each app.
    private var refusals = 0, failedKinds: [String: Set<Bool>] = [:]
    /// The kind of desktop shortcut that failed last for a window. Its next try uses the other kind.
    private var refusedKind: [WindowID: Bool] = [:]
    private var hasCarried = false
    /// Whether a window came because this asked for it.
    private(set) var hasBrought = false
    /// The kind that worked last. Every window starts with it.
    private var otherShortcutsWork = false
    private var shown = Set<String>()
    /// Apps that opened no window when asked, each with its first reason. Never ask twice.
    private var refused: [String: Reason] = [:]
    /// Apps that were still starting when a desktop stopped waiting. Nothing asked them for a window yet.
    /// No desktop waits for such a start again. Once it ends, the app gets its turn.
    private var stalled = Set<String>()
    /// The process of each app that accepted the first launch, reopen or New Window request. It belongs to the
    /// whole command, even after it supplies a window. No desktop starts the app again, and only this process
    /// can get another request. An app that nobody asked yet has none, even if it brought back windows itself.
    private var requested: [String: PaneApplicationInstance] = [:]
    /// Apps that could not give every window that Apply asked them for. Another choice of the pane gets its turn.
    var failed = Set<String>()
    /// How many windows of each app Apply asked for.
    private var asked: [String: Int] = [:]
    /// The panes when Apply chose, and for each app the windows that were here and those that could come.
    /// Nil when no pane has a second choice.
    private var expectation: (demand: SavedLayoutDemand, windows: [String: (here: Int, coming: Int)])?
    /// Whether another window can end the wait for an app. The last try of Apply lets each wait end by itself.
    var followsArrivals = true
    /// Whether the wait for an app ended because Apply has to choose again.
    private var hasToChooseAgain = false
    /// The launches that got the request to open and showed no window before Apply chose again. Never send it twice.
    private var unanswered: [String: PaneApplicationInstance] = [:]
    /// The large window of each desktop where Focus mode ended for a window.
    private(set) var endedFocusModes: [SavedLayoutDesktop: (window: WindowID, action: WindowAction)] = [:]
    /// Desktops where a window came out of the Dock on its way to another one. For a moment it was the tab in front.
    var disturbed = Set<SavedLayoutDesktop>()
    /// Desktops that lost a window to another one.
    var reduced = Set<SavedLayoutDesktop>()
    /// Desktops that were visited only to find a window.
    private var looked = Set<SavedLayoutDesktop>()
    typealias Skipped = (reason: Reason, name: String, app: String?)
    private var skipped: [Skipped] = []

    init(tour: WorkspaceTour, model: BetterTileModel, actions: WorkspaceRestoration.Actions, launcher: any PaneApplicationLaunching,
         apps: [String], needs: [SavedLayoutDesktop: [String: Int]] = [:], keepingFocusOn kept: Set<SavedLayoutDesktop> = []) {
        self.tour = tour
        self.model = model
        self.actions = actions
        self.launcher = launcher
        self.needs = needs
        spelling = Dictionary(apps.map { ($0.lowercased(), $0) }) { first, _ in first }
        keptFocusModes = kept
        if !kept.isEmpty {
            keptWindows = Set(tour.homes.filter { kept.contains($0.value) }.keys)
            for desktop in kept {
                keptWindows.formUnion(model.focusModeWindows(on: desktop))
                if let saved = needs[desktop] { keptApps.formUnion(saved.keys) }
            }
        }
    }

    /// At login an app can show a start screen or bring back several
    /// windows, even after macOS reports that it finished launching.
    private func isStarting(_ app: ApplicationChoice, hasWindow: Bool) -> Bool {
        let check = startup[app.id.lowercased()]
        return launcher.isStarting(app) || check == .expectingMore
            || (!hasWindow || check == nil) && launcher.mayRestoreWindows(app, hasWindow: hasWindow)
    }

    func application(_ app: String) -> ApplicationChoice? { model.savedLayoutApplier?.application(spelling[app] ?? app) }

    func leave(_ name: String, _ reason: Reason, of app: String? = nil) { skipped.append((reason, name, app)) }
    func takeReasons() -> [Skipped] {
        defer { skipped = [] }
        return skipped
    }

    private func isCovered(_ place: SavedLayoutDesktop) -> Bool {
        if tour.leftAlone.contains(place.displayID) || keptFocusModes.contains(place) { return true }
        guard let applyDesktop, place.displayID != applyDesktop.displayID else { return false }
        return model.fullScreenDisplays.contains(place.displayID)
    }

    /// Whether a window can leave its place for this desktop.
    private func isReachable(_ window: WorkspaceWindowSupply.Window, from desktop: SavedLayoutDesktop) -> Bool {
        !isCovered(window.desktop) && (window.desktop == desktop
            || !sighted.contains(window.id) && (window.desktop.displayID != desktop.displayID || canCarry(window.app)))
    }

    /// Chooses the app for each pane that Apply would leave empty, or that gives its window to such a pane.
    /// A later call only asks for what the calls before did not: another choice of a pane, or a window that went away.
    ///
    /// - Parameter chosen: The app of each slot, in lowercase.
    /// - Returns: Whether there is something to bring.
    func choose(for demand: SavedLayoutDemand, on desktop: SavedLayoutDesktop, from supply: WorkspaceWindowSupply, chosen: inout [String: String]) -> Bool {
        func isUsable(_ app: String) -> Bool {
            guard !failed.contains(app), bringingApps?.contains(app) != false,
                  model.configuration.applicationRules.rule(for: spelling[app] ?? app).allowsBentoParticipation else { return false }
            guard let previous = asked[app] else { return true }
            let here = supply.open(app, on: desktop).count
            // Another pane can now need this app as a fallback. Only go beyond
            // the previous request when the plan counts every window here.
            return here < previous || here == demand.panes.count { $0.app == app }
        }
        let allocation = demand.allocation(open: { app in
            guard isUsable(app) else { return 0 }
            return hiddenCount(of: app) ?? windowsToBring(of: app, to: desktop, from: supply)
        }, canOpen: { app in
            if let minimum = requiredOpenWindows[app], supply.windows.count(where: { $0.app == app }) < minimum { return false }
            // An app with a window that cannot come opens no second one.
            return isUsable(app) && allowed?.contains(app) != false && application(app) != nil && !fullScreen.contains(app)
                && !supply.windows.contains { $0.app == app && !isReachable($0, from: desktop) }
        })
        var coming = allocation.coming
        // An app that cannot come still gets its reason.
        for slot in allocation.unfilled {
            guard let app = allocation.chosen[slot], !failed.contains(app), asked[app] == nil else { continue }
            coming[app, default: 0] += 1
        }
        chosen.merge(allocation.chosen.filter { chosen[$0.key] == nil || !allocation.unfilled.contains($0.key) }) { $1 }
        let wanted = coming.reduce(into: [:]) { $0[$1.key] = $1.value + supply.open($1.key, on: desktop).count }
        var known: [String: (here: Int, coming: Int)] = [:]
        for app in Set(demand.panes.filter { $0.apps.count > 1 }.flatMap(\.apps).map { $0.lowercased() }) where followsArrivals {
            let here = supply.open(app, on: desktop).count
            known[app] = (here, max(coming[app] ?? 0, available(app, on: desktop, in: supply) - here))
        }
        expectation = nil
        if !known.isEmpty { expectation = (demand, known) }
        needs = [desktop: wanted]
        asked.merge(wanted) { $1 }
        return !coming.isEmpty
    }

    /// The windows of an app that are not open on this desktop and can come.
    private func windowsToBring(of app: String, to desktop: SavedLayoutDesktop, from supply: WorkspaceWindowSupply) -> Int {
        supply.windows.count { $0.app == app && ($0.desktop != desktop || $0.isMinimized) && isReachable($0, from: desktop) }
    }

    /// An app that is hidden can answer with fewer windows than it has, but it has one. Nil when it is not hidden.
    private func hiddenCount(of app: String) -> Int? {
        application(app).map(launcher.isHidden) == true ? max(1, hiddenWindows[app, default: 0]) : nil
    }

    /// How many windows of an app are here or can come, by the rules of `choose`.
    /// The confirmation can name a transfer without allowing a launch.
    /// - Parameter includesHidden: Whether to ask macOS if the app is hidden. The many looks of a wait leave that out.
    private func available(_ app: String, on desktop: SavedLayoutDesktop, in supply: WorkspaceWindowSupply, includesHidden: Bool = true) -> Int {
        let here = supply.open(app, on: desktop).count
        guard !failed.contains(app), bringingApps?.contains(app) != false,
              model.configuration.applicationRules.rule(for: spelling[app] ?? app).allowsBentoParticipation else { return here }
        let count = here + windowsToBring(of: app, to: desktop, from: supply)
        return count == 0 && includesHidden ? hiddenCount(of: app) ?? 0 : count
    }

    /// How many empty panes get no window from those that can come. They need an app that opens one.
    func missingWindows(for demand: SavedLayoutDemand, on desktop: SavedLayoutDesktop, in supply: WorkspaceWindowSupply) -> Int {
        demand.allocation(open: { available($0, on: desktop, in: supply) - supply.open($0, on: desktop).count }, canOpen: { _ in false }).unfilled.count
    }

    /// Whether a window came that Apply did not expect and that fills an empty pane. It can also take the pane
    /// of an app that the empty one needs. Another window for a pane that has one is no reason to stop a wait.
    /// - Parameter isWaiting: Whether this is one of the looks while an app starts. The check before a request also finds hidden apps.
    private func hasNewChoice(on desktop: SavedLayoutDesktop, in supply: WorkspaceWindowSupply, isWaiting: Bool = false) -> Bool {
        guard let expectation else { return false }
        var came: [String: Int] = [:], expected: [String: Int] = [:]
        for (app, known) in expectation.windows {
            let count = max(0, available(app, on: desktop, in: supply, includesHidden: !isWaiting) - known.here)
            (came[app], expected[app]) = (count, min(count, known.coming))
        }
        guard came != expected else { return false }
        func filled(with windows: [String: Int]) -> Int {
            expectation.demand.allocation(open: { windows[$0, default: 0] }, canOpen: { _ in false }).coming.values.reduce(0, +)
        }
        return filled(with: came) > filled(with: expected)
    }

    /// A wait observed at login or a launch accepted during this step.
    private struct PendingStart {
        let instance: PaneApplicationInstance
        let since: BetterTileClock.Instant
        let requested: Bool
    }

    /// A launch can fill this desktop while another app opens. On the next desktop
    /// keep waiting for that same launch before asking for a missing window.
    private var acceptedStarts: [String: PendingStart] = [:]

    /// At login several apps can be starting together. Do ready work first. For an app
    /// with no window, time spent waiting for the same launch counts only once.
    private func next(_ apps: [String], from supply: WorkspaceWindowSupply, waiting: inout [String: PendingStart]) -> String? {
        guard apps.count > 1 else { return apps.first }
        for key in apps {
            if waiting[key]?.requested == true { continue }
            guard !supply.windows.contains(where: { $0.app == key }), let app = application(key),
                  launcher.isStarting(app) else { return key }
            if waiting[key] == nil, let launch = launcher.preferredInstance(in: launcher.runningInstances(of: app)) {
                waiting[key] = PendingStart(instance: launch, since: model.clock.now, requested: false)
            }
        }
        return apps.first
    }

    /// Brings the windows that this desktop misses. Each window and each app
    /// gets a limited number of tries, so this always ends.
    ///
    /// - Parameters:
    ///   - apps: Only the windows of these apps come. Nil for all.
    ///   - checkChoices: Apply stops if a chosen window went away while it
    ///     waited for an app or brought a window to its desktop.
    /// - Returns: The apps that stay without a window here. Nil when this desktop
    ///   did not show, so that nothing is known about them. It returns early when
    ///   another window came that can fill a pane, and Apply then chooses again.
    func fill(_ target: SavedLayoutDesktop, only apps: Set<String>? = nil,
              checkChoices: @MainActor () async throws -> Void = {}) async throws -> Set<String>? {
        var left = Set<String>()
        var requests: [String: Int] = [:], had: [String: Int] = [:]
        var changes: [String: Int] = [:]
        var waiting = acceptedStarts
        let desktopStep = tour.setupStep
        defer { acceptedStarts = waiting.filter { $0.value.requested } }
        defer { tour.handles(nil); tour.refresh() }
        while true {
            guard try await tour.arrive(at: target) else { return nil }
            if !reserved.isEmpty { try await checkChoices() }
            guard let supply = try await look() else { return nil }
            // The first look back on the target checks what the last app supplied.
            // Its name and highlight must go away together before choosing another window.
            tour.handles(nil)
            if let desktopStep, tour.setupStep != desktopStep { tour.say(desktopStep) }
            else { tour.refresh() }
            if hasNewChoice(on: target, in: supply) { return left }
            let pending = supply.missing(on: target, except: spent(supply)).filter { !left.contains($0) && apps?.contains($0) != false }
            guard let app = next(pending, from: supply, waiting: &waiting) else {
                // Another window took the place of one that did not come. Say so.
                let spent = spent(supply)
                for window in supply.windows where window.home == target && window.desktop != target && spent.contains(window.id) {
                    guard supply.needs[target]?[window.app] != nil, left.insert(window.app).inserted else { continue }
                    leave(application(window.app)?.name ?? spelling[window.app] ?? window.app,
                          keptWindows.contains(window.id) ? .focusMode : window.isMinimized ? .inDock : .noCarry, of: window.app)
                }
                return left
            }
            let choice = application(app), name = choice?.name ?? spelling[app] ?? app
            // An unfilled pane still visits this path to explain why it stayed empty.
            guard bringingApps?.contains(app) != false else { leave(name, .notAsked, of: app); left.insert(app); continue }
            guard model.configuration.applicationRules.rule(for: spelling[app] ?? app).allowsBentoParticipation else {
                leave(name, .off, of: app); left.insert(app); continue
            }
            if let choice, launcher.isHidden(choice), !shown.contains(app) {
                // Showing an app reveals all its windows, even ones we cannot see.
                guard keptFocusModes.isEmpty else { leave(name, .focusMode, of: app); left.insert(app); continue }
                shown.insert(app)
                tour.handles(app)
                tour.refresh()
                tour.opens()
                if await actions.show(choice) { hasBrought = true }
                try await tour.settle()
                continue
            }
            if let window = candidate(app, for: target, in: supply) {
                changes[app] = nil
                tried[window.id, default: 0] += 1
                if tried[window.id] == tries(of: app) { stubborn[app, default: 0] += 1 }
                if try await bring(window, to: target, named: name) {
                    (stubborn[app], hasBrought) = (nil, true)
                    if window.desktop != target { reduced.insert(window.desktop) }
                }
                continue
            }
            // The app can supply a window between choosing it and opening it.
            // Count that window before spending a request, wherever it arrived.
            guard let before = try await tour.observe() else { leave(name, .noWindow, of: app); left.insert(app); continue }
            let fresh = record(before)
            if hasNewChoice(on: target, in: fresh) { return left }
            guard let missing = shortageToOpen(app, on: target, in: fresh) else {
                // A startup panel can alternate between usable and unavailable.
                // Allow a prompt recount and one settled retry. Never open a
                // duplicate or let alternating reads block the other apps.
                changes[app, default: 0] += 1
                switch changes[app] {
                case 1: break
                case 2: try await actions.pause()
                default: leave(name, .changingWindows, of: app); left.insert(app)
                }
                continue
            }
            changes[app] = nil
            // A separate window on a reachable desktop can come. Never
            // open a replacement for one left behind in Focus mode.
            guard !keptApps.contains(app) else { leave(name, .focusMode, of: app); left.insert(app); continue }
            // There is a window. A second one would only add to the mess.
            if let window = fresh.source(of: app, for: target) {
                leave(name, isCovered(window.desktop) ? .covered : window.isMinimized ? .inDock : sighted.contains(window.id) ? .unknownDesktop
                    : actions.carries() || window.desktop.displayID != target.displayID ? .noCarry : .stepsOff, of: app)
                left.insert(app); continue
            }
            // A window that did not answer can still be the one. Look at its desktop before opening another.
            let silent = silentPlaces(of: app)
            if let place = silent.first(where: { !looked.contains($0) && !isCovered($0) }) {
                looked.insert(place)
                tour.handles(app)
                tour.refresh()
                if try await tour.arrive(at: place) {
                    // An app can keep a window that the user closed. Two looks at its desktop show that.
                    for _ in 0..<2 { _ = try await look(); try await actions.pause() }
                }
                continue
            }
            guard !self.silent.contains(where: { $0.app == app }) else { leave(name, .noAnswer, of: app); left.insert(app); continue }
            // The user watches or works there. An empty window would not replace it.
            guard !fullScreen.contains(app) else { leave(name, .fullScreen, of: app); left.insert(app); continue }
            guard let choice else { leave(name, .notInstalled, of: app); left.insert(app); continue }
            // An app can open its window on another desktop. When that one needs it too, ask again.
            // Without a window to see, never ask for more than are missing.
            let count = fresh.windows.count { $0.app == app }
            let nextRequest = requests[app, default: 0] + (count > had[app, default: count] ? 0 : 1)
            had[app] = count
            guard nextRequest <= missing else { refuse(choice); left.insert(app); continue }
            guard try await open(choice, for: target, in: before, pending: &waiting[app],
                                 hasPeers: pending.count > 1, checkChoices: checkChoices) else {
                left.insert(app)
                continue
            }
            // Resuming a start is part of this same request.
            if waiting[app] == nil { requests[app] = nextRequest }
            hasBrought = true
            if hasToChooseAgain { return left }
        }
    }

    /// The second try uses the other kind of shortcut.
    private func tries(of app: String) -> Int { stubborn[app] == nil ? 3 : 2 }

    /// A window already here or ready to come takes precedence over a request.
    private func shortageToOpen(_ app: String, on target: SavedLayoutDesktop, in supply: WorkspaceWindowSupply) -> Int? {
        guard let missing = supply.shortage(on: target, except: spent(supply))[app],
              candidate(app, for: target, in: supply) == nil else { return nil }
        return missing
    }

    /// Windows that had all their tries or belong to a desktop we must leave alone.
    private func spent(_ supply: WorkspaceWindowSupply) -> Set<WindowID> {
        keptWindows.union(supply.windows.filter { tried[$0.id, default: 0] >= tries(of: $0.app) || isCovered($0.desktop) }.map(\.id))
    }

    /// Whether macOS can take a window of this app along to another desktop of its display.
    /// After six refusals without a success, each app still gets one try with each kind of shortcut.
    private func canCarry(_ app: String) -> Bool { actions.carries() && (hasCarried || refusals < 6 || failedKinds[app, default: []].count < 2) }

    /// The next window to bring. Nil when each one had its tries, or can't come at all.
    private func candidate(_ app: String, for target: SavedLayoutDesktop, in supply: WorkspaceWindowSupply) -> WorkspaceWindowSupply.Window? {
        guard stubborn[app, default: 0] < 3 else { return nil }
        let out = supply.windows.filter { !isReachable($0, from: target) }.map(\.id)
        return supply.source(of: app, for: target, except: spent(supply).union(out))
    }

    /// Whether a window that this desktop misses can still come.
    /// - Parameter apps: Only these apps count. Nil for all.
    func canBring(_ apps: Set<String>? = nil, to desktop: SavedLayoutDesktop, from supply: WorkspaceWindowSupply) -> Bool {
        supply.missing(on: desktop, except: spent(supply)).contains { app in
            apps?.contains(app) != false && model.configuration.applicationRules.rule(for: spelling[app] ?? app).allowsBentoParticipation
                && candidate(app, for: desktop, in: supply) != nil
        }
    }

    /// The app can have opened a window by itself since the last look at the desktop.
    private func isMissed(_ window: WorkspaceWindowSupply.Window, on desktop: SavedLayoutDesktop, in state: WorkspaceObservation) -> Bool {
        let supply = supply(in: state, countingLate: true)
        let exhausted = spent(supply).subtracting([window.id])
        // The source can lose its other window while BetterTile waits for quiet input.
        if supply.missing(on: desktop, except: exhausted).contains(window.app) {
            let out = supply.windows.filter { !isReachable($0, from: desktop) }.map(\.id)
            if supply.canSpare(window.id, for: desktop, except: exhausted.union(out)) { return true }
        }
        // The window did nothing wrong. But one that only looks open from here must not send BetterTile back and forth.
        if spared[window.id, default: 0] < 2 { spared[window.id, default: 0] += 1; tried[window.id]? -= 1 }
        return false
    }

    private func unreadableDesktops(whileWaitingFor app: String) -> WorkspaceTour.Problem {
        .init("BetterTile couldn’t read your desktops while it waited for \(app), so it stopped.")
    }

    /// An unanswered observation already retries for about two seconds. Never treat it as an empty app.
    private func observe(whileWaitingFor app: String, lastRead: inout BetterTileClock.Instant) async throws -> WorkspaceObservation? {
        let state = try await tour.observe()
        if state != nil { lastRead = model.clock.now }
        else if model.clock.now - lastRead >= .milliseconds(8_400) { throw unreadableDesktops(whileWaitingFor: app) }
        return state
    }

    /// - Returns: Whether the window is there now.
    private func bring(_ window: WorkspaceWindowSupply.Window, to desktop: SavedLayoutDesktop, named app: String) async throws -> Bool {
        tour.say("Bringing \(app) to \(tour.name(desktop))…", about: window.app)
        // Only a visit shows whether the window is really there.
        guard try await tour.arrive(at: window.desktop) else { return false }
        // An ID can go over to another window of the app. That one was not chosen.
        var binding: UInt64?
        func check(_ state: WorkspaceObservation) -> WindowSnapshot? {
            guard let found = state.windows.first(where: { $0.id == window.id }),
                  found.bundleIdentifier?.lowercased() == window.app, found.displayID == window.desktop.displayID,
                  state.desktop?.windowMembership[window.id] == [window.desktop.spaceID],
                  model.isWorkspaceLayoutWindow(found.whenOpen), !found.isHidden, !state.isFullScreen(found),
                  binding.map({ model.workspaceBindingsAreCurrent([window.id], asOf: $0) }) != false,
                  isMissed(window, on: desktop, in: state) else { return nil }
            if binding == nil { binding = state.bindingRevision }
            return found
        }
        func find() async throws -> WindowSnapshot? { try await tour.observe().flatMap(check) }
        guard var found = try await find() else { return false }
        // The windows that Focus mode minimized there come back before one leaves. A new one never belonged there.
        if model.arrivingWindow?.isOnItsWay(found) != true, model.keptFocusModes.remove(window.desktop) != nil {
            endedFocusModes[window.desktop] = model.focusMode(on: window.desktop.displayID)
            model.endFocusMode(on: window.desktop.displayID)
            try await tour.settle()
            guard let now = try await find() else { return false }
            found = now
        }
        if found.isMinimized {
            if window.desktop != desktop { disturbed.insert(window.desktop) }
            guard await actions.unminimize(found, window.desktop) else { return false }
            var isOpen = false, lastRead = model.clock.now
            for _ in 0..<8 where !isOpen {
                try await actions.pause()
                let state = try await observe(whileWaitingFor: app, lastRead: &lastRead)
                isOpen = state?.windows.first(where: { $0.id == window.id })?.isMinimized == false
            }
            try await tour.settle()
            guard isOpen else { return false }
            guard window.desktop != desktop else { return true }
            guard let state = try await tour.observe(), isMissed(window, on: desktop, in: state) else { return false }
        }
        guard window.desktop.displayID == desktop.displayID else {
            // A window follows its frame to the desktop that the other display shows. The user can have switched there.
            guard let screen = tour.screens.first(where: { $0.id == desktop.displayID }), try await tour.arrive(at: desktop),
                  let now = try await find(), !now.isMinimized else { return false }
            guard tour.inputIsQuiet, model.isShown(desktop) else { forgive(window); return false }
            let moved = model.moveWorkspaceWindow(now, to: screen)
            if moved { tour.broughtWindow(to: desktop) }
            try await tour.settle()
            return moved
        }
        try await tour.ready()
        // The wait can be long. The window, its app and the need for it can have changed. Only this app matters here.
        guard let now = model.observeWorkspace(app: found.bundleIdentifier).flatMap(check), !now.isMinimized else { return false }
        let usesOther = refusedKind[window.id].map { !$0 } ?? otherShortcutsWork
        let revision = model.workspaceBindingRevision
        tour.takes(window.id, of: app, bundleID: now.bundleIdentifier ?? window.app, from: window.desktop, to: desktop)
        // This also runs while macOS holds the window. Its desktop changes then, but the user can still turn the app off.
        switch await actions.carry(window.id, window.desktop, desktop.spaceID, tour.since, usesOther, { [tour, model] in
            tour.isCurrent && model.workspaceBindingsAreCurrent([window.id], asOf: revision)
                && model.configuration.applicationRules.rule(for: now.bundleIdentifier).allowsBentoParticipation
        }) {
        case let .arrived(arrival):
            // An earlier try can have left the window on a desktop on the way.
            if let first = tour.hasTaken(window.id) { reduced.insert(first) }
            tour.since = arrival.inputSince
            hasCarried = true
            otherShortcutsWork = usesOther
            try await tour.settle()
            return true
        case let end:
            // The clicks and keys of the attempt are not the user's.
            tour.since = ProcessInfo.processInfo.systemUptime
            var wasStopped = false
            if case .interrupted = end { (wasStopped, tour.wasStopped) = (true, true) }
            try await tour.settle()
            if noteLateArrivals().contains(window.id) { return true }
            if wasStopped { forgive(window) } else {
                refusals += 1
                failedKinds[window.app, default: []].insert(usesOther)
                refusedKind[window.id] = usesOther
            }
        }
        try await tour.settle()
        return false
    }

    /// The user can stop a trip in the moment when macOS has already taken the window along. It counts like every other window.
    @discardableResult func noteLateArrivals() -> Set<WindowID> {
        let late = tour.lateArrivals()
        reduced.formUnion(late.values)
        if !late.isEmpty { (hasBrought, hasCarried) = (true, true) }
        return Set(late.keys)
    }

    /// The user was in the way. The window did nothing wrong, so it gets another try when the user is done.
    private func forgive(_ window: WorkspaceWindowSupply.Window) {
        if interruptions < 12 { interruptions += 1; tried[window.id]? -= 1; stubborn[window.app] = nil }
    }

    /// Apply may have left a chosen window out of sight on another
    /// display while it brings a window from there. On a desktop that
    /// still shows, the chosen window must still be usable.
    private func keepsChoices(from earlier: WorkspaceObservation, in now: WorkspaceObservation) -> Bool {
        guard !reserved.isEmpty else { return true }
        guard let desktop = now.desktop, reserved.isDisjoint(with: model.closedWorkspaceWindows) else { return false }
        for id in reserved {
            guard let spaces = desktop.windowMembership[id], spaces.count == 1, spaces == earlier.desktop?.windowMembership[id]
            else { return false }
            if spaces.isDisjoint(with: desktop.currentSpaceByDisplay.values) { continue }
            guard let window = now.windows.first(where: { $0.id == id }), model.isWorkspaceLayoutWindow(window),
                  !now.isFullScreen(window) else { return false }
        }
        return true
    }

    /// An app can answer New Window with a second Open panel. If both stay open,
    /// give them the usual eight intervals to become usable, then move on.
    private struct PanelReply {
        let before: Set<WindowID>
        private var last = Set<WindowID>()
        private var stable = 0

        init?(windows: [WindowSnapshot]) {
            guard !windows.isEmpty, windows.allSatisfy(Self.isPanel) else { return nil }
            before = Set(windows.map(\.id))
        }

        private static func isPanel(_ window: WindowSnapshot) -> Bool {
            window.isFloating && !window.isFullScreen && !window.isMinimized && !window.isHidden
        }

        mutating func settled(_ windows: [WindowSnapshot]) -> Bool {
            let now = Set(windows.map(\.id))
            stable = now == last && now.isStrictSuperset(of: before) && windows.allSatisfy(Self.isPanel) ? stable + 1 : 0
            last = now
            return stable >= 8
        }
    }

    /// Menu discovery and its final check can suspend. Keep their answer on
    /// the same actor as the caller that decides whether a retry is safe.
    @MainActor private final class NewWindowCheck {
        var arrived = false
        var missedRead = false
    }

    /// - Parameter pending: The previous start, if any. Set on return if another app can run first.
    /// - Returns: Whether to count the windows again before choosing the next step.
    private func open(_ app: ApplicationChoice, for target: SavedLayoutDesktop, in before: WorkspaceObservation,
                      pending: inout PendingStart?, hasPeers: Bool,
                      checkChoices: @MainActor () async throws -> Void) async throws -> Bool {
        let waiting = pending
        pending = nil
        let key = app.id.lowercased()
        guard refused[key] == nil else { refuse(app); return false }
        if stalled.contains(key) {
            guard !launcher.isStarting(app) else { leave(app.name, .stillStarting, of: key); return false }
            stalled.remove(key)
        }
        func canRequest(in supply: WorkspaceWindowSupply) -> Bool {
            guard let minimum = requiredOpenWindows[key] else { return true }
            return supply.open(key, on: target).count >= minimum
        }
        // A window seen at confirmation can close during the command.
        // A new process for the same app does not authorize reopening it.
        if allowed?.contains(key) == false || requiredOpenWindows[key] != nil && !canRequest(in: supply(in: before)) {
            leave(app.name, .notAsked, of: key)
            return false
        }
        let existing = before.windows.count {
            $0.bundleIdentifier?.lowercased() == key && model.isWorkspaceLayoutWindow($0.whenOpen)
        }
        let requestKind = launcher.setupOpening(for: app)
        if requiredOpenWindows[key] != nil, requestKind != nil { leave(app.name, .notAsked, of: key); return false }
        if let original = requested[key], requestKind == .start || requestKind?.windowless?.sameLaunch(as: original) == false {
            refuse(app)
            return false
        }
        let opensByItself = requestKind != .start && (waiting?.requested == true || isStarting(app, hasWindow: existing > 0))
        let opening = opensByItself ? nil : requestKind
        let earlierCheck = startup[key]
        startup[key] = .checked
        hasToChooseAgain = false
        // A startup panel still needs the ordinary dialog checks. Usable windows that
        // appeared in the meantime already count toward the saved places.
        let known = Set(before.windows.compactMap { window in
            waiting?.requested == true && window.isFloating && !window.isMinimized
                && window.bundleIdentifier?.lowercased() == key ? nil : window.id
        })
        if let applyDesktop { model.arrivingWindow = .init(app: key, known: known, displayID: applyDesktop.displayID) }
        var process = requestKind?.windowless, wasReopened = false, refusal: Reason?
        var reconsider = false
        if opensByItself && process == nil {
            process = launcher.preferredInstance(in: launcher.runningInstances(of: app))
        }
        let observedLaunch = process
        // Time belongs to the instance we see now. Permission to follow a request
        // with another one belongs only to the instance that accepted the first.
        if let original = requested[key] { process = original }
        @MainActor func canAsk(_ instance: PaneApplicationInstance, in state: WorkspaceObservation) -> Bool {
            guard instance.launchDate != nil || instance.undatedApplication != nil,
                  !state.incompleteActivationProcesses.contains(instance.processIdentifier),
                  !model.silentWorkspaceApplications.contains(where: { $0.isEmpty || $0.lowercased() == key }) else { return false }
            return process.map { instance.sameLaunch(as: $0) } ?? true
        }
        var sentNewWindow = false
        @MainActor func askForWindow(in state: WorkspaceObservation, confirmedEmpty: Bool = false) async throws -> Bool {
            // With no desktop information the app's first window can be anywhere.
            guard !tour.knowsNoPlaces else { refusal = .unknownDesktop; return false }
            let running = launcher.runningInstances(of: app)
            // Two copies of an app can run. The one that took the first request also gets the next.
            let earlier = requested[key].flatMap { original in running.first { $0.sameLaunch(as: original) } }
            guard let instance = earlier ?? launcher.preferredInstance(in: running), canAsk(instance, in: state) else { return false }
            let hasWindow = state.windows.contains {
                $0.processIdentifier == instance.processIdentifier && $0.bundleIdentifier?.lowercased() == key
            }
            // A closed window can still prevent an inactive reopen. Two
            // confirmed observations can justify the initial New Window
            // request, never a competing request during startup.
            guard confirmedEmpty || hasWindow || opening == nil && !opensByItself && model.keepsClosedWorkspaceWindow(instance)
            else { return false }
            if opensByItself { tour.say("Opening \(app.name)…") }
            let check = NewWindowCheck()
            let authorize: @MainActor @Sendable () -> Bool = { [self] in
                check.missedRead = false
                guard tour.isCurrent, !tour.knowsNoPlaces, model.workspaceAvailable, model.workspaceGeneration == state.generation,
                      model.configuration.applicationRules.rule(for: app.id).allowsBentoParticipation,
                      launcher.isAlive(instance, of: app)
                else { return false }
                // Menu discovery and the final menu read both suspend. A
                // chosen window can close or a window can arrive meanwhile.
                guard let now = model.observeWorkspace(app: reserved.isEmpty && expectation == nil ? app.id : nil),
                      let desktop = now.desktop else { check.missedRead = true; return false }
                guard desktop.currentSpace(on: target.displayID) == target.spaceID,
                      keepsChoices(from: state, in: now), canAsk(instance, in: now) else { return false }
                let supply = supply(in: now, countingLate: true)
                guard canRequest(in: supply) else { refusal = .notAsked; return false }
                reconsider = hasNewChoice(on: target, in: supply)
                // A window that cannot come from its place is still a window, as in `fill`.
                if reconsider || shortageToOpen(key, on: target, in: supply) == nil || supply.source(of: key, for: target) != nil
                    || now.windows.contains(where: { $0.bundleIdentifier?.lowercased() == key && now.isFullScreen($0) }) {
                    check.arrived = true
                    return false
                }
                guard let running = instance.undatedApplication else { return true }
                guard running.activationPolicy == .regular, WorkspacePaneApplicationLauncher.ready(running, for: app)
                else { return false }
                return !confirmedEmpty || launcher.setupOpening(for: app)?.windowless?.sameLaunch(as: instance) == true
            }
            var sent = await actions.newWindow(app, instance, authorize)
            // Only a failed observation that vetoed the press can retry.
            // A menu error or an unanswered press may already have opened a window.
            if !sent, !check.arrived, check.missedRead {
                try await actions.wait(WindowEventRetryBackoff.initialDelay)
                try tour.check()
                sent = await actions.newWindow(app, instance, authorize)
            }
            if !sent, !model.configuration.applicationRules.rule(for: app.id).allowsBentoParticipation { refusal = .off }
            sentNewWindow = sent
            if sent { requested[key] = instance }
            return sent || check.arrived
        }
        func reopen(_ instance: PaneApplicationInstance) async throws {
            process = instance
            try await launcher.reopen(app, instance: instance, activating: false)
            opened.insert(key)
            requested[key] = instance
            wasReopened = true
        }
        /// Another pane can still need this app. Then its next turn gets the full wait.
        func chooseAgain() async throws -> Bool {
            hasToChooseAgain = true
            startup[key] = earlierCheck
            if waiting?.requested == true { pending = waiting }
            if wasReopened { unanswered[key] = process }
            try await tour.settle()
            return true
        }
        /// - Returns: False when the app takes no request.
        func request(_ work: () async throws -> Void) async throws -> Bool {
            do { try await work() } catch {
                if error is CancellationError || Task.isCancelled { unconfirmedOpen = app.name; throw CancellationError() }
                if error is ApplicationReopenCompletion.NoReply { refusal = .noLaunchReply }
                return false
            }
            return true
        }
        tour.opens()
        tour.say(opensByItself ? "Waiting for a window from \(app.name)…" : "Opening \(app.name)…", about: key, opening: true)
        tour.show(on: tour.shown ?? tour.screens.first?.id)
        let isTaken: Bool
        var asked = false
        switch opening {
        case .start:
            isTaken = try await request {
                process = try await launcher.launch(app)
                opened.insert(key)
                requested[key] = process
            }
        case let .reopen(instance) where unanswered[key]?.sameLaunch(as: instance) != true:
            isTaken = try await request { try await reopen(instance) }
        case .reopen, .newWindow, nil:
            asked = !opensByItself
            isTaken = if opensByItself { true } else { try await askForWindow(in: before, confirmedEmpty: opening != nil) }
        }
        guard isTaken else { refuse(app, because: refusal); return false }
        let started = model.clock.now
        var lastProgress = started, lastRead = started
        if opensByItself, let waiting, let observedLaunch, waiting.instance.sameLaunch(as: observedLaunch) {
            lastProgress = waiting.since
        }
        var launchWindows = Set<WindowID>()
        // An app can finish launching before its first window exists. Two equal
        // looks end the wait. When more of its windows are missing, a few more
        // looks show whether it brings them back by itself. A start window goes
        // away, and an Open panel waits for the user. Neither is the window that
        // the layout needs.
        let missing = needs.values.reduce(0) { $0 + ($1[key] ?? 0) } - existing
        var equal = 0
        var looks = opening == .start || opensByItself ? 60 : 24
        var last = Set<WindowID>(), others = 0, isFixed = false
        var gone = 0, reads = 0, finishedLooks = 0
        var panelReply: PanelReply?
        var empty: (instance: PaneApplicationInstance, since: BetterTileClock.Instant)?
        defer { tour.noteWait(forUser: false) }
        while looks > 0 {
            if reconsider { return try await chooseAgain() }
            looks -= 1
            // Check immediately, then let the model process the window event
            // before confirming it. Sampling before that pass would send a
            // ready window into the much longer desktop wait in settle().
            if reads > 0 {
                if reads <= 2 && missing <= 1 { try await actions.wait(WindowEventRetryBackoff.initialDelay + .milliseconds(30)) }
                else { try await actions.pause() }
            }
            reads += 1
            // An app that quit again opens nothing. One that updates itself starts again soon.
            let quit = process.map { !launcher.isAlive($0, of: app) } == true && launcher.runningInstances(of: app).isEmpty
            gone = quit ? gone + 1 : 0
            guard gone < 6 else { break }
            guard let state = try await observe(whileWaitingFor: app.name, lastRead: &lastRead) else {
                empty = nil; panelReply = nil; continue
            }
            if opensByItself, !asked, expectation != nil, hasNewChoice(on: target, in: supply(in: state, countingLate: true), isWaiting: true) {
                return try await chooseAgain()
            }
            let windows = state.windows.filter { $0.bundleIdentifier?.lowercased() == key }
            // A launch can return before the app has a window, or with just a panel.
            // Give its peers a turn. On two displays Apply must still follow one arrival at a time.
            if reads == 1, hasPeers, opening == .start, let process, (applyDesktop == nil || tour.screens.count == 1),
               windows.allSatisfy({ $0.isFloating && !$0.isMinimized && !state.isFullScreen($0) }),
               launcher.isStarting(app) || launcher.isNew(app) {
                pending = PendingStart(instance: process, since: started, requested: true)
                return true
            }
            let added = windows.filter { !known.contains($0.id) }
            let fitting = Set(added.filter { model.isWorkspaceLayoutWindow($0.whenOpen) && $0.constraints.isResizable }.map(\.id))
            // A start panel can become the main window with the same ID
            // even if the app also opens a new floating panel.
            if fitting.isEmpty, windows.contains(where: { known.contains($0.id) }),
               shortageToOpen(key, on: target, in: record(state)) == nil {
                tour.noteWait(forUser: false)
                try await tour.settle()
                return true
            }
            // Only a start window or a panel came. It can ask the user for something, so they have to see it.
            tour.noteWait(forUser: fitting.isEmpty && added.contains { !$0.isMinimized && !$0.isHidden && !state.isFullScreen($0) })
            equal = fitting == last ? equal + 1 : 0
            // macOS can name the desktop of a new window a moment later.
            let hasPlace = fitting.allSatisfy { state.desktop?.windowMembership[$0]?.isEmpty == false }
            // A login launch can bring back several windows just like a
            // launch by Restore. Even a delayed New Window asks for only one.
            let expectsMore = !sentNewWindow && fitting.count < missing
            // Restore can finish this desktop while the app supplies the
            // others. The next desktop still waits before asking for a window.
            if expectsMore, needs.count > 1, !fitting.isEmpty, equal >= 1, hasPlace,
               supply(in: state).shortage(on: target)[key] == nil {
                startup[key] = .expectingMore
                try await tour.settle()
                return true
            }
            if !fitting.isEmpty, equal >= (expectsMore ? 8 : 1) + (hasPlace ? 0 : 8) {
                try await tour.settle()
                return true
            }
            last = fitting
            // Even an existing window can enter full screen while BetterTile checks the app's menu.
            if windows.contains(where: state.isFullScreen) { try await tour.settle(); return true }
            isFixed = added.contains { model.isWorkspaceLayoutWindow($0.whenOpen) }
            others = added.isEmpty || !fitting.isEmpty ? 0 : others + 1
            if asked {
                if panelReply?.settled(windows) == true, !launcher.isStarting(app) { break }
                continue
            }
            let isStarting = launcher.isStarting(app)
            // While macOS reports an unfinished start, allow the ordinary 24 intervals
            // without progress. A panel appearing or closing gives the app more time.
            let visible = isStarting ? Set(windows.map(\.id)) : []
            if !isStarting || visible != launchWindows {
                lastProgress = model.clock.now
                launchWindows = visible
            } else if model.clock.now - lastProgress >= .milliseconds(8_400) {
                refusal = .stillStarting
                break
            }
            finishedLooks = isStarting ? 0 : finishedLooks + 1
            let responseDue = others >= 24 || looks == 0 || finishedLooks >= 24 && fitting.isEmpty
            if responseDue && isFixed { break }
            guard !quit, !isStarting, !isFixed else { empty = nil; continue }
            // A splash screen or an unanswered read restarts the empty interval.
            // The response deadline alone never authorizes a reopen.
            let windowless: PaneApplicationInstance?
            if windows.isEmpty, let instance = launcher.setupOpening(for: app)?.windowless, canAsk(instance, in: state) {
                if process == nil { process = instance }
                if empty?.instance != instance { empty = (instance, model.clock.now) }
                guard let empty, model.clock.now - empty.since >= .milliseconds(1_750), !launcher.isNew(app) else { continue }
                // Without a date, count from the start of our observations.
                if instance.launchDate == nil, model.clock.now - started < .seconds(WorkspacePaneApplicationLauncher.firstWindowGrace) { continue }
                // Give an accepted reopen its full response time before trying New Window.
                if wasReopened && looks > 0 { continue }
                windowless = instance
            } else {
                empty = nil
                // Allow eight intervals after the first window, or the ordinary wait for a dialog.
                let onlyFirst = opensByItself && existing > 0 && added.isEmpty && finishedLooks >= 9
                guard onlyFirst || responseDue else { continue }
                windowless = nil
            }
            // Recheck only at the point of a delayed request. Counting
            // chosen windows can itself wait for a desktop to settle.
            var latest = state
            if !reserved.isEmpty {
                try await checkChoices()
                guard let fresh = try await tour.observe() else { empty = nil; continue }
                latest = fresh
            }
            guard model.configuration.applicationRules.rule(for: app.id).allowsBentoParticipation else { refusal = .off; break }
            let current = record(latest)
            guard canRequest(in: current), windowless == nil || requiredOpenWindows[key] == nil else { refusal = .notAsked; break }
            if hasNewChoice(on: target, in: current) { return try await chooseAgain() }
            guard shortageToOpen(key, on: target, in: current) != nil else {
                try await tour.settle()
                return true
            }
            if let windowless, !reserved.isEmpty {
                guard canAsk(windowless, in: latest), launcher.setupOpening(for: app)?.windowless?.sameLaunch(as: windowless) == true
                else { empty = nil; continue }
            }
            if let instance = windowless, instance.launchDate != nil, !wasReopened {
                if opensByItself { tour.say("Opening \(app.name)…") }
                guard try await request({ try await reopen(instance) }) else { break }
            } else {
                panelReply = PanelReply(windows: latest.windows.filter { $0.bundleIdentifier?.lowercased() == key })
                guard try await askForWindow(in: latest, confirmedEmpty: windowless != nil) else { break }
            }
            (asked, looks, others, reads, finishedLooks) = (true, 24, 0, 0, 0)
        }
        // An app can have only a window with a fixed size.
        if isFixed { try await tour.settle(); return true }
        guard try await look() != nil else { throw unreadableDesktops(whileWaitingFor: app.name) }
        // Changing panels can use up the longer wait too.
        if refusal == nil, !asked, !wasReopened, launcher.isStarting(app) { refusal = .stillStarting }
        if refusal == .stillStarting {
            // Its own windows can still come one at a time after the start.
            startup[key] = .expectingMore
            stalled.insert(key)
            leave(app.name, .stillStarting, of: key)
        } else { refuse(app, because: refusal) }
        return false
    }

    private func refuse(_ app: ApplicationChoice, because reason: Reason? = nil) {
        let key = app.id.lowercased()
        let reason = refused[key] ?? reason ?? (withoutFit.contains(key) ? .noFittingWindow : .noWindow)
        refused[key] = reason
        leave(app.name, reason, of: key)
    }

    /// Whether an app that a desktop left out while it started can have its turn there now.
    func canStartOver(_ app: String) -> Bool {
        guard refused[app] == nil, let choice = application(app), !launcher.isStarting(choice),
              model.configuration.applicationRules.rule(for: spelling[app] ?? app).allowsBentoParticipation else { return false }
        return requested[app].map { isRunning($0, of: choice) } ?? !launcher.runningInstances(of: choice).isEmpty
    }

    /// Whether the process of this launch still runs. Another copy of the app can be in front.
    private func isRunning(_ launch: PaneApplicationInstance, of app: ApplicationChoice) -> Bool {
        launcher.runningInstances(of: app).contains { $0.sameLaunch(as: launch) }
    }

    /// The reason to give at the end. After a slow start an app can have had its turn on another desktop.
    func lastReason(_ skipped: Skipped) -> Reason {
        guard skipped.reason == .stillStarting, let app = skipped.app else { return skipped.reason }
        guard model.configuration.applicationRules.rule(for: spelling[app] ?? app).allowsBentoParticipation else { return .off }
        return refused[app] ?? .stillStarting
    }

    // MARK: Evidence

    /// Apps with an open window that no layout takes: a dialog, or one with a fixed size, such as Calculator.
    private var withoutFit = Set<String>()

    /// Where each window without a desktop was seen first. macOS lists such a window only while it is
    /// on the screen, so it is on the desktop that shows.
    private var sightings: [WindowID: SavedLayoutDesktop] = [:]
    /// The windows that have only a sighting now. No shortcut can take them along.
    private var sighted = Set<WindowID>()

    /// Apps with a window in full screen.
    private(set) var fullScreen = Set<String>()
    /// The windows of hidden apps that BetterTile knows.
    private var hiddenWindows: [String: Int] = [:]
    private var silent: [(app: String?, desktop: SavedLayoutDesktop)] = []
    private func silentPlaces(of app: String) -> [SavedLayoutDesktop] {
        silent.filter { $0.app == nil || $0.app == app }.map(\.desktop)
    }

    func look() async throws -> WorkspaceWindowSupply? {
        guard let state = try await tour.observe() else { return nil }
        return record(state)
    }

    private func record(_ state: WorkspaceObservation) -> WorkspaceWindowSupply {
        if !opened.isEmpty {
            for window in state.windows {
                guard let key = window.bundleIdentifier?.lowercased(), opened.contains(key), !answered.contains(key),
                      let instance = requested[key], instance.processIdentifier == window.processIdentifier,
                      model.isWorkspaceLayoutWindow(window.whenOpen) else { continue }
                answered.insert(key)
            }
        }
        silent = model.silentWorkspaceWindows(in: state)
        fullScreen = Set(state.windows.filter { state.isFullScreen($0) }.compactMap { $0.bundleIdentifier?.lowercased() })
        hiddenWindows = Dictionary(grouping: state.windows.filter { $0.isHidden && model.isWorkspaceLayoutWindow($0.whenOpen) }) {
            $0.bundleIdentifier?.lowercased() ?? ""
        }.mapValues(\.count)
        let unplaced = unplaced(in: state)
        sighted = Set(unplaced.map(\.id))
        for window in unplaced where sightings[window.id] == nil { sightings[window.id] = tour.here(on: window.displayID) }
        if !keptFocusModes.isEmpty, let desktop = state.desktop {
            let spaces = Set(keptFocusModes.map(\.spaceID))
            for (id, places) in desktop.windowMembership where !places.isDisjoint(with: spaces) { keptWindows.insert(id) }
            for (id, place) in sightings where keptFocusModes.contains(place) { keptWindows.insert(id) }
            for window in state.windows where keptWindows.contains(window.id) {
                if let app = window.bundleIdentifier { keptApps.insert(app.lowercased()) }
            }
        }
        withoutFit = Set(state.windows.filter { !$0.isMinimized && !model.isWorkspaceLayoutWindow($0) }.compactMap { $0.bundleIdentifier?.lowercased() })
        return supply(in: state)
    }

    /// The windows on the screen whose desktop macOS does not tell.
    private func unplaced(in state: WorkspaceObservation) -> [WindowSnapshot] {
        state.windows.filter { !$0.isMinimized && !$0.isHidden && state.desktop?.windowMembership[$0.id]?.isEmpty != false }
    }

    /// - Parameter late: Whether to count a window without a desktop that came after the last look. It is on the desktop
    ///   that shows. The last look stays as it was, because a read for one app says nothing about the others.
    private func supply(in state: WorkspaceObservation, countingLate late: Bool = false) -> WorkspaceWindowSupply {
        var sightings = sightings
        if late { for window in unplaced(in: state) where sightings[window.id] == nil { sightings[window.id] = tour.here(on: window.displayID) } }
        var windows = state.restorableWindows(of: Set(spelling.keys), homes: tour.homes, sightings: sightings, usable: model.isWorkspaceLayoutWindow)
        if !reserved.isEmpty { windows.removeAll { reserved.contains($0.id) } }
        return .init(windows: windows, needs: needs)
    }
}
