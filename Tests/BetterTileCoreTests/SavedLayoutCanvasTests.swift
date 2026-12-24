import Foundation
import Testing
@testable import BetterTileCore

@Suite struct SavedLayoutCanvasTests {
    private func ids(_ counter: Counter = Counter()) -> (String) -> String { { counter.next($0) } }
    private final class Counter {
        var value = 0
        func next(_ prefix: String) -> String { value += 1; return "\(prefix)-\(value)" }
    }

    private func document(_ layout: SavedLayoutNode, slots: [String] = [], mode: LayoutMode = .bento, gap: Double = 0) -> SavedLayoutDocument {
        .init(name: "Test", mode: mode, layout: layout,
              slots: slots.map { .init(id: $0, bundleID: "com.example.\($0)") }, paneGap: gap)
    }
    private func columns(_ ratios: [Double], _ children: [SavedLayoutNode]) -> SavedLayoutNode {
        .split(axis: .vertical, ratios: ratios, children: children)
    }
    private func rows(_ ratios: [Double], _ children: [SavedLayoutNode]) -> SavedLayoutNode {
        .split(axis: .horizontal, ratios: ratios, children: children)
    }
    private func equalColumns(_ children: [SavedLayoutNode]) -> SavedLayoutNode {
        columns(Array(repeating: 1 / Double(children.count), count: children.count), children)
    }
    private func edit(_ outcome: SavedLayoutOutcome) -> SavedLayoutEdit? { if case let .change(edit) = outcome { edit } else { nil } }
    private func rejection(_ outcome: SavedLayoutOutcome) -> String? { if case let .rejected(text) = outcome { text } else { nil } }
    private func ratios(_ node: SavedLayoutNode?) -> [Double] {
        if case let .split(_, ratios, _)? = node { ratios } else { [] }
    }
    private func expectClose(_ values: [Double], _ expected: [Double], tolerance: Double = 1e-9) {
        #expect(values.count == expected.count)
        for (value, target) in zip(values, expected) { #expect(abs(value - target) <= tolerance, "\(values) vs \(expected)") }
    }
    /// Every document that an edit produces must pass the file validator.
    private func valid(_ edit: SavedLayoutEdit?) -> Bool { edit.map { SavedLayoutValidator.validate($0.document).isEmpty } ?? false }

    // MARK: Dividers

    @Test func movingADividerChangesOnlyItsTwoNeighborsAndKeepsTheSum() throws {
        let root = columns([0.2, 0.3, 0.5], [.empty, .empty, .empty])
        let moved = try SavedLayoutCanvas.movingDivider(in: root, path: [], index: 0, to: 0.3)
        expectClose(ratios(moved), [0.3, 0.2, 0.5])
        let second = try SavedLayoutCanvas.movingDivider(in: root, path: [], index: 1, to: 0.6)
        expectClose(ratios(second), [0.2, 0.4, 0.4])
        for value in [moved, second] { #expect(abs(ratios(value).reduce(0, +) - 1) < 1e-9) }
    }

    @Test func aDividerStopsAtTheMinimumPaneSizeOnBothSides() throws {
        let root = columns([0.5, 0.5], [.empty, .empty])
        expectClose(ratios(try SavedLayoutCanvas.movingDivider(in: root, path: [], index: 0, to: 0.01)), [0.1, 0.9])
        expectClose(ratios(try SavedLayoutCanvas.movingDivider(in: root, path: [], index: 0, to: 0.99)), [0.9, 0.1])
        let flat = rows([0.5, 0.5], [.empty, .empty])
        expectClose(ratios(try SavedLayoutCanvas.movingDivider(in: flat, path: [], index: 0, to: 0.0)), [0.12, 0.88])
    }

    @Test func nestedSplitsRaiseTheMinimumOfTheirSide() throws {
        // The left side holds two columns inside a row, so it needs at least two panes' width.
        let left = rows([0.5, 0.5], [columns([0.5, 0.5], [.empty, .empty]), .empty])
        let root = columns([0.5, 0.5], [left, .empty])
        let divider = try #require(SavedLayoutCanvas.dividers(root).first { $0.path.isEmpty })
        #expect(abs(divider.lower - 0.2) < 1e-9)
        #expect(abs(divider.upper - 0.9) < 1e-9)
        let clamped = try SavedLayoutCanvas.movingDivider(in: root, path: [], index: 0, to: 0.05)
        expectClose(ratios(clamped), [0.2, 0.8])
        // The inner divider is bounded by its own span, not the whole canvas.
        let inner = try #require(SavedLayoutCanvas.dividers(root).first { $0.path == [0, 0] })
        #expect(abs(inner.lower - 0.2) < 1e-9)
    }

    @Test func dividerPositionsIncludeThePaneGap() throws {
        let root = columns([0.5, 0.5], [.empty, .empty])
        let divider = try #require(SavedLayoutCanvas.dividers(root, paneGap: 12).first)
        // 12 pt of 1200 is 1%. The divider sits in the middle of the gap.
        #expect(abs(divider.position - 0.5) < 1e-9)
        #expect(abs(divider.travel - 0.99) < 1e-9)
        let panes = SavedLayoutCanvas.leaves(root, paneGap: 12)
        #expect(abs(panes[0].rect.width - 0.495) < 1e-9)
        #expect(abs(panes[1].rect.x - 0.505) < 1e-9)
    }

    // MARK: Snap

    @Test func snapPicksTheNearestPointWithinEightPoints() throws {
        let divider = try #require(SavedLayoutCanvas.dividers(columns([0.5, 0.5], [.empty, .empty])).first)
        // 600 points of travel: 0.34 is 4 points from ⅓.
        #expect(SavedLayoutCanvas.snap(0.34, for: divider, travelPoints: 600)?.label == "⅓")
        #expect(SavedLayoutCanvas.snap(0.51, for: divider, travelPoints: 600)?.label == "½")
        #expect(SavedLayoutCanvas.snap(0.4, for: divider, travelPoints: 600) == nil)
        // Short travel: the same distance in shares is fewer points, so more snaps.
        #expect(SavedLayoutCanvas.snap(0.4, for: divider, travelPoints: 100)?.label == "⅓")
    }

    // MARK: Swap, move, edge splits

    @Test func dropPlansSwapAndMoveApps() throws {
        let doc = document(columns([0.5, 0.5], [.slot("a"), .slot("b")]), slots: ["a", "b"])
        let swap = SavedLayoutCanvas.plan(.pane([0]), onto: .pane([1]), in: doc)
        let result = try #require(edit(swap.outcome))
        #expect(result.document.layout == columns([0.5, 0.5], [.slot("b"), .slot("a")]))
        #expect(result.selection == [1])
        #expect(swap.label == "Swap a with b")
        #expect(valid(result))

        let spare = document(columns([0.5, 0.5], [.slot("a"), .empty]), slots: ["a"])
        let move = SavedLayoutCanvas.plan(.pane([0]), onto: .pane([1]), in: spare)
        #expect(edit(move.outcome)?.document.layout == columns([0.5, 0.5], [.empty, .slot("a")]))
        #expect(move.label == "Move a to pane 2")

        let same = SavedLayoutCanvas.plan(.pane([0]), onto: .pane([0]), in: doc)
        #expect(same.outcome == .unchanged("Drop on another pane."))
        let none = SavedLayoutCanvas.plan(.pane([1]), onto: .pane([0]), in: spare)
        #expect(rejection(none.outcome) == "This pane has no app to move.")
    }

    @Test func paletteAppsReplaceAssignAndUnassign() throws {
        let doc = document(columns([0.5, 0.5], [.slot("a"), .empty]), slots: ["a"])
        let counter = Counter()
        let replace = SavedLayoutCanvas.plan(.app(bundleID: "com.example.new"), onto: .pane([0]), in: doc, makeID: ids(counter))
        let replaced = try #require(edit(replace.outcome))
        #expect(replaced.document.layout == doc.layout)
        #expect(replaced.document.slots == [.init(id: "a", bundleID: "com.example.new")]) // slot ID kept
        let assign = SavedLayoutCanvas.plan(.app(bundleID: "com.example.new"), onto: .pane([1]), in: doc, makeID: ids(counter))
        let assigned = try #require(edit(assign.outcome))
        #expect(assigned.document.layout == columns([0.5, 0.5], [.slot("a"), .slot("slot-1")]))
        #expect(assigned.document.slots.count == 2)
        #expect(valid(assigned))

        let unassign = SavedLayoutCanvas.plan(.pane([0]), onto: .palette, in: doc)
        let cleared = try #require(edit(unassign.outcome))
        #expect(cleared.document.layout == doc.layout) // The pre-existing empty right pane stays empty.
        #expect(cleared.document.slots == [.init(id: "a")])
        #expect(cleared.selection == [0])
        #expect(valid(cleared))

        let again = SavedLayoutCanvas.plan(.app(bundleID: "com.example.a"), onto: .pane([0]), in: doc)
        if case .unchanged = again.outcome {} else { Issue.record("Dropping the same app should change nothing") }
    }

    @Test func edgeSplitFlattensIntoTheParentSplit() throws {
        let doc = document(columns([0.5, 0.5], [.slot("a"), .slot("b")]), slots: ["a", "b"])
        let plan = SavedLayoutCanvas.plan(.app(bundleID: "com.example.c"), onto: .paneEdge([0], .left), in: doc, makeID: ids())
        let result = try #require(edit(plan.outcome))
        expectClose(ratios(result.document.layout), [0.25, 0.25, 0.5])
        #expect(result.document.layout == columns([0.25, 0.25, 0.5], [.slot("slot-1"), .slot("a"), .slot("b")]))
        #expect(result.selection == [0])
        #expect(plan.preview == NormalizedRect(x: 0, y: 0, width: 0.25, height: 1))
        #expect(valid(result))

        let across = SavedLayoutCanvas.plan(.app(bundleID: "com.example.c"), onto: .paneEdge([1], .bottom), in: doc, makeID: ids())
        let stacked = try #require(edit(across.outcome))
        #expect(stacked.document.layout == columns([0.5, 0.5], [.slot("a"), rows([0.5, 0.5], [.slot("b"), .slot("slot-1")])]))
        #expect(stacked.selection == [1, 1])
    }

    @Test func movingAnAppToAnotherPaneEdgeRemovesThePaneItLeft() throws {
        let doc = document(columns([0.3, 0.3, 0.4], [.slot("a"), .slot("b"), .slot("c")]), slots: ["a", "b", "c"])
        let plan = SavedLayoutCanvas.plan(.pane([0]), onto: .paneEdge([2], .bottom), in: doc)
        let result = try #require(edit(plan.outcome))
        // The left pane is gone; b and the new rows share its room.
        expectClose(ratios(result.document.layout), [0.3 / 0.7, 0.4 / 0.7])
        if case let .split(_, _, children)? = result.document.layout {
            #expect(children == [.slot("b"), rows([0.5, 0.5], [.slot("c"), .slot("a")])])
        } else { Issue.record("Expected a split") }
        #expect(result.document.slots.count == 3)
        #expect(result.selection == [1, 1])
        #expect(valid(result))
    }

    @Test func canvasEdgeSplitSharesFollowTheRoot() throws {
        // The root already splits columns: one more column takes 1/(n+1).
        let three = document(equalColumns([.slot("a"), .slot("b"), .slot("c")]), slots: ["a", "b", "c"])
        let plan = SavedLayoutCanvas.plan(.app(bundleID: "com.example.d"), onto: .canvasEdge(.left), in: three, makeID: ids())
        let result = try #require(edit(plan.outcome))
        expectClose(ratios(result.document.layout), [0.25, 0.25, 0.25, 0.25], tolerance: 1e-9)
        #expect(plan.isCanvasEdge)
        #expect(plan.preview == NormalizedRect(x: 0, y: 0, width: 0.25, height: 1))
        // A different axis wraps the whole layout with a third.
        let wrapped = SavedLayoutCanvas.plan(.app(bundleID: "com.example.d"), onto: .canvasEdge(.bottom), in: three, makeID: ids())
        let bottom = try #require(edit(wrapped.outcome))
        expectClose(ratios(bottom.document.layout), [2.0 / 3, 1.0 / 3])
        #expect(bottom.selection == [1])
        // A single pane also uses a third.
        let single = document(.slot("a"), slots: ["a"])
        let right = try #require(edit(SavedLayoutCanvas.plan(.app(bundleID: "com.example.d"), onto: .canvasEdge(.right), in: single, makeID: ids()).outcome))
        expectClose(ratios(right.document.layout), [2.0 / 3, 1.0 / 3])
        #expect(valid(right))
    }

    // MARK: Remove and split

    @Test func removingAPaneCollapsesSingleChildSplitsAndRenormalizes() throws {
        let doc = document(columns([0.5, 0.5], [.slot("a"), rows([0.5, 0.5], [.slot("b"), .slot("c")])]), slots: ["a", "b", "c"])
        let first = try #require(edit(SavedLayoutCanvas.removingPane([1, 0], from: doc)))
        #expect(first.document.layout == columns([0.5, 0.5], [.slot("a"), .slot("c")]))
        #expect(first.document.slots.map(\.id) == ["a", "c"]) // the app goes with the pane
        #expect(valid(first))
        let root = try #require(edit(SavedLayoutCanvas.removingPane([0], from: doc)))
        #expect(root.document.layout == rows([0.5, 0.5], [.slot("b"), .slot("c")]))
        let three = document(columns([0.2, 0.3, 0.5], [.empty, .empty, .empty]))
        let kept = try #require(edit(SavedLayoutCanvas.removingPane([0], from: three)))
        expectClose(ratios(kept.document.layout), [0.3 / 0.8, 0.5 / 0.8])
    }

    @Test func splittingPutsTheNewAnyWindowPaneAfterAndSelectsIt() throws {
        let doc = document(columns([0.5, 0.5], [.slot("a"), .slot("b")]), slots: ["a", "b"])
        let result = try #require(edit(SavedLayoutCanvas.splitting([0], axis: .horizontal, in: doc)))
        let added = try #require(result.document.slots.last)
        #expect(added.prefer.isEmpty)
        #expect(result.document.layout == columns([0.5, 0.5], [rows([0.5, 0.5], [.slot("a"), .slot(added.id)]), .slot("b")]))
        #expect(result.selection == [0, 1])
        let flat = try #require(edit(SavedLayoutCanvas.splitting([1], axis: .vertical, in: doc)))
        expectClose(ratios(flat.document.layout), [0.5, 0.25, 0.25])
        #expect(flat.selection == [2])
        #expect(valid(flat))
    }

    // MARK: Shape names

    // MARK: Presets

    @Test func presetsCountOnlyAssignedAppsAndDropEmptyPanes() throws {
        let doc = document(equalColumns([.empty, .slot("a"), .empty, .slot("b")]), slots: ["a", "b"])
        // Four panes, two apps: "Two Rows" fits because empty panes do not count.
        let result = try #require(edit(SavedLayoutCanvas.applyingPreset(.rows, to: doc)))
        #expect(result.document.layout == rows([0.5, 0.5], [.slot("a"), .slot("b")]))
        #expect(valid(result))
        let spare = document(equalColumns([.empty, .empty, .slot("a")]), slots: ["a"])
        let single = try #require(edit(SavedLayoutCanvas.applyingPreset(.single, to: spare)))
        #expect(single.document.layout == .slot("a"))
        let many = document(equalColumns([.slot("a"), .slot("b")]), slots: ["a", "b"])
        let rejected = rejection(SavedLayoutCanvas.applyingPreset(.single, to: many))
        #expect(rejected?.contains("fewer panes") == true)
        let padded = try #require(edit(SavedLayoutCanvas.applyingPreset(.grid, to: many)))
        #expect(padded.document.slots.count == 4)
        #expect(padded.document.slots.suffix(2).allSatisfy { $0.prefer.isEmpty })
        #expect(padded.document.layout == SavedLayoutCanvas.presetLayout(.grid, panes: padded.document.slots.map { .slot($0.id) }))
    }

    // MARK: Limits

    @Test func adaptiveHoldsSixApps() {
        let six = (0..<6).map { "s\($0)" }
        let doc = document(equalColumns(six.map { .slot($0) }), slots: six)
        let plan = SavedLayoutCanvas.plan(.app(bundleID: "com.example.seven"), onto: .canvasEdge(.bottom), in: doc, makeID: ids())
        #expect(plan.rejection == "Adaptive holds up to 6 apps.")
        // Moving an app does not add one.
        let move = SavedLayoutCanvas.plan(.pane([0]), onto: .canvasEdge(.bottom), in: doc)
        #expect(edit(move.outcome) != nil)
    }

    @Test func aPaneBelowTheMinimumSizeIsRejectedOnlyWhenTheEditMadeIt() {
        let tiny = document(columns([0.05, 0.95], [.empty, .empty]))
        #expect(SavedLayoutCanvas.problem(in: tiny) == nil)
        #expect(SavedLayoutCanvas.problem(in: tiny, checkingMinimumSize: true)?.hasPrefix("Not enough room") == true)
        // Swapping in a layout that already has a small pane is not blocked.
        let swap = SavedLayoutCanvas.plan(.pane([1]), onto: .pane([0]), in: document(columns([0.05, 0.95], [.empty, .slot("a")]), slots: ["a"]))
        #expect(edit(swap.outcome) != nil)
    }

    // MARK: Tabbed

    @Test func tabbedDropsSwapGroupsAddTabsAndMakeGroupsForEdges() throws {
        var doc = document(columns([0.5, 0.5], [.group("g1"), .group("g2")]), slots: ["a", "b"], mode: .tabbed)
        doc.groups = [.init(id: "g1", slots: ["a"], selected: "a"), .init(id: "g2", slots: ["b"], selected: "b")]
        let swap = try #require(edit(SavedLayoutCanvas.plan(.pane([0]), onto: .pane([1]), in: doc).outcome))
        #expect(swap.document.layout == columns([0.5, 0.5], [.group("g2"), .group("g1")]))
        #expect(valid(swap))

        let tab = try #require(edit(SavedLayoutCanvas.plan(.app(bundleID: "com.example.c"), onto: .pane([0]), in: doc, makeID: ids()).outcome))
        #expect(tab.document.groups[0].slots == ["a", "slot-1"])
        #expect(tab.document.groups[0].selected == "slot-1")
        #expect(valid(tab))

        let edge = try #require(edit(SavedLayoutCanvas.plan(.app(bundleID: "com.example.c"), onto: .paneEdge([1], .right), in: doc, makeID: ids()).outcome))
        #expect(edge.document.groups.count == 3)
        #expect(edge.document.layout == columns([0.5, 0.25, 0.25], [.group("g1"), .group("g2"), .group("group-2")]))
        #expect(valid(edge))

        let cleared = try #require(edit(SavedLayoutCanvas.plan(.pane([0]), onto: .palette, in: doc).outcome))
        #expect(cleared.document.groups == doc.groups)
        #expect(cleared.document.slots == [.init(id: "a"), doc.slots[1]])
        #expect(cleared.document.layout == doc.layout)
        #expect(valid(cleared))

        let removed = try #require(edit(SavedLayoutCanvas.removingPane([0], from: doc)))
        #expect(removed.document.layout == .group("g2"))
        #expect(removed.document.groups.map(\.id) == ["g2"])
        #expect(valid(removed))
    }

    // MARK: Hit testing and navigation

    @Test func dropTargetsFollowTheZones() {
        let panes = SavedLayoutCanvas.leaves(columns([0.5, 0.5], [.empty, .empty]))
        func target(_ x: Double, _ y: Double) -> SavedLayoutDropTarget? {
            SavedLayoutCanvas.dropTarget(x: x, y: y, width: 800, height: 500, leaves: panes)
        }
        #expect(target(200, 250) == .pane([0]))
        #expect(target(600, 250) == .pane([1]))
        #expect(target(5, 250) == .canvasEdge(.left))
        #expect(target(795, 250) == .canvasEdge(.right))
        #expect(target(400, 3) == .canvasEdge(.top))
        #expect(target(300, 495) == .canvasEdge(.bottom))
        // Inside a pane, the outer 28% (14–72 pt) splits it.
        #expect(target(380, 250) == .paneEdge([0], .right))
        #expect(target(60, 250) == .paneEdge([0], .left))
        #expect(target(200, 40) == .paneEdge([0], .top))
        #expect(target(-10, 250) == .canvasEdge(.left)) // slack outside the canvas
        #expect(target(-40, 250) == nil)
    }

}
