import AppKit
import Testing
import BetterTileTestSupport
@testable import BetterTileCore
@testable import BetterTileMacOS

// A window drag can carry its window to another desktop: macOS switches
// desktops when the pointer is held at the screen edge. The drag then
// suspends for the desktop change and resumes on the destination desktop.

@MainActor private func controller(
    _ system: FakeWindowSystem, clock: BetterTileClock = .live,
    buttonPressed: @escaping () -> Bool = { true }
) -> DragSnapController {
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration(),
                                        displayTicks: ResizeDisplayLink(automatic: false), clock: clock)
    controller.primaryButtonIsPressed = buttonPressed
    controller.setUsesSharedGestureEvents(true)
    return controller
}

@MainActor private func send(_ controller: DragSnapController, _ kind: GlobalGestureEventKind, x: Double, y: Double = 400) {
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: kind, position: BTPoint(x: x, y: y), button: 0, modifiers: [], timestamp: 1
    ))
}

/// Starts an ordinary drag of the first window and moves it to the middle of
/// the display, away from every snap area.
@MainActor private func beginDrag(_ controller: DragSnapController, _ system: FakeWindowSystem) {
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 3
    send(controller, .leftMouseDragged, x: 500, y: 400)
}

private let rightHalf = BTRect(x: 500, y: 0, width: 500, height: 800)

/// A release while the drag is suspended applies nothing and ends the gesture.
@Test(.macOSTestApplication) @MainActor func aReleaseWhileSuspendedAppliesNothing() {
    let system = FakeWindowSystem()
    var pressed = true
    let controller = controller(system) { pressed }
    var ended = 0
    controller.gestureEndedHandler = { ended += 1 }
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 3
    send(controller, .leftMouseDragged, x: 1)
    let dragged = system.windows[0].frame

    controller.suspendForDesktopChange()
    #expect(ended == 0)
    pressed = false
    send(controller, .leftMouseUp, x: 999)
    #expect(system.windows[0].frame == dragged)
    #expect(system.frameWriteCounts.isEmpty)
    #expect(!controller.isGestureActive)
    #expect(ended == 1)
    // The stabilization that suspended the drag still ends.
    controller.resumeAfterDesktopChange()
    #expect(ended == 1)
}

/// The button can come up without a release event reaching BetterTile, for
/// example while macOS changes desktops. Resume then ends the gesture with no
/// drop.
@Test(.macOSTestApplication) @MainActor func resumeWithTheButtonReleasedEndsTheGesture() {
    let system = FakeWindowSystem()
    var pressed = true
    let controller = controller(system) { pressed }
    var ended = 0
    controller.gestureEndedHandler = { ended += 1 }
    beginDrag(controller, system)
    controller.suspendForDesktopChange()
    send(controller, .leftMouseDragged, x: 999)
    pressed = false
    controller.resumeAfterDesktopChange()
    #expect(!controller.isGestureActive)
    #expect(controller.dropTarget == nil)
    #expect(system.frameWriteCounts.isEmpty)
    #expect(ended == 1)
}

/// The Adaptive drag belongs to the desktop where it began. Suspending ends it
/// once with a restore, which the model writes nothing for on a changed
/// desktop. The window drag continues.
@Test(.macOSTestApplication) @MainActor func suspendEndsTheSourceDesktopsAdaptiveDragOnce() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let display = system.availableDisplays[0].id
    let source = system.windows[0].id, peer = system.windows[1].id
    let controller = controller(system)
    defer { controller.cancel() }
    let layout = BentoLayoutState(root: .partition(BentoPartition(axis: .vertical,
        children: [.leaf(source), .leaf(peer)])), metrics: BentoLayoutMetrics(paneGap: 0))
    controller.activeModeProvider = { _ in .bento }
    controller.bentoStateProvider = { _ in layout }
    var began: [DisplayID] = []
    controller.bentoDragBeganHandler = { displayID, _, _ in began.append(displayID); return true }
    controller.bentoPreviewHandler = { _, _, _ in nil }
    var ends: [LayoutDragEnd] = []
    controller.bentoDragEndedHandler = { _, _, end in ends.append(end) }
    beginDrag(controller, system)
    #expect(began == [display])

    controller.suspendForDesktopChange()
    #expect(ends == [.restore])
    #expect(controller.isGestureActive)
    controller.suspendForDesktopChange()
    send(controller, .leftMouseUp, x: 500)
    #expect(ends == [.restore], "A release after suspension ended the Adaptive drag again")
}

