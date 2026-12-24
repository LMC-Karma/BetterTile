import AppKit
import BetterTileCore
import CoreImage
import Testing
@testable import BetterTileMacOS

@Test(.macOSTestApplication, arguments: [false, true], [(false, false), (true, false), (false, true)])
@MainActor func lensFallbacksHideAllDecoration(glass: Bool, options: (Bool, Bool)) throws {
    _ = NSApplication.shared
    let panel = DividerHandlePanel(frame: CGRect(x: -10_000, y: -10_000, width: 30, height: 168),
                                   mode: .vertical(restingLength: 56, activeLength: 168), thickness: 10)
    defer { panel.close() }
    let view = try #require(panel.contentView as? DividerHandleView)
    let decoration = try #require(panel.decorationWindow.contentView as? DividerLensDecorationView)
    view.displayOptions = { options }
    view.overlayAppearance.useLiquidGlass = glass
    let lens = glass && !options.0 && !options.1
    for active in [false, true] {
        view.setActive(active, animated: false)
        view.layoutSubtreeIfNeeded()
        #expect(view.showsGlass == lens)
        #expect(view.showsFrost == (!glass && !options.0 && !options.1))
        #expect(view.showsSolid == (options.0 || options.1))
        #expect(decoration.showsContent == lens)
        #expect(view.knobRects.first?.width == (glass ? 14 : 10))
    }
}

@Test(.macOSTestApplication, .macOSUI) @MainActor func accessibilityChangesRefreshAVisibleLens() async throws {
    _ = NSApplication.shared
    let panel = DividerHandlePanel(frame: CGRect(x: -10_000, y: -10_000, width: 30, height: 168),
                                   mode: .vertical(restingLength: 56, activeLength: 168), thickness: 10)
    defer { panel.close() }
    let view = try #require(panel.contentView as? DividerHandleView)
    let decoration = try #require(panel.decorationWindow.contentView as? DividerLensDecorationView)
    var options = (false, false)
    view.displayOptions = { options }
    panel.orderFrontForTesting()
    for next in [(true, false), (false, true), (false, false)] {
        options = next
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                   object: nil)
        await Task.yield()
        #expect(view.showsGlass == (!next.0 && !next.1))
        #expect(view.showsSolid == (next.0 || next.1))
        #expect(decoration.showsContent == (!next.0 && !next.1))
    }
}

@Test(.macOSTestApplication, .macOSUI, arguments: [SplitAxis.vertical, .horizontal])
@MainActor func lensDecorationPanelFollowsItsHandleFrameAndVisibility(axis: SplitAxis) throws {
    _ = NSApplication.shared
    let mode: DividerHandleMode = axis == .vertical
        ? .vertical(restingLength: 56, activeLength: 168)
        : .horizontal(restingLength: 56, activeLength: 168)
    let frame = axis == .vertical ? CGRect(x: 100, y: 100, width: 30, height: 168)
        : CGRect(x: 100, y: 100, width: 168, height: 30)
    let panel = DividerHandlePanel(frame: frame, mode: mode, thickness: 10)
    defer { panel.close() }
    let decoration = panel.decorationWindow
    #expect(decoration.ignoresMouseEvents)
    #expect(!decoration.isOpaque)
    #expect(!decoration.hasShadow)
    #expect(decoration.level == .floating)
    #expect(panel.level == .floating)
    #expect(decoration.collectionBehavior == panel.collectionBehavior)
    #expect(decoration.parent === panel)
    #expect(panel.childWindows?.contains(decoration) == true)
    let dx = axis == .vertical ? 24.0 : 84.0
    let dy = axis == .vertical ? 84.0 : 24.0
    #expect(decoration.frame == frame.insetBy(dx: -dx, dy: -dy))
    let moved = frame.offsetBy(dx: 45, dy: -25)
    panel.setFrame(moved, display: true)
    #expect(decoration.frame == moved.insetBy(dx: -dx, dy: -dy))
    panel.orderFrontForTesting()
    #expect(panel.isVisible)
    #expect(decoration.isVisible)
    let ordered = try #require(NSWindow.windowNumbers(options: [])).map(\.intValue)
    let handleIndex = try #require(ordered.firstIndex(of: panel.windowNumber))
    let decorationIndex = try #require(ordered.firstIndex(of: decoration.windowNumber))
    #expect(handleIndex < decorationIndex)
    panel.orderOutForTesting()
    #expect(!panel.isVisible)
    #expect(!decoration.isVisible)
    panel.orderFrontForTesting()
    #expect(decoration.isVisible)
}

