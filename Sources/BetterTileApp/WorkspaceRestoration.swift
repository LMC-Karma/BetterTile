// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// One user-initiated Restore on one display. No titles, process identities
/// or live desktop numbers survive this operation. Only the existing Saved
/// Layout transaction is allowed to position windows or change the mode.
@MainActor final class WorkspaceRestoration {
    typealias Plan = WorkspaceRestorePlan
    typealias Target = Plan.Target
    typealias Inventory = WorkspaceRestoreInventory

    /// Candidate IDs from one frozen review. A match needs only distinct
    /// windows from the offered lists. Never refresh a window while matching.
    struct MatchReview {
        let candidates: [String: [WindowID]]

        func options(for role: String, selections: [String: WindowID]) -> Set<WindowID> {
            var other = selections
            other[role] = nil
            return Set(candidates[role] ?? []).subtracting(other.values)
        }

        func canSubmit(_ selections: [String: WindowID]) -> Bool {
            selections.count == candidates.count && Set(selections.values).count == selections.count
                && selections.allSatisfy { candidates[$0.key]?.contains($0.value) == true }
        }
    }

    /// The live implementation delegates all navigation and mutations to
    /// BetterTileModel. Tests can exercise the same review without global input.
    @MainActor struct Actions {
        var present: (WorkspacePrompt) -> NSApplication.ModalResponse
        var match: (SavedLayoutDocument, MatchReview, [WindowSwitcherRow], String) -> [String: WindowID]?
        var inputIsQuiet: (TimeInterval) -> Bool
        var visit: @MainActor (SavedLayoutDesktop, NativeSpaceID, TimeInterval, () -> Bool)
            async -> BetterTileModel.WorkspaceArrival?
        var launchDisplay: (() -> DisplayID?)? = nil
        var pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(350)) }

        init(runtime: WorkspaceRuntime) {
            present = runtime.present
            match = { runtime.reviewMatches($0, review: $1, rows: $2, workspace: $3) }
            inputIsQuiet = WindowCoordinator.noWorkspaceInput(since:)
            visit = { await runtime.model.navigateWorkspace(from: $0, to: $1, started: $2, authorized: $3) }
        }
    }

    struct SetupRequest {
        let since: TimeInterval
        let approved: Set<WorkspaceID>
        var savedWindowCounts: [String: Int] = [:]
        /// A launch-time restore never inherits the save's local launch
        /// consent. Opening or reopening a missing app needs Open & Review.
        var requiresAppApproval = false
    }

    private let setupRequest: SetupRequest?
    private let setupRevision: Int
    var inputSince: TimeInterval { since }
    var openedCount: Int { requested.count }
    private(set) var unconfirmedOpen: String?
    private let actions: Actions
    private let runtime: WorkspaceRuntime
    private var model: BetterTileModel { runtime.model }
    private let display: DisplayID
    private let targets: [Target]
    private let original: DesktopNavigation
    private let screens: [DisplaySnapshot]
    private let names: [WorkspaceID: String]
    private let launcher: any PaneApplicationLaunching
    private var current: NativeSpaceID
    private var generation: Int
    private var since = ProcessInfo.processInfo.systemUptime
    private var requested: [String: (ApplicationChoice, PaneApplicationInstance)] = [:]
    private(set) var restored: [WorkspaceID] = []
    /// The desktop that stays visible when the starting desktop is empty.
    private(set) var remaining: SavedLayoutDesktop?
    private var completedTabs: [NativeSpaceID: Set<WindowID>] = [:]
    private var cancelledMatch = false

    enum Outcome: Equatable {
        case restored, cancelled, stopped(String), skippedDisplay(String)
    }

    /// Use only for a local conflict found before prompts, visits or writes.
    /// A cancelled or unverified operation must stop the entire setup.
    private func unavailable(_ detail: String) -> Outcome {
        setupRequest != nil && active ? .skippedDisplay(detail) : .stopped(detail)
    }

    init?(runtime: WorkspaceRuntime, targets: [Target],
          launcher: any PaneApplicationLaunching = WorkspacePaneApplicationLauncher(), actions: Actions? = nil,
          setupRequest: SetupRequest? = nil) {
        guard let display = targets.first?.desktop.displayID,
              let source = runtime.model.observeWorkspace(includeRemote: false), let desktop = source.desktop,
              let navigation = DesktopNavigation(desktop, display: display),
              Set(targets.map(\.id)).count == targets.count,
              Set(targets.map(\.desktop)).count == targets.count,
              targets.allSatisfy({ $0.desktop.displayID == display && navigation.order.contains($0.desktop.spaceID)
                  && runtime.restoreTarget($0.id) == $0 }) else { return nil }
        self.setupRequest = setupRequest
        self.setupRevision = runtime.setup.revision
        if let setupRequest { since = setupRequest.since }
        self.actions = actions ?? Actions(runtime: runtime)
        self.runtime = runtime
        self.launcher = launcher
        self.display = display
        self.targets = targets
        self.screens = runtime.model.workspaceDisplays()
        self.original = navigation
        self.current = navigation.current
        self.generation = source.generation
        self.names = Dictionary(uniqueKeysWithValues: runtime.bindings.catalog.entries.map { ($0.id, $0.name) })
    }

    private var active: Bool {
        model.isWorkspaceCurrent(generation) && WorkspaceSetupMap.sameDisplays(screens, model.workspaceDisplays()) && authorized
    }

    /// The layout transaction makes the picker unavailable while busy.
    /// Check its session and generation inside the applier, and keep the
    /// caller’s input and window approvals live throughout the operation.
    private var authorized: Bool {
        actions.inputIsQuiet(since) && approvalIsCurrent
    }

    private var savedSetupIsCurrent: Bool {
        setupRequest == nil || runtime.setupFileIsCurrent
    }

    // The existing approval and setup must remain valid throughout the
    // visible switch.
    private var approvalIsCurrent: Bool {
        !Task.isCancelled
            && (setupRequest == nil || runtime.setup.revision == setupRevision)
            && targets.allSatisfy { runtime.restoreTarget($0.id) == $0
                && runtime.bindings.entry(for: $0.desktop)?.name == names[$0.id] }
            && requested.values.allSatisfy { launcher.isAlive($0.1, of: $0.0) }
    }

    private func read(checkObstacles: Bool = true) -> Inventory? {
        guard active, let source = model.observeWorkspace(includeRemote: true), let desktop = source.desktop,
              let navigation = DesktopNavigation(desktop, display: display),
              source.generation == generation, original.arrived(at: current, in: navigation),
              navigation.missionControlOrder == original.missionControlOrder, active else { return nil }
        guard let state = Inventory(source, on: display, sessions: model.desktopBarSessions(on: display),
                                    restoring: Set(targets.map(\.desktop.spaceID)),
                                    completedTabs: completedTabs, eligible: model.isWorkspaceLayoutWindow),
              !checkObstacles || (model.workspaceReadIsComplete && blockedTarget(in: state) == nil) else { return nil }
        return state
    }

    private func blockedTarget(in state: Inventory) -> String? {
        for target in targets {
            if let issue = state.obstacles[target.desktop.spaceID] {
                return issue.message(on: label(target.desktop))
            }
        }
        return nil
    }

    private func visit(_ next: NativeSpaceID, checking bindingsAreCurrent: () -> Bool = { true }) async -> Bool {
        // Navigation owns the changing Space generation and input receipt.
        // Keep the original approval live through the visit.
        func approved() -> Bool {
            approvalIsCurrent && bindingsAreCurrent()
                && WorkspaceSetupMap.sameDisplays(screens, model.workspaceDisplays()) && savedSetupIsCurrent
        }
        guard active, approved() else { return false }
        if current == next { return true }
        let origin = SavedLayoutDesktop(displayID: display, spaceID: current)
        guard let arrival = await actions.visit(origin, next, since, approved), approved(),
              arrival.desktop.displayID == display, arrival.desktop.spaceID == next,
              let proof = DesktopNavigation(arrival.observation, display: display),
              original.arrived(at: next, in: proof), proof.missionControlOrder == original.missionControlOrder
        else { return false }
        generation = arrival.generation
        current = next
        since = arrival.inputSince
        return active
    }

    private func visitFailure(_ desktop: SavedLayoutDesktop) -> Outcome {
        .stopped("Couldn’t verify arrival on \(label(desktop)). \(WorkspaceRuntime.desktopVisitAdvice)")
    }

    private func label(_ desktop: SavedLayoutDesktop) -> String {
        let index = original.order.firstIndex(of: desktop.spaceID).map { "Desktop \($0 + 1)" } ?? "Desktop"
        guard let name = runtime.bindings.entry(for: desktop)?.customName, name != index else { return index }
        return "\(name) · \(index)"
    }

    private func reviewContext(_ text: String) -> String {
        guard screens.count > 1, let index = screens.firstIndex(where: { $0.id == display }) else { return text }
        return "Display \(index + 1) · \(text)"
    }

    private func confirm(_ title: String, detail: String, action: String, rows: [String]) -> Bool {
        let prompt = WorkspacePrompt(title, detail: reviewContext(detail), icon: "rectangle.stack", action: action)
        prompt.accessory = AnyView(ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows.indices, id: \.self) { index in
                    let parts = rows[index].split(separator: "\n", maxSplits: 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: String(parts.first ?? "")).lineLimit(1).truncationMode(.middle)
                        if parts.count == 2 {
                            Text(verbatim: String(parts[1])).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(rows[index])
                }
            }
        }.frame(height: min(235, CGFloat(rows.count) * 44)))
        let answer = actions.present(prompt)
        since = ProcessInfo.processInfo.systemUptime
        return answer == .alertFirstButtonReturn
    }

    private func excludedApp(_ bundle: String, applier: SavedLayoutApplier) -> String? {
        let rules = model.configuration.applicationRules
        guard !rules.rule(for: bundle).allowsBentoParticipation else { return nil }
        let name = applier.application(bundle)?.name ?? bundle
        return "\(name) is excluded in Application Rules. Change its rule or save a setup without it."
    }

    private func opening(for app: ApplicationChoice, in state: Inventory) -> SetupAppOpening? {
        guard !state.source.windows.contains(where: {
            $0.bundleIdentifier?.caseInsensitiveCompare(app.id) == .orderedSame
        }), let opening = launcher.setupOpening(for: app) else { return nil }
        if case let .reopen(instance) = opening {
            guard setupRequest != nil, instance.launchDate != nil, instance.processIdentifier > 0,
                  launcher.isAlive(instance, of: app), model.workspaceReadIsComplete,
                  state.source.unresolvedPickerSpaces.isEmpty,
                  !state.source.windows.contains(where: { $0.processIdentifier == instance.processIdentifier })
            else { return nil }
        }
        return opening
    }

    /// A local save approves the recorded apps for an explicit Restore Setup.
    /// Ask before opening anything from an earlier or externally changed
    /// setup, or at launch. Never launch an app twice.
    private func openMissing(_ initial: Plan, in first: Inventory, applier: SavedLayoutApplier) async -> Outcome? {
        guard !initial.missing.isEmpty else { return nil }
        for bundle in Set(initial.missing.values).sorted() {
            if let issue = excludedApp(bundle, applier: applier) { return unavailable(issue) }
        }
        // A launch or reopen is a single application request. It cannot
        // request particular documents or guarantee several windows.
        let missing = Dictionary(grouping: initial.missing.values) { $0.lowercased() }
        for bundle in missing.keys.sorted() {
            guard let group = missing[bundle], let id = group.first else { continue }
            let hasWindow = first.source.windows.contains { $0.bundleIdentifier?.lowercased() == bundle }
            let count = hasWindow ? group.count : (setupRequest?.savedWindowCounts[bundle] ?? group.count)
            guard count > 1 else { continue }
            let name = applier.application(id)?.name ?? id
            return unavailable("Open \(count) \(name) windows on their saved desktops, then choose Restore Setup again.")
        }
        // A visit can change focus. Preflight a request that needs no visit,
        // then use fresh evidence immediately before each start or reopen.
        func focusIssue(_ app: ApplicationChoice, on target: Target, arrival: Inventory? = nil) -> String? {
            guard setupRequest != nil, screens.count > 1 else { return nil }
            let focused = actions.launchDisplay?()
            if focused == display { return nil }
            // A verified switch to an empty desktop may leave no key window.
            // Never infer arrival from an already-current desktop.
            if focused == nil, let arrival,
               !arrival.desktop.windowMembership.values.contains(where: { $0.contains(target.desktop.spaceID) }) {
                return nil
            }
            return "Focus a window on \(label(target.desktop)) or open \(app.name) there, then choose Restore Setup again."
        }

        var seen = Set<String>()
        var launches: [(Target, ApplicationChoice, SetupAppOpening)] = []
        for target in targets {
            let slots = target.capture.slots.filter {
                initial.missing[.init(workspace: target.id, role: $0.id)] != nil
            }
            for app in applier.appsToOpen(for: slots, running: []) where seen.insert(app.id.lowercased()).inserted {
                guard let request = opening(for: app, in: first) else {
                    return unavailable("Open the missing \(app.name) window on \(label(target.desktop)) and try again.")
                }
                if launches.isEmpty, target.desktop.spaceID == current, let issue = focusIssue(app, on: target) {
                    return unavailable(issue)
                }
                launches.append((target, app, request))
            }
        }
        guard !launches.isEmpty, seen == Set(missing.keys) else {
            return unavailable("Open the missing windows or move them to their remembered desktops, then try again.")
        }
        let needsReview = setupRequest?.requiresAppApproval == true
            || !launches.allSatisfy { setupRequest?.approved.contains($0.0.id) == true }
        if needsReview {
            guard confirm("Open missing apps?", detail: "BetterTile will visit their desktops. Each app chooses its documents.",
                          action: "Open & Review", rows: launches.map { "\($0.1.name) → \(label($0.0.desktop))" })
            else { return .cancelled }
        }
        for (target, app, request) in launches {
            guard !Task.isCancelled else { return .cancelled }
            guard read() != nil, savedSetupIsCurrent else { return .stopped(Self.changed) }
            let visiting = current != target.desktop.spaceID
            guard await visit(target.desktop.spaceID) else { return visitFailure(target.desktop) }
            guard let current = read(), savedSetupIsCurrent,
                  applier.appsToOpen(for: target.capture.slots, running: []).contains(app),
                  active else { return .stopped(Self.changed) }
            if let issue = excludedApp(app.id, applier: applier) { return .stopped(issue) }
            if let issue = focusIssue(app, on: target, arrival: visiting ? current : nil) {
                if !needsReview && !visiting && requested.isEmpty { return unavailable(issue) }
                let number = screens.firstIndex { $0.id == display }.map { "Display \($0 + 1)" } ?? "This display"
                return .stopped("\(number) — \(issue)")
            }
            // A windowless app can acquire a window while the focus read
            // waits on another process. Check the live launch decision last.
            guard opening(for: app, in: current) == request, savedSetupIsCurrent,
                  active else { return .stopped(Self.changed) }
            do {
                let instance: PaneApplicationInstance
                switch request {
                case .start:
                    instance = try await launcher.launch(app)
                case let .reopen(existing):
                    try await launcher.reopen(app, instance: existing, activating: false)
                    instance = existing
                }
                guard instance.processIdentifier > 0, instance.launchDate != nil,
                      launcher.isAlive(instance, of: app) else {
                    return .stopped("Check the reopened app before restoring. BetterTile could not verify its launch.")
                }
                requested[app.id.lowercased()] = (app, instance)
                // An application can finish launching before its first window
                // exists. Leave its desktop only after two matching reads.
                if let failure = await waitForWindow(of: app, process: instance, on: target.desktop) {
                    return failure
                }
            } catch {
                // The app may already have received the request. Only
                // verified launches contribute to the count of opened apps.
                if error is CancellationError || Task.isCancelled {
                    unconfirmedOpen = app.name
                    return .cancelled
                }
                return .stopped("Couldn’t open \(app.name). Check the app before trying again.")
            }
        }
        return nil
    }

    private func waitForWindow(of app: ApplicationChoice, process: PaneApplicationInstance,
                               on desktop: SavedLayoutDesktop) async -> Outcome? {
        var previous: [Plan.Candidate] = []
        for _ in 0..<30 {
            do { try await actions.pause() } catch is CancellationError { return .cancelled }
            catch { break }
            guard !Task.isCancelled else { return .cancelled }
            guard active, current == desktop.spaceID else { break }
            guard let state = read(checkObstacles: false) else { previous = []; continue }
            // Candidates cover only this display. The inventory covers every display.
            let rows = state.source.inventory.rows.filter {
                $0.processIdentifier == process.processIdentifier && $0.bundleIdentifier?.lowercased() == app.id.lowercased()
            }
            if let other = rows.first(where: {
                $0.displayID != display && $0.spaces.count == 1 && $0.hasLayoutEvidence
            }), let actual = screens.firstIndex(where: { $0.id == other.displayID }),
               let expected = screens.firstIndex(where: { $0.id == display }) {
                return .stopped("\(app.name) opened on Display \(actual + 1). "
                    + "Move its window to \(label(desktop)) on Display \(expected + 1) and try again.")
            }
            guard model.workspaceReadIsComplete, blockedTarget(in: state) == nil,
                  model.canRememberWorkspaceChanges else { previous = []; continue }
            let ids = Set(rows.filter {
                $0.spaces == [desktop.spaceID] && $0.location == .visible && !$0.requiresVisit
            }.map(\.id))
            let windows = state.candidates.filter { ids.contains($0.id) && $0.desktop == desktop }.sorted { $0.id < $1.id }
            if !windows.isEmpty && windows == previous { return nil }
            previous = windows
        }
        return .stopped("Couldn’t verify a window for \(app.name) on \(label(desktop)). Check where the app opened.")
    }

    private static let changed = "The desktops or windows changed. Check the arrangement before trying again."

    private func readyInventory() async throws -> Inventory? {
        guard !requested.isEmpty else { return read() }
        var previous: [Plan.Candidate]?
        for _ in 0..<30 {
            try await actions.pause()
            guard active else { return nil }
            guard let inventory = read(), let plan = Plan(targets: targets, windows: inventory.candidates),
                  plan.missing.isEmpty, model.canRememberWorkspaceChanges,
                  requested.allSatisfy({ bundle, opened in
                      inventory.source.inventory.rows.contains { row in
                          row.processIdentifier == opened.1.processIdentifier && row.bundleIdentifier?.lowercased() == bundle
                              && inventory.candidates.contains(where: { $0.id == row.id })
                      }
                  }) else { previous = nil; continue }
            let candidates = inventory.candidates.sorted { $0.id < $1.id }
            if previous == candidates { return inventory }
            previous = candidates
        }
        return nil
    }

    /// Flag an app with more windows than all targets together need, before
    /// asking the user to match its windows.
    private func extraWindow(in inventory: Inventory) -> String? {
        var demand: [String: Int] = [:]
        for slot in targets.flatMap(\.capture.slots) {
            if case let .app(bundle) = slot.prefer.first { demand[bundle.lowercased(), default: 0] += 1 }
        }
        let destinations = Set(targets.map(\.desktop))
        for window in inventory.candidates where destinations.contains(window.desktop) {
            let key = window.bundleID.lowercased()
            demand[key, default: 0] -= 1
            if demand[key, default: 0] < 0 {
                let name = model.savedLayoutApplier?.application(window.bundleID)?.name ?? window.bundleID
                return "There’s an extra \(name) window on \(label(window.desktop)). Move it aside or save the current setup."
            }
        }
        return nil
    }

    private func resolve(_ inventory: Inventory, rows: [WindowSwitcherRow]) -> Plan? {
        var choices: [Plan.Slot: WindowID] = [:]
        for target in targets {
            guard let review = Plan(targets: targets, windows: inventory.candidates, choices: choices),
                  review.missing.isEmpty else { return nil }
            var candidates: [String: [WindowID]] = [:]
            for (slot, ids) in review.choicesNeeded where slot.workspace == target.id { candidates[slot.role] = ids }
            guard !candidates.isEmpty else { continue }
            guard active else { return nil }
            let match = MatchReview(candidates: candidates)
            guard let selected = actions.match(target.capture, match, rows, reviewContext(label(target.desktop))) else {
                cancelledMatch = true
                return nil
            }
            since = ProcessInfo.processInfo.systemUptime
            guard match.canSubmit(selected), active else { return nil }
            for (role, id) in selected {
                choices[.init(workspace: target.id, role: role)] = id
            }
        }
        return Plan(targets: targets, windows: inventory.candidates, choices: choices)
    }

    private func approved() -> Bool {
        let lines = targets.map { target in
            let count = target.capture.slots.count
            return "\(label(target.desktop)) · \(target.capture.mode.title) · \(count) \(count == 1 ? "window" : "windows")"
        }
        return confirm(targets.count == 1 ? "Restore workspace?" : "Restore \(targets.count) workspaces?",
                       detail: "Visit each desktop and restore the remembered positions and modes. A new click or keystroke stops the next step.",
                       action: "Restore", rows: lines)
    }

    func run() async -> Outcome {
        guard let applier = model.savedLayoutApplier, let first = read(checkObstacles: false) else {
            return .stopped(Self.changed)
        }
        // An unread visible app can have no registered ID yet. Its desktop
        // is unknown, so a different display cannot safely launch it either.
        guard model.workspaceReadIsComplete else {
            let names = targets.map { label($0.desktop) }.joined(separator: ", ")
            return .stopped("Couldn’t restore \(names). " + model.workspaceReadAdvice())
        }
        if let issue = blockedTarget(in: first) ?? extraWindow(in: first) { return unavailable(issue) }
        guard let initial = Plan(targets: targets, windows: first.candidates) else { return .stopped(Self.changed) }
        if let result = await openMissing(initial, in: first, applier: applier) { return result }
        let ready: Inventory?
        do { ready = try await readyInventory() }
        catch is CancellationError { return .cancelled }
        catch { ready = nil }
        guard !Task.isCancelled else { return .cancelled }
        guard let review = ready else {
            return .stopped("Wait for the apps and their windows to finish opening, then check the workspaces.")
        }
        let rows = WorkspaceRows(review.source, bindings: runtime.bindings).matchingRows(on: model.workspaceDisplays())
        if let extra = extraWindow(in: review) { return .stopped(extra) }
        guard let plan = resolve(review, rows: rows) else {
            return cancelledMatch || Task.isCancelled ? .cancelled : .stopped(active
                ? "Those windows can’t fill every position. Choose a different window for each position."
                : Self.changed)
        }
        guard plan.isComplete else {
            return .stopped("Check the extra windows on these desktops. BetterTile needs a position for each one.")
        }
        guard active else { return .stopped(Self.changed) }
        // The Save Current Setup action recorded the local launch consent.
        let trusted = setupRequest.map { request in targets.allSatisfy { request.approved.contains($0.id) } } ?? false
        if !trusted {
            guard approved() else { return .cancelled }
        }

        let selected = Set(plan.assignments.values)
        let revision = review.source.bindingRevision
        let bindingsAreCurrent = { @MainActor [self] in
            model.workspaceBindingsAreCurrent(selected, asOf: revision, visits: review.provisional)
        }

        func recheck() -> Inventory? {
            guard let fresh = read(), bindingsAreCurrent(), savedSetupIsCurrent,
                  review.agrees(with: fresh, targets: targets, assignments: plan.assignments, current: current) else { return nil }
            return fresh
        }

        // Apply the original desktop last so Restore finishes where it began.
        let order = targets.filter { $0.desktop.spaceID != original.current }
            + targets.filter { $0.desktop.spaceID == original.current }
        for target in order {
            if setupRequest != nil { runtime.setup.progress = "Restoring \(label(target.desktop))…" }
            guard recheck() != nil else { return .stopped(Self.changed) }
            guard await visit(target.desktop.spaceID, checking: bindingsAreCurrent) else { return visitFailure(target.desktop) }
            // An arrived desktop can still be arranging its windows. Wait
            // only while busy, then verify all choices again.
            for _ in 0..<6 where !model.canRememberWorkspaceChanges {
                guard active else { return Task.isCancelled ? .cancelled : .stopped(Self.changed) }
                do { try await actions.pause() } catch { return .cancelled }
            }
            guard model.canRememberWorkspaceChanges, recheck() != nil else { return .stopped(Self.changed) }
            let ids = plan.assignments.filter { $0.key.workspace == target.id }
            let choices = Dictionary(uniqueKeysWithValues: ids.map { ($0.key.role, $0.value) })
            guard let state = try? applier.snapshot(),
                  let approved = applier.restoreReview(target.capture, on: target.desktop, choices: choices, in: state),
                  bindingsAreCurrent(), active else {
                return .stopped("Check the windows on \(label(target.desktop)). The layout hasn’t been applied.")
            }
            runtime.startRestoring(target)
            let result = await applier.apply(target.capture, displayID: display, choices: choices, requiring: target.desktop,
                reviewed: approved, validating: { [self] in
                    authorized && bindingsAreCurrent() && savedSetupIsCurrent
                })
            guard result.issues.isEmpty, result.unplaced == 0,
                  result.placedSlots == Set(target.capture.slots.map(\.id)) else {
                return .stopped("Check the layout result for \(label(target.desktop)).")
            }
            if target.capture.mode == .tabbed { completedTabs[target.desktop.spaceID] = Set(choices.values) }
            runtime.finishRestoring(target, windows: Set(choices.values))
            restored.append(target.id)
        }
        if current != original.current {
            let origin = SavedLayoutDesktop(displayID: display, spaceID: original.current)
            guard recheck() != nil else { return visitFailure(origin) }
            if !(await visit(original.current, checking: bindingsAreCurrent)) {
                // No app can show an empty desktop. Every layout is in place,
                // so stay here if nothing else changed.
                guard let last = recheck(), !last.source.inventory.rows.contains(where: { $0.canShow(origin) })
                else { return visitFailure(origin) }
                remaining = .init(displayID: display, spaceID: current)
            }
        }
        return .restored
    }
}
