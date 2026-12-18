import Foundation
import Testing
@testable import BetterTileCore

private let bentoBounds = BTRect(x: 0, y: 0, width: 1200, height: 800)

@Test func bentoWindowLookupSkipsVacanciesAndPreservesLeafOrder() {
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let c = WindowID(rawValue: "c")
    let vacant = BentoNode.vacant(UUID())
    let left = BentoNode.partition(.init(axis: .vertical, children: [.leaf(b), vacant, .leaf(a)]))
    let right = BentoNode.partition(.init(axis: .vertical, children: [.leaf(c), .leaf(b)]))
    let tree = BentoNode.partition(.init(axis: .horizontal, children: [vacant, left, right]))

    // Even a repeated leaf in an unvalidated tree must reach the verifier.
    #expect(tree.windowIDs == [b, a, c, b])
    #expect(vacant.windowIDs.isEmpty)
    #expect(BentoNode.leaf(a).windowIDs == [a])
    for node in [tree, left, right, vacant, .leaf(c)] {
        for id in [a, b, c, WindowID(rawValue: "missing")] {
            #expect(node.contains(windowID: id) == node.windowIDs.contains(id))
        }
    }
}

@Test func bentoInsertionIsDeterministicAndGapless() {
    var first = BentoLayoutState()
    var second = BentoLayoutState()
    let ids = ["a", "b", "c", "d"].map { WindowID(rawValue: $0) }
    for id in ids {
        first.insert(id, in: bentoBounds)
        second.insert(id, in: bentoBounds)
    }
    #expect(first == second)
    let placements = first.placements(in: bentoBounds)
    #expect(placements.count == 4)
    #expect(abs(placements.reduce(0) { $0 + $1.frame.area } - bentoBounds.area) < 0.01)
}

@Test func bentoRemoveCollapsesParentAndSwapPreservesFrames() {
    var state = BentoLayoutState()
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    state.insert(a, in: bentoBounds)
    state.insert(b, in: bentoBounds)
    let before = Dictionary(uniqueKeysWithValues: state.placements(in: bentoBounds).map { ($0.windowID, $0.frame) })
    state.swap(a, b)
    let after = Dictionary(uniqueKeysWithValues: state.placements(in: bentoBounds).map { ($0.windowID, $0.frame) })
    #expect(after[a] == before[b])
    #expect(after[b] == before[a])
    state.remove(a)
    #expect(state.root?.windowIDs == [b])
}

/// Boundary identifiers come from the window pair a divider separates, so
/// moving a window next to a pane it already neighboured used to mint an
/// identifier the partition already held. Lookups resolve a boundary with
/// `firstIndex(of:)`, so the two dividers became one.
@Test func bentoReinsertionKeepsBoundaryIdentifiersDistinct() {
    var state = BentoLayoutState()
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let c = WindowID(rawValue: "c")
    for id in [a, b, c] {
        state.insert(id, in: bentoBounds)
    }
    let reinserted = state.reinsert(a, beside: b, edge: .left)
    #expect(reinserted)

    let ids = state.boundaries(in: bentoBounds, displayID: DisplayID(rawValue: "d")).map(\.id)
    #expect(ids.count == 2)
    #expect(Set(ids).count == ids.count)
}

/// Every pane pair in a four-window layout, reinserted on every edge, has to
/// leave one identifier for each divider.
@Test func bentoReinsertionNeverRepeatsABoundaryIdentifier() {
    let ids = ["a", "b", "c", "d"].map { WindowID(rawValue: $0) }
    let display = DisplayID(rawValue: "d")
    for source in ids {
        for target in ids where target != source {
            for edge in [BentoPaneDropPosition.left, .right, .top, .bottom] {
                var state = BentoLayoutState()
                for id in ids {
                    state.insert(id, in: bentoBounds)
                }
                let reinserted = state.reinsert(source, beside: target, edge: edge)
                #expect(
                    reinserted,
                    "reinsertion failed for \(source.rawValue) to \(edge.rawValue) of \(target.rawValue)"
                )
                let boundaryIDs = state.boundaries(in: bentoBounds, displayID: display).map(\.id)
                #expect(
                    Set(boundaryIDs).count == boundaryIDs.count,
                    "repeated boundary identifier after \(source.rawValue) to \(edge.rawValue) of \(target.rawValue)"
                )
            }
        }
    }
}

/// Cleaning a repeated identifier must preserve the lock on its boundary and
/// must not mint another identifier when the cleaned tree is stored again.
@Test func duplicateBoundaryCleanupPreservesLocksAndIdentity() throws {
    let repeatedID = UUID()
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let c = WindowID(rawValue: "c")
    var state = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        children: [
            .leaf(a),
            .partition(BentoPartition(
                axis: .horizontal,
                children: [.leaf(b), .leaf(c)],
                boundaryIDs: [repeatedID],
                lockedBoundaryIDs: [repeatedID]
            )),
        ],
        boundaryIDs: [repeatedID]
    )))

    let cleanedRoot = try #require(state.root)
    let branches = state.branches
    let rootBoundary = try #require(branches.first { $0.depth == 0 })
    let nestedBoundary = try #require(branches.first { $0.depth == 1 })
    #expect(rootBoundary.id == repeatedID)
    #expect(!rootBoundary.isLocked)
    #expect(nestedBoundary.id != repeatedID)
    #expect(nestedBoundary.isLocked)

    state.root = cleanedRoot
    #expect(state.root == cleanedRoot)
    #expect(state.branches == branches)
}

