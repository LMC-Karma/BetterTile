// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Carbon.HIToolbox
import Testing
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication)
struct WindowSwitcherShortcutTests {
    private let input = FakeSwitcherInput()

    @Test func reservesOnlyOptionTabAndShiftOptionTabWhileIdle() throws {
        let shortcut = WindowSwitcherShortcut(input: input) { _ in Issue.record("Unexpected event") }
        try #require(shortcut.start())
        #expect(shortcut.start())
        #expect(input.keys.count == 2)
        #expect(input.id(kVK_Tab) != nil)
        #expect(input.id(kVK_Tab, shifted: true) != nil)
        #expect(input.tick == nil)
        shortcut.stop()
        #expect(input.keys.isEmpty)
        #expect(input.receive == nil)
    }

    @Test(arguments: [1, 2]) func collisionRollsBackBothDirectionsAndPermitsRetry(at attempt: Int) {
        input.failReservation = attempt
        let shortcut = WindowSwitcherShortcut(input: input) { _ in Issue.record("Unexpected event") }
        #expect(!shortcut.start())
        #expect(input.keys.isEmpty)
        #expect(input.receive == nil)
        #expect(shortcut.start())
        #expect(input.keys.count == 2)
    }

    @Test func handlerFailureLeavesNoKeys() {
        input.canInstall = false
        let shortcut = WindowSwitcherShortcut(input: input) { _ in Issue.record("Unexpected event") }
        #expect(!shortcut.start())
        #expect(input.attempts == 0)
    }

    @Test func quickTapStillStepsBeforeReleaseAndIgnoresLateTabUp() throws {
        var events: [WindowSwitcherShortcut.Event] = []
        let shortcut = WindowSwitcherShortcut(input: input) { events.append($0) }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab, shifted: true))
        input.modifiers = []
        input.receive?(tab, true)
        input.receive?(tab, false)
        #expect(events == [.step(reverse: true), .release])
        #expect(input.tick == nil)
        #expect(input.keys.count == 2)
    }

    @Test func slowPresentationDoesNotAddAStepBeforeQueuedTabUp() throws {
        var events: [WindowSwitcherShortcut.Event] = []
        let shortcut = WindowSwitcherShortcut(input: input) { event in
            events.append(event)
            input.now += 1
        }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab))
        input.receive?(tab, true)
        input.receive?(tab, false)
        input.modifiers = []
        input.tick?()
        #expect(events == [.step(reverse: false), .release])
    }

    @Test func tabUpStopsRepeatAndOptionUpEndsTheGestureOnce() throws {
        var events: [WindowSwitcherShortcut.Event] = []
        let shortcut = WindowSwitcherShortcut(input: input) { events.append($0) }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab))
        let back = try #require(input.id(kVK_Tab, shifted: true))
        input.receive?(tab, true)
        input.receive?(tab, true)
        input.now = 0.49
        input.tick?()
        #expect(events == [.step(reverse: false)])
        input.now = 0.5
        input.tick?()
        input.modifiers.insert(.shift)
        input.now = 0.61
        input.tick?()
        input.receive?(tab, false)
        input.now = 2
        input.tick?()
        #expect(events == [.step(reverse: false), .step(reverse: false), .step(reverse: true)])
        input.receive?(back, true)
        input.receive?(back, false)
        let tick = try #require(input.tick)
        input.modifiers = [.shift]
        tick()
        tick()
        shortcut.stop()
        #expect(events == [.step(reverse: false), .step(reverse: false), .step(reverse: true),
                           .step(reverse: true), .release])
        #expect(input.tick == nil)
    }

    @Test(arguments: [false, true]) func escapeCancelsOnlyTheCurrentHold(shifted: Bool) throws {
        var events: [WindowSwitcherShortcut.Event] = []
        let shortcut = WindowSwitcherShortcut(input: input) { events.append($0) }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab))
        input.receive?(tab, true)
        let escape = try #require(input.id(kVK_Escape, shifted: shifted))
        input.receive?(escape, true)
        input.receive?(tab, true)
        input.receive?(tab, false)
        shortcut.cancel()
        #expect(events == [.step(reverse: false), .cancel])
        #expect(input.keys.count == 2)
        #expect(input.tick == nil)
        input.receive?(tab, true)
        input.receive?(escape, true)
        input.modifiers = []
        input.tick?()
        #expect(events == [.step(reverse: false), .cancel, .step(reverse: false), .release])
    }

    @Test func panelCanCancelSynchronouslyEvenWhenEscapeIsReservedElsewhere() throws {
        input.failReservation = 3
        var events: [WindowSwitcherShortcut.Event] = []
        weak var owner: WindowSwitcherShortcut?
        let shortcut = WindowSwitcherShortcut(input: input) { event in
            events.append(event)
            owner?.cancel()
        }
        owner = shortcut
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab))
        input.receive?(tab, true)
        #expect(events == [.step(reverse: false), .cancel])
        #expect(input.keys.count == 2)
        #expect(input.tick == nil)
    }

    @Test func commandCancelsAndStopRetiresOldEvents() throws {
        var events: [WindowSwitcherShortcut.Event] = []
        let shortcut = WindowSwitcherShortcut(input: input) { events.append($0) }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab))
        input.receive?(tab, true)
        input.modifiers.insert(.command)
        input.tick?()
        input.receive?(tab, false)
        input.modifiers = [.option]
        input.receive?(tab, true)
        shortcut.stop()
        shortcut.stop()
        #expect(input.keys.isEmpty)
        #expect(input.tick == nil)
        try #require(shortcut.start())
        input.receive?(tab, true)
        #expect(events == [.step(reverse: false), .cancel, .step(reverse: false), .cancel])
    }

    @Test func deinitRetiresTheHandlerAndActiveHold() throws {
        var shortcut: WindowSwitcherShortcut? = WindowSwitcherShortcut(input: input) { _ in }
        try #require(shortcut?.start() == true)
        let tab = try #require(input.id(kVK_Tab))
        input.receive?(tab, true)
        shortcut = nil
        #expect(input.keys.isEmpty)
        #expect(input.tick == nil)
        #expect(input.receive == nil)
    }
}

