import AppKit
import SwiftUI
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor
@Suite(.macOSTestApplication)
struct LayoutGlyphViewTests {

    @Test func modePickerShowsAnImageAndATitleInEverySegment() {
        var selected = LayoutMode.bento
        let binding = Binding(get: { selected }, set: { selected = $0 })
        let picker = LayoutModePicker("Window mode", selection: binding, width: .fillAvailable)
        let hosting = NSHostingView(rootView: picker.frame(width: 284))
        hosting.frame = NSRect(x: 0, y: 0, width: 284, height: 40)
        hosting.layoutSubtreeIfNeeded()
        let control = hosting.firstDescendant(of: NSSegmentedControl.self)
        #expect(control != nil)
        guard let control else { return }
        #expect(control.segmentCount == LayoutMode.availableModes.count)
        for (index, mode) in LayoutMode.availableModes.enumerated() {
            #expect(control.label(forSegment: index) == mode.title)
            let image = control.image(forSegment: index)
            #expect(image?.isTemplate == true)
            #expect(image?.size == NSSize(width: LayoutModePicker.glyphSize + LayoutModePicker.imageTrailingPadding, height: LayoutModePicker.glyphSize))
            #expect(control.imageScaling(forSegment: index) == .scaleNone)
        }
        #expect(control.selectedSegment == LayoutMode.availableModes.firstIndex(of: .bento))
        #expect(abs(control.frame.width - 284) < 1)
        control.selectedSegment = 2
        _ = control.sendAction(control.action, to: control.target)
        #expect(selected == .tabbed)
    }

    /// A control's ink, rendered at `scale` pixels per point: pixels that differ from the tray.
    private struct Ink {
        let bitmap: NSBitmapImageRep
        let scale: Int
        let reference: NSColor

        func isInk(x: Int, y: Int) -> Bool {
            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return abs(c.redComponent - reference.redComponent) > 0.25
        }

        /// Runs of ink columns between `from` and `to`, as x positions in points.
        func runs(from: Double, to: Double) -> [(Double, Double)] {
            var runs: [(Double, Double)] = []
            var start: Int?
            let first = Int(from * Double(scale)), last = Int(to * Double(scale))
            for x in first ... last {
                let ink = ((bitmap.pixelsHigh / 4) ..< (bitmap.pixelsHigh * 3 / 4)).contains { isInk(x: x, y: $0) }
                if ink, start == nil { start = x }
                if !ink || x == last, let begin = start {
                    runs.append((Double(begin) / Double(scale), Double(x) / Double(scale)))
                    start = nil
                }
            }
            return runs
        }

        /// The top and bottom of the ink in a run of columns, in points from the top.
        func rows(of run: (Double, Double)) -> (top: Double, bottom: Double)? {
            let columns = Int(run.0 * Double(scale)) ... Int(run.1 * Double(scale))
            let inked = (0 ..< bitmap.pixelsHigh).filter { y in columns.contains { isInk(x: $0, y: y) } }
            guard let top = inked.min(), let bottom = inked.max() else { return nil }
            return (Double(top) / Double(scale), Double(bottom + 1) / Double(scale))
        }
    }

