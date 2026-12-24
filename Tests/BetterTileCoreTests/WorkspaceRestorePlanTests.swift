// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing

@Suite struct WorkspaceRestorePlanTests {
    private typealias Plan = WorkspaceRestorePlan
    private let browser = "com.apple.Safari"
    private let editor = "com.apple.dt.Xcode"

    private func desktop(_ space: UInt64, _ display: String = "main") -> SavedLayoutDesktop {
        .init(displayID: .init(rawValue: display), spaceID: .init(rawValue: space))
    }

    private func target(_ space: UInt64, _ apps: [String], display: String = "main") -> Plan.Target {
        let slots = apps.enumerated().map { SavedLayoutSlot(id: "s\($0.offset)", bundleID: $0.element) }
        let windows = slots.map { SavedLayoutRectangle(slot: $0.id, rect: .init(x: 0, y: 0, width: 1, height: 1)) }
        return .init(id: WorkspaceID(), desktop: desktop(space, display),
                     capture: .init(name: "Test", mode: .manual, slots: slots, windows: windows))
    }

    private func slot(_ target: Plan.Target, _ index: Int = 0) -> Plan.Slot {
        .init(workspace: target.id, role: "s\(index)")
    }

    private func window(_ id: String, _ app: String, _ space: UInt64, display: String = "main") -> Plan.Candidate {
        .init(id: WindowID(rawValue: id), bundleID: app, desktop: desktop(space, display))
    }

    @Test func repeatedRoleIDsStayLocalAcrossWorkspaces() throws {
        let a = target(1, [browser])
        let b = target(2, [browser])
        let left = window("z", browser.uppercased(), 1)
        let right = window("b", browser, 2)
        let windows = [right, window("a", browser, 3), left]
        let plan = try #require(Plan(targets: [a, b], windows: windows))
        #expect(plan.isComplete)
        #expect(plan.assignments == [slot(a): left.id, slot(b): right.id])
        #expect(Plan(targets: [a, b], windows: windows, choices: [slot(a): right.id]) == nil)
    }

    @Test func aWindowFillsOnlyAPositionOnItsOwnDesktop() throws {
        let a = target(1, [browser, browser])
        let b = target(2, [browser])
        let local = window("z", browser, 1)
        let x = window("x", browser, 2)
        let y = window("y", browser, 2)
        let windows = [y, local, x]
        let plan = try #require(Plan(targets: [b, a], windows: windows))
        #expect(plan == Plan(targets: [a, b], windows: windows.reversed()))
        #expect(plan.assignments.isEmpty)
        #expect(plan.choicesNeeded == [slot(a): [local.id], slot(a, 1): [local.id], slot(b): [x.id, y.id]])
        #expect(plan.missing == [slot(a, 1): browser])
        #expect(!plan.isComplete)
        for choices in [[slot(a): x.id], [slot(b): local.id], [slot(a): local.id, slot(b): local.id]] {
            #expect(Plan(targets: [a, b], windows: windows, choices: choices) == nil)
        }

        let chosen = try #require(Plan(targets: [a, b], windows: windows, choices: [slot(a, 1): local.id, slot(b): y.id]))
        #expect(chosen.assignments == [slot(a, 1): local.id, slot(b): y.id])
        #expect(chosen.missing == [slot(a): browser])
        #expect(!chosen.isComplete)
    }

    @Test func separateDisplaysKeepIndependentMatchesForTheSameApp() throws {
        let a = target(1, [browser])
        let b = target(2, [browser], display: "other")
        let x = window("x", browser, 1)
        let y = window("y", browser, 2, display: "other")
        let plan = try #require(Plan(targets: [a, b], windows: [x, y]))
        #expect(plan.assignments == [slot(a): x.id, slot(b): y.id])
        #expect(plan.isComplete)
    }

    @Test func siblingsOnOneDesktopNeedAChoice() throws {
        let a = target(1, [browser, browser])
        let x = window("x", browser, 1)
        let y = window("y", browser, 1)
        let both = try #require(Plan(targets: [a], windows: [y, x]))
        #expect(both.assignments.isEmpty && both.missing.isEmpty)
        #expect(both.choicesNeeded == [slot(a): [x.id, y.id], slot(a, 1): [x.id, y.id]])
        // One choice leaves one window for the other position.
        let chosen = try #require(Plan(targets: [a], windows: [x, y], choices: [slot(a): y.id]))
        #expect(chosen.assignments == [slot(a): y.id, slot(a, 1): x.id])
        #expect(chosen.isComplete)
    }

    @Test func missingRolesExcludeOtherDesktopsAndDisplaysAndFallbackApps() throws {
        let a = target(1, [browser, editor])
        var capture = a.capture
        capture.slots[0].prefer.append(.app(editor))
        let request = Plan.Target(id: a.id, desktop: a.desktop, capture: capture)
        let code = window("code", editor, 1)
        let windows = [code, window("other", browser, 4, display: "other"), window("remote", browser, 3)]
        let plan = try #require(Plan(targets: [request], windows: windows))
        #expect(plan.assignments == [slot(a, 1): code.id])
        #expect(plan.missing == [slot(a): browser])
        #expect(!plan.isComplete)
        for candidate in windows {
            #expect(Plan(targets: [request], windows: windows, choices: [slot(a): candidate.id]) == nil)
        }
    }

    @Test func anExtraWindowOnATargetKeepsTheReviewIncomplete() throws {
        let a = target(1, [browser])
        let b = target(2, [editor])
        let windows = [window("browser", browser, 1), window("editor", editor, 2)]
        let extra = window("extra", "com.apple.Notes", 2)
        let plan = try #require(Plan(targets: [a, b], windows: windows + [extra]))
        #expect(plan.assignments.count == 2)
        #expect(!plan.isComplete)
        #expect(Plan(targets: [a, b], windows: windows)?.isComplete == true)
    }

    @Test func invalidTargetsAndCapturesFailClosed() {
        let a = target(1, [browser])
        let b = target(2, [editor])
        let duplicate = Plan.Target(id: a.id, desktop: b.desktop, capture: b.capture)
        #expect(Plan(targets: [], windows: []) == nil)
        #expect(Plan(targets: [a, duplicate], windows: []) == nil)
        #expect(Plan(targets: [a, target(1, [editor])], windows: []) == nil)
        #expect(Plan(targets: [a, target(1, [editor], display: "other")], windows: []) == nil)
        #expect(Plan(targets: [target(1, [])], windows: []) == nil)
        var capture = a.capture
        capture.slots[0].prefer = []
        #expect(Plan(targets: [.init(id: a.id, desktop: a.desktop, capture: capture)], windows: []) == nil)
        capture = a.capture
        capture.windows.removeAll()
        #expect(Plan(targets: [.init(id: a.id, desktop: a.desktop, capture: capture)], windows: []) == nil)
    }

    @Test func invalidInventoryAndStaleOrReusedChoicesFailClosed() {
        let a = target(1, [browser, browser])
        let x = window("x", browser, 1)
        let y = window("y", browser, 1)
        for invalid in [window("x", editor, 2), window("", editor, 1), window(" ", browser, 3), window("z", "", 1)] {
            #expect(Plan(targets: [a], windows: [x, invalid]) == nil)
        }
        for choices in [[slot(a, 2): x.id], [slot(a): WindowID(rawValue: "gone")],
                        [slot(a): x.id, slot(a, 1): x.id]] {
            #expect(Plan(targets: [a], windows: [x, y], choices: choices) == nil)
        }
    }
}
