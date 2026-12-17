import AppKit
import BetterTileCore
@testable import BetterTileMacOS
import Testing
@testable import BetterTileApp

@MainActor private func settleHold(_ model: BetterTileModel, _ system: FakeAppWindowSystem) async throws {
    await system.advance(by: .seconds(2))
    try #require(await system.waitFor {
        !model.isHoldingDisplayChange && !model.hasPendingTabbedPlacement
            && model.windowEventTask == nil && model.settlementTasks.isEmpty
    })
}

@MainActor private func frame(_ id: WindowID, in system: FakeAppWindowSystem) throws -> BTRect {
    try #require(system.windows.first { $0.id == id }).frame
}

private func shifted(_ rect: BTRect, by dx: Double) -> BTRect {
    BTRect(x: rect.minX + dx, y: rect.minY, width: rect.size.width, height: rect.size.height)
}

// MARK: - Saved Layout Apply on a Manual desktop

enum ManualHoldChange: String, CaseIterable, Sendable {
    /// Nothing changes during the hold.
    case none
    /// The user moves a window that is not part of the Apply.
    case otherWindowMoved
    /// The user moves the Apply's own window.
    case appliedWindowMoved
    /// The display keeps its size but its global origin moves, as when another
    /// display becomes the main display. The window server keeps each window at
    /// its place on its display.
    case displayOriginMoved
    /// The display changes size.
    case displayResized
}

/// A display change interrupts a Saved Layout Apply on a Manual desktop.
/// Recovery after the hold restores only the Apply's own windows, keeps any
/// frame that changed during the hold, follows a moved display origin, and
/// writes nothing when the display's size changed.
@Test(.appTestApplication, arguments: ManualHoldChange.allCases) @MainActor
func manualApplyRecoveryRestoresOnlyItsWindowsAndKeepsNewerFrames(change: ManualHoldChange) async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let h = ApplyHarness(system: system)
    defer { h.close() }
    h.addWindow()
    h.addWindow("com.example.Other", id: "other", pid: 44)
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.setActiveMode(.manual)
    await system.advance(by: .seconds(1))
    let window = WindowID(rawValue: "window"), other = WindowID(rawValue: "other")
    let original = try frame(window, in: system)
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    applier.application = h.applier.application
    let writesBefore = system.frameWriteCounts
    var interrupted = false
    system.onWindowSnapshots = {
        guard !interrupted, system.frameWriteCounts != writesBefore else { return }
        interrupted = true
        model.handleDisplayChange(.displayReconfigurationBegan)
    }
    _ = await system.drive { await applier.apply(h.document(mode: .bento)) }
    try #require(interrupted)
    system.onWindowSnapshots = nil
    try #require(!(try frame(window, in: system)).approximatelyEquals(original, tolerance: 2))

    let moved = BTRect(x: 600, y: 400, width: 300, height: 250)
    let dx = 1000.0
    let index = { (id: WindowID) in system.windows.firstIndex { $0.id == id }! }
    switch change {
    case .none: break
    case .otherWindowMoved: system.windows[index(other)].frame = moved
    case .appliedWindowMoved: system.windows[index(window)].frame = moved
    case .displayOriginMoved:
        let display = system.mainDisplay
        system.availableDisplays = [DisplaySnapshot(id: display.id, frame: shifted(display.frame, by: dx),
            visibleFrame: shifted(display.visibleFrame, by: dx), isMain: true)]
        for i in system.windows.indices { system.windows[i].frame = shifted(system.windows[i].frame, by: dx) }
    case .displayResized:
        let display = system.mainDisplay
        let smaller = BTRect(x: 0, y: 0, width: 800, height: 700)
        system.availableDisplays = [DisplaySnapshot(id: display.id, frame: smaller, visibleFrame: smaller, isMain: true)]
    }
    let held = Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })
    let heldWrites = system.frameWriteCounts
    model.handleDisplayChange(.displayReconfigurationEnded)
    try await settleHold(model, system)

    #expect(system.frameWriteCounts[other, default: 0] == heldWrites[other, default: 0],
            "A window outside the Apply was written after the hold")
    #expect(try frame(other, in: system) == held[other])
    let recovered = try frame(window, in: system)
    switch change {
    case .none, .otherWindowMoved:
        #expect(recovered.approximatelyEquals(original, tolerance: 2), "The Apply's window is at \(recovered)")
    case .appliedWindowMoved:
        #expect(recovered == moved, "A move made during the hold was undone")
        #expect(system.frameWriteCounts[window, default: 0] == heldWrites[window, default: 0])
    case .displayOriginMoved:
        #expect(recovered.approximatelyEquals(shifted(original, by: dx), tolerance: 2),
                "The Apply's window is at \(recovered), not at its place on the moved display")
    case .displayResized:
        #expect(system.frameWriteCounts[window, default: 0] == heldWrites[window, default: 0],
                "Recovery wrote an absolute frame on a display that changed size")
        #expect(recovered == held[window])
    }
    #expect(try sessionStore(of: model).session(for: system.mainDisplay.id)?.automaticWritesSuspended == false)
}

