import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing
@testable import BetterTileMacOS

@MainActor
struct CommandTabShortcutTests {
    private final class Fixture {
        var trusted = true
        var canInstall = true
        var taps: [CommandTabTap] = []
        var events: [CommandTabShortcut.Event] = []

        @MainActor func makeShortcut() -> CommandTabShortcut {
            CommandTabShortcut(onEvent: { self.events.append($0) }, isTrusted: { self.trusted }) { tap in
                self.taps.append(tap)
                return self.canInstall
            }
        }
    }

    // Deliver all previously enqueued events without sleeping or posting input.
    private func drain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private let tab = Int64(kVK_Tab)
    private let escape = Int64(kVK_Escape)

    @Test func cancelledReadinessCannotSwallowTheFirstTabOrClaimItsRepeats() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        shortcut.canBegin = { [weak tap] in tap?.cancel(); return true }
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        shortcut.canBegin = { true }
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, repeating: true))
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events.isEmpty)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
    }

    @Test func busyMainActorLeavesTheChordWithMacOSWithoutALateStep() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(!pressWhileMainActorIsOccupied(tap))
        await drain()
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.keyDown, flags: [.maskCommand, .maskShift], keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events.isEmpty)
    }

    // Hold the main actor until the real tap path returns. The only deadline
    // is the production readiness budget. A late reply runs during drain().
    private func pressWhileMainActorIsOccupied(_ tap: CommandTabTap) -> Bool {
        let result = OSAllocatedUnfairLock(initialState: false)
        let finished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let consumed = tap.consume(.keyDown, flags: .maskCommand, keyCode: Int64(kVK_Tab))
            result.withLock { $0 = consumed }
            finished.signal()
        }
        finished.wait()
        return result.withLock { $0 }
    }

    @Test func onlyNewChordsAskForReadinessAndRefusalsSendNoEvents() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        var checks = 0
        shortcut.canBegin = { checks += 1; return checks > 1 }
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.keyDown, flags: [.maskCommand, .maskShift], keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(checks == 1 && fixture.events.isEmpty)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        for _ in 0..<20 { #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, repeating: true)) }
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(checks == 2 && fixture.events.count == 22 && fixture.events.last == .release)
    }

    @Test func trustLossGivesTheWholeChordBackToMacOS() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        fixture.trusted = false
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        fixture.trusted = true
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.keyDown, flags: [.maskCommand, .maskShift], keyCode: tab))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events.isEmpty)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        await drain()
        #expect(fixture.events == [.step(reverse: false)])
    }

    @Test(arguments: [Int64(kVK_ANSI_F), Int64(kVK_ANSI_Y)])
    func findHandsOffToTheEditorBeforeAppKitReceivesTheKey(_ code: Int64) async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        await drain()
        shortcut.beginBrowsing()
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: code))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events == [.step(reverse: false), .keyEquivalent])
    }

    @Test func trustAndInstallationGateCapture() throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        fixture.trusted = false
        #expect(!shortcut.start())
        #expect(fixture.taps.isEmpty)
        fixture.trusted = true
        fixture.canInstall = false
        #expect(!shortcut.start())
        let failed = try #require(fixture.taps.last)
        #expect(!failed.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        fixture.canInstall = true
        #expect(shortcut.start())
        #expect(shortcut.start())
        #expect(fixture.taps.count == 2)
        fixture.trusted = false
        #expect(!shortcut.start())
        #expect(fixture.taps.allSatisfy { !$0.isRunning })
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
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, repeating: true))
        #expect(!tap.consume(.flagsChanged, flags: .maskShift, keyCode: 0))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        #expect(fixture.events.isEmpty)
        await drain()
        #expect(fixture.events == [.step(reverse: false), .step(reverse: true), .step(reverse: false), .release])
    }

    @Test func repeatNeedsItsOwnCapturedPressEvenWhileCommandIsHeld() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        defer { shortcut.stop() }
        #expect(shortcut.start())
        let tap = try #require(fixture.taps.last)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: tab))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: tab))
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: tab, repeating: true))
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: escape))
        #expect(tap.consume(.keyDown, flags: [.maskCommand, .maskShift], keyCode: tab))
        // Escape is still down from the first gesture. Its repeat must not cancel the second.
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: escape, repeating: true))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: escape))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await drain()
        #expect(fixture.events == [.step(reverse: false), .cancel, .step(reverse: true), .release])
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

    @Test func reportsPermanentFailureEvenWhenTheShortcutIsIdle() async throws {
        let fixture = Fixture()
        let shortcut = fixture.makeShortcut()
        var failures = 0
        shortcut.onInterruption = { failures += 1 }
        try #require(shortcut.start())
        let tap = try #require(fixture.taps.last)
        tap.disabled { true }
        await drain()
        #expect(failures == 0)
        tap.disabled { false }
        await drain()
        #expect(failures == 1)
        #expect(shortcut.start())
        shortcut.stop()
        await drain()
        #expect(failures == 1)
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
