import Foundation
import Testing
@testable import BetterTileCore

/// A 1920x1080 display with the menu bar and Dock removed, matching the
/// machine the original report came from.
private let bounds = BTRect(x: 0, y: 0, width: 1920, height: 983)

private func partition(_ action: WindowAction) -> BTRect {
    action.partition!.frame(in: bounds)
}

/// macOS insets every tiled window by roughly 7pt per side when "Tiled windows
/// have margins" is on, which is the default.
private func withMacOSMargins(_ rect: BTRect, inset: Double = 7) -> BTRect {
    BTRect(
        x: rect.minX + inset,
        y: rect.minY + inset,
        width: rect.size.width - inset * 2,
        height: rect.size.height - inset * 2
    )
}

// MARK: - The reported failure

// MARK: - Every destination macOS offers

@Test(arguments: [
    WindowAction.leftHalf, .rightHalf, .topHalf, .bottomHalf,
    .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
    .maximize,
])
func everyRecognisedDestinationIsMatchedWithAndWithoutMargins(action: WindowAction) {
    let exact = partition(action)
    #expect(ExternalWindowChangeClassifier.matchDestination(exact, in: bounds) == action)
    #expect(
        ExternalWindowChangeClassifier.matchDestination(withMacOSMargins(exact), in: bounds) == action,
        "\(action) not recognised with macOS margins"
    )
}

// MARK: - Genuine divider work must still reach the fitter

/// The pivot that defines a divider drag: the right edge follows the pointer
/// while the left edge stays anchored.
@Test func draggingASharedEdgeIsStillADividerResize() {
    let change = ExternalWindowChangeClassifier.classify(
        expected: partition(.leftHalf),
        observed: BTRect(x: 0, y: 0, width: 1200, height: 983),
        in: bounds
    )
    #expect(change == .dividerResize)
}

/// A corner drag moves two edges, but one per axis, so each axis still has an
/// anchor.
@Test func aCornerResizeIsStillADividerResize() {
    let change = ExternalWindowChangeClassifier.classify(
        expected: BTRect(x: 0, y: 0, width: 960, height: 500),
        observed: BTRect(x: 0, y: 0, width: 1200, height: 700),
        in: bounds
    )
    #expect(change == .dividerResize)
}

// MARK: - Unrecognised movement

/// A title-bar drag moves both edges without changing size, regardless of
/// whether the window began in a tiled pane or at an arbitrary frame.
@Test(arguments: [
    (BTRect(x: 0, y: 0, width: 960, height: 983), BTRect(x: 300, y: 200, width: 960, height: 983)),
    (BTRect(x: 0, y: 0, width: 400, height: 400), BTRect(x: 700, y: 300, width: 400, height: 400)),
])
func aWindowCarriedWithoutResizingIsARelocation(frames: (BTRect, BTRect)) {
    #expect(ExternalWindowChangeClassifier.classify(expected: frames.0, observed: frames.1, in: bounds) == .relocation)
}

// MARK: - Matching hygiene

@Test func aFrameFarFromEveryDestinationMatchesNothing() {
    #expect(
        ExternalWindowChangeClassifier.matchDestination(
            BTRect(x: 240, y: 180, width: 700, height: 500),
            in: bounds
        ) == nil
    )
}

// MARK: - The shared partition table

// MARK: - Multi-pane layouts must not be restructured by a divider drag

/// Three equal columns. Dragging the first divider rightwards towards the middle
/// leaves column one looking exactly like a left half — same origin, same full
/// height, right edge within tolerance of the midpoint.
///
/// Routing that to the planner would take the `.leftHalf` root path, which drops
/// the source from the tree and reinserts it at the root, collapsing the two
/// columns the user never touched into the other half. The anchored left edge is
/// what keeps this on the divider path.
@Test(arguments: [940.0, 950.0, 958.0, 960.0, 972.0])
func aDividerDragInAThreeColumnSplitIsNeverASnapDestination(width: Double) {
    let a = WindowID(rawValue: "A"), b = WindowID(rawValue: "B"), c = WindowID(rawValue: "C")
    let state = BentoLayoutState(
        root: .partition(BentoPartition(
            axis: .vertical, weight: 1.0 / 3,
            first: .leaf(a),
            second: .partition(BentoPartition(axis: .vertical, weight: 0.5, first: .leaf(b), second: .leaf(c)))
        )),
        metrics: .gapless
    )
    let expected = Dictionary(
        uniqueKeysWithValues: state.placements(in: bounds).map { ($0.windowID, $0.frame) }
    )
    let change = ExternalWindowChangeClassifier.classify(
        expected: expected[a]!,
        observed: BTRect(x: 0, y: 0, width: width, height: bounds.size.height),
        in: bounds
    )
    #expect(change == .dividerResize, "a \(width)pt first column was treated as a snap destination")
}

// MARK: - End to end: the reported 90/10 split

private func twoPaneState(_ a: WindowID, _ b: WindowID) -> BentoLayoutState {
    BentoLayoutState(
        root: .partition(BentoPartition(axis: .vertical, weight: 0.5, first: .leaf(a), second: .leaf(b))),
        metrics: .gapless
    )
}

