import Foundation
import Testing
@testable import BetterTileCore

private let plannerDisplay = DisplayID(rawValue: "planner")
private let plannerBounds = BTRect(x: 0, y: 0, width: 1200, height: 800)

private func plannerWindow(
    _ name: String,
    frame: BTRect = plannerBounds,
    minimized: Bool = false
) -> WindowSnapshot {
    WindowSnapshot(
        id: WindowID(rawValue: name),
        processIdentifier: 1,
        frame: frame,
        displayID: plannerDisplay,
        isMinimized: minimized
    )
}

@Test func activationAdoptsAValidPartitionWithoutWritingFrames() {
    let left = plannerWindow("left", frame: BTRect(x: 0, y: 0, width: 600, height: 800))
    let right = plannerWindow("right", frame: BTRect(x: 600, y: 0, width: 600, height: 800))
    let result = BentoPlanner().plan(
        state: BentoRuntimeState(),
        observation: BentoObservation(bounds: plannerBounds, windows: [left, right], focusedWindowID: left.id),
        intent: .activate
    )

    #expect(!result.writesFrames)
    #expect(Set(result.state.layout.root?.windowIDs ?? []) == [left.id, right.id])
    #expect(result.placements.isEmpty)
}

@Test func activationAdoptsTouchingThirdsIntoAGappedBentoLayout() throws {
    let gaplessThirds = (0..<3).map { index in
        plannerWindow(
            "\(index)",
            frame: BTRect(x: Double(index) * 400, y: 0, width: 400, height: 800)
        )
    }
    let metrics = BentoLayoutMetrics(paneGap: 8)
    let result = BentoPlanner().plan(
        state: BentoRuntimeState(layout: BentoLayoutState(metrics: metrics)),
        observation: BentoObservation(
            bounds: plannerBounds,
            windows: gaplessThirds,
            focusedWindowID: gaplessThirds[0].id
        ),
        intent: .activate
    )

    guard case let .partition(root) = result.state.layout.root else {
        Issue.record("Expected the existing three-column topology to be preserved")
        return
    }
    #expect(root.axis == .vertical)
    #expect(root.children.flatMap(\.windowIDs) == gaplessThirds.map(\.id))
    #expect(root.ratios.allSatisfy { abs($0 - 1.0 / 3.0) < 0.000_001 })
    #expect(result.writesFrames)
    #expect(result.placements.count == 3)
    #expect(result.placements.allSatisfy {
        $0.frame.minX >= plannerBounds.minX
            && $0.frame.maxX <= plannerBounds.maxX
            && $0.frame.minY >= plannerBounds.minY
            && $0.frame.maxY <= plannerBounds.maxY
    })
}

@Test func retileRepairsExtremeThreeColumnRatiosToCanonicalThirds() throws {
    let widths = [480.0, 528.0, 192.0]
    var x = 0.0
    let windows = widths.enumerated().map { index, width in
        defer { x += width }
        return plannerWindow(
            "\(index)",
            frame: BTRect(x: x, y: 0, width: width, height: 800)
        )
    }
    let stored = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        children: windows.map { .leaf($0.id) },
        ratios: [0.4, 0.44, 0.16]
    )))
    let result = BentoPlanner().plan(
        state: BentoRuntimeState(layout: stored),
        observation: BentoObservation(
            bounds: plannerBounds,
            windows: windows,
            focusedWindowID: windows[0].id
        ),
        intent: .retile
    )

    guard case let .partition(root) = result.state.layout.root else {
        Issue.record("Expected the three-column recovery topology")
        return
    }
    #expect(root.ratios.allSatisfy { abs($0 - 1.0 / 3.0) < 0.000_001 })
    #expect(result.placements.map(\.frame.size.width).allSatisfy { abs($0 - 400) < 0.000_001 })
}

