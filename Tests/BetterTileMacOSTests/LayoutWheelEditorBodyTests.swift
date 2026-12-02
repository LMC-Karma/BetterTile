import AppKit
import IOSurface
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelEditorBodyTests {
    private func key(_ configure: (inout LayoutWheelConfiguration) -> Void = { _ in }, dark: Bool = false,
                     opaque: Bool = false, pixelsPerPoint: Double = 3.9) -> LayoutWheelEditorBody.Key {
        var wheel = LayoutWheelConfiguration()
        configure(&wheel)
        return .init(configuration: wheel, dark: dark, opaque: opaque, pixelsPerPoint: pixelsPerPoint)
    }

    private func stub(_ calls: @escaping () -> Void) -> (LayoutWheelEditorBody.Key) -> LayoutWheelEditorBodyPicture? {
        { _ in
            calls()
            let surface = IOSurface(properties: [.width: 4, .height: 4, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])!
            return .init(body: surface, diameter: 4, droplet: nil)
        }
    }

    @Test func rendersOncePerKeyKeepsOnePictureAndFreesItWhenTheWindowCloses() {
        var calls = 0
        weak var image: IOSurface?
        weak var cache: LayoutWheelEditorBody?
        do {
            let bodies = LayoutWheelEditorBody(render: stub { calls += 1 })
            cache = bodies
            let custom = key()
            #expect(bodies.picture(for: custom) == nil)
            #expect(calls == 0) // A body pass never renders.
            bodies.load(custom)
            image = bodies.picture(for: custom)?.body
            #expect(image != nil && calls == 1 && bodies.renderCount == 1)
            bodies.load(custom)
            #expect(calls == 1)
            // Another key replaces the picture: the old one is no longer served.
            let grouped = key { $0.style = .grouped }
            bodies.load(grouped)
            #expect(calls == 2)
            #expect(bodies.picture(for: custom) == nil && bodies.picture(for: grouped) != nil)
            bodies.load(custom)
            #expect(calls == 3)
            let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            bodies.observe(window: window)
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
            #expect(!bodies.isActive && !bodies.hasPicture)
            #expect(bodies.picture(for: custom) == nil)
            bodies.load(custom)
            #expect(calls == 3) // A closed window renders nothing.
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            bodies.load(custom)
            #expect(calls == 4)
            bodies.removeAll()
            #expect(!bodies.hasPicture)
            // Leaving every window frees the picture too.
            bodies.load(custom)
            bodies.observe(window: nil)
            #expect(!bodies.hasPicture && !bodies.isActive)
        }
        #expect(image == nil && cache == nil)
    }

    @Test func aFailedRenderLeavesNoPictureAndTriesAgainOnTheNextLoad() {
        var calls = 0
        let bodies = LayoutWheelEditorBody { _ in calls += 1; return nil }
        bodies.load(key())
        #expect(bodies.picture(for: key()) == nil && bodies.renderCount == 0)
        bodies.load(key())
        #expect(calls == 2)
    }

    @Test func onlyDrawnPropertiesChangeTheKey() {
        let base = key()
        // Contents, icons, size and motion are overlays or a uniform scale: no new render.
        #expect(key { $0.innerSlots[0] = .repairBento } == base)
        #expect(key { $0.outerSlots[3] = nil } == base)
        #expect(key { $0.groupOverrides[2] = .init(quickAction: nil, options: []) } == base)
        #expect(key { $0.appearance.size = .large } == base)
        #expect(key { $0.appearance.liquid.motion.opening = .bloom } == base)
        #expect(key { $0.appearance.liquid.look.names = .hidden } == base)
        // Style, levels, appearance, translucency and the highlight colour are drawn.
        #expect(key { $0.style = .grouped } != base)
        #expect(key { $0.levelCount = .two } != base)
        #expect(key(dark: true) != base)
        #expect(key(opaque: true) != base)
        #expect(key { $0.appearance.liquid.translucency.light = 0.6 } != base)
        #expect(key { $0.appearance.liquid.look.highlightColour = .violet } != base)
        // Only the translucency of the drawn appearance counts, and never for the opaque body.
        #expect(key { $0.appearance.liquid.translucency.dark = 0.9 } == base)
        #expect(key({ $0.appearance.liquid.translucency.light = 0.9 }, opaque: true) == key(opaque: true))
        // Droplets have their own scale, used only by Grouped.
        #expect(key(pixelsPerPoint: 3).dropletPixelsPerPoint == 0)
        #expect(LayoutWheelEditorBody.Key(configuration: .init(style: .grouped), dark: false, opaque: false,
                                           pixelsPerPoint: 3, dropletPixelsPerPoint: 2.4).dropletPixelsPerPoint == 2.5)
        // Scale is rounded up to quarter steps.
        #expect(key(pixelsPerPoint: 3.86).pixelsPerPoint == 4)
        #expect(key(pixelsPerPoint: 3.86) == key(pixelsPerPoint: 3.9))
    }

    @Test func geometryMatchesTheRenderedContent() {
        for style in LayoutWheelStyle.allCases {
            for levels in LayoutWheelLevelCount.allCases {
                let geometry = LayoutWheelEditorBodyGeometry(style: style, levelCount: levels)
                let layout = LayoutWheelLiquidDefaults.content(configuration: .init(style: style, levelCount: levels)).layout
                #expect(geometry.outerRadius == layout.outerRadius)
                #expect(geometry.wellRadius == layout.wellRadius)
                #expect(geometry.iconRadii == layout.iconRadii)
                #expect((geometry.stepRadius == nil) == (levels == .one))
            }
        }
    }

    @Test func aTintChangeKeepsTheOldPictureUntilItRenders() {
        var calls = 0
        let bodies = LayoutWheelEditorBody(render: stub { calls += 1 })
        let first = key()
        bodies.load(first)
        let lighter = key { $0.appearance.liquid.translucency.light = 0.8 }
        #expect(bodies.canDefer(lighter))
        #expect(bodies.picture(for: lighter) != nil) // stands in while the slider moves
        #expect(!bodies.canDefer(first))
        let grouped = key { $0.style = .grouped }
        #expect(!bodies.canDefer(grouped) && bodies.picture(for: grouped) == nil) // a new shape renders at once
        bodies.load(lighter)
        #expect(calls == 2)
    }

    @Test(.liquidPipeline) func rendersANeutralLabelFreeBodyAndADropletSizedSurface() throws {
        for style in LayoutWheelStyle.allCases {
            let bodies = LayoutWheelEditorBody()
            let key = LayoutWheelEditorBody.Key(configuration: .init(style: style), dark: false, opaque: false,
                                                pixelsPerPoint: 3, dropletPixelsPerPoint: 2.4)
            bodies.load(key)
            let picture = try #require(bodies.picture(for: key))
            let bitmap = try #require(image(picture.body))
            #expect(bitmap.width == Int(ceil(picture.diameter * 3)))
            #expect(alpha(bitmap, x: bitmap.width / 2, y: bitmap.height / 2) > 0) // the well is drawn
            #expect(alpha(bitmap, x: 0, y: 0) == 0) // the square's corner stays clear
            if style == .grouped {
                let droplet = try #require(picture.droplet)
                // The viewport covers only the droplet square (20 pt + 1 pt each way), not a whole wheel.
                #expect(droplet.width == Int(ceil(42 * 2.5)) && droplet.height == droplet.width)
                let dropletImage = try #require(image(droplet))
                #expect(alpha(dropletImage, x: dropletImage.width / 2, y: dropletImage.height / 2) > 0)
            } else {
                #expect(picture.droplet == nil)
            }
        }
    }

    /// The renderer writes "Cancel" in the well when nothing is selected. The editor draws its own label,
    /// so the cached body must leave the well empty: its centre has no dark ink, unlike a labelled render.
    @Test(.liquidPipeline) func theBodyWellCarriesNoCentreLabel() throws {
        for dark in [false, true] {
            let bodies = LayoutWheelEditorBody()
            let key = key(dark: dark, pixelsPerPoint: 3)
            bodies.load(key)
            let picture = try #require(bodies.picture(for: key))
            let body = try #require(image(picture.body))
            var labelled = LayoutWheelConfiguration()
            labelled.appearance.liquid = .init(appearance: dark ? .dark : .light)
            labelled.appearance.liquid.feel.stretch = 0
            labelled.appearance.liquid.motion.pointerLean = false
            let withLabel = try #require(LayoutWheelStyleSnapshots.render(configuration: labelled, dark: dark, state: .init(),
                drawIcons: false, pixelsPerPoint: 3)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            #expect(withLabel.width == body.width)
            #expect(inkSpread(withLabel) > 40) // the "Cancel" text is there to be found
            #expect(inkSpread(body) < 12)      // and it is gone from the editor's still
        }
    }

    /// The spread of brightness across the centre 24 × 24 pt of the well.
    private func inkSpread(_ image: CGImage) -> Int {
        let side = image.width / 10
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -(image.width - side) / 2, y: -(image.height - side) / 2,
                                       width: image.width, height: image.height))
        var low = 255, high = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let value = (Int(pixels[index]) + Int(pixels[index + 1]) + Int(pixels[index + 2])) / 3
            low = min(low, value); high = max(high, value)
        }
        return high - low
    }

    /// A copy of a surface's pixels, for reading in tests.
    private func image(_ surface: IOSurface) -> CGImage? {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let data = Data(bytes: surface.baseAddress, count: surface.bytesPerRow * surface.height)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: surface.width, height: surface.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: surface.bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                    | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func alpha(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return pixel[3]
    }
}
