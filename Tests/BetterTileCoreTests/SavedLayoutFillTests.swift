import Foundation
import Testing
@testable import BetterTileCore

@Suite(.serialized) struct SavedLayoutFillTests {
    typealias F = SavedLayoutFillAcceptanceTests
    typealias App = F.App

    @Test func preferredCardinalityPrecedesRanksAndInvalidEdgesHaveDummies() throws {
        let document = SavedLayoutDocument(name: "Dummies", mode: .manual,
            slots: [.init(id: "a", prefer: [.app(App.safari)]), .init(id: "b")],
            windows: [.init(slot: "a", rect: .init(x: 0, y: 0, width: 0.5, height: 1)),
                      .init(slot: "b", rect: .init(x: 0.5, y: 0, width: 0.5, height: 1))])
        let windows = F.windows([("safari", App.safari, nil), ("mail", App.mail, nil),
                                 ("notes", App.notes, nil), ("pages", App.pages, nil)])
        let targets = Dictionary(uniqueKeysWithValues: document.windows.map { ($0.slot, $0.rect) })
        let preferred = SavedLayoutPositionMatching.assign(slots: document.slots, windows: windows,
            targets: targets, in: F.workArea, preferences: ["a": [App.safari], "b": []])
        #expect(preferred == ["a": F.id("safari")])
        let plan = try F.plan(document, windows)
        #expect(plan.slotReasons == ["a": .preferred(rank: 0), "b": .largestFreeSlot])
        #expect(plan.assignments["b"] == F.id("mail"))

        var two = document
        two.slots = [.init(id: "a", prefer: [.app(App.safari), .app(App.chrome)]),
                     .init(id: "b", prefer: [.app(App.safari)])]
        let cardinality = try F.plan(two, F.windows([("safari", App.safari, nil), ("chrome", App.chrome, nil)]))
        #expect(cardinality.assignments == ["a": F.id("chrome"), "b": F.id("safari")])
    }