@Test func retilePreservesNearestAutomaticPanesThroughSixWindows() throws {
    for count in 2...6 {
        let windows = (0..<count).map { plannerWindow("\($0)") }
        let canonical = BentoPlanner().plan(
            state: BentoRuntimeState(),
            observation: BentoObservation(
                bounds: plannerBounds,
                windows: windows,
                focusedWindowID: windows[0].id
            ),
            intent: .activate
        ).placements
        #expect(canonical.count == count)
        let broken = canonical.map { placement in
            var frame = placement.frame
            if placement.windowID == windows[0].id {
                frame.origin.y += 24
                frame.size.height -= 24
            }
            return plannerWindow(placement.windowID.rawValue, frame: frame)
        }
        let repaired = BentoPlanner().plan(
            state: BentoRuntimeState(),
            observation: BentoObservation(
                bounds: plannerBounds,
                windows: broken,
                focusedWindowID: windows[count - 1].id
            ),
            intent: .retile
        ).placements

        #expect(repaired.count == count)
        #expect(
            Dictionary(uniqueKeysWithValues: repaired.map { ($0.windowID, $0.frame) })
                == Dictionary(uniqueKeysWithValues: canonical.map { ($0.windowID, $0.frame) }),
            "Expected the nearest canonical assignment for \(count) windows"
        )
    }
}

@Test func retilePrefersStoredTopologyWhenFramesHaveNoSpatialSignal() throws {
    let windows = (0..<3).map { plannerWindow("\($0)") }
    let stored = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        children: windows.map { .leaf($0.id) }
    )))
    let result = BentoPlanner().plan(
        state: BentoRuntimeState(layout: stored),
        observation: BentoObservation(
            bounds: plannerBounds,
            windows: windows,
            focusedWindowID: windows[2].id
        ),
        intent: .retile
    )

    guard case let .partition(root) = result.state.layout.root else {
        Issue.record("Expected the stored three-column topology")
        return
    }
    #expect(result.state.layout == stored)
    #expect(root.axis == .vertical)
    #expect(root.children.count == 3)
    #expect(root.children.flatMap(\.windowIDs) == windows.map(\.id))
}

@Test func automaticInsertionUsesBalancedLayoutsThroughSixWindows() throws {
    let windows = (1...6).map { plannerWindow("\($0)") }
    let planner = BentoPlanner()
    var state = BentoRuntimeState(layout: BentoLayoutState(root: .leaf(windows[0].id)))

    for count in 2...6 {
        state = planner.plan(
            state: state,
            observation: BentoObservation(
                bounds: plannerBounds,
                windows: Array(windows.prefix(count)),
                focusedWindowID: windows[0].id
            ),
            intent: .insert(windows[count - 1].id)
        ).state

        #expect(Set(state.layout.root?.windowIDs ?? []) == Set(windows.prefix(count).map(\.id)))
        let placements = state.layout.placements(in: plannerBounds)
        #expect(placements.count == count)
        #expect(abs(placements.reduce(0) { $0 + $1.frame.area } - plannerBounds.area) < 0.001)
        for (index, left) in placements.enumerated() {
            #expect(PlacementBounds.isContained(left.frame, in: plannerBounds))
            for right in placements.dropFirst(index + 1) {
                #expect((left.frame.intersection(right.frame)?.area ?? 0) < 0.001)
            }
        }
        let frames = Dictionary(
            uniqueKeysWithValues: state.layout.placements(in: plannerBounds)
                .map { ($0.windowID, $0.frame) }
        )
        if count == 4 {
            #expect(Set(frames.values.map(\.size)) == [BTSize(width: 600, height: 400)])
        } else if count == 5 {
            #expect(frames[windows[0].id] == BTRect(x: 0, y: 0, width: 400, height: 800))
            #expect(windows.prefix(count).dropFirst().allSatisfy {
                guard let size = frames[$0.id]?.size else { return false }
                return abs(size.width - 400) < 0.001 && abs(size.height - 400) < 0.001
            })
        } else if count == 6 {
            #expect(Set(frames.values.map(\.size)) == [BTSize(width: 400, height: 400)])
        }
    }
}