/// Holding the pointer at the edge can switch desktops again. Each change
/// suspends and resumes the same drag.
@Test(.macOSTestApplication) @MainActor func aDragSurvivesTwoDesktopChanges() {
    let system = FakeWindowSystem()
    let controller = controller(system)
    defer { controller.cancel() }
    beginDrag(controller, system)
    for _ in 0..<2 {
        controller.suspendForDesktopChange()
        send(controller, .leftMouseDragged, x: 999)
        #expect(controller.dropTarget == nil)
        controller.resumeAfterDesktopChange()
        #expect(controller.dropTarget?.drop == .snap(SnapTarget(action: .rightHalf, frame: rightHalf)))
    }
    send(controller, .leftMouseDragged, x: 1)
    controller.displayTick()
    send(controller, .leftMouseUp, x: 1)
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
}

/// Escape still cancels a suspended drag, and a later resume does nothing.
@Test(.macOSTestApplication) @MainActor func cancellingASuspendedDragEndsIt() {
    let system = FakeWindowSystem()
    let controller = controller(system)
    beginDrag(controller, system)
    controller.suspendForDesktopChange()
    controller.cancel()
    controller.resumeAfterDesktopChange()
    send(controller, .leftMouseDragged, x: 999)
    // Resume evaluated the last sample; later samples run on display ticks.
    controller.displayTick()
    send(controller, .leftMouseUp, x: 999)
    #expect(!controller.isGestureActive)
    #expect(system.frameWriteCounts.isEmpty)
}

/// The held window can be unreadable just after the desktop change. The drag
/// keeps the gesture and reads the window again on the next eligible retry tick,
/// even while the pointer rests; a new sample also retries.
@Test(.macOSTestApplication) @MainActor func aFailedDestinationReadRetriesWithARestingPointer() {
    let clock = ManualClock()
    let system = FakeWindowSystem()
    let controller = controller(system, clock: clock.clock)
    defer { controller.cancel() }
    beginDrag(controller, system)
    send(controller, .leftMouseDragged, x: 999)
    controller.displayTick()

    controller.suspendForDesktopChange()
    system.targetedSnapshotsFail = true
    controller.resumeAfterDesktopChange()
    #expect(controller.isGestureActive, "An unreadable window ended the drag")
    #expect(controller.dropTarget == nil)
    controller.displayTick()
    #expect(controller.dropTarget == nil)
    system.targetedSnapshotsFail = false
    clock.advance(by: .milliseconds(50))
    controller.displayTick()
    #expect(controller.dropTarget?.drop == .snap(SnapTarget(action: .rightHalf, frame: rightHalf)),
            "The resting pointer never retried the destination read")

    // Again with a new sample instead of a tick.
    controller.suspendForDesktopChange()
    system.targetedSnapshotsFail = true
    controller.resumeAfterDesktopChange()
    #expect(controller.dropTarget == nil)
    system.targetedSnapshotsFail = false
    send(controller, .leftMouseDragged, x: 999)
    #expect(controller.dropTarget?.drop == .snap(SnapTarget(action: .rightHalf, frame: rightHalf)))
}

/// While the held window stays unreadable after the desktop change, each
/// eligible retry tick reads it once. The retry stops when the gesture ends by a
/// release or by a cancel: later ticks read nothing.
@Test(.macOSTestApplication, arguments: ["release", "cancel"]) @MainActor
func theDestinationReadRetryStopsWhenTheGestureEnds(ending: String) {
    let clock = ManualClock()
    let system = FakeWindowSystem()
    let controller = controller(system, clock: clock.clock)
    defer { controller.cancel() }
    beginDrag(controller, system)
    controller.suspendForDesktopChange()
    system.targetedSnapshotsFail = true
    controller.resumeAfterDesktopChange()
    let afterResume = system.targetedSnapshotRequests
    for _ in 0..<2 {
        clock.advance(by: .milliseconds(50))
        controller.displayTick()
    }
    #expect(system.targetedSnapshotRequests == afterResume + 2, "One read per eligible retry")
    let frame = system.windows[0].frame
    if ending == "release" { send(controller, .leftMouseUp, x: 999) } else { controller.cancel() }
    #expect(!controller.isGestureActive)
    let afterEnd = system.targetedSnapshotRequests
    system.targetedSnapshotsFail = false
    for _ in 0..<5 {
        clock.advance(by: .milliseconds(50))
        controller.displayTick()
    }
    #expect(system.targetedSnapshotRequests == afterEnd, "The read retry continued after the gesture ended")
    #expect(system.windows[0].frame == frame, "The ended gesture still placed the window")
    #expect(controller.dropTarget == nil)
}