    @Test func equallyLargeGapPanesChooseNearestAndExactTiesChooseLeft() throws {
        var document = SavedLayoutDocument(name: "Thirds", mode: .bento,
            layout: .split(axis: .vertical, ratios: [1.0 / 3, 1.0 / 3, 1.0 / 3],
                           children: [.slot("z-left"), .slot("middle"), .slot("a-right")]),
            slots: [.init(id: "z-left"), .init(id: "middle"), .init(id: "a-right")], paneGap: 6)
        let leaves = SavedLayoutCanvas.leaves(document.layout!, paneGap: 6)
        let windows = F.windows([("right", App.mail, leaves[2].rect.frame(in: F.workArea)),
                                 ("middle", App.pages, leaves[1].rect.frame(in: F.workArea))])
        let plan = try F.plan(document, windows)
        #expect(plan.assignments == ["a-right": F.id("right"), "middle": F.id("middle")])
        #expect(plan.emptySlots == ["z-left"])
        document.layout = .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("z-left"), .slot("a-right")])
        document.slots.remove(at: 1)
        let tied = try F.plan(document, F.windows([("center", App.mail, F.anywhere)]))
        #expect(tied.assignments == ["z-left": F.id("center")])
    }

    @Test func foreignWindowsNeedPreferencesAndKeepTheirOwnCoordinates() throws {
        let local = F.windows([("local", App.mail, F.frame(0, 0, 0.5, 1))])[0]
        var foreign = SavedLayoutEligibleWindow(id: F.id("foreign"), bundleID: App.safari,
            frame: .init(x: 2500, y: 0, width: 500, height: 800),
            matchingFrame: .init(x: 0.5, y: 0, width: 0.5, height: 1), frontRank: 0)
        let unpreferred = try F.plan(F.writing(), [foreign, local])
        #expect(unpreferred.assignments == ["L": local.id])
        #expect(unpreferred.extras[foreign.id] == nil)
        #expect(unpreferred.unmatchedWindowIDs.contains(foreign.id))
        #expect(F.bento(unpreferred)?.floatingWindowIDs.contains(foreign.id) == false)
        #expect(!unpreferred.placements.contains { $0.windowID == foreign.id })
        var document = F.writing()
        document.slots[1].prefer = [.app(App.safari)]
        let preferred = try F.plan(document, [local, foreign])
        #expect(preferred.assignments == ["L": local.id, "R": foreign.id])
        #expect(preferred.slotReasons["R"] == .preferred(rank: 0))
        foreign.bundleID = App.music
        #expect(try F.plan(document, [local, foreign]).unmatchedWindowIDs.contains(foreign.id))
    }

    @Test func choicesCanOverrideAppPreferencesAndFramesStillSteerSameApp() throws {
        let windows = F.windows([("a", App.safari, F.frame(0, 0, 0.5, 1)),
                                 ("b", App.safari, F.frame(0.5, 0, 0.5, 1)), ("mail", App.mail, nil)])
        let hints: [String: NormalizedRect] = ["L": .init(x: 0.5, y: 0, width: 0.5, height: 1),
                                              "R": .init(x: 0, y: 0, width: 0.5, height: 1)]
        let plan = try SavedLayoutPlanner.plan(F.twoBrowsers, in: F.workArea, windows: windows,
            appGroups: F.appGroups, preferredFrames: hints)
        #expect(plan.assignments == ["L": F.id("b"), "R": F.id("a")])
        let choice = try SavedLayoutPlanner.plan(F.twoBrowsers, in: F.workArea, windows: windows,
            appGroups: F.appGroups, choices: ["L": F.id("mail")], preferredFrames: hints)
        #expect(choice.assignments == ["L": F.id("mail"), "R": F.id("a")])
        #expect(choice.slotReasons["L"] == .chosen)
        #expect(throws: SavedLayoutValidationError.self) {
            try SavedLayoutPlanner.plan(F.twoBrowsers, in: F.workArea, windows: windows,
                choices: ["L": F.id("mail"), "R": F.id("mail")])
        }
    }

    @Test func tabMatesAndAlreadyAddedSameAppTabsChooseTheirPane() throws {
        let placed = F.windows([("xcode", App.xcode, nil), ("safari", App.safari, nil), ("terminal", App.terminal, nil)])
        let initial = try #require(F.tabbed(try F.plan(F.coding, placed)))
        var previous = try #require(TabbedLayoutState(adopting: BentoLayoutState(
            root: initial.layout.root, floatingWindowIDs: [F.id("slack-1"), F.id("slack-2")], metrics: initial.layout.metrics)))
        // Previous pane membership can differ from the target shape. Give Slack a Safari mate.
        let right = try #require(previous.pane(containing: F.id("safari"))?.id)
        previous.move(F.id("slack-1"), to: right)
        previous.move(F.id("slack-2"), to: right)
        let extras = F.windows([("slack-1", App.slack, F.frame(0, 0, 0.6, 1)),
                                ("slack-2", App.slack, F.frame(0, 0, 0.6, 1))])
        let plan = try SavedLayoutPlanner.plan(F.coding, in: F.workArea, windows: extras + placed.map {
            var w = $0; w.frontRank += 2; return w
        }, appGroups: F.appGroups, currentSession: .tabbed(previous))
        #expect(plan.extras[F.id("slack-1")] == .tab(groupID: "g-rt", reason: .tabMates))
        #expect(plan.extras[F.id("slack-2")] == .tab(groupID: "g-rt", reason: .sameApp))
        let state = try #require(F.tabbed(plan))
        #expect(state.pane(containing: F.id("safari"))?.selected == F.id("slack-1"))
        #expect(state.pane(containing: F.id("safari"))?.tabs == [F.id("safari"), F.id("slack-1"), F.id("slack-2")])
    }

    /// Restore leaves an extra tab with the saved tabs beside it. Apply puts it with its app.
    /// When every tab is in one pane, that pane says nothing, and the app decides.
    @Test func restoreLeavesAnExtraTabInItsPane() throws {
        let placed = F.windows([("xcode", App.xcode, nil), ("safari", App.safari, nil), ("terminal", App.terminal, nil)])
        let extras = F.windows([("extra-1", App.xcode, F.anywhere), ("extra-2", App.notes, F.anywhere)])
        let initial = try #require(F.tabbed(try F.plan(F.coding, placed)))
        func plan(_ previous: TabbedLayoutState, restoring: Bool) throws -> SavedLayoutApplyPlan {
            try SavedLayoutPlanner.plan(F.coding, in: F.workArea, windows: placed + extras, appGroups: F.appGroups,
                                        choices: ["main": F.id("xcode"), "rt": F.id("safari"), "rb": F.id("terminal")],
                                        currentSession: .tabbed(previous), extraTabsStayWith: restoring ? Set((placed + extras).map(\.id)) : nil)
        }
        var split = try #require(TabbedLayoutState(adopting: BentoLayoutState(
            root: initial.layout.root, floatingWindowIDs: Set(extras.map(\.id)), metrics: initial.layout.metrics)))
        let right = try #require(split.pane(containing: F.id("safari"))?.id)
        split.move(F.id("extra-2"), to: right)
        split.move(F.id("extra-1"), to: right)
        let restored = try plan(split, restoring: true)
        #expect(extras.allSatisfy { restored.extras[$0.id] == .tab(groupID: "g-rt", reason: .tabMates) }, "\(restored.extras)")
        #expect(F.tabbed(restored)?.pane(containing: F.id("safari"))?.tabs == [F.id("safari"), F.id("extra-2"), F.id("extra-1")])
        #expect(try plan(split, restoring: false).extras[F.id("extra-1")] == .tab(groupID: "g-main", reason: .sameApp))
        var single = try #require(TabbedLayoutState(adopting: BentoLayoutState(
            root: .leaf(F.id("xcode")), floatingWindowIDs: Set((placed.dropFirst() + extras).map(\.id)), metrics: initial.layout.metrics)))
        let only = try #require(single.pane(containing: F.id("xcode"))?.id)
        for window in placed.dropFirst() + extras { single.move(window.id, to: only) }
        let apart = try plan(single, restoring: true).extras
        #expect(apart[F.id("extra-1")] == .tab(groupID: "g-main", reason: .sameApp) && apart[F.id("extra-2")] == .tab(groupID: "g-rb", reason: .listedApp), "\(apart)")
    }

    @Test func aFloatingSelectionLeavesTheNextSavedTabInFront() throws {
        let document = SavedLayoutDocument(name: "Work", mode: .tabbed,
            layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.group("left"), .group("right")]),
            slots: [.init(id: "mail", prefer: [.app(App.mail)]), .init(id: "slack", prefer: [.app(App.slack)]),
                    .init(id: "notes", prefer: [.app(App.notes)])],
            groups: [.init(id: "left", slots: ["mail"], selected: "mail"),
                     .init(id: "right", slots: ["slack", "notes"], selected: "slack")])
        var windows = F.windows([("mail", App.mail, nil), ("slack", App.slack, nil), ("notes", App.notes, nil),
                                 ("music", App.music, F.frame(0.6, 0.1, 0.3, 0.6))])
        windows[0].minimumSize = .init(width: 450, height: 200)
        windows[1].minimumSize = .init(width: 760, height: 200)
        let plan = try F.plan(document, windows)
        let pane = try #require(F.tabbed(plan)?.pane(containing: F.id("notes")))
        #expect(plan.oversized == [F.id("slack")])
        #expect(pane.tabs == [F.id("notes"), F.id("music")])
        #expect(pane.selected == F.id("notes"))
    }

    @Test func addingPanesPreservesDeliberateEmptyNodesAndIsDeterministic() throws {
        let document = SavedLayoutDocument(name: "Empty", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("L"), .empty]),
            slots: [.init(id: "L", prefer: [.app(App.safari)])], extraWindows: .addAsPanes)
        let windows = F.windows([("safari", App.safari, nil), ("mail", App.mail, nil)])
        let plan = try F.plan(document, windows)
        #expect(plan.extras[F.id("mail")] == .addedAsPane)
        #expect(F.vacancies(try #require(F.bento(plan)).root) == 1)
        #expect(try F.plan(document, windows.reversed()) == plan)
        let overflowWindows = F.windows((0..<9).map { ("w\($0)", App.mail, F.anywhere) })
        let overflow = try F.plan(F.writing(extraWindows: .addAsPanes), overflowWindows)
        #expect(F.bento(overflow)?.root?.windowIDs.count == 6)
        #expect(overflow.extras.values.filter { $0 == .addedAsPane }.count == 4)
        #expect(overflow.extras.values.filter { $0 == .floating }.count == 3)
        for window in overflowWindows where overflow.extras[window.id] == .floating {
            #expect(!overflow.placements.contains { $0.windowID == window.id })
        }
        #expect(try F.plan(F.writing(extraWindows: .addAsPanes), overflowWindows.reversed()) == overflow)
    }

    // Exercise every workload in CI. Only collect repeated timings in a focused run.
    private func checkPlan(_ document: SavedLayoutDocument, _ windows: [SavedLayoutEligibleWindow],
                           runs: Int) throws -> SavedLayoutApplyPlan {
        let plan = try F.plan(document, windows)
        let matched = min(document.slots.count, windows.count)
        #expect(plan.assignments.count == matched)
        #expect(Set(plan.assignments.values).count == matched)
        #expect(plan.extras.count == windows.count - matched)
        guard ProcessInfo.processInfo.environment["BETTERTILE_PLAN_BENCH"] == "1" else { return plan }

        var times: [Double] = []
        for _ in 0..<runs {
            let start = ContinuousClock.now // real-time: measures actual fill-planner duration
            let repeatPlan = try F.plan(document, windows)
            let elapsed = start.duration(to: .now).components // real-time: ends the fill-planner measurement
            times.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            #expect(repeatPlan == plan)
        }
        times.sort()
        let median = (times[(runs - 1) / 2] + times[runs / 2]) / 2
        print("SavedLayoutFill \(document.slots.count)x\(windows.count) median_ms=\(median) runs=\(runs)")
        return plan
    }

    @Test func sixSlotsPreferFirstChoiceAcrossTwelveWindows() throws {
        let ids = (0..<6).map { "s\($0)" }
        let document = SavedLayoutDocument(name: "Six", mode: .manual,
            slots: ids.map { .init(id: $0, prefer: [.app(App.safari), .app(App.chrome)]) },
            windows: ids.enumerated().map { .init(slot: $0.element,
                rect: .init(x: Double($0.offset % 3) / 3, y: Double($0.offset / 3) / 2, width: 1.0 / 3, height: 0.5)) })
        let windows = F.windows((0..<12).map { ("w\($0)", $0 % 2 == 0 ? App.safari : App.chrome, F.anywhere) })
        let plan = try checkPlan(document, windows, runs: 20)
        #expect(Set(plan.assignments.values) == Set(windows.filter { $0.bundleID == App.safari }.map(\.id)))
    }

    @Test func largeManualAndTabbedPlansFillAvailableSlots() throws {
        let slots = (0..<64).map { SavedLayoutSlot(id: String(format: "s%02d", $0), prefer: [.group("Browser")]) }
        let manual = SavedLayoutDocument(name: "64", mode: .manual, slots: slots,
            windows: slots.enumerated().map { .init(slot: $0.element.id, rect: .init(
                x: Double($0.offset % 8) / 8, y: Double($0.offset / 8) / 8, width: 0.125, height: 0.125)) })
        let smallWindows = F.windows((0..<16).map { ("w\($0)", App.safari,
            F.frame(0.8, 0.8, 0.125, 0.125)) })
        let partial = try checkPlan(manual, smallWindows, runs: 5)
        #expect(partial.emptySlots.count == 48)

        // Without preferences the first pass has no matches, but the distance
        // pass must still place every window even if input order is reversed.
        var shape = manual
        shape.slots = slots.map { SavedLayoutSlot(id: $0.id) }
        let exact = F.windows(shape.windows.enumerated().map { index, placement in
            let r = placement.rect
            return ("w\(index)", App.safari, F.frame(r.x, r.y, r.width, r.height))
        })
        let filled = try checkPlan(shape, exact.reversed(), runs: 5)
        for (slot, window) in zip(shape.slots, exact) {
            #expect(filled.assignments[slot.id] == window.id)
        }

        let groups = (0..<12).map { SavedLayoutGroup(id: "g\($0)", slots: ["s\($0)"], selected: "s\($0)") }
        let tabbed = SavedLayoutDocument(name: "12", mode: .tabbed,
            layout: .split(axis: .vertical, ratios: Array(repeating: 0.25, count: 4), children: (0..<4).map { column in
                .split(axis: .horizontal, ratios: Array(repeating: 1.0 / 3, count: 3), children: (0..<3).map {
                    .group("g\(column * 3 + $0)")
                })
            }), slots: (0..<12).map { .init(id: "s\($0)", prefer: [.group("Browser")]) }, groups: groups)
        let manyWindows = F.windows((0..<20).map { ("w\($0)", App.safari, F.anywhere) })
        let full = try checkPlan(tabbed, manyWindows, runs: 5)
        #expect(full.emptySlots.isEmpty)
    }
}

