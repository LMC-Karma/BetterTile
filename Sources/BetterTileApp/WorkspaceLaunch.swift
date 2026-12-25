// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS

/// Restore Last skips only the initial offer. A preference alone cannot
/// authorize a different setup or a missing app.
enum RestoreOnLaunch: String {
    case off, ask, last

    private static let key = "BetterTileRestoreOnLaunch"
    private static let lastSave = "BetterTileRestoreLastSetup"
    private static let inProgress = "BetterTileLaunchRestoreInProgress"

    private static func approvedSave(in defaults: UserDefaults) -> String? {
        (defaults.object(forKey: lastSave) as? [String: Any])?["setup"] as? String
    }

    /// For display and revocation only. Never authorize a restore until we
    /// can verify the saved setup.
    static func choiceWhileUnreadable(_ defaults: UserDefaults?) -> Self {
        guard let defaults else { return .off }
        let choice = defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .off
        if choice == .last && approvedSave(in: defaults) == nil { return .off }
        return choice
    }

    static func read(_ defaults: UserDefaults?, saveID: String? = nil, onChangedSave: () -> Void = {}) -> Self {
        guard let defaults else { return .off }
        let choice = defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .off
        // Activate "last" only after the user confirmed this setup in
        // Settings on this Mac.
        if choice == .last {
            guard let approved = approvedSave(in: defaults) else {
                Self.off.save(in: defaults)
                return .off
            }
            guard approved == saveID else {
                Self.off.save(in: defaults)
                onChangedSave()
                return .off
            }
        }
        return choice
    }

    /// A queued request must not change preferences or clear the marker
    /// of a restore that started after the user made this choice.
    func isStillApproved(in defaults: UserDefaults?, saveID: String?) -> Bool {
        guard let defaults, self != .off, defaults.string(forKey: Self.key) == rawValue else { return false }
        if self == .ask { return true }
        guard let saveID else { return false }
        return Self.approvedSave(in: defaults) == saveID
    }

    static func needsReview(in defaults: UserDefaults?) -> Bool {
        defaults?.object(forKey: inProgress) != nil
    }

    static func markStarted(in defaults: UserDefaults?) { defaults?.set(true, forKey: inProgress) }
    static func markFinished(in defaults: UserDefaults?) { defaults?.removeObject(forKey: inProgress) }

    func save(in defaults: UserDefaults?, saveID: String? = nil) {
        if self == .last {
            guard let saveID else { return }
            defaults?.set(["setup": saveID], forKey: Self.lastSave)
        } else {
            defaults?.removeObject(forKey: Self.lastSave)
        }
        Self.markFinished(in: defaults)
        defaults?.set(rawValue, forKey: Self.key)
    }

    static func clear(in defaults: UserDefaults?) {
        markFinished(in: defaults)
        defaults?.removeObject(forKey: lastSave)
        defaults?.removeObject(forKey: key)
    }
}

/// Keep the launch choice and stable desktop evidence through preflight.
/// The input boundary advances only if the user clicks Restore.
struct WorkspaceLaunchApproval {
    let choice: RestoreOnLaunch
    let revision: Int
    let map: WorkspaceSetupMap
    let generation: Int
    let acceptedAt: TimeInterval
    let reviewed: Bool
    /// An explicit Restore can start after the readiness window closes.
    let canStart: @MainActor () -> Bool
}

@MainActor final class WorkspaceLaunchReview {
    static let timeoutMessage = "Restore skipped because your windows or desktops didn’t settle. Use Restore Setup in Workspaces."

    @MainActor struct Actions {
        var pause: @MainActor (ContinuousClock.Instant) async throws -> Void = {
            try await Task.sleep(until: $0, clock: .continuous)
        }
        var inputIsQuiet: @MainActor (TimeInterval) -> Bool = WindowCoordinator.noWorkspaceInput(since:)
        var offer: @MainActor (WorkspaceRuntime, WorkspacePrompt) -> NSApplication.ModalResponse = { $0.present($1) }
        var restore: @MainActor (WorkspaceRuntime, WorkspaceLaunchApproval) -> String? = {
            $0.restoreSetup(revision: $1.revision, launch: $1)
        }
        var now: @MainActor () -> ContinuousClock.Instant = { .now }
    }

    private var handled = false
    private var pending: Task<Void, Never>?
    private weak var prompt: WorkspacePrompt?

    func cancel() {
        pending?.cancel()
        pending = nil
        prompt?.panel?.finish(.cancel)
    }

