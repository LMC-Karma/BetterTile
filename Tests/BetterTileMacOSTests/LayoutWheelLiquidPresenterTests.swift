import AppKit
import Metal
import Testing
#if !BETTERTILE_TEST_HOOKS
#error("Tests require BETTERTILE_TEST_HOOKS. Use Tools/test.sh LOG --release for Release tests.")
#endif
@_spi(LiquidWheelPrototype) @testable import BetterTileCore
@_spi(LiquidWheelPrototype) @testable import BetterTileMacOS

/// The panel opens far outside every display, so nothing appears on screen.
/// `WheelTestClock` replaces the display link; the GPU work is real.
@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelLiquidPresenterTests {
    private let offscreen = BTPoint(x: -20_000, y: -20_000)
    private let grouped = LayoutWheelLiquidContent(configuration: .init(style: .grouped), levelCount: .two)

    private func selection(_ sector: LayoutWheelSector, ring: LayoutWheelRing = .outer) -> LayoutWheelLiquidState {
        let content = grouped
        let index = content.ringIndex(ring) ?? 0
        let angle = content.layout.slotAngle(sector.rawValue)
        let radius = content.layout.iconRadii[index]
        return .init(selection: .init(ring: ring, sector: sector),
                     pointer: BTPoint(x: cos(angle) * radius, y: sin(angle) * radius))
    }

    private func makePresenter(_ clock: WheelTestClock) -> LayoutWheelLiquidPresenter {
        let presenter = LayoutWheelLiquidPresenter(clock: clock)
        presenter.reduceMotion = false
        presenter.dark = true
        presenter.opaque = false
        return presenter
    }

    @Test(.liquidPipeline) func clockRunsOnlyWhileTheModelMoves() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let clock = WheelTestClock()
        let presenter = makePresenter(clock)
        #expect(presenter.open(grouped, center: offscreen))
        #expect(clock.isRunning)
        clock.settle(hz: 120)
        #expect(!clock.isRunning)
        let resting = presenter.renderedFrameCount
        // The same state again, and the clock stays stopped.
        presenter.update(.init())
        #expect(!clock.isRunning)
        // A new aim wakes it; it stops again once the snap settles.
        presenter.update(selection(.right))
        #expect(clock.isRunning)
        clock.settle(hz: 120)
        #expect(!clock.isRunning)
        let settled = presenter.renderedFrameCount
        #expect(settled > resting)
        #expect(presenter.currentModel?.isAtRest == true)
        // Pointer motion inside the same slot draws nothing new.
        var same = selection(.right)
        same.pointer = BTPoint(x: 110, y: 2)
        presenter.update(same)
        #expect(!clock.isRunning)
        #expect(presenter.renderedFrameCount == settled)
        presenter.close()
    }

    @Test(.liquidPipeline) func closingFreesTheDrawablesAndStopsEverything() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        for ending in [LayoutWheelLiquid.Ending.commit, .cancel] {
            let clock = WheelTestClock()
            let presenter = makePresenter(clock)
            var closedCount = 0
            presenter.onClosed = { closedCount += 1 }
            #expect(presenter.open(grouped, center: offscreen, state: selection(.left)))
            #expect(presenter.holdsDrawables && presenter.isVisible)
            clock.settle(hz: 120)
            let full = try #require(presenter.drawableSizeForTesting)
            #expect(full.width >= grouped.diameter && full.height >= grouped.diameter)
            presenter.end(ending)
            #expect(clock.isRunning)
            var frames = 0
            while clock.isRunning, frames < 120 { clock.frame(hz: 120); frames += 1 }
            #expect(frames < (ending == .commit ? 60 : 40))
            #expect(closedCount == 1)
            #expect(!presenter.isOpen && !presenter.isVisible)
            // The real release: the layer's drawables shrink to one pixel.
            #expect(presenter.drawableSizeForTesting == CGSize(width: 1, height: 1))
            #expect(!presenter.holdsDrawables)
            #expect(!clock.isRunning)
            // Late input after closing does nothing.
            presenter.update(selection(.top))
            presenter.end(.commit)
            #expect(!clock.isRunning && closedCount == 1)
        }
    }

    @Test(.liquidPipeline) func preparingDuringTheHoldShowsNothingAndOpenReusesIt() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let clock = WheelTestClock()
        let presenter = makePresenter(clock)
        #expect(presenter.prepareToOpen(grouped))
        #expect(!presenter.isVisible && !presenter.isOpen && !clock.isRunning)
        #expect(presenter.holdsDrawables)
        #expect(presenter.renderedFrameCount == 0)
        let atlas = try #require(presenter.atlasForTesting)
        #expect(presenter.open(grouped, center: offscreen))
        // The icons drawn at the hold are the ones the open uses.
        #expect(presenter.atlasForTesting === atlas)
        #expect(presenter.renderedFrameCount == 0 && presenter.isVisible)
        clock.frame()
        #expect(presenter.renderedFrameCount == 1)
        presenter.close()
        #expect(!presenter.holdsDrawables)
        // The next hold sets the drawables up again.
        #expect(presenter.prepareToOpen(grouped))
        #expect(presenter.holdsDrawables && !presenter.isVisible)
    }

    @Test(.liquidPipeline) func offscreenFrameDrawsTheBodyAndLeavesTheCornersClear() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let pipeline = try #require(LayoutWheelLiquidPipeline.prepare())
        let encoder = try #require(LayoutWheelLiquidEncoder(pipeline: pipeline))
        var model = LayoutWheelLiquid(layout: grouped.layout)
        model.open()
        for _ in 0..<120 { model.advance(1 / 60) }
        let size = CGSize(width: grouped.diameter, height: grouped.diameter)
        let image = try #require(encoder.image(model, style: .make(dark: true, opaque: false), size: size, scale: 1))
        let rep = NSBitmapImageRep(cgImage: image)
        func alpha(_ x: Int, _ y: Int) -> CGFloat { rep.colorAt(x: x, y: y)?.alphaComponent ?? -1 }
        let side = Int(grouped.diameter)
        #expect(alpha(2, 2) == 0)
        // The ring ends before its shadow. Exterior fragments must still
        // draw that shadow even when they skip the lighting calculations.
        let shadow = alpha(side / 2, side / 2 + Int(grouped.layout.outerRadius) + 6)
        #expect(shadow > 0 && shadow < 0.2)
        // Inside the outer ring, between two icons.
        let angle = grouped.layout.slotAngle(0) + .pi / 8
        let r = grouped.layout.iconRadii[1]
        #expect(alpha(side / 2 + Int(cos(angle) * r), side / 2 + Int(sin(angle) * r)) > 0.2)
    }

}
