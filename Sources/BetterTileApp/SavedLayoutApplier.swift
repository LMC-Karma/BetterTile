// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import Observation
import OSLog

enum SavedLayoutCommitRefusal {
    /// A refusal before any write preserves the previous Undo. A new plan may still be unsafe.
    case beforeWrite(String, retry: Bool = true)
    case bindingChanged
    case windowsChanged
    case mutationChanged
    case displayChanged

    var message: String {
        switch self {
        case let .beforeWrite(reason, _): reason
        case .displayChanged: "The displays changed while applying, so the layout stopped."
        case .bindingChanged: "The display binding changed. Automatic Apply stopped."
        case .windowsChanged: "The windows changed while applying the layout. Check their positions."
        case .mutationChanged: "Another window action stopped the layout."
        }
    }
}

/// A state that ends by itself, such as a desktop that settles. Apply waits and tries again.
private struct SavedLayoutShortDelay: Error { var message: String }

/// A submitted choice failed fresh admission before any coordinator transaction.
private struct SavedLayoutChoiceRefusal: LocalizedError {
    var retryChoices: [String: WindowID]
    var errorDescription: String? { SavedLayoutApplySession.unavailableChoice }
}

/// Session-only manual target. Window reads happen on events and actions, never while rendering.
@Observable @MainActor final class SavedLayoutTarget {
    enum Selection: Hashable { case following, picked(DisplayID), disconnected(String) }
    private(set) var displayID: DisplayID?
    private(set) var followingID: DisplayID?
    private(set) var liveDisplays: [LiveDisplay] = []
    private(set) var picked: DisplayFingerprint?
    /// Last connected work area for the explicit pick, retained while it is disconnected.
    private(set) var pickedWorkArea: BTRect?
    private var workAreas: [DisplayID: BTRect] = [:]
    private(set) var selection: Selection = .following
    private var pickedSerialWasUnique = false

    static func resolve(current: DisplayID?, displays: [DisplaySnapshot]) -> DisplayID? {
        current.flatMap { id in displays.contains(where: { $0.id == id }) ? id : nil }
            ?? displays.first(where: \.isMain)?.id ?? displays.first?.id
    }

    var selectionID: DisplayID? {
        switch selection {
        case .following: followingID
        case let .picked(id): id
        case .disconnected: nil
        }
    }
    var choices: [Selection] {
        var result: [Selection] = [.following]
        if case .disconnected = selection { result.append(selection) }
        return result + liveDisplays.map { .picked($0.id) }
    }
    func followFocusedWindow(current: () -> DisplayID?, displays: [DisplaySnapshot],
                             retaining owner: DisplayID? = nil, live: [LiveDisplay]? = nil) {
        picked = nil; pickedWorkArea = nil
        pickedSerialWasUnique = false
        refresh(current: current, displays: displays, retaining: owner, live: live)
    }
    var unavailableReason: String? {
        if case .disconnected = selection { return "The selected screen is disconnected. Choose a connected screen." }
        return nil
    }
    func name(for id: DisplayID?) -> String? {
        liveDisplays.first { $0.id == id }.map { $0.fingerprint.name.isEmpty ? "Display" : $0.fingerprint.name }
    }
    @discardableResult func pick(_ id: DisplayID, retaining owner: DisplayID? = nil) -> Bool {
        guard let display = liveDisplays.first(where: { $0.id == id }) else { return false }
        picked = display.fingerprint
        pickedWorkArea = workAreas[id]
        pickedSerialWasUnique = display.fingerprint.serial != 0
            && liveDisplays.filter { Self.sameSerial($0.fingerprint, display.fingerprint) }.count == 1
        selection = .picked(id)
        displayID = owner ?? id
        return true
    }
    private static func sameSerial(_ a: DisplayFingerprint, _ b: DisplayFingerprint) -> Bool {
        a.vendor == b.vendor && a.model == b.model && a.serial == b.serial
    }
    private func pickedDisplay() -> LiveDisplay? {
        guard let picked else { return nil }
        let uuidMatches = liveDisplays.filter { $0.fingerprint.uuid.caseInsensitiveCompare(picked.uuid) == .orderedSame }
        if !picked.uuid.isEmpty, !uuidMatches.isEmpty { return uuidMatches.count == 1 ? uuidMatches[0] : nil }
        guard pickedSerialWasUnique else { return nil }
        let serialMatches = liveDisplays.filter { Self.sameSerial($0.fingerprint, picked) }
        guard serialMatches.count == 1, let candidate = serialMatches.first,
              DisplaySetMatcher.match(stored: [picked], live: [candidate.fingerprint]).kind == .exact else { return nil }
        return candidate
    }
    private func updateLive(_ live: [LiveDisplay]?, displays: [DisplaySnapshot]) {
        workAreas = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0.visibleFrame) })
        liveDisplays = (live ?? liveDisplays).filter { item in displays.contains { $0.id == item.id } }
        guard let picked else { selection = .following; return }
        let connected = pickedDisplay()
        selection = connected.map { .picked($0.id) } ?? .disconnected(picked.name)
        if let id = connected?.id { pickedWorkArea = workAreas[id] }
    }
    func refresh(current: () -> DisplayID?, displays: [DisplaySnapshot], retaining owner: DisplayID? = nil,
                 live: [LiveDisplay]? = nil) {
        updateLive(live, displays: displays)
        if picked == nil { followingID = Self.resolve(current: current(), displays: displays) }
        displayID = owner ?? selectionID
    }

    /// Binding targets bypass the manual pick without changing it. Each click revalidates live identities.
    func prepareApply(current: () -> DisplayID?, displays: [DisplaySnapshot], explicit: DisplayID? = nil,
                      live: [LiveDisplay]? = nil) -> DisplayID? {
        updateLive(live, displays: displays)
        if let explicit { displayID = displays.contains(where: { $0.id == explicit }) ? explicit : nil }
        else if picked != nil { displayID = selectionID }
        else {
            followingID = Self.resolve(current: current(), displays: displays)
            displayID = followingID
        }
        return displayID
    }
}

/// Authority for reusing a window between two visible desktops.
/// Both endpoints must remain visible. Undo reverses the same authority.
struct SavedLayoutRequestedTransfer: Equatable {
    var source: SavedLayoutDesktop
    var destination: SavedLayoutDesktop
    var reusesExistingWindow = false

    static func isPaneMember(_ id: WindowID, in session: SavedLayoutSession?) -> Bool {
        switch session {
        case let .bento(state): return state.root?.contains(windowID: id) == true
        case let .tabbed(state): return state.windowIDs.contains(id)
        case .manual, nil: return false
        }
    }

    func permits(_ window: WindowSnapshot, observation: NativeDesktopObservation, displays: [DisplaySnapshot]) -> Bool {
        guard displays.contains(where: { $0.id == source.displayID }),
              displays.contains(where: { $0.id == destination.displayID }),
              observation.currentSpace(on: source.displayID) == source.spaceID,
              observation.currentSpace(on: destination.displayID) == destination.spaceID,
              observation.allowsAutomaticLayout(on: source.displayID),
              observation.allowsAutomaticLayout(on: destination.displayID) else { return false }
        let desktop = window.displayID == source.displayID ? source : destination
        return window.displayID == desktop.displayID && observation.windowMembership[window.id] == [desktop.spaceID]
    }
    var reversed: Self { .init(source: destination, destination: source) }
}

/// Apply and Undo carry their following policy into the same revision-checked commit.
enum SavedLayoutFollowingIntent {
    case start(layoutFileID: String, document: SavedLayoutDocument, expandedPreferences: [String: [String]])
    case end

    func make(plan: SavedLayoutApplyPlan, session: LayoutSession) -> FollowedLayout? {
        switch self {
        case let .start(file, document, preferences):
            FollowedLayout.make(layoutFileID: file, document: document, plan: plan,
                                expandedPreferences: preferences, session: session)
        case .end: nil
        }
    }
}

/// One reading of the live desktop. The model builds it; tests supply a fake.
struct SavedLayoutApplySnapshot {
    var observation: NativeDesktopObservation
    var displays: [DisplaySnapshot]
    var windows: [WindowSnapshot]
    var knownWindows: [WindowSnapshot]
    var sessions: [DisplayID: SavedLayoutSession]
    var generation: Int
    var isStable: Bool
    var readyDisplays: Set<DisplayID>
    /// Displays whose automatic writes are paused after an unsafe restore. Apply replaces their layout.
    var suspendedDisplays: Set<DisplayID> = []
    var tabbedPresentation: TabbedStripPresentation = .alwaysVisible
    var requestedTransfers: [WindowID: SavedLayoutRequestedTransfer] = [:]
    var followedLayouts: [DisplayID: FollowedLayout] = [:]
    var sessionOwners: [DisplayID: LayoutSession]? = nil
    var followingIntent: SavedLayoutFollowingIntent = .end
    /// One front-to-back public stack read for this inventory. Unknown ranks remain Int.max.
    var stackingOrder: [TabbedStackEntry]? = nil
    /// A transient session hold forbids forward and recovery writes alike.
    var sessionIsAvailable: @MainActor () -> Bool = { true }
    /// A display change can postpone rollback until after Apply has reported its result.
    var didRecoverDisplay: (@MainActor () -> Void)?
    var isAutomatic = false
    /// Only for Restore: the windows that were on the desktop before it brought any.
    var settledWindows: Set<WindowID>?
    /// Commit a window that keeps another size at its place, instead of undoing the layout.
    var acceptsKeptSizes = false
    var reviewedWorkspaceIDs: Set<WindowID>?
    /// Only for Restore: whether a window with a saved floating place had no room in a pane. The user floated the others.
    var automaticFloats: [WindowID: Bool] = [:]
    /// Only for Undo: the desktop before Apply. A saved session does not have the frames from before Tabbed, or say why a window floats.
    var undoneSession: LayoutSession?
    /// What Adaptive on another display had before Apply took each of these windows from it.
    var adaptiveSources: [WindowID: LayoutSession] = [:]
    var workspaceBindingRevision: UInt64 = 0
    var closedWindowIDs: Set<WindowID> = []

    var frontRanks: [WindowID: Int] {
        var ranks: [WindowID: Int] = [:]
        for (rank, id) in (stackingOrder ?? []).compactMap(\.windowID).enumerated() where ranks[id] == nil { ranks[id] = rank }
        return ranks
    }

    /// Restore puts the saved tab in front, also when the user worked in another window last.
    /// A window that was not saved stays in its pane.
    func keepingSavedTabs(_ settled: Set<WindowID>) -> Self {
        var state = self
        state.stackingOrder = nil
        state.settledWindows = settled
        return state
    }

    /// A window that came for the layout, or with one that did, is not the one that the user worked in.
    func workingIn(_ earlier: Set<WindowID>) -> Self {
        func isEarlier(_ entry: TabbedStackEntry) -> Bool { entry.windowID.map(earlier.contains) == true }
        var state = self
        state.stackingOrder = stackingOrder.map { $0.filter(isEarlier) + $0.filter { !isEarlier($0) } }
        return state
    }
}

private extension SavedLayoutApplySnapshot {
    /// Whether this window went away, so that Apply has nothing to wait for or to bring back.
    func isGone(_ id: WindowID) -> Bool {
        observation.windowMembership[id] == nil && !windows.contains { $0.id == id } && !knownWindows.contains { $0.id == id }
    }

    /// Whether macOS has the window on a desktop that shows, but its app did not answer or its display still settles.
    func canStillAnswer(_ id: WindowID) -> Bool {
        guard let spaces = observation.windowMembership[id], !closedWindowIDs.contains(id),
              let display = observation.currentSpaceByDisplay.first(where: { spaces == [$0.value] })?.key else { return false }
        return !windows.contains { $0.id == id } || !readyDisplays.contains(display)
    }

    /// Apply can show another desktop of a display to get a window there. It goes back before it places the windows.
    /// Until then, a chosen window of the first desktop is only out of sight, so it counts as if that desktop showed.
    func showing(_ chosen: [(window: WindowSnapshot, space: NativeSpaceID)]) -> Self {
        var state = self
        for (window, space) in chosen where observation.windowMembership[window.id] == [space] {
            let display = window.displayID
            guard let shown = observation.currentSpace(on: display), shown != space else { continue }
            if state.observation.currentSpaceByDisplay[display] != space {
                state.observation.currentSpaceByDisplay[display] = space
                state.sessions[display] = nil
                state.suspendedDisplays.remove(display)
                state.readyDisplays.insert(display)
            }
            state.windows.removeAll { $0.id == window.id }
            state.windows.append(window)
        }
        return state
    }
}

/// What the plan sheet shows for one slot. Titles come from live observation and are never saved.
struct SavedLayoutPreviewRow: Identifiable {
    enum Status {
        case matched(WindowSnapshot)
        case severalWindows([WindowSnapshot])
        case empty, onAnotherDesktop, notInstalled, tooLarge

    }
    let slot: SavedLayoutSlot
    let appName: String
    let status: Status
    var sourceDisplayID: DisplayID? = nil
    var eligibleWindowCount = 0
    /// The app that this position gets when Apply brings windows, if it is another one than now.
    var coming: Coming?
    struct Coming: Equatable {
        let bundleID: String
        let name: String
        /// A hidden app or an unread window can suggest a match without proving one.
        enum Source { case here, elsewhere, unconfirmed, newWindow }
        let source: Source
        var isHere: Bool { source == .here }
        var isOpen: Bool { isHere || source == .elsewhere }
        /// The other apps that Apply may try if the expected app supplies no window.
        struct Alternative: Equatable {
            let bundleID: String
            let name: String
        }
        var alternatives: [Alternative] = []
        var text: String {
            switch source {
            case .here: "\(name) is already here"
            case .elsewhere: "\(name) comes to this desktop"
            case .unconfirmed: "\(name) comes here or opens"
            case .newWindow: "\(name) opens"
            }
        }
    }
    var candidates: [WindowSnapshot] = []
    var choiceWindows: [WindowSnapshot] {
        if !candidates.isEmpty { return candidates }
        if case let .severalWindows(windows) = status { return windows }
        return []
    }
    var id: String { slot.id }
}

/// Bind a Dock confirmation to exactly the previewed windows and visible
/// displays. A change during a modal review or the async Apply handoff cancels.
struct SavedLayoutReview {
    let desktop: SavedLayoutDesktop
    let generation: Int
    let document: SavedLayoutDocument
    let plan: SavedLayoutApplyPlan
    let transfers: [WindowID: SavedLayoutRequestedTransfer]
    /// Apply Here can confirm apps instead of exact windows when windows still have to come.
    /// Only the approved bundle IDs, in lowercase, can receive a request to open.
    var gatheringApps: Set<String>?
    /// A flexible confirmation can also name apps to move without permission to open them.
    var bringingApps: Set<String>?
    /// A promise to ask for another window cannot replace a window the user closed.
    var requiredOpenWindows: [String: Int] = [:]
    var workspaceIDs: Set<WindowID>?
    var settled: Set<WindowID> = []
    /// Windows of saved places that do not fit beside the others any more.
    var withoutRoom: Set<WindowID> = []
    /// Windows that macOS gives no desktop. They stay out of a Restore.
    var unknown: Set<WindowID> = []
    /// See `WorkspaceContinuityRecovery.automaticFloats`.
    var automaticFloats: Set<String>?

    /// A Restore also owns its exact frames. In a confirmed layout, the same windows in the
    /// same panes are the same plan, wherever they are now.
    func matches(_ proposed: SavedLayoutApplyPlan,
                 transfers proposedTransfers: [WindowID: SavedLayoutRequestedTransfer]) -> Bool {
        plan.assignments == proposed.assignments && plan.extras == proposed.extras &&
            plan.emptySlots == proposed.emptySlots && transfers == proposedTransfers &&
            (workspaceIDs == nil || plan.placements == proposed.placements && plan.needsSessionUpdate == proposed.needsSessionUpdate)
    }

    /// Whether the user agreed to this window where it is now: one that was on the desktop, or one that comes from
    /// this place. A window can refuse its pane, but that never lets Apply take one that the confirmation did not have.
    func covers(_ window: WindowSnapshot, in observation: NativeDesktopObservation) -> Bool {
        if window.displayID == desktop.displayID {
            return plan.assignments.values.contains(window.id) || plan.extras[window.id] != nil
        }
        guard let source = transfers[window.id]?.source else { return false }
        return source.displayID == window.displayID && source.spaceID == observation.currentSpace(on: window.displayID)
    }
}

private extension SavedLayoutDocument {
    /// The layout with these positions kept empty. Each pane keeps its place, unlike in `removing`.
    func leavingEmpty(_ held: Set<String>) -> Self {
        func emptied(_ node: SavedLayoutNode) -> SavedLayoutNode {
            switch node {
            case let .slot(id) where held.contains(id): .empty
            case let .split(axis, ratios, children): .split(axis: axis, ratios: ratios, children: children.map(emptied))
            case .slot, .group, .empty: node
            }
        }
        var result = self
        result.layout = layout.map(emptied)
        result.slots.removeAll { held.contains($0.id) }
        result.windows.removeAll { held.contains($0.slot) }
        result.floats.removeAll { held.contains($0.slot) }
        for index in groups.indices {
            result.groups[index].slots.removeAll(where: held.contains)
            if groups[index].selected.map(held.contains) == true { result.groups[index].selected = result.groups[index].slots.first }
        }
        return result
    }
}

struct SavedLayoutPreview {
    /// A fallback can move even when every pane has a proposed window.
    struct PossibleMove {
        let bundleID: String
        let name: String
        /// Nil when several displays have a candidate.
        let source: DisplayID?
    }
    var document: SavedLayoutDocument
    var displayID: DisplayID
    var rows: [SavedLayoutPreviewRow]
    /// Set when there is no plan to show.
    var problem: String?
    /// The desktop is still settling. Apply can start, because it waits.
    var isSettling = false
    var workArea: BTRect? = nil
    var plan: SavedLayoutApplyPlan? = nil
    var windows: [WindowSnapshot] = []
    var windowNames: [WindowID: String] = [:]
    var possibleMoves: [PossibleMove] = []
    var promisedWindows: [PromisedWindows] = []
    var review: SavedLayoutReview?

    /// The windows of an app that the confirmation keeps or brings here.
    struct PromisedWindows {
        let bundleID: String
        let name: String
        var count = 0
        /// A pane that gets another window lists this app too, directly or through an App Group.
        var canFillAnotherPane = false
    }
}

/// The panes that name apps, each with its apps, the first choice first.
struct SavedLayoutDemand {
    struct Pane: Equatable {
        let slotID: String
        /// As the layout spells them. Everything else compares in lowercase.
        let apps: [String]
        /// The app of the window that fills it now. Nil when no window of its own apps does.
        var app: String?
    }
    var panes: [Pane]
    /// Nil outside an Apply Here confirmation.
    var gatheringApps: Set<String>?
    var bringingApps: Set<String>?
    var requiredOpenWindows: [String: Int] = [:]
    /// Windows the user chose for specific panes, with their apps in lowercase.
    /// Gathering must leave them for the final placement.
    var reserved: [WindowID: String] = [:]
    var isMet: Bool { panes.allSatisfy { $0.app != nil } }

    /// All apps are in lowercase.
    struct Allocation {
        /// The app of each pane that is empty or gets another app than now.
        var chosen: [String: String] = [:]
        /// How many windows of each app have to come.
        var coming: [String: Int] = [:]
        /// The panes that no window can fill.
        var unfilled: Set<String> = []
    }

    /// Decides which app fills each empty pane. An open window comes before a new one, so a pane with
    /// a second choice leaves the only window of an app to a pane that has no other.
    ///
    /// - Parameters:
    ///   - open: How many windows of an app can still come.
    ///   - canOpen: Whether a new window of the app can fill the pane.
    ///   - transferring: Apps with a window already in the plan, including one chosen for a specific pane.
    func allocation(open: (String) -> Int, canOpen: (String) -> Bool, transferring: Set<String> = []) -> Allocation {
        let apps = panes.map { $0.apps.map { $0.lowercased() } }
        var panes = panes, free: [String: Int] = [:], result = Allocation()
        for app in Set(apps.joined()) { free[app] = open(app) }
        func fill(_ index: Int, trying seen: inout Set<String>) -> Bool {
            if let app = apps[index].first(where: { free[$0, default: 0] > 0 }) {
                free[app, default: 0] -= 1
                result.coming[app, default: 0] += 1
                panes[index].app = app
                return true
            }
            for app in apps[index] where seen.insert(app).inserted {
                guard panes.indices.contains(where: { $0 != index && panes[$0].app == app && fill($0, trying: &seen) }) else { continue }
                panes[index].app = app
                return true
            }
            return false
        }
        func fillEmpty() {
            for index in panes.indices where panes[index].app == nil {
                var seen = Set<String>()
                _ = fill(index, trying: &seen)
            }
        }
        fillEmpty()
        // An app that is closed opens with one window. That is surer than a second window of an app that is open.
        let used = transferring.union(panes.compactMap(\.app)).union(reserved.values)
        for app in Set(apps.joined()) where open(app) == 0 && !used.contains(app) && canOpen(app) { free[app] = 1 }
        fillEmpty()
        for (index, pane) in panes.enumerated() where pane.app == nil || pane.app != self.panes[index].app {
            if pane.app == nil {
                if let app = apps[index].first(where: canOpen) {
                    panes[index].app = app
                    result.coming[app, default: 0] += 1
                } else { result.unfilled.insert(pane.slotID) }
            }
            result.chosen[pane.slotID] = panes[index].app ?? apps[index].first
        }
        return result
    }
}

/// What came of bringing windows for the empty panes.
enum SavedLayoutGathering {
    /// The reason for each slot that still has no window of its own apps, and what else did not work out.
    case ready([String: SavedLayoutApplyIssue], brought: Bool, notes: [SavedLayoutApplyIssue] = [], ifStopped: String? = nil)
    case stopped(String)
    case cancelled
}