/// An explicit Apply on a Manual desktop pulls a window in from another
/// display. A display change interrupts the Apply. Recovery must not write that
/// window's old frame from the other display onto the target display. The
/// window stays at its Apply frame.
@Test(.appTestApplication) @MainActor
func manualApplyRecoveryDoesNotWriteAWindowPulledFromAnotherDisplay() async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let h = ApplyHarness(system: system)
    defer { h.close() }
    let source = DisplaySnapshot(id: .init(rawValue: "source"),
        frame: .init(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: .init(x: 1000, y: 0, width: 1000, height: 800), isMain: false)
    system.availableDisplays.append(source)
    system.desktopObservation?.currentSpaceByDisplay[source.id] = h.space(2)
    let pulled = WindowID(rawValue: "pulled")
    let original = BTRect(x: 1100, y: 100, width: 400, height: 300)
    system.windows = [.init(id: pulled, processIdentifier: 42, bundleIdentifier: "com.example.Editor",
        frame: original, displayID: source.id)]
    system.desktopObservation?.windowMembership[pulled] = [h.space(2)]
    system.onFrameWrite = { _, frame in
        system.desktopObservation?.windowMembership[pulled] = [frame.midX >= 1000 ? h.space(2) : h.space(1)]
    }
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.setActiveMode(.manual)
    await system.advance(by: .seconds(1))
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    applier.application = h.applier.application
    let writesBefore = system.frameWriteCounts
    var interrupted = false
    system.onWindowSnapshots = {
        guard !interrupted, system.frameWriteCounts != writesBefore else { return }
        interrupted = true
        model.handleDisplayChange(.displayReconfigurationBegan)
    }
    _ = await system.drive { await applier.apply(h.document(mode: .bento), displayID: system.mainDisplay.id) }
    try #require(interrupted)
    system.onWindowSnapshots = nil
    let applied = try frame(pulled, in: system)
    try #require(system.windows[0].displayID == system.mainDisplay.id)
    try #require(!applied.approximatelyEquals(original, tolerance: 2))
    let heldWrites = system.frameWriteCounts
    model.handleDisplayChange(.displayReconfigurationEnded)
    try await settleHold(model, system)
    #expect(system.frameWriteCounts[pulled, default: 0] == heldWrites[pulled, default: 0],
            "Recovery wrote the pulled window after the hold")
    let final = try frame(pulled, in: system)
    #expect(final == applied, "The pulled window is at \(final), not at its Apply frame \(applied)")
    #expect(try sessionStore(of: model).session(for: system.mainDisplay.id)?.automaticWritesSuspended == false)
}

// MARK: - Native linked resizing

@MainActor private final class LinkedResizeFixture {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let model: BetterTileModel
    let controller: LinkedResizeController
    let source: WindowID
    let peer = WindowID(rawValue: "peer")
    let peerFrame = BTRect(x: 500, y: 0, width: 500, height: 800)

