import AppKit
import Testing
import BetterTileTestSupport
@testable import BetterTileCore
@testable import BetterTileMacOS

@Test(.macOSTestApplication) @MainActor func linkedResizeAdmissionHonorsApplicationRules() {
    let system = FakeWindowSystem()
    let window = system.windows[0]
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration
    )
    controller.isEnabledForDisplay = { _ in true }

    #expect(controller.allowsLinkedResize(for: window))

    configuration.applicationRules.set(.excludeFromBento, for: "com.example.Test")
    controller.configuration = configuration
    #expect(controller.allowsLinkedResize(for: window))

    configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Test")
    controller.configuration = configuration
    #expect(!controller.allowsLinkedResize(for: window))
}

@Test(.macOSTestApplication) @MainActor func linkedResizeDoesNotMoveAnIgnoredNeighbor() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    let neighbor = system.windows[1]
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Second")
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration,
        displayTicks: ticks
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)
    func event(_ kind: GlobalGestureEventKind) -> GlobalGestureEvent {
        GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400), button: 0, modifiers: [], timestamp: 1)
    }

    controller.handleSharedGestureEvent(event(.leftMouseDown))
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    system.windows[0].frame.size.width = 600
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    ticks.fire()
    controller.handleSharedGestureEvent(event(.leftMouseUp))

    #expect(system.windows[1].frame == neighbor.frame)
    #expect(system.frameWriteCounts[neighbor.id] == nil)
}

@Test(.macOSTestApplication) @MainActor func sharedGestureBurstStartsLinkedResizeBeforeMouseUp() async {
    let system = FakeWindowSystem()
    system.windows = [
        WindowSnapshot(
            id: WindowID(rawValue: "focused"),
            processIdentifier: 42,
            frame: BTRect(x: 0, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
        WindowSnapshot(
            id: WindowID(rawValue: "second"),
            processIdentifier: 43,
            frame: BTRect(x: 500, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
    ]
    system.focusedWindowID = WindowID(rawValue: "focused")
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)

    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(
            kind: kind,
            position: BTPoint(x: 500, y: 400),
            button: 0,
            modifiers: [],
            timestamp: timestamp
        )
    }

    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    system.windows[0].frame.size.width = 503
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 2))
    system.windows[0].frame.size.width = 520
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 3))
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 4))
    await Task.yield()

    #expect(system.windows[1].frame.minX > 500)
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func linkedResizeAppliesTheLatestObservedFrameOnDisplayTickAndFlushesRelease(duplicateSample: Bool) async {
    let system = FakeWindowSystem()
    let focused = WindowID(rawValue: "focused")
    let second = WindowID(rawValue: "second")
    system.windows = [
        WindowSnapshot(
            id: focused,
            processIdentifier: 42,
            frame: BTRect(x: 0, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
        WindowSnapshot(
            id: second,
            processIdentifier: 43,
            frame: BTRect(x: 500, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
    ]
    system.focusedWindowID = focused
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    var elapsed = 0.0
    let displayTicks = ResizeDisplayLink(automatic: false, maximumRate: { _ in 120 }, now: {
        defer { elapsed += duplicateSample ? 0.001 : 0.025 }
        return elapsed
    })
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration,
        displayTicks: displayTicks
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)

    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(
            kind: kind,
            position: BTPoint(x: 500, y: 400),
            button: 0,
            modifiers: [],
            timestamp: timestamp
        )
    }

    var pressed = true
    controller.primaryButtonIsPressed = { pressed }
    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 2))
    displayTicks.fire()
    #expect(displayTicks.cadence?.preferred == 60)
    for width in 501...620 {
        system.windows[0].frame.size.width = Double(width)
        controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: UInt64(width)))
    }

    #expect(system.frameWriteCounts[second] == nil)
    displayTicks.fire()
    #expect(system.frameWriteCounts[second] == 1)
    #expect(system.frameWriteCounts[focused] == nil)
    #expect(displayTicks.cadence?.preferred == 120)
    // One read refreshes minimums when resizing starts; one validates the tick.
    #expect(system.targetedSnapshotRequests == 2)
    #expect(system.windows[1].frame == BTRect(x: 620, y: 0, width: 380, height: 800))
    let fullReads = system.displayReads
    let reads = system.workAreaReadCount
    #expect(reads > 0)

    displayTicks.fire()
    #expect(system.workAreaReadCount == reads)
    #expect(displayTicks.cadence?.preferred == 120)
    if duplicateSample {
        system.roundsSizesAndReportsReadback = true
        system.ignoredFrameWriteCounts[second] = 1
    }
    system.windows[0].frame.size.width = 630
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 680))
    displayTicks.fire()
    #expect(system.workAreaReadCount == reads + 1)
    #expect(system.displayReads == fullReads)
    if duplicateSample {
        #expect(displayTicks.cadence?.preferred == 120)
        controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 681))
        displayTicks.fire()
        #expect(displayTicks.cadence?.preferred == 120)
        system.ignoredFrameWriteCounts[second] = 1
        system.windows[0].frame.size.width = 640
        controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 682))
        displayTicks.fire()
        #expect(displayTicks.cadence?.preferred == 60)
    } else {
        #expect(displayTicks.cadence?.preferred == 60)
    }
    system.windows[0].frame.size.width = 650
    if duplicateSample {
        // Neither the last drag nor the release arrived through the tap.
        pressed = false
        displayTicks.fire()
        #expect(!controller.isResizing)
    } else {
        controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 700))
        #expect(system.frameWriteCounts[second] == 2)
    }
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 701))

    #expect(system.frameWriteCounts[second] == (duplicateSample ? 4 : 3))
    // The second tick checks for a refused size from the first write.
    #expect(system.targetedSnapshotRequests == (duplicateSample ? 3 : 4))
    #expect(displayTicks.cadence == nil)
    #expect(system.windows[1].frame == BTRect(x: 650, y: 0, width: 350, height: 800))
}