    /// Login reminders reconnect individual workspaces independently.
    /// Opening Settings or returning from sleep never schedules a new offer.
    @discardableResult
    func start(_ runtime: WorkspaceRuntime, launchedAtLogin: Bool,
               arguments: [String] = ProcessInfo.processInfo.arguments,
               actions: Actions = .init()) -> Task<Void, Never>? {
        guard !handled else { return nil }
        handled = true
        guard !arguments.contains(where: { $0.hasPrefix("--diagnostic-") || $0.hasPrefix("--preview-")
            || $0.hasPrefix("--fixture") }) else { return nil }
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = actions.now() + .seconds(6)
        if launchedAtLogin { runtime.reviewLoginReminders() }
        let choice = runtime.setup.restoreOnLaunch
        let revision = runtime.setup.revision
        guard runtime.canAwaitRestoreOnLaunch(choice, revision: revision), let summary = runtime.setup.summary else { return nil }

        pending = Task { [weak self, weak runtime] in
            defer { self?.pending = nil }
            var previous: WorkspaceSetupMap?
            for _ in 0..<12 {
                // A delayed task or slow desktop read counts toward the same
                // launch window as the half-second pauses.
                let now = actions.now()
                guard now < deadline else { break }
                do { try await actions.pause(min(now + .milliseconds(500), deadline)) } catch { return }
                guard let self, let runtime, !Task.isCancelled,
                      runtime.canAwaitRestoreOnLaunch(choice, revision: revision) else { return }
                guard actions.now() < deadline else { break }
                guard actions.inputIsQuiet(started) else {
                    if choice == .last { runtime.reportSkippedRestore("Restore skipped because of input or a secure field.") }
                    return
                }
                guard runtime.model.canRememberWorkspaceChanges else {
                    previous = nil
                    continue
                }
                let screens = runtime.model.workspaceDisplays()
                guard actions.now() < deadline else { break }
                let observed = runtime.model.desktopBarTopology(displays: screens)
                guard actions.now() < deadline else { break }
                guard let topology = observed,
                      let map = WorkspaceSetupMap(screens: screens, observation: topology) else {
                    previous = nil
                    continue
                }
                guard let prior = previous, WorkspaceSetupMap.sameDisplays(prior.screens, screens),
                      prior.agrees(with: topology) else {
                    previous = map
                    continue
                }
                let generation = runtime.model.workspaceGeneration
                guard !Task.isCancelled, runtime.canRestoreOnLaunch(choice, revision: revision), runtime.setupFileIsCurrent,
                      runtime.model.isWorkspaceCurrent(generation), actions.inputIsQuiet(started) else { return }
                let boundary: TimeInterval
                let needsReview = choice == .ask || runtime.launchNeedsReview
                if needsReview {
                    let prompt = Self.makePrompt(summary: summary)
                    guard actions.now() < deadline else { break }
                    self.prompt = prompt
                    let result = actions.offer(runtime, prompt)
                    self.prompt = nil
                    guard result == .alertFirstButtonReturn else { return }
                    boundary = ProcessInfo.processInfo.systemUptime
                } else {
                    boundary = started
                }
                guard !Task.isCancelled, runtime.canRestoreOnLaunch(choice, revision: revision),
                      runtime.model.isWorkspaceCurrent(generation), runtime.setupFileIsCurrent,
                      actions.inputIsQuiet(boundary) else { return }
                let approval = WorkspaceLaunchApproval(choice: choice, revision: revision, map: map,
                    generation: generation, acceptedAt: boundary, reviewed: needsReview,
                    canStart: { [now = actions.now] in needsReview || now() < deadline })
                guard approval.canStart() else { break }
                pending = nil
                if let problem = actions.restore(runtime, approval) {
                    runtime.setup.problem = problem
                    runtime.reportSkippedRestore(problem)
                }
                return
            }
            guard !Task.isCancelled else { return }
            runtime?.reportSkippedRestore(Self.timeoutMessage)
        }
        return pending
    }

    /// A restore at launch always asks again before it opens an app. One that
    /// the user starts can open the apps of an unchanged save without asking.
    static func makePrompt(summary: String, asksBeforeOpeningApps: Bool = true) -> WorkspacePrompt {
        let detail = summary + "\nRestore window positions and modes across saved desktops. "
            + (asksBeforeOpeningApps ? "BetterTile asks before opening missing apps." : "This can open missing apps.")
        let prompt = WorkspacePrompt("Restore your setup?", detail: detail, icon: "rectangle.stack", action: "Restore")
        prompt.cancelLabel = "Not Now"
        return prompt
    }
}