extension SavedLayoutFillTests {
    @Test func preferredAssignmentMatchesExhaustiveOracleIncludingTranspose() {
        struct Seed {
            var state: UInt64 = 0x1C_2026
            mutating func next(_ upper: Int) -> Int {
                state = state &* 6_364_136_223_846_793_005 &+ 1
                return Int((state >> 32) % UInt64(upper))
            }
        }
        struct Outcome {
            var priority: [Int]
            var distance: Double
            var ids: [Int]
        }
        var seed = Seed()
        var checked = 0
        let sizes = (1...5).flatMap { n in (0...5).map { (n, $0) } } + [(8, 3), (8, 4)]
        for (n, m) in sizes { for variant in 0..<8 {
            let slots = (0..<n).map { SavedLayoutSlot(id: "s\($0)") }
            var preferences: [String: [String]] = [:]
            var targets: [String: NormalizedRect] = [:]
            for slot in slots {
                preferences[slot.id] = (0..<3).filter { _ in seed.next(3) != 0 }.map { "com.test.a\($0)" }
                targets[slot.id] = .init(x: Double(seed.next(4)) / 5, y: Double(seed.next(4)) / 5, width: 0.1, height: 0.1)
            }
            let common = F.frame(0.3, 0.3, 0.1, 0.1)
            let windows = (0..<m).map { index in
                SavedLayoutEligibleWindow(id: F.id("w\(index)"), bundleID: "com.test.a\(seed.next(3))",
                    frame: variant < 3 || (variant < 6 && index < 2) ? common
                        : F.frame(Double(seed.next(4)) / 5 + (variant == 7 ? 1e-13 : 0), Double(seed.next(4)) / 5, 0.1, 0.1))
            }
            var outcomes: [Outcome] = []
            func enumerate(_ row: Int, _ used: Set<Int>, _ priority: [Int], _ distance: Double, _ ids: [Int]) {
                if row == n { outcomes.append(.init(priority: priority, distance: distance, ids: ids)); return }
                enumerate(row + 1, used, priority, distance, ids + [m])
                for column in windows.indices where !used.contains(column) {
                    guard let rank = preferences[slots[row].id]!.firstIndex(of: windows[column].bundleID) else { continue }
                    var next = priority; next[0] -= 1; next[rank + 1] -= 1
                    enumerate(row + 1, used.union([column]), next,
                        distance + SavedLayoutPositionMatching.distance(windows[column], to: targets[slots[row].id]!, in: F.workArea), ids + [column])
                }
            }
            enumerate(0, [], [0, 0, 0, 0], 0, [])
            let bestPriority = outcomes.map(\.priority).min { $0.lexicographicallyPrecedes($1) }!
            let preferred = outcomes.filter { $0.priority == bestPriority }
            let bestDistance = preferred.map(\.distance).min()!
            let expected = preferred.filter { $0.distance <= bestDistance + 1e-12 }.min { $0.ids.lexicographicallyPrecedes($1.ids) }!
            let expectedIDs = Dictionary(uniqueKeysWithValues: expected.ids.enumerated().compactMap { row, column in
                column < m ? (slots[row].id, windows[column].id) : nil
            })
            let actual = SavedLayoutPositionMatching.assign(slots: slots.reversed(), windows: windows.reversed(),
                targets: targets, in: F.workArea, preferences: preferences)
            #expect(actual == expectedIDs, "n=\(n), m=\(m), variant=\(variant)")
            checked += 1
        } }
        print("SavedLayoutFill preferred exhaustive oracle: \(checked) cases, including transpose and exact ties")
    }
}

