import Foundation

/// The integration layer supplies only eligible windows from the chosen desktop/display.
public struct SavedLayoutEligibleWindow: Equatable, Sendable {
    public var id: WindowID
    public var bundleID: String
    public var frame: BTRect
    public var constraints: WindowConstraints
    /// A foreign display's position in its own work area, for matching before a verified transfer.
    public var matchingFrame: NormalizedRect?
    /// Zero is frontmost. Equal ranks use the window ID.
    public var frontRank: Int
    public var minimumSize: BTSize? {
        get { constraints.minimumSize }
        set { constraints.minimumSize = newValue ?? WindowConstraints().minimumSize }
    }
    public init(id: WindowID, bundleID: String, frame: BTRect, minimumSize: BTSize? = nil,
                constraints: WindowConstraints = .init(), matchingFrame: NormalizedRect? = nil, frontRank: Int = .max) {
        self.id = id; self.bundleID = bundleID; self.frame = frame; self.constraints = constraints
        self.matchingFrame = matchingFrame; self.frontRank = frontRank
        if let minimumSize { self.constraints.minimumSize = minimumSize }
    }
}

public enum SavedLayoutSlotReason: Equatable, Sendable {
    case chosen, preferred(rank: Int), largestFreeSlot, nearestPosition, empty
}
public enum SavedLayoutTabReason: Equatable, Sendable {
    case sameApp, listedApp, tabMates, nearestPane
}
public enum SavedLayoutExtraDestination: Equatable, Sendable {
    case tab(groupID: String, reason: SavedLayoutTabReason)
    case floating, addedAsPane, untouched
}

public struct SavedLayoutApplyPlan: Equatable, Sendable {
    public var assignments: [String: WindowID]
    /// Frame changes only; already matching windows have no placement.
    public var placements: [Placement]
    public var slotReasons: [String: SavedLayoutSlotReason]
    public var extras: [WindowID: SavedLayoutExtraDestination]
    public var emptySlots: [String]
    /// The Adaptive or Tabbed pane of each position, to find an empty one in `targetSession`.
    public var panes: [String: UUID] = [:]
    /// Windows left outside the managed target. Extra tabs and added panes are members.
    public var unmatchedWindowIDs: [WindowID]
    /// Matched windows that do not fit their place. One of an Adaptive or Tabbed pane
    /// floats, and its pane stays empty. One of a rectangle reaches past the display.
    public var oversized: Set<WindowID> = []
    /// The original matches for positions left empty because their windows must float.
    public var floatedSlots: [String: WindowID] = [:]
    /// Complete fitted target, including vacancies for empty slots. No synthetic window IDs.
    public var targetSession: SavedLayoutSession
    /// Nil when the caller has not supplied current session metadata.
    public var needsSessionUpdate: Bool?

    public init(assignments: [String: WindowID], placements: [Placement],
                slotReasons: [String: SavedLayoutSlotReason] = [:],
                extras: [WindowID: SavedLayoutExtraDestination] = [:], emptySlots: [String] = [],
                unmatchedWindowIDs: [WindowID]? = nil,
                targetSession: SavedLayoutSession, needsSessionUpdate: Bool?) {
        self.assignments = assignments; self.placements = placements; self.slotReasons = slotReasons
        self.extras = extras; self.emptySlots = emptySlots
        self.unmatchedWindowIDs = unmatchedWindowIDs ?? extras.compactMap {
            $0.value == .floating || $0.value == .untouched ? $0.key : nil
        }.sorted()
        self.targetSession = targetSession; self.needsSessionUpdate = needsSessionUpdate
    }

    /// Whether this position has a window that it asks for, not only one that was left over.
    public func hasOwnWindow(_ slot: String) -> Bool {
        switch slotReasons[slot] {
        case .chosen, .preferred: true
        case .largestFreeSlot, .nearestPosition, .empty, nil: false
        }
    }

    /// Target metadata is retained even when no frame or known session changes remain.
    public var isEmpty: Bool { placements.isEmpty && needsSessionUpdate != true }
}

