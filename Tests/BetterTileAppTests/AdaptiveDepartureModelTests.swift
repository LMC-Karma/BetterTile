import AppKit
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileCore

private func window(_ id: String, pid: Int32, x: Double, width: Double = 500, display: DisplayID,
                    minimumWidth: Double = 120) -> WindowSnapshot {
    WindowSnapshot(id: WindowID(rawValue: id), processIdentifier: pid, bundleIdentifier: "com.example.\(id)",
                   frame: BTRect(x: x, y: 0, width: width, height: 800), displayID: display,
                   constraints: WindowConstraints(minimumSize: BTSize(width: minimumWidth, height: 80), minimumSizeSource: .hint))
}

enum AdaptiveDeparture: String, CaseIterable, Sendable {
    /// Closed, and macOS sends a destroyed event for it.
    case closedWithEvent
    /// Closed, but no destroyed event arrives (the window just disappears).
    case closedWithoutEvent
    /// Closed, but the app keeps the window alive off screen: macOS still
    /// reports it on this desktop.
    case closedButStillOnDesktop
    /// Moved to another desktop while the user stays here.
    case movedToOtherDesktop
    /// The user takes the window along to another desktop, then comes back.
    case takenAlongThenReturn
    /// Closed with an event, and a desktop-change notification arrives right
    /// away (macOS can switch desktops when focus moves to the app's window
    /// on another desktop, or post the notification on app activation).
    case closedThenSpaceNotification

    /// Measured on the fixture clock: 0.12 s with a destroyed event, about
    /// 0.45 s after the notification, about 0.9 s for an inferred absence,
    /// about 1.1 s after a return. A window that macOS still reports on this
    /// desktop waits out the longer membership budget, about 1.6 s.
    var fillDeadline: Duration {
        self == .closedButStillOnDesktop ? .seconds(2) : .milliseconds(1_500)
    }
}

/// Two Adaptive halves; one window leaves. The other fills the work area on
/// its own, without Repair Layout or another user action.
@Test(.appTestApplication, arguments: AdaptiveDeparture.allCases) @MainActor
func adaptiveFillsTheSpaceWhenAWindowLeaves(_ departure: AdaptiveDeparture) async throws {
    let (system, model) = try await makeTwoPaneAdaptiveFixture()
    defer { model.shutdown() }
    let d = system.mainDisplay.id
    let a = NativeSpaceID(rawValue: 1), b = NativeSpaceID(rawValue: 2)
    let leaving = try #require(system.windows.first { $0.id == right })

    switch departure {
    case .closedWithEvent:
        system.windows.removeAll { $0.id == right }
        system.desktopObservation?.windowMembership[right] = nil
        system.eventHandler?(WindowSystemEvent(kind: .destroyed, windowID: right, processIdentifier: 42))
    case .closedThenSpaceNotification:
        system.windows.removeAll { $0.id == right }
        system.desktopObservation?.windowMembership[right] = nil
        system.eventHandler?(WindowSystemEvent(kind: .destroyed, windowID: right, processIdentifier: 42))
        model.beginActiveSpaceStabilization()
    case .closedWithoutEvent:
        system.windows.removeAll { $0.id == right }
        system.desktopObservation?.windowMembership[right] = nil
        system.eventHandler?(WindowSystemEvent(kind: .focused, windowID: left, processIdentifier: 41))
    case .closedButStillOnDesktop:
        system.windows.removeAll { $0.id == right }
        system.eventHandler?(WindowSystemEvent(kind: .focused, windowID: left, processIdentifier: 41))
    case .movedToOtherDesktop:
        system.windows.removeAll { $0.id == right }
        system.desktopObservation?.windowMembership[right] = [b]
        system.eventHandler?(WindowSystemEvent(kind: .focused, windowID: left, processIdentifier: 41))
    case .takenAlongThenReturn:
        system.desktopObservation?.windowMembership[right] = [b]
        system.desktopObservation?.currentSpaceByDisplay[d] = b
        let remaining = try #require(system.windows.first { $0.id == left })
        system.windows = [leaving]
        system.focusedID = right
        model.beginActiveSpaceStabilization()
        try #require(await system.waitFor { !model.isStabilizingSpace })
        await system.advance(by: .milliseconds(500))
        system.desktopObservation?.currentSpaceByDisplay[d] = a
        system.windows = [remaining]
        system.focusedID = left
        model.beginActiveSpaceStabilization()
        try #require(await system.waitFor { !model.isStabilizingSpace })
    }
    let filled = await system.waitFor(timeout: departure.fillDeadline) {
        system.windows.first { $0.id == left }?.frame == system.mainDisplay.visibleFrame
    }
    #expect(filled, "\(departure): Left stayed at \(String(describing: system.windows.first { $0.id == left }?.frame))")
    if departure == .closedButStillOnDesktop {
        // The window server keeps the closed window, but not on screen, so
        // only its desktop membership remains.
        #expect(!system.unreadOnScreenWindowIDs.contains(right))
        #expect(system.desktopObservation?.exclusiveWindowIDs(on: d).contains(right) == true)
    }
}

