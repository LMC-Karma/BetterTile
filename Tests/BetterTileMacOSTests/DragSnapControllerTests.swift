import AppKit
import Testing
import BetterTileTestSupport
@testable import BetterTileCore
@testable import BetterTileMacOS

/// A plan the fake model prepared for an overlay.
private func prepared(_ outcome: BentoDragOutcome, _ placements: [Placement]) -> LayoutDropPreview {
    .ready(PreparedLayoutDrop(outcome: outcome, placements: placements, plan: .frame, dragID: UUID()))
}

/// The outcome of a committed end, or nil.
private func committedOutcome(_ end: LayoutDragEnd?) -> BentoDragOutcome? {
    if case let .commit(plan) = end { return plan.outcome }
    return nil
}

@Test(.macOSTestApplication) @MainActor func nsEventMouseDownRequiresTheButtonToStillBePressed() {
    #expect(!DragSnapController.acceptsMouseDown(from: .nsEvent, pressedMouseButtons: 0))
    #expect(DragSnapController.acceptsMouseDown(from: .nsEvent, pressedMouseButtons: 1))
    #expect(DragSnapController.acceptsMouseDown(from: .eventTap, pressedMouseButtons: 0))
}

@Test(.macOSTestApplication) @MainActor func bentoDragAdmissionHonorsApplicationRules() {
    let system = FakeWindowSystem()
    let window = system.windows[0]
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration()
    )
    let bundleIdentifier = "com.example.Test"
    controller.bentoStateProvider = { _ in BentoLayoutState(root: .leaf(window.id)) }

    #expect(controller.allowsBentoDrag(for: window))

    var configuration = BetterTileConfiguration()
    configuration.applicationRules.set(.excludeFromBento, for: bundleIdentifier)
    controller.configuration = configuration
    #expect(!controller.allowsBentoDrag(for: window))

    configuration.applicationRules.set(.ignoreEverywhere, for: bundleIdentifier)
    controller.configuration = configuration
    #expect(!controller.allowsBentoDrag(for: window))

    controller.configuration = BetterTileConfiguration()
    var floatingWindow = window
    floatingWindow.isFloating = true
    #expect(!controller.allowsBentoDrag(for: floatingWindow))
}

@Test(.macOSTestApplication) @MainActor func sharedGestureSourceIgnoresMouseUpWithoutAnActiveDrag() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration()
    )
    var endedCount = 0
    controller.gestureEndedHandler = { endedCount += 1 }
    controller.setUsesSharedGestureEvents(true)

    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseUp,
        position: BTPoint(x: 0, y: 0),
        button: 0,
        modifiers: [],
        timestamp: 1
    ))

    #expect(endedCount == 0)
}

@Test(.macOSTestApplication) @MainActor func sharedGestureSequenceAppliesSnapPlacement() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration()
    )
    controller.setUsesSharedGestureEvents(true)

    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDown,
        position: BTPoint(x: 300, y: 220),
        button: 0,
        modifiers: [],
        timestamp: 1
    ))

    system.windows[0].frame.origin.x += 3
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDragged,
        position: BTPoint(x: 1, y: 400),
        button: 0,
        modifiers: [],
        timestamp: 2
    ))
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseUp,
        position: BTPoint(x: 1, y: 400),
        button: 0,
        modifiers: [],
        timestamp: 3
    ))

    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
}

@Test(.macOSTestApplication) @MainActor func singleWindowBentoDesktopWithoutATreeStillDragSnaps() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration()
    )
    controller.activeModeProvider = { _ in .bento }
    controller.bentoStateProvider = { _ in BentoLayoutState() }
    var bentoStartAttempts = 0
    controller.bentoDragBeganHandler = { _, _, _ in
        bentoStartAttempts += 1
        // A new one-window desktop has no Bento tree to freeze.
        return false
    }
    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDown, position: BTPoint(x: 300, y: 220),
        button: 0, modifiers: [], timestamp: 1
    ))
    system.windows[0].frame.origin.x += 3
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDragged, position: BTPoint(x: 1, y: 400),
        button: 0, modifiers: [], timestamp: 2
    ))
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseUp, position: BTPoint(x: 1, y: 400),
        button: 0, modifiers: [], timestamp: 3
    ))
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    #expect(bentoStartAttempts == 0)
    #expect(!controller.isGestureActive)
}

/// The overlay is the only decision. The release position cannot choose a
/// new target, but a suppression modifier held at release still cancels.
@Test(.macOSTestApplication, arguments: [1.0, 500.0, 999.0], [false, true])
@MainActor func snapReleaseCommitsTheShownDropUnlessSuppressed(x: Double, suppressed: Bool) {
    let system = FakeWindowSystem()
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: BetterTileConfiguration())
    controller.setUsesSharedGestureEvents(true)
    func send(_ kind: GlobalGestureEventKind, x: Double, y: Double, modifiers: ShortcutModifiers = []) {
        controller.handleSharedGestureEvent(GlobalGestureEvent(kind: kind, position: BTPoint(x: x, y: y), button: 0, modifiers: modifiers, timestamp: 1))
    }
    send(.leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 3
    let dragged = system.windows[0].frame
    send(.leftMouseDragged, x: 1, y: 400)
    send(.leftMouseUp, x: x, y: 400, modifiers: suppressed ? .option : [])
    if suppressed {
        #expect(system.windows[0].frame == dragged)
        #expect(system.frameWriteCounts.isEmpty)
    } else {
        #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    }
}

@Test(.macOSTestApplication) @MainActor func centerSnapPreservesTheDraggedWindowsSize() {
    let system = FakeWindowSystem()
    var configuration = BetterTileConfiguration()
    configuration.snapAreaBindings = [SnapAreaBinding(area: .left, action: .center)]
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: configuration)
    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(GlobalGestureEvent(kind: .leftMouseDown, position: BTPoint(x: 300, y: 220), button: 0, modifiers: [], timestamp: 1))
    system.windows[0].frame.origin.x += 3
    controller.handleSharedGestureEvent(GlobalGestureEvent(kind: .leftMouseDragged, position: BTPoint(x: 1, y: 400), button: 0, modifiers: [], timestamp: 2))
    controller.handleSharedGestureEvent(GlobalGestureEvent(kind: .leftMouseUp, position: BTPoint(x: 1, y: 400), button: 0, modifiers: [], timestamp: 3))
    #expect(system.windows[0].frame == BTRect(x: 200, y: 200, width: 600, height: 400))
}

@Test(.macOSTestApplication) @MainActor func cancellingSharedGesturePreventsSnapPlacement() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration()
    )
    controller.setUsesSharedGestureEvents(true)

    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDown,
        position: BTPoint(x: 300, y: 220),
        button: 0,
        modifiers: [],
        timestamp: 1
    ))
    system.windows[0].frame.origin.x += 3
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDragged,
        position: BTPoint(x: 1, y: 400),
        button: 0,
        modifiers: [],
        timestamp: 2
    ))

    controller.cancel()
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseUp,
        position: BTPoint(x: 1, y: 400),
        button: 0,
        modifiers: [],
        timestamp: 3
    ))

    #expect(system.windows[0].frame == BTRect(x: 203, y: 200, width: 600, height: 400))
}

@Test(.macOSTestApplication) @MainActor func failedTapHandsActiveSnapToNSEventWithoutDuplicatePlacement() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration()
    )
    controller.setUsesSharedGestureEvents(true)

    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(
            kind: kind,
            position: kind == .leftMouseDown
                ? BTPoint(x: 300, y: 220)
                : BTPoint(x: 1, y: 400),
            button: 0,
            modifiers: [],
            timestamp: timestamp
        )
    }

    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    system.windows[0].frame.origin.x += 3
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 2))
    controller.setUsesSharedGestureEvents(false)
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 3))
    controller.receive(event(.leftMouseUp, timestamp: 3), from: .nsEvent)

    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    #expect(system.frameWriteCounts[WindowID(rawValue: "focused")] == 1)
}

@Test(.macOSTestApplication) func bentoSwapSupportsTallerUnifiedToolbarsWithoutEnteringWindowContent() {
    let frame = BTRect(x: 100, y: 100, width: 500, height: 400)
    #expect(BentoSwapDragRegion.isTitleBarStart(BTPoint(x: 200, y: 112), in: frame))
    #expect(BentoSwapDragRegion.isTitleBarStart(BTPoint(x: 200, y: 170), in: frame))
    #expect(!BentoSwapDragRegion.isTitleBarStart(BTPoint(x: 200, y: 190), in: frame))
    #expect(!BentoSwapDragRegion.isTitleBarStart(BTPoint(x: 104, y: 112), in: frame))
    #expect(!BentoSwapDragRegion.isTitleBarStart(BTPoint(x: 596, y: 112), in: frame))
}

@Test(.macOSTestApplication) func bentoDragResolvesTheWindowUnderThePointerWhenFocusIsStale() throws {
    let displayID = DisplayID(rawValue: "main")
    let staleFocus = WindowSnapshot(
        id: WindowID(rawValue: "stale"),
        processIdentifier: 1,
        frame: BTRect(x: 0, y: 100, width: 400, height: 400),
        displayID: displayID
    )
    let dragged = WindowSnapshot(
        id: WindowID(rawValue: "dragged"),
        processIdentifier: 2,
        frame: BTRect(x: 500, y: 100, width: 400, height: 400),
        displayID: displayID
    )

    let resolved = try #require(BentoDragWindowResolver.window(
        at: BTPoint(x: 650, y: 120),
        focusedWindow: staleFocus,
        visibleWindows: [staleFocus, dragged]
    ))
    #expect(resolved.id == dragged.id)
}

@Test(.macOSTestApplication) func bentoDragPrefersTheFocusedWindowWhenTitleBarsOverlap() throws {
    let displayID = DisplayID(rawValue: "main")
    let focused = WindowSnapshot(
        id: WindowID(rawValue: "focused"),
        processIdentifier: 1,
        frame: BTRect(x: 100, y: 100, width: 500, height: 400),
        displayID: displayID
    )
    let behind = WindowSnapshot(
        id: WindowID(rawValue: "behind"),
        processIdentifier: 2,
        frame: BTRect(x: 150, y: 100, width: 400, height: 400),
        displayID: displayID
    )

    let resolved = try #require(BentoDragWindowResolver.window(
        at: BTPoint(x: 250, y: 120),
        focusedWindow: focused,
        visibleWindows: [behind, focused]
    ))
    #expect(resolved.id == focused.id)
}

@Test(.macOSTestApplication) func windowDragGateRequiresTheOriginalCandidateToActuallyMove() {
    let displayID = DisplayID(rawValue: "main")
    let original = WindowSnapshot(
        id: WindowID(rawValue: "dragged"),
        processIdentifier: 1,
        frame: BTRect(x: 100, y: 100, width: 500, height: 400),
        displayID: displayID
    )
    let other = WindowSnapshot(
        id: WindowID(rawValue: "focused-later"),
        processIdentifier: 2,
        frame: original.frame.offsetBy(dx: 20, dy: 20),
        displayID: displayID
    )
    var gate = WindowDragGate()

    #expect(gate.activate(with: other) == nil)
    gate.begin(with: original)
    #expect(gate.activate(with: original) == nil)
    #expect(gate.activate(with: other) == nil)

    var resized = original
    resized.frame.size.width += 20
    #expect(gate.activate(with: resized) == nil)

    var jittered = original
    jittered.frame = original.frame.offsetBy(dx: 1, dy: 1)
    #expect(gate.activate(with: jittered) == nil)

    var moved = original
    moved.frame = original.frame.offsetBy(dx: 2, dy: 0)
    #expect(gate.activate(with: moved) == original.id)
    #expect(gate.activate(with: nil) == original.id)
}

