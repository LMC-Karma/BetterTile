// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import BetterTileMacOS

struct DesktopShortcutTravelTests {
    let display = DisplayID(rawValue: "test")
    let other = DisplayID(rawValue: "second")
    let a = NativeSpaceID(rawValue: 17)
    let b = NativeSpaceID(rawValue: 5)
    let c = NativeSpaceID(rawValue: 31)
    let d = NativeSpaceID(rawValue: 3)
    var control: UInt32 { UInt32(CGEventFlags.maskControl.rawValue) }

    func topology(dual: Bool = false) -> NativeDesktopObservation {
        var value = NativeDesktopObservation(currentSpaceByDisplay: [display: a],
            knownSpacesByDisplay: [display: [a, b, c]], fullscreenSpaceIDs: [b])
        value.desktopOrder = [display: [a, b, c]]
        if dual {
            value.desktopOrder[other] = [d]
            value.knownSpacesByDisplay[other] = [d]
            value.currentSpaceByDisplay[other] = d
        }
        return value
    }

    @Test func numberedShortcutSkipsFullScreenAndOnlyRunsOnOneDisplay() throws {
        let origin = SavedLayoutDesktop(displayID: display, spaceID: a)
        for dual in [true, false] {
            let path = try #require(DesktopRoute(from: origin, to: c, observation: topology(dual: dual)))
            var lookups: [Int32] = []
            let result = DesktopShortcut.step(on: path, from: a, pointerDisplay: other) { id in
                lookups.append(id)
                return .init(code: UInt32(kVK_ANSI_2), flags: control)
            }
            #expect(result?.destination == (dual ? nil : c))
            #expect(lookups == (dual ? [] : [119]))
        }
    }

    /// The macOS shortcuts with their standard keys. Only `numbers` are on.
    private func standard(_ numbers: [Int], arrows: Bool = true) -> (Int32) -> DesktopShortcut? {
        { id in (id == 79 || id == 81 ? arrows : numbers.contains(Int(id) - 117)) ? DesktopShortcut.standard(id) : nil }
    }

