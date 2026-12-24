// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication) @MainActor
struct WindowSwitcherTests {
    private let current = WindowSwitcherRow(id: WindowID(rawValue: "c"), appName: "Mail",
                                            title: "Inbox", workspaceLabel: "Desktop 1")
    private let previous = WindowSwitcherRow(id: WindowID(rawValue: "b"), appName: "Notes",
                                             title: "Résumé", workspaceLabel: "Desktop 2")
    private let oldest = WindowSwitcherRow(id: WindowID(rawValue: "a"), appName: "Notes",
                                           title: "Draft", workspaceLabel: "Desktop 1")
    private var rows: [WindowSwitcherRow] { [current, previous, oldest] }

    @Test func windowActionsRequireAnOfferedRowAndCancelReleaseWithoutSelectingANeighbor() {
        var finishes: [WindowID?] = []
        var target = oldest
        target.canCloseOrMinimize = true
        let session = WindowSwitcherSession(rows: [current, previous, target], focusedID: current.id) { finishes.append($0) }
        #expect(!session.dismissForWindowAction(target.id))
        session.beginBrowsing()
        #expect(!session.dismissForWindowAction(previous.id))
        session.search("Inbox")
        #expect(!session.dismissForWindowAction(target.id))
        session.search("")
        session.updateRows([current, previous])
        #expect(!session.dismissForWindowAction(target.id))
        session.updateRows([current, previous, target])
        #expect(session.selectedID != target.id)
        #expect(session.dismissForWindowAction(target.id))
        session.commit()
        #expect(!session.dismissForWindowAction(target.id))
        #expect(finishes == [nil])
    }

