import Foundation
import BetterTileTestSupport
import Testing
@testable import BetterTileCore

struct FocusHaloSettingTests {
    private func storedValue(_ configuration: BetterTileConfiguration) throws -> String? {
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        return object["focusHalo"] as? String
    }

    /// A configuration saved before this setting existed gets the default.
    @Test func missingKeyDecodesAsAfterActions() throws {
        let legacy = try ConfigurationStore.decode(Data(#"{"schemaVersion":12,"showDockIcon":true}"#.utf8))
        #expect(legacy.focusHalo == .afterActions)
        #expect(legacy.showDockIcon)
        let older = try ConfigurationStore.decode(Data(#"{"schemaVersion":11}"#.utf8))
        #expect(older.focusHalo == .afterActions)
    }

}

struct FocusHaloPolicyTests {
    private let a = WindowID(rawValue: "a")
    private let b = WindowID(rawValue: "b")
    private let start = ManualClock().now
    private let frame = BTRect(x: 100, y: 100, width: 800, height: 600)

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(milliseconds)) }

    @Test(arguments: [false, true])
    func aClosingWindowRetiresOnlyItsOwnActionAndHeldFocus(peer: Bool) {
        var policy = FocusHaloPolicy(mode: .everyFocusChange)
        policy.actionBegan(.keyboardShortcut, windowID: a, now: at(0))
        policy.windowBecameUnavailable(peer ? b : a)
        #expect(policy.awaitsActionResult(now: at(10)) == peer)
        _ = policy.focusChanged(to: a, frame: frame, isDragging: true, now: at(20))
        #expect(policy.holdsFocusChange)
        policy.windowBecameUnavailable(peer ? b : a)
        #expect(policy.holdsFocusChange == peer)
        #expect(policy.lastFocusedWindowID == (peer ? a : nil))
    }

    @Test func failedOrLateActionPlaysNothing() {
        var policy = FocusHaloPolicy()
        policy.actionBegan(.keyboardShortcut, now: at(0))
        #expect(policy.actionFinished(succeeded: false, focusedWindowID: a, isDragging: false, now: at(10)) == .none)
        policy.actionBegan(.keyboardShortcut, now: at(0))
        #expect(!policy.awaitsActionResult(now: at(2_000)))
        #expect(policy.actionFinished(succeeded: true, focusedWindowID: a, isDragging: false, now: at(2_000)) == .none)
    }

    @Test func wheelTargetWaitsForNativeFocus() {
        var policy = FocusHaloPolicy()
        policy.actionBegan(.layoutWheel, windowID: b, now: at(0))
        #expect(policy.actionFinished(succeeded: true, focusedWindowID: a, isDragging: false, now: at(10)) == .none)
        #expect(policy.wantsFocusChanges(now: at(20)))
        #expect(policy.focusChanged(to: b, isDragging: false, now: at(50)) == .show(b, .layoutWheel))
        #expect(!policy.wantsFocusChanges(now: at(60)))
    }

    @Test func everyFocusChangePlaysOncePerNewWindow() {
        var policy = FocusHaloPolicy(mode: .everyFocusChange)
        #expect(policy.wantsFocusChanges(now: at(0)))
        #expect(policy.focusChanged(to: a, isDragging: false, now: at(0)) == .show(a, .focusChange))
        // Focus that returns to the same window plays nothing.
        #expect(policy.focusChanged(to: a, isDragging: false, now: at(10)) == .none)
        #expect(policy.focusChanged(to: b, isDragging: false, now: at(20)) == .show(b, .focusChange))
        #expect(policy.focusChanged(to: a, isDragging: false, now: at(30)) == .show(a, .focusChange))
    }

}

