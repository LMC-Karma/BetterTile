import Testing
@testable import BetterTileCore

@Suite struct TabbedEntryAssignmentTests {
    private let bounds = BTRect(x: 0, y: 0, width: 1000, height: 800)

    private func window(_ id: String, _ frame: BTRect) -> WindowSnapshot {
        WindowSnapshot(id: WindowID(rawValue: id), processIdentifier: 1,
                       frame: frame, displayID: DisplayID(rawValue: "test-display"))
    }

    private func panes(_ preset: TabbedPreset) -> [BTRect] {
        TabbedLayoutState(preset: preset).frames(in: bounds).values.sorted {
            $0.minY == $1.minY ? $0.minX < $1.minX : $0.minY < $1.minY
        }
    }

    /// Each pane's tabs in pane order, joined by `+`; `-` for an empty pane.
    private func assign(_ windows: [WindowSnapshot], _ frames: [BTRect]) -> [String] {
        TabbedEntryAssignment.assign(windows: windows, paneFrames: frames).panes.map {
            $0.isEmpty ? "-" : $0.map(\.rawValue).joined(separator: "+")
        }
    }

    @Test func overlapOutranksDistanceAndChoosesOverflowJointly() {
        let top = window("top", .init(x: 0, y: 0, width: 300, height: 200))
        let bottom = window("bottom", .init(x: 350, y: 410, width: 300, height: 200))
        let extra = window("extra", .init(x: 0, y: 650, width: 300, height: 100))
        // The extra window joins the bottom pane, which it overlaps.
        #expect(assign([extra, bottom, top], panes(.rows)) == ["top", "bottom+extra"])
        // The nearest window is not the largest-overlap primary, even for one pane.
        let tiny = window("tiny", .init(x: 495, y: 395, width: 10, height: 10))
        #expect(assign([tiny, top], [bounds]) == ["top+tiny"])
    }

    /// With fewer windows than panes, overlap chooses the panes, so the empty
    /// pane can be anywhere. A window that overlaps no pane still takes the
    /// nearest free pane, and a full tie leaves empty panes last.
    @Test func fewerWindowsThanPanesUseTheOverlappingPanes() {
        let right = window("right", .init(x: 700, y: 600, width: 100, height: 100))
        #expect(assign([right], panes(.grid)) == ["-", "-", "-", "right"])
        let left = window("left", .init(x: 0, y: 0, width: 200, height: 100))
        let topRight = window("top-right", .init(x: 605, y: 190, width: 120, height: 200))
        // Focus: a left pane, then top-right and bottom-right panes.
        #expect(assign([topRight, left], panes(.focus)) == ["left", "top-right", "-"])
        // No overlap at all: the nearest pane by centre distance.
        let below = window("below", .init(x: 800, y: 900, width: 100, height: 100))
        #expect(assign([below], panes(.grid)) == ["-", "-", "-", "below"])
        // Equal scores: empty panes stay last.
        let everywhere = window("everywhere", .init(x: 0, y: 0, width: 1000, height: 800))
        #expect(assign([everywhere], Array(repeating: bounds, count: 3)) == ["everywhere", "-", "-"])
        #expect(assign([], panes(.grid)) == ["-", "-", "-", "-"])
        let paneless = TabbedEntryAssignment.assign(windows: [right, left], paneFrames: [])
        #expect(paneless.primary.isEmpty && paneless.panes.isEmpty)
        #expect(paneless.overflow == [left.id, right.id])
    }