@MainActor
private final class FakeSwitcherInput: WindowSwitcherInput {
    var canInstall = true
    var failReservation: Int?
    var attempts = 0
    var keys: [UInt32: (key: UInt32, modifiers: UInt32)] = [:]
    var receive: (@MainActor (UInt32, Bool) -> Void)?
    var tick: (@MainActor () -> Void)?
    var modifiers: NSEvent.ModifierFlags = [.option]
    var now: TimeInterval = 0
    let repeatDelay = 0.5
    let repeatInterval = 0.1

    func id(_ code: Int, shifted: Bool = false) -> UInt32? {
        let flags = UInt32(shifted ? optionKey | shiftKey : optionKey)
        return keys.first { $0.value.key == UInt32(code) && $0.value.modifiers == flags }?.key
    }

    func install(_ receive: @escaping @MainActor (UInt32, Bool) -> Void) -> Bool {
        guard canInstall else { return false }
        self.receive = receive
        return true
    }

    func reserve(key: UInt32, modifiers: UInt32, options: UInt32) -> UInt32? {
        #expect(options == UInt32(kEventHotKeyExclusive))
        #expect(modifiers & UInt32(cmdKey) == 0)
        attempts += 1
        guard attempts != failReservation else { return nil }
        let id = UInt32(attempts)
        keys[id] = (key, modifiers)
        return id
    }

    func unregister(_ id: UInt32) { keys[id] = nil }

    func removeAll() {
        keys.removeAll()
        receive = nil
    }

    func pollModifiers(_ poll: @escaping @MainActor () -> Void) -> () -> Void {
        tick = poll
        return { self.tick = nil }
    }
}