private let left = WindowID(rawValue: "Left"), right = WindowID(rawValue: "Right")

/// Two Adaptive halves, Left and Right, on desktop 1 of desktops 1 and 2.
@MainActor
private func makeTwoPaneAdaptiveFixture() async throws -> (FakeAppWindowSystem, BetterTileModel) {
    _ = NSApplication.shared
    let system = makeManualWindowSystem()
    let d = system.mainDisplay.id
    let a = NativeSpaceID(rawValue: 1), b = NativeSpaceID(rawValue: 2)
    system.windows = [window("Left", pid: 41, x: 0, display: d), window("Right", pid: 42, x: 500, display: d)]
    system.desktopObservation = NativeDesktopObservation(
        currentSpaceByDisplay: [d: a], knownSpacesByDisplay: [d: [a, b]],
        windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, [a]) }))
    let model = makeModel(system: system)
    model.configuration.singleWindowPlacement = .maximize
    system.focusedID = left
    model.setActiveMode(.bento)
    try #require(await system.waitFor { model.activeMode(for: d) == .bento })
    await system.advance(by: .milliseconds(500))
    try #require(system.windows.first { $0.id == left }?.frame != system.mainDisplay.visibleFrame,
                 "The fixture must start with two panes")
    return (system, model)
}

@MainActor
private func storedSession(_ model: BetterTileModel, _ display: DisplayID) throws -> LayoutSession {
    let store = Mirror(reflecting: model).children.first { $0.label?.hasSuffix("sessionStore") == true }?.value as? LayoutSessionStore
    return try #require(store?.session(for: display))
}

/// Accessibility briefly omits a live window, as when its application returns
/// no window or a quick `cannotComplete` that starts no hold. The window server
/// still shows it on screen and on this desktop. Through more ordinary sweeps
/// than any absence budget, the window keeps its pane, nothing moves, and when
/// it is readable again the layout is unchanged.
@Test(.appTestApplication) @MainActor
func aVisibleWindowThatAccessibilityOmitsKeepsItsAdaptivePane() async throws {
    let (system, model) = try await makeTwoPaneAdaptiveFixture()
    defer { model.shutdown() }
    let d = system.mainDisplay.id
    let frames = system.windows.map(\.frame)
    let tree = try storedSession(model, d).bentoState
    let writes = system.frameWriteCounts
    try #require(tree.root?.windowIDs.count == 2)

    system.offscreenWindowIDs = [right]
    system.omittedButOnScreenWindowIDs = [right]
    let sweeps = system.completeSweepCount
    for _ in 0..<8 {
        model.handleApplicationTopologyChange()
        await system.advance(by: .milliseconds(400))
    }
    let budget = try storedSession(model, d).presence.toleratedMembershipOnlyAbsences
    try #require(system.completeSweepCount - sweeps > budget + 1,
                 "The omission must last more than the membership budget of ordinary sweeps")
    #expect(system.unreadOnScreenWindowIDs.contains(right))
    #expect(try storedSession(model, d).bentoState == tree, "the omitted window keeps its pane and ratios")
    #expect(system.windows.map(\.frame) == frames, "the neighbour must not fill the screen")

    system.offscreenWindowIDs.removeAll()
    system.omittedButOnScreenWindowIDs.removeAll()
    model.handleApplicationTopologyChange()
    await system.advance(by: .milliseconds(500))
    #expect(try storedSession(model, d).bentoState == tree)
    #expect(system.windows.map(\.frame) == frames)
    #expect(system.frameWriteCounts == writes, "no single-window placement and no relayout")
}