    init() throws {
        source = system.windows[0].id
        system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
        system.windows.append(.init(id: peer, processIdentifier: 43, bundleIdentifier: "com.example.Peer",
            frame: peerFrame, displayID: system.mainDisplay.id))
        system.focusedID = source
        model = makeModel(system: system)
        model.setActiveMode(.manual)
        controller = try #require(Mirror(reflecting: model).children.first {
            $0.label?.hasSuffix("linkedResize") == true
        }?.value as? LinkedResizeController)
        var configuration = model.configuration
        configuration.linkedResizeEnabled = true
        controller.configuration = configuration
        controller.setUsesSharedGestureEvents(true)
    }

    func send(_ kind: GlobalGestureEventKind, _ timestamp: UInt64) {
        controller.handleSharedGestureEvent(GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400),
            button: 0, modifiers: [], timestamp: timestamp))
    }

    /// Presses on the shared edge and widens the source natively.
    func resizeSource(to width: Double, timestamp: UInt64) {
        system.windows[0].frame.size.width = width
        send(.leftMouseDragged, timestamp)
    }
}

/// A drag sample queues a neighbour update for the next display tick. A hold
/// that starts before that tick stops the gesture: the tick, the release and
/// the rest of the drag write nothing. Without a hold, the tick moves the
/// neighbour as usual.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func nativeLinkedResizeWritesNothingAfterAHoldStartsBeforeItsTick(held: Bool) async throws {
    let f = try LinkedResizeFixture()
    defer { f.model.shutdown() }
    f.send(.leftMouseDown, 1)
    f.send(.leftMouseDragged, 2)
    f.controller.displayTick()
    f.resizeSource(to: 600, timestamp: 3)
    if held { f.model.handleDisplayChange(.displayReconfigurationBegan) }
    f.controller.displayTick()
    guard held else {
        #expect(try frame(f.peer, in: f.system) == BTRect(x: 600, y: 0, width: 400, height: 800))
        f.send(.leftMouseUp, 4)
        return
    }
    #expect(f.system.frameWriteCounts[f.peer] == nil, "The queued tick moved the neighbour during the hold")
    f.resizeSource(to: 650, timestamp: 4)
    f.controller.displayTick()
    f.send(.leftMouseUp, 5)
    await f.system.advance(by: .seconds(1))
    #expect(f.system.frameWriteCounts[f.peer] == nil, "The interrupted drag moved the neighbour during the hold")
    f.model.handleDisplayChange(.displayReconfigurationEnded)
    try await settleHold(f.model, f.system)
    #expect(try frame(f.peer, in: f.system) == f.peerFrame)
}

/// An application ignored the last neighbour write. A hold starts before the
/// release, so the release must not resend that frame.
@Test(.appTestApplication) @MainActor
func nativeLinkedResizeReleaseDoesNotResendDuringAHold() async throws {
    let f = try LinkedResizeFixture()
    defer { f.model.shutdown() }
    f.send(.leftMouseDown, 1)
    f.send(.leftMouseDragged, 2)
    f.controller.displayTick()
    f.system.ignoredFrameWriteWindowIDs = [f.peer]
    f.resizeSource(to: 600, timestamp: 3)
    f.controller.displayTick()
    try #require(f.system.frameWriteCounts[f.peer] == 1)
    try #require(try frame(f.peer, in: f.system) == f.peerFrame)
    f.system.ignoredFrameWriteWindowIDs = []
    f.model.handleDisplayChange(.displayReconfigurationBegan)
    f.send(.leftMouseUp, 4)
    await f.system.advance(by: .seconds(1))
    #expect(f.system.frameWriteCounts[f.peer] == 1, "Release resent the neighbour frame during the hold")
    f.model.handleDisplayChange(.displayReconfigurationEnded)
    try await settleHold(f.model, f.system)
    #expect(f.system.frameWriteCounts[f.peer] == 1)
}

/// A resize that the user starts during a hold is a new explicit action. It
/// links its neighbour as usual.
@Test(.appTestApplication) @MainActor
func aNativeLinkedResizeStartedDuringAHoldStillLinks() async throws {
    let f = try LinkedResizeFixture()
    defer { f.model.shutdown() }
    f.model.handleDisplayChange(.displayReconfigurationBegan)
    f.send(.leftMouseDown, 1)
    f.send(.leftMouseDragged, 2)
    f.controller.displayTick()
    f.resizeSource(to: 600, timestamp: 3)
    f.controller.displayTick()
    #expect(try frame(f.peer, in: f.system) == BTRect(x: 600, y: 0, width: 400, height: 800))
    f.send(.leftMouseUp, 4)
    f.model.handleDisplayChange(.displayReconfigurationEnded)
    try await settleHold(f.model, f.system)
    #expect(try frame(f.peer, in: f.system) == BTRect(x: 600, y: 0, width: 400, height: 800))
}

