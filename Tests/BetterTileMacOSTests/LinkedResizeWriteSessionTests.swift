import AppKit
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor
private struct LinkedResizeFixture {
    let system = FakeWindowSystem()
    let ticks = ResizeDisplayLink(automatic: false)
    let controller: LinkedResizeController
    var source: WindowID { system.windows[0].id }
    var peer: WindowID { system.windows[1].id }

    init() {
        system.addSecondWindow()
        system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
        system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
        system.focusedWindowID = system.windows[0].id
        var configuration = BetterTileConfiguration()
        configuration.linkedResizeEnabled = true
        controller = LinkedResizeController(
            coordinator: WindowCoordinator(system: system), configuration: configuration, displayTicks: ticks
        )
        controller.addGlobalMonitor = { _, _ in NSObject() }
        controller.removeEventMonitor = { _ in }
        controller.isEnabledForDisplay = { _ in true }
        controller.setUsesSharedGestureEvents(true)
    }

    func send(_ kind: GlobalGestureEventKind) {
        controller.handleSharedGestureEvent(
            GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400), button: 0, modifiers: [], timestamp: 1)
        )
    }

    /// The application resizes the source window; one display tick follows.
    func resizeSource(to width: Double) {
        system.windows[0].frame.size.width = width
        send(.leftMouseDragged)
        ticks.fire()
    }
}

/// One write session spans a linked resize. It opens when the window first
/// resizes and closes on every way the gesture can end, so no application
/// keeps its enhanced accessibility switched off after the gesture.
@Test(.macOSTestApplication, arguments: [
    "release", "stop", "disabled", "displayChange", "newPress", "lostMouseUp", "degraded",
]) @MainActor
func linkedResizeHoldsOneWriteSessionUntilTheGestureEnds(ending: String) {
    let fixture = LinkedResizeFixture()
    let system = fixture.system
    var pressed = true
    fixture.controller.primaryButtonIsPressed = { pressed }

    fixture.send(.leftMouseDown)
    fixture.send(.leftMouseDragged)
    fixture.ticks.fire()
    // A press and a drag that resizes nothing open no session.
    #expect(system.continuousWriteBegins == 0)

    for width in [540.0, 580, 620] { fixture.resizeSource(to: width) }
    #expect(system.continuousWriteBegins == 1)
    #expect(system.holdsContinuousWrites)
    #expect(system.intermediateBatchesInsideContinuousWrites == 3)
    #expect(system.intermediateBatchesOutsideContinuousWrites == 0)
    #expect(system.windows[1].frame == BTRect(x: 620, y: 0, width: 380, height: 800))

    switch ending {
    case "release": fixture.send(.leftMouseUp)
    case "stop": fixture.controller.stop()
    case "disabled": fixture.controller.configuration.linkedResizeEnabled = false
    case "displayChange": _ = fixture.controller.interruptForDisplayChange()
    case "newPress": fixture.send(.leftMouseDown)
    case "lostMouseUp":
        pressed = false
        fixture.ticks.fire()
    default:
        // The neighbour's size write lands and its position write fails,
        // then the rollback fails too.
        let count = system.frameWriteCounts[fixture.peer, default: 0]
        system.partiallyFailedFrameWriteNumbers[fixture.peer] = [count + 1]
        system.failedFrameWriteNumbers[fixture.peer] = [count + 2, count + 3, count + 4]
        fixture.resizeSource(to: 660)
    }

    #expect(!system.holdsContinuousWrites)
    #expect(system.continuousWriteBegins == 1)
    #expect(system.continuousWriteEnds == 1)
    #expect(!fixture.controller.isResizing)

    // The next gesture opens its own session.
    if ending == "stop" { return }
    if ending == "disabled" { fixture.controller.configuration.linkedResizeEnabled = true }
    if ending == "degraded" {
        system.partiallyFailedFrameWriteNumbers = [:]
        system.failedFrameWriteNumbers = [:]
    }
    pressed = true
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    if ending != "newPress" { fixture.send(.leftMouseDown) }
    fixture.send(.leftMouseDragged)
    fixture.ticks.fire()
    fixture.resizeSource(to: 560)
    #expect(system.continuousWriteBegins == 2)
    #expect(system.holdsContinuousWrites)
    fixture.send(.leftMouseUp)
    #expect(system.continuousWriteEnds == 2)
    #expect(system.windows[1].frame == BTRect(x: 560, y: 0, width: 440, height: 800))
}

/// A display tick reads only the source window's position and size. The
/// press and the release still read the focused window in full.
@Test(.macOSTestApplication) @MainActor func linkedResizeTicksSampleOnlyTheSourceFrame() {
    let fixture = LinkedResizeFixture()
    let system = fixture.system

    fixture.send(.leftMouseDown)
    fixture.send(.leftMouseDragged)
    fixture.ticks.fire()
    let admissionReads = system.focusedWindowReadCount
    #expect(admissionReads == 1)
    #expect(system.gestureSampleReadCount == 1)

    for width in stride(from: 510.0, through: 600, by: 10) { fixture.resizeSource(to: width) }
    #expect(system.focusedWindowReadCount == admissionReads)
    // The first resize solves twice: once to detect it, once with fresh minimums.
    #expect(system.gestureSampleReadCount == 12)
    #expect(system.windows[1].frame == BTRect(x: 600, y: 0, width: 400, height: 800))

    system.windows[0].frame.size.width = 640
    fixture.send(.leftMouseUp)
    #expect(system.focusedWindowReadCount == admissionReads + 1)
    #expect(system.windows[1].frame == BTRect(x: 640, y: 0, width: 360, height: 800))
}