    /// The desktops that a whole trip shows. Desktop N has the Space N. A
    /// full-screen Space has a number from 100 and stands where `order` puts it.
    private func visited(_ order: [UInt64], from: UInt64, to: UInt64, read: (Int32) -> DesktopShortcut?) throws -> [UInt64] {
        let spaces = order.map { NativeSpaceID(rawValue: $0) }
        var state = NativeDesktopObservation(currentSpaceByDisplay: [display: .init(rawValue: from)], knownSpacesByDisplay: [display: Set(spaces)],
                                             fullscreenSpaceIDs: Set(spaces.filter { $0.rawValue >= 100 }))
        state.desktopOrder = [display: spaces]
        let route = try #require(DesktopRoute(from: .init(displayID: display, spaceID: .init(rawValue: from)),
                                              to: .init(rawValue: to), observation: state))
        var current = NativeSpaceID(rawValue: from), shown: [UInt64] = []
        while current != route.destination, shown.count < order.count,
              let step = DesktopShortcut.step(on: route, from: current, pointerDisplay: display, read: read) {
            #expect(route.allows(step.destination, from: current))
            current = step.destination
            state.currentSpaceByDisplay[display] = current
            #expect(route.agrees(with: state, at: current))
            shown.append(current.rawValue)
        }
        return shown
    }

    /// Without the number of the destination, the closest desktop with a
    /// number comes first and single steps do the rest.
    @Test func aTripStopsOnlyAtTheClosestDesktopWithAShortcut() throws {
        let eight = Array(UInt64(1)...8)
        #expect(try visited(eight, from: 1, to: 8, read: standard(Array(1...7))) == [7, 8])
        #expect(try visited(eight, from: 7, to: 8, read: standard(Array(1...7))) == [8])
        #expect(try visited(eight, from: 8, to: 1, read: standard(Array(2...8))) == [2, 1])
        #expect(try visited(eight, from: 1, to: 8, read: standard(Array(1...8))) == [8])
        // Gaps in the middle, and a closer desktop past the destination.
        #expect(try visited(eight, from: 1, to: 6, read: standard([1, 2, 4])) == [4, 5, 6])
        #expect(try visited(eight, from: 1, to: 6, read: standard([1, 2, 3, 7])) == [7, 6])
        #expect(try visited(eight, from: 8, to: 3, read: standard([1, 2, 8])) == [2, 3])
        #expect(try visited(eight, from: 1, to: 6, read: standard([5, 7])) == [5, 6], "On the way wins")
        // Two moves are not better than two moves, and none of them gets longer.
        #expect(try visited(eight, from: 1, to: 3, read: standard([2, 4])) == [2, 3])
        #expect(try visited(eight, from: 5, to: 8, read: standard([1, 2, 3])) == [6, 7, 8])
        #expect(try visited(eight, from: 1, to: 8, read: standard([])) == Array(2...8))
        // Never start a trip that has no way to end.
        #expect(try visited(eight, from: 1, to: 8, read: standard(Array(1...7), arrows: false)) == [])
    }

    /// Numbers skip a full-screen Space. The next and previous commands do not.
    @Test func aFullScreenSpaceTakesAStepAndNoNumber() throws {
        let read = standard(Array(1...7))
        #expect(try visited([1, 2, 3, 100, 4, 5, 6, 7, 8], from: 1, to: 8, read: read) == [7, 8])
        #expect(try visited([1, 2, 3, 4, 5, 6, 7, 100, 8], from: 1, to: 8, read: read) == [7, 100, 8])
        #expect(try visited([1, 2, 100, 3], from: 1, to: 3, read: standard([1, 2])) == [2, 100, 3])
        #expect(try visited([1, 100, 2, 3, 4, 5], from: 5, to: 1, read: standard([2])) == [2, 100, 1])
    }

    /// The desktop past the destination can have a full-screen Space on the way
    /// back. Every order of up to seven Spaces, every set of shortcuts and
    /// every trip must end at the destination, never later than by steps.
    @Test func everyTripArrivesAndSavesMoves() throws {
        #expect(try visited([1, 100, 2, 3, 4, 5, 6], from: 6, to: 2, read: standard([1])) == [1, 100, 2])
        var trips = 0, failures: [String] = []
        for count in 2...7 {
            let spaces = (0..<count).map { NativeSpaceID(rawValue: UInt64($0 + 1)) }
            for mask in 0..<(1 << count) {
                let desktops = spaces.indices.filter { mask & (1 << $0) == 0 }
                guard desktops.count > 1 else { continue }
                var state = NativeDesktopObservation(currentSpaceByDisplay: [:], knownSpacesByDisplay: [display: Set(spaces)],
                                                     fullscreenSpaceIDs: Set(spaces.indices.filter { mask & (1 << $0) != 0 }.map { spaces[$0] }))
                state.desktopOrder = [display: spaces]
                for from in desktops {
                    for to in desktops where to != from {
                        state.currentSpaceByDisplay = [display: spaces[from]]
                        let route = try #require(DesktopRoute(from: .init(displayID: display, spaceID: spaces[from]), to: spaces[to], observation: state))
                        for keys in 0..<(1 << desktops.count) {
                            let read = standard(desktops.indices.filter { keys & (1 << $0) != 0 }.map { $0 + 1 })
                            var current = spaces[from], moves = 0
                            while current != route.destination, moves < count,
                                  let step = DesktopShortcut.step(on: route, from: current, pointerDisplay: display, read: read),
                                  route.allows(step.destination, from: current) {
                                current = step.destination
                                moves += 1
                                state.currentSpaceByDisplay[display] = current
                                guard route.agrees(with: state, at: current) else { break }
                            }
                            trips += 1
                            if current != route.destination || moves > abs(to - from) {
                                failures.append("\(count) \(mask) \(from)-\(to) \(keys)")
                            }
                        }
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) of \(trips): \(failures.prefix(5))")
        #expect(trips > 50_000)
    }

    /// macOS counts the desktops of all displays, so only steps are left.
    @Test func twoDisplaysHaveNoStopByNumber() throws {
        var state = topology(dual: true)
        let last = NativeSpaceID(rawValue: 40)
        state.fullscreenSpaceIDs = []
        state.desktopOrder[display] = [a, b, c, last]
        state.knownSpacesByDisplay[display] = [a, b, c, last]
        let route = try #require(DesktopRoute(from: .init(displayID: display, spaceID: a), to: last, observation: state))
        #expect(DesktopShortcut.step(on: route, from: a, pointerDisplay: display, read: standard(Array(1...10)))?.destination == b)
        #expect(!route.allows(c, from: a) && route.allows(b, from: a) && route.allows(last, from: a))
    }

    /// Desktops 11 to 16 use Control-Option with 1 to 6.
    @Test func desktopsAfterTheTenthUseTheirOwnKeys() throws {
        let order = Array(UInt64(1)...16)
        #expect(try visited(order, from: 1, to: 16, read: standard([16])) == [16])
        #expect(try visited(order, from: 1, to: 12, read: standard(Array(1...10))) == [10, 11, 12])
        var state = NativeDesktopObservation(currentSpaceByDisplay: [display: .init(rawValue: 1)],
                                             knownSpacesByDisplay: [display: Set(order.map { .init(rawValue: $0) })])
        state.desktopOrder = [display: order.map { .init(rawValue: $0) }]
        let route = try #require(DesktopRoute(from: .init(displayID: display, spaceID: .init(rawValue: 1)),
                                              to: .init(rawValue: 12), observation: state))
        let step = try #require(DesktopShortcut.step(on: route, from: .init(rawValue: 1), pointerDisplay: display, read: standard([12])))
        #expect(step.action == 129 && step.shortcut.eventFlags == [.maskControl, .maskAlternate])
        // Control alone with the digit is Desktop 2, whatever macOS says about 12.
        #expect(DesktopShortcut.missing(upTo: 12) { id in
            id == 129 ? .init(code: UInt32(kVK_ANSI_2), flags: control) : standard(Array(1...11))(id)
        } == [12])
    }

    /// Desktop 8 of the user has no entry at all, because it came later. A
    /// remapped key counts as missing too, because BetterTile never presses it.
    @Test func missingShortcutsAreTheOnesBetterTileCannotPress() {
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7]
        func read(_ id: Int32) -> DesktopShortcut? {
            guard digits.indices.contains(Int(id) - 118) else { return nil }
            return .init(code: UInt32(digits[Int(id) - 118]), flags: control)
        }
        #expect(DesktopShortcut.missing(upTo: 7, read: read) == [])
        #expect(DesktopShortcut.missing(upTo: 8, read: read) == [8])
        #expect(DesktopShortcut.missing(upTo: 16, read: read) == Array(8...16))
        #expect(DesktopShortcut.missing(upTo: 40, read: standard(Array(1...16))) == [], "macOS has 16 numbers")
        #expect(DesktopShortcut.missing(upTo: 16, read: standard([1, 2, 12])) == Array(3...11) + Array(13...16))
        #expect(DesktopShortcut.missing(upTo: 0, read: read) == [])
        #expect(DesktopShortcut.missing(upTo: 3) { id in
            id == 119 ? .init(code: UInt32(kVK_ANSI_2), flags: UInt32(CGEventFlags.maskAlternate.rawValue)) : read(id)
        } == [2])
    }

    private let digitOne = UInt32(kVK_ANSI_1)

    /// One entry of `CopySymbolicHotKeys`, with Carbon modifiers.
    private func listed(_ code: Int, _ modifiers: Int, on: Bool = true) -> [String: Any] {
        [kHISymbolicHotKeyCode as String: code, kHISymbolicHotKeyModifiers as String: modifiers, kHISymbolicHotKeyEnabled as String: on]
    }

    private func stored(_ on: Bool, _ code: Int? = nil, _ flags: UInt32 = 0) -> [String: Any] {
        var entry: [String: Any] = ["enabled": on]
        if let code { entry["value"] = ["type": "standard", "parameters": [65_535, code, Int(flags)]] }
        return entry
    }

    /// The entries that a Mac with Desktops 1 to 7 has, and one without any.
    @Test func bothSourcesNameTheShortcutsThatMacOSHasOn() throws {
        let fn = UInt32(CGEventFlags.maskSecondaryFn.rawValue), arrowModifiers = controlKey | Int(kEventKeyModifierFnMask)
        let arrows = [listed(kVK_LeftArrow, arrowModifiers), listed(kVK_RightArrow, arrowModifiers)].compactMap(DesktopShortcutReading.shortcut)
        #expect(arrows.map(\.flags) == [control | fn, control | fn])
        let fresh = DesktopShortcutReading(stored: [:], active: arrows)
        #expect(fresh.read(79)?.matches(DesktopShortcut.standard(79)) == true && fresh.read(81)?.eventFlags == [.maskControl, .maskSecondaryFn])
        #expect(DesktopShortcut.canStep(read: fresh.read) && DesktopShortcut.missing(upTo: 3, read: fresh.read) == [1, 2, 3])
        let one = try #require(DesktopShortcutReading.shortcut(listed(kVK_ANSI_1, controlKey)))
        let used = DesktopShortcutReading(stored: ["79": stored(true, kVK_LeftArrow, control | fn), "81": stored(true),
                                                   "118": stored(true, kVK_ANSI_1, control)], active: arrows + [one])
        #expect(DesktopShortcut.canStep(read: used.read) && DesktopShortcut.missing(upTo: 2, read: used.read) == [2])
        #expect(used.read(118) == .init(code: digitOne, flags: control) && used.read(200) == nil)
    }

    /// One source alone never presses a key: the shortcut can be off, belong
    /// to another action, have other keys, or be in a form nobody knows.
    @Test func aKeyThatTheSourcesDisagreeAboutIsNeverPressed() throws {
        let one = try #require(DesktopShortcutReading.shortcut(listed(kVK_ANSI_1, controlKey)))
        let left = try #require(DesktopShortcutReading.shortcut(listed(kVK_LeftArrow, controlKey)))
        // The list has Control-1, but nothing says that Desktop 1 owns it.
        #expect(DesktopShortcutReading(stored: [:], active: [one]).read(118) == nil)
        // The user turned "Move left a space" off. Another action has the keys.
        #expect(DesktopShortcutReading(stored: ["79": stored(false)], active: [left]).read(79) == nil)
        #expect(DesktopShortcutReading(stored: ["118": stored(true, kVK_ANSI_1, control)], active: []).read(118) == nil)
        let bad: [Any] = [stored(true, kVK_ANSI_1, control | 1), stored(true, 400, control), "text", ["enabled": "maybe"],
                          ["enabled": true, "value": "text"], ["enabled": true, "value": ["parameters": [65_535, 18]]]]
        for entry in bad { #expect(DesktopShortcutReading(stored: ["118": entry], active: [one]).read(118) == nil, "\(entry)") }
        // A remap of Desktop 1 is on, but BetterTile knows only the standard keys.
        let option = UInt32(CGEventFlags.maskAlternate.rawValue)
        let remap = DesktopShortcutReading(stored: ["118": stored(true, kVK_ANSI_1, option)], active: [.init(code: digitOne, flags: option)])
        #expect(remap.read(118) != nil && DesktopShortcut.missing(upTo: 1, read: remap.read) == [1])
        for entry in [listed(kVK_ANSI_1, controlKey, on: false), listed(400, controlKey), listed(kVK_ANSI_1, 1 << 30), [:]] {
            #expect(DesktopShortcutReading.shortcut(entry) == nil)
        }
    }

    /// The test Mac can have any shortcut off, so this checks only that the
    /// public list is there and can be read.
    @Test func thisMacsShortcutsCanBeRead() throws {
        let reading = try #require(DesktopShortcutReading.current())
        #expect(reading.active.count > 10)
    }

    /// AppKit counts from the bottom. A pointer in the top row has the y of the upper edge.
    @MainActor @Test func thePointerInTheTopRowIsOnTheDisplayBelowIt() {
        func shown(_ id: String, _ y: Double) -> DisplaySnapshot {
            let frame = BTRect(x: 0, y: y, width: 1000, height: 800)
            return .init(id: .init(rawValue: id), frame: frame, visibleFrame: frame)
        }
        // The upper display starts at y 800 in AppKit and at -800 from the top left.
        let main = CGRect(x: 0, y: 0, width: 1000, height: 800), stack = [shown("lower", 0), shown("upper", -800)]
        for (y, id) in [(1.0, "lower"), (800, "lower"), (801, "upper"), (1600, "upper")] {
            #expect(WindowCoordinator.pointerDisplay(at: .init(x: 5, y: y), mainScreenFrame: main, in: stack)?.rawValue == id, "\(y)")
        }
        #expect(WindowCoordinator.pointerDisplay(at: .init(x: 5, y: 800), mainScreenFrame: main, in: [stack[0]])?.rawValue == "lower")
    }

    @Test(arguments: [nil, true, false], [nil, true, false])
    func anAppBringsItsDesktopOnlyInAFixedOrder(global: Bool?, dock: Bool?) {
        let stores = [SettingDefaults(), SettingDefaults()]
        if let global { stores[0].set(global, forKey: "AppleSpacesSwitchOnActivate") }
        if let dock { stores[1].set(dock, forKey: "workspaces-auto-swoosh") }
        // macOS rearranges the desktops unless the user turned that off.
        #expect(DesktopFollowsApplication.isOn(global: stores[0], dock: stores[1]) == (global != false && dock != false))
        for (rearranges, fixed) in [(nil, false), (true, false), ("unclear", false), (false, true)] as [(Any?, Bool)] {
            stores[1].set(rearranges, forKey: "mru-spaces")
            #expect(DesktopFollowsApplication.inFixedOrder(global: stores[0], dock: stores[1])
                == (global != false && dock != false && fixed), "\(String(describing: rearranges))")
        }
        #expect(!DesktopFollowsApplication.inFixedOrder(global: stores[0], dock: nil))
    }

    @Test func adjacentStepsUseFullOrderAndConfirmOtherDisplays() throws {
        let origin = SavedLayoutDesktop(displayID: display, spaceID: a)
        var state = topology(dual: true)
        let path = try #require(DesktopRoute(from: origin, to: c, observation: state))
        let step = DesktopShortcut.step(on: path, from: a, pointerDisplay: display) { id in
            #expect(id == 81)
            return .init(code: UInt32(kVK_RightArrow), flags: control | UInt32(CGEventFlags.maskSecondaryFn.rawValue))
        }
        #expect(step?.destination == b)
        #expect(!path.agrees(with: state, at: b))
        state.currentSpaceByDisplay[display] = b
        #expect(path.agrees(with: state, at: b) && path.next(after: b) == c)
        state.currentSpaceByDisplay[display] = c
        #expect(path.agrees(with: state, at: c))
        #expect(path.next(after: c) == nil)
        let back = try #require(DesktopRoute(from: .init(displayID: display, spaceID: c), to: a, observation: state))
        #expect(back.stops == [c, b, a])
        let reverse = DesktopShortcut.step(on: back, from: c, pointerDisplay: display) { id in
            #expect(id == 79)
            return .init(code: UInt32(kVK_LeftArrow), flags: control)
        }
        #expect(reverse?.destination == b)
        state.desktopOrder[display] = [c, b, a]
        #expect(!path.agrees(with: state, at: c))
        state.desktopOrder[display] = [a, b, c]
        state.currentSpaceByDisplay[other] = b
        #expect(!path.agrees(with: state, at: c))
        #expect(DesktopRoute(from: .init(displayID: display, spaceID: c), to: a, observation: state) == nil)
    }

    @Test func unsupportedDisabledAndMissingBindingsCannotTypeIntoAnApp() throws {
        let origin = SavedLayoutDesktop(displayID: display, spaceID: a)
        let path = try #require(DesktopRoute(from: origin, to: c, observation: topology()))
        let key = UInt32(kVK_RightArrow)
        let unavailable: [DesktopShortcut?] = [
            nil,
            .init(code: 0, flags: control),
            .init(code: key, flags: 0),
            .init(code: key, flags: control | 1),
            .init(code: key, flags: control | UInt32(CGEventFlags.maskCommand.rawValue))
        ]
        for binding in unavailable {
            let step = DesktopShortcut.step(on: path, from: a, pointerDisplay: display) { _ in binding }
            #expect(step == nil)
        }
        #expect(DesktopRoute(from: origin, to: a, observation: topology()) == nil)
        #expect(DesktopRoute(from: origin, to: b, observation: topology()) == nil)
    }

    @Test func onlyOneCompleteKeyPairAccountsForTheSyntheticInput() {
        let before = DesktopShortcut.Counts(down: 11, up: 13, modifiers: 2)
        #expect(DesktopShortcut.Counts(down: 12, up: 14, modifiers: 2).receivedOnePair(after: before))
        #expect(!DesktopShortcut.Counts(down: 12, up: 13, modifiers: 2).receivedOnePair(after: before))
        #expect(!DesktopShortcut.Counts(down: 13, up: 15, modifiers: 2).receivedOnePair(after: before))
        #expect(!DesktopShortcut.Counts(down: 12, up: 14, modifiers: 3).receivedOnePair(after: before))
    }

    /// Another app can leave a modifier behind that no finger holds.
    @Test func aModifierThatNoKeyHoldsStopsNothing() {
        #expect(!WindowCoordinator.noModifierIsHeld(keyboard: .maskControl, session: .maskControl, lastChange: 60))
        #expect(WindowCoordinator.modifierInput(keyboard: .maskControl, session: [], lastChange: 60) == .modifier)
        #expect(WindowCoordinator.modifierInput(keyboard: .maskControl, session: .maskControl, lastChange: 0.3) == .busy)
        #expect(WindowCoordinator.modifierInput(keyboard: .maskControl, session: [], lastChange: .nan) == .busy)
        #expect(!WindowCoordinator.noModifierIsHeld(keyboard: [], session: .maskControl, lastChange: 0.3))
        #expect(WindowCoordinator.modifierInput(keyboard: [], session: .maskControl, lastChange: 1.5) == .quiet)
        #expect(WindowCoordinator.noModifierIsHeld(keyboard: .maskAlphaShift, session: .maskAlphaShift, lastChange: 0))
    }

    @Test func postedStepWaitsForThePairAndRejectsUnrelatedInput() {
        let before = DesktopShortcut.Counts(down: 11, up: 13, modifiers: 2)
        let receipt = DesktopStepReceipt(before: before)
        let down = DesktopShortcut.Counts(down: 12, up: 13, modifiers: 2)
        let pair = DesktopShortcut.Counts(down: 12, up: 14, modifiers: 2)
        #expect(receipt.status(counts: before, idle: true, ready: true, now: 1) == .pending)
        #expect(receipt.status(counts: down, idle: true, ready: true, now: 2) == .pending)
        #expect(receipt.status(counts: pair, idle: true, ready: false, now: 3) == .pending)
        #expect(receipt.status(counts: pair, idle: true, ready: true, now: 4) == .confirmed(since: 4))
        #expect(receipt.status(counts: pair, idle: false, ready: true, now: 5) == .interrupted)
        for counts in [DesktopShortcut.Counts(down: 13, up: 14, modifiers: 2),
                       .init(down: 12, up: 15, modifiers: 2), .init(down: 12, up: 14, modifiers: 3)] {
            #expect(receipt.status(counts: counts, idle: true, ready: true, now: 6) == .interrupted)
        }
    }
}

/// Settings in memory only. A named store would leave a file behind.
private final class SettingDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func bool(forKey key: String) -> Bool { (values[key] as? NSNumber)?.boolValue ?? false }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}
