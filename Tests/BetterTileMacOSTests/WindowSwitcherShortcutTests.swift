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

    @Test func quickTapStillStepsBeforeReleaseAndIgnoresLateTabUp() throws {
        var events: [WindowSwitcherShortcut.Event] = []
        let shortcut = WindowSwitcherShortcut(input: input) { events.append($0) }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab, shifted: true))
        input.modifiers = []
        input.receive?(tab, true)
        #expect(events == [.step(reverse: true)])
        input.tick?()
        input.receive?(tab, false)
        #expect(events == [.step(reverse: true), .release])
        #expect(input.tick == nil)
        #expect(input.keys.count == 2)
    }

    @Test(arguments: [false, true])
    func aLostTabUpCannotDisableTheNextGesture(cancelled: Bool) throws {
        var events: [WindowSwitcherShortcut.Event] = []
        let shortcut = WindowSwitcherShortcut(input: input) { events.append($0) }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab))
        input.receive?(tab, true)
        if cancelled { shortcut.cancel() }
        input.modifiers = []
        input.tick?()
        input.modifiers = [.option]
        // Even an uninterrupted stream of late repeats must stay retired.
        for i in 1...10 {
            input.now = Double(i) * 0.1
            input.receive?(tab, true)
        }
        #expect(input.tick == nil && events.count == 2)
        // Carbon never delivered the previous release. This is a new chord.
        input.now = 2.25
        input.receive?(tab, true)
        #expect(input.tick != nil)
        input.receive?(tab, false)
        input.modifiers = []
        input.tick?()
        #expect(events == [.step(reverse: false), cancelled ? .cancel : .release,
                           .step(reverse: false), .release])
    }

    @Test(arguments: [false, true], [false, true])
    func queuedTabsDuringPresentationCommitOnce(reverse: Bool, alreadyUp: Bool) throws {
        var events: [WindowSwitcherShortcut.Event] = []
        let shortcut = WindowSwitcherShortcut(input: input) { event in
            events.append(event)
            if events.count == 1 {
                // By the time presentation finishes, Option is up.
                input.now += 1
                input.modifiers = []
            }
        }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab))
        let next = try #require(input.id(kVK_Tab, shifted: reverse))
        if alreadyUp {
            input.modifiers = []
            input.now = 1
            input.eventTime = 0
        }
        input.receive?(tab, true)
        let polls = input.pollCount
        input.now += 0.001
        input.eventTime = 0.25
        input.receive?(tab, false)
        input.receive?(next, true)
        input.receive?(next, false)
        #expect(events == [.step(reverse: false), .step(reverse: reverse)])
        input.eventTime = 0.5
        input.receive?(tab, true)
        input.receive?(tab, false)
        #expect(input.pollCount == polls)
        input.tick?()
        #expect(events == [.step(reverse: false), .step(reverse: reverse),
                           .step(reverse: false), .release])
        #expect(input.tick == nil && input.keys.count == 2)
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

/// The Option poll sees a release late when inventory or dispatch blocks the
/// main actor. The boundary must stay at the last time Option was known held.
extension WindowSwitcherShortcutTests {
    private func near(_ value: TimeInterval?, _ expected: TimeInterval) -> Bool {
        value.map { abs($0 - expected) < 1e-9 } ?? false
    }

    @Test func slowFirstStepKeepsTheLastHeldTimeAsTheBoundary() throws {
        input.now = 10
        input.uptimeOffset = 100
        input.eventTime = 9.9
        let recorder = SwitcherRecorder()
        let shortcut = recorder.make(input) {
            // Inventory blocks for 2 s. The user lifts Option meanwhile.
            input.now = 12
            input.modifiers = []
        }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        let tab = try #require(input.id(kVK_Tab))
        input.receive?(tab, true)
        input.tick?()
        #expect(recorder.events == [.step(reverse: false), .release])
        // Option was last seen held at event time 10, which is uptime 110.
        // The poll saw it up only at 112.
        #expect(recorder.since == [nil, 110])
        #expect(shortcut.releaseInputSince == nil)
    }

    @Test func heldPollsAdvanceTheBoundaryUntilOptionIsSeenUp() throws {
        input.now = 10
        input.uptimeOffset = 100
        let recorder = SwitcherRecorder()
        let shortcut = recorder.make(input)
        try #require(shortcut.start())
        defer { shortcut.stop() }
        input.receive?(try #require(input.id(kVK_Tab)), true)
        input.now = 10.3
        input.tick?()
        input.modifiers = [.option, .shift]
        input.now = 10.4
        input.tick?()
        input.modifiers = [.shift]
        input.now = 10.6
        input.tick?()
        #expect(recorder.events == [.step(reverse: false), .release])
        #expect(near(recorder.since.last ?? nil, 110.4))
    }

}

/// A blocked main actor can hide an Option release, other input and a new
/// Option press between two positive samples. The fake reports synthetic idle
/// ages only. These tests never read real input.
extension WindowSwitcherShortcutTests {
    private var margin: TimeInterval { WindowSwitcherShortcut.ownPressMargin }

    private func holdAndRelease(after times: [TimeInterval], releasedAt release: TimeInterval) {
        for time in times {
            input.now = time
            input.tick?()
        }
        input.modifiers = []
        input.now = release
        input.tick?()
    }