private let minimums: [WindowID: WindowConstraints] = [
    WindowID(rawValue: "A"): WindowConstraints(minimumSize: BTSize(width: 120, height: 80)),
    WindowID(rawValue: "B"): WindowConstraints(minimumSize: BTSize(width: 120, height: 80)),
]

/// The fix, end to end: classification routes the same observation to the
/// planner a BetterTile shortcut uses, which swaps the panes and leaves both at
/// half width.
@Test(arguments: [false, true])
func macOSRightHalfSwapsThePanesInsteadOfCollapsingThem(margins: Bool) throws {
    let a = WindowID(rawValue: "A")
    let b = WindowID(rawValue: "B")
    let state = twoPaneState(a, b)
    let baseline = Dictionary(uniqueKeysWithValues: state.placements(in: bounds).map { ($0.windowID, $0.frame) })
    let landed = margins ? withMacOSMargins(partition(.rightHalf)) : partition(.rightHalf)

    let change = ExternalWindowChangeClassifier.classify(
        expected: baseline[a]!,
        observed: landed,
        in: bounds
    )
    let action = try #require({ if case let .snapDestination(action) = change { action } else { nil } }())
    #expect(action == .rightHalf)

    let plan = try #require(
        BentoDropPlanner().plan(
            intent: .snap(action: action, frame: action.partition!.frame(in: bounds)),
            sourceWindowID: a,
            state: state,
            baselineFrames: baseline,
            constraints: minimums,
            contextWindowIDs: [a, b],
            in: bounds
        )
    )
    let placed = Dictionary(uniqueKeysWithValues: plan.placements.map { ($0.windowID, $0.frame) })
    #expect(placed[a] == partition(.rightHalf), "the moved window takes the right pane")
    #expect(placed[b] == partition(.leftHalf), "its neighbour takes the left pane")
    #expect(placed[b]?.size.width != 120, "nothing collapses to a minimum-width sliver")
}

// MARK: - Routing a batch of classified changes

private let w1 = WindowID(rawValue: "w1")
private let w2 = WindowID(rawValue: "w2")
private let w3 = WindowID(rawValue: "w3")

@Test func aRecognisedDestinationTakesPriorityOverDividerWork() {
    let route = ExternalChangeRouter.route([w1: .dividerResize, w2: .snapDestination(.rightHalf)])
    #expect(route == .snap(windowID: w2, action: .rightHalf))
}

/// A relocation with no recognised destination is usually a window mid-drag,
/// which its own gesture will settle. A divider change is actionable now, so it
/// wins rather than triggering a restore that would fight the drag.
@Test func dividerWorkWinsOverAnUnrecognisedRelocation() {
    let route = ExternalChangeRouter.route([w1: .relocation, w2: .dividerResize])
    #expect(route == .fitDividers([w2]))
}

@Test func aRelocationAloneRestoresTheLayout() {
    #expect(ExternalChangeRouter.route([w1: .relocation]) == .restoreLayout)
}

/// Two snaps in one flush must not depend on dictionary ordering.
@Test func competingSnapsResolveDeterministically() {
    let entries: [(WindowID, ExternalWindowChange)] = [
        (w3, .snapDestination(.leftHalf)),
        (w1, .snapDestination(.rightHalf)),
        (w2, .snapDestination(.maximize)),
    ]
    for order in [entries, Array(entries.reversed())] {
        var changes: [WindowID: ExternalWindowChange] = [:]
        for (id, change) in order { changes[id] = change }
        #expect(ExternalChangeRouter.route(changes) == .snap(windowID: w1, action: .rightHalf))
    }
}

// MARK: - macOS Window > Fill

/// Fill is a focus plan, not a partition. The classifier recognises it, the
/// router sends it to the snap path, and the planner asks for the peers it
/// covers to be minimized. Anything applying that plan has to honour the
/// minimize list, or the filled window sits on top of peers the tree still
/// calls tiled.
@Test func macOSFillRoutesToAFocusPlanThatMinimizesItsPeers() {
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")

    var state = BentoLayoutState()
    state.insert(a, in: bounds)
    state.insert(b, in: bounds)
    let tiled = Dictionary(
        uniqueKeysWithValues: state.placements(in: bounds).map { ($0.windowID, $0.frame) }
    )

    guard let tiledA = tiled[a] else {
        Issue.record("the layout did not place the first window")
        return
    }
    let change = ExternalWindowChangeClassifier.classify(
        expected: tiledA,
        observed: bounds,
        in: bounds,
        edgeTolerance: 6
    )
    #expect(change == ExternalWindowChange.snapDestination(.maximize))
    #expect(ExternalChangeRouter.route([a: change]) == .snap(windowID: a, action: .maximize))

    let plan = BentoDropPlanner().plan(
        intent: .snap(action: .maximize, frame: bounds),
        sourceWindowID: a,
        state: state,
        baselineFrames: tiled,
        constraints: [:],
        contextWindowIDs: [a, b],
        in: bounds
    )
    #expect(plan?.isFocusDrop == true)
    #expect(plan?.minimizedWindowIDs == [b])
    #expect(plan?.excludedWindowIDs == [b])
    #expect(plan?.placements.count == 1)
}