// MARK: - Tabbed exit in progress

enum ExplicitActionDuringExit: String, CaseIterable, Sendable {
    case keyboardSnap, refusedDrag, newerModeChoice
}

/// A mode exit from Tabbed waits for a pending placement. An explicit action
/// in that time does not cancel the exit; only a newer mode choice replaces it.
@Test(.appTestApplication, arguments: ExplicitActionDuringExit.allCases) @MainActor
func onlyANewerModeChoiceCancelsATabbedExitInProgress(action: ExplicitActionDuringExit) async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    system.windows.append(.init(id: .init(rawValue: "peer"), processIdentifier: 43, bundleIdentifier: "com.example.Peer",
        frame: BTRect(x: 300, y: 200, width: 600, height: 400), displayID: system.mainDisplay.id))
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.tabbedClock = system.clock
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { !model.hasPendingTabbedPlacement })
    model.performTabbed(.preset(.columns))
    model.setActiveMode(.manual)
    switch action {
    case .keyboardSnap: model.perform(.leftHalf)
    case .refusedDrag:
        #expect(!model.beginBentoDrag(displayID: system.mainDisplay.id, sourceID: system.windows[0].id))
    case .newerModeChoice: model.setActiveMode(.bento)
    }
    await system.advance(by: .seconds(1))
    try #require(await system.waitFor { !model.hasPendingTabbedPlacement && model.windowEventTask == nil })
    #expect(model.activeMode(for: system.mainDisplay.id) == (action == .newerModeChoice ? .bento : .manual))
}

// MARK: - Tabbed tab drag

/// A hold interrupts a Tabbed tab drag. After the hold the tab is back in its
/// group, the desktop keeps its automatic placement, and tabs can be dragged
/// again.
@Test(.appTestApplication) @MainActor
func aTabbedTabDragInterruptedByAHoldReturnsTheTabAndAllowsTabDrags() async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    system.windows.append(.init(id: .init(rawValue: "peer"), processIdentifier: 43, bundleIdentifier: "com.example.Peer",
        frame: BTRect(x: 300, y: 200, width: 600, height: 400), displayID: system.mainDisplay.id))
    // Keep the test's own tab bar panels off every real screen.
    system.availableDisplays[0].frame.origin.x = 12000
    system.availableDisplays[0].visibleFrame.origin.x = 12000
    for index in system.windows.indices { system.windows[index].frame.origin.x += 12000 }
    let store = ConfigurationStore(fileURL: URL(filePath: "/private/tmp/BetterTileAppTests-\(UUID().uuidString)/configuration.json"))
    let model = makeOffscreenModel(store: store, system: system, startRuntime: false, presentsTabbedChrome: true)
    system.installWindowEventClock(in: model)
    model.primaryButtonIsPressed = { false }
    model.displayChangeScreenIsLocked = { false }
    defer { model.shutdown() }
    model.tabbedClock = system.clock
    let display = system.mainDisplay.id
    let overlays = { @MainActor in
        try #require(Mirror(reflecting: model).children.first {
            $0.label?.hasSuffix("tabbedOverlays") == true
        }?.value as? [DisplayID: TabbedOverlayController])
    }
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { !model.hasPendingTabbedPlacement })
    model.performTabbed(.preset(.columns, grouping: .distributeWindows))
    try #require(await system.waitFor { !model.hasPendingTabbedPlacement && model.windowEventTask == nil })
    try #require(await system.waitFor { (try? overlays()[display]?.acceptsTabDrags) == true })
    let state = try #require(model.activeTabbedState)
    let source = try #require(state.panes.first?.selected)
    let index = try #require(system.windows.firstIndex { $0.id == source })
    let placed = system.windows[index].frame
    try #require(model.beginBentoDrag(displayID: display, sourceID: source))
    try #require(try overlays()[display]?.acceptsTabDrags == false)
    system.windows[index].frame.origin.x += 120
    let writes = system.frameWriteCounts
    model.handleDisplayChange(.displayReconfigurationBegan)
    model.finishBentoDrag(displayID: display, sourceID: source, end: .restore)
    await system.advance(by: .seconds(1))
    #expect(system.frameWriteCounts == writes)
    model.handleDisplayChange(.displayReconfigurationEnded)
    try await settleHold(model, system)
    #expect(model.activeTabbedState?.windowIDs == state.windowIDs)
    #expect(model.activeTabbedState?.panes.map(\.tabs) == state.panes.map(\.tabs))
    #expect(try sessionStore(of: model).session(for: display)?.automaticWritesSuspended == false)
    #expect(system.windows[index].frame.approximatelyEquals(placed, tolerance: 2))
    #expect(await system.waitFor { (try? overlays()[display]?.acceptsTabDrags) == true },
            "Tab drags stayed disabled after the hold")
}

