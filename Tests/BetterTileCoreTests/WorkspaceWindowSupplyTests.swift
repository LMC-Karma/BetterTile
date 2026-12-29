// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing

@Suite struct WorkspaceWindowSupplyTests {
    typealias Window = WorkspaceWindowSupply.Window
    private func desktop(_ number: UInt64, _ display: String = "main") -> SavedLayoutDesktop {
        .init(displayID: .init(rawValue: display), spaceID: .init(rawValue: number))
    }
    private func target(_ desktop: SavedLayoutDesktop, _ apps: String...) -> WorkspaceRestoreTarget {
        let slots = apps.enumerated().map { SavedLayoutSlot(id: "slot-\($0 + 1)", bundleID: $1) }
        return .init(id: .init(rawValue: UUID()), desktop: desktop, capture: .init(name: "Workspace", mode: .manual, slots: slots))
    }
    private func window(_ id: String, _ app: String, _ desktop: SavedLayoutDesktop, minimized: Bool = false,
                        home: SavedLayoutDesktop? = nil) -> Window {
        .init(id: .init(rawValue: id), app: app, desktop: desktop, isMinimized: minimized, home: home)
    }

    @Test func onlyAppsWithTooFewOpenWindowsAreMissing() {
        let supply = WorkspaceWindowSupply(windows: [window("1", "Mail", desktop(1)), window("2", "Notes", desktop(1), minimized: true)],
                                           needs: WorkspaceWindowSupply.needs(of: [target(desktop(1), "mail", "Notes", "Mail"), target(desktop(2), "Mail")]))
        #expect(supply.missing(on: desktop(1)) == ["mail", "notes"])
        #expect(supply.missing(on: desktop(3)).isEmpty)
        // A minimized window can come back, so only Mail needs another window.
        #expect(supply.short == ["mail"])
    }

    @Test func aSpareCanBecomeTheOnlyWindowOfItsDesktop() {
        let here = desktop(1), other = desktop(2)
        let needs = WorkspaceWindowSupply.needs(of: [target(here, "Mail"), target(other, "Mail")])
        let own = window("own", "Mail", other, home: other)
        let first = window("first", "Mail", other), next = window("next", "Mail", other)
        let both = WorkspaceWindowSupply(windows: [own, first, next], needs: needs)
        #expect(both.canSpare(first.id, for: here))
        #expect(both.canSpare(next.id, for: here))
        #expect(!both.canSpare(next.id, for: here, except: [next.id]))
        #expect(!both.canSpare(own.id, for: here))
        let last = WorkspaceWindowSupply(windows: [first], needs: needs)
        #expect(!last.canSpare(first.id, for: here))
        #expect(!last.canSpare(next.id, for: here))
        let moved = window("moved", "Mail", other, home: here)
        #expect(WorkspaceWindowSupply(windows: [moved], needs: needs).canSpare(moved.id, for: here))
    }

    /// A window taken out of the Dock can move to the front of the app's list.
    @Test func focusAloneDoesNotReserveTheSpareForItsSource() {
        let source = desktop(1), destination = desktop(2), third = desktop(3)
        let needs = WorkspaceWindowSupply.needs(of: [target(source, "Mail"), target(destination, "Mail"), target(third, "Mail")])
        let first = window("newly-open", "Mail", source)
        let other = window("other", "Mail", source)
        func canMove(_ alternate: Window) -> Bool {
            WorkspaceWindowSupply(windows: [first, alternate], needs: needs).canSpare(first.id, for: destination)
        }
        #expect(canMove(other))
        #expect(!canMove(window("in-dock", "Mail", source, minimized: true)))
        #expect(!canMove(window("elsewhere", "Mail", third)))
        #expect(!canMove(window("reserved", "Mail", source, home: third)))
        #expect(!canMove(window("other-app", "Notes", source)))
        let two = WorkspaceWindowSupply.needs(of: [target(source, "Mail", "Mail"), target(destination, "Mail")])
        #expect(!WorkspaceWindowSupply(windows: [first, other], needs: two).canSpare(first.id, for: destination))
    }

    /// The nearest spare window comes first, and no saved desktop loses one that it needs.
    @Test func sparesComeFromTheNearestPlace() {
        let here = desktop(1), saved = desktop(2), other = desktop(3), far = desktop(9, "second")
        var windows = [window("far", "Mail", far), window("other", "Mail", other), window("newer", "Mail", saved),
                       window("older", "Mail", saved), window("minimized", "Mail", here, minimized: true)]
        let targets = [target(here, "Mail"), target(saved, "Mail")]
        for expected in ["minimized", "older", "other", "far"] {
            let supply = WorkspaceWindowSupply(windows: windows, needs: WorkspaceWindowSupply.needs(of: targets))
            #expect(supply.source(of: "mail", for: here)?.id.rawValue == expected)
            windows.removeAll { $0.id.rawValue == expected }
        }
        // The last one is the saved window of the other desktop.
        #expect(WorkspaceWindowSupply(windows: windows, needs: WorkspaceWindowSupply.needs(of: targets)).source(of: "mail", for: here) == nil)
    }

    /// Two windows of one app: the one that was saved here comes, and the other one stays at home.
    @Test func theWindowThatWasSavedHereComesFirst() {
        let here = desktop(1), saved = desktop(2), other = desktop(3)
        func source(_ windows: Window...) -> String? {
            WorkspaceWindowSupply(windows: windows, needs: WorkspaceWindowSupply.needs(of: [target(here, "Mail"), target(saved, "Mail")]))
                .source(of: "mail", for: here)?.id.rawValue
        }
        let own = window("own", "Mail", saved, home: here), twin = window("twin", "Mail", saved, home: saved)
        #expect(source(own, twin) == "own")
        #expect(source(twin, own) == "own")
        #expect(source(twin, window("new", "Mail", saved)) == "new")
        #expect(source(twin, window("new", "Mail", saved), window("own", "Mail", other, home: here)) == "own")
        #expect(source(twin, window("far", "Mail", desktop(9, "second"), home: desktop(9, "second"))) == "far")
        // The saved desktop needs a window too. It gets another one.
        #expect(source(own) == "own")
        // The one that was saved here comes before an old one in the Dock.
        #expect(source(window("old", "Mail", here, minimized: true), own) == "own")
    }

