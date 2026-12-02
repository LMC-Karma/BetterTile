import AppKit
import SwiftUI
import Testing
@testable import BetterTileApp

/// The sidebar's outline glyphs: drawn in the page colour, inside their 20 pt box, near its centre.
/// With `BT_TILE_DIR` set, each glyph is also written there as a PNG.
@MainActor @Suite(.appTestApplication, .serialized) struct SidebarGlyphTests {
    @Test(arguments: SettingsDestination.allCases)
    func glyphInkSitsInItsBoxInThePageColour(destination: SettingsDestination) throws {
        let directory = ProcessInfo.processInfo.environment["BT_TILE_DIR"]
        for dark in [false, true] {
            for scale in [1.0, 2.0] {
                let renderer = ImageRenderer(content: SidebarGlyph(destination: destination)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.displayScale, scale))
                renderer.scale = scale
                let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
                #expect(bitmap.pixelsWide == Int(SettingsMetrics.sidebarGlyph * scale))
                var xs: [Int] = [], ys: [Int] = []
                var strongest: NSColor?
                for y in 0 ..< bitmap.pixelsHigh {
                    for x in 0 ..< bitmap.pixelsWide {
                        let pixel = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                        guard pixel.alphaComponent > 0.25 else { continue }
                        xs.append(x); ys.append(y)
                        if pixel.alphaComponent > (strongest?.alphaComponent ?? 0) { strongest = pixel }
                    }
                }
                let minX = try #require(xs.min()), maxX = try #require(xs.max())
                let minY = try #require(ys.min()), maxY = try #require(ys.max())
                let dx = Double(minX + maxX + 1) / (2 * scale) - 10
                let dy = Double(minY + maxY + 1) / (2 * scale) - 10
                let label = "\(destination.rawValue) \(dark ? "dark" : "light") \(scale)x"
                print("GLYPH \(label) ink=\(Double(maxX - minX + 1) / scale)x\(Double(maxY - minY + 1) / scale) dx=\(dx) dy=\(dy)")
                // The ink stays at least 1 pt inside the box and within 1.5 pt of its centre.
                #expect(minX >= Int(scale) && maxX < bitmap.pixelsWide - Int(scale), "\(label)")
                #expect(minY >= Int(scale) && maxY < bitmap.pixelsHigh - Int(scale), "\(label)")
                #expect(abs(dx) <= 1.5 && abs(dy) <= 1.5, "\(label) dx \(dx) dy \(dy)")
                // The most opaque ink is the page colour, as the same renderer draws a swatch of it.
                let swatch = ImageRenderer(content: destination.tileColor.frame(width: 4, height: 4)
                    .environment(\.colorScheme, dark ? .dark : .light))
                let expected = NSBitmapImageRep(cgImage: try #require(swatch.cgImage))
                    .colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB)
                let ink = try #require(strongest), page = try #require(expected)
                for (actual, wanted) in [(ink.redComponent, page.redComponent), (ink.greenComponent, page.greenComponent),
                                         (ink.blueComponent, page.blueComponent)] {
                    #expect(abs(actual - wanted) < 0.06, "\(label) ink \(ink) page \(page)")
                }
                if let directory {
                    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                    try #require(bitmap.representation(using: .png, properties: [:])).write(to:
                        URL(fileURLWithPath: directory).appendingPathComponent("glyph-\(destination.rawValue)-\(dark ? "dark" : "light")-\(Int(scale))x.png"))
                }
            }
        }
    }
}
