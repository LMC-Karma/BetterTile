import AppKit
import BetterTileCore
import CoreImage
import Testing
import BetterTileTestSupport
@testable import BetterTileMacOS

@MainActor
private struct GhostGestureFixture {
    let system = FakeWindowSystem()
    let ticks = ResizeDisplayLink(automatic: false)
    let controller: DividerOverlayController
    let state: BentoLayoutState
    let bounds: BTRect
    let display = DisplayID(rawValue: "ghost-overlay")
    let mainFrame: CGRect
    let start: BTPoint
    let interaction: DividerInteraction

    init(junction: Bool = false, live: Bool = false, onScreen: Bool = false, clock: BetterTileClock = .live) throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        mainFrame = screen.frame
        bounds = onScreen ? CoordinateConverter.toTopLeft(screen.visibleFrame, mainScreenFrame: mainFrame)
            : BTRect(x: -10000, y: -10000, width: 800, height: 600)
        start = BTPoint(x: bounds.midX, y: bounds.midY)
        let ids = (0..<4).map { WindowID(rawValue: "ghost-\($0)") }
        state = junction ? BentoLayoutState(root: .partition(BentoPartition(
            axis: .vertical,
            first: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[0]), second: .leaf(ids[1]))),
            second: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[2]), second: .leaf(ids[3]))))))
            : BentoLayoutState(root: .partition(BentoPartition(axis: .vertical, first: .leaf(ids[0]), second: .leaf(ids[1]))))
        system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
        let display = display
        system.windows = state.placements(in: bounds).map {
            WindowSnapshot(id: $0.windowID, processIdentifier: 0, bundleIdentifier: "com.example.Sample", title: "Sample window",
                           frame: $0.frame, displayID: display)
        }
        var configuration = BetterTileConfiguration()
        configuration.resizeFeedbackMode = live ? .live : .ghost
        controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: configuration, displayTicks: ticks, timerClock: clock,
            addGlobalKeyMonitor: { _ in NSObject() }, addLocalKeyMonitor: { _ in NSObject() }, removeKeyMonitor: { _ in })
        controller.nonOccludingWindowNumbersProvider = {
            Set(NSApp.windows.compactMap { $0 is DividerHandlePanel ? $0.windowNumber : nil })
        }
        let state = state
        controller.bentoStateProvider = { _ in state }
        interaction = try #require(DividerInteractionResolver.resolve(
            at: start, in: state.boundaries(in: bounds, displayID: display), hitWidth: 30, adjacencyTolerance: 6
        ))
        try begin()
    }

    func begin() throws {
        controller.beginGesture(interaction: interaction, at: start)
        try #require(controller.isDragging, "The fixture gesture was rejected before admission")
        let handle = try #require(controller.visibleHandleView)
        handle.displayOptions = { (false, false) }
        handle.setActive(false, animated: false)
        handle.setActive(true, animated: false)
    }

    func point(dx: Double, dy: Double = 0) -> CGPoint {
        CGPoint(x: start.x + dx, y: mainFrame.maxY - (start.y + dy))
    }
    func tick(dx: Double, dy: Double = 0) { controller.drag(to: point(dx: dx, dy: dy)); ticks.fire() }
}