@Test(.macOSTestApplication) @MainActor func eventTapHandoffWaitsForTheActiveNSEventDrag() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration()
    )
    let windowID = WindowID(rawValue: "focused")

    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(
            kind: kind,
            position: kind == .leftMouseDown
                ? BTPoint(x: 300, y: 220)
                : BTPoint(x: 1, y: 400),
            button: 0,
            modifiers: [],
            timestamp: timestamp
        )
    }

    // The tap starts the drag, then fails, so NSEvent monitors take the gesture.
    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    system.windows[0].frame.origin.x += 3
    controller.setUsesSharedGestureEvents(false)
    controller.receive(event(.leftMouseDragged, timestamp: 2), from: .nsEvent)
    #expect(controller.isGestureActive)

    // The tap becomes available again while that NSEvent drag is still running.
    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 3))
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 4))
    #expect(controller.isGestureActive)
    #expect(system.windows[0].frame == BTRect(x: 203, y: 200, width: 600, height: 400))

    // The NSEvent up finishes the gesture exactly once.
    controller.receive(event(.leftMouseUp, timestamp: 5), from: .nsEvent)
    #expect(!controller.isGestureActive)
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    #expect(system.frameWriteCounts[windowID] == 1)

    // The deferred handoff applies, so the next gesture uses the event tap.
    system.windows[0].frame = BTRect(x: 200, y: 200, width: 600, height: 400)
    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 6))
    system.windows[0].frame.origin.x += 3
    controller.handleSharedGestureEvent(event(.leftMouseDragged, timestamp: 7))
    controller.handleSharedGestureEvent(event(.leftMouseUp, timestamp: 8))

    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    #expect(system.frameWriteCounts[windowID] == 2)
}

@Test(.macOSTestApplication) @MainActor func stoppingDuringADeferredHandoffDoesNotEnableTheEventTap() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration()
    )

    func event(_ kind: GlobalGestureEventKind, timestamp: UInt64) -> GlobalGestureEvent {
        GlobalGestureEvent(
            kind: kind,
            position: kind == .leftMouseDown
                ? BTPoint(x: 300, y: 220)
                : BTPoint(x: 1, y: 400),
            button: 0,
            modifiers: [],
            timestamp: timestamp
        )
    }

    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 1))
    system.windows[0].frame.origin.x += 3
    controller.setUsesSharedGestureEvents(false)
    controller.receive(event(.leftMouseDragged, timestamp: 2), from: .nsEvent)
    controller.setUsesSharedGestureEvents(true)

    controller.stop()

    // The cleared handoff must not switch the source back to the event tap.
    controller.handleSharedGestureEvent(event(.leftMouseDown, timestamp: 3))
    #expect(!controller.isGestureActive)
    #expect(system.windows[0].frame == BTRect(x: 203, y: 200, width: 600, height: 400))
}

@Test(.macOSTestApplication) @MainActor func dragSnapEvaluatesOnlyTheNewestSampleEachDisplayFrameAndFlushesRelease() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration(),
        displayTicks: ResizeDisplayLink(automatic: false)
    )
    controller.setUsesSharedGestureEvents(true)
    func send(_ kind: GlobalGestureEventKind, x: Double) {
        controller.handleSharedGestureEvent(GlobalGestureEvent(kind: kind, position: BTPoint(x: x, y: 400), button: 0, modifiers: [], timestamp: 1))
    }
    controller.handleSharedGestureEvent(GlobalGestureEvent(kind: .leftMouseDown, position: BTPoint(x: 300, y: 220), button: 0, modifiers: [], timestamp: 1))
    system.windows[0].frame.origin.x += 3
    send(.leftMouseDragged, x: 400)
    // The first sample resolves the window immediately.
    #expect(controller.isGestureActive)
    #expect(!controller.hasPendingDragSample)
    send(.leftMouseDragged, x: 200)
    send(.leftMouseDragged, x: 1)
    #expect(controller.hasPendingDragSample)
    controller.displayTick()
    #expect(!controller.hasPendingDragSample)
    // Release commits the shown drop. A queued sample the overlay never
    // showed does not change it.
    send(.leftMouseDragged, x: 500)
    send(.leftMouseUp, x: 500)
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    #expect(!controller.hasPendingDragSample)
}

@Test(.macOSTestApplication) @MainActor func exposedDragStartsDisplayTicksBeforeConsumingQueuedSamples() {
    let system = FakeWindowSystem()
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration(), displayTicks: ticks
    )
    controller.setUsesSharedGestureEvents(true)
    // Both Dock and Stage Manager use this admission after resolving exposure.
    controller.beginExposedWindowDrag(with: system.windows[0])
    system.windows[0].frame.origin.x += 3
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDragged, position: BTPoint(x: 1, y: 400),
        button: 0, modifiers: [], timestamp: 1
    ))
    #expect(controller.hasPendingDragSample)
    ticks.fire()
    #expect(!controller.hasPendingDragSample)
    #expect(system.frameWriteCounts.isEmpty)
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseUp, position: BTPoint(x: 1, y: 400),
        button: 0, modifiers: [], timestamp: 2
    ))
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    controller.cancel()
    ticks.fire()
    #expect(!controller.hasPendingDragSample)
}

@MainActor private final class DragPacingPanel: NSPanel {
    override func orderFrontRegardless() {}
}

@MainActor private func beginPacedDrag(_ system: FakeWindowSystem, ticks: ResizeDisplayLink) -> DragSnapController {
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system), configuration: .init(), displayTicks: ticks,
        previewPanelFactory: {
            DragPacingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        }
    )
    controller.primaryButtonIsPressed = { true }
    controller.addGlobalMonitor = { _, _ in nil }
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 3
    send(controller, .leftMouseDragged, x: 400)
    return controller
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func dragPacingReadsDisplaysOncePerEvaluation(crossesEdge: Bool) {
    let (system, first, second) = sideBySideDisplays()
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = beginPacedDrag(system, ticks: ticks)
    defer { controller.cancel() }
    #expect(controller.pacingDisplayID == first)
    for i in 0..<100 {
        let onSecond = crossesEdge && i % 2 == 1
        send(controller, .leftMouseDragged, x: onSecond ? 1000 : 999.5)
        #expect(controller.pacingDisplayID == (onSecond ? second : first))
    }
    #expect(system.displayReads == 1)
    #expect(controller.dropTarget == nil)
    ticks.fire()
    #expect(system.displayReads == 2)
    #expect(controller.dropTarget?.displayID == (crossesEdge ? second : first))
    #expect(!controller.hasPendingDragSample)
}

@Test(.macOSTestApplication) @MainActor func dragPacingRefreshesDisplayOwnershipAtPreview() {
    let (system, first, second) = sideBySideDisplays()
    let added = system.availableDisplays.removeLast()
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = beginPacedDrag(system, ticks: ticks)
    system.availableDisplays.append(added)
    // Moving outside the previous bounds finds the new display immediately.
    send(controller, .leftMouseDragged, x: 1500)
    #expect(controller.pacingDisplayID == second)
    send(controller, .leftMouseDragged, x: 1000)
    #expect(controller.pacingDisplayID == second)
    system.availableDisplays.removeLast()
    ticks.fire()
    #expect(controller.pacingDisplayID == first)
    #expect(controller.dropTarget?.displayID == first)
    send(controller, .leftMouseUp, x: 400)
    #expect(controller.pacingDisplayID == nil)
    #expect(system.windows[0].frame == BTRect(x: 500, y: 0, width: 500, height: 800))
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func dragPacingDiscardsDisplaysOnSuspensionOrCancellation(suspend: Bool) {
    let (system, first, _) = sideBySideDisplays()
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = beginPacedDrag(system, ticks: ticks)
    defer { controller.cancel() }
    send(controller, .leftMouseDragged, x: 1000, modifiers: .option)
    if suspend { controller.suspendForDesktopChange() } else { controller.cancel() }
    ticks.fire()
    #expect(controller.pacingDisplayID == nil)
    #expect(!controller.hasPendingDragSample)
    system.availableDisplays.removeLast()
    // Neither a suppressed sample nor an exposed drag evaluates a preview yet.
    if suspend {
        controller.resumeAfterDesktopChange()
    } else {
        controller.beginExposedWindowDrag(with: system.windows[0])
        send(controller, .leftMouseDragged, x: 1000)
    }
    #expect(controller.pacingDisplayID == first)
    #expect(system.frameWriteCounts.isEmpty)
}

@Test(.macOSTestApplication) @MainActor func dragPacingDoesNotSupplyTheWorkAreaForAFlick() {
    let system = FakeWindowSystem()
    let controller = beginPacedDrag(system, ticks: ResizeDisplayLink(automatic: false))
    send(controller, .leftMouseDragged, x: 1)
    system.availableDisplays[0].visibleFrame = BTRect(x: 0, y: 20, width: 1000, height: 780)
    send(controller, .leftMouseUp, x: 1)
    #expect(system.windows[0].frame == BTRect(x: 0, y: 20, width: 500, height: 780))
    #expect(controller.pacingDisplayID == nil)
}

@Test(.macOSTestApplication) @MainActor func dragPacingFollowsTheDisplayUnderThePointer() {
    let system = FakeWindowSystem()
    let secondaryID = DisplayID(rawValue: "secondary")
    system.availableDisplays.append(DisplaySnapshot(
        id: secondaryID,
        frame: BTRect(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: BTRect(x: 1000, y: 0, width: 1000, height: 800),
        isMain: false
    ))
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = DragSnapController(
        coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration(), displayTicks: ticks
    )
    controller.setUsesSharedGestureEvents(true)
    controller.beginExposedWindowDrag(with: system.windows[0])
    func drag(at x: Double) {
        controller.handleSharedGestureEvent(GlobalGestureEvent(
            kind: .leftMouseDragged, position: BTPoint(x: x, y: 400),
            button: 0, modifiers: [], timestamp: 1
        ))
    }
    drag(at: 1500)
    #expect(controller.pacingDisplayID == secondaryID)
    ticks.fire()
    #expect(!controller.hasPendingDragSample)
    drag(at: 1501)
    ticks.fire()
    #expect(!controller.hasPendingDragSample)
    drag(at: 500)
    #expect(controller.pacingDisplayID == system.availableDisplays[0].id)
    ticks.fire()
    #expect(!controller.hasPendingDragSample)
    controller.cancel()
    #expect(controller.pacingDisplayID == nil)
}

@Test(.macOSTestApplication, arguments: ["restart", "configuration", "replacement"]) @MainActor
func queuedDragEscapeCannotCancelAReplacementGesture(retirement: String) async throws {
    let system = FakeWindowSystem()
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration(), displayTicks: ResizeDisplayLink(automatic: false))
    var escape: ((NSEvent) -> Void)?
    controller.addGlobalMonitor = { mask, handler in
        if mask.contains(.keyDown) { escape = handler }
        return NSObject()
    }
    controller.removeEventMonitor = { _ in }
    controller.setUsesSharedGestureEvents(true)
    controller.start()
    defer { controller.stop() }
    let down = GlobalGestureEvent(kind: .leftMouseDown, position: BTPoint(x: 300, y: 220), button: 0, modifiers: [], timestamp: 1)
    controller.handleSharedGestureEvent(down)
    #expect(controller.isGestureActive)
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                             windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53))
    #expect(escape != nil)
    escape?(event)
    switch retirement {
    case "configuration":
        controller.configuration.snappingEnabled = false
        controller.configuration.snappingEnabled = true
    case "replacement": controller.cancel()
    default:
        controller.stop()
        controller.start()
    }
    controller.handleSharedGestureEvent(down)
    for _ in 0..<20 { await Task.yield() }
    #expect(controller.isGestureActive)
    #expect(escape != nil)
    escape?(event)
    for _ in 0..<20 { await Task.yield() }
    #expect(!controller.isGestureActive)
}