    @Test func parkedPointerDoesNotOverrideKeyboardSelectionWhenTheGridMovesUnderIt() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { finishes.append($0) }
        let parked = CGPoint(x: 100, y: 100)
        session.beginBrowsing(pointer: parked)
        session.point(to: oldest.id, at: parked)
        session.point(to: oldest.id, at: CGPoint(x: 101, y: 100))
        #expect(session.selectedID == previous.id)
        session.move(.forward)
        session.point(to: previous.id, at: parked)
        #expect(session.selectedID == oldest.id)
        let moved = CGPoint(x: 120, y: 100)
        session.point(to: previous.id, at: moved)
        #expect(session.selectedID == previous.id)
        session.move(.forward)
        session.point(to: previous.id, at: moved)
        session.commit()
        #expect(finishes == [oldest.id])
    }

    @Test func pointerSelectsOnlyAnOfferedWindowAndReleaseCommitsItOnce() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { finishes.append($0) }
        session.point(to: oldest.id, at: .zero)
        #expect(session.selectedID == previous.id)
        session.beginBrowsing(pointer: .zero)
        session.point(to: oldest.id, at: CGPoint(x: 10, y: 10))
        #expect(session.selectedID == oldest.id)
        session.search("Notes")
        session.point(to: current.id, at: CGPoint(x: 20, y: 20))
        #expect(session.selectedID == previous.id)
        session.point(to: oldest.id, at: CGPoint(x: 50, y: 50))
        session.commit()
        session.point(to: previous.id, at: .zero)
        session.commit()
        #expect(finishes == [oldest.id])
    }

    @Test func tapChoosesPreviousOnceWithoutBrowsing() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { finishes.append($0) }
        #expect(!session.isBrowsing)
        session.commit()
        session.beginBrowsing()
        session.move(.forward)
        session.commit()
        session.cancel()
        #expect(session.isFinished)
        #expect(!session.isBrowsing)
        #expect(finishes == [previous.id])
    }

    @Test func holdPreservesHighlightAndCyclesInBothDirections() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { finishes.append($0) }
        session.beginBrowsing()
        #expect(session.isBrowsing)
        #expect(session.selectedID == previous.id)
        session.move(.forward)
        #expect(session.selectedID == oldest.id)
        session.move(.forward)
        #expect(session.selectedID == current.id)
        session.move(.reverse)
        #expect(finishes.isEmpty)
        session.commit()
        #expect(finishes == [oldest.id])
    }

    @Test func reverseStartsAtOldestAndEscapeConsumesRelease() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id, direction: .reverse) {
            finishes.append($0)
        }
        #expect(session.selectedID == oldest.id)
        session.move(.reverse)
        #expect(session.selectedID == previous.id)
        session.cancel()
        session.commit()
        #expect(finishes == [nil])
    }

    @Test func searchPreservesCallerOrderAcrossAppsTitlesAndWorkspaces() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows + [previous], focusedID: nil) { finishes.append($0) }
        #expect(session.selectedID == current.id)
        session.search(" notes ")
        #expect(session.isBrowsing)
        #expect(session.results == [previous, oldest])
        #expect(session.selectedID == previous.id)
        session.move(.reverse)
        #expect(session.selectedID == oldest.id)
        session.search("resume")
        #expect(session.results == [previous])
        session.search("desktop 1")
        #expect(session.results == [current, oldest])
        session.search("")
        #expect(session.results == rows)
        session.search("missing")
        session.move(.forward)
        #expect(session.selectedID == nil)
        session.commit()
        #expect(finishes == [nil])
    }

    @Test func refreshKeepsIdentityAndNeverFallsThroughToANeighbor() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { finishes.append($0) }
        session.updateRows([previous, oldest, current])
        #expect(session.selectedID == previous.id)
        session.updateRows([oldest, current])
        #expect(session.selectedID == nil)
        session.updateRows(rows)
        #expect(session.selectedID == nil)
        session.commit()
        #expect(finishes == [nil])
    }

    @Test func renamedSelectionRequiresExplicitNavigation() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { finishes.append($0) }
        session.search("desktop 2")
        let renamed = WindowSwitcherRow(id: previous.id, appName: "Notes", title: "Résumé", workspaceLabel: "Work")
        let replacement = WindowSwitcherRow(id: oldest.id, appName: "Notes", title: " ", workspaceLabel: "Desktop 2")
        session.updateRows([renamed, replacement])
        #expect(session.results == [replacement])
        #expect(replacement.displayTitle == "Untitled window")
        #expect(session.selectedID == nil)
        session.move(.forward)
        session.commit()
        #expect(finishes == [oldest.id])
    }

    @Test func reverseFollowsTheRefreshedOrderAndRestartsAtTheLastMatch() {
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { _ in }
        session.search("Notes")
        session.updateRows([oldest, current, previous, previous])
        #expect(session.selectedID == previous.id)
        session.move(.reverse)
        #expect(session.selectedID == oldest.id)
        session.updateRows([current, previous])
        #expect(session.selectedID == nil)
        session.updateRows(rows)
        session.move(.reverse)
        #expect(session.selectedID == oldest.id)
    }

    @Test func staleButtonCannotChooseAnotherRow() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { finishes.append($0) }
        session.updateRows([current, previous])
        session.choose(oldest.id)
        session.commit()
        #expect(finishes == [nil])
    }

    @Test func clickChoosesItsOwnWindowAndConsumesRelease() {
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { finishes.append($0) }
        session.choose(oldest.id)
        session.commit()
        #expect(finishes == [oldest.id])
    }

    @Test func emptyAndFocusedOnlyTapsDoNothing() {
        var finishes: [WindowID?] = []
        for candidates in [[], [current]] {
            let session = WindowSwitcherSession(rows: candidates, focusedID: current.id) { finishes.append($0) }
            #expect(session.selectedID == nil)
            session.commit()
        }
        #expect(finishes == [nil, nil])
    }
}

extension WindowSwitcherTests {
    @Test func rowHighlightsFollowSelectionAcrossReorderingFilteringAndRemoval() {
        let session = WindowSwitcherSession(rows: rows, focusedID: current.id) { _ in }
        let a = session.highlight(for: current.id)
        let b = session.highlight(for: previous.id)
        let c = session.highlight(for: oldest.id)
        #expect(!a.selected && b.selected && !c.selected)
        session.move(.forward)
        #expect(!a.selected && !b.selected && c.selected)
        session.updateRows([oldest, current, previous])
        #expect(session.highlight(for: oldest.id) === c)
        #expect(c.selected)
        session.search("Résumé")
        #expect(!a.selected && b.selected && !c.selected)
        session.updateRows([current, oldest])
        #expect(!a.selected && !b.selected && !c.selected)
        session.updateRows(rows)
        #expect(session.highlight(for: previous.id) !== b)
        #expect(session.selectedID == nil)
    }
}
