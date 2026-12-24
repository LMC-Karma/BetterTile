import AppKit
import Testing
@_spi(LiquidWheelPrototype) @testable import BetterTileCore
@_spi(LiquidWheelPrototype) @testable import BetterTileMacOS

@Suite(.macOSTestApplication)
@MainActor struct LayoutWheelLiquidImageCacheTests {
    @Test func leastRecentlyUsedImagesAreEvictedAndOversizeImagesAreNotStored() throws {
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                             bytesPerRow: 32, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let cost = image.bytesPerRow * image.height
        var cache = LayoutWheelLiquidImageCache(limit: 2 * cost)
        cache["a"] = image; cache["b"] = image
        let touched = cache["a"]
        #expect(touched === image)
        cache["c"] = image
        let evicted = cache["b"]
        #expect(evicted == nil && cache.count == 2 && cache.bytes == 2 * cost)
        cache["a"] = image
        #expect(cache.count == 2 && cache.bytes == 2 * cost)
        cache["a"] = nil
        #expect(cache.count == 1 && cache.bytes == cost)
        var tooSmall = LayoutWheelLiquidImageCache(limit: cost - 1)
        tooSmall["large"] = image
        #expect(tooSmall.count == 0 && tooSmall.bytes == 0)
        var smallImages = LayoutWheelLiquidImageCache(limit: 1_048_576)
        for index in 0..<1_000 { smallImages[String(index)] = image }
        #expect(smallImages.count == smallImages.maximumCount)
    }

    @Test func aReusedRendererUpdatesItsIconAndAppearance() throws {
        var images = LayoutWheelLiquidImages()
        let left = images.icon(.init(command: .windowAction(.leftHalf)), symbol: 18, color: .white,
                               dark: true, scale: 2)
        let right = images.icon(.init(command: .windowAction(.rightHalf)), symbol: 18, color: .black,
                                dark: false, scale: 2)
        let first = try #require(left)
        let second = try #require(right)
        #expect(first.dataProvider?.data != second.dataProvider?.data)
        let sameInk = images.icon(.init(command: .windowAction(.rightHalf)), symbol: 18, color: .white,
                                  dark: true, scale: 2)
        #expect(first.dataProvider?.data != sameInk?.dataProvider?.data)
        let cached = images.icon(.init(command: .windowAction(.leftHalf)), symbol: 18, color: .white,
                                 dark: true, scale: 2)
        #expect(cached === first)
    }

    @Test func finishingPreparationReleasesTheRendererAndKeepsTheBitmap() throws {
        var images = LayoutWheelLiquidImages()
        let image = images.icon(.init(command: .windowAction(.leftHalf)), symbol: 18, color: .white,
                                dark: true, scale: 2)
        let bitmap = try #require(image)
        weak var renderer: AnyObject?
        renderer = images.rendererForTesting
        #expect(renderer != nil)
        images.finishIconRendering()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(renderer == nil)
        let cached = images.icon(.init(command: .windowAction(.leftHalf)), symbol: 18, color: .white,
                                 dark: true, scale: 2)
        #expect(cached === bitmap)
        #expect(images.rendererForTesting == nil)
    }

}