@Test(.macOSTestApplication) @MainActor func failedTapHandsActiveLinkedResizeToNSEvent() async {
    let system = FakeWindowSystem()
    system.windows = [
        WindowSnapshot(
            id: WindowID(rawValue: "focused"),
            processIdentifier: 42,
            frame: BTRect(x: 0, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
        WindowSnapshot(
            id: WindowID(rawValue: "second"),
            processIdentifier: 43,
            frame: BTRect(x: 500, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
    ]
    system.focusedWindowID = WindowID(rawValue: "focused")
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)

    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(
            kind: kind,
            position: BTPoint(x: 500, y: 400),
            button: 0,
            modifiers: [],
            timestamp: timestamp
        )
    }

    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    controller.setUsesSharedGestureEvents(false)
    system.windows[0].frame.size.width = 510
    controller.receive(event(.leftMouseDragged, timestamp: 2), from: .nsEvent)
    controller.receive(event(.leftMouseUp, timestamp: 3), from: .nsEvent)
    await Task.yield()

    #expect(system.windows[1].frame.minX == 510)
}

@Test(.macOSTestApplication) @MainActor func deferredStartDoesNotReplaceAnActiveLinkedResizeBaseline() async {
    let system = FakeWindowSystem()
    system.windows = [
        WindowSnapshot(
            id: WindowID(rawValue: "focused"),
            processIdentifier: 42,
            frame: BTRect(x: 0, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
        WindowSnapshot(
            id: WindowID(rawValue: "second"),
            processIdentifier: 43,
            frame: BTRect(x: 500, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
    ]
    system.focusedWindowID = WindowID(rawValue: "focused")
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)

    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(
            kind: kind,
            position: BTPoint(x: 500, y: 400),
            button: 0,
            modifiers: [],
            timestamp: timestamp
        )
    }

    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    system.windows[0].frame.size.width = 503
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 2))
    system.windows[0].frame.size.width = 510
    await Task.yield()
    await Task.yield()
    system.windows[0].frame.size.width = 520
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 3))
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 4))

    #expect(system.windows[1].frame.minX == 520)
    #expect(system.windows[0].frame.maxX == system.windows[1].frame.minX)
}

