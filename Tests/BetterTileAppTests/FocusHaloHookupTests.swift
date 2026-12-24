import BetterTileCore
import BetterTileMacOS
import BetterTileTestSupport
import Testing
@testable import BetterTileApp

@MainActor final class RecordingHaloPresenter: FocusHaloPresenting {
    var showsInScreenRecordings = false
    private(set) var shown: [FocusHaloTarget] = []
    private(set) var cancelCount = 0
    private(set) var playingTarget: FocusHaloTarget?
    private(set) var offsets: [Double] = []
    func show(_ target: FocusHaloTarget, elapsed: Double = 0) {
        offsets.append(elapsed)
        playingTarget = target
        shown.append(target)
    }
    private(set) var prepared: FocusHaloTarget?
    func prepare(_ target: FocusHaloTarget) { prepared = target }
    func cancel() {
        playingTarget = nil
        prepared = nil
        cancelCount += 1
    }
}

/// A hookup with a fake focused window, clock and gesture state.
@MainActor private final class HaloHarness {
    let presenter = RecordingHaloPresenter()
    var now = ManualClock().now
    var focused: WindowSnapshot?
    var keyboardFocusConfirmed = true
    var windows: [WindowID: WindowSnapshot] = [:]
    var gestureActive = false
    var flying: WindowID?
    var attached: Int?
    var landed: (@MainActor () -> Void)?
    private(set) var focusReads = 0
    private(set) var keyboardFocusReads = 0
    private(set) var hookup: FocusHaloHookup!

    init(mode: FocusHaloMode) {
        hookup = FocusHaloHookup(mode: mode, presenter: presenter, environment: .init(
            now: { [unowned self] in now },
            focusedWindow: { [unowned self] in focusReads += 1; return focused },
            hasKeyboardFocus: { [unowned self] _ in
                keyboardFocusReads += 1
                return keyboardFocusConfirmed
            },
            snapshot: { [unowned self] in windows[$0] },
            isWindowGestureActive: { [unowned self] in gestureActive },
            windowNumber: { window in Int(window.id.rawValue.dropFirst()) },
            highlight: { [unowned self] window, number, play in
                guard flying == window.id else { return .stationary }
                attached = number
                landed = play
                return .moving
            },
            cancelMovingHalo: { [unowned self] in attached = nil }
        ))
    }

    func window(_ number: Int, x: Double = 100) -> WindowSnapshot {
        let window = WindowSnapshot(id: WindowID(rawValue: "w\(number)"), processIdentifier: 1,
                                    frame: BTRect(x: x, y: 80, width: 600, height: 400),
                                    displayID: DisplayID(rawValue: "d"))
        windows[window.id] = window
        return window
    }

    func advance(_ milliseconds: Int) { now = now.advanced(by: .milliseconds(milliseconds)) }
    var shownIDs: [String] { presenter.shown.map(\.windowID.rawValue) }
}