// MARK: - Presses the shared event tap queued before a hold

private final class InjectedTapWorker: GestureEventTapWorking {
    func start() -> Bool { true }
    func stop() {}
}

/// Holds the forwarding closure of the tap generation that is running now.
private final class InjectedTapDelivery: @unchecked Sendable {
    var handler: (@Sendable (GestureEventTapMessage) -> Void)?
    /// Each tap start makes one worker.
    var workers = 0
}

@MainActor private final class SharedTapFixture {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let delivery = InjectedTapDelivery()
    let monitor: SharedGestureEventMonitor
    let model: BetterTileModel
    let controller: LinkedResizeController
    let peer = WindowID(rawValue: "peer")

    init() throws {
        system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
        system.windows.append(.init(id: peer, processIdentifier: 43, bundleIdentifier: "com.example.Peer",
            frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: system.mainDisplay.id))
        system.focusedID = system.windows[0].id
        let delivery = delivery
        monitor = SharedGestureEventMonitor(disabled: false, makeWorker: { handler in
            delivery.handler = handler
            delivery.workers += 1
            return InjectedTapWorker()
        })
        model = makeModel(system: system, gestureEvents: monitor)
        model.setActiveMode(.manual)
        controller = try #require(Mirror(reflecting: model).children.first {
            $0.label?.hasSuffix("linkedResize") == true
        }?.value as? LinkedResizeController)
        var configuration = model.configuration
        configuration.linkedResizeEnabled = true
        controller.configuration = configuration
        try #require(monitor.start())
        controller.setUsesSharedGestureEvents(true)
    }

    /// The tap worker forwards an event. Production code queues its delivery
    /// on the main queue under the tap generation that is running now.
    func deliver(_ kind: GlobalGestureEventKind, _ timestamp: UInt64) {
        delivery.handler?(.event(GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400),
            button: 0, modifiers: [], timestamp: timestamp)))
    }

    func drain() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        for _ in 0..<20 { await Task.yield() }
    }

    var hasOverride: Bool {
        (Mirror(reflecting: model).children.first { $0.label?.hasSuffix("displayChangeUserOverrides") == true }?
            .value as? Set<DisplayID>)?.contains(system.mainDisplay.id) == true
    }

    /// Widens the source by `delta` with the drag that follows a press.
    func drag(by delta: Double, from timestamp: UInt64) async {
        deliver(.leftMouseDragged, timestamp)
        await drain()
        controller.displayTick()
        system.windows[0].frame.size.width += delta
        deliver(.leftMouseDragged, timestamp + 1)
        await drain()
        controller.displayTick()
    }
}