@Test(.macOSTestApplication) @MainActor func retiredFallbackReleaseCannotEndANewDragAfterEventTapHandoff() async throws {
    let system = FakeWindowSystem()
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration(), displayTicks: ResizeDisplayLink(automatic: false))
    var release: ((NSEvent) -> Void)?
    controller.addGlobalMonitor = { mask, handler in
        if mask.contains(.leftMouseUp) { release = handler }
        return NSObject()
    }
    controller.removeEventMonitor = { _ in }
    controller.start()
    defer { controller.stop() }
    let down = GlobalGestureEvent(kind: .leftMouseDown, position: BTPoint(x: 300, y: 220), button: 0, modifiers: [], timestamp: 1)
    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(down)
    controller.setUsesSharedGestureEvents(false)
    #expect(controller.isGestureActive)
    let event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 2,
                                               windowNumber: 0, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
    #expect(release != nil)
    release?(event)
    controller.cancel()
    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(down)
    controller.setUsesSharedGestureEvents(false)
    for _ in 0..<20 { await Task.yield() }
    #expect(controller.isGestureActive)
    release?(event)
    for _ in 0..<20 { await Task.yield() }
    #expect(!controller.isGestureActive)
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func tabbedSnapGestureUsesMouseDownFrameAndPlansItsFixedZonePreview(available: Bool) async throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let source = system.windows[0].id
    let initialFrame = system.windows[0].frame
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: BetterTileConfiguration())
    controller.activeModeProvider = { _ in .tabbed }
    let layout = BentoLayoutState(root: .partition(BentoPartition(axis: .vertical,
        children: [.leaf(source), .leaf(system.windows[1].id)])))
    controller.bentoStateProvider = { _ in layout }
    let previewFrame = BTRect(x: available ? 12000 : 14000, y: 34, width: 497, height: 766)
    let previousPanels = Set(NSApplication.shared.windows.map(\.windowNumber))
    var capturedFrame: BTRect?
    var previews: [BentoDragOutcome] = []
    var dropped: LayoutDragEnd?
    controller.bentoDragBeganHandler = { _, id, frame in
        #expect(id == source)
        capturedFrame = frame
        return true
    }
    controller.bentoPreviewHandler = { _, id, outcome in
        previews.append(outcome)
        return available ? prepared(outcome, [Placement(windowID: id, frame: previewFrame)])
            : .invalid(reason: "No plan")
    }
    controller.bentoDragEndedHandler = { _, _, outcome in dropped = outcome }
    controller.setUsesSharedGestureEvents(true)
    controller.handleSharedGestureEvent(GlobalGestureEvent(kind: .leftMouseDown,
        position: BTPoint(x: initialFrame.minX + 100, y: initialFrame.minY + 20), button: 0, modifiers: [], timestamp: 1))
    system.windows[0].frame.origin.x += 30
    controller.handleSharedGestureEvent(GlobalGestureEvent(kind: .leftMouseDragged,
        position: BTPoint(x: 1, y: 400), button: 0, modifiers: [], timestamp: 2))
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while previews.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    let mainFrame = try #require(NSScreen.screens.first?.frame)
    let expected = CoordinateConverter.toAppKit(previewFrame, mainScreenFrame: mainFrame)
        .insetBy(dx: BentoPreviewMetrics.motionPanelInset, dy: BentoPreviewMetrics.motionPanelInset)
    // Inspect only this test application's newly created preview panels.
    // The synthetic preview is off-screen; no foreign window/AX is involved.
    let shown = NSApplication.shared.windows.contains {
        !previousPanels.contains($0.windowNumber) && $0.isVisible
            && $0.contentView is PlacementWireframeView && $0.frame.equalTo(expected)
    }
    #expect(shown == available)
    controller.handleSharedGestureEvent(GlobalGestureEvent(kind: .leftMouseUp,
        position: BTPoint(x: 1, y: 400), button: 0, modifiers: [], timestamp: 3))
    #expect(capturedFrame == initialFrame)
    #expect(previews.contains { if case .snap(action: .leftHalf, frame: _) = $0 { true } else { false } })
    // An unavailable plan is invalid feedback: release applies nothing and
    // reports why.
    guard available else {
        #expect(dropped == .failed(reason: "No plan"))
        return
    }
    guard case .snap(action: .leftHalf, frame: _) = committedOutcome(dropped) else {
        Issue.record("Expected the same fixed-zone command on release"); return
    }
}

@MainActor private final class CountingSnapPanel: NSPanel {
    var currentFrame = CGRect.zero
    var applyFrame: (CGRect) -> CGRect = { $0 }
    var scale: CGFloat = 2
    var lastAnimated = false
    var frameWrites = 0
    var frontOrders = 0
    var shown = false
    var displayedInvalid: Bool?

    override var frame: CGRect { currentFrame }
    override var backingScaleFactor: CGFloat { scale }
    override var isVisible: Bool { shown }
    override func setFrame(_ frameRect: NSRect, display flag: Bool, animate: Bool) {
        frameWrites += 1
        lastAnimated = animate
        currentFrame = applyFrame(frameRect)
        if flag { displayIfNeeded() }
    }
    override func displayIfNeeded() {
        displayedInvalid = (contentView as? PlacementWireframeView)?.isInvalid
    }
    override func orderFrontRegardless() { frontOrders += 1; shown = true }
    override func orderOut(_ sender: Any?) { shown = false }
}

@Test(.macOSTestApplication) @MainActor func snapPreviewRecognizesOnlyConfirmedWholePointRounding() {
    let panel = CountingSnapPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
    let preview = SnapPreviewPanel(capturePolicy: OverlayCapturePolicy()) { panel }
    var target = BTRect(x: -810.5, y: 112.25, width: 1801.0 / 3, height: 412.5)
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    func show(invalid: Bool = false) {
        preview.show(frame: target, invalid: invalid, mainScreenFrame: screen)
    }
    panel.applyFrame = { frame in
        CGRect(x: floor(frame.minX), y: floor(frame.minY), width: ceil(frame.width), height: ceil(frame.height))
    }

    show()
    let settled = panel.frame
    for _ in 0..<5 { show() }
    show(invalid: true)
    #expect(panel.frameWrites == 1)
    #expect(panel.frontOrders == 7)
    #expect(panel.displayedInvalid == true)

    panel.currentFrame.origin.x += 1
    show()
    #expect(panel.frameWrites == 2)
    #expect(panel.frame == settled)
    #expect(panel.displayedInvalid == false)

    // Different targets still get their own write even if both round to the same frame.
    target.origin.x += 0.125
    show()
    #expect(panel.frameWrites == 3)
    #expect(panel.frame == settled)
    preview.hide()
    show()
    #expect(panel.frameWrites == 4)

    // An unrelated correction must not be accepted as rounding.
    panel.applyFrame = { $0.offsetBy(dx: 1, dy: 0) }
    target.origin.x += 1
    show()
    show()
    #expect(panel.frameWrites == 6)
    preview.hide()
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func snapPreviewWaitsForFractionalTargetsToSettle(reduceMotion: Bool) throws {
    let panel = CountingSnapPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
    let preview = SnapPreviewPanel(capturePolicy: OverlayCapturePolicy()) { panel }
    defer { preview.hide() }
    var screen = try #require(NSScreen.screens.first).frame
    let target = BTRect(x: screen.midX - 180.5, y: screen.height / 2 - 100, width: 361.5, height: 201.5)
    func show() {
        preview.show(frame: target, invalid: false, mainScreenFrame: screen, reduceMotion: { reduceMotion })
    }
    let initial = CGRect(x: floor(target.minX + 5), y: floor(screen.maxY - target.maxY + 5),
                         width: 352, height: 192)
    panel.currentFrame = initial.offsetBy(dx: 40, dy: 0)
    panel.applyFrame = { _ in initial.offsetBy(dx: 10, dy: 0) }
    show()
    panel.applyFrame = { _ in initial }
    show()
    #expect(panel.frameWrites == 2)
    #expect(panel.lastAnimated == !reduceMotion)
    show()
    let settledWrites = reduceMotion ? 2 : 3
    #expect(panel.frameWrites == settledWrites)
    show()
    #expect(panel.frameWrites == settledWrites)

    panel.scale = 1
    show()
    #expect(panel.frameWrites == settledWrites + 1)
    show()
    #expect(panel.frameWrites == settledWrites + 1)

    screen.size.height += 80
    panel.applyFrame = { _ in initial.offsetBy(dx: 0, dy: 80) }
    show()
    #expect(panel.frameWrites == settledWrites + 2)
    #expect(panel.frame == initial.offsetBy(dx: 0, dy: 80))
}

@Test(.macOSTestApplication) @MainActor func snapPreviewSkipsOnlySettledFrameWrites() {
    let panel = CountingSnapPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
    let preview = SnapPreviewPanel(capturePolicy: OverlayCapturePolicy()) { panel }
    let target = BTRect(x: 12000, y: 100, width: 600, height: 400)
    var screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    func show(invalid: Bool = false) {
        preview.show(frame: target, invalid: invalid, mainScreenFrame: screen)
    }

    show()
    let settled = panel.frame
    for _ in 0..<5 { show() }
    #expect(panel.frameWrites == 1)
    #expect(panel.frontOrders == 6)
    show(invalid: true)
    #expect(panel.displayedInvalid == true)
    show()
    #expect(panel.displayedInvalid == false)
    #expect(panel.frameWrites == 1)

    // A repeated target still needs a write if the panel hasn't reached it.
    panel.currentFrame.origin.x += 1
    show()
    #expect(panel.frame == settled)
    #expect(panel.frameWrites == 2)
    screen.size.height += 100
    show()
    #expect(panel.frame == settled.offsetBy(dx: 0, dy: 100))
    preview.hide()
    #expect(!panel.isVisible)
    show()
    #expect(panel.isVisible)
    #expect(panel.frontOrders == 11)
}

@Test(.macOSTestApplication) @MainActor func tabbedSnapRepeatedTicksRetainPreviewPanelsAndClearTransitions() async throws {
    for (competingCenter, acceptsCenter) in [(false, false), (true, false), (true, true)] {
        try await checkSnapPreviewRetention(competingCenter: competingCenter, acceptsCenter: acceptsCenter)
    }
}

@MainActor private func checkSnapPreviewRetention(competingCenter: Bool, acceptsCenter: Bool) async throws {
    let system = FakeWindowSystem()
    system.availableDisplays[0].frame.origin.x = 12000
    system.availableDisplays[0].visibleFrame.origin.x = 12000
    system.windows[0].frame.origin.x += 12000
    for name in ["corner", "right"] {
        var window = system.windows[0]
        window.id = WindowID(rawValue: name)
        system.windows.append(window)
    }
    let source = system.windows[0].id, corner = system.windows[1].id, right = system.windows[2].id
    let layout = BentoLayoutState(root: .partition(BentoPartition(axis: .vertical, children: [
        .partition(BentoPartition(axis: .horizontal, children: [.leaf(corner), .leaf(source)], ratios: [0.1, 0.9])),
        .leaf(right)
    ], ratios: [0.1, 0.9])), metrics: BentoLayoutMetrics(paneGap: 0))
    var configuration = BetterTileConfiguration()
    configuration.bentoSwapHoverDelay = 1
    configuration.snapAreaBindings = [SnapAreaBinding(area: .left, action: .rightHalf),
        SnapAreaBinding(area: .topLeft, action: .rightHalf), SnapAreaBinding(area: .right, action: .leftHalf)]
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
        configuration: configuration, displayTicks: ticks)
    defer { controller.cancel() }
    controller.activeModeProvider = { _ in .tabbed }
    controller.bentoStateProvider = { _ in layout }
    controller.bentoDragBeganHandler = { _, _, _ in true }
    var available = true
    var calls = 0
    var centerCalls = 0
    var centerEnteredAt: TimeInterval?
    controller.bentoPreviewHandler = { _, _, outcome in
        if case .swap = outcome {
            centerCalls += 1
            if let centerEnteredAt {
                #expect(ProcessInfo.processInfo.systemUptime - centerEnteredAt >= configuration.bentoSwapHoverDelay - 0.01)
            }
            return acceptsCenter ? prepared(outcome, [Placement(windowID: source, frame: BTRect(x: 12000, y: 0, width: 100, height: 80))])
                : .invalid(reason: "No swap")
        }
        guard available, case let .snap(action, _) = outcome else { return .invalid(reason: "No snap") }
        calls += 1
        let x = action == .rightHalf ? 12500.0 : 12000.0
        return prepared(outcome, [Placement(windowID: source, frame: BTRect(x: x, y: 34, width: 500, height: 766)),
                Placement(windowID: corner, frame: BTRect(x: 12300, y: 34, width: 200, height: 300)),
                Placement(windowID: right, frame: BTRect(x: 12300, y: 400, width: 200, height: 300))])
    }
    controller.setUsesSharedGestureEvents(true)
    let owner = NSUserInterfaceItemIdentifier(UUID().uuidString)
    func panels() -> [NSWindow] {
        NSApplication.shared.windows.filter {
            $0.identifier == owner && $0.isVisible && $0.contentView is PlacementWireframeView
        }
    }
    func send(_ kind: GlobalGestureEventKind, _ point: BTPoint) {
        let previous = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        controller.handleSharedGestureEvent(GlobalGestureEvent(kind: kind, position: point,
            button: 0, modifiers: [], timestamp: 1))
        ticks.fire()
        for panel in NSApplication.shared.windows where !previous.contains(ObjectIdentifier(panel))
                && panel.contentView is PlacementWireframeView { panel.identifier = owner }
    }
    send(.leftMouseDown, BTPoint(x: 12300, y: 220))
    system.windows[0].frame.origin.x += 30
    let point = competingCenter ? BTPoint(x: 12050, y: 40) : BTPoint(x: 12001, y: 400)
    if competingCenter {
        let cornerFrame = try #require(layout.placements(in: system.availableDisplays[0].visibleFrame).first { $0.windowID == corner }?.frame)
        #expect(cornerFrame.contains(point))
        #expect(BentoPaneDropPosition.resolve(point, in: cornerFrame) == .center)
    }
    send(.leftMouseDragged, point)
    let first = panels()
    #expect(first.count == 3)
    let identities = Set(first.map(ObjectIdentifier.init))
    for _ in 0..<5 { send(.leftMouseDragged, point) }
    #expect(calls == 6)
    #expect(Set(panels().map(ObjectIdentifier.init)) == identities)
    // Changed target keeps the owned panels; invalid/exit/cancel must hide them.
    configuration.snapAreaBindings = [SnapAreaBinding(area: .left, action: .leftHalf),
        SnapAreaBinding(area: .topLeft, action: .leftHalf)]
    controller.configuration = configuration
    send(.leftMouseDragged, point)
    #expect(Set(panels().map(ObjectIdentifier.init)) == identities)
    // An unavailable plan keeps only the snap area's frame, as invalid
    // feedback, and records no committable drop.
    available = false
    send(.leftMouseDragged, point)
    #expect(panels().count == 1)
    #expect(panels().allSatisfy { ($0.contentView as? PlacementWireframeView)?.isInvalid == true })
    if case .layout = controller.dropTarget?.drop { Issue.record("Invalid feedback must not be committable") }
    available = true
    send(.leftMouseDragged, point)
    #expect(panels().count == 3)
    #expect(panels().allSatisfy { ($0.contentView as? PlacementWireframeView)?.isInvalid == false })
    send(.leftMouseDragged, BTPoint(x: 13001, y: 400))
    #expect(panels().isEmpty)
    centerEnteredAt = ProcessInfo.processInfo.systemUptime
    send(.leftMouseDragged, point)
    #expect(panels().count == 3)
    if competingCenter {
        let waitingPanels = Set(panels().map(ObjectIdentifier.init))
        // Pass the cue-arm delay while the configured center-hover delay is
        // still pending. The fixed-zone preview must retain ownership.
        try await Task.sleep(for: .milliseconds(180))
        send(.leftMouseDragged, point)
        if ProcessInfo.processInfo.systemUptime - (centerEnteredAt ?? 0) < configuration.bentoSwapHoverDelay {
            #expect(centerCalls == 0)
            #expect(Set(panels().map(ObjectIdentifier.init)) == waitingPanels)
        } else {
            // A busy main actor can resume this task after the full hover
            // delay. The callback above still verifies it never arms early.
            #expect(panels().isEmpty)
        }
        // Count polling steps, not wall-clock time. Other tests can block the
        // main actor for seconds; the hover task needs its turn after that.
        for _ in 0..<500 where centerCalls == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(centerCalls == 1)
        #expect(panels().isEmpty)
        var dropped: LayoutDragEnd?
        controller.bentoDragEndedHandler = { _, _, end in dropped = end }
        send(.leftMouseUp, point)
        guard acceptsCenter else {
            // The invalid swap cue is not a drop.
            #expect(dropped == .failed(reason: "No swap"))
            return
        }
        guard case .swap(targetWindowID: corner) = committedOutcome(dropped) else {
            Issue.record("Center hover must win after its delay"); return
        }
    }
    controller.cancel()
    #expect(panels().isEmpty)
    #expect(system.frameWriteCounts.isEmpty)
}

