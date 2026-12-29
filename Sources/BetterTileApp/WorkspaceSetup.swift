// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import CryptoKit
import Observation

@MainActor @Observable final class WorkspaceSetupStatus {
    var summary: String?
    /// The displays, desktops and windows of the saved setup.
    private(set) var counts = ""
    /// When this Mac saved the setup. Nil for an earlier save and for a file from somewhere else.
    var savedAt: Date?
    /// The summary with the time of the save, to tell a fresh save from an old one.
    var savedSummary: String? {
        guard summary != nil, hasExplicitSave, let savedAt else { return summary }
        let time = savedAt.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        let day = calendar.isDateInToday(savedAt) ? "today" : calendar.isDateInYesterday(savedAt) ? "yesterday"
            : savedAt.formatted(date: .abbreviated, time: .omitted)
        return "Saved \(day) at \(time) · " + counts
    }
    /// What a save that left nothing out says.
    var savedMessage: String { "Setup saved. \(counts)." }
    /// A partial Save lists the skipped desktops before any other notes. The banner already shows those failures.
    private var pageOutcomeLines: [String] {
        guard !problemLines.isEmpty, let summary = outcomeLines.first else { return outcomeLines }
        if outcomeLines == problemLines { return [] }
        guard outcomeLines.dropFirst().starts(with: problemLines) else { return outcomeLines }
        return [summary] + outcomeLines.dropFirst(1 + problemLines.count)
    }
    var pageOutcome: String? {
        let lines = pageOutcomeLines
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
    func dismissProblem() {
        outcomeLines = pageOutcomeLines
        problem = nil
    }

    var busy = false
    var progress: String?
    var revision = 0
    var restoreOnLaunch = false
    var unreadable = false
    private(set) var hasExplicitSave = false
    var problemLines: [String] = [] { didSet { failed = nil } }
    var problem: String? {
        get { problemLines.isEmpty ? nil : problemLines.joined(separator: " ") }
        set { problemLines = newValue.map { [$0] } ?? [] }
    }
    /// The command that `problem` stopped. Set after `problem`.
    var failed: Command?
    /// Keep the summary and each explanation separate for the Workspaces page.
    /// The status and the other surfaces still use one message.
    var outcomeLines: [String] = []
    var outcome: String? {
        get { outcomeLines.isEmpty ? nil : outcomeLines.joined(separator: " ") }
        set { outcomeLines = newValue.map { [$0] } ?? [] }
    }

    enum Command { case save, restore }
    /// How the text begins when the user stopped the command.
    nonisolated static func cancelled(_ command: Command) -> String { command == .save ? "Save cancelled." : "Restore cancelled." }

    func update(_ records: [WorkspaceStore.Record]) {
        unreadable = false
        let complete = records.filter { $0.setupMode != nil }
        hasExplicitSave = !complete.isEmpty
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
            self.counts = counts.compactMap { $0 }.joined(separator: " · ")
            summary = (complete.isEmpty ? "Earlier save · " : "Saved on this Mac · ") + self.counts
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

/// Restores the saved desktops of all displays, then the modes of the empty ones.
@MainActor final class WorkspaceSetupRestore {
    typealias Problem = WorkspaceSetupCapture.Problem
    private let runtime: WorkspaceRuntime
    private let map: WorkspaceSetupMap
    private let actions: WorkspaceRestoration.Actions
    private let launcher: any PaneApplicationLaunching
    private let records: [WorkspaceStore.Record]
    /// The apps that may open, in lowercase. Nil for all.
    private let allowed: Set<String>?
    private let since: TimeInterval
    private var operation: WorkspaceRestoration?
    private var empties = 0
    /// What was left out, in short sentences. The user has nothing to do for it.
    private(set) var notes: [String] = []
    /// Apps with a window that did not come back. Empty until every desktop had its turns, so a
    /// Restore that stops names no app.
    var missedApplications: [(bundleID: String?, name: String)] { operation?.missedApplications ?? [] }
    /// A saved window or the starting desktop did not come back, or an empty desktop could not be confirmed.
    var hasWarning: Bool { operation?.hasWarning == true || losesDesktop || hasUnconfirmedDesktop }
    /// An empty desktop kept its mode, and BetterTile doesn't know that a window is there.
    private var hasUnconfirmedDesktop = false
    /// Saved windows belong to a desktop that is gone from a connected display.
    private var losesDesktop = false
    /// True once every step ran, even if a desktop did not work out.
    private(set) var reachedEnd = false

    init(runtime: WorkspaceRuntime, map: WorkspaceSetupMap, actions: WorkspaceRestoration.Actions,
         launcher: any PaneApplicationLaunching, records: [WorkspaceStore.Record],
         allowed: Set<String>?, since: TimeInterval) {
        self.runtime = runtime
        self.map = map
        self.actions = actions
        self.launcher = launcher
        self.records = records
        self.allowed = allowed
        self.since = since
    }

    private var restored: Int { (operation?.restored.count ?? 0) + empties }

    /// What a restore that did not finish has done.
    var report: String {
        var parts: [String] = []
        if restored > 0 { parts.append(restored == 1 ? "1 desktop restored." : "\(restored) desktops restored.") }
        let opened = operation?.openedAppCount ?? 0
        if opened > 0 { parts.append(opened == 1 ? "1 app opened." : "\(opened) apps opened.") }
        if let app = operation?.unconfirmedOpen { parts.append("\(app) can still open.") }
        return parts.joined(separator: " ")
    }

    /// With one display, its number only distracts.
    static func naming(_ display: DisplayID, of screens: [DisplaySnapshot]) -> String {
        guard screens.count > 1, let index = screens.firstIndex(where: { $0.id == display }) else { return "" }
        return "Display \(index + 1) — "
    }

    /// Short lists match the desktop cards. On a long list, keep custom names
    /// and group only consecutive numbers on the same display.
    private func names(of desktops: [WorkspaceSetupMap.Item]) -> String {
        var labels = [String]()
        var remaining = desktops[...]
        while let first = remaining.popFirst() {
            let display = first.desktop.displayID, start = first.slot.position
            var end = start
            if desktops.count > 4, runtime.bindings.entry(for: first.desktop)?.customName == nil {
                while let next = remaining.first, next.desktop.displayID == display,
                      next.slot.position == end + 1, runtime.bindings.entry(for: next.desktop)?.customName == nil {
                    end += 1
                    remaining.removeFirst()
                }
            }
            labels.append(end == start
                ? runtime.setupName(of: first.desktop, among: map.screens, position: start)
                : Self.naming(display, of: map.screens) + "Desktops \(start)–\(end)")
        }
        return ListFormatter.localizedString(byJoining: labels)
    }

    /// The saved desktops. An earlier version saved single ones.
    static func selection(of records: [WorkspaceStore.Record]) -> [WorkspaceStore.Record] {
        let saved = records.filter { $0.setupMode != nil }
        return saved.isEmpty ? records.filter { $0.checkpoint != nil } : saved
    }

    func run() async throws -> String {
        let selection = Self.selection(of: records)
        guard !selection.isEmpty else { throw Problem("Save a setup before restoring.") }
        var absent = [String](), awayWindows = 0
        let leftOut = Set(map.screens.filter { map.excluded.contains($0.id) }.compactMap { $0.persistentIdentifier.flatMap(UUID.init(uuidString:)) })
        var hasLeftOut = false
        var targets: [WorkspaceRestoreTarget] = []
        var empty: [SavedLayoutDesktop: WorkspaceDefaultMode] = [:], emptyNames: [SavedLayoutDesktop: String] = [:]
        let kept = runtime.model.keptFocusModes.filter { !map.excluded.contains($0.displayID) }
        let focused: [WorkspaceTour.Failure] = map.items.filter { kept.contains($0.desktop) }.map {
            (runtime.setupName(of: $0.desktop, among: map.screens), "BetterTile couldn’t end Focus mode there.")
        }
        for record in selection {
            let id = WorkspaceID(rawValue: record.id)
            // The save can belong to a display that is not connected, or to a desktop that is gone.
            guard let desktop = runtime.bindings.desktop(for: id),
                  let item = map.items.first(where: { $0.desktop == desktop }),
                  record.reservation.map({ $0.display == item.slot.display }) != false else {
                if record.reservation.map({ leftOut.contains($0.display) }) == true { hasLeftOut = true } else { absent.append(record.name) }
                awayWindows += record.checkpoint?.slots.count ?? 0
                if record.checkpoint != nil, let slot = record.reservation,
                   map.screens.contains(where: { $0.persistentIdentifier.flatMap(UUID.init(uuidString:)) == slot.display && !map.excluded.contains($0.id) }) { losesDesktop = true }
                continue
            }
            if let capture = record.checkpoint {
                guard let target = runtime.restoreTarget(id), target.capture == capture, target.desktop == desktop else {
                    throw Problem("Restore stopped because the saved setup changed.")
                }
                targets.append(target)
            } else if let mode = record.setupMode, !kept.contains(desktop) {
                empty[desktop] = mode
                emptyNames[desktop] = runtime.setupName(of: desktop, among: map.screens, position: item.slot.position)
            }
        }
        let order = Dictionary(uniqueKeysWithValues: map.items.enumerated().map { ($1.desktop, $0) })
        targets.sort { order[$0.desktop]! < order[$1.desktop]! }
        let operation = WorkspaceRestoration(runtime: runtime, targets: targets, allowed: allowed, leaving: map.excluded,
                                             keepingFocusOn: kept, since: since, launcher: launcher, actions: actions)
        self.operation = operation
        try await operation.run()
        // There are no positions to apply on an empty desktop. A window that
        // has since opened there stays, and so does the mode of its desktop.
        var checked = runtime.restoreEmptyDesktops(empty)
        empties = checked.restored.count
        let pending = empty.filter { desktop, _ in
            !checked.restored.contains(desktop) && !checked.occupied.contains(desktop) && !checked.gone.contains(desktop)
        }
        if !pending.isEmpty, try await operation.waitToRecheckEmptyDesktops() {
            let next = runtime.restoreEmptyDesktops(pending)
            checked.restored.formUnion(next.restored)
            checked.occupied.formUnion(next.occupied)
            checked.gone.formUnion(next.gone)
            checked.unreadApp = next.unreadApp
            empties = checked.restored.count
        }
        reachedEnd = true
        notes = operation.notes
        // A desktop that was removed during Restore stays saved, like one that was gone before.
        absent += map.items.compactMap { checked.gone.contains($0.desktop) ? emptyNames[$0.desktop] : nil }
        if !absent.isEmpty {
            let names = ListFormatter.localizedString(byJoining: absent)
            notes.append("\(names) \(absent.count == 1 ? "stays" : "stay") saved. \(absent.count == 1 ? "Its" : "Their") display or desktop isn’t here now.")
        }
        // Say why a desktop that was saved empty did not get its mode back.
        let skipped = map.items.filter {
            empty[$0.desktop] != nil && !checked.restored.contains($0.desktop) && !checked.gone.contains($0.desktop)
        }
        hasUnconfirmedDesktop = skipped.contains { !checked.occupied.contains($0.desktop) }
        for occupied in [true, false] {
            var desktops = skipped.filter { checked.occupied.contains($0.desktop) == occupied }
            if !occupied, let unread = checked.unreadApp, !unread.desktops.isEmpty,
               let app = runtime.model.savedLayoutApplier?.application(unread.bundle)?.name, !app.isEmpty {
                let affected = desktops.filter { unread.desktops.contains($0.desktop) }
                let modes = affected.count == 1 ? "mode" : "modes"
                notes.append("BetterTile couldn’t read all windows of \(app). It left the current \(modes) on \(names(of: affected)) unchanged.")
                desktops.removeAll { unread.desktops.contains($0.desktop) }
            }
            guard !desktops.isEmpty else { continue }
            let names = names(of: desktops)
            let one = desktops.count == 1, modes = one ? "its mode" : "their modes"
            notes.append(occupied
                ? "\(names) \(one ? "was saved empty but has" : "were saved empty but have") windows now, so BetterTile didn’t restore \(modes)."
                : "BetterTile couldn’t confirm that \(names) \(one ? "is" : "are") empty, so it didn’t restore \(modes).")
        }
        let failures = WorkspaceTour.sentences((hasLeftOut ? runtime.leftOut(of: map) : []) + focused, done: "restored") + operation.failures
        if !focused.isEmpty, !targets.isEmpty, operation.restored.isEmpty { empties = 0 }
        if !failures.isEmpty { throw Problem(failures) }
        // Empty desktops are no success when none of the saved windows came back.
        guard targets.isEmpty && awayWindows == 0 || !operation.restored.isEmpty else {
            empties = 0
            throw Problem("No windows were restored.")
        }
        guard restored > 0 else { throw Problem("Nothing was restored.") }
        return restored == 1 ? "Setup restored on 1 desktop." : "Setup restored on \(restored) desktops."
    }
}