/// A press reached the shared event tap before a display hold, but its main
/// queue delivery runs after the hold starts. It must not start a resize,
/// grant an override or move the neighbour. A new press during the hold links
/// as usual, and the tap keeps delivering presses after the hold.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func aSharedTapPressQueuedBeforeAHoldDoesNotStartLinkedResizing(newPress: Bool) async throws {
    let f = try SharedTapFixture()
    defer { f.model.shutdown() }
    f.deliver(.leftMouseDown, 1)
    f.model.handleDisplayChange(.displayReconfigurationBegan)
    await f.drain()
    if newPress {
        f.deliver(.leftMouseDown, 2)
        await f.drain()
    }
    await f.drag(by: 100, from: 3)
    #expect(f.model.isHoldingDisplayChange)
    if newPress {
        #expect(f.hasOverride)
        #expect(try frame(f.peer, in: f.system) == BTRect(x: 600, y: 0, width: 400, height: 800))
    } else {
        #expect(!f.hasOverride, "The queued press granted a display override")
        #expect(f.system.frameWriteCounts[f.peer] == nil, "The queued press moved the neighbour during the hold")
    }
    f.deliver(.leftMouseUp, 5)
    await f.drain()

    f.model.handleDisplayChange(.displayReconfigurationEnded)
    try await settleHold(f.model, f.system)
    let edge = try frame(f.peer, in: f.system).minX
    f.system.windows[0].frame.size.width = edge
    f.deliver(.leftMouseDown, 6)
    await f.drain()
    await f.drag(by: 50, from: 7)
    f.deliver(.leftMouseUp, 9)
    await f.drain()
    #expect(try frame(f.peer, in: f.system).minX == edge + 50, "A press after the hold did not link")
}

/// A display event while the screen is locked starts the hold twice in one
/// main-actor turn. No event can reach the tap between those calls, so the tap
/// restarts only once.
@Test(.appTestApplication) @MainActor
func aDisplayEventWhileLockedRestartsTheEventTapOnce() async throws {
    let f = try SharedTapFixture()
    defer { f.model.shutdown() }
    let workers = f.delivery.workers
    f.model.displayChangeScreenIsLocked = { true }
    f.model.handleDisplayChange(.displayReconfigurationBegan)
    #expect(f.delivery.workers == workers + 1, "The tap restarted \(f.delivery.workers - workers) times")
    #expect(f.monitor.isUsingEventTap)
    f.model.displayChangeScreenIsLocked = { false }
}

/// While the screen is locked, a screen-parameter notification that leaves the
/// displays unchanged starts no display hold of its own. The lock hold it finds
/// is then the only hold start, so it still restarts the event tap once.
@Test(.appTestApplication) @MainActor
func aLockFoundByAnUnchangedScreenNotificationRestartsTheEventTapOnce() async throws {
    let f = try SharedTapFixture()
    defer { f.model.shutdown() }
    let workers = f.delivery.workers
    f.model.displayChangeScreenIsLocked = { true }
    f.model.handleDisplayChange(.screenParametersChanged)
    #expect(f.model.isHoldingDisplayChange)
    #expect(f.delivery.workers == workers + 1, "The tap restarted \(f.delivery.workers - workers) times")
    f.model.displayChangeScreenIsLocked = { false }
}

@Test(.appTestApplication, arguments: ["release", "idle", "newPress"]) @MainActor
func nativeLinkedResizeRefreshesTheInventoryOnlyOnRelease(ending: String) throws {
    let f = try LinkedResizeFixture()
    defer { f.model.shutdown() }
    f.send(.leftMouseDown, 1)
    f.send(.leftMouseDragged, 2)
    f.controller.displayTick()
    let baseline = f.system.completeSweepCount
    for i in 1...120 {
        f.resizeSource(to: Double(500 + i), timestamp: UInt64(2 + i))
        f.controller.displayTick()
    }
    // Activation can arrive in the middle of a shared-edge gesture.
    f.model.handleApplicationActivation()
    f.system.eventHandler?(.init(kind: .resized, windowID: f.source, processIdentifier: f.system.windows[0].processIdentifier))
    f.model.processPendingWindowEvents()
    #expect(f.model.windowEventTask == nil)
    #expect(f.system.completeSweepCount - baseline == 0)
    #expect(try frame(f.peer, in: f.system).minX == 620)
    if ending == "idle" {
        f.model.primaryButtonIsPressed = { true }
        f.controller.displayTick()
        #expect(f.controller.isResizing)
        f.model.primaryButtonIsPressed = { false }
        f.controller.displayTick()
    } else if ending == "newPress" {
        f.system.hitTestsWindows = true
        f.send(.leftMouseDown, 123)
    } else {
        f.send(.leftMouseUp, 123)
    }
    #expect(!f.controller.isResizing)
    #expect(f.model.windowEventTask != nil)
    // A new press also captures the next gesture's baseline.
    #expect(f.system.completeSweepCount - baseline == (ending == "newPress" ? 2 : 1))
    #expect(try frame(f.peer, in: f.system).minX == 620)
}