public enum SavedLayoutPlanner {
    /// The window of each position whose own app has one here. Two windows of
    /// one app go to the nearest positions.
    /// - Parameter choices: Positions whose window is known.
    public static func matches(_ document: SavedLayoutDocument, in workArea: BTRect,
                               windows: [SavedLayoutEligibleWindow], choices: [String: WindowID] = [:],
                               currentSession: SavedLayoutSession? = nil) -> [String: WindowID] {
        guard (try? SavedLayoutValidator.requireValid(document)) != nil, validSavedLayoutBounds(workArea),
              let fill = try? SavedLayoutFill(document: document, bounds: workArea, windows: windows, appGroups: .init(),
                                              resolvedBundleIDs: [:], choices: choices, preferredFrames: [:], currentSession: currentSession)
        else { return [:] }
        return fill.assignments.filter { slot, _ in
            switch fill.reasons[slot] {
            case .preferred, .chosen: true
            default: false
            }
        }
    }

    public static func plan(_ document: SavedLayoutDocument, in workArea: BTRect,
                            windows: [SavedLayoutEligibleWindow],
                            appGroups: AppGroupsDocument = .init(),
                            resolvedBundleIDs: [AppGroupEntry: String] = [:],
                            choices: [String: WindowID] = [:],
                            preferredFrames: [String: NormalizedRect] = [:],
                            currentSession: SavedLayoutSession? = nil,
                            tabbedPresentation: TabbedStripPresentation = .alwaysVisible,
                            steppedGrids: [WindowID: [SplitAxis: SteppedGrid]] = [:],
                            leavingInPlace: Set<WindowID> = [], extraTabsStayWith earlier: Set<WindowID>? = nil,
                            extraTabsInFront: Set<WindowID> = []) throws -> SavedLayoutApplyPlan {
        try SavedLayoutValidator.requireValid(document)
        guard validSavedLayoutBounds(workArea) else {
            throw savedLayoutError("$.workArea", "Use a finite work area with positive width and height.")
        }
        var byID: [WindowID: SavedLayoutEligibleWindow] = [:]
        for (i, window) in windows.enumerated() {
            guard byID.updateValue(window, forKey: window.id) == nil else {
                throw savedLayoutError("$.eligibleWindows[\(i)].id", "Supply each eligible window only once.")
            }
            guard validSavedLayoutBounds(window.frame) else {
                throw savedLayoutError("$.eligibleWindows[\(i)].frame", "Supply a finite, positive window frame.")
            }
            if let frame = window.matchingFrame,
               (![frame.x, frame.y, frame.width, frame.height].allSatisfy(\.isFinite) || frame.width <= 0 || frame.height <= 0) {
                throw savedLayoutError("$.eligibleWindows[\(i)].matchingFrame", "Supply a finite, positive matching frame.")
            }
            if let size = window.minimumSize,
               ![size.width, size.height].allSatisfy({ $0.isFinite && $0 >= 0 }) {
                throw savedLayoutError("$.eligibleWindows[\(i)].minimumSize", "Supply finite, nonnegative minimum dimensions.")
            }
        }
        let fill = try SavedLayoutFill(document: document, bounds: workArea,
            windows: windows.filter { !leavingInPlace.contains($0.id) },
            appGroups: appGroups, resolvedBundleIDs: resolvedBundleIDs,
            choices: choices.filter { !leavingInPlace.contains($0.value) },
            preferredFrames: preferredFrames, currentSession: currentSession, extraTabsStayWith: earlier, extraTabsInFront: extraTabsInFront)
        var assignments = fill.assignments
        var reasons = fill.reasons
        var extras = fill.extras
        for window in windows where leavingInPlace.contains(window.id) && window.matchingFrame == nil {
            extras[window.id] = document.mode == .manual ? .untouched : .floating
        }
        var oversized: Set<WindowID> = []
        let steppedGrids = steppedGrids.filter { byID[$0.key]?.constraints.isResizable == true }
        let constraints = Dictionary(uniqueKeysWithValues: windows.map { window in
            var constraints = window.constraints
            if constraints.isResizable, let axes = steppedGrids[window.id] {
                func gridMinimum(_ minimum: Double, axis: SplitAxis) -> Double {
                    guard let grid = axes[axis], let step = grid.step else { return minimum }
                    return max(minimum, grid.offset + ((minimum - grid.offset) / step).rounded(.up) * step)
                }
                constraints.minimumSize = BTSize(
                    width: gridMinimum(constraints.minimumSize.width, axis: .vertical),
                    height: gridMinimum(constraints.minimumSize.height, axis: .horizontal))
            }
            return (window.id, constraints)
        })
        var placements: [Placement] = []
        let target: SavedLayoutSession
        func steppedRequests(_ proposed: [Placement]) -> [Placement] {
            TabbedLayoutState.requestingSteppedGrids(proposed, steppedGrids).map { placement in
                let minimum = constraints[placement.windowID]!.minimumSize
                return Placement(windowID: placement.windowID,
                    frame: placement.frame.clamped(to: workArea, minimumSize: minimum))
            }
        }
        /// Puts a window without a pane at `desired`, inside the work area. A window that is
        /// larger starts at the edge, and stays where it is when too little of it would show.
        func place(_ window: SavedLayoutEligibleWindow, at desired: BTRect) {
            let resizable = window.constraints.isResizable
            let minimum = resizable ? constraints[window.id]!.minimumSize : window.frame.size
            var desired = desired
            if !resizable { desired.size = window.frame.size }
            var frame = desired.clamped(to: workArea, minimumSize: minimum)
            guard minimum.width <= workArea.size.width, minimum.height <= workArea.size.height else {
                oversized.insert(window.id)
                frame.size = BTSize(width: max(frame.size.width, minimum.width), height: max(frame.size.height, minimum.height))
                if PlacementBounds.isReachable(frame, in: workArea) { placements.append(.init(windowID: window.id, frame: frame)) }
                return
            }
            let proposed = [Placement(windowID: window.id, frame: frame)]
            placements += resizable ? steppedRequests(proposed) : proposed
        }
        func rectangle(_ rectangle: SavedLayoutRectangle) {
            guard let id = assignments[rectangle.slot], let window = byID[id] else { return }
            place(window, at: rectangle.rect.frame(in: workArea))
        }
        var paneIDs: [String: UUID] = [:]
        var slotPaneIDs: [String: UUID] = [:]
        func tree(_ node: SavedLayoutNode, path: String) -> BentoNode {
            let id = stableUUID("saved-layout:" + path)
            switch node {
            case let .slot(slot):
                slotPaneIDs[slot] = id
                return assignments[slot].flatMap { oversized.contains($0) ? nil : .leaf($0) } ?? .vacant(id)
            case let .group(group): paneIDs[group] = id; return .vacant(id)
            case .empty: return .vacant(id)
            case let .split(axis, ratios, children):
                return .partition(BentoPartition(id: id, axis: axis,
                    children: children.enumerated().map { tree($0.element, path: path + ".\($0.offset)") },
                    ratios: ratios, boundaryIDs: (0..<(children.count - 1)).map { stableUUID("saved-layout:\(path):boundary:\($0)") }))
            }
        }
        switch document.mode {
        case .manual:
            for value in document.windows { rectangle(value) }
            target = .manual
        case .bento, .tabbed:
            let snapshots = windows.map {
                WindowSnapshot(id: $0.id, processIdentifier: 0, bundleIdentifier: $0.bundleID,
                    frame: $0.frame, displayID: DisplayID(rawValue: "saved-layout-plan"), constraints: constraints[$0.id]!)
            }
            let tooSmall = savedLayoutError("$.layout", "This display is too small for the panes of this layout.")
            /// The unfitted tree, without the windows in `oversized`.
            func unfitted() -> BentoLayoutState {
                let floating = Set(document.floats.compactMap { assignments[$0.slot] })
                    .union(extras.compactMap { $0.value == .floating ? $0.key : nil }).union(oversized)
                // Semantic validation above guarantees a nonempty, well-formed tree.
                return BentoLayoutState(root: tree(document.layout!, path: "root"), floatingWindowIDs: floating,
                                        metrics: BentoLayoutMetrics(paneGap: document.paneGap))
            }
            func fittedBento() -> BentoLayoutState? {
                BentoConstraintSolver().solve(state: unfitted(), in: workArea, constraints: constraints)
            }
            var selectedTabs = fill.selectedTabs
            func fittedTabbed() throws -> (state: TabbedLayoutState, placements: [Placement])? {
                var base = unfitted()
                base.floatingWindowIDs.formUnion(assignments.values)
                base.floatingWindowIDs.formUnion(extras.keys)
                guard var state = TabbedLayoutState(adopting: base, presentation: tabbedPresentation) else {
                    throw savedLayoutError("$.layout", "The Tabbed pane tree could not be built.")
                }
                for group in document.groups {
                    guard let paneID = paneIDs[group.id] else { continue }
                    let tabs = (fill.tabs[group.id] ?? []).filter { !oversized.contains($0) }
                    for id in tabs { state.move(id, to: paneID) }
                    // Moving a tab selects it. If the selection floats, show the first saved tab before any extra.
                    if let selected = selectedTabs[group.id], tabs.contains(selected) { state.select(selected) }
                    else if let first = tabs.first { state.select(first) }
                }
                guard let fitted = try? state.fittingMinimumWidths(in: workArea, windows: snapshots) else { return nil }
                state = fitted.fittingSteppedGrids(steppedGrids, in: workArea, windows: snapshots)
                guard let placements = try? state.placements(in: workArea, windows: snapshots) else { return nil }
                return (state, placements)
            }
            func fits() throws -> Bool { try document.mode == .bento ? fittedBento() != nil : fittedTabbed() != nil }
            let panes = document.mode == .bento
                ? document.slots.compactMap { slot in document.floats.contains { $0.slot == slot.id } ? nil : assignments[slot.id] }
                : document.groups.flatMap { fill.tabs[$0.id] ?? [] }
            // An extra can stay in front only if it leaves room for the other panes.
            if document.mode == .tabbed, selectedTabs.values.contains(where: { extras[$0] != nil }), try !fits() {
                for group in document.groups {
                    selectedTabs[group.id] = group.selected.flatMap { assignments[$0] }
                }
            }
            // Keep as many windows in panes as possible: the smallest first.
            if try !fits() {
                func share(_ id: WindowID) -> Double {
                    let window = byID[id]!
                    let size = window.constraints.isResizable ? constraints[id]!.minimumSize : window.frame.size
                    return max(size.width / workArea.size.width, size.height / workArea.size.height)
                }
                let candidates = panes.enumerated()
                    .sorted { (share($0.element), $0.offset) < (share($1.element), $1.offset) }.map(\.element)
                oversized = Set(candidates)
                for id in candidates {
                    oversized.remove(id)
                    if try !fits() { oversized.insert(id) }
                }
                guard try fits() else { throw tooSmall }
            }
            // A window with one fixed size fills no Adaptive pane of another size. Tabbed centres it.
            if document.mode == .bento, let fitted = fittedBento() {
                for placement in fitted.placements(in: workArea, constraints: constraints) {
                    let window = byID[placement.windowID]!
                    if !window.constraints.isResizable, abs(placement.frame.size.width - window.frame.size.width) > 1
                        || abs(placement.frame.size.height - window.frame.size.height) > 1 { oversized.insert(window.id) }
                }
            }
            if !oversized.isEmpty {
                // The window stays at its pane, which is empty now or shows its next tab.
                let frames = document.mode == .bento ? fittedBento()?.vacantFrames(in: workArea)
                    : try fittedTabbed()?.state.frames(in: workArea)
                for (slot, id) in assignments where panes.contains(id) && oversized.contains(id) {
                    assignments[slot] = nil; reasons[slot] = .empty
                    if let frame = slotPaneIDs[slot].flatMap({ frames?[$0] }) { place(byID[id]!, at: frame) }
                }
                for (group, tabs) in fill.tabs {
                    for id in tabs where oversized.contains(id) {
                        if let frame = paneIDs[group].flatMap({ frames?[$0] }) { place(byID[id]!, at: frame) }
                    }
                }
                for id in panes where oversized.contains(id) { extras[id] = .floating }
            }
            if document.mode == .bento {
                var base = unfitted()
                if document.extraWindows == .addAsPanes {
                    for window in fill.orderedWindows where extras[window.id] == .floating && window.matchingFrame == nil
                        && window.constraints.isResizable && !oversized.contains(window.id) {
                        guard (base.root?.windowIDs.count ?? 0) < 6 else { break }
                        // The normal insert can consume vacancies. Protect deliberate empty nodes
                        // by splitting a real pane instead. The smallest ID is the stable focus.
                        let focus = base.root?.windowIDs.sorted().first
                        var proposed: BentoLayoutState
                        if !base.vacantFrames(in: workArea).isEmpty, let focus {
                            proposed = base
                            proposed.setFloating(false, windowID: window.id)
                            proposed.split(focus, inserting: window.id, in: workArea)
                        } else if !base.vacantFrames(in: workArea).isEmpty {
                            continue
                        } else {
                            proposed = BentoPlanner().plan(state: .init(layout: base),
                                observation: .init(bounds: workArea, windows: snapshots, focusedWindowID: focus), intent: .insert(window.id)).state.layout
                        }
                        if proposed.root?.contains(windowID: window.id) == true,
                           let fitted = BentoConstraintSolver().solve(state: proposed, in: workArea, constraints: constraints) {
                            base = fitted; extras[window.id] = .addedAsPane
                        }
                    }
                }
                guard let fitted = BentoConstraintSolver().solve(state: base, in: workArea, constraints: constraints) else { throw tooSmall }
                placements += steppedRequests(fitted.placements(in: workArea, constraints: constraints))
                target = .bento(fitted)
            } else {
                guard let fitted = try fittedTabbed() else { throw tooSmall }
                let state = fitted.state
                placements += TabbedLayoutState.requestingSteppedGrids(fitted.placements, steppedGrids)
                    // Hidden tabs may keep a larger minimum without growing the selected pane.
                    .map { placement in
                        guard !state.selectedWindowIDs.contains(placement.windowID),
                              let windowConstraints = constraints[placement.windowID], windowConstraints.isResizable else { return placement }
                        return Placement(windowID: placement.windowID,
                            frame: placement.frame.clamped(to: workArea, minimumSize: windowConstraints.minimumSize))
                    }
                target = .tabbed(state)
            }
        case .linked:
            throw savedLayoutError("$.mode", "Choose Manual, Adaptive, or Tabbed.")
        }
        for value in document.floats { rectangle(value) }
        // AppKit windows round fractional logical-point targets during placement.
        let changed = placements.filter { placement in
            byID[placement.windowID]?.frame.approximatelyEquals(placement.frame, tolerance: 1) != true
        }.sorted { $0.windowID < $1.windowID }
        // Insertion can turn a provisional floating extra into a pane. Only final
        // floating members can be included as deliberate floats in capture signatures.
        let comparisonFloatingIDs = Set(document.floats.compactMap { assignments[$0.slot] })
            .union(extras.compactMap { $0.value == .floating ? $0.key : nil })
        let needsSessionUpdate = currentSession.map { current in
            if current.mode != target.mode { return true }
            if case .manual = current { return false }
            let bundleIDs = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.bundleID) })
            let frames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
            func signature(_ session: SavedLayoutSession) throws -> SavedLayoutDocument {
                try SavedLayoutCapture.capture(name: document.name, input: .init(session: session,
                    bundleIDs: bundleIDs, frames: frames, workArea: workArea,
                    deliberateFloatingWindowIDs: comparisonFloatingIDs))
            }
            // Slot names are assigned in traversal order. Compare window membership as well,
            // because two windows of one app can otherwise have identical signatures.
            guard let observed = try? signature(current), let desired = try? signature(target) else { return true }
            return observed != desired || membership(current) != membership(target)
        }
        var plan = SavedLayoutApplyPlan(assignments: assignments, placements: changed,
            slotReasons: reasons, extras: extras,
            emptySlots: document.slots.filter { assignments[$0.id] == nil }.map(\.id),
            unmatchedWindowIDs: (extras.compactMap { $0.value == .floating || $0.value == .untouched ? $0.key : nil }
                + fill.unassignedForeignWindowIDs).sorted(),
            targetSession: target, needsSessionUpdate: needsSessionUpdate)
        plan.oversized = oversized
        plan.floatedSlots = fill.assignments.filter { assignments[$0.key] == nil && oversized.contains($0.value) }
        plan.panes = slotPaneIDs
        for group in document.groups { for slot in group.slots { plan.panes[slot] = paneIDs[group.id] } }
        return plan
    }

    private static func membership(_ session: SavedLayoutSession) -> [[WindowID]] {
        switch session {
        case .manual: return []
        case let .bento(state): return [state.root?.windowIDs ?? []]
        case let .tabbed(state):
            func walk(_ node: BentoNode) -> [[WindowID]] {
                switch node {
                case let .partition(partition): return partition.children.flatMap(walk)
                case let .leaf(id):
                    guard let pane = state.pane(containing: id) else { return [[id]] }
                    return [pane.tabs + (pane.selected.map { [$0] } ?? [])]
                case .vacant: return [[]]
                }
            }
            return state.layout.root.map(walk) ?? []
        }
    }
}
