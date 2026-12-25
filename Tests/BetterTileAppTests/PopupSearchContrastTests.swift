import AppKit
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Capture the actual editable control while it remains in its production glass host.
/// Native glass optics require WindowServer; this checks the field's own pixels over
/// both extreme backdrops, without substituting an opaque offscreen glass fallback.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct PopupSearchContrastTests {

    /// The picker's pop-out search has no fill of its own on glass: the pill behind it is the
    /// surface, and only WindowServer can draw that. On glass this checks the ink at full strength
    /// over the pill's own tone. With a solid surface it checks the field over the opposite backdrop.
    @Test(arguments: [false, true], [false, true])
    func popOutSearchStaysReadable(dark: Bool, solid: Bool) async throws {
        let scene = try await GlassPopupScene.make(.panePicker, dark: dark, reduceTransparency: solid)
        defer { scene.close() }
        let host = try #require(panelViews(scene.root, DetachedSearchHost.self).first)
        let field = host.field, white = dark == solid
        host.focusSearch()
        try await panelReady(scene.root) { host.presentation.isOpen && field.currentEditor() != nil }
        let cell = try #require(field.cell as? ApplicationPickerSearchCell)
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(field.fillOpacity == (solid ? 1 : 0))
        func pixels() throws -> SearchFieldPixels {
            scene.root.layoutSubtreeIfNeeded()
            return try SearchFieldPixels(field, root: field, white: white)
        }
        editor.insertText("MMMMMMMM", replacementRange: NSRange(location: 0, length: 0))
        editor.setSelectedRange(NSRange(location: 8, length: 0))
        try await panelReady(scene.root) { field.stringValue == "MMMMMMMM" }
        let textRect = cell.searchTextRect(forBounds: field.bounds)
        let inkRect = NSRect(x: textRect.minX + 2, y: field.bounds.midY - 5, width: 50, height: 10)
        let typed = try pixels()
        let background = typed.pixel(NSPoint(x: textRect.maxX - 12, y: field.bounds.midY))
        #expect((SearchFieldPixels.luminance(background) < 0.2) == dark, "The surface follows the appearance: \(background)")
        let typedRatio = typed.peakContrast(in: inkRect, background: background)
        let clearRatio = typed.peakContrast(in: cell.cancelButtonRect(forBounds: field.bounds), background: background)
        editor.selectAll(nil)
        let selected = try pixels()
        let selectedRatio = selected.peakContrast(in: inkRect, background: selected.dominantColor(in: inkRect))
        editor.insertText("", replacementRange: editor.selectedRange())
        try await panelReady(scene.root) { field.stringValue.isEmpty }
        let empty = try pixels()
        let placeholderRatio = empty.peakContrast(in: inkRect, background: background)
        let magnifierRatio = empty.peakContrast(in: cell.searchButtonRect(forBounds: field.bounds), background: background)
        let ratios = "typed \(typedRatio), placeholder \(placeholderRatio), selected \(selectedRatio), clear \(clearRatio), magnifier \(magnifierRatio)"
        #expect(typedRatio >= 4.5 && placeholderRatio >= 4.5 && selectedRatio >= 4.5, "\(ratios)")
        #expect(clearRatio >= 3 && magnifierRatio >= 3 && typedRatio > placeholderRatio, "\(ratios)")
        print("POPUP_POPOUT_SEARCH dark=\(dark) solid=\(solid) \(ratios)")
    }

}

@MainActor private struct SearchFieldPixels {
    let context: CGContext
    let scale = 4.0
    let flipped: Bool
    let height: CGFloat

    init(_ field: NSSearchField, root: NSView, white: Bool) throws {
        flipped = field.isFlipped
        height = field.bounds.height
        context = try #require(CGContext(data: nil, width: Int(field.bounds.width * scale),
            height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor((white ? NSColor.white : NSColor.black).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        if root.isFlipped {
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
        }
        let rect = field.convert(field.bounds, to: root)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        context.clip(to: rect)
        let graphics = NSGraphicsContext(cgContext: context, flipped: root.isFlipped)
        field.effectiveAppearance.performAsCurrentDrawingAppearance {
            root.displayIgnoringOpacity(root.bounds, in: graphics)
        }
    }

    func pixel(_ point: NSPoint) -> [Double] {
        let x = min(context.width - 1, max(0, Int(point.x * scale)))
        let y = min(context.height - 1, max(0, Int((flipped ? point.y : height - point.y) * scale)))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let offset = y * context.bytesPerRow + x * 4
        return (0..<3).map { Double(bytes[offset + $0]) / 255 }
    }

    func peakContrast(in rect: NSRect, background: Self) -> Double {
        var ratio = 1.0
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let point = NSPoint(x: Double(x) / scale, y: Double(y) / scale)
                let ink = Self.luminance(pixel(point))
                let backdrop = Self.luminance(background.pixel(point))
                ratio = max(ratio, (max(ink, backdrop) + 0.05) / (min(ink, backdrop) + 0.05))
            }
        }
        return ratio
    }

    func peakContrast(in rect: NSRect, background: [Double]) -> Double {
        var ratio = 1.0
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                ratio = max(ratio, Self.contrast(pixel(NSPoint(x: Double(x) / scale, y: Double(y) / scale)), background))
            }
        }
        return ratio
    }

    func ink(in rect: NSRect, dark: Bool) -> [Double] {
        var result = pixel(rect.origin)
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let candidate = pixel(NSPoint(x: Double(x) / scale, y: Double(y) / scale))
                if dark ? Self.luminance(candidate) > Self.luminance(result) : Self.luminance(candidate) < Self.luminance(result) {
                    result = candidate
                }
            }
        }
        return result
    }

    func dominantColor(in rect: NSRect) -> [Double] {
        var histogram: [[UInt8]: Int] = [:]
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let rgb = pixel(NSPoint(x: Double(x) / scale, y: Double(y) / scale)).map { UInt8(($0 * 255).rounded()) }
                histogram[rgb, default: 0] += 1
            }
        }
        return histogram.max { $0.value < $1.value }!.key.map { Double($0) / 255 }
    }

    static func contrast(_ lhs: [Double], _ rhs: [Double]) -> Double {
        let a = luminance(lhs), b = luminance(rhs)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static func luminance(_ rgb: [Double]) -> Double {
        let c = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return c[0] * 0.2126 + c[1] * 0.7152 + c[2] * 0.0722
    }

    func write(to url: URL) throws {
        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}
