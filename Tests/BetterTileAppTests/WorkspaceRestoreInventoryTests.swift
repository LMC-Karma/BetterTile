// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing
@testable import BetterTileApp

@Suite struct WorkspaceRestoreInventoryTests {
    private typealias Plan = WorkspaceRestorePlan
    private typealias Inventory = WorkspaceRestoreInventory
    private let display = DisplayID(rawValue: "main")
    private let other = DisplayID(rawValue: "other")
    private let here = NativeSpaceID(rawValue: 1)
    private let there = NativeSpaceID(rawValue: 2)
    private let spare = NativeSpaceID(rawValue: 3)
    private let full = NativeSpaceID(rawValue: 4)
    private let second = NativeSpaceID(rawValue: 5)

    private func window(_ name: String, pid: Int32 = 30, app: String = "test.editor") -> WindowSnapshot {
        .init(id: .init(rawValue: name), processIdentifier: pid, bundleIdentifier: app,
              frame: .init(x: 10, y: 20, width: 400, height: 300), displayID: display)
    }

    private func target(_ space: NativeSpaceID, app: String = "test.editor") -> Plan.Target {
        let capture = SavedLayoutDocument(name: "Test", mode: .manual,
            slots: [.init(id: "a", bundleID: app)],
            windows: [.init(slot: "a", rect: .init(x: 0, y: 0, width: 1, height: 1))])
        return .init(id: WorkspaceID(), desktop: .init(displayID: display, spaceID: space), capture: capture)
    }

    private func inventory(_ entries: [(WindowSnapshot, NativeSpaceID)], current: NativeSpaceID? = nil,
                           revision: UInt64 = 2, visits: Set<WindowID> = [], unverified: Set<WindowID> = [],
                           sessions: [LayoutSession] = [],
                           change: (inout NativeDesktopObservation) -> Void = { _ in }) -> Inventory? {
        var desktop = NativeDesktopObservation(currentSpaceByDisplay: [display: current ?? here, other: second],
            knownSpacesByDisplay: [display: [here, there, spare, full], other: [second]], fullscreenSpaceIDs: [full])
        desktop.desktopOrder = [display: [here, there, spare, full], other: [second]]
        for (window, space) in entries { desktop.windowMembership[window.id] = [space] }
        change(&desktop)
        let windows = entries.map(\.0)
        let visible = Set(entries.filter { desktop.currentSpaceByDisplay.values.contains($0.1) }.map { $0.0.id })
        let rows = WindowInventory(revision: revision, verifiedWindows: windows, visibleWindowIDs: visible,
            confirmedOffscreenIDs: Set(windows.map(\.id)).subtracting(visible).subtracting(unverified),
            visitOnlyIDs: visits, desktop: desktop)
        let source = WorkspaceObservation(inventory: rows, windows: windows, desktop: desktop, frontmostPID: nil,
                                          focusedID: nil, generation: 0, target: nil, bindingRevision: revision)
        return Inventory(source, on: display, sessions: sessions)
    }

    @Test func reviewKeepsOnlyOrdinaryVerifiedWindowsOfItsDisplay() throws {
        let a = window("local"), b = window("remote")
        var c = window("other")
        c.displayID = other
        let entries = [(a, here), (b, there), (c, second), (window("full"), full)]
        let review = try #require(inventory(entries))
        #expect(review.candidates.map(\.id) == [a.id, b.id])
        #expect(review.candidates.map(\.desktop.spaceID) == [here, there])
        #expect(inventory(entries, unverified: [b.id])?.candidates.map(\.id) == [a.id])
        #expect(inventory(entries + [(b, here)]) == nil)
    }

    @Test func aDesktopAwaitingRepairCannotReceiveLaunchesOrSupplyWindows() throws {
        let suspended = LayoutSession(displayID: display, nativeSpaceID: there, mode: .manual,
                                      automaticWritesSuspended: true)
        let empty = try #require(inventory([], sessions: [suspended]))
        #expect(empty.obstacles[there] != nil)
        #expect(empty.obstacles[here] == nil)
        let sibling = window("suspended")
        let ready = window("ordinary")
        let read = try #require(inventory([(sibling, there), (ready, here)], sessions: [suspended]))
        #expect(read.candidates.map(\.id) == [ready.id])
        #expect(read.obstacles[there]?.message(on: "Code").contains("Repair Layout") == true)
    }

    @Test func protectedWindowsNeverBecomeCandidates() throws {
        var windows = (0..<10).map { window("w\($0)") }
        windows[0].isHidden = true
        windows[1].isMinimized = true
        windows[2].isFullScreen = true
        windows[3].isFloating = true
        windows[4].constraints.isMovable = false
        windows[5].bundleIdentifier = nil
        var session = LayoutSession(displayID: display, nativeSpaceID: there, mode: .tabbed)
        var tabs = TabbedLayoutState()
        tabs.reconcile(windowIDs: [windows[6].id, windows[7].id], removed: [], focused: windows[6].id)
        tabs.addFloating(windows[8].id)
        session.tabbedState = tabs
        session.windowIDs = [windows[9].id]
        let review = try #require(inventory(windows.map { ($0, there) }, sessions: [session]))
        #expect(review.candidates.isEmpty)
    }

