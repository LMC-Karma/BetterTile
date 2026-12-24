// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing

struct DockCompanionInteractionTests {
    private let start = ManualClock().now

    @Test func idleSleepWaitsForStillnessAndRespectsTheTopologyDeadline() {
        var schedule = DockProbeSchedule()
        func move(_ ms: Int, nearDock: Bool) {
            _ = schedule.read(at: start + .milliseconds(ms), moved: true, nearDock: nearDock,
                              overControl: false, trackingHover: false, deadlineReached: false)
        }
        #expect(schedule.idleDelay(at: start) == nil)
        move(0, nearDock: false)
        // The short pointer-only display link stops away from the Dock.
        // Arm the listener then so the next move to the edge wakes at once.
        #expect(schedule.idleDelay(at: start + .milliseconds(124)) == nil)
        #expect(schedule.idleDelay(at: start + .milliseconds(125)) == .seconds(1))
        #expect(schedule.idleDelay(at: start + .milliseconds(650)) == .seconds(1))
        move(700, nearDock: true)
        #expect(schedule.idleDelay(at: start + .milliseconds(1500)) == .seconds(1))
        move(1550, nearDock: false)
        #expect(schedule.idleDelay(at: start + .milliseconds(1700)) == nil)
        #expect(schedule.idleDelay(at: start + .milliseconds(2800)) == .milliseconds(200))
        schedule.geometryChanged(at: start + .milliseconds(2850))
        #expect(schedule.idleDelay(at: start + .milliseconds(2900)) == nil)
        #expect(schedule.idleDelay(at: start + .milliseconds(3500)) == nil)
    }

    @Test func magnificationDoesNotRescanDesktopsOrPostponeTheNextCheck() {
        var schedule = DockProbeSchedule()
        func read(_ ms: Int, moved: Bool = true, near: Bool = false,
                  control: Bool = false, tracking: Bool = false, due: Bool = false) -> DockProbeSchedule.Read {
            schedule.read(at: start + .milliseconds(ms), moved: moved, nearDock: near,
                          overControl: control, trackingHover: tracking, deadlineReached: due)
        }
        #expect(read(0) == .topology)
        for ms in stride(from: 10, through: 380, by: 10) {
            #expect(read(ms) == .none)
        }
        #expect(!schedule.isDue(at: start + .milliseconds(390)))
        #expect(read(400, control: true) == .dock)
        #expect(read(630, moved: false, due: true) == .dock)
        #expect(read(650, tracking: true) == .dock)
        for ms in stride(from: 700, through: 2950, by: 50) {
            #expect(read(ms, near: true) == .dock)
        }
        #expect(read(3000, near: true) == .topology)
        #expect(read(3050, near: false) == .dock)
        #expect(schedule.isDue(at: start + .milliseconds(3400)))
        #expect(read(3600, moved: false) == .dock)
        #expect(read(3700, moved: false) == .none)
        #expect(!schedule.isDue(at: start + .milliseconds(4000)))
        schedule.geometryChanged(at: start + .milliseconds(4100))
        #expect(read(4200, moved: false) == .dock)
        schedule.invalidateTopology()
        #expect(read(4210, moved: false) == .topology)
    }

    @Test func firstRevealProjectsOnlyUnambiguousOffscreenLists() throws {
        let screen = BTRect(x: 0, y: 0, width: 1210, height: 834)
        let shown = BTRect(x: 164, y: 752, width: 882, height: 72)
        #expect(DockSlide(dock: shown, tracking: nil, screens: [screen]) == nil)
        for y in [834.0, 833, 825, 817, 808, 799, 779, 763] {
            var frame = shown
            frame.origin.y = y
            let slide = try #require(DockSlide(dock: frame, tracking: nil, screens: [screen]))
            #expect(slide.shown == shown && slide.edge == .bottom)
            #expect(DockSlide(dock: frame, tracking: nil, screens: [screen, screen]) == nil)
        }
        for invalid in [shown.offsetBy(dx: 0, dy: 100), shown.offsetBy(dx: -300, dy: 30),
                        BTRect(x: 0, y: .nan, width: 882, height: 72), BTRect(x: 0, y: 819, width: 8, height: 8)] {
            #expect(DockSlide(dock: invalid, tracking: shown, screens: [screen]) == nil)
        }
    }

    @Test func onlyContinuousHoverOnOneItemOpensPreview() {
        var state = DockCompanionInteraction<String>.closed
        state.hover("A", at: start)
        state.hover(nil, at: start + .milliseconds(100))
        #expect(state == .closed)
        state.hover("A", at: start + .milliseconds(150))
        state.hover("B", at: start + .milliseconds(200))
        state.hover("B", at: start + .milliseconds(250))
        state.advance(to: start + .milliseconds(429))
        #expect(state == .dwelling("B", until: start + .milliseconds(430)))
        state.advance(to: start + .milliseconds(430))
        #expect(state == .preview("B"))
    }

    @Test func crossingTheGapKeepsPreviewButLeavingClosesIt() {
        var state = DockCompanionInteraction.preview("A")
        state.hover(nil, at: start)
        state.hover("A", at: start + .milliseconds(150))
        state.advance(to: start + .milliseconds(200))
        #expect(state == .preview("A"))
        state.hover(nil, at: start + .milliseconds(300))
        state.hover(nil, at: start + .milliseconds(400))
        #expect(state.deadline == start + .milliseconds(500))
        state.advance(to: start + .milliseconds(500))
        #expect(state == .closed)
    }

    @Test func companionClickOverridesHoverAndStaleDeadlines() {
        var state = DockCompanionInteraction<String>.closed
        state.hover("A", at: start)
        state.clickCompanion()
        state.hover(nil, at: start + .milliseconds(100))
        state.hover("B", at: start + .milliseconds(150))
        state.advance(to: start + .seconds(1))
        #expect(state == .drawer)
        #expect(state.deadline == nil)
        state.clickCompanion()
        #expect(state == .closed)
    }
}