@MainActor struct FocusHaloHookupTests {
    @Test func shortcutPlaysOnTheMovedWindowWithItsFrameAndNumber() {
        let harness = HaloHarness(mode: .afterActions)
        let window = harness.window(7)
        harness.focused = window
        harness.hookup.actionBegan(.keyboardShortcut)
        harness.hookup.actionFinished(succeeded: true)
        #expect(harness.presenter.shown == [FocusHaloTarget(
            windowID: window.id, frame: window.frame, windowNumber: 7
        )])
    }

    @Test(arguments: ["shortcut", "direct", "observation", "activation", "release"])
    func unconfirmedFocusNeverAttachesAnEdgeOrFlashesAStationaryHalo(_ source: String) {
        let h = HaloHarness(mode: .everyFocusChange)
        let window = h.window(2)
        h.focused = window
        h.flying = window.id
        h.keyboardFocusConfirmed = false
        switch source {
        case "shortcut":
            h.hookup.actionBegan(.keyboardShortcut)
            h.hookup.actionFinished(succeeded: true)
        case "direct": h.hookup.showFocusHalo(on: window.id, reason: .windowSwitcher)
        case "activation": h.hookup.applicationActivated()
        case "release":
            h.keyboardFocusConfirmed = true
            h.gestureActive = true
            h.hookup.focusChanged(to: window)
            h.gestureActive = false
            h.keyboardFocusConfirmed = false
            h.hookup.gestureEnded()
        default: h.hookup.focusChanged(to: window)
        }
        #expect(h.landed == nil)
        #expect(h.shownIDs.isEmpty)
        if source != "release" {
            h.keyboardFocusConfirmed = true
            h.hookup.focusChanged(to: window)
            #expect(h.attached == 2)
        }
    }

    @Test(arguments: ["landed", "gesture", "focus", "owner", "new action", "cancel", "setting", "expired",
                      "activation", "unconfirmed landing", "unconfirmed observation", "unconfirmed activation"])
    func aFlyingWindowContinuesOneFadeOnVerifiedNativeFocusAtLanding(_ change: String) throws {
        let h = HaloHarness(mode: .afterActions)
        let window = h.window(2)
        h.focused = window
        h.flying = window.id
        h.hookup.actionBegan(.keyboardShortcut)
        h.hookup.actionFinished(succeeded: true)
        let play = try #require(h.landed)
        #expect(h.attached == 2)
        h.advance(280)
        #expect(h.shownIDs.isEmpty)
        h.focused = h.window(2, x: 270)
        switch change {
        case "landed":
            h.hookup.focusChanged(to: h.focused)
            #expect(h.attached == 2)
        case "expired": h.advance(700)
        case "activation":
            h.focused = h.window(3)
            h.hookup.applicationActivated()
            #expect(h.attached == nil)
        case "unconfirmed landing": h.keyboardFocusConfirmed = false
        case "unconfirmed observation", "unconfirmed activation":
            h.keyboardFocusConfirmed = false
            if change == "unconfirmed observation" { h.hookup.focusChanged(to: h.focused) }
            else { h.hookup.applicationActivated() }
            #expect(h.attached == nil)
            // Even if focus returns, the discarded landing callback must stay inert.
            h.keyboardFocusConfirmed = true
        case "gesture": h.gestureActive = true
        case "focus": h.focused = h.window(3)
        case "owner": h.focused?.processIdentifier = 8
        case "new action": h.hookup.actionBegan(.layoutWheel)
        case "cancel": h.hookup.cancel()
        case "setting": h.hookup.mode = .off
        default: break
        }
        play()
        play()
        if change == "landed" { #expect(h.presenter.offsets == [0.28]) }
        #expect(h.shownIDs == (change == "landed" ? ["w2"] : []))
        if change == "landed" { #expect(h.presenter.shown.first?.frame.minX == 270) }
    }

    @Test func offReadsNothingAndPlaysNothing() {
        let harness = HaloHarness(mode: .off)
        harness.focused = harness.window(1)
        harness.hookup.actionBegan(.keyboardShortcut)
        harness.hookup.actionFinished(succeeded: true)
        harness.hookup.applicationActivated()
        harness.hookup.focusChanged(to: harness.focused)
        harness.hookup.gestureEnded()
        harness.hookup.showFocusHalo(on: harness.focused!.id, reason: .keyboardShortcut)
        #expect(harness.presenter.shown.isEmpty)
        #expect(harness.focusReads == 0)
        #expect(harness.keyboardFocusReads == 0)
    }

    @Test func idleResultsAndActivationsReadNothingUnderAfterActions() {
        let harness = HaloHarness(mode: .afterActions)
        harness.focused = harness.window(1)
        // A drag snap result or an app switch with no action open.
        harness.hookup.actionFinished(succeeded: true)
        harness.hookup.applicationActivated()
        harness.hookup.focusChanged(to: harness.focused)
        harness.hookup.gestureEnded()
        #expect(harness.focusReads == 0)
        #expect(harness.keyboardFocusReads == 0)
        #expect(harness.presenter.shown.isEmpty)
    }

    @Test func tabSelectionWaitsForNativeFocus() {
        let harness = HaloHarness(mode: .afterActions)
        harness.focused = harness.window(1)
        let next = harness.window(2)
        harness.hookup.actionBegan(.keyboardShortcut)
        harness.hookup.actionFocuses(next.id)
        harness.hookup.actionFinished(succeeded: true)
        #expect(harness.presenter.shown.isEmpty)
        harness.advance(60)
        harness.focused = next
        harness.hookup.focusChanged(to: next)
        #expect(harness.shownIDs == ["w2"])
    }

    @Test func anExplicitFocusChangeRetiresThePreviousActionHighlight() {
        let h = HaloHarness(mode: .afterActions)
        h.focused = h.window(1)
        h.hookup.actionBegan(.keyboardShortcut)
        h.hookup.actionFinished(succeeded: true)
        #expect(h.presenter.playingTarget?.windowID == h.focused?.id)
        h.focused = h.window(2)
        h.hookup.focusChanged(to: h.focused)
        #expect(h.presenter.playingTarget == nil)
        #expect(h.shownIDs == ["w1"])
    }

    @Test func titleBarClickPlaysAtReleaseAndDragDoesNot() {
        let harness = HaloHarness(mode: .everyFocusChange)
        let window = harness.window(6)
        harness.gestureActive = true
        harness.hookup.focusChanged(to: window)
        #expect(harness.presenter.shown.isEmpty)
        harness.gestureActive = false
        harness.focused = window
        harness.hookup.gestureEnded()
        #expect(harness.shownIDs == ["w6"])

        let other = harness.window(8)
        harness.gestureActive = true
        harness.hookup.focusChanged(to: other)
        harness.gestureActive = false
        harness.focused = harness.window(8, x: 300)
        harness.hookup.gestureEnded()
        #expect(harness.shownIDs == ["w6"])
    }

}
