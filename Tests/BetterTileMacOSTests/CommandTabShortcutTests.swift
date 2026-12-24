import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing
@testable import BetterTileMacOS

@MainActor
struct CommandTabShortcutTests {
    private final class Fixture {
        let trust = OSAllocatedUnfairLock(initialState: true)
        var trusted: Bool {
            get { trust.withLock { $0 } }
            set { trust.withLock { $0 = newValue } }
        }
        var canInstall = true
        var taps: [CommandTabTap] = []
        var events: [CommandTabShortcut.Event] = []
        /// `releaseInputSince` as each callback saw it.
        var since: [TimeInterval?] = []
        /// Synthetic uptime in nanoseconds. No test reads the real clock.
        let clock = OSAllocatedUnfairLock<UInt64>(initialState: 0)
        weak var shortcut: CommandTabShortcut?

        @MainActor func makeShortcut() -> CommandTabShortcut {
            let shortcut = CommandTabShortcut(onEvent: {
                self.events.append($0)
                self.since.append(self.shortcut?.releaseInputSince)
            }, isTrusted: { [trust] in trust.withLock { $0 } }, install: { tap in
                self.taps.append(tap)
                return self.canInstall
            }, uptime: { [clock] in clock.withLock { $0 } })
            self.shortcut = shortcut
            return shortcut
        }

        func setClock(_ nanoseconds: UInt64) { clock.withLock { $0 = nanoseconds } }
    }

    // Deliver all previously enqueued events without sleeping or posting input.
    private func drain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private let tab = Int64(kVK_Tab)
    private let escape = Int64(kVK_Escape)