extension SavedLayoutFillTests {
    @Test func capturedTabbedSlotsKeepTheirOrderWithoutFrontRanks() throws {
        let document = SavedLayoutDocument(name: "Tabs", mode: .tabbed, layout: .group("pane"),
            slots: [.init(id: "first", prefer: [.app(App.safari)]), .init(id: "second", prefer: [.app(App.chrome)])],
            groups: [.init(id: "pane", slots: ["first", "second"], selected: "first")])
        let windows = [SavedLayoutEligibleWindow(id: F.id("z"), bundleID: App.safari, frame: F.anywhere),
                       .init(id: F.id("a"), bundleID: App.chrome, frame: F.anywhere)]
        let plan = try F.plan(document, windows)
        #expect(F.tabbed(plan)?.panes[0].tabs == [F.id("z"), F.id("a")])
        #expect(F.tabbed(plan)?.panes[0].selected == F.id("z"))
        var unpreferred = document
        unpreferred.slots = [.init(id: "first"), .init(id: "second")]
        let partial = try F.plan(unpreferred, [windows[1]])
        #expect(partial.assignments == ["first": F.id("a")])
        #expect(partial.emptySlots == ["second"])
    }
}

extension SavedLayoutFillTests {
    @Test func sixteenManualRectanglesKeepExactMatches() throws {
        let slots = (0..<16).map { SavedLayoutSlot(id: String(format: "s%02d", $0), prefer: [.group("Browser")]) }
        let document = SavedLayoutDocument(name: "Sixteen", mode: .manual, slots: slots,
            windows: slots.enumerated().map { .init(slot: $0.element.id,
                rect: .init(x: Double($0.offset % 4) / 4, y: Double($0.offset / 4) / 4, width: 0.25, height: 0.25)) })
        let specs: [(String, String, BTRect?)] = (0..<16).map { index in
            let app = index % 2 == 0 ? App.safari : App.chrome
            let frame = F.frame(Double(index % 4) / 4, Double(index / 4) / 4, 0.25, 0.25)
            return ("w\(index)", app, frame)
        }
        let windows = F.windows(specs)
        let plan = try checkPlan(document, windows, runs: 20)
        for (slot, window) in zip(slots, windows) {
            #expect(plan.assignments[slot.id] == window.id)
        }
    }
}