/// Focus that moves to another window during the drag stops the neighbour,
/// as before: the short read gives no answer and the full read sees the
/// other window.
@Test(.macOSTestApplication) @MainActor func linkedResizeStopsFollowingWhenFocusMoves() {
    let fixture = LinkedResizeFixture()
    let system = fixture.system

    fixture.send(.leftMouseDown)
    fixture.send(.leftMouseDragged)
    fixture.ticks.fire()
    fixture.resizeSource(to: 560)
    #expect(system.windows[1].frame.minX == 560)
    let writes = system.frameWriteCounts[fixture.peer]

    system.focusedWindowID = fixture.peer
    fixture.resizeSource(to: 620)
    #expect(system.frameWriteCounts[fixture.peer] == writes)
    #expect(system.windows[1].frame.minX == 560)

    fixture.send(.leftMouseUp)
    #expect(!system.holdsContinuousWrites)
    #expect(system.continuousWriteBegins == system.continuousWriteEnds)
}

@Test(.macOSTestApplication) @MainActor func linkedResizeTracksTheOriginalWindowWithinOneApp() {
    let fixture = LinkedResizeFixture()
    fixture.system.windows[1].processIdentifier = fixture.system.windows[0].processIdentifier
    fixture.send(.leftMouseDown)
    fixture.resizeSource(to: 560)
    fixture.system.focusedWindowID = fixture.peer
    fixture.resizeSource(to: 620)
    #expect(fixture.system.windows[1].frame.minX == 620)
    fixture.send(.leftMouseUp)
}

@Test(.macOSTestApplication) @MainActor func linkedResizeResendsASkippedPeerOnRelease() {
    let fixture = LinkedResizeFixture()
    fixture.send(.leftMouseDown)
    fixture.system.timedOutIntermediateWindowIDs = [fixture.peer]
    fixture.resizeSource(to: 560)
    #expect(fixture.system.windows[1].frame.minX == 500)
    fixture.system.focusedWindowReadFails = true
    fixture.send(.leftMouseUp)
    #expect(fixture.system.windows[1].frame.minX == 560)
    #expect(!fixture.system.holdsContinuousWrites)
}

@Test(.macOSTestApplication, arguments: ["restored", "failed", "confirmed"]) @MainActor
func skippedReleaseRestoresALateWriteWhenValidationFails(_ result: String) {
    let fixture = LinkedResizeFixture()
    let system = fixture.system
    var restored: [DisplayID] = []
    var failures = 0, endings = 0
    fixture.controller.restoredPeersHandler = { restored.append($0) }
    fixture.controller.rollbackFailureHandler = { _, _ in failures += 1 }
    fixture.controller.resizeEndedHandler = { endings += 1 }
    fixture.send(.leftMouseDown)
    fixture.resizeSource(to: 540)
    if result != "confirmed" { system.timedOutIntermediateWindowIDs = [fixture.peer] }
    fixture.resizeSource(to: 560)
    system.landLateIntermediateWrites()
    #expect(system.windows[1].frame.minX == 560)
    system.targetedSnapshotsFail = true
    if result == "failed" { system.failingWindowID = fixture.peer }
    fixture.send(.leftMouseUp)
    #expect(system.windows[0].frame.maxX == 560)
    #expect(system.windows[1].frame.minX == (result == "restored" ? 500 : 560))
    #expect(restored == (result == "restored" ? [system.windows[0].displayID] : []))
    #expect(failures == (result == "failed" ? 1 : 0))
    #expect(endings == 1 && !system.holdsContinuousWrites)
}

@Test(.macOSTestApplication) @MainActor func linkedResizeNewPressNeverRestoresAnUnconfirmedPeer() {
    let fixture = LinkedResizeFixture()
    let system = fixture.system
    fixture.send(.leftMouseDown)
    fixture.resizeSource(to: 540)
    system.timedOutIntermediateWindowIDs = [fixture.peer]
    fixture.resizeSource(to: 560)
    #expect(system.skippedIntermediateWrites.last == [fixture.peer])
    let writes = system.frameWriteCounts, live = system.intermediateFrameWriteCounts
    let batches = system.skippedIntermediateWrites.count
    fixture.controller.restoredPeersHandler = { _ in Issue.record("A new press cannot restore a peer") }
    system.focusedWindowID = fixture.peer
    fixture.send(.leftMouseDown)
    #expect(system.frameWriteCounts == writes)
    #expect(system.windows[1].frame.minX == 540)
    #expect(!system.holdsContinuousWrites)
    #expect(system.continuousWriteEnds == 1)
    system.landLateIntermediateWrites()
    fixture.send(.leftMouseUp)
    #expect(system.frameWriteCounts == writes && system.intermediateFrameWriteCounts == live)
    #expect(system.skippedIntermediateWrites.count == batches && system.windows[1].frame.minX == 560)
}