    @Test func aBusyMainActorStillTakesTheChordAndDeliversAQuickRelease() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        let consumed = whileMainActorIsOccupied {
            [tap.consume(.keyDown, flags: .maskCommand, keyCode: Int64(kVK_Tab)),
             tap.consume(.keyUp, flags: .maskCommand, keyCode: Int64(kVK_Tab)),
             tap.consume(.flagsChanged, flags: [], keyCode: 0)]
        }
        #expect(consumed == [true, true, false])
        #expect(fixture.events.isEmpty)
        await drain()
        #expect(fixture.events == [.step(reverse: false), .release])
    }

    // Hold the main actor until the real tap path returns.
    private func whileMainActorIsOccupied(_ input: @escaping @Sendable () -> [Bool]) -> [Bool] {
        let result = OSAllocatedUnfairLock(initialState: [Bool]())
        let finished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let consumed = input()
            result.withLock { $0 = consumed }
            finished.signal()
        }
        finished.wait()
        return result.withLock { $0 }
    }

    @Test func aStuckMainActorGivesTheNextPressToMacOSWithoutALatePicker() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        fixture.setClock(1)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        // A second press does not restart the time of the first.
        fixture.setClock(1 + CommandTabTap.maximumStall)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        fixture.setClock(2 + CommandTabTap.maximumStall)
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        await drain()
        #expect(fixture.events.isEmpty)
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        await drain()
        #expect(fixture.events == [.step(reverse: false)])
    }

    /// The stall can begin after the first press opened a picker. Its release
    /// is among the events that the tap gave up.
    @Test(arguments: [false, true])
    func aStallClosesAPickerThatIsAlreadyOpen(released: Bool) async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        fixture.setClock(1)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        await drain()
        if released {
            #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        }
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        if released { #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0)) }
        fixture.setClock(3 + CommandTabTap.maximumStall)
        let taken = tap.consume(.keyDown, flags: .maskCommand, keyCode: tab)
        await drain()
        #expect(fixture.events.last == (taken ? .step(reverse: false) : .cancel))
        #expect(fixture.events.filter { $0 == .cancel }.count == (taken ? 0 : 1))
        #expect(taken == !released)
    }

    @Test func aPauseLeavesTheWholeChordWithMacOS() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        shortcut.isPaused = true
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        shortcut.isPaused = false
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, repeating: true))
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.keyDown, flags: [.maskCommand, .maskShift], keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events.isEmpty)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
    }

    @Test func aHeldTabStepsOnlyWhileThePickerIsVisible() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        for _ in 0..<20 { #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, repeating: true)) }
        await drain()
        #expect(fixture.events == [.step(reverse: false)])
        shortcut.beginBrowsing()
        for _ in 0..<2 { #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, repeating: true)) }
        await drain()
        #expect(fixture.events.count == 3)
    }

    @Test(arguments: [false, true])
    func lostTrustStopsTheTapWithoutTheMainActor(onPress: Bool) async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        var failures = 0
        shortcut.onInterruption = { failures += 1 }
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        fixture.trusted = false
        if onPress { #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab)) }
        else {
            tap.checkHealth(isEnabled: { true }, enable: {
                Issue.record("Enabled a tap without trust")
                return true
            })
        }
        #expect(!tap.isRunning)
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        await drain()
        #expect(failures == 1 && fixture.events.isEmpty)
        #expect(!shortcut.start())
        fixture.trusted = true
        #expect(shortcut.start())
        #expect(try #require(fixture.taps.last).consume(.keyDown, flags: .maskCommand, keyCode: tab))
    }

    @Test func theHealthCheckEnablesATapThatStoppedWithoutACallback() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        var failures = 0
        shortcut.onInterruption = { failures += 1 }
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        var enables = 0
        tap.checkHealth(isEnabled: { true }, enable: { enables += 1; return true })
        #expect(enables == 0)
        tap.checkHealth(isEnabled: { false }, enable: { enables += 1; return true })
        #expect(enables == 1 && tap.isRunning)
        tap.checkHealth(isEnabled: { false }, enable: { false })
        #expect(!tap.isRunning)
        await drain()
        #expect(failures == 1)
    }

    @Test(arguments: [kVK_ANSI_F, kVK_ANSI_Y, kVK_ANSI_Keypad1])
    func typingHandsOffToTheEditorBeforeAppKitReceivesTheKey(_ code: Int) async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        await drain()
        shortcut.beginBrowsing()
        let flags: CGEventFlags = code == kVK_ANSI_Keypad1 ? [.maskCommand, .maskNumericPad] : .maskCommand
        #expect(!tap.consume(.keyDown, flags: flags, keyCode: Int64(code)))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events == [.step(reverse: false), .keyEquivalent])
    }

    @Test func ordinaryTypingAndOtherModifiersSkipKeyCodes() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        func unexpectedRead() -> Int64 {
            Issue.record("Read a key code outside a candidate shortcut")
            return tab
        }
        let modifiers: [CGEventFlags] = [
            [], .maskShift, .maskAlternate, [.maskCommand, .maskAlternate],
            [.maskCommand, .maskControl], [.maskCommand, .maskShift, .maskSecondaryFn],
            [.maskCommand, .maskHelp], [.maskCommand, .maskNumericPad],
        ]
        for flags in modifiers {
            for type in [CGEventType.flagsChanged, .keyDown, .keyUp] {
                // Keep the autoclosure outside #expect, which evaluates arguments eagerly.
                let consumed = tap.consume(type, flags: flags, keyCode: unexpectedRead())
                #expect(!consumed)
            }
        }
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: escape))
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, repeating: true))
        let consumed = tap.consume(.keyUp, flags: .maskCommand, keyCode: unexpectedRead())
        #expect(!consumed)
        await drain()
        #expect(fixture.events.isEmpty)
    }

    @Test func secureInputPassesThroughWithoutReadingKeysOrCommitting() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        func unread() -> Int64 { Issue.record("Secure key read"); return 0 }
        let pass = tap.consume(.keyDown, flags: .maskCommand, keyCode: unread(), secureInput: true)
        #expect(!pass)
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events == [.step(reverse: false), .cancel])
    }

    @Test func stepsInOrderUntilCommandRelease() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(tap.consume(.keyUp, flags: [.maskCommand, .maskShift], keyCode: tab))
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [.maskCommand, .maskShift], keyCode: 0))
        #expect(tap.consume(.keyDown, flags: [.maskCommand, .maskShift], keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: .maskShift, keyCode: 0))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(fixture.events.isEmpty)
        await drain()
        #expect(fixture.events == [.step(reverse: false), .step(reverse: true), .release])
    }

    @Test(arguments: [false, true])
    func releasingCommandFirstKeepsOnlyCapturedRepeatsAndKeyUps(escaped: Bool) async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        try #require(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        if escaped {
            #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
            #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: escape))
        }
        let held = escaped ? escape : tab
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(tap.consume(.keyDown, flags: .maskShift, keyCode: held, repeating: true))
        #expect(!tap.consume(.keyDown, flags: [], keyCode: Int64(kVK_ANSI_A), repeating: true))
        #expect(!tap.consume(.keyUp, flags: [], keyCode: Int64(kVK_ANSI_A)))
        #expect(tap.consume(.keyUp, flags: [], keyCode: held))
        #expect(!tap.consume(.keyDown, flags: [], keyCode: held))
        #expect(!tap.consume(.keyUp, flags: [], keyCode: held))
        await drain()
        #expect(fixture.events == [.step(reverse: false), escaped ? .cancel : .release])
    }

    @Test func aMissedTabUpCannotClaimTheNextAppsTabOrItsRepeats() throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        try #require(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(!tap.consume(.keyDown, flags: [], keyCode: tab))
        #expect(!tap.consume(.keyDown, flags: [], keyCode: tab, repeating: true))
        #expect(!tap.consume(.keyUp, flags: [], keyCode: tab))
    }

    @Test func escapeIsReservedOnlyDuringASwitchAndOtherShortcutsPassThrough() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: escape))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: escape))
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: escape))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: Int64(kVK_ANSI_C)))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events == [.step(reverse: false), .cancel, .step(reverse: false), .cancel])
    }

    @Test func cancellationDropsQueuedReleaseAndStopRejectsOldTap() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        await drain()
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        shortcut.cancel()
        shortcut.cancel()
        await drain()
        #expect(fixture.events == [.step(reverse: false), .cancel])
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        shortcut.stop()
        #expect(shortcut.start())
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        let replacement = try #require(fixture.taps.last)
        #expect(replacement.consume(.keyDown, flags: [.maskCommand, .maskShift], keyCode: tab))
        await drain()
        shortcut.stop()
        #expect(fixture.events == [.step(reverse: false), .cancel, .step(reverse: true), .cancel])
    }

    @Test func missingCommandReleaseCancelsWithoutReadingTheNextKey() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        func unexpectedRead() -> Int64 {
            Issue.record("Read the first key typed after Command was released")
            return 0
        }
        let consumed = tap.consume(.keyDown, flags: [], keyCode: unexpectedRead())
        #expect(!consumed)
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events == [.step(reverse: false), .cancel])
    }

    @Test func disableCancelsAndFailureLeavesCommandTabToMacOS() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        tap.disabled { true }
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        await drain()
        tap.disabled { false }
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        await drain()
        #expect(fixture.events == [.step(reverse: false), .cancel, .step(reverse: false), .cancel])
        #expect(shortcut.start())
        #expect(fixture.taps.count == 2)
    }

    @Test func teardownCancelsAndStopsCapture() async throws {
        let fixture = Fixture()
        var shortcut: CommandTabShortcut? = fixture.makeShortcut()
        #expect(shortcut?.start() == true)
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        await drain()
        shortcut = nil
        #expect(!tap.isRunning)
        #expect(fixture.events == [.step(reverse: false), .cancel])
    }
}