@Test(.macOSTestApplication, arguments: ["member", "member-no-zone", "becomes-member", "float"]) @MainActor
func excludedTabbedMembersNeverUseRawNativeSnapping(membership: String) {
    let system = FakeWindowSystem()
    var configuration = BetterTileConfiguration()
    configuration.applicationRules.set(.excludeFromBento, for: "com.example.Test")
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: configuration,
                                        displayTicks: ResizeDisplayLink(automatic: false))
    defer { controller.cancel() }
    var isMember = membership.hasPrefix("member")
    controller.isTabbedMember = { _ in isMember }
    controller.activeModeProvider = { _ in .tabbed }
    controller.bentoStateProvider = { _ in BentoLayoutState(root: .leaf(system.windows[0].id)) }
    controller.setUsesSharedGestureEvents(true)
    var resultCount = 0
    controller.actionResultHandler = { _, _ in resultCount += 1 }
    let existing = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
    func send(_ kind: GlobalGestureEventKind, _ point: BTPoint) {
        controller.handleSharedGestureEvent(GlobalGestureEvent(kind: kind, position: point,
            button: 0, modifiers: [], timestamp: 1))
        controller.displayTick()
    }
    send(.leftMouseDown, BTPoint(x: 300, y: 220))
    system.windows[0].frame.origin.x += 3
    let draggedFrame = system.windows[0].frame
    let point = BTPoint(x: membership == "member-no-zone" ? 500 : 1, y: 400)
    send(.leftMouseDragged, point)
    if isMember {
        #expect(!NSApplication.shared.windows.contains {
            !existing.contains(ObjectIdentifier($0)) && $0.isVisible && $0.contentView is PlacementWireframeView
        })
    }
    if membership == "becomes-member" { isMember = true }
    send(.leftMouseUp, point)
    if membership == "float" {
        #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    } else {
        #expect(system.windows[0].frame == draggedFrame)
        #expect(system.frameWriteCounts.isEmpty)
        #expect(resultCount == 0)
    }
}

/// Live: a click on a browser's toolbar in a Tabbed pane with hidden tabs
/// started a drag at release. The drag tore the tab from its group, and the
/// release placed the group again, activating the window and closing the
/// popup the click opened. A click without drag samples starts no drag.
@Test(.macOSTestApplication) @MainActor func aClickWithoutDragSamplesStartsNoTabbedDrag() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: BetterTileConfiguration())
    controller.activeModeProvider = { _ in .tabbed }
    controller.bentoStateProvider = { _ in BentoLayoutState(root: .leaf(system.windows[0].id)) }
    controller.isTabbedMember = { _ in true }
    var began = 0
    var ended = 0
    controller.bentoDragBeganHandler = { _, _, _ in began += 1; return true }
    controller.bentoDragEndedHandler = { _, _, _ in ended += 1 }
    controller.setUsesSharedGestureEvents(true)
    let frame = system.windows[0].frame
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDown, position: BTPoint(x: 300, y: 220), button: 0, modifiers: [], timestamp: 1))
    #expect(controller.isGestureActive)
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseUp, position: BTPoint(x: 300, y: 220), button: 0, modifiers: [], timestamp: 2))
    #expect(began == 0)
    #expect(ended == 0)
    #expect(!controller.isGestureActive)
    #expect(system.windows[0].frame == frame)
}

/// Drag samples suppressed by the snap modifiers still make a drag. When
/// the modifiers are released before the button, the release snaps.
@Test(.macOSTestApplication) @MainActor func aReleaseAfterSuppressedDragSamplesStillSnaps() {
    let system = FakeWindowSystem()
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: BetterTileConfiguration())
    controller.setUsesSharedGestureEvents(true)
    func send(_ kind: GlobalGestureEventKind, x: Double, y: Double, modifiers: ShortcutModifiers = []) {
        controller.handleSharedGestureEvent(GlobalGestureEvent(kind: kind, position: BTPoint(x: x, y: y), button: 0, modifiers: modifiers, timestamp: 1))
    }
    send(.leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 3
    send(.leftMouseDragged, x: 1, y: 400, modifiers: .option)
    send(.leftMouseUp, x: 1, y: 400)
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
}

// MARK: - Drops at a shared display edge

/// Displays A (x 0-1000) and B (x 1000-2000) side by side.
@MainActor private func sideBySideDisplays() -> (FakeWindowSystem, DisplayID, DisplayID) {
    let system = FakeWindowSystem()
    let second = DisplayID(rawValue: "second")
    system.availableDisplays.append(DisplaySnapshot(
        id: second,
        frame: BTRect(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: BTRect(x: 1000, y: 0, width: 1000, height: 800)
    ))
    return (system, system.availableDisplays[0].id, second)
}

@MainActor private func send(
    _ controller: DragSnapController, _ kind: GlobalGestureEventKind, x: Double, y: Double = 400,
    modifiers: ShortcutModifiers = []
) {
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: kind, position: BTPoint(x: x, y: y), button: 0, modifiers: modifiers, timestamp: 1
    ))
}

/// The window's center has crossed to B while the pointer shows A's right
/// half. The drop is A's right half, wherever the button comes up, and the
/// coordinator checks it on A, not on the display of the window's center.
@Test(.macOSTestApplication, arguments: [998.0, 1001.0, 1000.0]) @MainActor
func dropAtASharedEdgeCommitsTheSnapAreaUnderThePointer(releaseX: Double) throws {
    let (system, first, second) = sideBySideDisplays()
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration())
    var results: [(DisplayID, Bool, String?)] = []
    controller.actionResultHandler = { results.append(($0, $1.isApplied, $1.failureReason)) }
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 300, y: 220)
    // macOS moved the window with the pointer: its center is now on B.
    system.windows[0].frame.origin.x = 750
    system.windows[0].displayID = second
    send(controller, .leftMouseDragged, x: 998)
    let shown = try #require(controller.dropTarget)
    #expect(shown.displayID == first)
    #expect(shown.drop == .snap(SnapTarget(action: .rightHalf, frame: BTRect(x: 500, y: 0, width: 500, height: 800))))
    send(controller, .leftMouseUp, x: releaseX)
    #expect(system.windows[0].frame == BTRect(x: 500, y: 0, width: 500, height: 800))
    #expect(system.windows[0].displayID == first)
    #expect(results.count == 1)
    #expect(results.first?.0 == first && results.first?.1 == true)
}