/// Captures only this test's own opaque window. The full row preserves track
/// reach and panel margins; the second row enlarges the real views for inspection.
@Test(.macOSTestApplication, .enabled(if: ProcessInfo.processInfo.environment["BETTERTILE_NATIVE_GLASS_PREVIEW_DIR"] != nil,
               "Requires an explicit native glass preview output directory."))
@MainActor func nativeDividerLensPreviews() async throws {
    _ = NSApplication.shared
    let directory = try #require(ProcessInfo.processInfo.environment["BETTERTILE_NATIVE_GLASS_PREVIEW_DIR"])
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let size = CGSize(width: 990, height: 810)
    let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: 60, y: 60), size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    panel.isOpaque = true
    defer { panel.close() }
    #expect(panel.backingScaleFactor == 2, "Inspect these previews on a Retina display.")
    for (name, appearanceName) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
        let dark = name == "dark"
        panel.appearance = NSAppearance(named: appearanceName)
        let root = NSView(frame: CGRect(origin: .zero, size: size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(white: dark ? 0.08 : 0.93, alpha: 1).cgColor
        panel.contentView = root
        let titles = ["Resting", "Dragging", "Dragging at limit", "Junction, dragging"]
        for (index, title) in titles.enumerated() {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.frame = CGRect(x: 150 + index * 210, y: 775, width: 205, height: 22)
            root.addSubview(label)
            let cell = DividerLensSceneView(frame: CGRect(x: 150 + index * 210, y: 455, width: 200, height: 300),
                                            dark: dark, junction: index == 3, active: index > 0)
            root.addSubview(cell)
            addNativeLens(to: cell, state: index, scale: 1)
            let zoom = DividerLensSceneView(frame: CGRect(x: 10 + index * 245, y: 0, width: 235, height: 420),
                                            dark: dark, junction: index == 3, active: index > 0, magnification: 3)
            root.addSubview(zoom)
            addNativeLens(to: zoom, state: index, scale: index == 0 ? 3 : (index == 3 ? 2 : 2.2))
        }
        for (text, frame) in [("Lens knob", CGRect(x: 12, y: 590, width: 130, height: 24)),
                              ("Close-up", CGRect(x: 12, y: 426, width: 300, height: 24))] {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.frame = frame
            root.addSubview(label)
        }
        root.layoutSubtreeIfNeeded()
        panel.orderFrontForTesting()
        try await Task.sleep(for: .milliseconds(300))
        let output = URL(fileURLWithPath: directory).appendingPathComponent("divider-lens-\(name)-2x.png")
        if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(panel.windowNumber), output.path]
        try capture.run()
        capture.waitUntilExit()
        #expect(capture.terminationStatus == 0)
        let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: output)))
        #expect(bitmap.pixelsWide == 1980)
        #expect(bitmap.pixelsHigh == 1620)
    }
}

@MainActor private func addNativeLens(to cell: NSView, state: Int, scale: CGFloat, thickness: Double = 10, strength: Double = 0.5) {
    let junction = state == 3
    let handleSize = junction ? CGSize(width: 86, height: 86) : CGSize(width: 30, height: 168)
    let mode: DividerHandleMode = junction
        ? .junction(center: CGPoint(x: 43, y: 43),
                    resting: [.left: 12, .right: 12, .up: 12, .down: 12],
                    active: [.left: 36, .right: 36, .up: 36, .down: 36])
        : .vertical(restingLength: 56, activeLength: 168)
    let wrapper = NSView(frame: cell.bounds)
    wrapper.setBoundsSize(CGSize(width: cell.bounds.width / scale, height: cell.bounds.height / scale))
    cell.addSubview(wrapper)
    let frame = CGRect(x: wrapper.bounds.midX - handleSize.width / 2,
                       y: wrapper.bounds.midY - handleSize.height / 2,
                       width: handleSize.width, height: handleSize.height)
    let preview = DividerLensPreviewView(frame: frame, mode: mode, thickness: thickness)
    wrapper.addSubview(preview)
    let handle = preview.handleView
    handle.displayOptions = { (false, false) }
    handle.overlayAppearance = OverlayAppearance(strength: strength)
    let verticalRoom = max(142, wrapper.bounds.height / 2 - 8 / scale)
    let horizontalRoom = max(92, wrapper.bounds.width / 2 - 8 / scale)
    handle.configure(mode: mode, thickness: thickness,
                     trackRoom: [.up: verticalRoom, .down: verticalRoom, .left: horizontalRoom, .right: horizontalRoom])
    handle.setActive(state > 0, animated: false)
    if state == 2 { handle.setLimit(DragLimit(width: true, blockedTowardPositive: true)) }
    preview.layoutSubtreeIfNeeded()
}