@Test(.macOSTestApplication, .macOSUI, arguments: [false, true]) @MainActor
func ghostOverlayKeepsOneWindowAndStationaryInputForEveryTick(junction: Bool) throws {
    let fixture = try GhostGestureFixture(junction: junction)
    defer { fixture.controller.hideAndCancel() }
    let controller = fixture.controller
    let overlay = controller.dragOverlay
    let panel = try #require(overlay.panel)
    let handle = try #require(controller.visibleHandleView)
    let input = try #require(handle.window as? DividerHandlePanel)
    let initialOverlayFrame = panel.frame
    let initialInputFrame = input.frame
    let calls = input.frameSetCallCount
    let orders = input.orderCallCount
    let overlayCalls = overlay.frameSetCallCount
    #expect(panel.isVisible && panel.ignoresMouseEvents && !panel.isOpaque && !panel.hasShadow)
    #expect(panel.level == .floating && panel.animationBehavior == .none)
    #expect(panel.collectionBehavior == input.collectionBehavior)
    #expect(overlay.orderedBelowWindowNumber == input.windowNumber)
    #expect(overlay.previewViews.count == (junction ? 4 : 2))
    #expect(overlay.previewViews.values.allSatisfy { $0.window === panel })
    #expect(!NSApp.windows.contains { $0.isVisible && $0.contentView is GhostPreviewView })
    #expect(input.isVisible && !input.ignoresMouseEvents && input.alphaValue == 1)
    #expect(!handle.drawsLens && !handle.showsGlass && !handle.showsSolid)
    #expect(!input.decorationWindow.isVisible)
    #expect(handle.drawingSink != nil)
    var accepted: BentoLayoutState?
    controller.bentoStateLiveHandler = { _, state, _ in accepted = state }
    for sample in 1...50 {
        let before = controller.overlayPresentationCount
        fixture.tick(dx: Double(sample), dy: junction ? Double(sample) / 2 : 0)
        #expect(controller.overlayPresentationCount == before + 1)
        #expect(panel.frame == initialOverlayFrame)
        #expect(input.frame == initialInputFrame)
        let state = try #require(accepted)
        for placement in state.placements(in: fixture.bounds) {
            let expected = CoordinateConverter.toAppKit(placement.frame, mainScreenFrame: fixture.mainFrame)
                .offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY).insetBy(dx: 3, dy: 3)
            #expect(overlay.previewViews[placement.windowID]?.frame == expected)
        }
        let vertical = try #require(state.boundaries(in: fixture.bounds, displayID: fixture.display).first { $0.axis == .vertical })
        let knob = try #require(overlay.knobRects.first)
        #expect(abs(knob.midX + panel.frame.minX - vertical.coordinate) < 0.000001)
    }
    #expect(overlay.orderCallCount == 1 && overlay.frameSetCallCount == overlayCalls)
    #expect(input.orderCallCount == orders && input.frameSetCallCount == calls)
    #expect(fixture.system.frameWriteCounts.isEmpty)
    let layers = dragLensLayerTree(overlay.lensLayers.handleLayer) + dragLensLayerTree(overlay.lensLayers.decorationLayer)
    #expect(layers.allSatisfy { $0.mask == nil && ($0.animationKeys() ?? []).isEmpty })
    #expect(layers.filter { $0.shadowOpacity > 0 }.allSatisfy { $0.shadowPath != nil })
    #expect(layers.allSatisfy { $0.contentsScale == panel.backingScaleFactor })
}

private enum GhostEnd: CaseIterable { case release, cancel, hide, participantLost, failedCommit }

@Test(.macOSTestApplication, .macOSUI, arguments: GhostEnd.allCases) @MainActor
private func ghostOverlayCleansUpEveryGestureExit(ending: GhostEnd) throws {
    let fixture = try GhostGestureFixture()
    let controller = fixture.controller
    let handle = try #require(controller.visibleHandleView)
    let input = try #require(handle.window as? DividerHandlePanel)
    fixture.tick(dx: 50)
    let finalFrame = try #require(controller.dragOverlay.drawing?.frame)
    if ending == .failedCommit { fixture.system.failedFrameWriteNumbers[fixture.system.windows[0].id] = [1] }
    switch ending {
    case .release, .failedCommit: controller.end(at: fixture.point(dx: 50))
    case .cancel: controller.cancelActiveGesture()
    case .hide: controller.hideAndCancel()
    case .participantLost:
        fixture.system.windows.removeLast()
        controller.refresh(boundaries: fixture.state.boundaries(in: fixture.bounds, displayID: fixture.display))
    }
    #expect(!controller.isDragging)
    #expect(!controller.dragOverlay.isVisible)
    #expect(controller.dragOverlay.previewViews.isEmpty && controller.limitedGhostWindowIDs.isEmpty)
    #expect(handle.drawsLens && handle.drawingSink == nil && handle.drawingFrame == nil)
    #expect(input.frame == finalFrame)
    // Reduced Motion can finish retraction and hide both windows immediately
    // when the pointer is away. Drawing ownership must still be restored.
    #expect(input.decorationWindow.isVisible == input.isVisible)
    #expect(handle.showsGlass)
    controller.hideAndCancel()
}

