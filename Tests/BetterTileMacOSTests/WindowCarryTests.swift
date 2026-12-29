// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@MainActor struct WindowCarryTests {
    /// Desktops 1 to 4. A held window follows each switch.
    @MainActor private final class Desk {
        let grip = BTPoint(x: 40, y: 12)
        /// Points of an app's own title bar that do not move the window. They come first.
        var deadGrips = [BTPoint]()
        var sent = [CGEventType](), points = [BTPoint](), steps = [UInt64]()
        var here: UInt64 = 1, window: UInt64 = 1
        var inFrontAfter = 0, looks = 0
        /// How often the app names only a part of its title bar.
        var shortAnswers = 0
        var input = false
        var allowsBlocking = true, blocks = 0, heldWhenUnblocked = false
        /// Presses that macOS takes as a click only.
        var clicks = 0
        var presses: Int { sent.filter { $0 == .leftMouseDown }.count }
        /// How far macOS keeps the window at the edge on the right and at the edge below it.
        var edges = (right: 0.0, below: 0.0)
        /// Looks at the mouse button until macOS knows that it is up again.
        var releaseTakes = 0
        /// Looks after each switch at which macOS does not name the desktop.
        var unnamedLooks = 0
        private var unnamed = 0
        /// Where the window lies. A drag begins a little late, and what an edge took away stays lost on the way back.
        private(set) var place = BTPoint(x: 0, y: 0)
        var isPlaceKnown = true
        private var zero: BTPoint?
        private func drag(to point: BTPoint) {
            guard held, presses > clicks else { return }
            guard var zero else { zero = point; return }
            func moved(_ way: Double, from now: Double, _ edge: Double, _ zero: inout Double) -> Double {
                guard now == 0, way > 0, edge > 0 else { return way }
                guard way >= edge else { return 0 }
                zero += edge - 4
                return way - edge + 4
            }
            // At an edge macOS ignores a slanted drag.
            guard edges == (0, 0) || point.x == zero.x || point.y == zero.y else { return }
            place = .init(x: moved(point.x - zero.x, from: place.x, edges.right, &zero.x),
                          y: moved(point.y - zero.y, from: place.y, edges.below, &zero.y))
            self.zero = zero
        }
        var held: Bool { sent.filter { $0 == .leftMouseDown }.count > sent.filter { $0 == .leftMouseUp }.count }
        /// What one shortcut does.
        var travel: (Desk, UInt64) -> Void = { desk, next in
            desk.here = next
            if desk.held, desk.presses > desk.clicks { desk.window = next }
        }

        var carry: WindowCarry {
            WindowCarry(handles: { [self] in
                shortAnswers -= 1
                return shortAnswers >= 0 ? deadGrips : deadGrips + [grip]
            }, isInFront: { [self] point in
                looks += 1
                return (point == grip || deadGrips.contains(point)) && looks > inFrontAfter
            }, place: { [self] in isPlaceKnown ? place : nil }, pointer: { .init(x: 900, y: 700) }, send: { [self] type, point in
                sent.append(type); points.append(point)
                if type == .leftMouseDown { zero = nil }
                if type == .leftMouseDragged { drag(to: point) }
            }, step: { [self] space in
                let next = space.rawValue + 1
                guard next <= 4 else { return nil }
                steps.append(next); travel(self, next)
                unnamed = unnamedLooks
                return .init(rawValue: next)
            }, current: { [self] in
                unnamed -= 1
                return unnamed >= 0 ? nil : .init(rawValue: here)
            }, isUndisturbed: { [self] in
                if !held, presses > 0, releaseTakes > 0 { releaseTakes -= 1; return false }
                return !input
            }, block: { [self] in
                blocks += 1
                return allowsBlocking
            }, unblock: { [self] in
                blocks -= 1
                heldWhenUnblocked = held
            }, pause: { _ in })
        }

        func run(to target: UInt64) async -> WindowCarry.Outcome { await carry.run(from: .init(rawValue: 1), to: .init(rawValue: target)) }
    }

    @Test(arguments: [UInt64(2), 4]) func aWindowGoesAllTheWayInOneHold(_ target: UInt64) async {
        let desk = Desk()
        #expect(await desk.run(to: target) == .arrived)
        #expect(desk.window == target)
        #expect(desk.steps == Array(2...target))
        #expect(desk.sent.filter { $0 == .leftMouseDown || $0 == .leftMouseUp } == [.leftMouseDown, .leftMouseUp])
        // The pointer goes back to where the user left it.
        #expect(desk.sent.last == .mouseMoved && desk.points.last == .init(x: 900, y: 700))
    }

    /// The visible backdrop normally catches the first click. Only a carry
    /// with the mouse shield active can reach a title bar behind it.
    @Test(.macOSTestApplication, arguments: [true, false])
    func restoreCanHoldATitleBarBehindItsOwnProgress(_ targetInFront: Bool) async {
        let desk = Desk()
        let panel = ResultPillTestPanel()
        let progress = ResultPillController(panel: panel, reduceMotion: { true }, displayOptions: { (false, false) })
        defer { progress.hide() }
        let area = BTRect(x: 0, y: 0, width: 1024, height: 700)
        progress.show(.progress("Restoring…", detail: "", setup: .init(operation: .restore)), in: area)
        var carry = desk.carry
        carry.setupProgress = progress
        let original = carry.isInFront
        carry.isInFront = { point in
            if panel.ignoresMouseEvents { #expect(desk.blocks == 1) }
            return targetInFront && panel.ignoresMouseEvents && original(point)
        }
        let release = carry.unblock
        carry.unblock = {
            #expect(!panel.ignoresMouseEvents)
            await release()
        }
        let result = await carry.run(from: .init(rawValue: 1), to: .init(rawValue: 2))
        #expect(result == (targetInFront ? .arrived : .refused))
        #expect(desk.presses == (targetInFront ? 1 : 0))
        #expect(panel.orders == 1 && !panel.ignoresMouseEvents && desk.blocks == 0)
    }

    @Test func aWindowThatIsStillComingForwardGetsAMoment() async {
        let desk = Desk()
        desk.inFrontAfter = 5
        #expect(await desk.run(to: 2) == .arrived)
    }

    /// Without this, only the desktop would change, and the window would stay.
    @Test func aPressThatDoesNotHoldTheWindowIsRepeatedBeforeAnySwitch() async {
        let desk = Desk()
        desk.clicks = 1
        #expect(await desk.run(to: 3) == .arrived)
        #expect(desk.window == 3 && desk.steps == [2, 3] && desk.presses == 2)
    }

    /// Browsers draw their own title bar. The first point can belong to the app instead.
    @Test func aPressThatDoesNotHoldTheWindowTriesTheNextPoint() async {
        let desk = Desk()
        desk.deadGrips = [.init(x: 60, y: 20)]
        desk.clicks = 1
        #expect(await desk.run(to: 3) == .arrived)
        let presses = zip(desk.sent, desk.points).filter { $0.0 == .leftMouseDown }.map(\.1)
        #expect(presses == [.init(x: 60, y: 20), desk.grip] && desk.window == 3)
    }

    /// A busy app can name only one button of its title bar at first.
    @Test func everyPressLooksForThePointsAgain() async {
        let desk = Desk()
        desk.deadGrips = [.init(x: 60, y: 20)]
        desk.shortAnswers = 1
        desk.clicks = 1
        #expect(await desk.run(to: 3) == .arrived)
        #expect(desk.window == 3 && desk.presses == 2)
        #expect(zip(desk.sent, desk.points).filter { $0.0 == .leftMouseDown }.last?.1 == desk.grip)
    }

    @Test func aWindowThatDoesNotFollowThePointerStays() async {
        let desk = Desk()
        desk.clicks = .max
        #expect(await desk.run(to: 3) == .refused)
        #expect(desk.steps.isEmpty && !desk.held && desk.presses == 3)
        #expect(desk.points.last == .init(x: 900, y: 700))
    }

    @Test func aSwitchThatMacOSNamesLateStillArrives() async {
        let desk = Desk()
        desk.unnamedLooks = 5
        #expect(await desk.run(to: 3) == .arrived)
        #expect(desk.window == 3 && desk.steps == [2, 3] && !desk.held)
    }

    /// Without a place nobody can tell that the window follows, so no desktop changes.
    @Test func aWindowWithoutAKnownPlaceStays() async {
        let desk = Desk()
        desk.isPlaceKnown = false
        #expect(await desk.run(to: 2) == .refused)
        #expect(desk.steps.isEmpty && desk.presses == 0 && desk.window == 1)
    }

    /// macOS keeps a window at the edge of the display, and beside another window, for about 40 points.
    /// Most windows of a layout are at such an edge.
    @Test(arguments: [(40.0, 0.0), (0, 40), (40, 40)]) func aWindowAtAnEdgeComesToo(_ edges: (Double, Double)) async {
        let desk = Desk()
        desk.edges = (edges.0, edges.1)
        #expect(await desk.run(to: 3) == .arrived)
        #expect(desk.window == 3 && desk.presses == 1)
        #expect(desk.place == .init(x: 0, y: 0), "It lies where it was.")
    }

    /// macOS can report the button of the carry for a moment after the release. That is no click of the user.
    @Test func theOwnButtonIsNoInterruption() async {
        let desk = Desk()
        desk.clicks = .max
        desk.releaseTakes = 3
        #expect(await desk.run(to: 3) == .refused)
    }

    /// A second press while the button is down would leave the window stuck.
    @Test func nothingIsHeldWithoutTheShield() async {
        let desk = Desk()
        desk.allowsBlocking = false
        #expect(await desk.run(to: 2) == .refused)
        #expect(desk.sent.isEmpty && desk.steps.isEmpty)
    }

    @Test func theShieldHoldsBackWholePressesOfTheUserOnly() {
        let shield = WindowCarryShield()
        // A press that began before the carry ends normally.
        #expect(shield.passes(.leftMouseUp, isOwn: false) && !shield.hasHeldBack)
        // The carry's own release has to go through before the shield may stop.
        #expect(shield.passes(.leftMouseDown, isOwn: true) && !shield.isReleased)
        #expect(shield.passes(.leftMouseUp, isOwn: true) && shield.isReleased && !shield.hasHeldBack)
        #expect(!shield.passes(.leftMouseDown, isOwn: false))
        #expect(shield.hasHeldBack && !shield.isReleased)
        #expect(!shield.passes(.rightMouseDown, isOwn: false) && !shield.passes(.rightMouseUp, isOwn: false) && !shield.isReleased)
        #expect(!shield.passes(.leftMouseUp, isOwn: false))
        #expect(shield.isReleased && shield.hasHeldBack)
        #expect(shield.passes(.leftMouseUp, isOwn: false))
    }

    /// Escape cancels the task. The release still needs its time to reach macOS.
    @Test func aCancelledCarryStillWaitsForItsRelease() async {
        let waited = Task { () -> Duration in
            withUnsafeCurrentTask { $0?.cancel() }
            return await ContinuousClock().measure { await WindowCarry.rest(.milliseconds(60)) } // real-time: the rest itself is real, so its length is measured
        }
        #expect(await waited.value >= .milliseconds(60))
    }

    /// A click on another window or a tab would be the user's click.
    @Test func nothingIsPressedWhenAnotherWindowIsInFront() async {
        let desk = Desk()
        desk.inFrontAfter = .max
        #expect(await desk.run(to: 2) == .refused)
        #expect(desk.sent.isEmpty && desk.steps.isEmpty)
    }

    /// The window moves ten points after BetterTile chose a point between two buttons. There is a button now.
    @Test func aWindowThatMovedGetsNoPressOnAButton() async {
        let point = BTPoint(x: 44, y: 12)
        var hasMoved = false, isHeld = false, presses = [BTPoint]()
        func buttons() -> [BTRect] { [8.0, 28, 48].map { BTRect(x: $0 + (hasMoved ? 10 : 0), y: 6, width: 12, height: 12) } }
        let carry = WindowCarry(
            handles: { WindowCarry.handles(window: .init(x: hasMoved ? 10 : 0, y: 0, width: 500, height: 400), buttons: buttons()) },
            isInFront: { _ in true }, place: { .init(x: hasMoved ? 10 : 0, y: isHeld ? 5 : 0) }, pointer: { point },
            send: { type, target in
                if type == .mouseMoved, target == point { hasMoved = true }
                if type == .leftMouseDown { presses.append(target); isHeld = true }
                if type == .leftMouseUp { isHeld = false }
            }, step: { _ in nil }, current: { .init(rawValue: 1) }, isUndisturbed: { true }, block: { true }, unblock: {}, pause: { _ in })
        _ = await carry.run(from: .init(rawValue: 1), to: .init(rawValue: 2))
        #expect(hasMoved && !isHeld)
        #expect(!presses.isEmpty && presses.allSatisfy { press in !buttons().contains { $0.contains(press) } }, "\(presses)")
    }

    @Test(arguments: ["input", "stays", "elsewhere"]) func everyWayOutLetsGo(_ end: String) async {
        let desk = Desk()
        desk.travel = { desk, next in
            switch end {
            case "input": desk.here = next; desk.input = true
            case "stays": break
            default: desk.here = 4
            }
        }
        #expect(await desk.run(to: 3) == (end == "input" ? .interrupted : .refused))
        #expect(!desk.held && desk.steps == [2])
        #expect(desk.blocks == 0 && !desk.heldWhenUnblocked)
        #expect(desk.points.last == .init(x: 900, y: 700))
    }

    @Test func theHandlesAvoidTheButtons() {
        let window = BTRect(x: 100, y: 50, width: 800, height: 600)
        let buttons = [BTRect(x: 107, y: 58, width: 14, height: 16), BTRect(x: 127, y: 58, width: 14, height: 16),
                       BTRect(x: 147, y: 58, width: 14, height: 16)]
        let handles = WindowCarry.handles(window: window, buttons: buttons.reversed())
        #expect(handles.first == .init(x: 144, y: 66))
        #expect(handles.count == 5 && handles.allSatisfy { point in !buttons.contains { $0.contains(point) } })
        #expect(WindowCarry.handles(window: window, buttons: []).isEmpty)
        // An app did not name its middle button. The gap has room for it, so only the strip above is left.
        #expect(WindowCarry.handles(window: window, buttons: [buttons[0], buttons[2]]) == [.init(x: 154, y: 54), .init(x: 114, y: 54)])
        // One button leaves the strip above it.
        #expect(WindowCarry.handles(window: window, buttons: [buttons[0]]) == [.init(x: 114, y: 54)])
    }

    /// Otherwise a carry would show drop previews, or snap the window.
    @Test func ownDragFeaturesIgnoreACarry() throws {
        let event = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .init(x: 5, y: 5), mouseButton: .left))
        #expect(GlobalGestureEvent(tapEvent: event, type: .leftMouseDown) != nil)
        event.setIntegerValueField(.eventSourceUserData, value: WindowCarry.mark)
        #expect(GlobalGestureEvent(tapEvent: event, type: .leftMouseDown) == nil)
        #expect(GlobalGestureEvent(try #require(NSEvent(cgEvent: event)), kind: .leftMouseDown) == nil)
    }
}