    /// Renders `view` and takes the tray colour as the most common colour of its middle row between
    /// `from` and `to`. Segment separators, the selected segment and text are all less common than the tray.
    private func ink(of view: NSView, scale: Int, from: Double, to: Double) throws -> Ink {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale, pixelsHigh: Int(view.bounds.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = view.bounds.size
        view.appearance?.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        let midY = bitmap.pixelsHigh / 2
        var counts: [Int: (count: Int, color: NSColor)] = [:]
        for x in Int(from * Double(scale)) ... Int(to * Double(scale)) {
            guard let c = bitmap.colorAt(x: x, y: midY)?.usingColorSpace(.sRGB) else { continue }
            let key = Int(c.redComponent * 255) << 16 | Int(c.greenComponent * 255) << 8 | Int(c.blueComponent * 255)
            counts[key] = ((counts[key]?.count ?? 0) + 1, c)
        }
        let reference = try #require(counts.values.max { $0.count < $1.count }?.color)
        return Ink(bitmap: bitmap, scale: scale, reference: reference)
    }

    private final class Backing: NSView {
        override func draw(_ dirtyRect: NSRect) { NSColor.windowBackgroundColor.setFill(); bounds.fill() }
    }

    /// The left side bearing of a title's first letter at the control font: where its ink starts when
    /// the text is drawn at x = 0, found by drawing it at 8x.
    private func bearing(of title: String) throws -> Double {
        let scale = 8
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40 * scale, pixelsHigh: 24 * scale, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = NSSize(width: 40, height: 24)
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 40, height: 24).fill()
        (String(title.prefix(1)) as NSString).draw(at: NSPoint(x: 10, y: 4), withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        for x in 0 ..< bitmap.pixelsWide {
            for y in 0 ..< bitmap.pixelsHigh where (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.5 {
                return Double(x) / Double(scale) - 10
            }
        }
        return 0
    }

    /// Where a segment's title sits relative to its icon: the gap from the icon to the title's text origin
    /// (ink gap less the first letter's side bearing), and the title's ink rows and the icon's rows.
    private struct TitlePlacement {
        var gap: Double
        var title: (top: Double, bottom: Double)
        var icon: (top: Double, bottom: Double)
    }

    /// A solid probe the size of a segment image, with the icon's canvas filled at its leading edge.
    private func probe(size: NSSize) -> NSImage {
        let canvas = LayoutModePicker.glyphSize
        let probe = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            NSRect(x: 0, y: (size.height - canvas) / 2, width: canvas, height: canvas).fill()
            return true
        }
        probe.isTemplate = true
        return probe
    }

    /// Hosts `content` in a 304 x 44 window and returns the segmented control it shows.
    private func host(_ content: NSView, dark: Bool) -> (container: NSView, window: NSWindow) {
        let container = Backing(frame: NSRect(x: 0, y: 0, width: 304, height: 44))
        container.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        container.addSubview(content)
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = container.appearance
        window.contentView = container
        return (container, window)
    }

    /// Finds each unselected segment's probe across the whole control and measures its title. No segment
    /// geometry is assumed: segment widths, separators and the selected segment differ between macOS releases.
    private func placements(in control: NSSegmentedControl, container: NSView,
                            selected: LayoutMode) throws -> [String: TitlePlacement] {
        container.layoutSubtreeIfNeeded()
        let frame = control.convert(control.bounds, to: container)
        let ink = try ink(of: container, scale: 4, from: frame.minX + 1, to: frame.maxX - 1)
        let runs = ink.runs(from: frame.minX + 1, to: frame.maxX - 1)
        let size = LayoutModePicker.glyphSize
        let probes = runs.indices.filter { index in
            guard abs((runs[index].1 - runs[index].0) - size) <= 1.2, let rows = ink.rows(of: runs[index]) else { return false }
            return abs((rows.bottom - rows.top) - size) <= 1.2
        }
        // A selected segment far from the tray colour is one run, so its probe may not be found.
        let modes = LayoutMode.availableModes
        let shown = probes.count == modes.count ? modes : modes.filter { $0 != selected }
        try #require(probes.count == shown.count, "The icon is found in every segment: \(probes.count) probes in \(runs)")
        var placements: [String: TitlePlacement] = [:]
        for (mode, index) in zip(shown, probes) where mode != selected {
            guard runs.indices.contains(index + 1), let icon = ink.rows(of: runs[index]),
                  let title = ink.rows(of: runs[index + 1]) else {
                Issue.record("\(mode.title): no title after the icon")
                continue
            }
            placements[mode.title] = TitlePlacement(
                gap: runs[index + 1].0 - runs[index].1 - (try bearing(of: mode.title)), title: title, icon: icon)
        }
        return placements
    }

}

private extension NSView {
    func firstDescendant<T: NSView>(of type: T.Type) -> T? {
        if let match = self as? T { return match }
        for subview in subviews { if let match = subview.firstDescendant(of: type) { return match } }
        return nil
    }
}

@MainActor
@Suite(.macOSTestApplication)
struct LayoutGlyphNumberFitTests {
}

/// Settings draws the icons in `.secondary`, which is partly transparent. Where two parts of an icon
/// meet, such as Tabbed's tab lines and its window outline, a part stroked on its own darkens the join.
@MainActor
@Suite(.macOSTestApplication)
struct LayoutGlyphTranslucentJoinTests {
    private static let alpha = 0.5
    private static let pixels = 104

}