/// Accessibility omits Right while the window server shows it on screen, so
/// Right keeps its pane and has no absence tally. Then Right closes without a
/// destroyed event: its application keeps the window object off screen, so
/// Accessibility still omits it and the visible window set does not change.
/// The watchdog's complete sweep loses the on-screen evidence. The watchdog
/// must reconcile again, so the ordinary confirmation budget starts and Left
/// fills. Another complete read before the watchdog must not hide the loss.
@Test(.appTestApplication) @MainActor
func losingOnScreenEvidenceStartsTheAbsenceBudgetFromTheWatchdog() async throws {
    let (system, model) = try await makeTwoPaneAdaptiveFixture()
    defer { model.shutdown() }
    let d = system.mainDisplay.id
    system.offscreenWindowIDs = [right]
    system.omittedButOnScreenWindowIDs = [right]
    for _ in 0..<3 {
        model.handleApplicationTopologyChange()
        await system.advance(by: .milliseconds(400))
    }
    await system.advance(by: .seconds(2))
    try #require(system.unreadOnScreenWindowIDs.contains(right))
    try #require(try storedSession(model, d).bentoState.root?.windowIDs.count == 2)
    try #require(try storedSession(model, d).presence.pending.isEmpty, "protection leaves no absence tally")

    // Right closes; the application keeps it off screen. No event arrives.
    system.omittedButOnScreenWindowIDs.removeAll()
    try #require(system.desktopObservation?.exclusiveWindowIDs(on: d).contains(right) == true)
    // Another complete read updates the adapter's evidence first.
    _ = try system.visibleWindows()
    #expect(system.unreadOnScreenWindowIDs.isEmpty)
    model.watchdog()
    #expect(system.unreadOnScreenWindowIDs.isEmpty, "the watchdog's sweep has no on-screen evidence")
    // The watchdog reconciles at once: the ordinary budget starts, and Right
    // still has its pane.
    #expect(try storedSession(model, d).presence.pending[right] == 1)
    #expect(try storedSession(model, d).bentoState.root?.windowIDs.count == 2)

    // Repeated watchdog ticks must not leave Right protected without a tally.
    var filled = false
    for _ in 0..<6 where !filled {
        await system.advance(by: .milliseconds(400))
        model.watchdog()
        filled = system.windows.first { $0.id == left }?.frame == system.mainDisplay.visibleFrame
    }
    if !filled {
        filled = await system.waitFor(timeout: .seconds(2)) {
            system.windows.first { $0.id == left }?.frame == system.mainDisplay.visibleFrame
        }
    }
    #expect(filled, "Left stayed at \(String(describing: system.windows.first { $0.id == left }?.frame))")
    #expect(try storedSession(model, d).bentoState.root?.windowIDs == [left])
}

/// The user returns to the desktop, and Accessibility exposes Left before
/// Right. macOS still reports Right on this desktop, and events from Left make
/// sweeps frequent. Right keeps its pane through the minimum membership time,
/// however many sweeps run, and nothing moves when Right appears.
@Test(.appTestApplication) @MainActor
func aWindowExposedLateAfterAReturnKeepsItsPaneThroughFrequentSweeps() async throws {
    let (system, model) = try await makeTwoPaneAdaptiveFixture()
    defer { model.shutdown() }
    let d = system.mainDisplay.id
    let a = NativeSpaceID(rawValue: 1), b = NativeSpaceID(rawValue: 2)
    let tiled = system.windows
    let tree = try storedSession(model, d).bentoState

    system.desktopObservation?.currentSpaceByDisplay[d] = b
    system.windows = []
    model.beginActiveSpaceStabilization()
    try #require(await system.waitFor { !model.isStabilizingSpace })
    await system.advance(by: .milliseconds(200))

    system.desktopObservation?.currentSpaceByDisplay[d] = a
    system.windows = tiled.filter { $0.id == left }
    let writes = system.frameWriteCounts
    model.beginActiveSpaceStabilization()
    try #require(await system.waitFor { !model.isStabilizingSpace })
    let sweeps = system.completeSweepCount
    for _ in 0..<13 {
        system.eventHandler?(WindowSystemEvent(kind: .created, windowID: left, processIdentifier: 41))
        await system.advance(by: .milliseconds(90))
    }
    let budget = try storedSession(model, d).presence.toleratedMembershipOnlyAbsences
    try #require(system.completeSweepCount - sweeps > budget + 1,
                 "The partial return must last more than the membership budget of ordinary sweeps")
    #expect(system.frameWriteCounts == writes, "Left must not fill the screen")
    #expect(try storedSession(model, d).bentoState == tree)

    system.windows = tiled
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: right, processIdentifier: 42))
    await system.advance(by: .milliseconds(500))
    #expect(system.windows.map(\.frame) == tiled.map(\.frame))
    #expect(system.frameWriteCounts == writes)
    #expect(try storedSession(model, d).bentoState == tree)
}

/// BetterTile skips a held (unresponsive) application in its inventory, so the
/// held window is missing from every sweep while macOS still reports it on this
/// desktop. That is BetterTile's own choice, not evidence of a closure: the
/// window keeps its pane, and its neighbour does not fill the screen.
@Test(.appTestApplication) @MainActor
func aHeldApplicationKeepsItsAdaptivePane() async throws {
    let (system, model) = try await makeTwoPaneAdaptiveFixture()
    defer { model.shutdown() }
    let tiled = try #require(system.windows.first { $0.id == left }?.frame)

    system.applicationHoldDuration = 60
    system.unresponsiveProcessIDs = [42]
    for _ in 0..<8 {
        model.handleApplicationTopologyChange()
        await system.advance(by: .milliseconds(400))
    }
    try #require(system.applicationHoldsUntil[42] != nil, "The fixture must hold the application")
    #expect(system.windows.first { $0.id == left }?.frame == tiled,
            "A held window keeps its pane; its neighbour must not fill the screen")
}