@Test(.macOSTestApplication) @MainActor func pointerOnASharedEdgeBelongsToExactlyOneDisplay() throws {
    let (system, first, second) = sideBySideDisplays()
    let displays = system.availableDisplays
    #expect(PointerDisplay.display(at: BTPoint(x: 1000, y: 400), in: displays)?.id == second)
    #expect(PointerDisplay.display(at: BTPoint(x: 999.5, y: 400), in: displays)?.id == first)
    // Outer edges still belong to the display they touch.
    #expect(PointerDisplay.display(at: BTPoint(x: 0, y: 0), in: displays)?.id == first)
    #expect(PointerDisplay.display(at: BTPoint(x: 2000, y: 800), in: displays)?.id == second)
    #expect(PointerDisplay.display(at: BTPoint(x: 2001, y: 400), in: displays) == nil)

    let stacked = [
        DisplaySnapshot(id: first, frame: BTRect(x: 0, y: 0, width: 1000, height: 800),
                        visibleFrame: BTRect(x: 0, y: 0, width: 1000, height: 800)),
        DisplaySnapshot(id: second, frame: BTRect(x: 0, y: 800, width: 1000, height: 800),
                        visibleFrame: BTRect(x: 0, y: 800, width: 1000, height: 800)),
    ]
    #expect(PointerDisplay.display(at: BTPoint(x: 500, y: 800), in: stacked)?.id == second)
    #expect(PointerDisplay.display(at: BTPoint(x: 500, y: 799.5), in: stacked)?.id == first)
}

@Test(.macOSTestApplication) @MainActor func dropAtAStackedEdgeCommitsTheUpperDisplaysBottomHalf() throws {
    let system = FakeWindowSystem()
    let first = system.availableDisplays[0].id
    let lower = DisplayID(rawValue: "lower")
    system.availableDisplays.append(DisplaySnapshot(
        id: lower,
        frame: BTRect(x: 0, y: 800, width: 1000, height: 800),
        visibleFrame: BTRect(x: 0, y: 800, width: 1000, height: 800)
    ))
    var configuration = BetterTileConfiguration()
    configuration.snapAreaBindings = [SnapAreaBinding(area: .bottom, action: .bottomHalf)]
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: configuration)
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.y = 700
    system.windows[0].displayID = lower
    send(controller, .leftMouseDragged, x: 500, y: 798)
    #expect(controller.dropTarget?.displayID == first)
    send(controller, .leftMouseUp, x: 500, y: 801)
    #expect(system.windows[0].frame == BTRect(x: 0, y: 400, width: 1000, height: 400))
    #expect(system.windows[0].displayID == first)
}

/// A flick shows no drop before the button comes up, so the release point is
/// evaluated once. A drag that showed a drop and then left it drops nothing.
@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func releaseEvaluatesThePointOnlyWhenNoDropWasShown(showedEarlier: Bool) {
    let system = FakeWindowSystem()
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration(),
                                        displayTicks: ResizeDisplayLink(automatic: false))
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 3
    let dragged = system.windows[0].frame
    send(controller, .leftMouseDragged, x: showedEarlier ? 1 : 500)
    if showedEarlier {
        #expect(controller.dropTarget != nil)
        send(controller, .leftMouseDragged, x: 500)
        controller.displayTick()
    }
    #expect(controller.dropTarget == nil)
    send(controller, .leftMouseUp, x: 1)
    if showedEarlier {
        #expect(system.windows[0].frame == dragged)
        #expect(system.frameWriteCounts.isEmpty)
    } else {
        #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
    }
}

/// The overlay shows the frame the window will really take: a minimum wider
/// than the half grows the frame from the snapped edge, on the drop's
/// display. Release writes that frame, even if the minimum it reads again is
/// larger, instead of failing after a valid overlay.
@Test(.macOSTestApplication) @MainActor func minimumSizeIsPartOfTheShownDrop() throws {
    let (system, first, second) = sideBySideDisplays()
    system.windows[0].constraints.minimumSize = BTSize(width: 700, height: 80)
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration())
    var results: [(Bool, String?)] = []
    controller.actionResultHandler = { results.append(($1.isApplied, $1.failureReason)) }
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x = 750
    system.windows[0].displayID = second
    send(controller, .leftMouseDragged, x: 998)
    let enlarged = BTRect(x: 300, y: 0, width: 700, height: 800)
    #expect(controller.dropTarget?.drop == .snap(SnapTarget(action: .rightHalf, frame: enlarged)))
    #expect(controller.dropTarget?.displayID == first)
    // A minimum measured on the other display arrives before the release.
    system.windows[0].constraints.minimumSize.width = 750
    send(controller, .leftMouseUp, x: 998)
    #expect(system.windows[0].frame == enlarged)
    #expect(results.count == 1 && results.first?.0 == true)
}

/// Bento state for two windows side by side on display A, with no gap.
@MainActor private func bentoController(
    _ system: FakeWindowSystem, preview: @escaping (BentoDragOutcome) -> LayoutDropPreview?
) -> (DragSnapController, () -> LayoutDragEnd?) {
    let source = system.windows[0].id, peer = system.windows[1].id
    let first = system.availableDisplays[0].id
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration(),
                                        displayTicks: ResizeDisplayLink(automatic: false))
    controller.activeModeProvider = { $0 == first ? .bento : nil }
    let layout = BentoLayoutState(root: .partition(BentoPartition(axis: .vertical,
        children: [.leaf(source), .leaf(peer)])), metrics: BentoLayoutMetrics(paneGap: 0))
    controller.bentoStateProvider = { $0 == first ? layout : nil }
    controller.bentoDragBeganHandler = { displayID, _, _ in displayID == first }
    controller.bentoPreviewHandler = { _, _, outcome in preview(outcome) }
    var dropped: LayoutDragEnd?
    controller.bentoDragEndedHandler = { _, _, end in dropped = end }
    controller.setUsesSharedGestureEvents(true)
    return (controller, { dropped })
}

/// A Bento drag whose window center crossed to B still drops the snap area
/// the pointer showed on A. The snap area at the screen edge wins over the
/// edge of the pane under it. The overlay shows the Bento plan for the snap,
/// with its gaps, and release commits that plan.
@Test(.macOSTestApplication) @MainActor func bentoDragAtASharedEdgeCommitsTheShownSnapPlan() throws {
    let (system, first, second) = sideBySideDisplays()
    system.addSecondWindow()
    let source = system.windows[0].id
    let planned = [Placement(windowID: source, frame: BTRect(x: 508, y: 8, width: 484, height: 784))]
    var previewed: [BentoDragOutcome] = []
    let (controller, dropped) = bentoController(system) { outcome in
        previewed.append(outcome)
        return prepared(outcome, planned)
    }
    defer { controller.cancel() }
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x = 750
    system.windows[0].displayID = second
    // The peer's pane is under the pointer, and the pointer is on its right edge.
    send(controller, .leftMouseDragged, x: 998)
    let snap = BentoDragOutcome.snap(action: .rightHalf, frame: BTRect(x: 500, y: 0, width: 500, height: 800))
    #expect(previewed == [snap])
    guard case let .layout(plan)? = controller.dropTarget?.drop else { Issue.record("Expected the snap plan"); return }
    #expect(controller.dropTarget?.displayID == first)
    #expect(plan.outcome == snap && plan.placements == planned)
    send(controller, .leftMouseUp, x: 1001)
    #expect(dropped() == .commit(plan))
}

/// A Bento snap whose plan cannot be made shows invalid feedback. Release
/// over it commits nothing and reports the reason.
@Test(.macOSTestApplication) @MainActor func bentoSnapWithoutAPlanIsInvalidFeedback() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let (controller, dropped) = bentoController(system) { _ in .invalid(reason: "Peers cannot fit.") }
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 30
    send(controller, .leftMouseDragged, x: 1)
    #expect(controller.dropTarget?.drop == .invalid(reason: "Peers cannot fit."))
    send(controller, .leftMouseUp, x: 1)
    #expect(dropped() == .failed(reason: "Peers cannot fit."))
    #expect(system.frameWriteCounts.isEmpty)
}

/// An armed Bento cue is the drop. Release commits its plan without running
/// the hover timer again. An invalid cue is not a drop.
@Test(.macOSTestApplication, arguments: [true, false]) @MainActor
func bentoReleaseCommitsTheArmedCue(valid: Bool) async throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let source = system.windows[0].id, peer = system.windows[1].id
    let planned = [Placement(windowID: source, frame: BTRect(x: 500, y: 0, width: 500, height: 400))]
    let (controller, dropped) = bentoController(system) { outcome in
        guard case .insert = outcome else { return nil }
        return valid ? prepared(outcome, planned) : .invalid(reason: "Too small.")
    }
    defer { controller.cancel() }
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 30
    // Wait for the state transition itself. A bounded wait prevents a missing
    // callback from hanging the test process.
    let armed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        var resumed = false
        var timeoutTask: Task<Void, Never>?
        @MainActor func finish(_ succeeded: Bool) {
            guard !resumed else { return }
            resumed = true
            controller.dropTargetDidChange = nil
            timeoutTask?.cancel()
            continuation.resume(returning: succeeded)
        }
        controller.dropTargetDidChange = { target in
            guard target != nil else { return }
            finish(true)
        }
        timeoutTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            finish(false)
        }
        // The top edge of the peer's pane, away from any snap area.
        send(controller, .leftMouseDragged, x: 750, y: 40)
        #expect(controller.dropTarget == nil)
    }
    try #require(armed, "The Bento cue did not arm before the test deadline")
    #expect(controller.dropTarget != nil)
    let insert = BentoDragOutcome.insert(targetWindowID: peer, edge: .top)
    // The button comes up over the pane's center; the armed cue still wins.
    send(controller, .leftMouseUp, x: 750, y: 400)
    if valid {
        guard case let .commit(plan)? = dropped() else { Issue.record("Expected the armed plan"); return }
        #expect(plan.outcome == insert && plan.placements == planned)
    } else {
        #expect(dropped() == .failed(reason: "Too small."))
    }
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func bentoReleaseWithASuppressionModifierRestores(modified: Bool) {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let source = system.windows[0].id
    let (controller, dropped) = bentoController(system) { outcome in
        prepared(outcome, [Placement(windowID: source, frame: BTRect(x: 8, y: 8, width: 484, height: 784))])
    }
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 30
    send(controller, .leftMouseDragged, x: 1, y: 400)
    send(controller, .leftMouseUp, x: 1, y: 400, modifiers: modified ? .option : [])
    if modified {
        #expect(dropped() == .restore)
    } else {
        guard case .snap(action: .leftHalf, frame: _) = committedOutcome(dropped()) else {
            Issue.record("Expected the shown snap"); return
        }
    }
}

/// A minimum larger than the snap area's display cannot be held. The overlay
/// shows invalid feedback instead of a drop, and release writes nothing.
@Test(.macOSTestApplication) @MainActor func minimumSizeLargerThanTheDisplayIsInvalidFeedback() {
    let system = FakeWindowSystem()
    system.windows[0].constraints.minimumSize = BTSize(width: 1200, height: 80)
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration())
    var results: [(Bool, String?)] = []
    controller.actionResultHandler = { results.append(($1.isApplied, $1.failureReason)) }
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 3
    let dropped = system.windows[0].frame
    send(controller, .leftMouseDragged, x: 1)
    guard case .invalid? = controller.dropTarget?.drop else { Issue.record("Expected invalid feedback"); return }
    send(controller, .leftMouseUp, x: 1)
    // A Native window stays where the user dropped it, as after any drag
    // without a snap; it does not return to its mouse-down frame.
    #expect(system.windows[0].frame == dropped)
    #expect(system.frameWriteCounts.isEmpty)
    #expect(results.count == 1 && results.first?.0 == false && results.first?.1 != nil)
}

