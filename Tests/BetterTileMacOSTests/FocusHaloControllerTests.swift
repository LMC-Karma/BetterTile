import AppKit
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileMacOS

@MainActor private func makeController(clock: ManualClock, reduceMotion: Bool = false)
    -> (FocusHaloController, () -> [Int]) {
    let controller = FocusHaloController(clock: clock.clock)
    var ordered: [Int] = []
    controller.mainScreenFrame = { CGRect(x: 0, y: 0, width: 1920, height: 1080) }
    controller.backingScale = { _ in 2 }
    controller.reduceMotion = { reduceMotion }
    controller.orderAbove = { _, number in ordered.append(number) }
    controller.usesDisplayLink = false
    controller.liveWindow = { _ in nil }
    return (controller, { ordered })
}

private func target(_ id: String, number: Int, x: Double = 200) -> FocusHaloTarget {
    FocusHaloTarget(windowID: WindowID(rawValue: id), frame: BTRect(x: x, y: 100, width: 800, height: 500),
                    windowNumber: number, cornerRadius: 16)
}

@MainActor
@Test(.macOSTestApplication, .timeLimit(.minutes(1))) func focusHaloPanelWrapsTheWindowAndFreesEverythingAtTheEnd() async throws {
    let clock = ManualClock()
    let (controller, ordered) = makeController(clock: clock)
    controller.show(target("a", number: 42))
    let panel = try #require(controller.panel)
    // 3 pt spread plus three blur deviations on every side, in AppKit coordinates.
    #expect(panel.frame == CGRect(x: 161, y: 1080 - 600 - 39, width: 878, height: 578))
    #expect(panel.ignoresMouseEvents)
    #expect(!panel.canBecomeKey)
    #expect(panel.sharingType == .none)
    #expect(ordered() == [42])
    #expect(controller.playingWindowID == WindowID(rawValue: "a"))
    #expect(controller.glowLayer?.animation(forKey: "FocusHaloFade") != nil)
    #expect(controller.gradientLayer?.animation(forKey: "FocusHaloSweep") != nil)
    // The soft glow renders at half a pixel per point and at most 60 frames a second.
    #expect(controller.glowLayer?.shouldRasterize == true)
    #expect(controller.glowLayer?.rasterizationScale == 0.5)
    #expect(controller.glowLayer?.animation(forKey: "FocusHaloFade")?.preferredFrameRateRange.maximum == 60)

    let end = try #require(controller.endTask)
    await clock.waitForSleepers(count: 1)
    clock.advance(by: .milliseconds(1_050))
    await clock.drain(end)
    #expect(controller.panel == nil)
    #expect(controller.glowLayer == nil)
    #expect(controller.gradientLayer == nil)
    #expect(controller.playingWindowID == nil)
    #expect(controller.endTask == nil)
    #expect(!panel.isVisible)
    #expect(panel.contentView == nil)
}

@MainActor
@Test(.macOSTestApplication) func repeatForTheSameWindowKeepsTheHaloAndANewWindowReplacesIt() async throws {
    let clock = ManualClock()
    let (controller, ordered) = makeController(clock: clock)
    controller.show(target("a", number: 1))
    let first = try #require(controller.panel)
    controller.show(target("a", number: 1))
    #expect(controller.panel === first)
    // The same window after a snap: the halo follows it.
    controller.show(target("a", number: 1, x: 260))
    #expect(controller.panel === first && first.frame.minX == 260 - FocusHaloAppearance.padding)
    let edge = try #require(controller.edgeLayer)
    controller.show(target("b", number: 2, x: 900))
    #expect(controller.panel !== first)
    #expect(controller.playingWindowID == WindowID(rawValue: "b"))
    #expect(ordered() == [1, 1, 2])
    // The old one fades out while the new one comes in.
    #expect((edge.animation(forKey: "FocusHaloFade") as? CABasicAnimation)?.duration == FocusHaloAppearance.leaveTime)
    #expect(first.contentView != nil)
    // The new halo's own end waits too.
    await clock.waitForSleepers(count: 2)
    clock.advance(by: .milliseconds(200))
    #expect(await waitUntil { first.contentView == nil })
    controller.cancel()
    #expect(controller.panel == nil)
}

