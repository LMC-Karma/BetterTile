// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing

@Suite struct WorkspaceContinuityTests {
    private let bounds = BTRect(x: 0, y: 0, width: 1200, height: 800)
    private let safari = "com.apple.Safari"
    private let editor = "com.apple.dt.Xcode"
    private let notes = "com.apple.Notes"

    private func window(_ id: String, _ app: String, rank: Int = .max) -> SavedLayoutEligibleWindow {
        .init(id: .init(rawValue: id), bundleID: app, frame: bounds, frontRank: rank)
    }

    @Test func emptyObservationCannotReplaceAnArrangement() {
        #expect(throws: SavedLayoutValidationError.self) {
            try WorkspaceContinuityRecovery(capturing: .init(session: .manual, bundleIDs: [:],
                                                             frames: [:], workArea: bounds))
        }
    }

    private func tabbed() throws -> WorkspaceContinuityRecovery {
        let a = WindowID(rawValue: "old-a")
        let b = WindowID(rawValue: "old-b")
        let c = WindowID(rawValue: "old-c")
        var state = TabbedLayoutState(preset: .columns)
        state.reconcile(windowIDs: [a, b, c], removed: [], focused: a)
        state.move(c, to: state.panes[1].id)
        state.select(a)
        return try .init(capturing: .init(session: .tabbed(state), bundleIDs: [a: safari, b: editor, c: safari],
                                          frames: [:], workArea: bounds))
    }

    @Test func twoSafariRolesNeedAChoiceEvenWithOneArrival() throws {
        var recovery = try tabbed()
        let left = window("left", safari, rank: 2)
        let right = window("right", safari, rank: 1)
        let code = window("code", editor, rank: 0)
        let one = try recovery.recover(in: bounds, windows: [right, code])
        #expect(one.plan?.assignments == ["slot-2": code.id])
        #expect(one.pendingSlots == ["slot-1", "slot-3"])
        #expect(one.choicesNeeded == ["slot-1": [right.id], "slot-3": [right.id]])

        let both = try recovery.recover(in: bounds, windows: [right, code, left])
        #expect(both.choicesNeeded == ["slot-1": [left.id, right.id], "slot-3": [left.id, right.id]])
        #expect(try recovery.recover(in: bounds, windows: [left, right, code]) == both)

        let chosen = try recovery.recover(in: bounds, windows: [right, code, left], choices: ["slot-3": right.id])
        #expect(chosen.pendingSlots.isEmpty)
        #expect(chosen.choicesNeeded.isEmpty)
        guard case let .tabbed(target) = chosen.plan?.targetSession else {
            Issue.record("Expected a Tabbed target")
            return
        }
        #expect(target.panes.map(\.tabs) == [[left.id, code.id], [right.id]])
        #expect(target.panes.map(\.selected) == [left.id, right.id])
        #expect(try recovery.recover(in: bounds, windows: [left, code, right]) == chosen)
    }

    @Test func slowArrivalKeepsTheChosenTabAndSkipsUnrelatedWindows() throws {
        var recovery = try tabbed()
        let first = window("first", safari)
        let second = window("second", safari)
        let unrelated = window("new", notes)
        let early = try recovery.recover(in: bounds, windows: [first, unrelated], choices: ["slot-1": first.id])
        #expect(early.plan?.assignments == ["slot-1": first.id])
        #expect(early.plan?.extras.isEmpty == true)
        #expect(early.pendingSlots == ["slot-2", "slot-3"])
        let missing = try recovery.recover(in: bounds, windows: [unrelated])
        #expect(missing.plan == nil)
        #expect(missing.pendingSlots == ["slot-1", "slot-2", "slot-3"])
        let late = try recovery.recover(in: bounds, windows: [second, unrelated, first])
        #expect(late.plan?.assignments == ["slot-1": first.id, "slot-3": second.id])
        #expect(late.pendingSlots == ["slot-2"])
        let apply = try SavedLayoutPlanner.plan(recovery.capture, in: bounds, windows: [unrelated])
        #expect(apply.assignments.values.contains(unrelated.id))
    }

    @Test func closedRoleCannotReturnOrReceiveAChoice() throws {
        var recovery = try tabbed()
        let code = window("code", editor)
        let browser = window("browser", safari)
        _ = try recovery.recover(in: bounds, windows: [code])
        recovery.confirmClosure(of: "slot-2")
        recovery.confirmClosure(of: "slot-3")
        let result = try recovery.recover(in: bounds, windows: [browser, code])
        #expect(result.plan?.assignments == ["slot-1": browser.id])
        #expect(result.pendingSlots.isEmpty)
        #expect(throws: SavedLayoutValidationError.self) {
            try recovery.recover(in: bounds, windows: [code], choices: ["slot-2": code.id])
        }
    }

    @Test func closedTabDoesNotFillAnotherRoleInAStaleObservation() throws {
        var recovery = try tabbed()
        let closed = window("closed", safari)
        _ = try recovery.recover(in: bounds, windows: [closed], choices: ["slot-1": closed.id])
        recovery.confirmClosure(of: "slot-1")
        let stale = try recovery.recover(in: bounds, windows: [closed])
        #expect(stale.plan == nil)
        #expect(stale.pendingSlots == ["slot-2", "slot-3"])
        let other = window("other", safari)
        let late = try recovery.recover(in: bounds, windows: [closed, other])
        #expect(late.plan?.assignments == ["slot-3": other.id])
    }

    @Test func oneRoleWithTwoWindowsDoesNotPreferTheFrontWindow() throws {
        let old = WindowID(rawValue: "old")
        var recovery = try WorkspaceContinuityRecovery(capturing: .init(session: .bento(.init(root: .leaf(old))),
            bundleIDs: [old: safari], frames: [:], workArea: bounds))
        let a = window("a", safari.uppercased())
        let b = window("b", safari, rank: 0)
        let ambiguous = try recovery.recover(in: bounds, windows: [b, a])
        #expect(ambiguous.choicesNeeded == ["slot-1": [a.id, b.id]])
        #expect(ambiguous.plan == nil)
        let chosen = try recovery.recover(in: bounds, windows: [b, a], choices: ["slot-1": a.id])
        #expect(chosen.plan?.assignments == ["slot-1": a.id])
    }

    @Test func invalidChoicesDoNotPartiallyBindWindows() throws {
        var recovery = try tabbed()
        let browser = window("a", safari)
        var foreign = window("b", safari)
        foreign.matchingFrame = NormalizedRect(frame: bounds, in: bounds)
        var fixed = window("fixed", editor)
        fixed.constraints.isMovable = false
        let windows = [browser, foreign, fixed]
        for choices in [["slot-1": browser.id, "slot-3": browser.id], ["slot-1": foreign.id],
                        ["slot-2": browser.id], ["unknown": browser.id], ["slot-2": fixed.id]] {
            #expect(throws: SavedLayoutValidationError.self) {
                try recovery.recover(in: bounds, windows: windows, choices: choices)
            }
        }
        #expect(throws: SavedLayoutValidationError.self) {
            try recovery.recover(in: bounds, windows: [browser, browser])
        }
        let result = try recovery.recover(in: bounds, windows: windows)
        #expect(result.plan == nil)
        #expect(result.choicesNeeded == ["slot-1": [browser.id], "slot-3": [browser.id]])
    }
}

extension WorkspaceContinuityTests {
    @Test func twoLiveWindowsKeepTheirOwnPositionsButReloadDropsTheirIdentities() throws {
        let a = window("41:1:1", safari)
        let b = window("41:1:2", safari)
        let input = SavedLayoutCaptureInput(session: .manual, bundleIDs: [a.id: safari, b.id: safari],
            frames: [a.id: .init(x: 0, y: 0, width: 600, height: 800),
                     b.id: .init(x: 600, y: 0, width: 600, height: 800)], workArea: bounds)
        var live = try WorkspaceContinuityRecovery(capturing: input)
        let known = try live.recover(in: bounds, windows: [b, a])
        #expect(known.plan?.assignments == ["slot-1": a.id, "slot-2": b.id])
        var restarted = try WorkspaceContinuityRecovery(restoring: live.capture)
        let unknown = try restarted.recover(in: bounds, windows: [b, a])
        #expect(unknown.choicesNeeded.count == 2)
        #expect(unknown.plan == nil)
    }
}