@Test(.macOSTestApplication) @MainActor func eventTapHandoffWaitsForTheActiveNSEventLinkedResize() async {
    let system = FakeWindowSystem()
    system.windows = [
        WindowSnapshot(
            id: WindowID(rawValue: "focused"),
            processIdentifier: 42,
            frame: BTRect(x: 0, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
        WindowSnapshot(
            id: WindowID(rawValue: "second"),
            processIdentifier: 43,
            frame: BTRect(x: 500, y: 0, width: 500, height: 800),
            displayID: DisplayID(rawValue: "main")
        ),
    ]
    system.focusedWindowID = WindowID(rawValue: "focused")
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration
    )
    controller.isEnabledForDisplay = { _ in true }

    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(
            kind: kind,
            position: BTPoint(x: 500, y: 400),
            button: 0,
            modifiers: [],
            timestamp: timestamp
        )
    }

    // The tap starts the resize, then fails, so NSEvent monitors take it over.
    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    controller.setUsesSharedGestureEvents(false)
    system.windows[0].frame.size.width = 510
    controller.receive(event(.leftMouseDragged, timestamp: 2), from: .nsEvent)
    controller.displayTick()
    #expect(system.windows[1].frame.minX == 510)

    // The tap becomes available again while that NSEvent resize is still running.
    controller.setUsesSharedGestureEvents(true)
    system.windows[0].frame.size.width = 560
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 3))
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 4))
    #expect(system.windows[1].frame.minX == 510)

    // The NSEvent events keep driving the gesture until it ends.
    controller.receive(event(.leftMouseDragged, timestamp: 5), from: .nsEvent)
    controller.displayTick()
    #expect(system.windows[1].frame == BTRect(x: 560, y: 0, width: 440, height: 800))
    controller.receive(event(.leftMouseUp, timestamp: 6), from: .nsEvent)
    await Task.yield()

    // The deferred handoff applies, so the next gesture uses the event tap. The
    // press captures the original shared edge, and the first drag admits the
    // focused source. The second drag then changes that edge.
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 7))
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 8))
    system.windows[0].frame.size.width = 550
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 9))
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 10))
    await Task.yield()

    #expect(system.windows[1].frame == BTRect(x: 550, y: 0, width: 450, height: 800))
}

/// A display tick usually consumes the last drag sample before release. The
/// release must still validate and apply the source window's final frame.
@Test(.macOSTestApplication) @MainActor func linkedResizeReleaseAppliesTheFinalFrameAfterATickConsumedTheLastSample() {
    let system = FakeWindowSystem()
    let focused = WindowID(rawValue: "focused")
    let second = WindowID(rawValue: "second")
    system.windows = [
        WindowSnapshot(id: focused, processIdentifier: 42, frame: BTRect(x: 0, y: 0, width: 500, height: 800), displayID: DisplayID(rawValue: "main")),
        WindowSnapshot(id: second, processIdentifier: 43, frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: DisplayID(rawValue: "main")),
    ]
    system.focusedWindowID = focused
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let displayTicks = ResizeDisplayLink(automatic: false)
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration,
        displayTicks: displayTicks
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)
    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400), button: 0, modifiers: [], timestamp: timestamp)
    }

    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 2))
    displayTicks.fire()
    system.windows[0].frame.size.width = 600
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 3))
    displayTicks.fire()
    #expect(system.windows[1].frame == BTRect(x: 600, y: 0, width: 400, height: 800))
    let snapshots = system.targetedSnapshotRequests

    // The application settles the source window after the last sample.
    system.windows[0].frame.size.width = 640
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 4))

    #expect(system.windows[1].frame == BTRect(x: 640, y: 0, width: 360, height: 800))
    #expect(system.targetedSnapshotRequests > snapshots)
}

/// An application can accept a frame write and ignore it. Release at the same
/// position must resend the final frame instead of trusting the last request.
@Test(.macOSTestApplication) @MainActor func linkedResizeReleaseResendsAFrameThatAnApplicationIgnored() {
    let system = FakeWindowSystem()
    let focused = WindowID(rawValue: "focused")
    let second = WindowID(rawValue: "second")
    system.windows = [
        WindowSnapshot(id: focused, processIdentifier: 42, frame: BTRect(x: 0, y: 0, width: 500, height: 800), displayID: DisplayID(rawValue: "main")),
        WindowSnapshot(id: second, processIdentifier: 43, frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: DisplayID(rawValue: "main")),
    ]
    system.focusedWindowID = focused
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let displayTicks = ResizeDisplayLink(automatic: false)
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration,
        displayTicks: displayTicks
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)
    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400), button: 0, modifiers: [], timestamp: timestamp)
    }

    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 2))
    displayTicks.fire()
    system.windows[0].frame.size.width = 600
    system.ignoredFrameWriteCounts[second] = 1
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 3))
    displayTicks.fire()
    #expect(system.windows[1].frame == BTRect(x: 500, y: 0, width: 500, height: 800))

    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 4))

    #expect(system.windows[1].frame == BTRect(x: 600, y: 0, width: 400, height: 800))
}