    @Test func onlyAnExactVisitCanResolveAProspect() throws {
        let w = window("reserved")
        let entries = [(w, there)]
        let review = try #require(inventory(entries, revision: 1, visits: [w.id]))
        let targets = [target(there)]
        let plan = try #require(Plan(targets: targets, windows: review.candidates))
        func agrees(_ fresh: Inventory) -> Bool {
            review.agrees(with: fresh, targets: targets, assignments: plan.assignments, current: there)
        }
        #expect(plan.isComplete && review.provisional == [w.id])
        let visited = try #require(inventory(entries, current: there))
        #expect(agrees(visited) && visited.provisional.isEmpty)
        let substitute = try #require(inventory([(window("replacement"), there)], current: there))
        #expect(!agrees(substitute))
        let moved = try #require(inventory([(w, here)], current: there))
        #expect(!agrees(moved))
        #expect(inventory(entries, revision: 0, visits: [w.id])?.candidates.isEmpty == true)
    }

    @Test func lossOfEvidenceInvalidatesAReviewedWindow() throws {
        let w = window("reviewed")
        let entries = [(w, there)]
        let review = try #require(inventory(entries, revision: 1))
        let targets = [target(there)]
        let plan = try #require(Plan(targets: targets, windows: review.candidates))
        let tabs = LayoutSession(displayID: display, nativeSpaceID: there, mode: .tabbed, windowIDs: [w.id])
        func agrees(_ fresh: Inventory) -> Bool {
            review.agrees(with: fresh, targets: targets, assignments: plan.assignments, current: here)
        }
        #expect(agrees(try #require(inventory(entries))))
        for next in [inventory(entries, revision: 1), inventory(entries, visits: [w.id]),
                     inventory(entries, unverified: [w.id]), inventory(entries, sessions: [tabs])] {
            let fresh = try #require(next)
            #expect(!agrees(fresh))
        }
    }

    @Test func aSiblingOrAnExtraCannotReplaceTheReview() throws {
        let a = window("local"), b = window("sibling"), extra = window("extra", pid: 40, app: "test.browser")
        let targets = [target(here)]
        let entries = [(a, here), (b, there)]
        let review = try #require(inventory(entries, revision: 1))
        let plan = try #require(Plan(targets: targets, windows: review.candidates))
        func agrees(_ fresh: Inventory) -> Bool {
            review.agrees(with: fresh, targets: targets, assignments: plan.assignments, current: here)
        }
        #expect(agrees(try #require(inventory(entries + [(extra, spare)]))))
        let changes = [
            [(window("local", pid: 70), here), (b, there)],
            [(window("local", app: "test.other"), here), (b, there)],
            [(a, here), (b, spare)], [(a, here)], [(b, here), (a, there)],
            entries + [(extra, here)], entries + [(window("new sibling"), there)]
        ]
        for change in changes {
            let fresh = try #require(inventory(change))
            #expect(!agrees(fresh))
        }
        let unseen = try #require(inventory(entries) { $0.windowMembership[extra.id] = [here] })
        #expect(!agrees(unseen))
        let sticky = try #require(inventory(entries) { $0.windowMembership[b.id] = [here, there] })
        #expect(!agrees(sticky))
        #expect(inventory(entries) { $0.windowMembership[a.id] = nil } == nil)
    }

    @Test func onlyExpectedNavigationCanChangeTheDesktopList() throws {
        let entries = [(window("local"), here)]
        let review = try #require(inventory(entries, revision: 1))
        let targets = [target(here)]
        let plan = try #require(Plan(targets: targets, windows: review.candidates))
        let next = NativeSpaceID(rawValue: 6)
        let changes: [(inout NativeDesktopObservation) -> Void] = [
            { $0.currentSpaceByDisplay[display] = spare },
            { $0.desktopOrder[display]?.swapAt(0, 1) },
            { $0.desktopOrder[other] = nil },
            { $0.fullscreenSpaceIDs.insert(spare) },
            { $0.knownSpacesByDisplay[other]?.insert(next) },
            { $0.currentSpaceByDisplay[other] = next }
        ]
        for change in changes {
            let fresh = try #require(inventory(entries, change: change))
            #expect(!review.agrees(with: fresh, targets: targets, assignments: plan.assignments, current: here))
        }
        #expect(inventory(entries) { $0.knownSpacesByDisplay[other]?.insert(here) } == nil)
    }
}