@MainActor
@Test(.macOSTestApplication) func reduceMotionPlaysAPlainFade() throws {
    let (controller, _) = makeController(clock: ManualClock(), reduceMotion: true)
    controller.show(target("a", number: 1))
    #expect(controller.glowLayer?.animation(forKey: "FocusHaloFade") != nil)
    #expect(controller.gradientLayer?.animation(forKey: "FocusHaloSweep") == nil)
    controller.cancel()
}

@MainActor
@Test(.macOSTestApplication) func screenRecordingSettingReachesThePanel() throws {
    let (controller, _) = makeController(clock: ManualClock())
    controller.showsInScreenRecordings = true
    controller.show(target("a", number: 1))
    #expect(controller.panel?.sharingType == .readOnly)
    controller.cancel()
}

@MainActor private func waitUntil(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1_000 where !condition() { await Task.yield() }
    return condition()
}

// MARK: - Following the window

/// The window as WindowServer shows it, changed by the test.
@MainActor private final class ShownWindow {
    var state: FocusHaloController.LiveWindow?
    private(set) var reads = 0

    init(_ frame: BTRect) { state = .init(frame: frame, isOnScreen: true) }
    func read() -> FocusHaloController.LiveWindow? { reads += 1; return state }
}

@MainActor private func panelFrame(around frame: BTRect) -> CGRect {
    CoordinateConverter.toAppKit(FocusHaloAppearance.panelRect(around: frame),
                                 mainScreenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
}

@MainActor
@Test(.macOSTestApplication) func haloFollowsALateResizeWithoutRestartingItsFade() throws {
    let (controller, ordered) = makeController(clock: ManualClock())
    let old = BTRect(x: 60, y: 80, width: 500, height: 400)
    let window = ShownWindow(old)
    controller.liveWindow = { _ in window.read() }
    // The app already reports the new frame. Its window still shows the old one.
    let requested = target("a", number: 1)
    controller.show(requested)
    defer { controller.cancel() }
    let panel = try #require(controller.panel)
    #expect(panel.frame == panelFrame(around: old))
    let glow = try #require(controller.glowLayer), edge = try #require(controller.edgeLayer)
    let mask = try #require(glow.mask?.contents) as AnyObject
    let fades = [glow, edge].map { $0.animation(forKey: "FocusHaloFade") }

    // The app applies the new size, then corrects it to its own size steps.
    for frame in [requested.frame, BTRect(x: 200, y: 100, width: 793, height: 487)] {
        window.state?.frame = frame
        controller.followWindow()
        #expect(controller.panel === panel)
        #expect(panel.frame == panelFrame(around: frame))
        #expect(edge.frame == CGRect(origin: .zero, size: panel.frame.size)
            .insetBy(dx: FocusHaloAppearance.padding - 0.75, dy: FocusHaloAppearance.padding - 0.75))
        #expect(glow.frame.size == panel.frame.size && glow.mask?.frame.size == panel.frame.size)
        #expect(controller.playingTarget?.frame == frame)
    }
    for (layer, fade) in zip([glow, edge], fades) { #expect(layer.animation(forKey: "FocusHaloFade") === fade) }
    #expect(glow.mask?.contents as AnyObject === mask, "An ordinary resize made another mask image")
    #expect(ordered() == [1], "A move changed the window order")

    // A repeat of the same request keeps the halo that already followed.
    controller.show(requested)
    #expect(controller.panel === panel)
}

@MainActor
@Test(.macOSTestApplication, arguments: ["closed", "hidden"]) func haloEndsWithItsWindow(_ end: String) {
    let (controller, _) = makeController(clock: ManualClock())
    let window = ShownWindow(target("a", number: 1).frame)
    controller.liveWindow = { _ in window.read() }
    controller.show(target("a", number: 1))
    controller.followWindow()
    #expect(controller.panel != nil)
    if end == "closed" { window.state = nil } else { window.state?.isOnScreen = false }
    controller.followWindow()
    #expect(controller.panel == nil)
    #expect(controller.playingTarget == nil)
    let reads = window.reads
    controller.followWindow()
    #expect(window.reads == reads, "An ended halo still read the window")
}

@MainActor
@Test(.macOSTestApplication) func displayLinkRunsOnlyWhileAHaloPlays() {
    let (controller, _) = makeController(clock: ManualClock())
    controller.usesDisplayLink = true
    #expect(!controller.isFollowing)
    controller.show(target("a", number: 1))
    #expect(controller.isFollowing)
    controller.cancel()
    #expect(!controller.isFollowing)
}

@MainActor
@Test(.macOSTestApplication) func preparedPanelStaysHiddenUntilTheGlideLands() async throws {
    let clock = ManualClock()
    let (controller, ordered) = makeController(clock: clock)
    let landing = target("a", number: 1)
    controller.prepare(landing)
    let panel = try #require(controller.panel)
    #expect(controller.edgeLayer?.isHidden == true && controller.glowLayer?.isHidden == true)
    #expect(controller.playingTarget == nil && !controller.isFollowing)

    // The fade starts on the media clock. Read that clock on both sides of the
    // call, so a slow test host cannot fail this check.
    let before = CACurrentMediaTime()
    controller.show(landing, elapsed: 0.3)
    let after = CACurrentMediaTime()
    #expect(controller.panel === panel, "The landing opened a new panel, which draws one refresh late")
    #expect(controller.edgeLayer?.isHidden == false && controller.glowLayer?.isHidden == false)
    let fade = try #require(controller.edgeLayer?.animation(forKey: "FocusHaloFade"))
    #expect(fade.beginTime >= before - 0.3 && fade.beginTime <= after - 0.3, "The fade did not start 0.3 s before the landing")
    #expect(controller.playingTarget == landing)
    #expect(ordered() == [1])
    controller.cancel()

    // A window can change its corners during the flight.
    controller.prepare(landing)
    var rounder = landing
    rounder.cornerRadius = 26
    controller.show(rounder, elapsed: 0.3)
    #expect(controller.edgeLayer?.cornerRadius == 26.75)
    controller.cancel()

    // Another window's halo does not take the prepared panel.
    controller.prepare(landing)
    let unused = try #require(controller.panel)
    controller.show(target("b", number: 2))
    #expect(controller.panel !== unused && unused.contentView == nil)

    // A Glide that never lands leaves nothing behind.
    controller.prepare(landing)
    let end = try #require(controller.endTask)
    await clock.waitForSleepers(count: 1)
    clock.advance(by: .milliseconds(1_050))
    await clock.drain(end)
    #expect(controller.panel == nil)
}

// MARK: - The glow's mask

@Test func focusHaloMaskStaysSmallForAnyWindowSize() throws {
    let window = BTSize(width: 3000, height: 2000)
    let large = FocusHaloMask.Shape(window: window, radius: 16)
    // Two 30 pt corners with one point between them, and the glow around them.
    #expect(large.pointWidth == 61 + 78 && large.pointHeight == 61 + 78)
    #expect(FocusHaloMask.Shape(window: BTSize(width: 900, height: 700), radius: 16) == large)
    let center = large.center(in: window)
    #expect(abs(center.midX - 0.5) < 0.01 && abs(center.midY - 0.5) < 0.01)
    #expect(FocusHaloMask.make(large)?.width == 139)

    let tiny = BTSize(width: 50, height: 40)
    let small = FocusHaloMask.Shape(window: tiny, radius: 16)
    #expect(small.width == 50 && small.height == 40)
    #expect(small.center(in: tiny) == CGRect(x: 0, y: 0, width: 1, height: 1))
}

@Test func focusHaloMaskLeavesTheDocumentAndExteriorClear() throws {
    let image = try #require(FocusHaloMask.make(.init(window: BTSize(width: 400, height: 400), radius: 16)))
    let data = try #require(image.dataProvider?.data as Data?)
    func alpha(_ x: Int, _ y: Int) -> UInt8 { data[(y * image.width + x) * 4 + 3] }
    let middle = image.width / 2
    #expect(alpha(middle, middle) == 0)
    #expect(alpha(0, middle) <= 2)
    // The blurred shape reaches 3 pt past the window, 36 pt in: half strength.
    #expect((120...135).contains(alpha(36, middle)))
}