/// The windows a Save Current Layout sheet offers for one display's current desktop.
struct SavedLayoutCaptureSetup {
    var displayID: DisplayID
    var session: SavedLayoutSession
    var windows: [SavedLayoutEligibleWindow]
    var workArea: BTRect
    var members: Set<WindowID>
    /// Layout members that have no app identifier or are not eligible. Capture leaves them out.
    var omitted: Int
    var checked: Set<WindowID>
    /// The app of each window here that cannot be saved, because it has no app identifier or is not ready.
    var skipped: [String] = []
    /// The apps with a window here whose identifier a layout cannot hold.
    var unnamed: [String] = []
    /// The apps with a window here that Focus mode minimized and that stayed in the Dock.
    var inDock: [String] = []
}

struct SavedLayoutFeedback {
    var title: String
    var detail: String?
    var kind: ResultPillFeedback.Kind
    var displayID: DisplayID?
    /// True for an Apply result, which offers Undo and Details. False for the result of an Undo.
    var isApply: Bool
    /// True only when this run made an Undo checkpoint. A rolled-back or empty Apply never offers the
    /// Undo of an earlier Apply.
    var offersUndo = false
    /// True for an Apply that BetterTile started when displays connected. Its pill appears on its own display.
    var automatic = false
}

struct SavedLayoutRun {
    typealias Status = SavedLayoutResultPresentation.Status

    var layoutName: String
    /// True only if this run made an Undo checkpoint. Last run shows no Undo otherwise.
    var offersUndo = false
    var date: Date
    var displayID: DisplayID
    var result: SavedLayoutApplyResult
    /// Set when the run never started: the displays were uncertain, or input cancelled the wait.
    var declared: Status?
    var planPresentation: SavedLayoutPlanPresentation? = nil
    var needsSaveForFollowing = false
    /// Non-nil only for refused choice admission. Successful Applies consume their choices.
    var retryChoices: [String: WindowID]? = nil

    var presentation: SavedLayoutResultPresentation {
        var value = result.presentation(layout: layoutName, declared: declared)
        if let planPresentation {
            value.title = planPresentation.alreadyArranged ? SavedLayoutApplyPolicy.settledRepeat(layout: layoutName, arrangedSummary: planPresentation.summary).title : planPresentation.title
            value.summary = planPresentation.summary
            value.pillDetail = ([planPresentation.alreadyArranged ? "Already arranged." : planPresentation.summary]
                + planPresentation.notes).joined(separator: planPresentation.alreadyArranged ? " " : " · ")
            value.message = planPresentation.title
            value.status = .applied
            value.severity = !planPresentation.onlyOversizedWindows && planPresentation.issues.allSatisfy(\.kind.isNote) ? .success : .warning
            value.issues = planPresentation.issues
            if planPresentation.hasNothingToApply {
                value.summary = "no windows arranged"
                value.title = layoutName + " · " + value.summary
                value.message = value.title
                value.pillDetail = planPresentation.issues.map(\.message).joined(separator: " ")
                value.status = .notApplied
                value.severity = .warning
            }
            for (id, detail) in planPresentation.slotDetails {
                if var slot = value.slots[id] {
                    slot.detail = detail
                    if planPresentation.emptySlots.contains(id) { slot.text = "Empty" }
                    value.slots[id] = slot
                }
            }
        }
        if needsSaveForFollowing {
            let notice = "Save this layout to keep following new windows."
            value.issues.append(.init(.other, notice))
            value.pillDetail = [value.pillDetail, notice].filter { !$0.isEmpty }.joined(separator: " ")
        }
        return value
    }
    var status: Status { presentation.status }

}

/// Runtime arrangement only. Focus, selected tabs, observed frames and bookkeeping revisions
/// do not replace an arrangement. Pane identity, topology, preset ratios and membership do.
private struct SavedLayoutUndoStructure: Equatable {
    private indirect enum Tree: Equatable {
        case window(WindowID), empty(UUID), pane(UUID)
        case split(UUID, SplitAxis, [Double], [Tree])
    }
    private let mode: LayoutMode
    private let root: Tree?
    private let members: [UUID: Set<WindowID>]

    init(_ session: SavedLayoutSession) {
        mode = session.mode
        let layout: BentoLayoutState?
        let tabbed: TabbedLayoutState?
        switch session {
        case .manual: layout = nil; tabbed = nil
        case let .bento(value): layout = value; tabbed = nil
        case let .tabbed(value): layout = value.layout; tabbed = value
        }
        func tree(_ node: BentoNode) -> Tree {
            switch node {
            case let .leaf(id):
                if let pane = tabbed?.pane(containing: id) { return .pane(pane.id) }
                return .window(id)
            case let .vacant(id): return tabbed == nil ? .empty(id) : .pane(id)
            case let .partition(partition):
                // A selected tab can temporarily grow its pane without changing the user's preset.
                return .split(partition.id, partition.axis, tabbed?.preferredPaneRatios[partition.id] ?? partition.ratios, partition.children.map(tree))
            }
        }
        root = layout?.root.map(tree)
        members = Dictionary(uniqueKeysWithValues: (tabbed?.panes ?? []).map { ($0.id, Set($0.tabs)) })
    }
}