/// A click (no drag samples) on a Tabbed tab whose group has hidden tabs,
/// pressed inside a snap area, is still a click: no drag, no drop, no write.
@Test(.macOSTestApplication) @MainActor func aClickInsideASnapAreaStartsNoTabbedDrag() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    // The tab is pressed in its title bar at the display's left edge snap area.
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    let hidden = system.windows[1].id
    system.windows[1].frame = system.windows[0].frame
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: BetterTileConfiguration())
    controller.activeModeProvider = { _ in .tabbed }
    controller.bentoStateProvider = { _ in BentoLayoutState(root: .leaf(system.windows[0].id)) }
    controller.isTabbedMember = { $0 == hidden || $0 == system.windows[0].id }
    var began = 0, ended = 0, previews = 0
    controller.bentoDragBeganHandler = { _, _, _ in began += 1; return true }
    controller.bentoPreviewHandler = { _, _, _ in previews += 1; return nil }
    controller.bentoDragEndedHandler = { _, _, _ in ended += 1 }
    controller.setUsesSharedGestureEvents(true)
    let point = BTPoint(x: 9, y: 20)
    #expect(SnapZoneDetector().area(at: BTPoint(x: 2, y: 400), in: system.availableDisplays[0].frame) == .left)
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseDown, position: point, button: 0, modifiers: [], timestamp: 1))
    controller.handleSharedGestureEvent(GlobalGestureEvent(
        kind: .leftMouseUp, position: BTPoint(x: 2, y: 400), button: 0, modifiers: [], timestamp: 2))
    #expect(began == 0 && ended == 0 && previews == 0)
    #expect(controller.dropTarget == nil)
    #expect(!controller.isGestureActive)
    #expect(system.frameWriteCounts.isEmpty)
}

/// Live, with separate Spaces per display: the window's center crossed to a
/// display whose current Space does not hold it. Its own Space is still
/// current on the display it came from, so the snapshot keeps it there, and
/// the drop shown on that display applies.
@Test(.macOSTestApplication) @MainActor func dropAppliesWhenTheCenterCrossedIntoAnotherDisplaysSpace() throws {
    let (system, first, second) = sideBySideDisplays()
    let ownSpace = NativeSpaceID(rawValue: 638), otherSpace = NativeSpaceID(rawValue: 635)
    system.nativeObservation = NativeDesktopObservation(
        currentSpaceByDisplay: [first: ownSpace, second: otherSpace],
        knownSpacesByDisplay: [first: [ownSpace], second: [otherSpace]],
        windowMembership: [system.windows[0].id: [ownSpace]]
    )
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration())
    var results: [(Bool, String?)] = []
    controller.actionResultHandler = { results.append(($1.isApplied, $1.failureReason)) }
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 300, y: 220)
    // The center-based display is B; the Space is still A's.
    system.windows[0].frame.origin.x = 750
    system.windows[0].displayID = second
    let snapshot = try #require(try system.windowSnapshots(ids: [system.windows[0].id]).first)
    #expect(snapshot.displayID == first)
    send(controller, .leftMouseDragged, x: 998)
    send(controller, .leftMouseUp, x: 998)
    #expect(results.count == 1 && results.first?.0 == true, "\(results)")
    #expect(system.windows[0].frame == BTRect(x: 500, y: 0, width: 500, height: 800))
    // After the write the window is on its Space's display; reads keep it.
    #expect(try system.windowSnapshots(ids: [system.windows[0].id]).first?.displayID == first)
}

// MARK: - Tabbed tab strip drops

/// Over a pane's tab strip, the overlay shows an insertion line at a tab
/// index, above the dragged window, and release adds the window there. The
/// display has no permanent menu bar, so the strip reaches the top edge. The
/// strip wins over a snap area except in the screen-edge bands, where the top
/// edge, its corners, and the side edges still snap.
@Test(.macOSTestApplication, arguments: [5.0, 20, 40]) @MainActor
func tabStripHoverShowsAnInsertionAndCommitsATabDrop(edgeWidth: Double) async throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    system.availableDisplays[0].frame.origin.x = 12000
    system.availableDisplays[0].visibleFrame.origin.x = 12000
    system.windows[0].frame.origin.x += 12000
    system.addSecondWindow()
    let source = system.windows[0].id, other = system.windows[1].id
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration(snapEdgeActivationDistance: edgeWidth),
                                        displayTicks: ResizeDisplayLink(automatic: false))
    defer { controller.cancel() }
    controller.activeModeProvider = { _ in .tabbed }
    let layout = BentoLayoutState(root: .partition(BentoPartition(axis: .vertical,
        children: [.leaf(source), .leaf(other)])))
    controller.bentoStateProvider = { _ in layout }
    controller.bentoDragBeganHandler = { _, _, _ in true }
    let paneID = UUID()
    let stripInteriorY = edgeWidth + 1
    // A strip across the display, with edges at 12250 and 12500.
    // Below y 500 the left side is an empty pane.
    let emptyPaneID = UUID()
    controller.tabbedDropZoneProvider = { _, point, id in
        #expect(id == source)
        if point.x < 12500, point.y >= 500 {
            return TabbedDropZone(paneID: emptyPaneID, index: nil,
                                  paneFrame: BTRect(x: 12000, y: 500, width: 500, height: 300), indicator: nil)
        }
        guard point.y < max(34, edgeWidth + 24) else { return nil }
        let index = point.x < 12250 ? 0 : 1
        return TabbedDropZone(paneID: paneID, index: index,
                              paneFrame: BTRect(x: 12000, y: 10, width: 500, height: 790),
                              indicator: BTRect(x: index == 0 ? 12030 : 12248, y: 14, width: 4, height: 26))
    }
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: [source], removed: [], focused: source)
    controller.bentoPreviewHandler = { _, _, outcome in
        if case let .snap(_, frame) = outcome { return prepared(outcome, [Placement(windowID: source, frame: frame)]) }
        return .ready(PreparedLayoutDrop(outcome: outcome, placements: [], plan: .tabbed(state), dragID: UUID()))
    }
    var dropped: LayoutDragEnd?
    controller.bentoDragEndedHandler = { _, _, end in dropped = end }
    controller.setUsesSharedGestureEvents(true)
    let mainFrame = try #require(NSScreen.screens.first?.frame)
    func indicators() -> [NSWindow] {
        NSApplication.shared.windows.filter { $0.isVisible && $0.contentView is TabInsertionIndicatorView }
    }

    send(controller, .leftMouseDown, x: 12300, y: 220)
    system.windows[0].frame.origin.x += 3
    send(controller, .leftMouseDragged, x: 12100, y: stripInteriorY)
    #expect(committedOutcome(controller.dropTarget.map { $0.layoutEnd }) == .tab(paneID: paneID, index: 0))
    send(controller, .leftMouseDragged, x: 12300, y: stripInteriorY)
    controller.displayTick()
    #expect(committedOutcome(controller.dropTarget.map { $0.layoutEnd }) == .tab(paneID: paneID, index: 1))
    let indicator = try #require(indicators().first)
    #expect(indicators().count == 1)
    #expect(indicator.level == .floating)
    #expect(indicator.frame == CoordinateConverter.toAppKit(BTRect(x: 12248, y: 14, width: 4, height: 26),
                                                            mainScreenFrame: mainFrame))

    // Inside the strip but away from the edge bands, the strip wins over the
    // top-left corner's snap area.
    send(controller, .leftMouseDragged, x: 12000 + edgeWidth + 1, y: stripInteriorY)
    controller.displayTick()
    #expect(committedOutcome(controller.dropTarget.map { $0.layoutEnd }) == .tab(paneID: paneID, index: 0))
    // In the edge bands over the strip, the top edge and the top corners
    // still snap; at strip height, a side edge is in its top corner.
    for (x, y, action) in [(12700.0, edgeWidth, WindowAction.almostMaximize),
                           (12000 + edgeWidth, stripInteriorY, .topLeftQuarter),
                           (13000 - edgeWidth, stripInteriorY, .topRightQuarter)] {
        send(controller, .leftMouseDragged, x: x, y: y)
        controller.displayTick()
        guard case .snap(action: action, frame: _)? = committedOutcome(controller.dropTarget.map { $0.layoutEnd }) else {
            Issue.record("\(action) must still snap at the screen edge"); return
        }
        #expect(indicators().isEmpty)
        // Snap previews animate synchronously. Yield between edge targets, after hiding the insertion line,
        // so other tests can run without observing this test's insertion panel.
        await Task.yield()
    }

    send(controller, .leftMouseDragged, x: 12300, y: stripInteriorY)
    controller.displayTick()
    send(controller, .leftMouseUp, x: 12300, y: stripInteriorY)
    #expect(committedOutcome(dropped) == .tab(paneID: paneID, index: 1))
    #expect(indicators().isEmpty)
}

/// An empty pane is a drop target without an insertion line. A snap area
/// over it wins, as over a pane center.
@Test(.macOSTestApplication) @MainActor func emptyPaneHoverCommitsATabDropUnlessASnapAreaWins() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    system.availableDisplays[0].frame.origin.x = 12000
    system.availableDisplays[0].visibleFrame.origin.x = 12000
    system.windows[0].frame.origin.x += 12000
    system.addSecondWindow()
    let source = system.windows[0].id
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
                                        configuration: BetterTileConfiguration(),
                                        displayTicks: ResizeDisplayLink(automatic: false))
    defer { controller.cancel() }
    controller.activeModeProvider = { _ in .tabbed }
    let layout = BentoLayoutState(root: .partition(BentoPartition(axis: .vertical,
        children: [.vacant(UUID()), .leaf(system.windows[1].id)])))
    controller.bentoStateProvider = { _ in layout }
    controller.bentoDragBeganHandler = { _, _, _ in true }
    let emptyPaneID = UUID()
    controller.tabbedDropZoneProvider = { _, point, _ in
        point.x < 12500 ? TabbedDropZone(paneID: emptyPaneID, index: nil,
                                         paneFrame: BTRect(x: 12000, y: 0, width: 500, height: 800), indicator: nil) : nil
    }
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: [source], removed: [], focused: source)
    controller.bentoPreviewHandler = { _, _, outcome in
        if case let .snap(_, frame) = outcome { return prepared(outcome, [Placement(windowID: source, frame: frame)]) }
        return .ready(PreparedLayoutDrop(outcome: outcome, placements: [], plan: .tabbed(state), dragID: UUID()))
    }
    var dropped: LayoutDragEnd?
    controller.bentoDragEndedHandler = { _, _, end in dropped = end }
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 12300, y: 220)
    system.windows[0].frame.origin.x += 3
    send(controller, .leftMouseDragged, x: 12002, y: 400)
    controller.displayTick()
    guard case .snap(action: .leftHalf, frame: _)? = committedOutcome(controller.dropTarget.map { $0.layoutEnd }) else {
        Issue.record("The left edge's snap area wins over an empty pane"); return
    }
    send(controller, .leftMouseDragged, x: 12250, y: 400)
    controller.displayTick()
    #expect(NSApplication.shared.windows.filter { $0.isVisible && $0.contentView is TabInsertionIndicatorView }.isEmpty)
    send(controller, .leftMouseUp, x: 12250, y: 400)
    #expect(committedOutcome(dropped) == .tab(paneID: emptyPaneID, index: nil))
}

/// A tab drop's cue says "Add as tab"; other drops keep their own badge.
@Test(.macOSTestApplication) @MainActor func tabDropCueSaysAddAsTab() {
    let a = WindowID(rawValue: "a")
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: [a], removed: [], focused: a)
    let pane = state.panes[0].id
    func label(_ outcome: BentoDragOutcome) -> String? {
        DragSnapController.tabCueLabel(PreparedLayoutDrop(outcome: outcome, placements: [], plan: .tabbed(state),
                                                          dragID: UUID()))
    }
    #expect(label(.tab(paneID: pane, index: 0)) == "Add as tab")
    #expect(label(.swap(targetWindowID: a)) == "Add as tab")
    #expect(label(.snap(action: .leftHalf, frame: BTRect(x: 0, y: 0, width: 1, height: 1))) == nil)
}

