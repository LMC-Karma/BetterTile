import AppKit
import Metal
import Testing
@_spi(LiquidWheelPrototype) @testable import BetterTileCore
@_spi(LiquidWheelPrototype) @testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelLiquidRasterReuseTests {
    private func pixels(_ atlas: LayoutWheelLiquidAtlas) -> Data {
        let texture = atlas.texture
        var data = Data(count: texture.width * texture.height * 4)
        data.withUnsafeMutableBytes { bytes in
            if let base = bytes.baseAddress {
                texture.getBytes(base, bytesPerRow: texture.width * 4,
                                 from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
        }
        return data
    }

    @Test(.liquidPipeline, arguments: [LayoutWheelSize.small, .medium])
    func compactAtlasMatchesFullWidthRendering(wheelSize: LayoutWheelSize) throws {
        let pipeline = try #require(LayoutWheelLiquidPipeline.prepare())
        let encoder = try #require(LayoutWheelLiquidEncoder(pipeline: pipeline))
        var configuration = LayoutWheelConfiguration()
        configuration.appearance.size = wheelSize
        let content = LayoutWheelLiquidDefaults.content(configuration: configuration, currentMode: .manual)
        let style = LayoutWheelLiquidStyle.make(dark: false, opaque: false)
        var images = LayoutWheelLiquidImages()
        var icons: [(LayoutWheelLiquidAtlas.Key, CGImage)] = []
        for (index, slot) in content.rings[0].slots.enumerated() {
            let icon = images.icon(slot, symbol: content.iconSymbolSize(ringIndex: 0),
                                   color: style.ink, dark: false, scale: 1)
            icons.append((.ring(0, index), try #require(icon)))
        }
        images.finishIconRendering()
        let compact = try #require(LayoutWheelLiquidAtlas(device: pipeline.device, images: icons, scale: 1))
        // Two unused sets force the old width without moving the first eight icons.
        let extra = (icons + icons).enumerated().map { (LayoutWheelLiquidAtlas.Key.ring(1, $0.offset), $0.element.1) }
        let wide = try #require(LayoutWheelLiquidAtlas(device: pipeline.device, images: icons + extra, scale: 1))
        #expect(compact.texture.width == (wheelSize == .small ? 256 : 512))
        #expect(wide.texture.width == 1024)
        #expect(compact.texture.height == wide.texture.height)

        let state = LayoutWheelLiquidState(selection: .init(ring: .inner, sector: .right))
        var model = LayoutWheelLiquid(layout: content.layout)
        model.open()
        model.update(content.liquidInput(state))
        let size = CGSize(width: content.diameter, height: content.diameter)
        func render(_ atlas: LayoutWheelLiquidAtlas) throws -> Data {
            var sprites: [SIMD4<Float>] = []
            LayoutWheelLiquidPresenter.fillSprites(&sprites, model: model, content: content, state: state, atlas: atlas)
            try #require(sprites.count == icons.count * 3)
            let image = try #require(encoder.image(model, style: style, size: size, scale: 1,
                sprites: .init(atlas: atlas, instances: sprites, viewSize: size)))
            return try #require(image.dataProvider?.data) as Data
        }
        for _ in 0..<8 { model.advance(1 / 120) }
        let reference = try render(wide)
        #expect(try render(compact) == reference)
    }

    @Test(.liquidPipeline) func atlasKeepsTwoPixelGuttersAtTheWidthBoundary() throws {
        let pipeline = try #require(LayoutWheelLiquidPipeline.prepare())
        let context = try #require(CGContext(data: nil, width: 253, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 253, height: 16))
        let icon = try #require(context.makeImage())
        let icons = (0..<5).map { (LayoutWheelLiquidAtlas.Key.ring(0, $0), icon) }
        // Two icons and three gutters occupy exactly 512 pixels.
        let compact = try #require(LayoutWheelLiquidAtlas(device: pipeline.device, images: Array(icons.prefix(2)), scale: 1))
        try #require(compact.texture.width == 512 && compact.texture.height == 20)
        var expected = Data(count: 512 * 20 * 4)
        for row in 2..<18 {
            for x in [2, 257] {
                let start = (row * 512 + x) * 4
                expected[start..<(start + 253 * 4)] = Data(repeating: 255, count: 253 * 4)
            }
        }
        #expect(pixels(compact) == expected)

        // A single 509-pixel image with its gutters needs 513 pixels.
        let widerContext = try #require(CGContext(data: nil, width: 509, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let widerImage = try #require(widerContext.makeImage())
        let wider = try #require(LayoutWheelLiquidAtlas(
            device: pipeline.device, images: [(.ring(0, 0), widerImage)], scale: 1))
        #expect(wider.texture.width == 1024)

        // The fifth icon wraps. Its short shelf must not crop the first four.
        let wrapped = try #require(LayoutWheelLiquidAtlas(device: pipeline.device, images: icons, scale: 1))
        #expect(wrapped.texture.width == 1024 && wrapped.texture.height == 38)
        #expect(wrapped.entries[.ring(0, 4)]?.uv == SIMD4<Float>(2 / 1024, 20 / 38, 255 / 1024, 36 / 38))
    }

    @Test(.liquidPipeline, arguments: [LayoutWheelStyle.custom, .grouped], [LayoutWheelLevelCount.one, .two])
    func availabilityChangesKeepTheSameRasterAtlas(style: LayoutWheelStyle, levels: LayoutWheelLevelCount) throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let configuration = LayoutWheelConfiguration(style: style, levelCount: levels)
        let first = LayoutWheelLiquidDefaults.content(configuration: configuration, currentMode: .manual)
        let renderer = LayoutWheelLiquidPresenter(clock: WheelTestClock())
        renderer.dark = false
        #expect(renderer.open(first, center: .init(x: 0, y: 0), state: .init(), inPanel: false))
        defer { renderer.close() }
        let original = try #require(renderer.atlasForTesting)
        let unavailable = Set(WindowAction.allCases.map { LayoutWheelCommand.windowAction($0) })
        let changed = LayoutWheelLiquidDefaults.content(configuration: configuration,
            unavailableCommands: unavailable, layoutAvailable: false, currentMode: .manual)
        renderer.update(changed, state: .init())
        #expect(renderer.atlasForTesting === original)
        let retainedPixels = pixels(original)
        var model = try #require(renderer.currentModel)
        for _ in 0..<120 where !model.isAtRest { model.advance(1 / 60) }
        let names: [LayoutWheelLiquidPresenter.Names] = [.centre, .underIcons, .hidden]
        func sprites(_ atlas: LayoutWheelLiquidAtlas) -> [[SIMD4<Float>]] {
            names.map { name in
                var out: [SIMD4<Float>] = []
                LayoutWheelLiquidPresenter.fillSprites(&out, model: model, content: changed,
                    state: .init(), atlas: atlas, names: name)
                return out
            }
        }
        let retainedSprites = sprites(original)
        renderer.rebuildAtlasForTesting()
        let rebuilt = try #require(renderer.atlasForTesting)
        #expect(rebuilt !== original)
        let rebuiltPixels = pixels(rebuilt)
        // Cold SwiftUI glyph rasterization can round two antialias samples by one byte.
        // Atlas reuse above is exact; compare a fresh rebuild within that 8-bit rounding only.
        let deltas = zip(rebuiltPixels, retainedPixels).map { abs(Int($0) - Int($1)) }
        #expect(deltas.allSatisfy { $0 <= 1 })
        #expect(deltas.filter { $0 != 0 }.count <= 16)
        #expect(sprites(rebuilt) == retainedSprites)
        renderer.rebuildAtlasForTesting()
        let secondRebuild = try #require(renderer.atlasForTesting)
        #expect(pixels(secondRebuild) == rebuiltPixels)
        #expect(sprites(secondRebuild) == retainedSprites)
    }
    @Test(.liquidPipeline) func aimingTintsSpritesWithoutBuildingOrUploadingAnAtlas() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let clock = WheelTestClock()
        let renderer = LayoutWheelLiquidPresenter(clock: clock)
        let content = LayoutWheelLiquidDefaults.content(configuration: .init(style: .grouped), currentMode: .manual)
        #expect(renderer.open(content, center: .init(x: 0, y: 0), state: .init(), inPanel: false))
        defer { renderer.close() }
        let builds = LayoutWheelLiquidAtlas.buildCount
        let uploads = LayoutWheelLiquidAtlas.uploadCount
        for sector in LayoutWheelSector.allCases {
            renderer.update(content, state: .init(selection: .init(ring: .outer, sector: sector)))
            for _ in 0..<16 { clock.frame(hz: 120) }
        }
        #expect(LayoutWheelLiquidAtlas.buildCount - builds == 0)
        #expect(LayoutWheelLiquidAtlas.uploadCount - uploads == 0)
    }

}