/// A repeated identifier made one drag move the wrong divider. Dragging the
/// first boundary must move only the first boundary.
@Test func bentoResizeMovesOnlyTheDraggedBoundary() {
    var state = BentoLayoutState()
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let c = WindowID(rawValue: "c")
    for id in [a, b, c] {
        state.insert(id, in: bentoBounds)
    }
    let reinserted = state.reinsert(a, beside: b, edge: .left)
    #expect(reinserted)

    let before = state.boundaries(in: bentoBounds, displayID: DisplayID(rawValue: "d"))
    #expect(before.count == 2)
    guard let dragged = before.first, let untouched = before.last, dragged.id != untouched.id,
          let draggedBranchID = dragged.branchID
    else {
        Issue.record("the layout did not give two distinct boundaries")
        return
    }

    let target = dragged.coordinate - 80
    guard let result = BentoResizeEngine().resize(
        state: state,
        branchCoordinates: [draggedBranchID: target],
        in: bentoBounds
    ) else {
        Issue.record("the resize returned no result")
        return
    }

    let after = result.state.boundaries(in: bentoBounds, displayID: DisplayID(rawValue: "d"))
    let movedByID: [String: Double] = Dictionary(
        uniqueKeysWithValues: after.map { ($0.id, $0.coordinate) }
    )
    #expect(abs((movedByID[dragged.id] ?? 0) - target) < 1)
    #expect(abs((movedByID[untouched.id] ?? 0) - untouched.coordinate) < 1)
}

@Test func splitPlacesTheNewPaneAlongTheLongerSide() throws {
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let c = WindowID(rawValue: "c")
    // A full-width row splits side by side, not into another short row.
    var rows = BentoLayoutState(root: .partition(BentoPartition(
        axis: .horizontal, children: [.leaf(a), .leaf(b)], ratios: [0.6, 0.4]
    )))
    rows.split(b, inserting: c, in: bentoBounds)
    guard case let .partition(rowRoot) = rows.root, case let .partition(bottom) = rowRoot.children.last else {
        Issue.record("Expected the bottom row to become a partition")
        return
    }
    #expect(rowRoot.axis == .horizontal)
    #expect(rowRoot.ratios == [0.6, 0.4])
    #expect(bottom.axis == .vertical)
    #expect(bottom.children == [.leaf(b), .leaf(c)])

    // A tall, narrow pane splits top and bottom, whatever its depth.
    let d = WindowID(rawValue: "d")
    var columns = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        children: [.leaf(a), .partition(BentoPartition(axis: .horizontal, children: [.leaf(b), .leaf(c)]))],
        ratios: [0.8, 0.2]
    )))
    columns.split(b, inserting: d, in: bentoBounds)
    let frames = columns.paneFrames(in: bentoBounds)
    let upper = try #require(frames[b])
    let lower = try #require(frames[d])
    #expect(upper.minX == lower.minX)
    #expect(upper.size.width == lower.size.width)
    #expect(upper.maxY <= lower.minY)
}

@Test func splittingASquarePanePlacesTheNewPaneBesideIt() {
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let square = BTRect(x: 0, y: 0, width: 800, height: 800)
    var state = BentoLayoutState(root: .leaf(a))
    state.split(a, inserting: b, in: square)
    guard case let .partition(root) = state.root else {
        Issue.record("Expected a partition")
        return
    }
    #expect(root.axis == .vertical)
    #expect(root.children == [.leaf(a), .leaf(b)])
}

@Test(arguments: [
    BTRect(x: 1210, y: 30, width: 2560, height: 1410),
    BTRect(x: -1210, y: -30, width: 2560, height: 1410),
    BTRect(x: -1280, y: -705, width: 2560, height: 1410),
])
func defaultGapFourWindowPlanPlacesEveryEdgeOnAWholePoint(bounds: BTRect) throws {
    let windows: [WindowSnapshot] = (0..<4).map { index in
        let x = bounds.minX + Double(index % 2) * 1280
        let y = bounds.minY + Double(index / 2) * 705
        return WindowSnapshot(id: WindowID(rawValue: "whole-point-\(index)"), processIdentifier: Int32(index + 1),
            frame: BTRect(x: x, y: y, width: 1280, height: 705), displayID: DisplayID(rawValue: "whole-point"))
    }
    let result = BentoPlanner().plan(
        state: BentoRuntimeState(layout: BentoLayoutState(metrics: .init(paneGap: 1))),
        observation: BentoObservation(bounds: bounds, windows: windows, focusedWindowID: windows[0].id), intent: .retile)
    let frames = result.placements.map(\.frame)
    try #require(frames.count == 4)
    for frame in frames {
        for edge in [frame.minX, frame.minY, frame.maxX, frame.maxY] { #expect(edge == edge.rounded()) }
        #expect(frame.minX >= bounds.minX && frame.minY >= bounds.minY)
    }
    #expect(frames.map(\.maxY).max() == bounds.maxY)
    #expect(frames.map(\.maxX).max() == bounds.maxX)
    let columns = Array(Set(frames.map(\.minX))).sorted()
    let rows = Array(Set(frames.map(\.minY))).sorted()
    try #require(columns.count == 2 && rows.count == 2)
    let firstColumnEnd = try #require(frames.first { $0.minX == columns[0] }?.maxX)
    let firstRowEnd = try #require(frames.first { $0.minY == rows[0] }?.maxY)
    #expect(columns[1] - firstColumnEnd == 1)
    #expect(rows[1] - firstRowEnd == 1)
    #expect(Set(frames) == Set([
        BTRect(x: bounds.minX, y: bounds.minY, width: 1280, height: 705),
        BTRect(x: bounds.minX + 1281, y: bounds.minY, width: 1279, height: 705),
        BTRect(x: bounds.minX, y: bounds.minY + 706, width: 1280, height: 704),
        BTRect(x: bounds.minX + 1281, y: bounds.minY + 706, width: 1279, height: 704),
    ]))
}