@Test(.macOSTestApplication) @MainActor func snapActivationChangesReachNativeDragsLiveAndKeepSuppression() throws {
    let system = FakeWindowSystem()
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
        configuration: BetterTileConfiguration(), displayTicks: ResizeDisplayLink(automatic: false))
    defer { controller.cancel() }
    controller.setUsesSharedGestureEvents(true)
    send(controller, .leftMouseDown, x: 300, y: 220)
    system.windows[0].frame.origin.x += 3
    send(controller, .leftMouseDragged, x: 20)
    controller.displayTick()
    #expect(controller.dropTarget == nil)
    controller.configuration.snapEdgeActivationDistance = 40
    send(controller, .leftMouseDragged, x: 20)
    controller.displayTick()
    #expect(controller.dropTarget?.drop == .snap(SnapTarget(action: .leftHalf,
        frame: BTRect(x: 0, y: 0, width: 500, height: 800))))
    send(controller, .leftMouseDragged, x: 150, y: 150)
    controller.displayTick()
    #expect(controller.dropTarget == nil)
    controller.configuration.snapCornerActivationSize = 160
    send(controller, .leftMouseDragged, x: 150, y: 150)
    controller.displayTick()
    #expect(controller.dropTarget?.drop == .snap(SnapTarget(action: .topLeftQuarter,
        frame: BTRect(x: 0, y: 0, width: 500, height: 400))))
    send(controller, .leftMouseDragged, x: 150, y: 150, modifiers: .option)
    controller.displayTick()
    #expect(controller.dropTarget == nil)
    send(controller, .leftMouseUp, x: 150, y: 150, modifiers: .option)
    #expect(system.frameWriteCounts.isEmpty)
}

@Test(.macOSTestApplication) @MainActor func tabbedChooserReusesExistingMouseDownFallbackWithSnappingOff() async throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    var configuration = BetterTileConfiguration()
    configuration.snappingEnabled = false
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: configuration)
    var callbacks: [(NSEvent.EventTypeMask, (NSEvent) -> Void)] = []
    var removed = 0
    controller.addGlobalMonitor = { mask, handler in callbacks.append((mask, handler)); return NSObject() }
    controller.removeEventMonitor = { _ in removed += 1 }
    var downs = 0
    controller.chooserMouseDownHandler = { _ in downs += 1 }
    controller.start()
    defer { controller.stop() }
    #expect(callbacks.isEmpty)
    controller.observesChooserMouseDown = true
    #expect(callbacks.count == 1)
    let monitor = try #require(callbacks.first)
    #expect(monitor.0 == .leftMouseDown)
    let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 400, y: 200),
        modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1))
    monitor.1(event)
    try #require(await waitUntil { downs == 1 })
    #expect(downs == 1)
    #expect(!controller.isGestureActive)
    controller.observesChooserMouseDown = false
    #expect(removed == 1)
    controller.observesChooserMouseDown = true
    controller.setUsesSharedGestureEvents(true)
    #expect(removed == 2) // A working tap removes the fallback instead of duplicating it.
}

@Test(.macOSTestApplication, arguments: [false, true])
@MainActor func paneRequestFallbackForwardsTheWholeClickWithoutTheTap(snapping: Bool) async throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    var configuration = BetterTileConfiguration()
    configuration.snappingEnabled = snapping
    let controller = DragSnapController(coordinator: WindowCoordinator(system: system), configuration: configuration)
    controller.primaryButtonIsPressed = { false }
    var monitors: [ObjectIdentifier: (mask: NSEvent.EventTypeMask, handler: (NSEvent) -> Void)] = [:]
    controller.addGlobalMonitor = { mask, handler in
        let token = NSObject()
        monitors[ObjectIdentifier(token)] = (mask, handler)
        return token
    }
    controller.removeEventMonitor = { monitors[ObjectIdentifier($0 as AnyObject)] = nil }
    var downs: [GlobalGestureEventKind] = []
    var sequence: [GlobalGestureEventKind] = []
    controller.chooserMouseDownHandler = { downs.append($0.kind) }
    controller.requestMouseSequenceHandler = { sequence.append($0.kind) }
    controller.start()
    defer { controller.stop() }
    controller.observesChooserMouseDown = true
    controller.observesRequestMouseSequence = true
    func send(_ type: NSEvent.EventType, x: Double) throws {
        let mask = NSEvent.EventTypeMask(type: type)
        let matching = monitors.values.filter { $0.mask == mask }
        try #require(matching.count == 1, "One fallback monitor delivers \(type) to the request")
        let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 200), modifierFlags: [],
            timestamp: 1_000, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        matching[0].handler(event)
    }
    func drain() async {
        // The monitors hop to the main actor. The main queue is FIFO.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
    try send(.leftMouseDown, x: 400)
    try send(.leftMouseDragged, x: 440)
    try send(.leftMouseDragged, x: 400) // A drag back to the start still reaches the request.
    try send(.leftMouseUp, x: 400)
    await drain()
    #expect(downs == [.leftMouseDown], "Chooser dismissal receives only mouse-down")
    #expect(sequence == [.leftMouseDragged, .leftMouseDragged, .leftMouseUp])
    #expect(!controller.isGestureActive)
    try send(.leftMouseUp, x: 400)
    await drain()
    #expect(sequence.count == 4, "A finished click keeps the request monitors")
    controller.observesRequestMouseSequence = false
    #expect(monitors.values.allSatisfy { $0.mask == .leftMouseDown })
    controller.observesRequestMouseSequence = true
    controller.setUsesSharedGestureEvents(true)
    #expect(monitors.isEmpty, "A working tap removes the fallback instead of duplicating it")
}

/// Manual gestures use synthetic displays far outside the desktop.
@Suite(.macOSTestApplication, .serialized) @MainActor
struct ReservedAreaSnapTests {
    private let origin = BTPoint(x: -12_000, y: -12_000)

    private func system() -> FakeWindowSystem {
        let system = FakeWindowSystem()
        let frame = rect(0, 0, 1_000, 800)
        system.availableDisplays = [DisplaySnapshot(id: DisplayID(rawValue: "main"),
            frame: frame, visibleFrame: rect(60, 24, 940, 726), isMain: true)]
        system.windows[0].frame = rect(200, 200, 600, 400)
        return system
    }

    private func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> BTRect {
        BTRect(x: origin.x + x, y: origin.y + y, width: width, height: height)
    }

    private func event(_ kind: GlobalGestureEventKind, _ x: Double, _ y: Double,
                       modifiers: ShortcutModifiers = []) -> GlobalGestureEvent {
        GlobalGestureEvent(kind: kind, position: BTPoint(x: origin.x + x, y: origin.y + y),
            button: 0, modifiers: modifiers, timestamp: 1)
    }

    private func startSnap(_ system: FakeWindowSystem, bottom: WindowAction? = nil) -> DragSnapController {
        var configuration = BetterTileConfiguration()
        if let bottom { configuration.snapAreaBindings = [.init(area: .bottom, action: bottom)] }
        let controller = DragSnapController(coordinator: WindowCoordinator(system: system),
            configuration: configuration, displayTicks: ResizeDisplayLink(automatic: false))
        controller.setUsesSharedGestureEvents(true)
        controller.handleSharedGestureEvent(event(.leftMouseDown, 300, 220))
        system.windows[0].frame.origin.x += 3
        return controller
    }

    enum ReservedArea: CaseIterable { case menu, dock, leftDock, corner }

    @Test(arguments: ReservedArea.allCases)
    func snapFromReservedAreaMatchesShownFrame(area: ReservedArea) throws {
        let system = system()
        let controller = startSnap(system, bottom: area == .dock ? .bottomHalf : nil)
        defer { controller.cancel() }
        let point: (Double, Double) = switch area {
        case .menu: (500, 1)
        case .dock: (500, 799)
        case .leftDock: (1, 400)
        case .corner: (1, 1)
        }
        controller.handleSharedGestureEvent(event(.leftMouseDragged, point.0, point.1))
        let drop = try #require(controller.dropTarget)
        guard case let .snap(target) = drop.drop else { Issue.record("Expected a snap preview"); return }
        let expected = switch area {
        case .menu: rect(84, 48, 892, 678)
        case .dock: rect(60, 387, 940, 363)
        case .leftDock: rect(60, 24, 470, 726)
        case .corner: rect(60, 24, 470, 363)
        }
        #expect(target.frame == expected)
        controller.handleSharedGestureEvent(event(.leftMouseUp, point.0, point.1))
        #expect(system.windows[0].frame == target.frame)
        #expect(system.frameWriteCounts[system.windows[0].id] == 1)
    }

    @Test func sharedEdgeSnapUsesPointerDisplayWithWindowCenterOnSource() throws {
        let system = system()
        let other = DisplayID(rawValue: "east")
        system.availableDisplays.append(DisplaySnapshot(id: other,
            frame: rect(1_000, 0, 1_200, 900), visibleFrame: rect(1_000, 30, 1_200, 820)))
        let controller = startSnap(system)
        defer { controller.cancel() }
        controller.handleSharedGestureEvent(event(.leftMouseDragged, 1_000, 400))
        #expect(controller.dropTarget?.displayID == other)
        controller.handleSharedGestureEvent(event(.leftMouseUp, 1_000, 400))
        #expect(system.windows[0].frame == rect(1_000, 30, 600, 820))
    }

    @Test func suppressedDragCanSnapAfterModifierIsReleased() throws {
        let system = system()
        let controller = startSnap(system)
        defer { controller.cancel() }
        controller.handleSharedGestureEvent(event(.leftMouseDragged, 1, 400, modifiers: .option))
        #expect(controller.dropTarget == nil)
        controller.handleSharedGestureEvent(event(.leftMouseDragged, 999, 400))
        #expect(controller.dropTarget?.drop == .snap(SnapTarget(action: .rightHalf, frame: rect(530, 24, 470, 726))))
        controller.handleSharedGestureEvent(event(.leftMouseUp, 500, 400))
        #expect(system.windows[0].frame == rect(530, 24, 470, 726))
    }

    @Test func disappearingSnapDisplayDoesNotWriteAStaleFrame() {
        let system = system()
        let controller = startSnap(system)
        defer { controller.cancel() }
        controller.handleSharedGestureEvent(event(.leftMouseDragged, 1, 400))
        #expect(controller.dropTarget != nil)
        let baseline = system.windows[0].frame
        system.availableDisplays = []
        controller.handleSharedGestureEvent(event(.leftMouseUp, 1, 400))
        #expect(system.frameWriteCounts.isEmpty)
        #expect(system.windows[0].frame == baseline)
    }
}