@Test(.macOSTestApplication) @MainActor func linkedResizeReportsGestureStartOnlyWhenAWindowResizes() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system), configuration: configuration, displayTicks: ticks
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)
    var starts = 0
    controller.gestureWillBeginHandler = { starts += 1 }
    func event(_ kind: GlobalGestureEventKind) -> GlobalGestureEvent {
        GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400), button: 0, modifiers: [], timestamp: 1)
    }

    // A plain click or a drag that resizes nothing does not start a gesture.
    controller.handleSharedGestureEvent(event(.leftMouseDown))
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    ticks.fire()
    controller.handleSharedGestureEvent(event(.leftMouseUp))
    #expect(starts == 0)

    // An edge drag starts one gesture, when the window first resizes.
    controller.handleSharedGestureEvent(event(.leftMouseDown))
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    system.windows[0].frame.size.width = 560
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    ticks.fire()
    system.windows[0].frame.size.width = 600
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    ticks.fire()
    controller.handleSharedGestureEvent(event(.leftMouseUp))
    #expect(starts == 1)
    #expect(system.windows[1].frame.minX == 600)
}

@Test(.macOSTestApplication, arguments: ["stop", "restart", "configuration", "handoff"]) @MainActor
func queuedLinkedResizePressCannotStartAfterMonitorRetirement(retirement: String) async throws {
    let system = FakeWindowSystem()
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = LinkedResizeController(coordinator: WindowCoordinator(system: system), configuration: configuration, displayTicks: ticks)
    controller.isEnabledForDisplay = { _ in true }
    var callback: ((NSEvent) -> Void)?
    var gestureMonitors = 0
    controller.addGlobalMonitor = { mask, handler in
        if mask.contains(.leftMouseDown) { callback = handler }
        else { gestureMonitors += 1 }
        return NSObject()
    }
    controller.removeEventMonitor = { _ in }
    controller.start()
    defer { controller.stop() }
    let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 1,
                                               windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    #expect(callback != nil)
    callback?(event)
    switch retirement {
    case "configuration":
        controller.configuration.linkedResizeEnabled = false
        controller.configuration.linkedResizeEnabled = true
    case "handoff":
        controller.setUsesSharedGestureEvents(true)
        controller.setUsesSharedGestureEvents(false)
    default:
        controller.stop()
        if retirement == "restart" { controller.start() }
    }
    for _ in 0..<20 { await Task.yield() }
    #expect(gestureMonitors == 0)
    #expect(system.frameWriteCounts.isEmpty)
    if retirement != "stop" {
        #expect(callback != nil)
        callback?(event)
        for _ in 0..<20 { await Task.yield() }
        #expect(gestureMonitors == 2)
    }
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func degradedLinkedResizeRestoresPeersOrReportsTerminalFailure(recoveryFails: Bool) {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    let peer = system.windows[1]
    let ticks = ResizeDisplayLink(automatic: false)
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let controller = LinkedResizeController(coordinator: WindowCoordinator(system: system), configuration: configuration, displayTicks: ticks)
    controller.addGlobalMonitor = { _, _ in NSObject() }
    controller.removeEventMonitor = { _ in }
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)
    var failures: [DisplayID] = []
    controller.rollbackFailureHandler = { id, reason in
        failures.append(id)
        #expect(reason?.isEmpty == false)
    }
    func event(_ kind: GlobalGestureEventKind) -> GlobalGestureEvent {
        GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400), button: 0, modifiers: [], timestamp: 1)
    }
    controller.handleSharedGestureEvent(event(.leftMouseDown))
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    system.partiallyFailedFrameWriteNumbers[peer.id] = [1]
    system.failedFrameWriteNumbers[peer.id] = recoveryFails ? [2, 3, 4] : [2]
    system.windows[0].frame.size.width = 600
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    ticks.fire()
    #expect(system.frameWriteCounts[peer.id] == (recoveryFails ? 4 : 3))
    #expect((system.windows[1].frame == peer.frame) == !recoveryFails)
    #expect(failures == (recoveryFails ? [peer.displayID] : []))
    let writes = system.frameWriteCounts
    system.windows[0].frame.size.width = 650
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    ticks.fire()
    controller.handleSharedGestureEvent(event(.leftMouseUp))
    #expect(system.frameWriteCounts == writes)
    controller.stop()
}