/// Applies a Saved Layout to one visible desktop. Writes use the coordinator commit seam.
@Observable @MainActor final class SavedLayoutApplier {
    private static let timingLog = Logger(subsystem: "com.lmckarma.BetterTile", category: "SavedLayoutTiming")
    private var timingRun = 0
    enum TimingPhase: String {
        case total, inventory, plan, commit
        case coordinatorFinalOwnership = "failure.coordinator.finalOwnership"
        case modelPlacement = "failure.model.placement"
        case modelPostPlacement = "failure.model.postPlacement"
        case modelPostSettlement = "failure.model.postSettlement"
        case modelFinalValidation = "failure.model.finalValidation"
        case modelSessionCommit = "failure.model.sessionCommit"
        case applierBeforeCommit = "failure.applier.beforeCommit"
        case applierModelCommit = "failure.applier.modelCommit"
        case applierFinalCurrent = "failure.applier.finalCurrent"
        case currentOperation = "failure.current.operation"
        case currentCancelled = "failure.current.cancelled"
        case currentSnapshot = "failure.current.snapshot"
        case currentReadiness = "failure.current.readiness"
        case currentGeneration = "failure.current.generation"
        case currentSpace = "failure.current.space"
        case settlementInterrupted = "failure.settlement.interrupted"
        case settlementSuperseded = "failure.settlement.superseded"
        case settlementWindowRead = "failure.settlement.windowRead"
        case settlementOwnership = "failure.settlement.ownership"
        case settlementOverlap = "failure.settlement.overlap"
        case settlementFrames = "failure.settlement.frames"
        case settlementRetryFailed = "failure.settlement.retryFailed"
        case settlementRetryDegraded = "failure.settlement.retryDegraded"
    }
    /// Fixed codes only. Never pass window, application, or desktop content to this log.
    func recordFailure(_ phase: TimingPhase, run: Int? = nil) {
        timing(run ?? timingRun, 0, phase, 0)
    }
    func recordSettlementFailure(_ cause: WindowCoordinator.SettlementFailure) {
        let phase: TimingPhase = switch cause {
        case .interrupted: .settlementInterrupted
        case .superseded: .settlementSuperseded
        case .windowRead: .settlementWindowRead
        case .ownership: .settlementOwnership
        case .overlap: .settlementOverlap
        case .frames: .settlementFrames
        case .retryFailed: .settlementRetryFailed
        case .retryDegraded: .settlementRetryDegraded
        }
        recordFailure(phase)
    }
    var timing: (Int, Int, TimingPhase, TimeInterval) -> Void = { run, slot, phase, seconds in
        #if DEBUG
        timingLog.debug("run=\(run) slot=\(slot) phase=\(phase.rawValue, privacy: .public) ms=\(seconds * 1000)")
        #endif
    }
    private func record(_ phase: TimingPhase, since start: TimeInterval) {
        timing(timingRun, 0, phase, uptime() - start)
    }
    private func inventory() throws -> SavedLayoutApplySnapshot {
        let start = uptime()
        defer { record(.inventory, since: start) }
        let state = try snapshot()
        updateUndoDesktops(state.observation, displays: state.displays, sessions: state.sessions)
        return state
    }
    var appGroupsStore: AppGroupsStore?
    var prepareAppGroups: () async -> Void = {}
    var isLoadingAppGroups = false
    func appGroupsDidLoad() { isLoadingAppGroups = false; planRevision &+= 1 }
    private(set) var lastPlan: SavedLayoutApplyPlan?
    private var completedPlanPresentation: SavedLayoutPlanPresentation?
    var snapshot: () throws -> SavedLayoutApplySnapshot
    var placementSnapshot: () throws -> SavedLayoutApplySnapshot
    var destinationSnapshot: () throws -> SavedLayoutApplySnapshot
    var commit: @MainActor (SavedLayoutApplyPlan, SavedLayoutDesktop, SavedLayoutApplySnapshot, @escaping () -> Bool) async -> Bool
    /// Undo availability reads only the in-memory identity registry.
    var workspaceBindingsAreCurrent: (Set<WindowID>, UInt64) -> Bool = { _, _ in false }
    var currentDisplayID: () -> DisplayID? = { nil }
    var didFinish: () -> Void = {}
    /// A display absence must not drop a desktop the model still owns,
    /// including a retired desktop that a reconnect can restore. The model
    /// releases this protection when its session store forgets that desktop.
    /// Called once per cleanup; the set reflects the model at that moment.
    var retainedDesktops: () -> Set<SavedLayoutDesktop> = { [] }
    var feedback: (SavedLayoutFeedback) -> Void = { _ in }
    var application: (String) -> ApplicationChoice? = { id in
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).flatMap(ApplicationCatalog.application(at:))
    }
    /// The windows of a running app can be on a desktop that BetterTile has not seen yet.
    var isRunningApplication: (ApplicationChoice) -> Bool = { _ in false }
    var isHiddenApplication: (ApplicationChoice) -> Bool = { _ in false }
    var runningApplicationName: (Int32) -> String? = { NSRunningApplication(processIdentifier: $0)?.localizedName }
    var displayName: (DisplayID, [DisplaySnapshot]) -> String = { savedLayoutDisplayName($0, among: $1) }
    /// Tabbed requests retain their own reservations; Saved Layouts creates none.
    var reservesOtherOwnerWindow: (WindowSnapshot) -> Bool = { _ in false }
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var pause: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// True while the user holds a window or a divider. Apply stops for it.
    var isInteracting: () -> Bool = { false }
    /// A held button can be a window drag that BetterTile does not follow. Apply does not try again then.
    var isPointerDown: () -> Bool = { false }
    /// A command on the target display can arrive as soon as Apply starts: while it gets its windows,
    /// and while it waits for its first plan or for a retry.
    func userActed(on displayID: DisplayID) {
        guard startPending || isGathering || isRunning, appliesSavedLayout else { return }
        newerActions.insert(displayID)
        // Nothing else may open or move for a layout that will not come.
        if hasNewerAction { stopGathering?() }
    }
    private var stopGathering: (() -> Void)?

    /// A newer command can stop desktop preparation as well as the later search for missing windows.
    private func waiting<Value: Sendable>(for work: Task<Value, Never>) async -> Value {
        stopGathering = { work.cancel() }
        defer { stopGathering = nil }
        if hasNewerAction { work.cancel() }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    /// The displays with a command since the start. Apply can learn later which display it is for.
    private var newerActions: Set<DisplayID> = []
    private var hasNewerAction: Bool { applyingDisplay.map(newerActions.contains) == true }

    private func checkForNewerAction(retrying: Bool = false) throws {
        if hasNewerAction { throw SavedLayoutFileError(message: SavedLayoutCommitRefusal.mutationChanged.message) }
        if retrying, isPointerDown() { throw SavedLayoutFileError(message: Self.userMovedWindow) }
    }

    var observesKeyboard = true
    private(set) var slotStatuses: [String: SavedLayoutSlotStatus] = [:]
    private(set) var lastDocument: SavedLayoutDocument?
    private(set) var lastDesktop: SavedLayoutDesktop?
    private(set) var lastRun: SavedLayoutRun?
    @ObservationIgnored private var lastRunUndoID: UUID?
    private(set) var message: String?
    private(set) var isRunning = false
    private(set) var ownedDisplayID: DisplayID?
    /// Apply takes windows from Adaptive on these displays, or Undo returns them. A check there has to wait until the
    /// windows have their place.
    private(set) var sourceDisplayIDs: Set<DisplayID> = []
    private(set) var planRevision = 0
    private var positionContext: SavedLayoutPositionContext?
    private var layoutFileID: String?
    private struct PositionUndo {
        var context: SavedLayoutPositionContext
        var previous: [String: NormalizedRect]
        var recorded: [String: NormalizedRect]
    }
    private var positionUndos: [UUID: PositionUndo] = [:]
    private var operation = 0
    /// A run whose Undo expired can still have left windows out of place.
    private enum Checkpoint { case none, available, expired }
    private var runCheckpoint = Checkpoint.none
    /// The windows that the tries of this run asked to move. An app can answer an earlier try later.
    @ObservationIgnored private var placedWindows: Set<WindowID> = []
    private var silentRun = false
    /// At most one completed result per display waits for this user's session to return.
    private var deferredAutomaticRuns: [DisplayID: SavedLayoutRun] = [:]
    var committedSession: (SavedLayoutDesktop) -> DesktopSessionID? = { _ in nil }
    /// Keeps the tab in front that the plan has there. A layout that BetterTile applies by itself never moves the keyboard.
    var focusPlannedTab: (SavedLayoutSession, SavedLayoutDesktop) -> Void = { _, _ in }
    private struct RememberedAssignments {
        let document: SavedLayoutDocument
        let windows: [String: WindowID]
        let file: URL?
        var owner: DesktopSessionID?
        /// Tabs that are not in the layout, but were in front.
        var extrasInFront: Set<WindowID> = []
    }
    private var rememberedAssignments: [SavedLayoutDesktop: RememberedAssignments] = [:]

    /// A default file is a preference, not evidence of use. Only an exact
    /// following session or the occupants of a committed Apply can own a link.
    func activeLayoutFile(for session: LayoutSession, in observation: NativeDesktopObservation) -> String? {
        guard !session.automaticWritesSuspended, let space = session.nativeSpaceID,
              observation.knownSpacesByDisplay[session.displayID]?.contains(space) == true,
              !observation.fullscreenSpaceIDs.contains(space) else { return nil }
        if let followed = session.followed { return followed.layoutFileID }
        let desktop = SavedLayoutDesktop(displayID: session.displayID, spaceID: space)
        guard let use = rememberedAssignments[desktop], use.owner == session.id,
              use.document.mode == session.mode, !use.windows.isEmpty,
              use.windows.values.allSatisfy({ id in
                  observation.windowMembership[id] == [space] &&
                      (session.mode == .manual || session.windowIDs.contains(id))
              }) else { return nil }
        return use.file?.lastPathComponent
    }

    /// A visible desktop can also contain unrelated windows, especially in
    /// Manual mode. Focus only an occupant of this session's applied layout.
    func activeLayoutWindows(for session: LayoutSession) -> Set<WindowID> {
        if session.followed != nil { return session.windowIDs }
        guard let space = session.nativeSpaceID,
              let use = rememberedAssignments[.init(displayID: session.displayID, spaceID: space)],
              use.owner == session.id else { return [] }
        return Set(use.windows.values)
    }

    /// Desktops in Apply order, oldest first. A reconnect or a restored
    /// desktop can bring a desktop's key back after the model forgot it, so
    /// an absent desktop keeps its state while it is one of the newest
    /// `absentDesktopLimit` absent desktops. A newer absent desktop past that
    /// limit evicts the oldest one, which then returns without remembered
    /// slots or Undo. The limit matches the session store's retired list.
    private var appliedDesktops: [SavedLayoutDesktop] = []
    static let absentDesktopLimit = 32
    private func noteApplied(_ desktop: SavedLayoutDesktop) {
        appliedDesktops.removeAll { $0 == desktop }
        appliedDesktops.append(desktop)
    }
    private var lastRunAutomatic = false
    /// Sizes that apps kept when their pane asked for less. Zero on an axis that was accepted.
    var refusedSizes: [WindowID: BTSize] = [:]
    /// Windows that did not move when the layout asked for it.
    var unmovedWindows: Set<WindowID> = []
    /// Windows whose app reported an error for a write. That can pass, so they get a second try.
    var failedWindows: Set<WindowID> = []
    /// Windows that stayed larger than their place and are not behind another tab.
    var largerWindows: Set<WindowID> = []
    /// The last commit failed for a reason that another try can solve.
    private var canTryAgain = false
    private struct Learned {
        var retrying = false
        var sizes: [WindowID: BTSize] = [:]
        var unmoved: Set<WindowID> = []
        var failed: Set<WindowID> = []
        /// The position of each window in the plan that it refused.
        var refusedSlots: [WindowID: String] = [:]
        var acceptsKeptSizes = false
    }
    private static let tries = 3
    private static let settlingChecks = 30
    /// A model refusal before any mutation keeps the preceding Undo checkpoint.
    var precommitRefusal: SavedLayoutCommitRefusal?
    private(set) var followingFailureCount = 0
    private(set) var followingIssue: String?
    func recordFollowingFailure() {
        followingFailureCount += 1
        followingIssue = "This layout could not keep following new windows."
    }
    private struct UndoRecord {
        let id: UUID
        let desktop: SavedLayoutDesktop
        let document: SavedLayoutDocument
        let fileID: String?
        let layoutURL: URL?
        var frames: [WindowID: BTRect]
        let session: SavedLayoutSession
        let owner: LayoutSession?
        let processes: [WindowID: Int32]
        let workspace: (ids: Set<WindowID>, revision: UInt64)?
        let transfers: [WindowID: SavedLayoutRequestedTransfer]
        /// Adaptive forgets a window that leaves. These are its other desktops before Apply took windows from them.
        let adaptiveSources: [SavedLayoutDesktop: LayoutSession]
        /// Windows that can still go back to these desktops, with their size and binding at the end of the last try.
        var awaitedReturns: [WindowID: (size: BTSize, binding: UInt64)] = [:]
        var committedSessions: [SavedLayoutDesktop: SavedLayoutUndoStructure]
        let plannedSessions: [SavedLayoutDesktop: SavedLayoutUndoStructure]
        /// The apps whose windows Apply brought or opened. They stay after Undo.
        var stays: [String] = []
        var pending = true
        var observedCommit: Set<SavedLayoutDesktop> = []
        var adaptiveSourceByWindow: [WindowID: LayoutSession] { transfers.compactMapValues { adaptiveSources[$0.source] } }
    }
    @ObservationIgnored private var undoSessionCache: [SavedLayoutDesktop: SavedLayoutUndoStructure] = [:]
    private var expiredUndoIDs: Set<UUID> = []
    @ObservationIgnored private var undoRestoration: (id: UUID, sessions: [SavedLayoutDesktop: SavedLayoutUndoStructure])?
    private static let undoNeedsItsDesktop = "The desktop of the last Apply doesn’t show, so nothing was moved."
    static let undoExpired = "The desktop changed after Apply. Undo Apply is no longer available."

    private var undos: [DisplayID: UndoRecord] = [:]
    private var undoDesktops: [DisplayID: NativeSpaceID] = [:]
    private var undoOrder: [DisplayID] = []
    private var lastUndoDisplay: DisplayID? { undoOrder.last { undos[$0] != nil } }
    static let cancelled = "Saved Layout cancelled."
    private static let undoCancelled = "Undo cancelled"
    static let displayIsAway = "The display of this layout is no longer connected."
    static let desktopNotReady = "This desktop cannot be laid out now. Its windows may still be changing."
    private static let leftInPlace = " Some windows stayed where the layout put them. Undo puts them back."
    private static let wentElsewhere = "You went to another desktop, so the layout stopped."
    private static let userMovedWindow = "You moved a window, so the layout stopped."
    private static let applyUndone = "Previous window frames restored."
    private var removeKeyMonitors: (() -> Void)?
    private var startPending = false
    private var handingOffStart = false
    private(set) var isStarting = false
    /// A layout is being placed. The model holds its own layout work back only for this.
    var isPlacing: Bool { isRunning || startPending || isStarting }
    var isApplying: Bool { isPlacing || isGathering }
    var isBusy: Bool { isApplying || isCapturing }
    /// Windows that Focus mode minimized come back for Save Current Layout.
    private(set) var isCapturing = false
    /// Save Current Setup or Restore Setup goes through the desktops now.
    var isHeld: @MainActor () -> Bool = { false }
    /// A new Apply or capture has to wait. An Undo that changed nothing still goes back to the desktop of the user.
    var mustWait: Bool { isBusy || isUndoing || isHeld() }
    /// Waits for the desktop that the user goes to now. Nil when the desktops stand still. The action runs when Escape ends the wait.
    var arrival: @MainActor (DisplayID?, @escaping @MainActor () -> Void) -> Answer? = { _, _ in nil }
    /// Whether the user went on to another desktop has ended. Nil when no desktop moves, or only the running command moves it.
    /// It calls the closure while the user stands on the desktop that they picked. The last call counts.
    var userArrival: @MainActor (DisplayID?, @escaping @MainActor () -> Void) -> (@MainActor () -> Arrival)? = { _, _ in nil }
    /// While the running command moves a desktop: whether another one shows at the end, because the user pressed its keys
    /// before the choice. The answer is nil until then.
    var userOvertakes: @MainActor (DisplayID?) -> (@MainActor () -> Bool?)? = { _ in nil }

    /// Where a request belongs that has to wait. The user can choose it on the way to another desktop. macOS names that
    /// desktop a moment later, and the running command can leave it again before it ends.
    @MainActor final class Place<Value> {
        private(set) var value: Value?
        /// False while the user is on the way.
        var isKnown: Bool { choice != .waiting }
        private var choice = Arrival.ready
        private let settled: @MainActor () -> Arrival
        /// Only the queue reads this, once the preceding command has finished.
        /// The display can have moved again since the choice became known.
        private(set) var waitedAtRelease = false
        var state: Arrival {
            guard choice == .ready else { return choice }
            let result = settled()
            if result == .waiting { waitedAtRelease = true }
            return result
        }
        fileprivate init(_ arrival: (@escaping @MainActor () -> Void) -> (@MainActor () -> Arrival)?, _ overtakes: (@MainActor () -> Bool?)?,
                         pause: @escaping @MainActor () async -> Void, settled: @escaping @MainActor () -> Arrival,
                         read: @escaping @MainActor () -> Value?) {
            self.settled = settled
            if let check = arrival({ [weak self] in self?.value = read() }) {
                choice = .waiting
                Task { [weak self] in
                    while self != nil {
                        let result = check()
                        if result != .waiting {
                            self?.choice = result
                            return
                        }
                        await pause()
                    }
                }
                return
            }
            value = read()
            guard let overtakes else { return }
            choice = .waiting
            Task { [weak self] in
                while self != nil {
                    if let answer = overtakes() {
                        if answer { self?.value = read() }
                        self?.choice = .ready
                        return
                    }
                    await pause()
                }
            }
        }
        func answer(_ dropped: @escaping @MainActor () -> Void) -> Answer {
            .init(check: { self.state }, dropped: dropped)
        }
    }
    /// Start observing only when the queue is free. The command already has
    /// a destination, so this check never replaces it with the visible one.
    private func whenSettled(on display: DisplayID?) -> @MainActor () -> Arrival {
        var pending: Answer?
        return { [weak self] in
            guard let self else { return .unavailable }
            if pending == nil { pending = arrival(display, {}) }
            return pending?.check() ?? .ready
        }
    }
    /// - Parameter display: Nil for any display.
    func place<Value>(on display: DisplayID?, _ read: @escaping @MainActor () -> Value?) -> Place<Value> {
        .init({ userArrival(display, $0) }, userOvertakes(display), pause: { [pause] in try? await pause(.milliseconds(100)) },
              settled: whenSettled(on: display), read: read)
    }
    func place(on display: DisplayID) -> Place<SavedLayoutDesktop> { place(on: display) { [weak self] in self?.destination(display) } }
    /// The desktop for an Apply that has to wait. While a command goes through the desktops, it is the one where that command began.
    var destination: @MainActor (DisplayID) -> SavedLayoutDesktop? = { _ in nil }
    /// Names a window that Escape left on a desktop on the way.
    var takeLostWindow: @MainActor () -> String? = { nil }
    /// Apply finds the desktop beside a full-screen app when it starts.
    var isInFullScreen: @MainActor (DisplayID) -> Bool = { _ in true }
    /// An Apply that waits must know its desktop. Otherwise it would arrange the one that shows later.
    func canWait(for desktop: SavedLayoutDesktop?, on display: DisplayID) -> Bool { desktop != nil || isInFullScreen(display) }
    func refuseToWait(on display: DisplayID) { refuse(Self.desktopNotReady, on: display) }
    func refuse(_ reason: String, on display: DisplayID?) {
        message = reason
        feedback(.init(title: "Couldn’t apply the layout", detail: reason, kind: .failure, displayID: display, isApply: false))
    }

    /// Goes to the desktop of an Undo, or of a capture that had to wait. Throws the reason when it does not show.
    var goTo: (@MainActor (SavedLayoutDesktop, _ isHome: Bool) async throws -> Void)?
    /// Goes back after a cancelled capture or an Undo that changed nothing. It leaves Focus mode there as it is.
    var goBack: @MainActor (SavedLayoutDesktop) async -> Void = { _ in }

    /// A later Apply must wait until Save has read the windows that Focus mode brings back.
    /// - Parameters:
    ///   - desktop: The desktop that a capture belongs to. Nil for the one that shows.
    ///   - comesBack: The user went on to another desktop after the choice, and the capture ends there.
    func captureAfterFocus(on display: DisplayID, at desktop: SavedLayoutDesktop? = nil, comesBack: Bool = false,
                           refused: @escaping @MainActor (any Error) -> Void, _ capture: @escaping @MainActor () -> Void) {
        whenIdle(.capture, named: "Save Current Layout") { [weak self] _ in
            guard let self else { return }
            isCapturing = true
            operation &+= 1
            task = Task {
                let there = comesBack ? shown(on: display) : nil
                do {
                    try Task.checkCancellation()
                    if let desktop { try await goTo?(desktop, !comesBack) }
                    try Task.checkCancellation()
                    await endFocusMode(display)
                    // Focus restoration can finish after Escape. A cancelled capture must never write the layout.
                    try Task.checkCancellation()
                    capture()
                } catch { refused(Task.isCancelled ? CancellationError() : error) }
                removeMonitors()
                if let there, let desktop, there != desktop, shows(desktop) {
                    if Task.isCancelled { await goBack(there) }
                    else { try? await goTo?(there, false) }
                }
                isCapturing = false
                runNextAction()
            }
            installMonitors()
        }
    }
    /// Windows are on their way to the desktop of an Apply that the user started.
    private(set) var isGathering = false
    /// Counts the panes that would get no window of their apps. Nil when the desktop is not ready.
    typealias Count = @MainActor () async -> SavedLayoutDemand?
    /// Brings windows for those panes. It counts again after a wait, because a window can come by itself.
    var gather: (@MainActor (SavedLayoutDesktop, @escaping Count) async -> SavedLayoutGathering)?
    /// Leaves a full-screen app and ends Focus mode. The caller can name the desktop, as the Desktop Bar does.
    /// - Returns: The desktop that gets the layout, also when the user goes to another one meanwhile. The
    ///   gathering is nil when that desktop is ready, and otherwise says why not.
    var prepareDesktop: @MainActor (DisplayID?, SavedLayoutDesktop?) async -> (desktop: SavedLayoutDesktop?, problem: SavedLayoutGathering?) = { ($1, nil) }
    /// An automatic Apply gets nothing from other desktops, but it brings back what Focus mode minimized on its own.
    var endFocusMode: @MainActor (DisplayID) async -> Void = { _ in }
    /// The apps with a window that did not come back then.
    var focusAppsInDock: @MainActor (DisplayID) -> [String] = { _ in [] }
    private var task: Task<Void, Never>?

    init(snapshot: @escaping () throws -> SavedLayoutApplySnapshot,
         commit: @escaping @MainActor (SavedLayoutApplyPlan, SavedLayoutDesktop, SavedLayoutApplySnapshot, @escaping () -> Bool) async -> Bool) {
        self.snapshot = snapshot; placementSnapshot = snapshot; destinationSnapshot = snapshot; self.commit = commit
    }
    var canUndo: Bool { !isBusy && hasCurrentUndo(on: nil) }
    var hasUndo: Bool { !undos.isEmpty }
    var tracksUndoSessions: Bool { undos.values.contains { !expiredUndoIDs.contains($0.id) } }
    func canUndo(on displayID: DisplayID) -> Bool { !isBusy && hasCurrentUndo(on: displayID) }
    /// Also while a capture runs. The Undo then waits for its end.
    /// - Parameter displayID: Nil for any display.
    func hasCurrentUndo(on displayID: DisplayID?) -> Bool {
        undos.contains { (displayID == nil || $0.key == displayID) && !undoSessionChanged($0.value) }
    }
    /// Restore Setup changes many desktops, so it leaves no Undo for the last one of them.
    func forgetWorkspaceUndo(on display: DisplayID) {
        guard undos[display]?.workspace != nil else { return }
        undos[display] = nil
        undoOrder.removeAll { $0 == display }
    }
    /// Retired desktops cannot reuse an Apply checkpoint from the old screen.
    func invalidateUndo(involving windowIDs: Set<WindowID>, desktop: SavedLayoutDesktop?) {
        for undo in undos.values where !windowIDs.isDisjoint(with: undo.frames.keys)
            || desktop.map({ undo.committedSessions[$0] != nil }) == true {
            // Display recovery can discover a replacement after the interrupted run was published.
            if expiredUndoIDs.insert(undo.id).inserted, !undo.pending, lastRun?.result.placed == 0 {
                withdrawUndo(for: undo, recovered: false)
            }
        }
    }

    var lastLayoutURL: URL? { positionContext?.layoutURL }
    /// Apply inventories and model events refresh this cache. Rendering performs no system reads.
    func updateUndoDesktops(_ observation: NativeDesktopObservation?, displays: [DisplaySnapshot], sessions: [DisplayID: SavedLayoutSession]? = nil) {
        updateUndoDesktops(observation, connected: Set(displays.lazy.map(\.id)), sessions: sessions)
    }

    func updateUndoDesktops(_ observation: NativeDesktopObservation?, connected: Set<DisplayID>,
                            sessions: [DisplayID: SavedLayoutSession]? = nil) {
        undoDesktops = observation?.currentSpaceByDisplay.filter { connected.contains($0.key) } ?? [:]
        // With no desktop state at all, every step below changes nothing, so
        // skip building the model's desktop set.
        let hasDesktopState = !(appliedDesktops.isEmpty && rememberedAssignments.isEmpty && undos.isEmpty
            && undoOrder.isEmpty && undoSessionCache.isEmpty && expiredUndoIDs.isEmpty && positionUndos.isEmpty)
        if let observation, !isBusy, undoRestoration == nil, hasDesktopState {
            // Missing observations are not proof that a desktop disappeared.
            // Keep inactive, existing Spaces, desktops the model still owns,
            // the newest absent desktops and every in-flight checkpoint.
            let modelDesktops = retainedDesktops()
            var ownership: [SavedLayoutDesktop: Bool] = [:]
            func owned(_ desktop: SavedLayoutDesktop) -> Bool {
                if let known = ownership[desktop] { return known }
                let value = (connected.contains(desktop.displayID)
                    && observation.knownSpacesByDisplay[desktop.displayID]?.contains(desktop.spaceID) != false)
                    || modelDesktops.contains(desktop)
                ownership[desktop] = value
                return value
            }
            let recentAbsent = Set(appliedDesktops.filter { !owned($0) }.suffix(Self.absentDesktopLimit))
            func retained(_ desktop: SavedLayoutDesktop) -> Bool { owned(desktop) || recentAbsent.contains(desktop) }
            appliedDesktops.removeAll { !retained($0) }
            for desktop in rememberedAssignments.keys.filter({ !retained($0) }) {
                rememberedAssignments.removeValue(forKey: desktop)
            }
            for display in undos.keys.filter({ undos[$0].map { !retained($0.desktop) } == true }) {
                undos.removeValue(forKey: display)
            }
            if undoOrder.contains(where: { undos[$0] == nil }) { undoOrder.removeAll { undos[$0] == nil } }
            let checkpoints = Set(undos.values.map(\.id))
            for id in expiredUndoIDs.subtracting(checkpoints) { expiredUndoIDs.remove(id) }
            for id in positionUndos.keys.filter({ !checkpoints.contains($0) }) { positionUndos.removeValue(forKey: id) }
            for desktop in undoSessionCache.keys.filter({ !retained($0) })
                where !undos.values.contains(where: { $0.committedSessions[desktop] != nil }) {
                undoSessionCache.removeValue(forKey: desktop)
            }
        }
        if let sessions { updateUndoSessions(sessions, desktops: undoDesktops) }
    }

    /// Model store changes call this with cached session values. Rendering never inventories windows.
    func updateUndoSessions(_ sessions: [DisplayID: SavedLayoutSession], desktops: [DisplayID: NativeSpaceID] = [:]) {
        let spaces = undoDesktops.merging(desktops) { _, new in new }
        for (display, space) in spaces {
            undoSessionCache[.init(displayID: display, spaceID: space)] = .init(sessions[display] ?? .manual)
        }
        checkUndoSessions()
        let retained = Set(undos.values.flatMap { $0.committedSessions.keys })
            .union(spaces.map { SavedLayoutDesktop(displayID: $0.key, spaceID: $0.value) })
        undoSessionCache = undoSessionCache.filter { retained.contains($0.key) }
    }

    private func checkUndoSessions() {
        for (display, var undo) in undos where !expiredUndoIDs.contains(undo.id) {
            let observed = undo.observedCommit
            for (desktop, committed) in undo.committedSessions {
                guard let latest = undoSessionCache[desktop] else { continue }
                if undoRestoration?.id == undo.id, latest == undoRestoration?.sessions[desktop] { continue }
                if undo.pending {
                    // Mode activation can publish an intermediate tree before Apply installs its target.
                    // Once the committed target has appeared, a later change must still expire Undo.
                    if latest == undo.plannedSessions[desktop] { undo.observedCommit.insert(desktop) }
                    else if undo.observedCommit.contains(desktop) { expiredUndoIDs.insert(undo.id) }
                } else if latest != committed { expiredUndoIDs.insert(undo.id) }
            }
            if undo.observedCommit != observed { undos[display] = undo }
        }
    }

    private func undoBindingsAreCurrent(_ undo: UndoRecord) -> Bool {
        guard let workspace = undo.workspace else { return true }
        return workspaceBindingsAreCurrent(workspace.ids, workspace.revision)
    }

    private func undoSessionChanged(_ undo: UndoRecord) -> Bool {
        expiredUndoIDs.contains(undo.id) || !undoBindingsAreCurrent(undo) || undo.committedSessions.contains { desktop, expected in
            undoSessionCache[desktop].map { $0 != expected } == true
        }
    }

    /// The windows that an earlier try already returned to another display, and their desktops there.
    /// Only the original frame on the original desktop counts. Any other place can be a choice of the user.
    private func returnedTransfers(of undo: UndoRecord, in state: SavedLayoutApplySnapshot) throws -> [WindowID: SavedLayoutDesktop] {
        try undo.transfers.mapValues(\.source).filter { id, source in
            guard let original = undo.frames[id], let window = state.windows.first(where: { $0.id == id }),
                  window.processIdentifier == undo.processes[id], window.displayID == source.displayID,
                  state.observation.currentSpace(on: source.displayID) == source.spaceID,
                  state.observation.windowMembership[id] == [source.spaceID] else { return false }
            guard window.frame.approximatelyEquals(original, tolerance: 2) else {
                throw SavedLayoutFileError(message: "\(windowApplicationName(window)) is back on its display at a different size or position. Nothing was moved.")
            }
            return true
        }
    }

    /// Undo or a stopped Apply did not put every window back. An app can still answer after that.
    private func awaitReturns(for key: DisplayID, asOf now: SavedLayoutApplySnapshot?) {
        guard let now, let sources = undos[key]?.adaptiveSourceByWindow, !sources.isEmpty else { return }
        undos[key]?.awaitedReturns = now.windows.reduce(into: [:]) { result, window in
            if sources[window.id] != nil { result[window.id] = (window.frame.size, now.workspaceBindingRevision) }
        }
    }

    /// The windows that came back to this desktop after Undo or a stopped Apply ended, and what Adaptive had before.
    /// Any other place, a replaced window or an expired Undo makes it a new window. An app can set the size a little later.
    func lateReturns(to desktop: SavedLayoutDesktop, among windows: [WindowSnapshot],
                     observation: NativeDesktopObservation?) -> [WindowID: LayoutSession] {
        undos.values.reduce(into: [:]) { result, undo in
            guard !undo.awaitedReturns.isEmpty, let earlier = undo.adaptiveSources[desktop], !undoSessionChanged(undo) else { return }
            for window in windows {
                guard let awaited = undo.awaitedReturns[window.id], undo.transfers[window.id]?.source == desktop,
                      observation?.windowMembership[window.id] == [desktop.spaceID],
                      let original = undo.frames[window.id], window.processIdentifier == undo.processes[window.id],
                      workspaceBindingsAreCurrent([window.id], awaited.binding),
                      [original.size, awaited.size].contains(where: {
                          window.frame.approximatelyEquals(.init(origin: original.origin, size: $0), tolerance: 2)
                      }) else { continue }
                result[window.id] = earlier
            }
        }
    }
    /// Adaptive knows these windows on this desktop now. The next time they come, they are new.
    func endLateReturns(to desktop: SavedLayoutDesktop, of ids: Set<WindowID>) {
        for (key, undo) in undos where undo.awaitedReturns.keys.contains(where: { ids.contains($0) && undo.transfers[$0]?.source == desktop }) {
            undos[key]?.awaitedReturns = undo.awaitedReturns.filter { !ids.contains($0.key) }
        }
    }

    /// The commit checks only the windows that it moves. A replacement of a returned one ends Undo too.
    private func returnedBindingsAreCurrent(_ ids: Set<WindowID>, asOf revision: UInt64) -> Bool {
        let changed = ids.filter { !workspaceBindingsAreCurrent([$0], revision) }
        if !changed.isEmpty { invalidateUndo(involving: changed, desktop: nil) }
        return changed.isEmpty
    }

    /// Why the user cannot choose Undo. BetterTile goes to its desktop by itself.
    private func undoProblem(_ undo: UndoRecord) -> String? {
        goTo == nil ? undoRefusal(undo) : undoSessionChanged(undo) ? Self.undoExpired : nil
    }

    private func undoRefusal(_ undo: UndoRecord) -> String? {
        if expiredUndoIDs.contains(undo.id) || !undoBindingsAreCurrent(undo) { return Self.undoExpired }
        for (desktop, expected) in undo.committedSessions {
            guard undoDesktops[desktop.displayID] == desktop.spaceID else {
                return Self.undoNeedsItsDesktop
            }
            if undoSessionCache[desktop] != expected { return Self.undoExpired }
        }
        return nil
    }

    @discardableResult private func finishUndoCheckpoint(_ id: UUID, on display: DisplayID, didCommit: Bool) -> SavedLayoutApplySnapshot? {
        defer { expiredUndoIDs.formIntersection(Set(undos.values.map(\.id))) }
        guard var undo = undos[display], undo.id == id else { checkUndoSessions(); return nil }
        let latest = try? snapshot()
        if let latest {
            updateUndoDesktops(latest.observation, displays: latest.displays, sessions: latest.sessions)
            undo = undos[display] ?? undo
            for desktop in undo.committedSessions.keys where latest.observation.currentSpace(on: desktop.displayID) == desktop.spaceID {
                undo.committedSessions[desktop] = .init(latest.sessions[desktop.displayID] ?? .manual)
            }
        } else { undo.committedSessions = undo.plannedSessions }
        if !undoBindingsAreCurrent(undo) { expiredUndoIDs.insert(id) }
        undo.pending = false
        undos[display] = undo
        if didCommit {
            let touched = Set(undo.committedSessions.keys)
            for other in undos.values where other.id != id && !touched.isDisjoint(with: other.committedSessions.keys) {
                expiredUndoIDs.insert(other.id)
            }
        }
        if latest != nil { checkUndoSessions() }
        // The model can invalidate an ordinary Apply's checkpoint during a write or its rollback.
        if expiredUndoIDs.contains(id) { runCheckpoint = .expired; canTryAgain = false }
        return latest
    }
    /// A successful recovery write can still leave a window behind. Retire only
    /// this attempt's Undo, after checking every original frame and its owner.
    private func finishDisplayRollback(_ id: UUID, on desktop: SavedLayoutDesktop, original: BTRect,
                                       earlier: (UndoRecord, PositionUndo?)?, order: [DisplayID]) {
        let display = desktop.displayID
        guard let undo = undos[display], undo.id == id, !undo.pending,
              let now = try? snapshot(), now.observation.currentSpace(on: display) == desktop.spaceID,
              (now.sessions[display] ?? .manual) == undo.session,
              let screen = now.displays.first(where: { $0.id == display }), screen.frame.size == original.size else { return }
        // A second display can become the main one while the layout is interrupted.
        let dx = screen.frame.minX - original.minX, dy = screen.frame.minY - original.minY
        for (key, frame) in undo.frames {
            guard let window = now.windows.first(where: { $0.id == key }), window.displayID == display,
                  window.processIdentifier == undo.processes[key],
                  window.frame.approximatelyEquals(frame.offsetBy(dx: dx, dy: dy), tolerance: 2) else { return }
        }
        undos[display] = nil
        undoOrder.removeAll { $0 == display }
        expiredUndoIDs.remove(id)
        positionUndos[id] = nil
        // The earlier checkpoint stores absolute coordinates.
        if screen.frame == original, let (previous, positions) = earlier, !undoSessionChanged(previous) {
            undos[display] = previous
            positionUndos[previous.id] = positions
            let index = order.firstIndex(of: display) ?? 0
            undoOrder.insert(display, at: min(index, undoOrder.count))
        }
        withdrawUndo(for: undo, recovered: true)
    }

    private func withdrawUndo(for undo: UndoRecord, recovered: Bool) {
        guard lastRunUndoID == undo.id, var run = lastRun else { return }
        lastRunUndoID = nil
        run.offersUndo = false
        for i in run.result.issues.indices where run.result.issues[i].message.hasSuffix(Self.leftInPlace) {
            run.result.issues[i].message.removeLast(Self.leftInPlace.count)
            if !recovered { run.result.issues[i].message += " " + SavedLayoutCommitRefusal.windowsChanged.message }
        }
        run.result.recordSlots(undo.document.slots.map(\.id))
        if !isBusy { updateSlotStatuses(run.result, presentation: run.planPresentation) }
        lastRun = run
        if deferredAutomaticRuns[run.displayID]?.date == run.date { deferredAutomaticRuns[run.displayID] = recovered ? nil : run }
        if !isBusy && !silentRun { publishCurrentRun() }
        else { planRevision &+= 1 }
    }

    /// A settled repeat owns no new checkpoint, but can still expose its earlier Apply's Undo.
    func canUndo(_ run: SavedLayoutRun) -> Bool {
        guard !isBusy, run.date == lastRun?.date,
              let undo = undos[run.displayID], undo.document == lastDocument,
              undo.fileID == layoutFileID, undo.layoutURL == lastLayoutURL,
              undo.desktop == lastDesktop,
              goTo != nil || undoDesktops[run.displayID] == undo.desktop.spaceID else { return false }
        return undoProblem(undo) == nil
    }
    func undoUnavailableReason(_ run: SavedLayoutRun) -> String? {
        guard !isBusy, run.date == lastRun?.date, let undo = undos[run.displayID],
              undo.document == lastDocument, undo.fileID == layoutFileID, undo.layoutURL == lastLayoutURL else { return nil }
        return undoProblem(undo)
    }
    /// Runs `action` when the current Apply, Undo, Save Current Setup or Restore Setup ends. The newest request wins, and Escape drops it.
    /// - Parameter name: What the progress of the running command names as the next step.
    /// - Parameter answer: What else has to end first. The request keeps its place in the queue meanwhile.
    /// - Parameter action: Receives false if macOS never confirmed the destination. No window or file may change then.
    func whenIdle(_ request: Request, named name: String, after answer: Answer? = nil,
                  _ action: @escaping @MainActor (_ arrived: Bool) -> Void) {
        nextAction = (request, name, answer, action)
        runNextAction()
        if nextAction != nil { didQueue() }
    }
    /// A request waits now.
    var didQueue: @MainActor () -> Void = {}
    func dropNextAction() { nextAction = nil }
    /// Escape ended the running Apply and the request that waits. The user can choose the same layout again.
    func forgetChoice() { (nextAction, chosenLayout) = (nil, nil) }
    enum Request { case apply, capture, undo, setup }
    /// A timeout while a desktop still moves is not permission to use the one that is leaving.
    enum Arrival { case waiting, ready, unavailable }
    static let unconfirmedDesktop = "macOS couldn’t confirm the desktop. Wait for the switch to finish and try again."
    struct Answer {
        let check: @MainActor () -> Arrival, dropped: @MainActor () -> Void
        /// The desktop that the user picked on the way. They can already be on the next one. Nil when macOS names none.
        var desktop: @MainActor () -> SavedLayoutDesktop? = { nil }
    }
    private var nextAction: (request: Request, name: String, answer: Answer?, run: @MainActor (Bool) -> Void)?
    private var looksAgain = false
    /// Watches for Escape while no Apply runs. Returns the call that stops watching.
    var watchEscape: @MainActor (@escaping @MainActor () -> Void) -> () -> Void = { _ in {} }
    /// What the user asked for and what still waits.
    var waitingRequest: Request? { nextAction?.request }
    var waitingName: String? { nextAction?.name }
    func runNextAction() {
        guard !mustWait, let action = nextAction else { return }
        let state = action.answer?.check() ?? .ready
        guard state != .waiting else {
            guard !looksAgain else { return }
            looksAgain = true
            let stopWatching = !observesKeyboard ? {} : watchEscape { [weak self] in
                guard let self, !mustWait, let answer = nextAction?.answer else { return }
                nextAction = nil
                answer.dropped()
            }
            Task {
                while !mustWait, nextAction?.answer?.check() == .waiting { try? await pause(.milliseconds(100)) }
                stopWatching()
                looksAgain = false
                runNextAction()
            }
            return
        }
        nextAction = nil
        action.run(state == .ready)
    }
    func cancel() {
        operation &+= 1
        task?.cancel()
        chosenLayout = nil
        message = Self.cancelled
    }
    /// macOS tells a little late that a desktop changed, and not on which display. The command that the user chose can
    /// already run then. It goes on while its desktops show, and reads the windows again.
    func desktopDidChange() {
        // Gathering changes the desktop itself. An idle switch leaves the last result alone.
        guard !isGathering, isRunning || startPending || isUndoing else { return }
        var desktops: [SavedLayoutDesktop] = []
        if let startedUndo { desktops = undos.values.first { $0.id == startedUndo }.map { Array($0.committedSessions.keys) } ?? [] }
        else if let desktop = chosenLayout.flatMap({ $0.desktop ?? (isRunning ? lastDesktop : nil) }) { desktops = [desktop] }
        let live = desktops.isEmpty ? nil : try? destinationSnapshot().observation
        guard let live, desktops.allSatisfy({ live.currentSpace(on: $0.displayID) == $0.spaceID }) else { return cancel() }
        lateNotices += 1
    }
    private var lateNotices = 0
    /// Stops a Saved Layout that is being applied. A workspace that is being
    /// restored and an Undo use the same steps, and both go on.
    func cancelSavedLayout() {
        if waitingRequest == .apply || waitingRequest == .capture { nextAction = nil }
        if isApplying, appliesSavedLayout { cancel() }
    }
    /// A workspace restore or an Undo that calls `didFinish` when it ends.
    var isRestoring: Bool { (isRunning || startPending) && !appliesSavedLayout }
    /// The layout that the user chose and that is being applied. Escape ends it before its last step is over.
    private var chosenLayout: (document: SavedLayoutDocument, displayID: DisplayID?, desktop: SavedLayoutDesktop?)?
    /// - Parameter desktop: Nil when macOS does not tell which one shows, as beside a full-screen app.
    func isApplying(_ document: SavedLayoutDocument, on display: DisplayID, desktop: SavedLayoutDesktop? = nil) -> Bool {
        // Once a snap has stopped this Apply, choosing the same layout again asks for a fresh run.
        guard isApplying, !newerActions.contains(display), let chosenLayout, chosenLayout.document == document,
              chosenLayout.displayID == display else { return false }
        return desktop == nil || chosenLayout.desktop == nil || chosenLayout.desktop == desktop
    }
    /// A second request can still be on the way to a different desktop.
    func applyingDesktop(for document: SavedLayoutDocument, on display: DisplayID) -> SavedLayoutDesktop? {
        isApplying(document, on: display) ? chosenLayout?.desktop : nil
    }
    private var appliesSavedLayout = false
    /// The layout that is being applied, from the choice on. `lastDocument` follows only when its run knows the desktop.
    var applyingDocument: SavedLayoutDocument? { isApplying && !isUndoing ? chosenLayout?.document ?? lastDocument : nil }
    func stop() { nextAction = nil; cancel(); removeMonitors(); discardDeferredAutomaticResults() }

    private func installMonitors() {
        guard observesKeyboard else { return }
        let token = operation
        removeKeyMonitors = observeKeyDown { [weak self] keyCode in
            if let self, self.operation == token, keyCode == 53 { self.nextAction = nil; self.cancel() }
        }
    }

    /// Watches key-downs while an Apply runs and returns the call that stops watching. It reads only the key code.
    /// AppKit calls a process's local monitors in an unspecified order, and any monitor that consumes Escape
    /// starves the others. Tests replace this to deliver Escape without depending on that order.
    var observeKeyDown: (@escaping @MainActor (UInt16) -> Void) -> () -> Void = { handler in
        let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            MainActor.assumeIsolated { handler(keyCode) }
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            // AppKit invokes both monitor kinds on the main thread. Do not queue
            // cancellation behind the transaction that the key is meant to stop.
            MainActor.assumeIsolated { handler(keyCode) }
        }
        return {
            if let local { NSEvent.removeMonitor(local) }
            if let global { NSEvent.removeMonitor(global) }
        }
    }

    private func removeMonitors() {
        removeKeyMonitors?()
        removeKeyMonitors = nil
    }

    static let fileChanged = "The saved layout changed, so nothing was moved."
    static let reviewChanged = "The windows changed after you confirmed, so nothing was moved."
    static let applyingBusy = "A layout is being applied now."

    /// - Parameter isHandoff: Apply already started. A command since then still counts.
    private func begin(isHandoff: Bool = false) -> Int? {
        guard !isRunning else { message = Self.applyingBusy; return nil }
        if !isHandoff { newerActions = [] }
        isRunning = true; operation &+= 1
        installMonitors()
        return operation
    }
    private func end() {
        ownedDisplayID = nil; sourceDisplayIDs = []; isRunning = false; chosenLayout = nil; newerActions = []
        planRevision &+= 1
        removeMonitors(); didFinish()
        runNextAction()
    }

    /// - Parameter holding: Windows that must also stay on these other desktops.
    private func current(_ token: Int, desktop: SavedLayoutDesktop, generation: Int? = nil, requiringReady: Bool = true,
                         holding: [WindowID: SavedLayoutDesktop] = [:]) -> Bool {
        guard token == operation else { recordFailure(.currentOperation, run: token); return false }
        guard !Task.isCancelled else { recordFailure(.currentCancelled, run: token); return false }
        guard let state = try? destinationSnapshot() else { recordFailure(.currentSnapshot, run: token); return false }
        guard !requiringReady || (state.isStable && state.readyDisplays.contains(desktop.displayID)) else {
            recordFailure(.currentReadiness, run: token); return false
        }
        guard generation == nil || generation == state.generation else {
            recordFailure(.currentGeneration, run: token); return false
        }
        guard state.observation.currentSpace(on: desktop.displayID) == desktop.spaceID,
              holding.allSatisfy({ state.observation.windowMembership[$0] == [$1.spaceID] }) else {
            recordFailure(.currentSpace, run: token); return false
        }
        updateUndoDesktops(state.observation, displays: state.displays, sessions: state.sessions)
        return true
    }

    private func commitValidated(_ plan: SavedLayoutApplyPlan, _ desktop: SavedLayoutDesktop,
                                 _ state: SavedLayoutApplySnapshot, _ isCurrent: @escaping () -> Bool) async -> Bool {
        guard isCurrent() else { recordFailure(.applierBeforeCommit); return false }
        guard await commit(plan, desktop, state, isCurrent) else { recordFailure(.applierModelCommit); return false }
        guard isCurrent() else { recordFailure(.applierFinalCurrent); return false }
        return true
    }

    @discardableResult
    private func validateDestination(_ token: Int, desktop: SavedLayoutDesktop, generation: Int) throws -> SavedLayoutApplySnapshot {
        guard token == operation, !Task.isCancelled else { throw CancellationError() }
        let state = try destinationSnapshot()
        guard state.observation.currentSpace(on: desktop.displayID) == desktop.spaceID else {
            throw SavedLayoutFileError(message: Self.wentElsewhere)
        }
        guard state.generation == generation else {
            throw SavedLayoutShortDelay(message: "The desktop kept changing, so the layout stopped.")
        }
        return state
    }

    private func desktop(on displayID: DisplayID?, in state: SavedLayoutApplySnapshot) throws -> SavedLayoutDesktop {
        let target = displayID ?? SavedLayoutTarget.resolve(current: currentDisplayID(), displays: state.displays)
        guard let target, state.displays.contains(where: { $0.id == target }),
              let space = state.observation.currentSpace(on: target) else {
            throw SavedLayoutFileError(message: "The current desktop could not be identified.")
        }
        return SavedLayoutDesktop(displayID: target, spaceID: space)
    }

    private func eligible(_ state: SavedLayoutApplySnapshot, on desktop: SavedLayoutDesktop,
                          excluding: Set<WindowID> = []) -> [SavedLayoutEligibleWindow] {
        let ranks = state.frontRanks
        return state.windows.filter { window in
            (window.displayID == desktop.displayID || state.requestedTransfers[window.id]?.destination == desktop)
                && window.isEligible && !window.isFloating
                && !excluding.contains(window.id)
                && !reservesOtherOwnerWindow(window)
                && (state.requestedTransfers[window.id].map { $0.permits(window, observation: state.observation, displays: state.displays) }
                    ?? (state.observation.windowMembership[window.id].map { $0.isEmpty || $0 == [desktop.spaceID] } != false))
        }.compactMap { window in
            window.bundleIdentifier.map { SavedLayoutEligibleWindow(id: window.id, bundleID: $0,
                frame: window.frame, constraints: window.constraints, frontRank: ranks[window.id] ?? .max) }
        }
    }

    private struct ExistingPlan {
        var plan: SavedLayoutApplyPlan
        var windows: [SavedLayoutEligibleWindow]
        var localIDs: Set<WindowID>
        var transfers: [WindowID: SavedLayoutRequestedTransfer]
        /// Every window of another display that the user can choose for a pane. The plan moves only the ones in `transfers`.
        var sources: [SavedLayoutEligibleWindow]
        var counts: [WindowID: Int]
    }

    /// Preview and Apply share this read-only planning path, including local-first reuse and all
    /// foreign-window exclusions. Proposed transfers here are values, never guards or reservations.
    private func existingPlan(_ document: SavedLayoutDocument, in state: SavedLayoutApplySnapshot,
                              on desktop: SavedLayoutDesktop, workArea: BTRect,
                              explicit: [String: WindowID] = [:], excluding: Set<WindowID> = [],
                              automatic: Bool = false, preferredFrames: [String: NormalizedRect] = [:],
                              layoutURL: URL? = nil, requiringExplicitChoices: Bool = false,
                              learned: Learned = .init(), forPreview: Bool = false,
                              bringingApps: Set<String>? = nil) throws -> ExistingPlan {
        let groups = appGroupsStore?.document ?? AppGroupsDocument()
        let resolved = appGroupsStore?.resolvedBundleIDs ?? [:]
        let started = uptime()
        defer { record(.plan, since: started) }
        // The user chose a window that does not move. No other one takes its pane.
        let held = automatic ? [:] : explicit.filter { learned.unmoved.contains($0.value) }
        let explicit = explicit.filter { held[$0.key] == nil }
        var choices = (automatic ? [:] : explicit).filter { slot, _ in document.slots.contains { $0.id == slot } }
        let local = eligible(state, on: desktop, excluding: excluding)
        let foreignChoices = choices.filter { _, id in !local.contains { $0.id == id } }
        choices = choices.filter { _, id in local.contains { $0.id == id } }
        func foreignWindows(matching bundles: Set<String>) -> [SavedLayoutEligibleWindow] {
            return state.windows.compactMap { window in
                guard window.displayID != desktop.displayID, let bundle = window.bundleIdentifier,
                      bringingApps?.contains(bundle.lowercased()) != false,
                      bundles.contains(where: { $0.caseInsensitiveCompare(bundle) == .orderedSame }) || foreignChoices.values.contains(window.id),
                      window.isEligible, !window.isFloating, !excluding.contains(window.id),
                      !reservesOtherOwnerWindow(window),
                      state.readyDisplays.contains(window.displayID), !state.suspendedDisplays.contains(window.displayID),
                      !SavedLayoutRequestedTransfer.isPaneMember(window.id, in: state.sessions[window.displayID]),
                      let space = state.observation.currentSpace(on: window.displayID),
                      state.observation.windowMembership[window.id] == [space],
                      state.observation.allowsAutomaticLayout(on: window.displayID),
                      let display = state.displays.first(where: { $0.id == window.displayID }) else { return nil }
                return .init(id: window.id, bundleID: bundle, frame: window.frame, constraints: window.constraints,
                    matchingFrame: .init(frame: window.frame, in: display.visibleFrame), frontRank: state.frontRanks[window.id] ?? .max)
            }
        }
        // Reserve a user choice on another display before matching local
        // windows. Otherwise a local window can lose its pane to the choice
        // after an unrelated window has already taken the next pane.
        let selectedForeign = foreignChoices.isEmpty ? [] : foreignWindows(matching: [])
        let admittedForeignChoices = foreignChoices.filter { _, id in selectedForeign.contains { $0.id == id } }
        choices.merge(admittedForeignChoices) { _, explicit in explicit }
        if requiringExplicitChoices, !automatic, choices != explicit {
            throw SavedLayoutChoiceRefusal(retryChoices: choices.merging(held) { choice, _ in choice })
        }
        let open = held.isEmpty ? document : document.leavingEmpty(Set(held.keys))
        func plan(_ windows: [SavedLayoutEligibleWindow], choices: [String: WindowID]) throws -> SavedLayoutApplyPlan {
            let windows = windows.map { window in
                guard let kept = learned.sizes[window.id] else { return window }
                var window = window
                window.constraints.minimumSize = BTSize(width: max(kept.width, window.constraints.minimumSize.width),
                                                        height: max(kept.height, window.constraints.minimumSize.height))
                return window
            }
            // The last Apply left this tab in front, and the user chose no other one since. Again changes nothing.
            var front = Set<WindowID>()
            if state.settledWindows == nil, case let .tabbed(current)? = state.sessions[desktop.displayID],
               let remembered = rememberedAssignments[desktop], remembered.document == document, remembered.file == layoutURL {
                front = remembered.extrasInFront.intersection(current.selectedWindowIDs)
            }
            return try SavedLayoutPlanner.plan(open, in: workArea, windows: windows, appGroups: groups, resolvedBundleIDs: resolved, choices: choices, preferredFrames: preferredFrames,
                currentSession: state.sessions[desktop.displayID] ?? .manual, tabbedPresentation: state.tabbedPresentation,
                leavingInPlace: learned.unmoved, extraTabsStayWith: state.settledWindows, extraTabsInFront: front)
        }
        // Always compute the current preferred-match/rank optimum before considering memory.
        // Remembered occupants can stabilize an equally good plan, but are not user choices.
        let initial = local + selectedForeign
        var result = try plan(initial, choices: choices)
        if let remembered = rememberedAssignments[desktop], remembered.document == document, remembered.file == layoutURL,
           remembered.windows != result.assignments {
            let retained = remembered.windows.filter { slot, id in
                choices[slot] == nil && held[slot] == nil && !choices.values.contains(id) && local.contains { $0.id == id }
            }.merging(choices) { _, explicit in explicit }
            if var stable = try? plan(initial, choices: retained) {
                func ranks(_ assignments: [String: WindowID]) -> [Int] {
                    var counts = Array(repeating: 0, count: document.slots.map { expandedPreferences($0).count }.max() ?? 0)
                    for slot in document.slots {
                        guard let id = assignments[slot.id], let window = local.first(where: { $0.id == id }),
                              let rank = expandedPreferences(slot).firstIndex(where: { $0.caseInsensitiveCompare(window.bundleID) == .orderedSame }) else { continue }
                        counts[rank] += 1
                    }
                    return counts
                }
                if ranks(stable.assignments) == ranks(result.assignments),
                   Set(stable.assignments.keys) == Set(result.assignments.keys) {
                    for (slot, id) in stable.assignments where choices[slot] == nil && retained[slot] == id {
                        if let pane = document.slots.first(where: { $0.id == slot }), let window = local.first(where: { $0.id == id }),
                           let rank = expandedPreferences(pane).firstIndex(where: { $0.caseInsensitiveCompare(window.bundleID) == .orderedSame }) {
                            stable.slotReasons[slot] = .preferred(rank: rank)
                        } else { stable.slotReasons[slot] = .nearestPosition }
                    }
                    result = stable
                }
            }
        }
        var transfers: [WindowID: SavedLayoutRequestedTransfer] = [:]
        var foreign: [SavedLayoutEligibleWindow] = []
        if !automatic, !result.emptySlots.isEmpty || !selectedForeign.isEmpty {
            let bundles = Set(document.slots.filter { result.emptySlots.contains($0.id) }.flatMap { expandedPreferences($0) })
            foreign = foreignWindows(matching: bundles)
            let locked = result.assignments.merging(admittedForeignChoices) { _, explicit in explicit }
            var proposed = try plan(local + foreign, choices: locked)
            for (slot, reason) in result.slotReasons where proposed.assignments[slot] == result.assignments[slot] {
                proposed.slotReasons[slot] = reason
            }
            for id in proposed.assignments.values {
                guard foreign.contains(where: { $0.id == id }), let window = state.windows.first(where: { $0.id == id }),
                      let space = state.observation.currentSpace(on: window.displayID) else { continue }
                transfers[id] = .init(source: .init(displayID: window.displayID, spaceID: space), destination: desktop, reusesExistingWindow: true)
            }
            // Only chosen foreign windows enter the transaction. Unchosen source windows must
            // never enter the target display's unmatched-window reconciliation.
            result = try plan(local + foreign.filter { transfers[$0.id] != nil }, choices: proposed.assignments)
            result.slotReasons = proposed.slotReasons
        }
        if !held.isEmpty {
            for slot in held.keys { result.slotReasons[slot] = .empty }
            result.emptySlots = document.slots.map(\.id).filter { result.assignments[$0] == nil }
        }
        let selected = local + foreign.filter { transfers[$0.id] != nil }
        // Only a preview offers other windows. Restore and each recount
        // during Apply need just the selected windows.
        let sources = forPreview ? foreignWindows(matching: Set(document.slots.flatMap { expandedPreferences($0) })) : []
        var counts: [WindowID: Int] = [:]
        for window in selected where forPreview {
            let pool = transfers[window.id] == nil ? local : sources
            counts[window.id] = pool.filter { $0.bundleID == window.bundleID }.count
        }
        return .init(plan: result, windows: selected, localIDs: Set(local.map(\.id)), transfers: transfers, sources: sources, counts: counts)
    }

    /// Reads the same initial plan as a user Apply, without mutation, guards, requests or launches.
    func preview(_ document: SavedLayoutDocument, displayID: DisplayID? = nil,
                 choices: [String: WindowID] = [:], positions: SavedLayoutPositionContext? = nil,
                 reviewing owner: SavedLayoutDesktop? = nil) throws -> SavedLayoutPreview {
        let state = try snapshot()
        let target = try desktop(on: displayID, in: state)
        guard owner == nil || owner == target else { throw SavedLayoutFileError(message: Self.desktopNotReady) }
        guard let display = state.displays.first(where: { $0.id == target.displayID }) else {
            throw SavedLayoutFileError(message: "The display is not available.")
        }
        if !state.isStable || !state.readyDisplays.contains(target.displayID) {
            return .init(document: document, displayID: target.displayID, rows: [], problem: Self.desktopNotReady, isSettling: true, workArea: display.visibleFrame)
        }
        // Startup previews wait for resolved inputs. Apply itself awaits the same load task.
        // Returning no proposal lets Settings start Apply without planning against empty groups.
        if isLoadingAppGroups {
            return .init(document: document, displayID: target.displayID, rows: [], problem: nil, workArea: display.visibleFrame)
        }
        let prepared: ExistingPlan
        do {
            prepared = try existingPlan(document, in: state, on: target, workArea: display.visibleFrame,
                explicit: choices, preferredFrames: positions.map { $0.store.frames(for: $0.file) } ?? [:],
                layoutURL: positions?.layoutURL, forPreview: true)
        } catch {
            return .init(document: document, displayID: target.displayID, rows: [],
                problem: (error as? SavedLayoutValidationError)?.issues.first?.message ?? error.localizedDescription, workArea: display.visibleFrame)
        }
        let live = Dictionary(uniqueKeysWithValues: state.windows.map { ($0.id, $0) })
        // As in Apply, allocate windows from other displays together. A window chosen by the user stays in its pane.
        let arrivals = gather == nil ? Arrivals() : coming(
            for: demand(of: document, in: state, plan: prepared.plan, choices: choices, local: prepared.localIDs),
            on: target, in: state, besides: prepared.localIDs.union(choices.values.filter { prepared.transfers[$0] != nil }),
            away: prepared.plan.assignments.compactMapValues { id in
                prepared.transfers[id] == nil ? nil : live[id]?.bundleIdentifier?.lowercased()
            }, reviewing: owner != nil)
        let comes = arrivals.bySlot
        let placed = Set(prepared.plan.assignments.values)
        /// The windows that the user can choose for a pane, each one once.
        func candidates(for slot: String, now window: WindowSnapshot?) -> [WindowSnapshot] {
            func windows(_ bundle: String?, in pool: [SavedLayoutEligibleWindow]) -> [WindowSnapshot] {
                pool.compactMap { $0.bundleID.caseInsensitiveCompare(bundle ?? "") == .orderedSame ? live[$0.id] : nil }
            }
            // A window of another app only stands in until one of its own apps comes.
            if !prepared.plan.hasOwnWindow(slot), let app = comes[slot]?.bundleID {
                let free = windows(app, in: prepared.sources.filter { !placed.contains($0.id) })
                if !free.isEmpty { return free }
            }
            guard let window else { return [] }
            return windows(window.bundleIdentifier, in: prepared.localIDs.contains(window.id)
                ? prepared.windows.filter { prepared.localIDs.contains($0.id) } : prepared.sources)
        }
        let rows = document.slots.map { slot -> SavedLayoutPreviewRow in
            let preferred = expandedPreferences(slot)
            if let id = prepared.plan.assignments[slot.id], let window = live[id] {
                return .init(slot: slot, appName: windowApplicationName(window), status: .matched(window),
                    sourceDisplayID: prepared.transfers[id]?.source.displayID, eligibleWindowCount: prepared.counts[id] ?? 1, coming: comes[slot.id],
                    candidates: candidates(for: slot.id, now: window))
            }
            if let id = prepared.plan.floatedSlots[slot.id], let window = live[id] {
                return .init(slot: slot, appName: windowApplicationName(window), status: .tooLarge, coming: comes[slot.id],
                    candidates: candidates(for: slot.id, now: nil))
            }
            let elsewhere = state.knownWindows.contains { window in
                window.bundleIdentifier.map { bundle in preferred.contains { $0.caseInsensitiveCompare(bundle) == .orderedSame } } == true
                    && !window.isMinimized && !window.isFullScreen && !window.isFloating
                    && (window.displayID != target.displayID || state.observation.windowMembership[window.id].map { !$0.isEmpty && $0 != [target.spaceID] } == true)
            }
            let status: SavedLayoutPreviewRow.Status = elsewhere ? .onAnotherDesktop
                : preferred.first.map { application($0) == nil ? .notInstalled : .empty } ?? .empty
            return .init(slot: slot, appName: preferred.first.map(applicationName) ?? "Any window", status: status, coming: comes[slot.id],
                candidates: candidates(for: slot.id, now: nil))
        }
        let windows = prepared.windows.compactMap { live[$0.id] }
        return .init(document: document, displayID: target.displayID, rows: rows, problem: nil, workArea: display.visibleFrame,
            plan: prepared.plan, windows: windows, windowNames: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, windowApplicationName($0)) }),
            possibleMoves: arrivals.possibleMoves, promisedWindows: arrivals.promisedWindows,
            review: owner.map { SavedLayoutReview(desktop: $0, generation: state.generation, document: document,
                                                   plan: prepared.plan, transfers: prepared.transfers) })
    }

    /// Reads the eligible windows for Save Current Layout. It does not change a window.
    func captureSetup(displayID: DisplayID? = nil, requiring owner: SavedLayoutDesktop? = nil,
                      from inventory: SavedLayoutApplySnapshot? = nil) throws -> SavedLayoutCaptureSetup {
        let state = try inventory ?? snapshot()
        let target = try desktop(on: displayID, in: state)
        guard owner == nil || owner == target else { throw SavedLayoutFileError(message: Self.desktopNotReady) }
        // macOS can already report the new desktop while the layout session still belongs to the old one.
        if let sessionSpace = state.sessionOwners?[target.displayID]?.nativeSpaceID, sessionSpace != target.spaceID {
            throw SavedLayoutFileError(message: Self.unconfirmedDesktop)
        }
        guard let display = state.displays.first(where: { $0.id == target.displayID }) else {
            throw SavedLayoutFileError(message: "The display is not available.")
        }
        let session = state.sessions[target.displayID] ?? .manual
        let all = eligible(state, on: target).sorted { $0.id < $1.id }
        let windows = all.filter { SavedLayoutValidator.isBundleIdentifier($0.bundleID) }
        if let owner {
            guard target == owner, state.isStable, state.readyDisplays.contains(target.displayID),
                  !state.suspendedDisplays.contains(target.displayID),
                  windows.allSatisfy({ state.observation.windowMembership[$0.id] == [owner.spaceID] }) else {
                throw SavedLayoutFileError(message: "Wait for this workspace and its windows to settle.")
            }
        }
        let here = state.windows.filter {
            $0.displayID == target.displayID && $0.isEligible && !$0.isFloating && $0.bundleIdentifier == nil
                && state.observation.windowMembership[$0.id].map { $0.isEmpty || $0 == [target.spaceID] } != false
        }.map(\.id)
        // A close can arrive before the session has removed the window from its tree.
        let members = SavedLayoutCaptureSelection.members(of: session).subtracting(state.closedWindowIDs)
        func names(_ ids: Set<WindowID>) -> [String] {
            ids.sorted().map { id in (state.windows.first { $0.id == id } ?? state.knownWindows.first { $0.id == id }).map(windowApplicationName) ?? "A window" }
        }
        let skipped = names(Set(here).union(members).subtracting(all.map(\.id)))
        return .init(displayID: target.displayID, session: session, windows: windows, workArea: display.visibleFrame,
                     members: members.intersection(windows.map(\.id)),
                     omitted: members.subtracting(windows.map(\.id)).count,
                     checked: SavedLayoutCaptureSelection.defaultChecked(session: session, windows: windows), skipped: skipped,
                     unnamed: names(Set(all.map(\.id)).subtracting(windows.map(\.id))), inDock: focusAppsInDock(target.displayID))
    }

    /// Restore owns every eligible position. A normal layout can add extra
    /// windows to a Tabbed pane or import a window from another display.
    /// Neither is authorized by a Restore review.
    func restoreReview(_ document: SavedLayoutDocument, on desktop: SavedLayoutDesktop,
                       choices: [String: WindowID], in state: SavedLayoutApplySnapshot) -> SavedLayoutReview? {
        let ids = Set(choices.values), state = state.keepingSavedTabs(ids)
        guard ids.count == choices.count, Set(choices.keys) == Set(document.slots.map(\.id)),
              let setup = try? captureSetup(displayID: desktop.displayID, requiring: desktop, from: state),
              setup.omitted == 0, Set(setup.windows.map(\.id)) == ids,
              let prepared = try? existingPlan(document, in: state, on: desktop, workArea: setup.workArea,
                                               explicit: choices, requiringExplicitChoices: true),
              prepared.transfers.isEmpty, prepared.plan.assignments == choices, prepared.plan.emptySlots.isEmpty,
              prepared.plan.extras.isEmpty, prepared.plan.placements.allSatisfy({ ids.contains($0.windowID) })
        else { return nil }
        return .init(desktop: desktop, generation: state.generation, document: document,
                     plan: prepared.plan, transfers: [:], workspaceIDs: ids, settled: ids)
    }

    /// The window for each saved position. One that is known from the save (`seats`) gets its own, so that
    /// two windows of an app that changed places go back, and a new window gets the place that is free.
    /// A window that belongs to another saved desktop (`guests`) comes last.
    private func matches(_ document: SavedLayoutDocument, in area: BTRect, windows: [SavedLayoutEligibleWindow],
                         seats: [String: WindowID], guests: Set<WindowID>, session: SavedLayoutSession?) -> [String: WindowID] {
        let open = Set(windows.map(\.id)), slots = Set(document.slots.map(\.id))
        var result = seats.filter { slots.contains($0.key) && open.contains($0.value) }
        for group in [windows.filter { !guests.contains($0.id) }, windows] {
            result = SavedLayoutPlanner.matches(document, in: area, windows: group, choices: result, currentSession: session)
        }
        return result
    }

    /// Windows with a fixed size that would get an Adaptive pane. Adaptive floats them.
    func windowsWithoutPane(for document: SavedLayoutDocument, on desktop: SavedLayoutDesktop, seats: [String: WindowID] = [:],
                            guests: Set<WindowID> = [], in state: SavedLayoutApplySnapshot) -> [SavedLayoutEligibleWindow] {
        guard document.mode == .bento, let area = state.displays.first(where: { $0.id == desktop.displayID })?.visibleFrame else { return [] }
        let windows = eligible(state, on: desktop), floats = Set(document.floats.map(\.slot))
        let taken = Set(matches(document, in: area, windows: windows, seats: seats, guests: guests, session: state.sessions[desktop.displayID])
            .filter { !floats.contains($0.key) }.values)
        return windows.filter { taken.contains($0.id) && !$0.constraints.isResizable }
    }

    /// Whether Adaptive shows this window beside another one, and every pane has its window. An app can keep
    /// a size of its own, so only the corner counts. A window that is alone has its saved place instead.
    func hasPane(_ window: WindowID, with guests: Set<WindowID>, on desktop: SavedLayoutDesktop, in state: SavedLayoutApplySnapshot) -> Bool {
        guard case let .bento(layout)? = state.sessions[desktop.displayID], let panes = layout.root?.windowIDs, panes.contains(window),
              let area = state.displays.first(where: { $0.id == desktop.displayID })?.visibleFrame else { return false }
        let windows = Dictionary(uniqueKeysWithValues: eligible(state, on: desktop).map { ($0.id, $0) })
        // Adaptive counts no window with a fixed size.
        let others = Set(panes).union(layout.floatingWindowIDs).subtracting(guests).subtracting([window])
        guard others.contains(where: { windows[$0]?.constraints.isResizable == true }) else { return false }
        let places = layout.placements(in: area, constraints: windows.mapValues(\.constraints))
        return places.count == panes.count && places.allSatisfy { place in
            guard let frame = windows[place.windowID]?.frame else { return false }
            if abs(frame.minX - place.frame.minX) <= 4, abs(frame.minY - place.frame.minY) <= 4 { return true }
            // One that the user moved by hand keeps the size of its pane, and stays there.
            return place.windowID != window && abs(frame.size.width - place.frame.size.width) <= 4
                && abs(frame.size.height - place.frame.size.height) <= 4
        }
    }

    /// Restore Setup uses the windows that are here now. The room of a saved
    /// window that is missing goes to the panes beside it. A window that was
    /// not saved stays, and never takes the place of another app.
    ///
    /// - Parameters:
    ///   - fixed: Windows that take no other place. They stay too.
    ///   - seats: The windows that are known from the save.
    ///   - guests: Windows that belong to other saved desktops.
    ///   - settled: The windows that were here before Restore brought any.
    ///   - skipsUnknown: A new window can have no desktop for a moment. One that keeps none does not stop the others.
    func restoreReview(fitting document: SavedLayoutDocument, on desktop: SavedLayoutDesktop, leaving fixed: Set<WindowID> = [],
                       seats: [String: WindowID] = [:], guests: Set<WindowID> = [], settled: Set<WindowID> = [],
                       automaticFloats: Set<String>? = nil, skipsUnknown: Bool = false, in state: SavedLayoutApplySnapshot) -> SavedLayoutReview? {
        var state = state.keepingSavedTabs(settled), unknown = Set<WindowID>()
        if skipsUnknown {
            unknown = Set(state.windows.map(\.id).filter { state.observation.windowMembership[$0]?.isEmpty != false })
            state.windows.removeAll { unknown.contains($0.id) }
        }
        guard state.isStable, state.readyDisplays.contains(desktop.displayID),
              state.observation.currentSpace(on: desktop.displayID) == desktop.spaceID,
              let area = state.displays.first(where: { $0.id == desktop.displayID })?.visibleFrame else { return nil }
        let windows = eligible(state, on: desktop)
        guard windows.allSatisfy({ state.observation.windowMembership[$0.id] == [desktop.spaceID] }) else { return nil }
        var fixed = fixed, withoutRoom = Set<WindowID>()
        while true {
            let matches = matches(document, in: area, windows: windows.filter { !fixed.contains($0.id) }, seats: seats, guests: guests,
                                  session: state.sessions[desktop.displayID])
            let fitting = document.removing(Set(document.slots.map(\.id)).subtracting(matches.keys))
            guard let prepared = try? existingPlan(fitting, in: state, on: desktop, workArea: area,
                                                   explicit: matches, requiringExplicitChoices: true),
                  prepared.transfers.isEmpty else { return nil }
            if prepared.plan.assignments == matches {
                return .init(desktop: desktop, generation: state.generation, document: fitting, plan: prepared.plan, transfers: [:],
                             workspaceIDs: Set(windows.map(\.id)), settled: settled, withoutRoom: withoutRoom, unknown: unknown, automaticFloats: automaticFloats)
            }
            // An app can need more room now than at the save, and a display can be smaller. The others take their places.
            let lost = Set(matches.values).subtracting(prepared.plan.assignments.values)
            guard !lost.isEmpty else { return nil }
            fixed.formUnion(lost); withoutRoom.formUnion(lost)
        }
    }

    func start(_ document: SavedLayoutDocument, displayID: DisplayID? = nil,
               choices: [String: WindowID] = [:],
               positions: SavedLayoutPositionContext? = nil, requiring owner: SavedLayoutDesktop? = nil,
               reviewed: SavedLayoutReview? = nil, validating: @escaping @MainActor () -> Bool = { true },
               layoutFileID: String? = nil, hasWaited: Bool = false, finished: (@MainActor (SavedLayoutApplyResult) -> Void)? = nil,
               onSuccess: (@MainActor () -> Void)? = nil) {
        // Without a named desktop, the layout is for the one that the user goes to now.
        let arrival = hasWaited || owner != nil || mustWait ? nil : arrival(displayID ?? currentDisplayID()) { [weak self] in self?.message = Self.cancelled }
        if arrival != nil || isCapturing || !isApplying && isHeld() {
            let display = displayID ?? currentDisplayID()
            let place = arrival == nil && owner == nil ? display.map { self.place(on: $0) } : nil
            if arrival == nil, place?.isKnown != false, let display, !canWait(for: owner ?? place?.value, on: display) { return refuseToWait(on: display) }
            // Settings can apply an edited draft. Compare the file with itself, not with the draft.
            func source() -> Data? {
                guard let url = positions?.layoutURL else { return nil }
                return try? SavedLayoutFiles(directory: url.deletingLastPathComponent()).read(url)
            }
            let before = source()
            // The page must not show the words of an earlier run while this one waits.
            message = nil
            whenIdle(.apply, named: "“\(document.name)”", after: arrival ?? place?.answer { [weak self] in self?.message = Self.cancelled }) { [weak self] arrived in
                guard let self else { return }
                guard arrived else { return refuse(Self.unconfirmedDesktop, on: display) }
                let owner = owner ?? place?.value ?? arrival?.desktop()
                if place != nil, let display, !canWait(for: owner, on: display) { return refuseToWait(on: display) }
                if positions != nil, before == nil || source() != before {
                    message = Self.fileChanged
                    return
                }
                start(document, displayID: displayID, choices: choices, positions: positions, requiring: owner,
                      reviewed: reviewed, validating: validating, layoutFileID: layoutFileID, hasWaited: true, finished: finished, onSuccess: onSuccess)
            }
            return
        }
        guard !isApplying else { message = Self.applyingBusy; return }
        // Setup can have finished just before its queued action gets a turn.
        dropNextAction()
        appliesSavedLayout = reviewed?.workspaceIDs == nil
        chosenLayout = appliesSavedLayout ? (document, displayID, owner ?? displayID.flatMap(destination)) : nil
        applyingDisplay = displayID ?? owner?.displayID ?? currentDisplayID()
        undosBeforeApply = undos.mapValues(\.id)
        broughtWindows = false
        newerActions = []
        isStarting = true
        startPending = true
        task = Task { [weak self] in
            guard let self else { return }
            startPending = false
            guard !Task.isCancelled else { return }
            let result = await applyWithItsWindows(document, displayID: displayID, choices: choices, positions: positions,
                                                   layoutFileID: layoutFileID, requiring: owner, reviewed: reviewed, validating: validating)
            finished?(result)
            if !Task.isCancelled, result.issues.isEmpty, result.unplaced == 0,
               result.placedSlots == Set(document.slots.map(\.id)) {
                onSuccess?()
            }
        }
        // A fast run can finish before this handoff clears. Every surface stays busy until then.
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.isStarting = false
            self?.runNextAction()
        }
    }

    /// The user asked for this layout, so its panes get their windows first:
    /// minimized or hidden ones, ones from another desktop, or a new one of an
    /// app that is closed. A Restore and a confirmed plan name their windows.
    @discardableResult
    func applyWithItsWindows(_ document: SavedLayoutDocument, displayID: DisplayID? = nil, choices: [String: WindowID] = [:],
                             positions: SavedLayoutPositionContext? = nil, layoutFileID: String? = nil,
                             requiring owner: SavedLayoutDesktop? = nil, reviewed: SavedLayoutReview? = nil,
                             validating: @escaping @MainActor () -> Bool = { true }) async -> SavedLayoutApplyResult {
        var owner = owner
        var gathering: SavedLayoutGathering?
        var moveOnStop: String?
        // Set when a chosen window is not available any more. Then nothing else may open or move.
        var lost: SavedLayoutChoiceRefusal?
        let exact = reviewed?.gatheringApps == nil ? reviewed : nil
        if exact == nil, !isGathering, !isRunning, let gather {
            isGathering = true
            undosBeforeApply = undos.mapValues(\.id)
            // Escape also counts between the steps.
            installMonitors()
            let token = operation
            // Focus mode and a full-screen app stay for a window that is gone.
            if let state = choices.isEmpty ? nil : try? inventory(), choices.values.contains(where: state.isGone) {
                lost = .init(retryChoices: choices.filter { !state.isGone($0.value) })
            } else if !hasNewerAction, !Task.isCancelled {
                // A desktop without Focus mode or a full-screen app is ready without waiting for another task.
                let display = owner?.displayID ?? displayID ?? currentDisplayID()
                let preparation = Task.immediate { @MainActor [prepareDesktop, owner] in
                    await prepareDesktop(display, owner)
                }
                (owner, gathering) = await waiting(for: preparation)
                if token == operation, !hasNewerAction, !Task.isCancelled { await prepareAppGroups() }
            }
            if let owner { applyingDisplay = owner.displayID }
            if lost == nil, gathering == nil, token == operation, !hasNewerAction {
                var found: (SavedLayoutDesktop, SavedLayoutDemand)?
                do throws(SavedLayoutChoiceRefusal) {
                    found = try await demand(document, displayID: owner?.displayID ?? displayID, choices: choices, positions: positions,
                                             requiring: owner, bringingApps: reviewed?.bringingApps)
                } catch { lost = error }
                // Without an answer nobody knows yet whether a pane misses its window.
                if lost == nil, !hasNewerAction, let desktop = found?.0 ?? owner ?? displayID.flatMap(destination), found?.1.isMet != true {
                    lastDocument = document; lastDesktop = desktop
                    slotStatuses = Dictionary(uniqueKeysWithValues: document.slots.map { ($0.id, .waiting) })
                    var isFirst = true
                    let count: Count = { [weak self] in
                        guard lost == nil else { return nil }
                        var next: SavedLayoutDemand?
                        do throws(SavedLayoutChoiceRefusal) {
                            next = try await self?.demand(document, displayID: desktop.displayID, choices: choices, positions: positions,
                                                          requiring: desktop, bringingApps: reviewed?.bringingApps, isFirst: isFirst)?.1
                        } catch { lost = error }
                        next?.gatheringApps = reviewed?.gatheringApps
                        next?.bringingApps = reviewed?.bringingApps
                        next?.requiredOpenWindows = reviewed?.requiredOpenWindows ?? [:]
                        if next != nil { isFirst = false }
                        return next
                    }
                    let work = Task { await gather(desktop, count) }
                    gathering = await waiting(for: work)
                    // A cancellation or a missing choice can replace the result before placement starts.
                    if case let .ready(_, _, _, note) = gathering { moveOnStop = note }
                    owner = desktop
                }
            }
            if case .cancelled? = gathering {} else if let lost { gathering = .stopped(lost.localizedDescription) }
            if token != operation { gathering = .cancelled }
            chosenElsewhere = []
            removeMonitors()
            isGathering = false
        }
        handingOffStart = true
        return await apply(document, displayID: owner?.displayID ?? displayID, choices: choices, positions: positions, layoutFileID: layoutFileID,
                           requiring: owner, reviewed: reviewed, gathered: gathering, moveOnStop: moveOnStop,
                           retryChoices: lost?.retryChoices, validating: validating)
    }

    private func shows(_ desktop: SavedLayoutDesktop) -> Bool { shown(on: desktop.displayID) == desktop }

    private func shown(on display: DisplayID) -> SavedLayoutDesktop? {
        (try? inventory())?.observation.currentSpace(on: display).map { .init(displayID: display, spaceID: $0) }
    }

    /// The panes and the apps that would fill them now. A pane is empty without a window, or with one that the layout does not name.
    /// - Parameter isFirst: No window came yet, so the windows that are here were here before.
    /// - Returns: Nil when the desktop does not show or its windows did not answer.
    /// - Throws: When a window that the user chose is not available. The final plan would refuse it too.
    private func demand(_ document: SavedLayoutDocument, displayID: DisplayID?, choices: [String: WindowID],
                        positions: SavedLayoutPositionContext?, requiring owner: SavedLayoutDesktop?,
                        bringingApps: Set<String>?, isFirst: Bool = true) async throws(SavedLayoutChoiceRefusal)
        -> (SavedLayoutDesktop, SavedLayoutDemand)? {
        var refusal: SavedLayoutChoiceRefusal?
        for _ in 0...Self.settlingChecks {
            guard !Task.isCancelled else { return nil }
            refusal = nil
            // One read can fail. That says nothing about the windows.
            if var state = try? inventory(), let target = try? desktop(on: displayID, in: state), state.isStable, state.readyDisplays.contains(target.displayID),
               let display = state.displays.first(where: { $0.id == target.displayID }) {
                guard owner == nil || owner == target else { return nil }
                if !isFirst { state = state.showing(chosenElsewhere) }
                do {
                    let plan = try existingPlan(document, in: state, on: target, workArea: display.visibleFrame, explicit: choices,
                                                layoutURL: positions?.layoutURL, requiringExplicitChoices: true, bringingApps: bringingApps).plan
                    let local = Set(eligible(state, on: target).map(\.id))
                    if isFirst {
                        earlierWindows = local
                        chosenElsewhere = state.windows.compactMap { window in
                            guard window.displayID != target.displayID, choices.values.contains(window.id) else { return nil }
                            return state.observation.currentSpace(on: window.displayID).map { (window, $0) }
                        }
                    }
                    return (target, demand(of: document, in: state, plan: plan, choices: choices, local: local))
                } catch let error as SavedLayoutChoiceRefusal {
                    // One read can miss a window that is still there.
                    guard choices.contains(where: { error.retryChoices[$0.key] == nil && state.canStillAnswer($0.value) }) else { throw error }
                    refusal = error
                } catch {
                    // No window helps a layout without a plan. Apply says why there is none.
                    return (target, .init(panes: []))
                }
            }
            do { try await pause(.milliseconds(100)) } catch { return nil }
        }
        if let refusal { throw refusal }
        return nil
    }

    /// - Parameter local: The windows of the desktop, when others may come. While they come, a window that only
    ///   shows on another display can lose its pane or leave its desktop, so it has to come with them.
    private func demand(of document: SavedLayoutDocument, in state: SavedLayoutApplySnapshot, plan: SavedLayoutApplyPlan,
                        choices: [String: WindowID], local: Set<WindowID>? = nil) -> SavedLayoutDemand {
        func app(_ id: WindowID?) -> String? { state.windows.first { $0.id == id }?.bundleIdentifier?.lowercased() }
        var demand = SavedLayoutDemand(panes: document.slots.compactMap { slot in
            let apps = expandedPreferences(slot)
            guard !apps.isEmpty else { return nil }
            if !plan.hasOwnWindow(slot.id) { return .init(slotID: slot.id, apps: apps) }
            guard choices[slot.id] == nil else { return nil }
            return .init(slotID: slot.id, apps: apps, app: app(plan.assignments[slot.id]))
        })
        for (slot, window) in choices where plan.assignments[slot] == window {
            demand.reserved[window] = app(window)
        }
        // A window too large for a pane is here already. Count it once, allowing for second choices.
        let large = plan.oversized.subtracting(plan.assignments.values).compactMap(app)
        if !large.isEmpty, !demand.isMet {
            let allocation = demand.allocation(open: { id in large.count { $0 == id } }, canOpen: { _ in false })
            for (i, pane) in demand.panes.enumerated() where !allocation.unfilled.contains(pane.slotID) {
                if let app = allocation.chosen[pane.slotID] { demand.panes[i].app = app }
            }
        }
        if let local, !demand.isMet {
            for (index, pane) in demand.panes.enumerated() {
                if plan.hasOwnWindow(pane.slotID), let window = plan.assignments[pane.slotID], !local.contains(window) { demand.panes[index].app = nil }
            }
        }
        return demand
    }

    /// Whether Per-App Rules let a layout use this app.
    var allowsApplication: @MainActor (String) -> Bool = { _ in true }
    /// Whether BetterTile can go to another desktop of a display.
    var goesToDesktops: @MainActor () -> Bool = { true }

    private struct Arrivals {
        var bySlot: [String: SavedLayoutPreviewRow.Coming] = [:]
        var possibleMoves: [SavedLayoutPreview.PossibleMove] = []
        var promisedWindows: [SavedLayoutPreview.PromisedWindows] = []
    }

    /// The app that fills each empty pane when the user applies the layout. `WindowGathering.choose` uses the same rules.
    /// - Parameter away: The app of each window already shown moving from another display, by slot.
    private func coming(for demand: SavedLayoutDemand, on target: SavedLayoutDesktop, in state: SavedLayoutApplySnapshot,
                        besides reserved: Set<WindowID>, away: [String: String], reviewing: Bool) -> Arrivals {
        let live = state.observation
        func canCome(_ window: WindowSnapshot) -> Bool {
            let spaces = live.windowMembership[window.id] ?? []
            guard !window.isFullScreen, spaces.isDisjoint(with: live.fullscreenSpaceIDs) else { return false }
            if window.displayID != target.displayID { return live.currentSpace(on: window.displayID).map(live.fullscreenSpaceIDs.contains) != true }
            return spaces.isEmpty || spaces.contains(target.spaceID) || goesToDesktops()
        }
        let choices = Dictionary(demand.panes.flatMap(\.apps).compactMap { app in application(app).map { (app.lowercased(), $0) } }) { first, _ in first }
        func isRunning(_ app: String) -> Bool { choices[app].map(isRunningApplication) == true }
        func isAllowed(_ app: String) -> Bool { allowsApplication(choices[app]?.id ?? app) }
        /// A window that floats, such as a dialog, cannot fill a pane.
        func windows(_ app: String) -> [WindowSnapshot] {
            state.knownWindows.filter { $0.bundleIdentifier?.lowercased() == app && !$0.whenOpen.isFloating && $0.constraints.isMovable }
        }
        func knownCount(_ app: String) -> Int {
            windows(app).count { !reserved.contains($0.id) && canCome($0) }
        }
        /// A hidden app may report fewer windows than it has.
        func available(_ app: String) -> Int {
            guard isAllowed(app) else { return 0 }
            let known = knownCount(app)
            return known == 0 && choices[app].map(isHiddenApplication) == true ? 1 : known
        }
        var result = Arrivals()
        if reviewing {
            // Ending Focus mode also changes the plan. Collect eligible moves
            // separately from the apps that may receive a launch request.
            var seen = Set<String>()
            for key in demand.panes.flatMap(\.apps).map({ $0.lowercased() }) where seen.insert(key).inserted && isAllowed(key) {
                let candidates = windows(key).filter { $0.displayID != target.displayID && !reserved.contains($0.id) && canCome($0) }
                guard let first = candidates.first else { continue }
                let source = candidates.allSatisfy { $0.displayID == first.displayID } ? first.displayID : nil
                result.possibleMoves.append(.init(bundleID: key, name: choices[key]?.name ?? windowApplicationName(first), source: source))
            }
        }
        let allocation = demand.allocation(open: available, canOpen: { app in
            choices[app] != nil && isAllowed(app) && windows(app).allSatisfy { reserved.contains($0.id) || canCome($0) }
        }, transferring: Set(away.values))
        // Agreeing to move a window does not authorize opening its app if the window closes.
        func alternatives(for pane: SavedLayoutDemand.Pane) -> [String] {
            pane.apps.map { $0.lowercased() }.filter { $0 != away[pane.slotID] }
        }
        // Each window counts for one pane: first the windows that are here, then the ones that come. The app has to
        // open the others. A window that the preview already shows on its way has its pane.
        let filled = demand.panes.compactMap { allocation.unfilled.contains($0.slotID) ? nil : allocation.chosen[$0.slotID] }
        var here = Dictionary(filled.map { ($0, 1) }, uniquingKeysWith: +).merging(allocation.coming) { $0 - $1 }
        var elsewhere = Dictionary(uniqueKeysWithValues: Set(filled).map { ($0, knownCount($0)) })
        var hidden = Set(filled).filter { elsewhere[$0] == 0 && choices[$0].map(isHiddenApplication) == true }
        for (slot, app) in away where allocation.chosen[slot] == app { elsewhere[app, default: 0] -= 1 }
        // As in Apply, a window that BetterTile could not read yet can belong to any running app. So it can be
        // the one of each of them, but it still counts once for an app with several panes.
        let read = Set((state.knownWindows + state.windows).map(\.id))
        let unread = live.windowMembership.count {
            !read.contains($0.key) && $0.value.count == 1 && $0.value.isDisjoint(with: live.fullscreenSpaceIDs.union([target.spaceID]))
        }
        var expected: [String: Int] = [:]
        func source(of app: String) -> SavedLayoutPreviewRow.Coming.Source {
            if here[app, default: 0] > 0 { here[app, default: 0] -= 1; return .here }
            if elsewhere[app, default: 0] > 0 { elsewhere[app, default: 0] -= 1; return .elsewhere }
            if hidden.remove(app) != nil { return .unconfirmed }
            guard expected[app, default: 0] < unread, isRunning(app) else { return .newWindow }
            expected[app, default: 0] += 1
            return .unconfirmed
        }
        var otherPreferences = Set<String>()
        // One window for each filled pane: it stays, or it comes from somewhere. Each counts once, also when
        // the window that the preview moves to one pane ends up in another.
        var promised: [String: SavedLayoutPreview.PromisedWindows] = [:]
        func promise(_ app: String) {
            guard let choice = choices[app] else { return }
            var windows = promised[app] ?? .init(bundleID: choice.id, name: choice.name)
            windows.count += 1
            promised[app] = windows
        }
        for pane in demand.panes where !allocation.unfilled.contains(pane.slotID) {
            // A pane without a choice keeps its window.
            guard let app = allocation.chosen[pane.slotID] else {
                if let app = pane.app { promise(app) }
                continue
            }
            // The same transfer needs no second label or permission to open its app.
            guard app != away[pane.slotID] else { promise(app); continue }
            guard let chosen = choices[app] else { continue }
            // Use this pane's expanded preferences, before excluding a window
            // from another display or following choices through other panes.
            otherPreferences.formUnion(pane.apps.map { $0.lowercased() }.filter { $0 != app })
            // Without a window, this pane can take the app of another pane. That pane then tries its own choices.
            var apps = alternatives(for: pane), reached: Set<String> = [pane.slotID], next = 0
            while next < apps.count {
                for other in demand.panes where !allocation.unfilled.contains(other.slotID)
                    && (away[other.slotID] != nil || other.app == apps[next] || allocation.chosen[other.slotID] == apps[next])
                    && reached.insert(other.slotID).inserted {
                    apps += alternatives(for: other)
                }
                next += 1
            }
            var seen: Set<String> = [app]
            let alternatives = apps.compactMap { key -> SavedLayoutPreviewRow.Coming.Alternative? in
                guard seen.insert(key).inserted, let choice = choices[key], isAllowed(key) else { return nil }
                return .init(bundleID: choice.id, name: choice.name)
            }
            let arrival = source(of: app)
            if arrival == .here || arrival == .elsewhere { promise(app) }
            result.bySlot[pane.slotID] = .init(bundleID: chosen.id, name: chosen.name,
                source: arrival, alternatives: alternatives)
        }
        result.promisedWindows = promised.sorted { $0.key < $1.key }.map { app, windows in
            var windows = windows
            windows.canFillAnotherPane = otherPreferences.contains(app)
            return windows
        }
        return result
    }

    /// The reasons of this run for the panes without a window of their own apps.
    private var missingAppReasons: [String: SavedLayoutApplyIssue] = [:]
    private var broughtWindows = false
    private var gatheringNotes: [SavedLayoutApplyIssue] = []
    /// The windows that were on the desktop before Apply brought others.
    private var earlierWindows = Set<WindowID>()
    /// The chosen windows of other displays, and the desktop that showed each one when Apply started.
    private var chosenElsewhere: [(window: WindowSnapshot, space: NativeSpaceID)] = []

    @discardableResult
    func apply(_ document: SavedLayoutDocument, displayID: DisplayID? = nil, choices: [String: WindowID] = [:],
               excluding: Set<WindowID> = [], automatic: Bool = false,
               positions: SavedLayoutPositionContext? = nil, layoutFileID: String? = nil,
               requiring owner: SavedLayoutDesktop? = nil, reviewed: SavedLayoutReview? = nil,
               gathered: SavedLayoutGathering? = nil, moveOnStop: String? = nil, retryChoices: [String: WindowID]? = nil,
               sessionIsAvailable: @escaping @MainActor () -> Bool = { true },
               validating: @escaping @MainActor () -> Bool = { true }) async -> SavedLayoutApplyResult {
        let handoff = handingOffStart
        handingOffStart = false
        guard (!isStarting && !startPending && !isGathering) || handoff else { message = Self.applyingBusy; return .init() }
        guard let token = begin(isHandoff: handoff) else { return .init() }
        undosBeforeApply = undos.mapValues(\.id)
        appliesSavedLayout = reviewed?.workspaceIDs == nil
        applyingDisplay = displayID ?? owner?.displayID ?? currentDisplayID()
        if automatic, let displayID, sessionIsAvailable(), validating() { await endFocusMode(displayID) }
        positionContext = automatic ? nil : positions
        self.layoutFileID = layoutFileID ?? positions?.file
        timingRun = token
        let started = uptime()
        completedPlanPresentation = nil
        lastPlan = nil
        lastDocument = document; lastDesktop = owner
        slotStatuses = Dictionary(uniqueKeysWithValues: document.slots.map { ($0.id, .waiting) })
        defer { record(.total, since: started); end() }
        runCheckpoint = .none
        placedWindows = []
        silentRun = false
        followingIssue = nil
        (missingAppReasons, broughtWindows, gatheringNotes) = ([:], false, [])
        do {
            switch gathered {
            case let .ready(reasons, brought, notes, _): (missingAppReasons, broughtWindows, gatheringNotes) = (reasons, brought, notes)
            case let .stopped(reason):
                if let retryChoices { throw SavedLayoutChoiceRefusal(retryChoices: retryChoices) }
                try checkForNewerAction()
                throw SavedLayoutFileError(message: reason)
            case .cancelled:
                // A newer command ends the gathering too. Escape comes first.
                if !Task.isCancelled { try checkForNewerAction() }
                throw CancellationError()
            case nil: break
            }
            await prepareAppGroups()
            guard token == operation, !Task.isCancelled else { throw CancellationError() }
            guard sessionIsAvailable() else { throw CancellationError() }
            guard validating() else {
                throw SavedLayoutFileError(message: (automatic ? SavedLayoutCommitRefusal.bindingChanged : .windowsChanged).message)
            }
            // Right after a switch, macOS may not name the desktop yet.
            var checks = reviewed?.workspaceIDs == nil ? Self.settlingChecks : 0
            let target: SavedLayoutDesktop
            while true {
                try checkForNewerAction()
                do { target = try desktop(on: displayID, in: try inventory()); break } catch let error as SavedLayoutFileError {
                    guard checks > 0 else { throw error }
                    checks -= 1
                    try await pause(.milliseconds(100))
                    guard token == operation, sessionIsAvailable() else { throw CancellationError() }
                }
            }
            guard owner == nil || owner == target else {
                throw automatic || reviewed?.workspaceIDs != nil ? CancellationError() : SavedLayoutFileError(message: Self.wentElsewhere)
            }
            lastDesktop = target
            applyingDisplay = target.displayID
            var result = try await place(document, on: target, token: token, explicitChoices: choices,
                                               excluding: excluding, automatic: automatic, reviewed: reviewed,
                                               sessionIsAvailable: sessionIsAvailable, validating: validating)
            // Cancellation or a session hold invalidates commit validation.
            // If nothing committed, report stopped rather than a generic placement failure.
            if token != operation || !sessionIsAvailable(), result.placed == 0 {
                result.issues = [.init(.stopped, message(Self.cancelled, moveOnStop: moveOnStop))]
            }
            let sessionHeld = !sessionIsAvailable()
            if sessionHeld { silentRun = true }
            publish(result, document: document, displayID: target.displayID, automatic: automatic,
                    deferAutomaticFeedback: automatic && sessionHeld)
            return lastRun?.result ?? result
        } catch {
            // Escape bumps `operation`, which also fails the desktop check. Say what the user did.
            let reason: any Error = token == operation ? error : CancellationError()
            let issue = SavedLayoutApplyIssue(reason is CancellationError ? .stopped : .other,
                                              message(reason is CancellationError ? Self.cancelled : Self.failureMessage(reason), moveOnStop: moveOnStop))
            var result = SavedLayoutApplyResult()
            result.unplaced = document.slots.count - result.placed
            result.issues.append(issue)
            let target = displayID ?? SavedLayoutTarget.resolve(current: currentDisplayID(),
                displays: (try? snapshot())?.displays ?? []) ?? .init(rawValue: "")
            let sessionHeld = !sessionIsAvailable()
            if sessionHeld { silentRun = true }
            publish(result, document: document, displayID: target, automatic: automatic,
                retryChoices: (reason as? SavedLayoutChoiceRefusal)?.retryChoices,
                deferAutomaticFeedback: automatic && sessionHeld)
            return lastRun?.result ?? result
        }
    }

    /// What ended an Apply, and where that left the windows.
    private func message(_ reason: String, moveOnStop: String?) -> String {
        let notes = [takeLostWindow(), moveOnStop].compactMap { $0 }
        let detail = ([reason] + gatheringNotes.map(\.message) + notes).joined(separator: " ")
        switch runCheckpoint {
        case .none: return detail
        case .available: return detail + Self.leftInPlace
        case .expired: return detail + " " + SavedLayoutCommitRefusal.windowsChanged.message
        }
    }

    /// Waits for a desktop that settles. The user, a hold or another desktop ends the wait.
    private func waitUntilReady(_ token: Int, desktop: SavedLayoutDesktop, retrying: Bool = false,
                                sessionIsAvailable: @MainActor () -> Bool) async throws {
        for check in 0...Self.settlingChecks {
            guard token == operation, !Task.isCancelled, sessionIsAvailable() else { throw CancellationError() }
            try checkForNewerAction(retrying: retrying)
            guard !isInteracting() else { throw SavedLayoutFileError(message: Self.userMovedWindow) }
            let state = try destinationSnapshot()
            guard state.observation.currentSpace(on: desktop.displayID) == desktop.spaceID else {
                throw SavedLayoutFileError(message: Self.wentElsewhere)
            }
            if state.isStable, state.readyDisplays.contains(desktop.displayID) { return }
            guard check < Self.settlingChecks, state.observation.allowsAutomaticLayout(on: desktop.displayID) else {
                let reason = state.observation.isFullscreenSpace(on: desktop.displayID)
                    ? "An app is in full screen on this display. Apply needs a regular desktop."
                    : Self.desktopNotReady
                throw SavedLayoutFileError(message: reason)
            }
            try await pause(.milliseconds(100))
        }
    }

    /// Tries again after a short delay, and plans again with what the last try showed about a window.
    /// A Restore owns exactly its reviewed windows and frames, so it gets one try.
    private func place(_ document: SavedLayoutDocument, on desktop: SavedLayoutDesktop, token: Int,
                       explicitChoices: [String: WindowID], excluding: Set<WindowID>,
                       automatic: Bool, reviewed: SavedLayoutReview?, sessionIsAvailable: @escaping @MainActor () -> Bool,
                       validating: @escaping @MainActor () -> Bool) async throws -> SavedLayoutApplyResult {
        var learned = Learned()
        var left = reviewed?.workspaceIDs == nil ? Self.tries : 1, extra = left
        while true {
            left -= 1
            precommitRefusal = nil; refusedSizes = [:]; unmovedWindows = []; failedWindows = []; largerWindows = []; canTryAgain = false
            let failed: SavedLayoutApplyResult?
            do {
                if reviewed?.workspaceIDs == nil {
                    try await waitUntilReady(token, desktop: desktop, retrying: learned.retrying, sessionIsAvailable: sessionIsAvailable)
                }
                let result = try await performPlan(document, on: desktop, token: token,
                    explicitChoices: explicitChoices, excluding: excluding, automatic: automatic, reviewed: reviewed,
                    learned: learned, sessionIsAvailable: sessionIsAvailable, validating: validating)
                guard canTryAgain, left > 0, sessionIsAvailable(), !isInteracting(), !isPointerDown() else { return result }
                failed = result
            } catch let delay as SavedLayoutShortDelay {
                guard left > 0 else { throw delay }
                failed = nil
            }
            try checkForNewerAction()
            learned.retrying = true
            let known = learned.sizes
            learned.sizes.merge(refusedSizes) { .init(width: max($0.width, $1.width), height: max($0.height, $1.height)) }
            // Each try can show that one more app needs more room. The next plan has room for it too.
            let hasNewSize = learned.sizes != known
            if hasNewSize, extra > 0 { left += 1; extra -= 1 }
            learned.unmoved.formUnion(unmovedWindows.union(failedWindows.intersection(learned.failed)))
            learned.failed.formUnion(failedWindows)
            if left == 1 { learned.unmoved.formUnion(learned.failed) }
            for (slot, id) in lastPlan?.assignments ?? [:] where learned.unmoved.contains(id) { learned.refusedSlots[id] = slot }
            learned.acceptsKeptSizes = !known.isEmpty && !hasNewSize || left == 1
            do { try await pause(.milliseconds(150)) } catch { if let failed { return failed }; throw error }
        }
    }

    private func expandedPreferences(_ document: SavedLayoutDocument) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: document.slots.map { ($0.id, expandedPreferences($0)) })
    }

    private func expandedPreferences(_ slot: SavedLayoutSlot) -> [String] { expandedPreferences(slot.prefer) }
    func expandedPreferences(_ preferences: [AppPreference]) -> [String] {
        (appGroupsStore?.document ?? .init()).expand(preferences,
            resolvedBundleIDs: appGroupsStore?.resolvedBundleIDs ?? [:]).bundleIDs
    }

    private func applicationName(_ bundleID: String) -> String { application(bundleID)?.name ?? "an app that is not installed" }
    func windowApplicationName(_ window: WindowSnapshot) -> String {
        window.bundleIdentifier.flatMap { application($0)?.name } ?? runningApplicationName(window.processIdentifier) ?? "An app"
    }

    /// Gather, plan, revalidate, then submit at most one coordinator transaction.
    private func performPlan(_ document: SavedLayoutDocument, on desktop: SavedLayoutDesktop, token: Int,
                             explicitChoices: [String: WindowID], excluding: Set<WindowID>,
                             automatic: Bool, reviewed: SavedLayoutReview?, learned: Learned,
                             sessionIsAvailable: @escaping @MainActor () -> Bool,
                             validating: @escaping @MainActor () -> Bool) async throws -> SavedLayoutApplyResult {
        var state = try inventory()
        // One read can miss a chosen window that is still there.
        let awaited = explicitChoices.values.filter { !learned.unmoved.contains($0) }
        for _ in 0..<Self.settlingChecks where token == operation && awaited.contains(where: state.canStillAnswer) {
            try await pause(.milliseconds(100))
            try checkForNewerAction(retrying: learned.retrying)
            state = try inventory()
        }
        if let reviewed, reviewed.workspaceIDs != nil {
            state = state.keepingSavedTabs(reviewed.settled)
            state.windows.removeAll { reviewed.unknown.contains($0.id) }
        }
        if broughtWindows { state = state.workingIn(earlierWindows) }
        guard current(token, desktop: desktop), let display = state.displays.first(where: { $0.id == desktop.displayID }) else {
            throw SavedLayoutShortDelay(message: Self.desktopNotReady)
        }
        ownedDisplayID = desktop.displayID
        // The first plan is the confirmed one. What a try showed about a window can change it, but only with
        // the windows of the confirmation.
        let replans = !learned.sizes.isEmpty || !learned.unmoved.isEmpty
        var outside = excluding
        if replans, let reviewed, reviewed.gatheringApps == nil {
            outside.formUnion(state.windows.filter { !reviewed.covers($0, in: state.observation) }.map(\.id))
        }
        let prepared = try existingPlan(document, in: state, on: desktop, workArea: display.visibleFrame,
            explicit: explicitChoices, excluding: outside, automatic: automatic,
            preferredFrames: positionContext.map { $0.store.frames(for: $0.file) } ?? [:], layoutURL: positionContext?.layoutURL,
            requiringExplicitChoices: true, learned: learned, bringingApps: reviewed?.bringingApps)
        var plan = prepared.plan
        if let reviewed {
            guard reviewed.desktop == desktop, reviewed.document == document,
                  reviewed.workspaceIDs == nil || reviewed.generation == state.generation,
                  reviewed.gatheringApps != nil || replans || reviewed.matches(plan, transfers: prepared.transfers) else {
                throw SavedLayoutFileError(message: Self.reviewChanged)
            }
        }
        // A committed layout also ends a pause, even when every window is in place.
        if state.suspendedDisplays.contains(desktop.displayID) { plan.needsSessionUpdate = true }
        lastPlan = plan
        var transaction = state
        transaction.sessionIsAvailable = sessionIsAvailable
        transaction.isAutomatic = automatic
        transaction.acceptsKeptSizes = learned.acceptsKeptSizes
        transaction.requestedTransfers = prepared.transfers
        transaction.reviewedWorkspaceIDs = reviewed?.workspaceIDs
        if let automatic = reviewed?.automaticFloats {
            for float in document.floats {
                if let window = plan.assignments[float.slot] { transaction.automaticFloats[window] = automatic.contains(float.slot) }
            }
        }
        // The user did not choose that these float. They get a pane again when there is room.
        for window in reviewed?.withoutRoom ?? [] { transaction.automaticFloats[window] = true }
        let follows: Bool
        if document.requestsFollowing, let layoutFileID {
            follows = true
            transaction.followingIntent = .start(layoutFileID: layoutFileID, document: document,
                                                expandedPreferences: expandedPreferences(document))
        } else {
            follows = false
            transaction.followingIntent = .end
        }
        let isCurrent = { @MainActor [weak self] in
            guard sessionIsAvailable() else { return false }
            guard validating() else {
                self?.precommitRefusal = automatic ? .bindingChanged : .windowsChanged
                return false
            }
            return self?.current(token, desktop: desktop, generation: state.generation) == true
        }
        _ = try validateDestination(token, desktop: desktop, generation: state.generation)
        try checkForNewerAction(retrying: learned.retrying)
        if let ids = transaction.reviewedWorkspaceIDs {
            guard validating(), Set(eligible(state, on: desktop).map(\.id)) == ids,
                  ids.allSatisfy({ state.observation.windowMembership[$0] == [desktop.spaceID] }) else {
                throw SavedLayoutFileError(message: "Its windows kept changing.")
            }
        }
        var result = SavedLayoutApplyResult()
        result.issues = SavedLayoutPlanPresentation.preferenceIssues(document: document,
            groups: appGroupsStore?.document ?? .init(), resolvedBundleIDs: appGroupsStore?.resolvedBundleIDs ?? [:])
        let movingBundles = Set(state.windows.filter { excluding.contains($0.id) }.compactMap(\.bundleIdentifier))
        for slot in document.slots where plan.emptySlots.contains(slot.id) {
            let preferences = expandedPreferences(slot)
            if let bundle = preferences.first(where: { preference in movingBundles.contains { $0.caseInsensitiveCompare(preference) == .orderedSame } }) {
                let name = state.windows.first(where: { $0.bundleIdentifier == bundle }).map(windowApplicationName) ?? applicationName(bundle)
                result.issues.append(.init(.stillMoving, "\(name) was still moving, so its pane stays empty.", slotID: slot.id))
            }
        }
        let names = Dictionary(uniqueKeysWithValues: state.windows.map { ($0.id, windowApplicationName($0)) })
        silentRun = automatic && plan.isEmpty
        if SavedLayoutApplyPolicy.leavesAutomaticLayoutAlone(automatic: automatic, plan: plan) {
            silentRun = true
            return result
        }
        // Without a window, a layout must not change mode or replace Undo. A saved layout can still
        // reserve panes for new windows. Restore has a separate policy for the mode of an empty desktop.
        let applies = plan.hasWindowsToApply || follows || reviewed?.workspaceIDs != nil
        if applies {
            guard await commitProgress(plan, desktop: desktop, state: transaction, isCurrent: isCurrent, result: &result) else {
                result.issues += gatheringNotes
                return result
            }
        }
        // Restore has its own notes.
        result.issues += Self.notes(for: plan, windows: state.windows, unmoved: learned.unmoved,
                                    larger: reviewed?.workspaceIDs == nil ? largerWindows : []) { names[$0] ?? "An app" }
        let empty = document.slots.filter { !plan.hasOwnWindow($0.id) && !$0.prefer.isEmpty }
        var explained = Set(result.issues.compactMap(\.slotID))
        // A pane can wait for a window that another pane gives up for it. Then the reason is the one of the other pane.
        var others = missingAppReasons.filter { reason in !empty.contains { $0.id == reason.key } }.sorted { $0.key < $1.key }.map(\.value)
        // The window is there, but it did not move into its pane.
        let refused = learned.refusedSlots.sorted { $0.key < $1.key }.filter { _, slot in
            missingAppReasons[slot] == nil && empty.contains { $0.id == slot }
        }
        for (id, slot) in refused {
            let issue = Self.unmovedNote(names[id] ?? "An app", slotID: slot)
            explained.insert(slot)
            if let index = result.issues.firstIndex(where: { $0.message == issue.message && $0.slotID == nil }) { result.issues[index] = issue }
            else { result.issues.append(issue) }
        }
        for slot in empty where !refused.contains(where: { $0.value == slot.id }) {
            guard var reason = missingAppReasons[slot.id] ?? others.popLast() else { continue }
            reason.slotID = slot.id
            explained.insert(slot.id)
            if !result.issues.contains(where: { $0.message == reason.message }) { result.issues.append(reason) }
        }
        // The user chose these apps. A window that did not come is never silent.
        if !automatic, reviewed?.workspaceIDs == nil {
            for pane in demand(of: document, in: state, plan: plan, choices: explicitChoices).panes where pane.app == nil && !explained.contains(pane.slotID) {
                let issue = SavedLayoutApplyIssue(.notRunning, "No window of \(applicationName(pane.apps[0])) came.", slotID: pane.slotID)
                if !result.issues.contains(where: { $0.message == issue.message }) { result.issues.append(issue) }
            }
        }
        result.issues += gatheringNotes
        // An extra alone in a pane because the saved tab floated was not the user's selection.
        var extrasInFront = Set<WindowID>()
        if case let .tabbed(session) = plan.targetSession {
            for pane in session.panes where pane.tabs.contains(where: plan.assignments.values.contains) {
                if let selected = pane.selected, plan.extras[selected] != nil { extrasInFront.insert(selected) }
            }
        }
        // The first Apply can create the session. Read the committed identity
        // from the model, without a second window inventory.
        if applies {
            rememberedAssignments[desktop] = .init(document: document, windows: plan.assignments,
                                                     file: positionContext?.layoutURL, owner: committedSession(desktop),
                                                     extrasInFront: extrasInFront)
            noteApplied(desktop)
        }
        completedPlanPresentation = SavedLayoutPlanPresentation(document: document, plan: plan, windows: prepared.windows,
            workArea: display.visibleFrame, groups: appGroupsStore?.document ?? .init(),
            resolvedBundleIDs: appGroupsStore?.resolvedBundleIDs ?? [:], name: { [self] in applicationName($0) },
            windowName: { names[$0] ?? "An app" },
            uninstalledBundleIDs: Set(document.slots.flatMap { (appGroupsStore?.document ?? .init()).expand($0.prefer,
                resolvedBundleIDs: appGroupsStore?.resolvedBundleIDs ?? [:]).bundleIDs }.filter { application($0) == nil }),
            movedFrom: prepared.transfers.mapValues { displayName($0.source.displayID, state.displays) },
            following: follows && followingIssue == nil)
        completedPlanPresentation?.issues = result.issues
        if automatic {
            // A large window is already here. Count only unmet preferences without a reason of their own.
            let explained = Set(result.issues.compactMap(\.slotID))
            let missing = demand(of: document, in: state, plan: plan, choices: [:]).panes.filter {
                $0.app == nil && !explained.contains($0.slotID)
            }.count
            if missing > 0 {
                let note = missing == 1 ? " · 1 window missing" : " · \(missing) windows missing"
                completedPlanPresentation?.summary += note
                completedPlanPresentation?.title += note
            }
        }
        // The windows that just came can already have their places.
        if broughtWindows { completedPlanPresentation?.alreadyArranged = false }
        return result
    }

    /// A repeat keeps the live vacancy IDs and Focus-return memory. Slot policy stays positional.
    private func sameFollowingPolicy(_ current: FollowedLayout?, _ proposed: FollowedLayout?) -> Bool {
        guard let current, let proposed else { return current == nil && proposed == nil }
        guard current.layoutFileID == proposed.layoutFileID, current.layoutName == proposed.layoutName,
              current.shape.mode == proposed.shape.mode, current.shape.topology == proposed.shape.topology,
              current.slots.count == proposed.slots.count else { return false }
        return zip(current.slots, proposed.slots).allSatisfy { old, new in
            old.slotID == new.slotID && old.preferences == new.preferences
                && current.shape.anchors.firstIndex(of: old.anchor) == proposed.shape.anchors.firstIndex(of: new.anchor)
        }
    }

    /// One transaction retains every participant's original frame and the original session.
    private func commitProgress(_ plan: SavedLayoutApplyPlan, desktop: SavedLayoutDesktop,
                                state: SavedLayoutApplySnapshot, isCurrent: @escaping @MainActor () -> Bool,
                                result: inout SavedLayoutApplyResult) async -> Bool {
        let started = uptime()
        defer { record(.commit, since: started) }
        let participantIDs = Set(plan.assignments.values).union(plan.placements.map(\.windowID)).union(plan.extras.compactMap {
            switch $0.value { case .tab, .addedAsPane: $0.key; case .floating, .untouched: nil }
        })
        let participants = state.windows.filter { participantIDs.contains($0.id) }
        let baseline = Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0.frame) })
        var checkpoint: UUID?
        var didCommit = false
        let previousUndo = undos[desktop.displayID]
        let previousOrder = undoOrder
        let previousCheckpoint = runCheckpoint
        let repeated = previousCheckpoint == .none ? previousUndo.flatMap { undoSessionChanged($0) ? nil : ($0, positionUndos[$0.id]) } : nil
        defer {
            if let checkpoint {
                let latest = finishUndoCheckpoint(checkpoint, on: desktop.displayID, didCommit: didCommit)
                // A repeat that moves nothing keeps the Undo of the Apply before it.
                if didCommit, let (undo, positions) = repeated, let latest,
                   latest.sessions[desktop.displayID] == state.sessions[desktop.displayID],
                   baseline.allSatisfy({ id, frame in
                       undo.frames[id] != nil
                           && latest.windows.first { $0.id == id }?.frame.approximatelyEquals(frame, tolerance: 2) == true
                   }) {
                    undos[desktop.displayID] = undo; undoOrder = previousOrder; runCheckpoint = .none
                    positionUndos[undo.id] = positions
                }
            }
        }
        if !plan.placements.isEmpty || plan.needsSessionUpdate == true {
            // An earlier try of this run that could not put every window back holds the frames to undo to.
            let first = previousCheckpoint == .available ? previousUndo : nil
            guard let document = lastDocument else { return false }
            let touched = Set(state.requestedTransfers.values.map(\.source)).union([desktop])
            let before = Dictionary(uniqueKeysWithValues: touched.map { ($0, SavedLayoutUndoStructure(state.sessions[$0.displayID] ?? .manual)) })
            // A desktop that only an earlier try took windows from keeps that try's record of it.
            let carried = (first?.committedSessions ?? [:]).filter { !touched.contains($0.key) }
            let committed = before.merging(carried) { current, _ in current }
            var planned = committed; planned[desktop] = .init(plan.targetSession)
            var adaptiveSources = first?.adaptiveSources ?? [:]
            for source in state.requestedTransfers.values.map(\.source) where adaptiveSources[source] == nil {
                if let session = state.sessionOwners?[source.displayID], session.mode == .bento { adaptiveSources[source] = session }
            }
            var record = UndoRecord(id: UUID(), desktop: desktop, document: document, fileID: layoutFileID,
                layoutURL: lastLayoutURL, frames: baseline.merging(first?.frames ?? [:]) { _, original in original },
                session: first?.session ?? state.sessions[desktop.displayID] ?? .manual,
                owner: first.map(\.owner) ?? state.sessionOwners?[desktop.displayID],
                processes: Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0.processIdentifier) })
                    .merging(first?.processes ?? [:]) { now, _ in now },
                workspace: state.reviewedWorkspaceIDs.map { ($0, state.workspaceBindingRevision) },
                transfers: state.requestedTransfers.merging(first?.transfers ?? [:]) { _, original in original }, adaptiveSources: adaptiveSources,
                committedSessions: committed, plannedSessions: planned)
            // This try does not write there, so a change to it expires Undo even before this try finishes.
            record.observedCommit = Set(carried.keys)
            let brought = broughtWindows ? participants.filter { !earlierWindows.contains($0.id) && state.requestedTransfers[$0.id] == nil } : []
            record.stays = Set((first?.stays ?? []) + brought.map(windowApplicationName)).sorted()
            checkpoint = record.id
            undos[desktop.displayID] = record
            undoOrder.removeAll { $0 == desktop.displayID }; undoOrder.append(desktop.displayID)
            noteApplied(desktop)
            runCheckpoint = .available
            var proposed = state
            // A previous try or a transfer can still need Undo. Display recovery
            // owns only the windows that started on this display.
            if previousCheckpoint == .none, record.workspace == nil, record.transfers.isEmpty,
               let original = state.displays.first(where: { $0.id == desktop.displayID })?.frame {
                proposed.didRecoverDisplay = { [weak self, id = record.id] in
                    self?.finishDisplayRollback(id, on: desktop, original: original, earlier: repeated, order: previousOrder)
                }
            }
            proposed.adaptiveSources = record.adaptiveSourceByWindow
            sourceDisplayIDs = Set(adaptiveSources.keys.map(\.displayID))
            defer { sourceDisplayIDs = [] }
            // isCurrent already checks stability, readiness, generation and Space
            // in one destination snapshot. Do not read it twice for each write.
            guard await commitValidated(plan, desktop, proposed, isCurrent) else {
                // The model's preflight refusal happens before any write and keeps the older Undo.
                if case let .beforeWrite(reason, retry) = precommitRefusal {
                    undos[desktop.displayID] = previousUndo; undoOrder = previousOrder; runCheckpoint = previousCheckpoint
                    canTryAgain = retry
                    result.issues.append(.init(.other, reason))
                    return false
                }
                placedWindows.formUnion(state.requestedTransfers.keys)
                // Tabbed places each tab, also one that already fits.
                if case .tabbed = plan.targetSession { placedWindows.formUnion(baseline.keys) }
                else { placedWindows.formUnion(plan.placements.map(\.windowID)) }
                var displayChanged = false
                if case .displayChanged = precommitRefusal { displayChanged = true }
                let after = try? snapshot()
                let displaced = after.map { after in Set(baseline.filter { id, frame in
                    after.windows.first(where: { $0.id == id })?.frame.approximatelyEquals(frame, tolerance: 2) != true
                }.keys) }
                let unchanged = displaced?.isEmpty == true
                // If only windows that Apply did not place are elsewhere, someone else moved them. Then it has nothing to undo.
                let rolledBack = unchanged || !displayChanged && displaced?.isDisjoint(with: placedWindows) == true
                    && after.map { recoveryIsComplete(on: before, from: state, to: $0) } == true
                // Automatic Apply never writes over a window that something else moved.
                canTryAgain = unchanged || !state.isAutomatic && after.map { after in
                    baseline.keys.allSatisfy { id in after.windows.contains { $0.id == id } }
                } ?? false
                let expired = expiredUndoIDs.contains(record.id) || !undoBindingsAreCurrent(record)
                if rolledBack {
                    undos[desktop.displayID] = previousUndo; undoOrder = previousOrder; runCheckpoint = previousCheckpoint
                    // A replacement can have the same frame. Keep an earlier Undo only for unaffected windows.
                    if expired, let previousUndo {
                        let shared = Set(previousUndo.frames.keys).intersection(baseline.keys)
                        if !shared.isEmpty, !workspaceBindingsAreCurrent(shared, state.workspaceBindingRevision) {
                            expiredUndoIDs.insert(previousUndo.id)
                            runCheckpoint = .none
                        }
                    }
                } else {
                    // Undo leaves the windows alone that Apply did not place. Tabbed needs all of its windows back,
                    // and macOS can move any window for a display change.
                    if !displayChanged, record.session.mode != .tabbed {
                        undos[desktop.displayID]?.frames = record.frames.filter { placedWindows.contains($0.key) }
                    }
                    awaitReturns(for: desktop.displayID, asOf: after)
                }
                if expired {
                    canTryAgain = false
                    result.issues.append(.init(.other, SavedLayoutCommitRefusal.windowsChanged.message))
                    return false
                }
                // An earlier try can have left windows where the layout put them.
                let note = !rolledBack || previousCheckpoint == .available ? Self.leftInPlace : broughtWindows || !gatheringNotes.isEmpty ? "" : " Nothing was moved."
                if let reason = precommitRefusal {
                    if case .displayChanged = reason {} else { canTryAgain = false }
                    result.issues.append(.init(.other, reason.message + (note == Self.leftInPlace ? note : "")))
                    return false
                }
                let refusals = Self.refusals(of: plan, in: after, refused: refusedSizes,
                    names: { [self] in windowApplicationName($0) })
                result.issues.append(.init(.couldNotFit, (refusals.isEmpty ? "The windows did not stay in their panes." : refusals.joined(separator: " ")) + note))
                return false
            }
        } else {
            // A settled Apply can change following without moving a window or replacing Undo.
            var target = LayoutSession(displayID: desktop.displayID, mode: plan.targetSession.mode)
            switch plan.targetSession {
            case .manual: break
            case let .bento(state): target.bentoState = state
            case let .tabbed(state): target.tabbedState = state
            }
            let following = state.followingIntent.make(plan: plan, session: target)
            if !sameFollowingPolicy(state.followedLayouts[desktop.displayID], following) {
                guard await commitValidated(plan, desktop, state, isCurrent) else {
                    switch precommitRefusal {
                    case .bindingChanged, .windowsChanged, .beforeWrite(_, false): break
                    default: canTryAgain = true
                    }
                    result.issues.append(.init(.other, precommitRefusal?.message ?? "The desktop changed while applying."))
                    return false
                }
            }
        }
        didCommit = true
        if !state.isAutomatic { focusPlannedTab(plan.targetSession, desktop) }
        if let followingIssue { result.issues.append(.init(.other, followingIssue)) }
        rememberPositions(plan, on: desktop)
        // Only the checkpoint of this Apply tells what it moved. An earlier Apply's Undo can still be there.
        let transfers = runCheckpoint == .available ? undos[desktop.displayID]?.transfers ?? [:] : [:]
        let moved = Set(plan.assignments.filter { _, id in transfers[id]?.reusesExistingWindow == true }.keys)
        for slot in plan.assignments.keys { slotStatuses[slot] = moved.contains(slot) ? .moved : .placed }
        result.movedSlots = moved
        result.placedSlots = Set(plan.assignments.keys)
        result.placed = plan.assignments.count
        return true
    }

    /// Whether a stopped Apply left these desktops as they were. The model suspends the session when it cannot put
    /// every window back. A window can then still show its old frame while its app owes an answer.
    private func recoveryIsComplete(on desktops: [SavedLayoutDesktop: SavedLayoutUndoStructure],
                                    from state: SavedLayoutApplySnapshot, to after: SavedLayoutApplySnapshot) -> Bool {
        desktops.allSatisfy { desktop, session in
            let display = desktop.displayID
            return after.observation.currentSpace(on: display) == desktop.spaceID && !after.suspendedDisplays.contains(display)
                && after.sessionOwners?[display]?.id == state.sessionOwners?[display]?.id
                && SavedLayoutUndoStructure(after.sessions[display] ?? .manual) == session
        }
    }

    private func rememberPositions(_ plan: SavedLayoutApplyPlan, on desktop: SavedLayoutDesktop) {
        guard let context = positionContext, runCheckpoint == .available, let undo = undos[desktop.displayID],
              let latest = try? snapshot(), let area = latest.displays.first(where: { $0.id == desktop.displayID })?.visibleFrame else { return }
        let frames = plan.assignments.reduce(into: [String: NormalizedRect]()) { result, assignment in
            guard let window = latest.windows.first(where: { $0.id == assignment.value && $0.displayID == desktop.displayID }),
                  let frame = try? NormalizedRect(frame: window.frame, in: area).validated() else { return }
            result[assignment.key] = frame
        }
        guard !frames.isEmpty else { return }
        // An older display's Undo must not overwrite a newer run's hints for the same file.
        positionUndos = positionUndos.filter { id, value in
            id == undo.id || value.context.file != context.file || value.context.store.url != context.store.url
        }
        let previous = context.store.frames(for: context.file)
        let slots = Set(lastDocument?.slots.map(\.id) ?? [])
        var history = positionUndos[undo.id] ?? PositionUndo(context: context,
            previous: previous, recorded: previous.filter { slots.contains($0.key) })
        history.recorded.merge(frames) { _, latest in latest }
        context.store.set(history.recorded, for: context.file)
        positionUndos[undo.id] = history
        let live = Set(undos.values.map(\.id))
        positionUndos = positionUndos.filter { live.contains($0.key) }
    }

    private static func unmovedNote(_ name: String, slotID: String? = nil) -> SavedLayoutApplyIssue {
        .init(.fixedSize, "\(name) did not move, so it stays where it is.", slotID: slotID)
    }

    /// What BetterTile did about a window that could not get its place.
    private static func notes(for plan: SavedLayoutApplyPlan, windows: [WindowSnapshot], unmoved: Set<WindowID>, larger: Set<WindowID>,
                              name: (WindowID) -> String) -> [SavedLayoutApplyIssue] {
        plan.oversized.sorted().map { id in
            guard plan.extras[id] == .floating else {
                return .init(.couldNotFit, "\(name(id)) is larger than this display.")
            }
            return windows.first { $0.id == id }?.constraints.isResizable == false
                ? .init(.fixedSize, "\(name(id)) has a fixed size, so it floats.")
                : .init(.couldNotFit, "\(name(id)) is larger than its pane, so it floats.")
        } + unmoved.sorted().filter { plan.extras[$0] != nil }.map { unmovedNote(name($0)) }
            + larger.subtracting(plan.oversized).sorted().map { .init(.couldNotFit, WindowGathering.Reason.noRoom.text([name($0)])) }
    }

    /// "Font Book needs 532 pt of height; pane is 484." for each placed window whose minimum, as known
    /// after the failed attempt, exceeds the pane that the layout gave it.
    private static func refusals(of plan: SavedLayoutApplyPlan, in state: SavedLayoutApplySnapshot?,
                                 refused: [WindowID: BTSize], names: (WindowSnapshot) -> String) -> [String] {
        guard let state else { return [] }
        return plan.placements.sorted { $0.windowID < $1.windowID }.flatMap { placement -> [String] in
            guard let window = state.windows.first(where: { $0.id == placement.windowID }) else { return [] }
            let name = names(window)
            // The learned minimum, or the size the window kept when the pane asked for less.
            let kept = refused[window.id] ?? BTSize(width: 0, height: 0)
            let minimum = BTSize(width: max(window.constraints.minimumSize.width, kept.width),
                                 height: max(window.constraints.minimumSize.height, kept.height))
            var found: [String] = []
            if minimum.width > placement.frame.size.width + 0.5 {
                found.append("\(name) needs \(Int(minimum.width.rounded(.up))) pt of width; pane is \(Int(placement.frame.size.width.rounded(.down))).")
            }
            if minimum.height > placement.frame.size.height + 0.5 {
                found.append("\(name) needs \(Int(minimum.height.rounded(.up))) pt of height; pane is \(Int(placement.frame.size.height.rounded(.down))).")
            }
            return found
        }
    }

    private func updateSlotStatuses(_ result: SavedLayoutApplyResult, presentation: SavedLayoutPlanPresentation?) {
        for (id, outcome) in result.slots {
            switch outcome {
            case .placed: slotStatuses[id] = result.movedSlots.contains(id) ? .moved : .placed
            case let .skipped(issue): slotStatuses[id] = .failed(reason: issue.message)
            }
        }
        for id in presentation?.emptySlots ?? [] { slotStatuses[id] = .empty }
    }

    private func publish(_ value: SavedLayoutApplyResult, document: SavedLayoutDocument, displayID: DisplayID,
                         automatic: Bool = false, retryChoices: [String: WindowID]? = nil,
                         deferAutomaticFeedback: Bool = false) {
        var result = value
        result.recordSlots(document.slots.map(\.id))
        updateSlotStatuses(result, presentation: completedPlanPresentation)
        let repeatPolicy = SavedLayoutApplyPolicy.settledRepeat(layout: document.name, arrangedSummary: completedPlanPresentation?.summary ?? "no windows to arrange")
        lastRun = .init(layoutName: document.name,
            offersUndo: completedPlanPresentation?.alreadyArranged == true ? repeatPolicy.offersUndo : runCheckpoint == .available,
            date: Date(), displayID: displayID, result: result, planPresentation: completedPlanPresentation,
            needsSaveForFollowing: layoutFileID == nil && document.requestsFollowing, retryChoices: retryChoices)
        lastRunUndoID = runCheckpoint == .available ? undos[displayID]?.id : nil
        lastRunAutomatic = automatic
        deferredAutomaticRuns[displayID] = deferAutomaticFeedback && runCheckpoint != .none ? lastRun : nil
        if silentRun { planRevision &+= 1; message = lastRun?.presentation.message }
        else { publishCurrentRun() }
    }

    /// Refresh every surface from the one result projection, preserving run identity and Undo.
    private func publishCurrentRun() {
        planRevision &+= 1
        guard let run = lastRun else { return }
        message = run.presentation.message
        presentResult(run, automatic: lastRunAutomatic)
    }

    /// Replay only completed, changed runs, without applying again or replacing Last run.
    func presentDeferredAutomaticResults(whileAvailable sessionIsAvailable: () -> Bool) {
        for display in deferredAutomaticRuns.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard sessionIsAvailable() else { return }
            guard var run = deferredAutomaticRuns.removeValue(forKey: display) else { continue }
            run.offersUndo = run.offersUndo && canUndo(run)
            presentResult(run, automatic: true)
        }
    }

    func discardDeferredAutomaticResults() { deferredAutomaticRuns.removeAll() }

    private func presentResult(_ run: SavedLayoutRun, automatic: Bool) {
        let presentation = run.presentation
        var detail = presentation.pillDetail
        if !presentation.summary.isEmpty, presentation.title.contains(presentation.summary), detail.hasPrefix(presentation.summary) {
            detail = String(detail.dropFirst(presentation.summary.count)).trimmingCharacters(in: .init(charactersIn: " ·\n"))
        }
        feedback(.init(title: presentation.title, detail: detail == "Already arranged." || detail.isEmpty ? nil : detail,
                       kind: Self.pillKind(presentation.severity), displayID: run.displayID, isApply: true,
                       offersUndo: run.offersUndo, automatic: automatic))
    }

    /// Apply describes recovery in plain words; JSON paths belong in the file editor.
    static func failureMessage(_ error: any Error) -> String {
        if let validation = error as? SavedLayoutValidationError {
            return validation.issues.map(\.message).joined(separator: "\n")
        }
        return error.localizedDescription
    }

    static func pillKind(_ severity: SavedLayoutResultPresentation.Severity) -> ResultPillFeedback.Kind {
        switch severity { case .success: .success; case .warning: .warning; case .failure: .failure }
    }

    /// Undo fills no panes, so its result names the action and the reason only.
    private func publishUndoError(_ error: any Error) {
        let stopped = error is CancellationError
        // The last step can be over before the stop counts.
        let reason = stopped ? "The windows stay where they are now." : Self.failureMessage(error)
        message = stopped ? Self.undoCancelled : reason
        feedback(.init(title: stopped ? Self.undoCancelled : "Couldn’t undo the layout", detail: reason,
                       kind: stopped ? .warning : .failure, displayID: nil, isApply: false))
    }

    /// Whether a Saved Layout is being applied there. An Undo that the user chooses meanwhile belongs to it.
    /// - Parameter displayID: Nil for any display.
    func isApplyingLayout(on displayID: DisplayID?) -> Bool {
        isApplying && appliesSavedLayout && (displayID == nil || applyingDisplay == nil || displayID == applyingDisplay)
    }

    /// Undoes the Apply that is the last one when the user asks. It waits for a command that still runs.
    func startUndo(displayID: DisplayID? = nil) {
        let isForRunningApply = isApplyingLayout(on: displayID), asked = displayID ?? lastUndoDisplay
        // The running Apply can already be placing windows. Its own Undo then exists.
        let before = isForRunningApply ? undosBeforeApply : undos.mapValues(\.id)
        let id = asked.flatMap { before[$0] }
        guard id != nil || isForRunningApply, id == nil || id != startedUndo else { return }
        // Undo has its own destination. Confirm that the display has settled when
        // Undo can start, after any desktop visits by the preceding command.
        let display = isForRunningApply ? displayID ?? applyingDisplay ?? lastUndoDisplay : asked
        let wait = Answer(check: whenSettled(on: display), dropped: { [weak self] in self?.publishUndoError(CancellationError()) })
        whenIdle(.undo, named: "Undo Apply", after: wait) { [weak self] arrived in
            guard let self else { return }
            guard arrived else { return publishUndoError(SavedLayoutFileError(message: Self.unconfirmedDesktop)) }
            let display = isForRunningApply ? displayID ?? applyingDisplay ?? lastUndoDisplay : asked
            guard let display, let now = undos[display]?.id, (now == before[display]) != isForRunningApply else {
                if isForRunningApply && broughtWindows {
                    message = "Apps stay open and the windows brought here stay on this desktop."
                    return feedback(.init(title: "No arrangement to undo", detail: message, kind: .warning,
                                          displayID: displayID ?? asked, isApply: false))
                }
                message = isForRunningApply ? "The layout changed nothing, so there is nothing to undo." : Self.undoExpired
                return feedback(.init(title: "Couldn’t undo the layout", detail: message, kind: .failure, displayID: displayID ?? asked, isApply: false))
            }
            startPending = true
            appliesSavedLayout = false
            startedUndo = now
            task = Task {
                startPending = false
                if !Task.isCancelled { await undoLastApply(displayID: display) }
                startedUndo = nil
                runNextAction()
            }
        }
    }
    /// The Undo that runs. A second click means the same one.
    private var startedUndo: UUID?
    /// Also on the way to the desktop of the Undo and back.
    var isUndoing: Bool { startedUndo != nil }
    private var applyingDisplay: DisplayID?
    /// The Undo of each display when the Apply that runs, or ran last, began.
    private var undosBeforeApply: [DisplayID: UUID] = [:]

    /// Undoes the last Apply on `displayID`, or the most recent one when no display is named.
    func undoLastApply(displayID: DisplayID? = nil) async {
        guard !isRunning else { return }
        let key = displayID ?? lastUndoDisplay ?? lastDesktop?.displayID
        guard let key, let applied = undos[key] else {
            message = displayID == nil ? "There is no Apply to undo." : "There is no Apply to undo on this display."
            return
        }
        var start: [SavedLayoutDesktop] = []
        var problem: (any Error)?
        if let goTo, !undoSessionChanged(applied) {
            isGathering = true
            do {
                for desktop in applied.committedSessions.keys.sorted(by: { $0.displayID < $1.displayID }) where !shows(desktop) {
                    let here = shown(on: desktop.displayID)
                    try await goTo(desktop, false)
                    if let here { start.append(here) }
                }
            } catch { problem = error }
            isGathering = false
        }
        var left = problem == nil ? Self.tries : 0
        while left > 0 {
            left -= 1
            guard let undo = undos[key], undo.id == applied.id else { problem = SavedLayoutFileError(message: Self.undoExpired); break }
            let notices = lateNotices
            switch await restore(undo, on: key) {
            case .restored: return
            case .unchanged: (problem, left) = (nil, 0)
            case .failed(let reason):
                problem = reason
                // Only a notice that came meanwhile is a reason to try again.
                if notices == lateNotices || Task.isCancelled { left = 0 }
            }
        }
        // An Undo that changed nothing ends where the user was, unless they went on themselves.
        isGathering = true
        for desktop in start where shown(on: desktop.displayID).map({ applied.committedSessions[$0] != nil }) == true { await goBack(desktop) }
        isGathering = false
        if let problem { publishUndoError(problem) }
    }

    private enum UndoEnd { case restored, unchanged, failed(any Error) }

    private func restore(_ undo: UndoRecord, on key: DisplayID) async -> UndoEnd {
        guard let token = begin() else { return .restored }
        appliesSavedLayout = false
        var restoration = undo.committedSessions
        restoration[undo.desktop] = .init(undo.session)
        undoRestoration = (undo.id, restoration)
        var committedUndoSession = false
        defer {
            // Exact hidden-tab frame verification can fail after our session restore succeeded.
            // Keep the original restore targets available for retry against that restored session.
            if committedUndoSession, var remaining = undos[key], remaining.id == undo.id, !expiredUndoIDs.contains(undo.id),
               let after = try? snapshot() {
                updateUndoDesktops(after.observation, displays: after.displays, sessions: after.sessions)
                for desktop in remaining.committedSessions.keys where after.observation.currentSpace(on: desktop.displayID) == desktop.spaceID {
                    remaining.committedSessions[desktop] = .init(after.sessions[desktop.displayID] ?? .manual)
                }
                undos[key] = remaining
            }
            undoRestoration = nil
            end()
        }
        precommitRefusal = nil
        followingIssue = nil
        do {
            // The checks below say why it is not ready.
            try? await waitUntilReady(token, desktop: undo.desktop, sessionIsAvailable: { true })
            try Task.checkCancellation()
            var state = try snapshot()
            updateUndoDesktops(state.observation, displays: state.displays, sessions: state.sessions)
            if let reason = undoRefusal(undo) { throw SavedLayoutFileError(message: reason) }
            // Undo must keep the original bindings through placement and recovery.
            if let workspace = undo.workspace {
                state.reviewedWorkspaceIDs = workspace.ids
                state.workspaceBindingRevision = workspace.revision
            }
            state.undoneSession = undo.owner
            state.adaptiveSources = undo.adaptiveSourceByWindow
            // These need no other write, but the rest of Undo still depends on them.
            let returned = try returnedTransfers(of: undo, in: state)
            state.requestedTransfers = undo.transfers.filter { returned[$0.key] == nil }.mapValues(\.reversed)
            state.followingIntent = .end
            guard state.observation.currentSpace(on: undo.desktop.displayID) == undo.desktop.spaceID,
                  let display = state.displays.first(where: { $0.id == undo.desktop.displayID }),
                  current(token, desktop: undo.desktop) else {
                throw SavedLayoutFileError(message: Self.undoNeedsItsDesktop)
            }
            let desktop = undo.desktop
            let ids = Set(state.windows.filter { window in
                window.displayID == desktop.displayID
                    && (undo.processes[window.id] == nil || undo.processes[window.id] == window.processIdentifier)
                    && state.observation.windowMembership[window.id].map { $0.isEmpty || $0 == [desktop.spaceID] } != false
            }.map(\.id))
            let pending = undo.frames.filter { returned[$0.key] == nil }
            guard Set(pending.keys).isSubset(of: ids) else { throw SavedLayoutFileError(message: "A window of the layout is no longer on this desktop, so nothing was moved.") }
            ownedDisplayID = desktop.displayID
            sourceDisplayIDs = Set(undo.adaptiveSources.keys.map(\.displayID))
            let placements = pending.map { Placement(windowID: $0.key, frame: $0.value) }
            let restoredMembers: Set<WindowID>
            switch undo.session {
            case .manual: restoredMembers = []
            case let .bento(layout): restoredMembers = Set(layout.root?.windowIDs ?? []).union(layout.floatingWindowIDs)
            case let .tabbed(layout): restoredMembers = layout.windowIDs.union(layout.floatingWindowIDs)
            }
            let plan = SavedLayoutApplyPlan(assignments: [:], placements: placements,
                extras: Dictionary(uniqueKeysWithValues: ids.subtracting(restoredMembers).map { ($0, .untouched) }),
                targetSession: undo.session, needsSessionUpdate: true)
            guard display.visibleFrame.size.width > 0, await commit(plan, desktop, state, { [weak self] in
                guard let self, self.current(token, desktop: desktop, generation: state.generation, holding: returned),
                      self.returnedBindingsAreCurrent(Set(returned.keys), asOf: state.workspaceBindingRevision) else { return false }
                return self.undoRefusal(undo) == nil
            }) else {
                try Task.checkCancellation()
                throw SavedLayoutFileError(message: undoRefusal(undo) ?? precommitRefusal?.message ?? "Undo could not restore the previous frames.")
            }
            committedUndoSession = true
            focusPlannedTab(undo.session, desktop)
            rememberedAssignments[desktop]?.owner = nil
            // Hidden Tabbed windows are best effort in the shared transaction. Exact Undo
            // promises every recorded frame, so verify all of them with a fresh inventory.
            let restored = try snapshot()
            guard undoBindingsAreCurrent(undo) else { throw SavedLayoutFileError(message: Self.undoExpired) }
            let unrestored = undo.frames.keys.sorted().filter { id in
                restored.windows.first(where: { $0.id == id })?.frame.approximatelyEquals(undo.frames[id]!, tolerance: 2) != true
            }
            if !unrestored.isEmpty {
                let names = unrestored.map { id in
                    (restored.windows.first(where: { $0.id == id }) ?? state.windows.first(where: { $0.id == id }))
                        .map(windowApplicationName) ?? "An app"
                }
                throw SavedLayoutFileError(message: ListFormatter.localizedString(byJoining: names) + " didn’t go back to " + (names.count == 1 ? "its place." : "their places."))
            }
            if let history = positionUndos.removeValue(forKey: undo.id) {
                history.context.store.restore(history.previous, for: history.context.file, ifCurrent: history.recorded)
            }
            undos[key] = nil
            expiredUndoIDs.remove(undo.id)
            undoOrder.removeAll { $0 == key }
            let alreadyInPlace = undo.frames.allSatisfy { id, frame in
                state.windows.first { $0.id == id }?.frame.approximatelyEquals(frame, tolerance: 2) == true
            }
            message = !undo.stays.isEmpty
                ? ListFormatter.localizedString(byJoining: undo.stays) + (undo.stays.count == 1 ? " stays" : " stay") + " on this desktop."
                : alreadyInPlace ? "The windows were already in place." : Self.applyUndone
            let unchanged = alreadyInPlace && (state.sessions[key] ?? .manual) == undo.session
            feedback(.init(title: unchanged ? "Windows already in place" : "Saved Layout undone",
                           detail: unchanged && undo.stays.isEmpty ? nil : message, kind: .success,
                           displayID: desktop.displayID, isApply: false))
            return unchanged ? .unchanged : .restored
        } catch {
            if ownedDisplayID != nil { awaitReturns(for: key, asOf: try? snapshot()) }
            return .failed(error)
        }
    }
}