@MainActor private var previewOffscreenX: CGFloat {
    (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 2048
}

@Test(.macOSTestApplication, .macOSUI) @MainActor
func largeDragPreviewsKeepOnlyTheirDetailedRegionsBackedByPixels() throws {
    let frame = NSRect(x: previewOffscreenX, y: 0, width: 1800, height: 1120)
    let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
    defer { panel.orderOut(nil) }
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.isOpaque = false
    let wireframe = PlacementWireframeView()
    let cue = BentoDropCueView()
    let target = BTRect(x: 0, y: 0, width: 1800, height: 1120)

    func check(_ view: NSView) throws {
        panel.contentView = view
        panel.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        #expect(view.bounds.size == frame.size)
        let painted = view.subviews.filter { !$0.wantsUpdateLayer }.map(\.frame)
        try #require(!painted.isEmpty)
        #expect(painted.reduce(0) { $0 + $1.width * $1.height } < frame.width * frame.height / 10)
        for (index, region) in painted.enumerated() {
            #expect(view.bounds.contains(region))
            #expect(!painted.prefix(index).contains { $0.intersects(region) })
        }
    }

    try check(wireframe)
    for position in [BentoPaneDropPosition.center, .left, .right, .top, .bottom] {
        cue.update(position: position, phase: .armed, targetFrame: target,
                   sourceFrame: BTRect(x: 32, y: 35, width: 700, height: 500))
        try check(cue)
    }
    cue.update(position: .center, phase: .invalid, targetFrame: target, sourceFrame: nil, label: "Add as tab")
    try check(cue)
}

@Test(.macOSTestApplication, .macOSUI) @MainActor
func unchangedPaneCueKeepsItsDrawingUntilFeedbackChanges() throws {
    let panel = NSPanel(contentRect: NSRect(x: previewOffscreenX, y: 0, width: 800, height: 582),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    defer { panel.orderOut(nil) }
    let cue = BentoDropCueView()
    panel.contentView = cue
    let target = BTRect(x: 0, y: 0, width: 800, height: 582)
    func update(_ position: BentoPaneDropPosition, _ phase: BentoDropCueView.Phase, width: Double = 300,
                label: String? = nil) {
        cue.update(position: position, phase: phase, targetFrame: target,
                   sourceFrame: BTRect(x: 0, y: 0, width: width, height: 582), label: label)
    }
    func settle() {
        cue.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
    }
    update(.left, .armed)
    panel.orderFrontRegardless()
    settle()
    try #require(!cue.needsLayout)
    let seam = try #require(cue.subviews.last?.frame)
    for _ in 0..<20 { update(.left, .armed) }
    #expect(!cue.needsLayout)
    update(.left, .armed, width: 380)
    settle()
    #expect(cue.subviews.last?.frame != seam)
    update(.center, .armed)
    #expect(cue.needsLayout)
    settle()
    update(.center, .invalid)
    #expect(cue.needsLayout)
    settle()
    update(.center, .invalid, label: "Unavailable")
    #expect(cue.needsLayout)
    settle()
    update(.center, .invalid, label: "Unavailable")
    #expect(!cue.needsLayout)
    panel.orderOut(nil)
    update(.center, .invalid, label: "Unavailable")
    #expect(cue.needsLayout)
}

@Test(.macOSTestApplication, .macOSUI) @MainActor
func aSettledPaneCueRepaintsChangedFeedbackAtTheSameFrame() throws {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
    let cue = BentoDropPreviewController(capturePolicy: OverlayCapturePolicy(), panelFactory: { panel })
    defer { cue.hide() }
    let screen = try #require(NSScreen.screens.first?.frame)
    let target = BTRect(x: previewOffscreenX, y: 0, width: 620, height: 430)
    func pixels(_ phase: BentoDropCueView.Phase, _ label: String? = nil) throws -> Data {
        cue.showCue(targetFrame: target, position: .center, phase: phase, seam: nil, label: label,
                    mainScreenFrame: screen)
        CATransaction.flush()
        let layer = try #require(panel.contentView?.layer)
        let canvas = try #require(CGContext(data: nil, width: Int(layer.bounds.width),
            height: Int(layer.bounds.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        layer.render(in: canvas)
        return Data(bytes: try #require(canvas.data), count: canvas.bytesPerRow * canvas.height)
    }
    let first = try pixels(.tracking)
    let frame = panel.frame
    try #require(first.contains { $0 != 0 })
    let repeated = try pixels(.tracking)
    #expect(first.elementsEqual(repeated))
    let invalid = try pixels(.invalid)
    #expect(!invalid.elementsEqual(first))
    let labeled = try pixels(.invalid, "Unavailable")
    #expect(!labeled.elementsEqual(invalid))
    let validAgain = try pixels(.tracking)
    #expect(validAgain.elementsEqual(first))
    #expect(panel.frame == frame)
}

@Test(.macOSTestApplication, .macOSUI) @MainActor
func compactDragCuesUseOneDrawingWhenMovingBetweenAnEdgeAndTheCenter() {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
    defer { panel.orderOut(nil) }
    let view = BentoDropCueView()
    panel.contentView = view
    let samples: [(CGFloat, CGFloat, BentoPaneDropPosition, Int)] = [
        (400, 300, .left, 1), (400, 300, .center, 1), (400, 300, .right, 1),
        (384, 384, .left, 1), (385, 384, .center, 4), (385, 384, .left, 2), (384, 384, .center, 1),
        (1279, 384, .center, 4), (1280, 384, .center, 5), (1281, 384, .center, 5), (1279, 384, .center, 5),
        (1024, 384, .center, 5), (1023, 384, .center, 4), (1024, 384, .center, 4), (1280, 384, .center, 5),
    ]
    var wideBadge: NSView?
    for (width, height, position, count) in samples {
        let target = BTRect(x: 0, y: 0, width: width, height: height)
        view.update(position: position, phase: .armed, targetFrame: target,
                    sourceFrame: BTRect(x: 0, y: 0, width: width / 2, height: height))
        panel.setFrame(NSRect(x: previewOffscreenX, y: 0, width: width, height: height), display: true)
        panel.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        #expect(view.subviews.count == count)
        #expect(view.subviews.map(\.frame) == view.detailFrames())
        if count == 1 { #expect(view.subviews.first?.frame == view.bounds) }
        if count == 5 {
            if let wideBadge { #expect(view.subviews.last === wideBadge) }
            wideBadge = view.subviews.last
        } else {
            wideBadge = nil
        }
        if width == 1281 {
            // A short label can reuse the badge's backing at a different position.
            let badge = view.subviews.last
            let prior = badge?.frame
            view.update(position: .center, phase: .armed, targetFrame: target, sourceFrame: nil, label: "Tab")
            view.layoutSubtreeIfNeeded()
            #expect(view.subviews.last === badge)
            #expect(badge?.frame.size == prior?.size)
            #expect(badge?.frame.origin != prior?.origin)
        }
    }

    // A new drag starts with the drawing size for its own pane.
    panel.orderOut(nil)
    let target = BTRect(x: 0, y: 0, width: 1279, height: 384)
    view.update(position: .center, phase: .armed, targetFrame: target, sourceFrame: nil)
    panel.setFrame(NSRect(x: previewOffscreenX, y: 0, width: 1279, height: 384), display: true)
    panel.orderFrontRegardless()
    view.layoutSubtreeIfNeeded()
    #expect(view.subviews.count == 4)
    #expect(view.subviews.map(\.frame) == view.detailFrames())
}

/// Draw the same paths in a single backing store to catch gaps, overlapping
/// translucent edges and parts that fail to redraw after a size change.
@MainActor private final class FullDragPreview: NSView {
    var preview: DragPreviewSurface?
    override func draw(_ dirtyRect: NSRect) { preview?.drawPreview() }
}

@Test(.macOSTestApplication, .macOSUI) @MainActor
func dragPreviewRegionsMatchWholePathDrawing() throws {
    let frame = NSRect(x: previewOffscreenX, y: 0, width: 633, height: 447)
    func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        return panel
    }
    // Leave the cue attached between updates so it can reuse its drawing views.
    let panel = makePanel()
    let reference = makePanel()
    defer {
        panel.orderOut(nil)
        reference.orderOut(nil)
    }
    let whole = FullDragPreview()
    reference.contentView = whole
    func pixels(_ view: NSView) throws -> Data {
        view.layoutSubtreeIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let bytes = try #require(image.bitmapData)
        return Data(bytes: bytes, count: image.pixelsHigh * image.bytesPerRow)
    }
    func compare(_ preview: DragPreviewSurface) throws {
        if panel.contentView !== preview { panel.contentView = preview }
        panel.orderFrontRegardless()
        whole.preview = preview
        whole.needsDisplay = true
        reference.setFrame(panel.frame, display: true)
        reference.orderFrontRegardless()
        let actual = try pixels(preview)
        #expect(preview.detailFrames() != [preview.bounds])
        let expected = try pixels(whole)
        #expect(expected.contains { $0 != 0 })
        #expect(actual.elementsEqual(expected))
    }

    let wireframe = PlacementWireframeView()
    try compare(wireframe)
    wireframe.isInvalid = true
    try compare(wireframe)
    let cue = BentoDropCueView()
    let target = BTRect(x: 0, y: 0, width: 633, height: 447)
    for width in [20.0, 40.0, 224.5] {
        cue.update(position: .left, phase: .armed, targetFrame: target,
                   sourceFrame: BTRect(x: 0, y: 0, width: width, height: 447))
        try compare(cue)
    }
    cue.update(position: .center, phase: .tracking, targetFrame: target, sourceFrame: nil)
    try compare(cue)
    cue.update(position: .center, phase: .invalid, targetFrame: target, sourceFrame: nil, label: "Add as tab")
    try compare(cue)
    let shortBadge = try #require(cue.subviews.last)
    let shortSize = shortBadge.frame.size
    let shortInk = try pixels(shortBadge)
    // A new label can fit the same drawing region. Its text must still change.
    cue.update(position: .center, phase: .invalid, targetFrame: target, sourceFrame: nil, label: "No space")
    try compare(cue)
    #expect(shortBadge.frame.size == shortSize)
    let otherInk = try pixels(shortBadge)
    #expect(!otherInk.elementsEqual(shortInk))
    cue.update(position: .center, phase: .invalid, targetFrame: target, sourceFrame: nil,
               label: String(repeating: "Window ", count: 30))
    try compare(cue)
    #expect(shortBadge.frame.width > shortSize.width)
    cue.update(position: .center, phase: .invalid, targetFrame: target, sourceFrame: nil, label: "Add as tab")
    try compare(cue)
    #expect(shortBadge.frame.size == shortSize)
    #expect(cue.subviews.last === shortBadge)
    let restoredInk = try pixels(shortBadge)
    #expect(restoredInk.elementsEqual(shortInk))
    cue.update(position: .center, phase: .armed, targetFrame: target, sourceFrame: nil)
    try compare(cue)

    // Match showCue. It updates the cue before resizing the visible panel.
    let sizes: [(CGFloat, Int)] = [
        (1279, 4), (1280, 5), (1281, 5), (1279, 5), (1024, 5), (1023, 4), (1024, 4),
    ]
    for (width, count) in sizes {
        #expect(cue.window === panel)
        let pane = BTRect(x: 0, y: 0, width: width, height: 246)
        cue.update(position: .center, phase: .armed, targetFrame: pane, sourceFrame: nil)
        panel.setFrame(NSRect(x: previewOffscreenX, y: 0, width: width, height: 246), display: true)
        try compare(cue)
        #expect(cue.subviews.count == count)
        cue.update(position: .center, phase: .invalid, targetFrame: pane, sourceFrame: nil, label: "Add as tab")
        try compare(cue)
    }
}

@Test(.macOSTestApplication, .macOSUI) @MainActor
func aSettledSnapPreviewUpdatesItsInteriorWithoutMoving() throws {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
    let snap = SnapPreviewPanel(capturePolicy: OverlayCapturePolicy(), panelFactory: { panel })
    defer { snap.hide() }
    let screen = try #require(NSScreen.screens.first?.frame)
    let target = BTRect(x: previewOffscreenX, y: 0, width: 620, height: 430)
    snap.show(frame: target, invalid: false, mainScreenFrame: screen)
    panel.displayIfNeeded()
    CATransaction.flush()
    let view = try #require(panel.contentView as? PlacementWireframeView)
    let center = try #require(view.subviews.first { $0.wantsUpdateLayer })
    let frame = panel.frame
    for invalid in [true, false] {
        snap.show(frame: target, invalid: invalid, mainScreenFrame: screen)
        panel.displayIfNeeded()
        CATransaction.flush()
        let actual = try #require(center.layer?.backgroundColor)
        let expected = try #require(view.interiorColor?.cgColor)
        #expect(actual == expected)
        #expect(panel.frame == frame)
    }
}