    @Test(arguments: [10.01, 11, 11.99] as [TimeInterval])
    func optionPressedAgainAfterOtherInputCannotMoveTheBoundary(otherInput: TimeInterval) throws {
        input.now = 10
        input.uptimeOffset = 100
        input.lastInput = 10 // The gesture's own Tab down.
        let recorder = SwitcherRecorder()
        let shortcut = recorder.make(input) {
            // Inventory blocks for 2 s. The user releases Option, types and
            // presses Option again. No poll sees the release.
            input.lastInput = otherInput
            input.now = 12
        }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        input.receive?(try #require(input.id(kVK_Tab)), true)
        holdAndRelease(after: [12.01, 12.02, 12.03], releasedAt: 12.04)
        #expect(recorder.events == [.step(reverse: false), .release])
        let since = try #require(recorder.since.last ?? nil)
        #expect(near(since, 110 + margin))
        // The app's release check sees the other input and refuses to commit.
        #expect(!input.inputIsQuiet(since: since))
    }

    @Test func aBlockedStepWithOnlyItsOwnTabAndShiftStillAdvances() throws {
        input.now = 10
        input.uptimeOffset = 100
        // The own Tab down has exactly the press time. Only the margin
        // separates it from the boundary.
        input.lastInput = 10
        let recorder = SwitcherRecorder()
        let shortcut = recorder.make(input) {
            input.now = 12
            input.modifiers = [.option, .shift] // A modifier change is not input.
        }
        try #require(shortcut.start())
        defer { shortcut.stop() }
        input.receive?(try #require(input.id(kVK_Tab)), true)
        holdAndRelease(after: [12.01, 12.02, 12.03], releasedAt: 12.04)
        #expect(recorder.events == [.step(reverse: false), .release])
        let since = try #require(recorder.since.last ?? nil)
        #expect(near(since, 112.03))
        #expect(input.inputIsQuiet(since: since))
    }

}

/// The process can be suspended between two clock or flag reads. Each clock
/// keeps advancing. A boundary must stay a lower bound on the user's release.
extension WindowSwitcherShortcutTests {

}

/// Records `releaseInputSince` as each synchronous callback sees it.
@MainActor
private final class SwitcherRecorder {
    var events: [WindowSwitcherShortcut.Event] = []
    var since: [TimeInterval?] = []
    weak var shortcut: WindowSwitcherShortcut?

    /// `whileStepping` runs inside the first step, like a slow inventory.
    func make(_ input: FakeSwitcherInput,
              whileStepping: @escaping @MainActor () -> Void = {}) -> WindowSwitcherShortcut {
        let shortcut = WindowSwitcherShortcut(input: input) { [unowned self] event in
            self.events.append(event)
            self.since.append(self.shortcut?.releaseInputSince)
            if case .step = event, self.events.count == 1 { whileStepping() }
        }
        self.shortcut = shortcut
        return shortcut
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
    var pollCount = 0
    private var flags: NSEvent.ModifierFlags = [.option]
    private var clock: TimeInterval = 0
    /// Runs once, right after the next read of the modifier flags.
    var afterNextModifiersRead: (@MainActor () -> Void)?
    /// A one-shot suspension right after the next read of either clock. The
    /// other clock is then read later. Both clocks keep advancing together.
    var stallAfterNextClockRead: TimeInterval?
    var modifiers: NSEvent.ModifierFlags {
        get {
            let value = flags
            if let hook = afterNextModifiersRead {
                afterNextModifiersRead = nil
                hook()
            }
            return value
        }
        set { flags = newValue }
    }
    var now: TimeInterval {
        get { afterClockRead(clock) }
        set { clock = newValue }
    }
    /// A different origin proves that boundaries convert by age.
    var uptimeOffset: TimeInterval = 0
    var uptime: TimeInterval { afterClockRead(clock + uptimeOffset) }

    private func afterClockRead(_ value: TimeInterval) -> TimeInterval {
        if let stall = stallAfterNextClockRead {
            stallAfterNextClockRead = nil
            clock += stall
        }
        return value
    }
    var eventTime: TimeInterval?
    /// The Carbon time of the latest synthetic keyboard, mouse-button or
    /// scroll input. Nil means none.
    var lastInput: TimeInterval?
    var timeSinceModifierChange: TimeInterval = 0
    var quietChecks = 0
    let repeatDelay = 0.5
    let repeatInterval = 0.1

    func id(_ code: Int, shifted: Bool = false) -> UInt32? {
        let flags = UInt32(shifted ? optionKey | shiftKey : optionKey)
        return keys.first { $0.value.key == UInt32(code) && $0.value.modifiers == flags }?.key
    }

    func install(_ receive: @escaping @MainActor (UInt32, Bool, TimeInterval) -> Void) -> Bool {
        guard canInstall else { return false }
        self.receive = { [unowned self] id, pressed in receive(id, pressed, eventTime ?? now) }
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

    /// Compare idle age with elapsed time, like the idle-time check.
    func inputIsQuiet(since started: TimeInterval) -> Bool {
        quietChecks += 1
        guard let lastInput else { return true }
        let uptime = clock + uptimeOffset
        return uptime - (lastInput + uptimeOffset) > uptime - started
    }

    func pollModifiers(_ poll: @escaping @MainActor () -> Void) -> () -> Void {
        pollCount += 1
        tick = poll
        return { self.tick = nil }
    }
}