/// Lets AppKit deliver queued keys after synchronous AX writes, before Apply publishes success.
/// Observe the next idle input turn; a busy or stopped run loop must not hold the transaction forever.
@MainActor final class SavedLayoutInputTurn {
    typealias Observe = (@escaping @MainActor () -> Void) -> () -> Void
    private let clock: BetterTileClock
    private let observe: Observe
    private var continuation: CheckedContinuation<Bool, Never>?
    private var removeObserver: (() -> Void)?
    private var deadline: Task<Void, Never>?

    init(clock: BetterTileClock = .live, observe: Observe? = nil) {
        self.clock = clock; self.observe = observe ?? Self.observeNativeTurn
    }

    func wait() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                removeObserver = observe { self.finish(true) }
                let clock = clock
                deadline = Task { [weak self] in
                    do {
                        try await clock.sleep(for: .seconds(1))
                        self?.finish(false)
                    } catch { /* The input turn completed or the Apply was cancelled. */ }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(false) }
        }
    }

    private func finish(_ observed: Bool) {
        guard let pending = continuation else { return }
        continuation = nil
        removeObserver?(); removeObserver = nil
        deadline?.cancel(); deadline = nil
        pending.resume(returning: observed)
    }

    private static func observeNativeTurn(_ ready: @escaping @MainActor () -> Void) -> () -> Void {
        let runLoop = CFRunLoopGetMain()
        guard let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault,
            CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max, { _, _ in
                MainActor.assumeIsolated {
                    // The run loop can become idle inside nextEvent, before NSApplication
                    // dispatches its queued events. Dispatch that queue in order through
                    // the normal local monitors and responders before accepting the turn.
                    // nil does not wait for future input. A saturated queue instead hits
                    // the existing deadline; continuous input cannot hold Apply forever.
                    if Self.serviceQueuedInput() { ready() }
                }
            }) else { return {} }
        CFRunLoopAddObserver(runLoop, observer, .commonModes)
        CFRunLoopWakeUp(runLoop)
        return { CFRunLoopRemoveObserver(runLoop, observer, .commonModes) }
    }

    /// Scheduling the turn and servicing its queue are separate boundaries.
    /// Tests can supply an owned queue without waiting for global run-loop idleness.
    static func serviceQueuedInput(
        nextEvent: () -> NSEvent? = { NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) },
        sendEvent: (NSEvent) -> Void = { NSApp.sendEvent($0) }
    ) -> Bool {
        for _ in 0..<256 {
            guard let event = nextEvent() else { return true }
            sendEvent(event)
        }
        return false
    }
}
