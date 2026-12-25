import AppKit
import Foundation
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct WheelHighlightRenderingTests {
    typealias Liquid = LayoutWheelLiquidSettings

    @Test func everyBridgeIsExplicitAndNoneIsNotSystemAccent() {
        for opening in Liquid.Opening.allCases { #expect(LayoutWheelLiquidDefaults.opening(opening).rawValue == opening.rawValue) }
        for closing in Liquid.Closing.allCases { #expect(LayoutWheelLiquidDefaults.closing(closing).rawValue == closing.rawValue) }
        for arrangement in Liquid.Arrangement.allCases { #expect(LayoutWheelLiquidDefaults.arrangement(arrangement).rawValue == arrangement.rawValue) }
        for names in Liquid.Names.allCases { #expect(LayoutWheelLiquidDefaults.names(names).rawValue == names.rawValue) }
        for keep in Liquid.KeepOpen.allCases {
            var wheel = LayoutWheelConfiguration(); wheel.appearance.liquid.submenus.keepOpen = keep
            #expect(LayoutWheelLiquidDefaults.lockBeyondRim(configuration: wheel).rawValue == keep.rawValue)
        }
        for highlight in Liquid.HighlightColour.allCases {
            var wheel = LayoutWheelConfiguration(); wheel.appearance.liquid.look.highlightColour = highlight
            let renderer = LayoutWheelLiquidPresenter(clock: WheelTestClock())
            LayoutWheelLiquidDefaults.apply(to: renderer, configuration: wheel, appearance: .init())
            #expect(renderer.brightenHighlight == (highlight == .noHighlight))
            #expect(renderer.neutralUnderglow == (highlight == .smokeGrey))
            #expect((renderer.accent == nil) == (highlight == .systemAccent))
        }
    }

    /// The selected icon reads at 3:1 or more on the glass of its look, with every highlight.
    @Test(arguments: Liquid.HighlightColour.allCases, [false, true])
    func theSelectedIconReadsWithEveryHighlight(_ highlight: Liquid.HighlightColour, dark: Bool) {
        func luminance(_ colour: SIMD3<Float>) -> Float {
            let linear = [colour.x, colour.y, colour.z].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        // macOS offers these accent colours; the highlight can follow them.
        let system: [NSColor] = [.systemBlue, .systemPurple, .systemPink, .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemGray]
        for accent in LayoutWheelLiquidDefaults.accent(highlight).map({ [$0] }) ?? system {
            let style = LayoutWheelLiquidStyle.make(dark: dark, opaque: false, accent: accent,
                brightenHighlight: highlight == .noHighlight, neutralUnderglow: highlight == .smokeGrey)
            let pair = [luminance(style.iconAccent), luminance(.init(repeating: dark ? 0.03 : 0.97))].sorted()
            #expect((pair[1] + 0.05) / (pair[0] + 0.05) >= 3)
        }
        func icon(_ highlight: Liquid.HighlightColour) -> SIMD3<Float> {
            var wheel = LayoutWheelConfiguration()
            wheel.appearance.liquid.look.highlightColour = highlight
            return LayoutWheelLiquidDefaults.snapshotStyle(configuration: wheel, dark: dark).iconAccent
        }
        #expect(icon(.iceBlue) == .init(0.12, 0.52, 1), "Blue keeps its colour in both looks.")
        #expect(icon(.champagne) == (dark ? .init(0.93, 0.77, 0.53) : .zero))
        #expect(icon(.noHighlight) == .init(repeating: dark ? 1 : 0) && icon(.smokeGrey) == icon(.noHighlight))
    }

    /// Without its blur, sharp text from a white page would run through the clear Light wheel.
    @Test func theLightWheelKeepsItsBlurAtTheClearEnd() {
        guard LayoutWheelLiquidPresenter.prepare() else { return }
        let renderer = LayoutWheelLiquidPresenter(clock: WheelTestClock())
        defer { renderer.close() }
        var wheel = LayoutWheelConfiguration()
        wheel.appearance.liquid.appearance = .light
        LayoutWheelLiquidDefaults.apply(to: renderer, configuration: wheel, appearance: .init(strength: 0))
        renderer.opaque = false
        #expect(renderer.prepareToOpen(LayoutWheelLiquidDefaults.content(configuration: wheel)))
        let own = LayoutWheelLiquidStyle.blurOpacity(translucency: wheel.appearance.liquid.translucency.light)
        #expect(!renderer.blurIsHiddenForTesting)
        #expect(abs(Double(renderer.blurAlphaForTesting) - own) < 1e-6)
    }

    private func normalized(_ image: NSImage) throws -> NSBitmapImageRep {
        let result = NSImage(size: NSSize(width: 256, height: 256))
        result.lockFocus()
        image.draw(in: CGRect(x: 0, y: 0, width: 256, height: 256))
        result.unlockFocus()
        return try bitmap(result)
    }
    private func bitmap(_ image: NSImage) throws -> NSBitmapImageRep {
        NSBitmapImageRep(cgImage: try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
    }
    private func composite(_ image: NSImage, white: Double) throws -> NSBitmapImageRep {
        let source = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let context = try #require(CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: white, alpha: 1));context.fill(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        return NSBitmapImageRep(cgImage: try #require(context.makeImage()))
    }
    private func png(_ bitmap: NSBitmapImageRep) throws -> Data { try #require(bitmap.representation(using: .png, properties: [:])) }
    private func luminance(_ rgba: [Double]) -> Double {
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgba[0]) + 0.7152 * linear(rgba[1]) + 0.0722 * linear(rgba[2])
    }
    private func difference(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Double {
        // Compare actual encoded pixels, not labels outside the image or a cache key.
        precondition(lhs.pixelsWide == rhs.pixelsWide && lhs.pixelsHigh == rhs.pixelsHigh)
        var difference = 0.0, count = 0
        for x in stride(from: 0, to: lhs.pixelsWide, by: 4) { for y in stride(from: 0, to: lhs.pixelsHigh, by: 4) {
            let a = lhs.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!, b = rhs.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            difference += abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) + abs(a.alphaComponent - b.alphaComponent)
            count += 4
        } }
        return difference / Double(count)
    }
}