@Test func practicalLayoutUsesHorizontalTracksOnAPortraitDisplay() throws {
    let portraitBounds = BTRect(x: 0, y: 0, width: 800, height: 1200)
    let a = plannerWindow("a", frame: portraitBounds)
    let b = plannerWindow("b", frame: portraitBounds)
    let c = plannerWindow("c", frame: portraitBounds)
    let first = BentoPlanner().plan(
        state: BentoRuntimeState(layout: BentoLayoutState(root: .leaf(a.id))),
        observation: BentoObservation(
            bounds: portraitBounds,
            windows: [a, b],
            focusedWindowID: a.id
        ),
        intent: .insert(b.id)
    )
    let result = BentoPlanner().plan(
        state: first.state,
        observation: BentoObservation(
            bounds: portraitBounds,
            windows: [a, b, c],
            focusedWindowID: a.id
        ),
        intent: .insert(c.id)
    )

    let frames = Dictionary(
        uniqueKeysWithValues: result.state.layout.placements(in: portraitBounds)
            .map { ($0.windowID, $0.frame) }
    )
    #expect(frames[a.id] == BTRect(x: 0, y: 0, width: 800, height: 600))
    #expect(frames[b.id] == BTRect(x: 0, y: 600, width: 400, height: 600))
    #expect(frames[c.id] == BTRect(x: 400, y: 600, width: 400, height: 600))
}

/// Beyond six panes a window stays visible and floating. It is not minimized,
/// it does not take the display from the panes, and the six-pane tree is
/// untouched - a window the user can still see and use beats one hidden to
/// protect a layout.
@Test func aSeventhWindowFloatsVisiblyWithoutDisturbingTheSixPanes() throws {
    let windows = (1...8).map { plannerWindow("\($0)") }
    var layout = BentoLayoutState(root: .leaf(windows[0].id))
    for window in windows[1..<6] {
        layout.split(windows[0].id, inserting: window.id, in: plannerBounds)
    }
    let originalRoot = layout.root
    let observation = BentoObservation(bounds: plannerBounds, windows: windows, focusedWindowID: windows[0].id)

    let seventh = BentoPlanner().plan(
        state: BentoRuntimeState(layout: layout),
        observation: observation,
        intent: .insert(windows[6].id)
    )
    let eighth = BentoPlanner().plan(
        state: seventh.state,
        observation: observation,
        intent: .insert(windows[7].id)
    )

    #expect(eighth.state.layout.root == originalRoot, "the six panes keep their arrangement")
    #expect(eighth.minimizeWindowIDs.isEmpty, "nothing is hidden to make room")
    #expect(eighth.state.layout.floatingWindowIDs.isSuperset(of: [windows[6].id, windows[7].id]))
    #expect(eighth.placements.isEmpty, "an overflow window keeps its own frame")
    #expect(eighth.pill == .overflow("Adaptive manages up to six panes. This window will remain floating."))
}

// MARK: - Floating pane exchange

@Test func newWindowSidePreservesACustomLayoutAndRestorationAnchor() throws {
    let left = plannerWindow("left")
    let right = plannerWindow("right")
    let new = plannerWindow("new")
    let layout = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical, children: [.leaf(left.id), .leaf(right.id)], ratios: [0.6, 0.4]
    )))
    let originalLeft = try #require(layout.placements(in: plannerBounds).first { $0.windowID == left.id }?.frame)
    let observation = BentoObservation(bounds: plannerBounds, windows: [left, right, new], focusedWindowID: new.id)
    let inserted = BentoPlanner(newWindowSide: .right).plan(
        state: BentoRuntimeState(layout: layout), observation: observation, intent: .insert(new.id)
    )
    #expect(inserted.placements.first { $0.windowID == left.id }?.frame == originalLeft)
    let newFrame = try #require(inserted.placements.first { $0.windowID == new.id }?.frame)
    let rightFrame = try #require(inserted.placements.first { $0.windowID == right.id }?.frame)
    #expect(newFrame.minX >= rightFrame.maxX)

    // A restored right-hand pane keeps its anchor even after choosing Left.
    let removed = BentoPlanner().plan(
        state: BentoRuntimeState(layout: layout), observation: observation, intent: .remove(right.id, minimized: true)
    )
    let restored = BentoPlanner(newWindowSide: .left).plan(
        state: removed.state, observation: observation, intent: .restore(right.id)
    )
    let restoredRight = try #require(restored.placements.first { $0.windowID == right.id }?.frame)
    let restoredLeft = try #require(restored.placements.first { $0.windowID == left.id }?.frame)
    #expect(restoredRight.minX >= restoredLeft.maxX)
}

