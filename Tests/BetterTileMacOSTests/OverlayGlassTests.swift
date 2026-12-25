import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileMacOS

/// The stored strength at each quarter of the Glass transparency slider, from clear to solid. The second is the default.
let glassLevels = [1.0, 0.75, 0.5, 0.25, 0].map { transparency in
    var appearance = OverlayAppearance()
    appearance.transparency = transparency
    return appearance.strength
}

/// CIE lightness (0...100) of an sRGB gray.
private func lightness(_ gray: Double) -> Double {
    let linear = gray <= 0.04045 ? gray / 12.92 : pow((gray + 0.055) / 1.055, 2.4)
    return linear > 0.008856 ? 116 * cbrt(linear) - 16 : 903.3 * linear
}

/// The slider moves every surface by a visible step, in one direction, over its full travel. The model
/// puts the shade over the mid gray that the system's glass shows; live captures give the real colors.
@Test(arguments: GlassShade.allCases, [false, true])
func glassTransparencyVisiblyChangesEveryShade(shade: GlassShade, dark: Bool) {
    let color = dark ? 0.095 : 1.0
    let levels = glassLevels.map { level in
        let opacity = shade.opacity(.init(strength: level), dark: dark)
        return lightness(color * opacity + 0.5 * (1 - opacity))
    }
    for (clear, solid) in zip(levels, levels.dropFirst()) {
        #expect(dark ? clear - solid > 3 : solid - clear > 3, "\(shade), dark \(dark): \(levels)")
    }
    #expect(shade.opacity(.init(strength: .nan), dark: dark) == shade.opacity(.init(), dark: dark))
}

/// Opt in to WindowServer captures of this test's own opaque synthetic window.
/// Off-screen bitmap caching cannot verify the native glass compositor.
@Test(.macOSTestApplication, .enabled(if: ProcessInfo.processInfo.environment["BETTERTILE_NATIVE_GLASS_PREVIEW_DIR"] != nil,
               "Requires an explicit native glass preview output directory."))
@MainActor func nativeGlassCompositorPreviews() async throws {
    _ = NSApplication.shared
    let directory = try #require(ProcessInfo.processInfo.environment["BETTERTILE_NATIVE_GLASS_PREVIEW_DIR"])
    let panel = NSPanel(contentRect: NSRect(x: 80, y: 100, width: 960, height: 620),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    panel.isOpaque = true
    defer { panel.close() }
    for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        for strength in [0.0, 1.0] {
            let appearance = OverlayAppearance(strength: strength)
            panel.appearance = NSAppearance(named: appearanceName)
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 620))
            root.wantsLayer = true
            let backdrop = CAGradientLayer()
            backdrop.frame = root.bounds
            backdrop.colors = [NSColor.systemBlue.cgColor, NSColor.systemPurple.cgColor, NSColor.systemOrange.cgColor]
            backdrop.startPoint = .zero
            backdrop.endPoint = CGPoint(x: 1, y: 1)
            root.layer?.addSublayer(backdrop)
            panel.contentView = root
            for y in stride(from: 30, to: 580, by: 50) {
                let label = NSTextField(labelWithString: "SYNTHETIC WINDOW CONTENT     0123456789     SYNTHETIC WINDOW CONTENT")
                label.font = .monospacedSystemFont(ofSize: 20, weight: .bold)
                label.textColor = .white
                label.frame = NSRect(x: 24, y: y, width: 900, height: 30)
                root.addSubview(label)
            }
            let curtain = TabbedCurtainView(frame: NSRect(x: 20, y: 40, width: 920, height: 360))
            curtain.overlayAppearance = appearance
            curtain.excludedStrips = [NSRect(x: 0, y: 0, width: 920, height: 34)]
            root.addSubview(curtain)
            let strip = TabbedPaneView(frame: NSRect(x: 20, y: 366, width: 920, height: 34))
            var pane = TabbedPane()
            pane.tabs = (0..<3).map { WindowID(rawValue: "preview-\($0)") }
            pane.selected = pane.tabs[0]
            strip.pane = pane
            strip.titles = ["Notes", "Browser", "Editor"]
            strip.icons = ["note.text", "globe", "chevron.left.forwardslash.chevron.right"].map { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            strip.active = true
            strip.overlayAppearance = appearance
            root.addSubview(strip)
            let grip = DividerHandleView(frame: NSRect(x: 35, y: 430, width: 160, height: 150),
                                         mode: .junction(center: CGPoint(x: 80, y: 75),
                                                         resting: [.left: 36, .right: 36, .up: 36, .down: 36],
                                                         active: [.left: 55, .right: 55, .up: 55, .down: 55]), thickness: 10)
            grip.overlayAppearance = appearance
            root.addSubview(grip)
            let wheel = NSHostingView(rootView: LayoutWheelView(configuration: .init(), overlayAppearance: appearance))
            wheel.frame = NSRect(x: 630, y: 400, width: 260, height: 210)
            root.addSubview(wheel)
            root.layoutSubtreeIfNeeded()
            panel.orderFrontForTesting()
            try await Task.sleep(for: .milliseconds(250))
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(panel.windowNumber),
                                 "\(directory)/native-\(name)-\(Int(strength)).png"]
            try capture.run()
            capture.waitUntilExit()
            #expect(capture.terminationStatus == 0)
        }
    }
}

@Test(.macOSTestApplication, arguments: [false, true], [(false, false), (true, false), (false, true)]) @MainActor
func sharedGlassHonorsToggleAndAccessibility(enabled: Bool, options: (Bool, Bool)) {
    let view = OverlayGlassView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
    view.displayOptions = { options }
    view.overlayAppearance = .init(useLiquidGlass: enabled)
    #expect(view.showsGlass == (enabled && !options.0 && !options.1))
    if !view.showsGlass { #expect(view.plateOpacity == 1) }
    #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func curtainGlassKeepsAShadeAtTheClearEndAndNoWorkAreaOutline(light: Bool) throws {
    let curtain = OverlayGlassView()
    curtain.isCurtain = true
    curtain.coversPane = light
    curtain.displayOptions = { (false, false) }
    for strength in glassLevels {
        curtain.overlayAppearance.strength = strength
        #expect(curtain.plateOpacity >= 0.14) // The clear end still conceals inactive tabs.
        #expect(curtain.glass.style == .regular)
        let plate = try #require(curtain.subviews.last)
        #expect(plate.layer?.borderWidth == 0)
    }
}

@Test(.macOSTestApplication) @MainActor func glassDividerKeepsHitOwnershipAndAddsFourPoints() throws {
    let view = DividerHandleView(frame: NSRect(x: 0, y: 0, width: 40, height: 100),
                                 mode: .vertical(restingLength: 50, activeLength: 80), thickness: 2)
    view.displayOptions = { (false, false) }
    #expect(view.renderedThickness == 6)
    #expect(view.hitTest(NSPoint(x: 20, y: 50)) === view)
    view.overlayAppearance.useLiquidGlass = false
    #expect(!view.showsGlass)
    #expect(view.renderedThickness == 2)
    view.setLimit(DragLimit(width: true, height: false, blockedTowardPositive: true))
    #expect(view.limit.width)
}

