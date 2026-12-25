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
        clock.settle()
        #expect(!clock.isRunning)
        let resting = presenter.renderedFrameCount
        // The same state again, and the clock stays stopped.
        presenter.update(.init())
        #expect(!clock.isRunning)
        // A new aim wakes it; it stops again once the snap settles.
        presenter.update(selection(.right))
        #expect(clock.isRunning)
        clock.settle()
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
            clock.settle()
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

    // MARK: Swapping presets

    private let small = LayoutWheelLiquidContent(configuration: .init(levelCount: .one), levelCount: .one)

    private func named(_ name: String) -> LayoutWheelLiquidState {
        var state = LayoutWheelLiquidState()
        state.presetName = name
        return state
    }

    @Test(.liquidPipeline, arguments: [true, false]) func aSwapKeepsThePanelAndEndsAtRest(grows: Bool) throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let clock = WheelTestClock()
        let presenter = makePresenter(clock)
        let first = grows ? small : grouped, second = grows ? grouped : small
        let side = max(first.diameter, second.diameter)
        #expect(small.diameter < grouped.diameter)
        let reserved = BTRect(x: offscreen.x - side / 2, y: offscreen.y - side / 2, width: side, height: side)
        #expect(presenter.open(first, center: offscreen, state: .init(), reserving: reserved))
        clock.settle()
        let panel = presenter.panelForTesting.frame
        let label = presenter.labelImageForTesting
        let scale = try #require(presenter.metalLayerForTesting?.contentsScale)
        // The drawing area has room for both from the start. macOS can show a layer's new size on
        // another frame than its picture, so no layer may change its size or place while the wheel is open.
        let area = try #require(presenter.metalLayerForTesting).frame
        #expect(area.width >= side && area.size == panel.size)

        presenter.swap(to: second, center: offscreen, state: named("Writing"))
        #expect(clock.isRunning)
        // The name does not wait for the first frame. The window never moves or changes size.
        #expect(presenter.labelImageForTesting !== label)
        clock.frame(hz: 120)
        #expect(presenter.panelForTesting.frame == panel)
        #expect(presenter.metalLayerForTesting?.frame == area)
        #expect(presenter.drawableSizeForTesting == CGSize(width: area.width * scale, height: area.height * scale))
        clock.settle()
        #expect(!clock.isRunning && presenter.currentModel?.isAtRest == true)
        #expect(presenter.currentModel?.layout == second.layout)
        #expect(presenter.contentForTesting == second)

        presenter.end(.cancel)
        clock.settle()
        #expect(!presenter.isOpen && !presenter.isVisible)
        #expect(presenter.drawableSizeForTesting == CGSize(width: 1, height: 1))
        // The next wheel starts at its own size again.
        #expect(presenter.open(small, center: offscreen))
        #expect(abs(presenter.panelForTesting.frame.width - small.diameter) <= 1)
        #expect(abs((presenter.drawableSizeForTesting?.width ?? 0) - small.diameter * scale) <= 1)
        presenter.close()
    }

    /// How much of the blur the mask lets through at `radius`, from 0 to 1: the least and the most over 32 angles.
    private func blur(_ presenter: LayoutWheelLiquidPresenter, at radius: Double) throws -> ClosedRange<Double> {
        let mask = try #require(presenter.blurMaskForTesting), side = Int(mask.bounds.width)
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
        mask.render(in: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let values = (0..<32).map { index -> Double in
            let angle = Double(index) / 32 * 2 * .pi
            return Double(bytes[Int(Double(side) / 2 + sin(angle) * radius) * side + Int(Double(side) / 2 + cos(angle) * radius)]) / 255
        }
        return values.min()!...values.max()!
    }

    /// The colour between two icons, clear of the lines and the edge light: 4 values from 0 to 255.
    private func body(_ image: CGImage, at radius: Double, of diameter: Double) throws -> SIMD4<Double> {
        let data = try #require(image.dataProvider?.data as Data?), scale = Double(image.width) / diameter
        let angle = 13 * Double.pi / 180
        let index = Int(Double(image.height) / 2 + sin(angle) * radius * scale) * image.bytesPerRow
            + Int(Double(image.width) / 2 + cos(angle) * radius * scale) * 4
        return SIMD4(Double(data[index]), Double(data[index + 1]), Double(data[index + 2]), Double(data[index + 3]))
    }

    /// Where the drawn body has its left and right edge, in points of the panel, along its middle line.
    private func edges(_ presenter: LayoutWheelLiquidPresenter, y: Double) throws -> ClosedRange<Double> {
        let image = try #require(presenter.offscreenImageForTesting()), data = try #require(image.dataProvider?.data as Data?)
        let layer = try #require(presenter.metalLayerForTesting), scale = layer.contentsScale
        let left = layer.convert(CGPoint.zero, to: presenter.panelForTesting.contentView?.layer).x
        let row = Int(y * scale) * image.bytesPerRow, solid = (0..<image.width).filter { data[row + $0 * 4 + 3] > 90 }
        return left + Double(try #require(solid.first)) / scale...left + Double(try #require(solid.last)) / scale
    }

    /// How much of the blur the mask lets through at a point of the panel, from 0 to 1.
    private func blur(_ presenter: LayoutWheelLiquidPresenter, x: Double, y: Double) throws -> Double {
        let mask = try #require(presenter.blurMaskForTesting), width = Int(mask.bounds.width), height = Int(mask.bounds.height)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
        mask.render(in: context)
        return Double(try #require(context.data).load(fromByteOffset: Int(y) * width + Int(x), as: UInt8.self)) / 255
    }

    private func reserve(_ presenter: LayoutWheelLiquidPresenter, _ content: LayoutWheelLiquidContent) -> Bool {
        let side = grouped.diameter
        return presenter.open(content, center: offscreen, state: .init(),
                              reserving: BTRect(x: offscreen.x - side / 2, y: offscreen.y - side / 2, width: side, height: side))
    }

    /// The wheel can close at any moment of a fade. Then every wheel in the picture leaves with it.
    @Test(.liquidPipeline, arguments: zip([LayoutWheelLiquid.Ending.commit, .cancel], [1, 6])) func closingDuringAFade(
        ending: LayoutWheelLiquid.Ending, frames: Int) throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let clock = WheelTestClock()
        let presenter = makePresenter(clock)
        #expect(reserve(presenter, small))
        clock.settle()
        presenter.swap(to: grouped, center: offscreen, state: .init())
        for _ in 0..<frames { clock.frame() }
        #expect(try #require(presenter.currentModel).bodyOpacity < 1)
        presenter.end(ending)
        #expect(!presenter.acceptsInput)
        var opacity = try #require(presenter.currentModel).opacity, shown = 0
        while presenter.isOpen, shown < 60 {
            clock.frame(); shown += 1
            if let next = presenter.currentModel?.opacity { #expect(next <= opacity); opacity = next }
        }
        #expect(!presenter.isOpen && !presenter.isVisible && !clock.isRunning)
        #expect(presenter.drawableSizeForTesting == CGSize(width: 1, height: 1))
        // Nothing of the fade is left for the next wheel.
        #expect(reserve(presenter, small))
        clock.settle()
        let again = try #require(presenter.offscreenImageForTesting()?.dataProvider?.data as Data?)
        let fresh = makePresenter(clock)
        presenter.close()
        #expect(reserve(fresh, small))
        clock.settle()
        #expect(try #require(fresh.offscreenImageForTesting()?.dataProvider?.data as Data?) == again)
        fresh.close()
    }

}