extension CommandTabShortcutTests {
    @Test func heldArrowsReachTheVisiblePickerAndReleaseStillCommits() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        await drain()
        shortcut.beginBrowsing()
        for arrow in [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow] {
            let flags: CGEventFlags = [.maskCommand, .maskNumericPad, .maskSecondaryFn]
            #expect(!tap.consume(.keyDown, flags: flags, keyCode: Int64(arrow)))
            #expect(!tap.consume(.keyUp, flags: flags, keyCode: Int64(arrow)))
        }
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events == [.step(reverse: false), .release])
    }
}

/// A release reaches the main actor late. Its input boundary must stay at
/// the release itself, so the app can see typing and clicks after it.
extension CommandTabShortcutTests {
    private static let second: UInt64 = 1_000_000_000

    @Test func releaseKeepsItsOwnEventTimeAfterASlowMainActor() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        try #require(shortcut.start())
        let tap = try #require(fixture.taps.last)
        fixture.setClock(5 * Self.second)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, timestamp: 4 * Self.second))
        // The tap receives the release 10 ms after it happened.
        let released = 5 * Self.second - 10_000_000
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0, timestamp: released))
        // Inventory or dispatch holds the main actor well past the age limit.
        fixture.setClock(9 * Self.second)
        await drain()
        #expect(fixture.events == [.step(reverse: false), .release])
        #expect(fixture.since == [nil, TimeInterval(released) / 1e9])
        #expect(shortcut.releaseInputSince == nil)
    }

}