    /// Each of two windows stands where the other one was saved. Counting windows alone would find nothing to do.
    @Test func aWindowInTheWrongPlaceDoesNotCount() {
        let first = desktop(1), second = desktop(2), third = desktop(3)
        func supply(_ windows: Window...) -> WorkspaceWindowSupply {
            .init(windows: windows, needs: WorkspaceWindowSupply.needs(of: [target(first, "Mail"), target(second, "Mail")]))
        }
        let a = window("a", "Mail", second, home: first), b = window("b", "Mail", first, home: second)
        let exchanged = supply(a, b)
        #expect(exchanged.missing(on: first) == ["mail"] && exchanged.missing(on: second) == ["mail"])
        #expect(exchanged.source(of: "mail", for: first)?.id == a.id && exchanged.source(of: "mail", for: second)?.id == b.id)
        // One that does not come leaves its place to the window that is there.
        #expect(exchanged.missing(on: first, except: [a.id]).isEmpty)
        // One of the two is closed. The other one still goes home, and a new one opens on the second desktop.
        let left = supply(window("a", "Mail", third, home: second))
        #expect(left.missing(on: first) == ["mail"] && left.source(of: "mail", for: first) == nil)
        #expect(left.source(of: "mail", for: second)?.id == a.id)
    }

    @Test func aWindowThatWasTriedLeavesItsTurnToTheNext() {
        let supply = WorkspaceWindowSupply(windows: [window("a", "Mail", desktop(2)), window("b", "Mail", desktop(2), minimized: true)],
                                           needs: WorkspaceWindowSupply.needs(of: [target(desktop(1), "Mail")]))
        #expect(supply.source(of: "mail", for: desktop(1))?.id.rawValue == "b")
        #expect(supply.source(of: "mail", for: desktop(1), except: [.init(rawValue: "b")])?.id.rawValue == "a")
        #expect(supply.source(of: "mail", for: desktop(1), except: [.init(rawValue: "a"), .init(rawValue: "b")]) == nil)
    }
}

@Suite struct SavedLayoutPruningTests {
    private func document() -> SavedLayoutDocument {
        SavedLayoutDocument(name: "Workspace", mode: .bento,
            layout: .split(axis: .horizontal, ratios: [0.5, 0.3, 0.2], children: [
                .slot("slot-1"), .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("slot-2"), .slot("slot-3")]), .slot("slot-4"),
            ]), slots: (1...4).map { SavedLayoutSlot(id: "slot-\($0)", bundleID: "app.\($0)") })
    }

    /// Every combination of missing windows still gives a layout that BetterTile accepts.
    @Test(arguments: 1..<15) func theOtherPanesTakeTheRoom(_ mask: Int) throws {
        let gone = Set((0..<4).filter { mask & (1 << $0) != 0 }.map { "slot-\($0 + 1)" })
        let result = document().removing(gone)
        #expect(result.slots.map(\.id) == document().slots.map(\.id).filter { !gone.contains($0) })
        #expect(throws: Never.self) { try SavedLayoutValidator.requireValid(result) }
        let windows = result.slots.enumerated().map { index, slot in
            SavedLayoutEligibleWindow(id: .init(rawValue: "\(index)"), bundleID: "app.\(slot.id.last!)",
                                      frame: .init(x: 0, y: 0, width: 200, height: 200), constraints: .init(), frontRank: index)
        }
        let area = BTRect(x: 0, y: 0, width: 1200, height: 800)
        let plan = try SavedLayoutPlanner.plan(result, in: area, windows: windows)
        #expect(plan.assignments.count == result.slots.count && plan.emptySlots.isEmpty)
        #expect(SavedLayoutPlanner.matches(document(), in: area, windows: windows) == plan.assignments)
    }

    @Test func sharesStayInProportion() {
        #expect(document().removing(["slot-2", "slot-3"]).layout
            == .split(axis: .horizontal, ratios: [0.5 / 0.7, 0.2 / 0.7], children: [.slot("slot-1"), .slot("slot-4")]))
        #expect(document().removing([]) == document())
    }

    /// A Tabbed pane goes with its last tab. One that was saved empty stays.
    @Test func tabsAndTheirPanesGo() {
        let tabbed = SavedLayoutDocument(name: "Workspace", mode: .tabbed,
            layout: .split(axis: .horizontal, ratios: [0.4, 0.4, 0.2], children: [.group("a"), .group("b"), .group("c")]),
            slots: (1...3).map { SavedLayoutSlot(id: "slot-\($0)", bundleID: "app.\($0)") },
            groups: [.init(id: "a", slots: ["slot-1", "slot-2"], selected: "slot-1"), .init(id: "b", slots: ["slot-3"], selected: "slot-3"),
                     .init(id: "c", slots: [], selected: nil)])
        let result = tabbed.removing(["slot-1", "slot-3"])
        #expect(result.groups == [.init(id: "a", slots: ["slot-2"], selected: "slot-2"), .init(id: "c", slots: [], selected: nil)])
        #expect(result.layout == .split(axis: .horizontal, ratios: [0.4 / (0.4 + 0.2), 0.2 / (0.4 + 0.2)], children: [.group("a"), .group("c")]))
    }
}