    /// Live check: a left full-height window and a right column of two. Grid
    /// has four panes. The bottom-right window must take the bottom-right
    /// pane, leaving bottom-left empty.
    @Test func gridEntryLeavesTheUncoveredPaneEmpty() {
        let area = BTRect(x: 0, y: 30, width: 2560, height: 1410)
        let frames = TabbedLayoutState(preset: .grid).frames(in: area).values.sorted {
            $0.minY == $1.minY ? $0.minX < $1.minX : $0.minY < $1.minY
        }
        let a = window("a", .init(x: 1281, y: 736, width: 1279, height: 704))
        let b = window("b", .init(x: 1281, y: 30, width: 1279, height: 705))
        let c = window("c", .init(x: 0, y: 30, width: 1280, height: 1410))
        #expect(assign([a, b, c], frames) == ["c", "b", "-", "a"])
    }

    @Test func tiesUseWindowReadingOrderThenIDInPaneOrder() {
        // All panes have the same frame, so the assignments have equal scores.
        let frames = Array(repeating: bounds, count: 3)
        let lowID = window("a", .init(x: 50, y: 50, width: 100, height: 100))
        let highID = window("z", lowID.frame)
        let earlier = window("first", .init(x: 600, y: 0, width: 100, height: 100))
        #expect(assign([highID, lowID, earlier], frames) == ["first", "a", "z"])
        #expect(assign([earlier, lowID, highID], frames) == ["first", "a", "z"])
        let left = window("zz-left", .init(x: 0, y: 50, width: 100, height: 100))
        #expect(assign([highID, earlier, left, lowID], Array(repeating: bounds, count: 4))
                == ["first", "zz-left", "a", "z"])
        // Extra windows that tie everywhere keep the panes-in-turn order.
        let same = (0..<6).reversed().map { window("w\($0)", .init(x: 350, y: 250, width: 300, height: 300)) }
        #expect(assign(same, panes(.grid)) == ["w0+w4", "w1+w5", "w2", "w3"])
    }

    /// Extra windows join the pane they overlap most, in reading order.
    /// Without overlap they join the nearest pane; full ties take the panes
    /// in turn.
    @Test func overflowJoinsTheMostOverlappedPaneThenTheNearest() {
        let left = window("left", .init(x: 0, y: 0, width: 500, height: 800))
        let right = window("right", .init(x: 500, y: 0, width: 500, height: 800))
        let inRight = (0..<2).map { window("in-right-\($0)", .init(x: 600 + Double($0 * 10), y: 500, width: 100, height: 100)) }
        #expect(assign(Array(inRight.reversed()) + [right, left], panes(.columns))
                == ["left", "right+in-right-0+in-right-1"])
        let nearLeft = (0..<3).map { window("near-left-\($0)", .init(x: Double($0 * 10), y: 900, width: 10, height: 10)) }
        #expect(assign(Array(nearLeft.reversed()) + [right, left], panes(.columns))
                == ["left+near-left-0+near-left-1+near-left-2", "right"])
        // Centred on the gap between the columns: equal distance to both.
        let tied = (0..<5).map { window("tied-\($0)", .init(x: 495, y: 900, width: 10, height: 10)) }
        #expect(assign(Array(tied.reversed()) + [right, left], panes(.columns))
                == ["left+tied-0+tied-2+tied-4", "right+tied-1+tied-3"])
    }

    @Test func boundedSearchHandlesManyWindowsAndFallsBackAboveFourPanes() {
        let members = (0..<10_000).map {
            window("w\($0)", .init(x: 350, y: Double($0), width: 300, height: 300))
        }
        let result = TabbedEntryAssignment.assign(windows: Array(members.reversed()), paneFrames: panes(.grid))
        let tabs = result.panes.flatMap { $0 }
        #expect(tabs.count == members.count)
        #expect(Set(tabs).count == members.count)
        // Above four panes the members follow window reading order.
        let fallback = TabbedEntryAssignment.assign(windows: Array(members.reversed()),
                                                    paneFrames: Array(repeating: bounds, count: 5))
        #expect(fallback.primary == members.prefix(5).map(\.id))
        #expect(fallback.panes.flatMap { $0 }.count == members.count)
    }

    private struct Seed {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next(_ upper: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Int((state >> 32) % UInt64(upper))
        }
    }

}