/// A display change interrupts a press whose gesture start is still deferred.
/// The rest of that drag must not start a gesture or move the neighbour.
@Test(.macOSTestApplication) @MainActor func linkedResizeInterruptionCancelsADeferredStart() async {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system), configuration: configuration, displayTicks: ticks
    )
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)
    func event(_ kind: GlobalGestureEventKind) -> GlobalGestureEvent {
        GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400), button: 0, modifiers: [], timestamp: 1)
    }

    controller.handleSharedGestureEvent(event(.leftMouseDown))
    #expect(controller.interruptForDisplayChange().map { _ in true } == nil)
    await Task.yield()
    await Task.yield()
    system.windows[0].frame.size.width = 600
    controller.handleSharedGestureEvent(event(.leftMouseDragged))
    ticks.fire()
    controller.handleSharedGestureEvent(event(.leftMouseUp))

    #expect(system.frameWriteCounts[system.windows[1].id] == nil)
    #expect(!controller.isResizing)
}

/// The NSEvent fallback delivers a press through a queued main-actor task. A
/// display change interrupts the controller before that task runs. The old
/// press must not restart linked resizing, start a new explicit resize or move
/// the neighbour. A new press after the interruption links as usual.
@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func linkedResizeInterruptionInvalidatesAQueuedFallbackPress(newPress: Bool) async throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system), configuration: configuration, displayTicks: ticks
    )
    controller.isEnabledForDisplay = { _ in true }
    var down: ((NSEvent) -> Void)?
    var drag: ((NSEvent) -> Void)?
    var up: ((NSEvent) -> Void)?
    controller.addGlobalMonitor = { mask, handler in
        if mask.contains(.leftMouseDown) { down = handler }
        if mask.contains(.leftMouseDragged) { drag = handler }
        if mask.contains(.leftMouseUp) { up = handler }
        return NSObject()
    }
    controller.removeEventMonitor = { _ in }
    var starts = 0
    controller.resizeWillBeginHandler = { _ in starts += 1 }
    controller.start()
    defer { controller.stop() }
    func mouse(_ type: NSEvent.EventType, _ number: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: TimeInterval(number),
            windowNumber: 0, context: nil, eventNumber: number, clickCount: 1, pressure: 1)!
    }
    func drain() async { for _ in 0..<20 { await Task.yield() } }

    // The press reached the monitor before the hold; its task has not run.
    down?(mouse(.leftMouseDown, 1))
    #expect(controller.interruptForDisplayChange().map { _ in true } == nil)
    await drain()
    #expect(drag == nil && up == nil, "The interrupted press installed gesture monitors")
    if newPress {
        down?(mouse(.leftMouseDown, 2))
        // The new press queues admission on the main actor. Wait for its
        // baseline before resizing, as the fake cannot drag until then.
        try #require(await waitUntil { drag != nil && up != nil })
    }
    system.windows[0].frame.size.width = 600
    drag?(mouse(.leftMouseDragged, 3))
    await drain()
    ticks.fire()
    up?(mouse(.leftMouseUp, 4))

    if newPress {
        try #require(await waitUntil { ticks.cadence == nil })
        #expect(starts == 1)
        #expect(system.windows[1].frame == BTRect(x: 600, y: 0, width: 400, height: 800))
    } else {
        #expect(starts == 0, "The old press started a new explicit resize")
        #expect(system.frameWriteCounts[system.windows[1].id] == nil, "The old press moved the neighbour")
    }
}