@Test func newWindowSideFallsBackWhenThePreferredSplitCannotFit() throws {
    var old = plannerWindow("old")
    var new = plannerWindow("new")
    old.constraints.minimumSize.height = 600
    new.constraints.minimumSize.height = 600
    let result = BentoPlanner(newWindowSide: .top).plan(
        state: BentoRuntimeState(layout: BentoLayoutState(root: .leaf(old.id))),
        observation: BentoObservation(bounds: plannerBounds, windows: [old, new], focusedWindowID: new.id),
        intent: .insert(new.id)
    )
    #expect(result.writesFrames)
    #expect(result.placements.count == 2)
    #expect(result.placements.allSatisfy { $0.frame.size.height == plannerBounds.size.height })
}

@Test(arguments: [BentoNewWindowSide.left, .right, .top, .bottom])
func newWindowSideRemainsConsistentThroughSixWindows(side: BentoNewWindowSide) throws {
    let windows = (1...7).map { plannerWindow("window-\($0)") }
    let planner = BentoPlanner(newWindowSide: side)
    var state = BentoRuntimeState(layout: BentoLayoutState(root: .leaf(windows[0].id)))
    for count in 2...6 {
        let newID = windows[count - 1].id
        let result = planner.plan(
            state: state,
            observation: BentoObservation(bounds: plannerBounds, windows: Array(windows.prefix(count)), focusedWindowID: newID),
            intent: .insert(newID)
        )
        try #require(result.writesFrames)
        let frame = try #require(result.placements.first { $0.windowID == newID }?.frame)
        let peers = result.placements.filter { $0.windowID != newID }.map(\.frame)
        switch side {
        case .left: #expect(peers.allSatisfy { frame.midX < $0.midX })
        case .right: #expect(peers.allSatisfy { frame.midX > $0.midX })
        case .top: #expect(peers.allSatisfy { frame.midY < $0.midY })
        case .bottom: #expect(peers.allSatisfy { frame.midY > $0.midY })
        case .automatic: Issue.record("Expected an explicit side")
        }
        state = result.state
    }
    let capped = planner.plan(
        state: state, observation: BentoObservation(bounds: plannerBounds, windows: windows),
        intent: .insert(windows[6].id)
    )
    #expect(!capped.writesFrames)
    #expect(capped.state.layout.root == state.layout.root)
    #expect(capped.state.layout.floatingWindowIDs.contains(windows[6].id))
}

@Test(arguments: [0.0, 8.0])
func adoptingSixExistingPanesStillRegistersOverflow(paneGap: Double) {
    let windows = (0..<6).map { index in
        plannerWindow("\(index)", frame: BTRect(x: Double(index) * 200, y: 0, width: 200, height: 800))
    }
    let extra = plannerWindow("extra")
    let result = BentoPlanner().plan(
        state: BentoRuntimeState(layout: BentoLayoutState(metrics: BentoLayoutMetrics(paneGap: paneGap))),
        observation: BentoObservation(bounds: plannerBounds, windows: windows + [extra]), intent: .activate)
    #expect(Set(result.state.layout.root?.windowIDs ?? []) == Set(windows.map(\.id)))
    #expect(result.state.layout.floatingWindowIDs == [extra.id])
    #expect(result.pill == .overflow(bentoOverflowMessage))
    #expect(result.minimizeWindowIDs.isEmpty)
    #expect(result.writesFrames == (paneGap > 0))
    #expect(!result.placements.contains { $0.windowID == extra.id })
}