/// Live Resize draws the moving knob in the overlay, without previews, and
/// keeps the input window still. Moving the window that owns the drag made
/// active Chromium browsers stall their own resizes.
@Test(.macOSTestApplication, .macOSUI) @MainActor func liveDividerDrawsInTheOverlayAndKeepsItsInputWindowStill() throws {
    let fixture = try GhostGestureFixture(live: true)
    defer { fixture.controller.hideAndCancel() }
    let handle = try #require(fixture.controller.visibleHandleView)
    let before = handle.window?.frame
    fixture.tick(dx: 50)
    #expect(handle.window?.frame == before)
    #expect(!handle.drawsLens && handle.drawingSink != nil)
    #expect(fixture.controller.dragOverlay.isVisible)
    #expect(fixture.controller.dragOverlay.previewViews.isEmpty)
    #expect(!fixture.system.frameWriteCounts.isEmpty)
}

@MainActor private func dragLensLayerTree(_ root: CALayer) -> [CALayer] {
    [root] + (root.sublayers ?? []).flatMap(dragLensLayerTree)
}

/// Cancelling the divider during a landing hold, for example on a mode
/// change, ends the hold's poll with the overlay.
@Test(.macOSTestApplication, .macOSUI) @MainActor func hideAndCancelEndsALandingHold() async throws {
    let fixture = try GhostGestureFixture()
    let controller = fixture.controller
    fixture.tick(dx: 50)
    fixture.system.readsBeforeSettling = 1000
    controller.end(at: fixture.point(dx: 50))
    try #require(controller.dragOverlay.isVisible)
    let landing = try #require(controller.landingTask)
    controller.hideAndCancel()
    #expect(!controller.dragOverlay.isVisible)
    var reads = 0
    fixture.system.targetedSnapshotHandler = { _ in reads += 1 }
    await landing.value
    #expect(reads == 0, "the landing poll kept reading windows")
}

/// A window that grows a little still shows its old frame until it draws.
/// That old frame is near the target, but it is not a landing.
@Test(.macOSTestApplication, .macOSUI) @MainActor func ghostPreviewsWaitForAWindowStillDrawingItsOldFrame() async throws {
    let clock = ManualClock()
    let fixture = try GhostGestureFixture(clock: clock.clock)
    let controller = fixture.controller
    defer { controller.hideAndCancel() }
    let left = fixture.system.windows[0]
    fixture.tick(dx: 12)
    fixture.system.drawnFrameOverrides = [left.id: left.frame]
    controller.end(at: fixture.point(dx: 12))
    let target = try #require(fixture.system.windows.first { $0.id == left.id }?.frame)
    #expect(target.size.width > left.frame.size.width && target.size.width - left.frame.size.width <= 24)
    let firstPoll = clock.now.advanced(by: .milliseconds(33))
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
    try #require(clock.hasSleeper(until: firstPoll), "The landing hold must use its injected clock")
    // Advance the hold without advancing past its 250 ms deadline. Executor load cannot expire it.
    clock.advance(by: .milliseconds(120))
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
    try #require(controller.dragOverlay.isVisible && !controller.dragOverlay.isFading,
                 "The previews left while the window still drew its old frame")
    try #require(clock.hasSleeper(until: clock.now.advanced(by: .milliseconds(33))),
                 "The landing hold did not poll")
    // Once WindowServer shows the new frame, the previews fade away.
    fixture.system.drawnFrameOverrides = [:]
    let landing = try #require(controller.landingTask)
    clock.advance(by: .milliseconds(33))
    await landing.value
    try #require(controller.dragOverlay.isFading)
    let fade = try #require(controller.dragOverlay.fadeTask)
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
    #expect(clock.hasSleeper(until: clock.now.advanced(by: .milliseconds(120))))
    clock.advance(by: .milliseconds(120))
    await fade.value
    #expect(!controller.dragOverlay.isVisible)
}