@Test(.appTestApplication) @MainActor
func nativeLinkedResizeDefersAnExpiredApplicationRecoveryUntilRelease() async throws {
    let f = try LinkedResizeFixture()
    defer { f.model.shutdown() }
    let pid: Int32 = 77
    f.system.windows.append(.init(id: WindowID(rawValue: "held"), processIdentifier: pid,
        frame: BTRect(x: 100, y: 100, width: 300, height: 200), displayID: f.system.mainDisplay.id))
    f.system.applicationHoldsUntil[pid] = f.system.uptime + 0.2
    f.model.watchdog()
    let timer = try #require(f.model.applicationRecoveryTask)
    f.model.primaryButtonIsPressed = { true }
    f.controller.setUsesSharedGestureEvents(true)
    f.send(.leftMouseDown, 1)
    f.send(.leftMouseDragged, 2)
    f.controller.displayTick()
    f.resizeSource(to: 550, timestamp: 3)
    f.controller.displayTick()
    try #require(f.controller.isResizing)
    let sweeps = f.system.completeSweepCount
    _ = await f.system.join(timer)
    #expect(f.system.completeSweepCount == sweeps)
    #expect(f.model.applicationRecoveryTask == nil)
    #expect(f.system.applicationHoldsUntil[pid] != nil)
    f.send(.leftMouseUp, 4)
    #expect(f.system.applicationHoldsUntil[pid] == nil)
    #expect(f.model.windowEventTask != nil)
}

@Test(.appTestApplication, arguments: [false, true]) @MainActor
func linkedResizeReleaseFindsAWindowThatOutlastedLaunchDiscovery(sourceResized: Bool) async throws {
    let f = try LinkedResizeFixture()
    defer { f.model.shutdown() }
    let destination = DisplayID(rawValue: "destination")
    let bounds = BTRect(x: 2000, y: 0, width: 1400, height: 900)
    f.system.availableDisplays.append(DisplaySnapshot(id: destination, frame: bounds, visibleFrame: bounds))
    f.model.configuration.defaultLayoutMode = .bento
    f.model.configuration.singleWindowPlacement = .maximize
    f.model.setActiveMode(.manual)
    try #require(f.model.activeMode(for: destination) == .bento)
    let pid: Int32 = 68
    f.model.handleApplicationLaunch(LaunchedApplication(processIdentifier: pid, isManaged: true))
    try #require(f.model.hasLaunchDiscovery)

    f.model.primaryButtonIsPressed = { true }
    f.send(.leftMouseDown, 1)
    f.send(.leftMouseDragged, 2)
    f.controller.displayTick()
    f.resizeSource(to: 560, timestamp: 3)
    f.controller.displayTick()
    try #require(f.controller.isResizing)
    let before = f.system.completeSweepCount
    let id = WindowID(rawValue: "launched")
    f.system.windows.append(WindowSnapshot(id: id, processIdentifier: pid,
        frame: BTRect(x: 2050, y: 150, width: 300, height: 300), displayID: destination))
    try #require(await f.system.waitFor(timeout: LaunchDiscoverySchedule.bound + .seconds(1)) {
        !f.model.hasLaunchDiscovery
    })
    try #require(f.controller.isResizing)
    #expect(f.system.launchedApplicationReads.isEmpty)
    #expect(f.system.frameWriteCounts[id] == nil)
    #expect(f.system.completeSweepCount == before)

    if sourceResized {
        f.system.eventHandler?(.init(kind: .resized, windowID: f.source,
            processIdentifier: f.system.windows[0].processIdentifier))
    }
    f.model.primaryButtonIsPressed = { false }
    f.send(.leftMouseUp, 4)
    await f.system.advance(by: .milliseconds(100))
    #expect(try frame(id, in: f.system) == bounds)
    await f.system.advance(by: .milliseconds(200))
    // With a source frame to classify and no native Space membership,
    // recheck the inventory before placing the new window.
    #expect(f.system.completeSweepCount - before == (sourceResized ? 2 : 1))
    #expect(try frame(f.peer, in: f.system).minX == 560)
}