/// A deterministic backdrop with two columns, or four panes at a junction.
/// Every pixel belongs to this test; no desktop or other application is sampled.
@MainActor private final class DividerLensSceneView: NSView {
    let dark: Bool
    let junction: Bool
    let active: Bool
    let magnification: CGFloat

    init(frame: CGRect, dark: Bool, junction: Bool, active: Bool, magnification: CGFloat = 1) {
        self.dark = dark
        self.junction = junction
        self.active = active
        self.magnification = magnification
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let top = dark ? NSColor(red: 0.05, green: 0.08, blue: 0.16, alpha: 1)
            : NSColor(red: 0.75, green: 0.82, blue: 0.95, alpha: 1)
        let bottom = dark ? NSColor(red: 0.02, green: 0.03, blue: 0.06, alpha: 1)
            : NSColor(red: 0.88, green: 0.86, blue: 0.95, alpha: 1)
        NSGradient(starting: bottom, ending: top)?.draw(in: bounds, angle: 90)
        let gap = 10 * magnification
        let columns = [CGRect(x: 4, y: 4, width: bounds.midX - gap / 2 - 4, height: bounds.height - 8),
                       CGRect(x: bounds.midX + gap / 2, y: 4, width: bounds.midX - gap / 2 - 4, height: bounds.height - 8)]
        for (column, fullHeight) in columns.enumerated() {
            let panes = junction
                ? [CGRect(x: fullHeight.minX, y: 4, width: fullHeight.width, height: bounds.midY - gap / 2 - 4),
                   CGRect(x: fullHeight.minX, y: bounds.midY + gap / 2, width: fullHeight.width,
                          height: bounds.midY - gap / 2 - 4)] : [fullHeight]
            for pane in panes {
                let fill = column == 0 ? NSColor(white: dark ? 0.16 : 0.97, alpha: 1)
                    : NSColor(red: dark ? 0.18 : 0.95, green: dark ? 0.16 : 0.94, blue: dark ? 0.22 : 0.98, alpha: 1)
                fill.setFill()
                let shape = NSBezierPath(roundedRect: pane, xRadius: 12 * magnification, yRadius: 12 * magnification)
                shape.fill()
                if active {
                    NSColor.controlAccentColor.withAlphaComponent(0.78).setStroke()
                    shape.lineWidth = 2 * magnification
                    shape.stroke()
                }
                NSColor(white: dark ? 1 : 0, alpha: dark ? 0.12 : 0.10).setFill()
                for row in 0..<Int(max(0, (pane.height - 32 * magnification) / (22 * magnification))) {
                    let line = CGRect(x: pane.minX + 14 * magnification,
                                      y: pane.minY + 16 * magnification + CGFloat(row) * 22 * magnification,
                                      width: max(20, pane.width * (0.55 + 0.06 * CGFloat(row % 5)) - 14 * magnification),
                                      height: 8 * magnification)
                    NSBezierPath(roundedRect: line, xRadius: 4 * magnification, yRadius: 4 * magnification).fill()
                }
            }
        }
    }
}

@Test(.macOSTestApplication, arguments: ["CIGlassLozenge", "CIGaussianBlur", "all"])
@MainActor func missingLensFilterUsesFrostedHandle(missing: String) throws {
    let layers = DividerLensLayers { name in
        missing == "all" || name == missing ? nil : CIFilter(name: name)
    }
    let view = DividerHandleView(frame: CGRect(x: 0, y: 0, width: 30, height: 168),
                                 mode: .vertical(restingLength: 56, activeLength: 168),
                                 thickness: 10, lensLayers: layers)
    view.displayOptions = { (false, false) }
    #expect(!layers.isAvailable)
    for strength in [0.0, 1.0] {
        view.overlayAppearance.strength = strength
        for active in [false, true] {
            view.setActive(active, animated: false)
            #expect(view.showsFrost)
            #expect(!view.showsSolid && !view.showsGlass)
            #expect(layers.decorationLayer.isHidden)
            let knob = try #require(view.knobRects.first)
            #expect(knob.width == 14)
            #expect(knob.height == (active ? 166 : 54))
            #expect(view.hitTest(CGPoint(x: 15, y: 84)) === view)
        }
    }
}