/// A drag that starts during the landing fade keeps full-opacity previews.
@Test(.macOSTestApplication, .macOSUI) @MainActor func aDragDuringTheLandingFadeKeepsItsPreviews() async throws {
    let clock = ManualClock()
    let fixture = try GhostGestureFixture(clock: clock.clock)
    let controller = fixture.controller
    defer { controller.hideAndCancel() }
    fixture.tick(dx: 50)
    // The window never draws its new frame, so the hold ends at its deadline.
    fixture.system.readsBeforeSettling = 1000
    controller.end(at: fixture.point(dx: 50))
    let landing = try #require(controller.landingTask)
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
    clock.advance(by: .milliseconds(249))
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
    #expect(controller.dragOverlay.isVisible && !controller.dragOverlay.isFading)
    clock.advance(by: .milliseconds(33))
    await landing.value
    try #require(controller.dragOverlay.isFading)
    let oldFade = try #require(controller.dragOverlay.fadeTask)
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
    #expect(clock.hasSleeper(until: clock.now.advanced(by: .milliseconds(120))))
    try fixture.begin()
    fixture.tick(dx: 30)
    #expect(controller.isDragging)
    #expect(controller.dragOverlay.isVisible && !controller.dragOverlay.isFading)
    #expect(controller.dragOverlay.panel?.alphaValue == 1)
    clock.advance(by: .milliseconds(120))
    await oldFade.value
    #expect(controller.isDragging)
    #expect(controller.dragOverlay.isVisible)
    #expect(controller.dragOverlay.panel?.alphaValue == 1)
    #expect(!controller.dragOverlay.previewViews.isEmpty)
}

/// After a release the handle retracts for a moment. A pointer that comes
/// back to the divider meanwhile takes the handle back at once, so a quick
/// second drag grabs the divider, not the application's window edge.
@Test(.macOSTestApplication, .macOSUI) @MainActor func aQuickSecondDragTakesTheRetractingHandleBack() throws {
    let fixture = try GhostGestureFixture()
    let controller = fixture.controller
    defer { controller.hideAndCancel() }
    let input = try #require(controller.visibleHandleView?.window as? DividerHandlePanel)
    controller.refresh(boundaries: fixture.state.boundaries(in: fixture.bounds, displayID: fixture.display))
    fixture.tick(dx: 30)
    controller.end(at: fixture.point(dx: 30))
    // A release always stops the handle taking clicks; it retracts unless
    // Reduce Motion is on.
    #expect(input.ignoresMouseEvents)
    controller.updateHover(at: fixture.point(dx: 0))
    #expect(!input.ignoresMouseEvents)
}

/// A Live drag asks a window to shrink below a minimum it never reported, so
/// the growing neighbour is held. With the pointer still, the display ticks
/// stop solving and redrawing once a tick has nothing to write.
@Test(.macOSTestApplication, .macOSUI) @MainActor func aHeldLiveWindowStopsIdleDisplayTicks() throws {
    let fixture = try GhostGestureFixture(live: true)
    let controller = fixture.controller
    defer { controller.hideAndCancel() }
    let right = fixture.system.windows[1].id
    fixture.system.enforcedMinimumWidths[right] = 380
    // The right window refuses to shrink to 300 points.
    fixture.tick(dx: 100)
    let writes = fixture.system.frameWriteCounts
    let drawn = controller.overlayPresentationCount
    for _ in 0..<10 { fixture.ticks.fire() }
    // One idle tick finds the left window held and writes nothing.
    #expect(controller.overlayPresentationCount <= drawn + 1)
    #expect(fixture.system.frameWriteCounts == writes)
    #expect(controller.isDragging)
    let left = try #require(fixture.system.windows.first { $0.id != right })
    let held = try #require(fixture.system.windows.first { $0.id == right })
    #expect(left.frame.maxX <= held.frame.minX + 0.5)
}