/// The audit's sliver: three columns, with Brave (500 pt minimum) focused in
/// the right column. Splitting Brave's cell left the new window 138 pt wide
/// while two 640 pt columns could each take half their height.
@Test func insertNeverSqueezesANewWindowBesideAMinimumWhenRoomExists() throws {
    let bounds = BTRect(x: 0, y: 0, width: 1920, height: 968)
    var brave = plannerWindow("brave", frame: BTRect(x: 1280, y: 0, width: 640, height: 484))
    brave.constraints.minimumSize = BTSize(width: 500, height: 375)
    let existing = [
        plannerWindow("textedit", frame: BTRect(x: 0, y: 0, width: 640, height: 968)),
        plannerWindow("finder", frame: BTRect(x: 640, y: 0, width: 640, height: 968)),
        brave,
        plannerWindow("safari", frame: BTRect(x: 1280, y: 484, width: 640, height: 484)),
    ]
    let adopted = BentoPlanner().plan(
        state: BentoRuntimeState(),
        observation: BentoObservation(bounds: bounds, windows: existing, focusedWindowID: brave.id),
        intent: .activate
    )
    let arrival = plannerWindow("new", frame: BTRect(x: 300, y: 200, width: 600, height: 500))
    let result = BentoPlanner().plan(
        state: adopted.state,
        observation: BentoObservation(bounds: bounds, windows: existing + [arrival], focusedWindowID: brave.id),
        intent: .insert(arrival.id)
    )
    let frames = Dictionary(uniqueKeysWithValues: result.placements.map { ($0.windowID, $0.frame) })
    let placed = try #require(frames[arrival.id])
    #expect(placed.size.width >= 300, "new window got \(placed)")
    #expect(placed.size.height >= 300, "new window got \(placed)")
    #expect((frames[brave.id]?.size.width ?? 0) >= 500)
}

/// A pane the user already made narrow does not decide where a new window
/// goes. The split beside the focused window leaves both of its panes
/// usable, so the new window opens there. Scoring the whole layout used to
/// see the old 140 pt column and split the 400 pt column instead.
@Test func insertBesideFocusIgnoresAnUnrelatedNarrowPane() throws {
    let narrow = plannerWindow("narrow", frame: BTRect(x: 0, y: 0, width: 140, height: 800))
    let focused = plannerWindow("focused", frame: BTRect(x: 140, y: 0, width: 660, height: 800))
    let medium = plannerWindow("medium", frame: BTRect(x: 800, y: 0, width: 400, height: 800))
    let existing = [narrow, focused, medium]
    let adopted = BentoPlanner().plan(
        state: BentoRuntimeState(),
        observation: BentoObservation(bounds: plannerBounds, windows: existing, focusedWindowID: focused.id),
        intent: .activate
    )
    try #require(adopted.state.layout.root?.windowIDs.count == 3)
    let arrival = plannerWindow("new", frame: BTRect(x: 300, y: 200, width: 600, height: 500))
    let result = BentoPlanner().plan(
        state: adopted.state,
        observation: BentoObservation(bounds: plannerBounds, windows: existing + [arrival], focusedWindowID: focused.id),
        intent: .insert(arrival.id)
    )
    let frames = Dictionary(uniqueKeysWithValues: result.placements.map { ($0.windowID, $0.frame) })
    let placed = try #require(frames[arrival.id])
    // The new window shares the focused window's column.
    #expect(placed.minX == 140 && placed.maxX == 800, "new window got \(placed)")
    #expect(frames[focused.id]?.minX == 140 && frames[focused.id]?.maxX == 800)
    // The other columns keep their frames.
    #expect(frames[narrow.id] == narrow.frame)
    #expect(frames[medium.id] == medium.frame)
}