extension SavedLayoutFillTests {
    /// Two windows of one app that BetterTile does not know, for example after a restart.
    @Test(arguments: [false, true]) func theSizeDecidesAtTheSameCentre(_ swapped: Bool) throws {
        let large = NormalizedRect(x: 0, y: 0, width: 1, height: 1), small = NormalizedRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        let document = SavedLayoutDocument(name: "Work", mode: .manual,
            slots: [.init(id: "large", prefer: [.app(App.safari)]), .init(id: "small", prefer: [.app(App.safari)])],
            windows: [.init(slot: "large", rect: large), .init(slot: "small", rect: small)])
        let ids = swapped ? ["b", "a"] : ["a", "b"]
        let windows = [SavedLayoutEligibleWindow(id: F.id(ids[0]), bundleID: App.safari, frame: large.frame(in: F.workArea)),
                       .init(id: F.id(ids[1]), bundleID: App.safari, frame: small.frame(in: F.workArea))]
        #expect(try F.plan(document, windows).assignments == ["large": F.id(ids[0]), "small": F.id(ids[1])])
    }

    /// Save writes a window over the edge inside the display. It is still the same window.
    @Test func aWindowOverTheEdgeCountsInside() throws {
        let inside = NormalizedRect(x: 0.5, y: 0.1, width: 0.5, height: 0.6), other = NormalizedRect(x: 0.6, y: 0.1, width: 0.4, height: 0.6)
        let document = SavedLayoutDocument(name: "Work", mode: .manual,
            slots: [.init(id: "edge", prefer: [.app(App.safari)]), .init(id: "other", prefer: [.app(App.safari)])],
            windows: [.init(slot: "edge", rect: inside), .init(slot: "other", rect: other)])
        var over = inside
        over.x = 0.8
        let windows = [SavedLayoutEligibleWindow(id: F.id("edge"), bundleID: App.safari, frame: over.frame(in: F.workArea)),
                       .init(id: F.id("other"), bundleID: App.safari, frame: other.frame(in: F.workArea))]
        #expect(try F.plan(document, windows).assignments == ["edge": F.id("edge"), "other": F.id("other")])
    }
}
