// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import CryptoKit
import Observation

@MainActor @Observable final class WorkspaceSetupStatus {
    var summary: String?
    var busy = false
    var progress: String?
    var revision = 0
    var restoreOnLaunch: RestoreOnLaunch = .off
    /// Display only. A failed read suspends the choice until reload.
    var choiceWhileUnreadable: RestoreOnLaunch?
    private(set) var hasExplicitSave = false
    private(set) var saveID: String?
    var problem: String?

    /// Bind unattended restoration to the explicit save, including the
    /// modes of empty desktops. Renaming a workspace or changing a default
    /// does not change what Save Current Setup recorded.
    private struct SavedDesktop: Encodable {
        let id: UUID
        let reservation: WorkspaceReservation?
        let mode: WorkspaceDefaultMode?
        let checkpoint: SavedLayoutDocument?
    }

    private static func identifier(_ records: [WorkspaceStore.Record]) -> String? {
        guard !records.isEmpty else { return nil }
        let saved = records.map {
            SavedDesktop(id: $0.id, reservation: $0.reservation, mode: $0.setupMode, checkpoint: $0.checkpoint)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(saved) else { return nil }
        return Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    func update(_ records: [WorkspaceStore.Record]) {
        choiceWhileUnreadable = nil
        let complete = records.filter { $0.setupMode != nil }
        hasExplicitSave = !complete.isEmpty
        saveID = Self.identifier(complete)
        let saved = complete.isEmpty ? records.filter { $0.checkpoint != nil } : complete
        if saved.isEmpty {
            summary = nil
        } else {
            let displays = Set(saved.compactMap(\.reservation?.display)).count
            let windows = saved.reduce(0) { $0 + ($1.checkpoint?.slots.count ?? 0) }
            let counts = [
                displays == 0 ? nil : (displays == 1 ? "1 display" : "\(displays) displays"),
                saved.count == 1 ? "1 desktop" : "\(saved.count) desktops",
                windows == 1 ? "1 window" : "\(windows) windows"
            ]
            summary = (complete.isEmpty ? "Earlier save · " : "Saved on this Mac · ") + counts.compactMap { $0 }.joined(separator: " · ")
        }
        revision &+= 1
        problem = nil
    }
}

extension WorkspaceStore.Record {
    /// Keep the user’s approval to reopen apps separate from the portable
    /// records. A changed file or imported checkpoint needs a fresh review.
    /// Names, mutable defaults and local layout links do not authorize apps.
    var launchReview: String? {
        guard setupMode != nil, let checkpoint, let reservation else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var bytes = try? encoder.encode(checkpoint) else { return nil }
        bytes.append(contentsOf: "\(id.uuidString)/\(reservation.display.uuidString)/\(reservation.position)".utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

/// A restore has one input boundary across displays. Each user choice
/// establishes the next boundary.
@MainActor final class WorkspaceSetupRestore {
    typealias Problem = WorkspaceSetupCapture.Problem
    private let runtime: WorkspaceRuntime
    private var map: WorkspaceSetupMap
    private let actions: WorkspaceRestoration.Actions
    private let launcher: any PaneApplicationLaunching
    private let records: [WorkspaceStore.Record]
    private let approvals: Set<String>
    private let requiresAppApproval: Bool
    private var since: TimeInterval
    private var restored = 0
    private var opened = 0
    private var unconfirmedOpen: String?
    /// True once every step ran, even if some desktops need attention.
    private(set) var reachedEnd = false

    init(runtime: WorkspaceRuntime, map: WorkspaceSetupMap, actions: WorkspaceRestoration.Actions,
         launcher: any PaneApplicationLaunching, records: [WorkspaceStore.Record],
         approvals: Set<String>, since: TimeInterval, requiresAppApproval: Bool) {
        self.runtime = runtime
        self.map = map
        self.actions = actions
        self.launcher = launcher
        self.records = records
        self.approvals = approvals
        self.requiresAppApproval = requiresAppApproval
        self.since = since
    }

    var report: String {
        var parts: [String] = []
        if restored > 0 { parts.append(restored == 1 ? "1 desktop restored." : "\(restored) desktops restored.") }
        if opened > 0 { parts.append(opened == 1 ? "1 app opened." : "\(opened) apps opened.") }
        if let unconfirmedOpen { parts.append("Check \(unconfirmedOpen). BetterTile couldn’t verify the open request.") }
        return parts.joined(separator: " ")
    }

    private let interrupted = Problem("Restore stopped because you took over or the desktop setup changed.")

    private func check() throws {
        guard !Task.isCancelled, actions.inputIsQuiet(since), runtime.setupFileIsCurrent,
              WorkspaceSetupMap.sameDisplays(map.screens, runtime.model.workspaceDisplays()),
              let live = runtime.model.workspaceTopology(),
              map.agrees(with: live), !Task.isCancelled, actions.inputIsQuiet(since) else { throw interrupted }
    }

    /// Restore ended on another desktop of this display. Later checks
    /// compare with that desktop, if nothing else changed.
    private func stay(on desktop: SavedLayoutDesktop) throws {
        guard let live = runtime.model.workspaceTopology(), map.agrees(with: live, visiting: desktop),
              let next = WorkspaceSetupMap(screens: map.screens, observation: live) else { throw interrupted }
        map = next
        try check()
    }

    func run() async throws -> String {
        let saved = records.filter { $0.setupMode != nil }
        let selection = saved.isEmpty ? records.filter { $0.checkpoint != nil } : saved
        var missing = [String]()
        var relinked = [String]()
        var byDisplay: [DisplayID: [WorkspaceRestoration.Target]] = [:]
        var empty: [SavedLayoutDesktop: WorkspaceDefaultMode] = [:]
        var approved = Set<WorkspaceID>()
        var savedWindowCounts: [String: Int] = [:]
        for record in selection {
            let id = WorkspaceID(rawValue: record.id)
            guard let desktop = runtime.bindings.desktop(for: id),
                  let item = map.items.first(where: { $0.desktop == desktop }) else {
                missing.append(record.name)
                continue
            }
            if let slot = record.reservation, slot.display != item.slot.display {
                relinked.append(record.name)
                continue
            }
            if let capture = record.checkpoint {
                guard let target = runtime.restoreTarget(id), target.capture == capture, target.desktop == desktop else {
                    throw Problem("The saved setup changed. Check it before restoring.")
                }
                byDisplay[desktop.displayID, default: []].append(target)
                // One launch serves the whole app, even when its saved
                // windows belong to different connected displays.
                for slot in capture.slots {
                    if case let .app(bundle) = slot.prefer.first {
                        savedWindowCounts[bundle.lowercased(), default: 0] += 1
                    }
                }
                if let stamp = record.launchReview, approvals.contains(stamp) { approved.insert(id) }
            } else if let mode = record.setupMode {
                empty[desktop] = mode
            }
        }
        guard !selection.isEmpty else { throw Problem("Save a setup before restoring.") }

        var issues = [String]()
        for (index, screen) in map.screens.enumerated() {
            guard let targets = byDisplay[screen.id], !targets.isEmpty else { continue }
            try check()
            runtime.setup.progress = "Restoring \(restored + 1) of \(selection.count) desktops…"
            let request = WorkspaceRestoration.SetupRequest(since: since, approved: approved,
                                                            savedWindowCounts: savedWindowCounts,
                                                            requiresAppApproval: requiresAppApproval)
            guard let operation = WorkspaceRestoration(runtime: runtime, targets: targets, launcher: launcher,
                actions: actions, setupRequest: request) else {
                throw Problem("Check the desktops on this display before restoring.")
            }
            let result = await operation.run()
            restored += operation.restored.count
            opened += operation.openedCount
            unconfirmedOpen = operation.unconfirmedOpen
            since = operation.inputSince
            switch result {
            case .restored:
                guard let desktop = operation.remaining else { break }
                try stay(on: desktop)
                issues.append("Display \(index + 1) — BetterTile couldn’t return to the empty desktop where you started.")
            case .cancelled: throw CancellationError()
            case let .stopped(detail): throw Problem((issues + [detail]).joined(separator: " "))
            case let .skippedDisplay(detail):
                try check()
                issues.append("Display \(index + 1) — \(detail)")
                empty = empty.filter { $0.key.displayID != screen.id }
            }
        }
        try check()
        // There are no positions to apply on an empty desktop. Do not close
        // a window that has since opened there to recreate the empty state.
        if !empty.isEmpty {
            let count = try runtime.restoreEmptyDesktops(empty, check: check) { restored += 1 }
            if count != empty.count {
                issues.append("Some saved desktops are no longer empty. Their windows stayed in place.")
            }
        }
        reachedEnd = true
        if !missing.isEmpty {
            issues.append("Still saved but unavailable — \(missing.joined(separator: ", ")). Reconnect the display or link the missing desktop.")
        }
        if !relinked.isEmpty {
            issues.append("Saved on another display — \(relinked.joined(separator: ", ")). "
                + "Use Save Current Setup to keep the new links and the current window positions.")
        }
        if !issues.isEmpty { throw Problem(issues.joined(separator: " ")) }
        return restored == 1 ? "Setup restored on 1 desktop." : "Setup restored on \(restored) desktops."
    }
}
