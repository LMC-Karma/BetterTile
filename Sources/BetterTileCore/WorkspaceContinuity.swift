// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// One in-memory recovery attempt. Each captured slot represents one app
/// role, including each hidden tab. Slot IDs are local to this capture.
public struct WorkspaceContinuityRecovery: Sendable {
    public let capture: SavedLayoutDocument
    /// The floating windows that had no room in a pane at the save. The user floated the others. Nil when an
    /// earlier version saved, which did not note it.
    public let automaticFloats: Set<String>?
    private var apps: [String: String] = [:]
    private var original: [WindowID: String] = [:]
    private var bindings: [String: WindowID] = [:]
    private var closedWindows: Set<WindowID> = []

    public init(capturing input: SavedLayoutCaptureInput) throws {
        let result = try SavedLayoutCapture.captureWithIdentities(name: "Workspace", input: input)
        try self.init(restoring: result.document)
        original = result.slots
    }

    /// A persisted checkpoint has no authority to re-use a previous process or native desktop.
    public init(restoring capture: SavedLayoutDocument, automaticFloats: Set<String>? = nil) throws {
        try SavedLayoutValidator.requireValid(capture)
        self.capture = capture
        self.automaticFloats = automaticFloats
        guard !capture.slots.isEmpty else {
            throw savedLayoutError("$.slots", "An empty observation cannot replace a workspace arrangement.")
        }
        for slot in capture.slots {
            guard case let .app(bundleID) = slot.prefer.first else {
                throw savedLayoutError("$.slots", "Each remembered window needs an app bundle ID.")
            }
            apps[slot.id] = bundleID.lowercased()
        }
    }

    /// A missing window alone never retires its role. Keep the original
    /// geometry so a closure does not change the other panes.
    public mutating func confirmClosure(of slotID: String) {
        apps.removeValue(forKey: slotID)
        // A stale observation of a closed tab cannot fill a sibling role.
        if let id = bindings.removeValue(forKey: slotID) { closedWindows.insert(id) }
    }

    public struct Result: Equatable, Sendable {
        /// No matching windows means there is no session or placement to apply.
        public let plan: SavedLayoutApplyPlan?
        public let pendingSlots: Set<String>
        public let choicesNeeded: [String: [WindowID]]
    }

    /// Supply the complete eligible inventory of the verified desktop on
    /// each arrival. Discard the attempt when the user takes over. A window
    /// missing from a later observation keeps its binding until confirmed closed.
    public mutating func recover(
        in workArea: BTRect,
        windows: [SavedLayoutEligibleWindow],
        choices: [String: WindowID] = [:]
    ) throws -> Result {
        var local: [WindowID: SavedLayoutEligibleWindow] = [:]
        for window in windows where window.matchingFrame == nil && window.constraints.isMovable
            && !closedWindows.contains(window.id) {
            guard local.updateValue(window, forKey: window.id) == nil else {
                throw savedLayoutError("$.eligibleWindows", "Supply each local window only once.")
            }
        }

        var next = bindings
        for (slot, id) in choices {
            guard let window = local[id], apps[slot] == window.bundleID.lowercased() else {
                throw savedLayoutError("$.choices", "Choose a local window of the remembered app for an open slot.")
            }
            next[slot] = id
        }
        let selected = Set(next.values)
        for (id, slot) in original where next[slot] == nil && !selected.contains(id) {
            guard let window = local[id], let expected = apps[slot], expected == window.bundleID.lowercased() else { continue }
            next[slot] = id
        }
        let claimed = Set(next.values)
        guard claimed.count == next.count else {
            throw savedLayoutError("$.choices", "Choose a different window for each slot.")
        }

        // A single arrival is still ambiguous when two roles need that app.
        let free = Dictionary(grouping: apps.filter { next[$0.key] == nil }, by: \.value)
        let available = Dictionary(grouping: local.values.filter { !claimed.contains($0.id) }) {
            $0.bundleID.lowercased()
        }
        var choicesNeeded: [String: [WindowID]] = [:]
        for (app, roles) in free {
            guard let candidates = available[app] else { continue }
            if roles.count == 1, candidates.count == 1 {
                next[roles[0].key] = candidates[0].id
            } else {
                let ids = candidates.map(\.id).sorted()
                for role in roles { choicesNeeded[role.key] = ids }
            }
        }

        // Apply normally fills free slots with extras. Pass only pinned matches,
        // and without a front rank the saved tab stays selected.
        var present: [String: WindowID] = [:]
        var matched: [SavedLayoutEligibleWindow] = []
        for slot in capture.slots {
            guard let id = next[slot.id], var window = local[id],
                  apps[slot.id] == window.bundleID.lowercased() else { continue }
            window.frontRank = .max
            present[slot.id] = id
            matched.append(window)
        }
        let plan = matched.isEmpty ? nil : try SavedLayoutPlanner.plan(
            capture, in: workArea, windows: matched, choices: present)
        bindings = next
        return Result(plan: plan, pendingSlots: Set(apps.keys).subtracting(present.keys), choicesNeeded: choicesNeeded)
    }
}
