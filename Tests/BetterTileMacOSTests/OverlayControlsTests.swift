import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileMacOS

// MARK: Helpers

private func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

private func luminance(_ color: NSColor) -> Double {
    let c = color.usingColorSpace(.sRGB)!
    return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
}

private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
    let x = luminance(a), y = luminance(b)
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

@MainActor private func resolved(_ color: NSColor, dark: Bool) -> NSColor {
    var result = color
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        result = NSColor(cgColor: color.cgColor) ?? color
    }
    return result
}

/// An offscreen panel that can be key. Real windows are used so key state is real.
@MainActor private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private func offscreenPanel(content: NSView, key: Bool, dark: Bool, ordered: Bool = true) throws -> KeyablePanel {
    _ = NSApplication.shared
    let panel = KeyablePanel(contentRect: NSRect(x: 12000, y: 0, width: content.frame.width, height: content.frame.height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    panel.contentView = content
    panel.setFrameOrigin(NSPoint(x: 12000, y: 0))
    try #require(!NSScreen.screens.contains { $0.frame.intersects(panel.frame) })
    if ordered {
        if key { panel.makeKeyAndOrderFrontForTesting() }
        else { panel.orderFrontForTesting() }
    }
    return panel
}

@MainActor private func bitmap(of view: NSView) throws -> Data {
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    return try #require(rep.representation(using: .tiff, properties: [:]))
}

@MainActor private func pixels(of view: NSView) throws -> NSBitmapImageRep {
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
}

private let accents: [NSColor] = [.systemBlue, .systemPurple, .systemPink, .systemRed, .systemOrange,
                                  .systemYellow, .systemGreen, .systemGray, .systemTeal, .systemIndigo, .systemBrown]

// MARK: Primary fill contrast

/// The fill with an overlay composited over it, as drawn.
private func composite(_ fill: NSColor, _ overlay: NSColor?) -> NSColor {
    let f = fill.usingColorSpace(.sRGB)!
    guard let o = overlay?.usingColorSpace(.sRGB) else { return f }
    let a = o.alphaComponent
    return NSColor(srgbRed: o.redComponent * a + f.redComponent * (1 - a), green: o.greenComponent * a + f.greenComponent * (1 - a),
                   blue: o.blueComponent * a + f.blueComponent * (1 - a), alpha: 1)
}

@Test(.macOSTestApplication, .macOSUI, arguments: [false, true]) @MainActor
func primaryOverlayButtonWhiteTitleStaysAtFourPointFiveAtRestHoverAndPressed(dark: Bool) {
    let button = OverlayButton(title: "Open App", kind: .primary)
    button.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let states: [(String, Bool, Bool)] = [("rest", false, false), ("hover", true, false), ("pressed", true, true)]
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    appearance.performAsCurrentDrawingAppearance {
        #expect(NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == appearance.name)
        for accent in accents {
            let base = PopupGlass.accentShade(for: accent)
            for (name, hovered, pressed) in states {
                let overlay = button.palette(pressed: pressed, hovered: hovered).overlay
                #expect(name == "rest" ? overlay == nil : overlay != nil)
                let drawn = composite(base, overlay)
                #expect(contrast(.white, drawn) >= 4.5, "\(name) white on \(accent) is \(contrast(.white, drawn))")
            }
        }
    }
    // The overlay is black, so every state is at least as dark as the resting fill.
    let base = PopupGlass.accentShade(for: .systemBlue)
    #expect(luminance(composite(base, button.palette(hovered: true).overlay)) <= luminance(base))
}

// MARK: States

// MARK: Key independence

// MARK: No truncation

@Test(.macOSTestApplication, .macOSUI, arguments: [140.0, 200.0, 230.0, 366.0, 726.0]) @MainActor
func emptyPaneButtonsKeepTheirNaturalWidthAndStackWhenTooNarrow(width: Double) throws {
    let content = TabbedPaneContentView(frame: NSRect(x: 0, y: 0, width: width, height: 260))
    content.layoutSubtreeIfNeeded()
    let open = content.emptyAddButton, layout = content.galleryButton
    try #require(!open.isHidden && !layout.isHidden)
    #expect(open.frame.width == open.intrinsicContentSize.width)
    #expect(layout.frame.width == layout.intrinsicContentSize.width)
    #expect(open.frame.height == 24 && layout.frame.height == 24)
    let needed = open.frame.width + 8 + layout.frame.width
    if needed <= width - 24 {
        #expect(open.frame.minY == layout.frame.minY, "buttons fit, so they share a row")
        #expect(open.frame.maxX + 8 == layout.frame.minX)
    } else {
        #expect(layout.frame.minY >= open.frame.maxY, "too narrow: stacked, with no overlap")
        #expect(open.frame.minX >= 0 || width < open.frame.width)
    }
    #expect(layout.frame.maxY <= 260)
}

// MARK: Links

private struct Ink {
    var rows: [Int] = []
    var longestRun: [Int: Int] = [:]
    var saturated = 0
}

@MainActor private func ink(_ rep: NSBitmapImageRep, dark: Bool) -> Ink {
    var result = Ink()
    let background: Double = dark ? 0 : 1
    for y in 0..<rep.pixelsHigh {
        var run = 0, best = 0
        for x in 0..<rep.pixelsWide {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { run = 0; continue }
            let differs = abs(Double(c.redComponent) - background) > 0.35 || abs(Double(c.greenComponent) - background) > 0.35
            if differs {
                run += 1; best = max(best, run)
                if max(c.redComponent, c.greenComponent, c.blueComponent) - min(c.redComponent, c.greenComponent, c.blueComponent) > 0.25 {
                    result.saturated += 1
                }
            } else { run = 0 }
        }
        if best > 0 { result.rows.append(y); result.longestRun[y] = best }
    }
    return result
}

// MARK: Layout Gallery buttons

@MainActor private func galleryView(current: TabbedPreset = .columns) -> TabbedLayoutGalleryView {
    let gallery = TabbedLayoutGalleryView(current: current)
    gallery.select(current == .columns ? .grid : .columns) // Enables Apply.
    return gallery
}

@Test(.macOSTestApplication, .macOSUI) @MainActor func galleryApplyAndCancelAreOverlayButtonsWithTheRightKinds() throws {
    let gallery = galleryView()
    let apply = try #require(gallery.applyButton as? OverlayButton)
    let cancel = try #require(gallery.cancelButton as? OverlayButton)
    #expect(apply.kind == .primary && cancel.kind == .secondary)
    #expect(apply.frame.height == 24 && cancel.frame.height == 24)
    #expect(apply.frame.width == apply.intrinsicContentSize.width && cancel.frame.width == cancel.intrinsicContentSize.width)
    #expect(cancel.frame.maxX < apply.frame.minX && apply.frame.maxX <= gallery.bounds.width)
    #expect(apply.keyEquivalent == "\r" && cancel.keyEquivalent == "\u{1b}")
    // White title on the shaded accent, at rest.
    #expect(contrast(.white, composite(PopupGlass.accentShade(for: .controlAccentColor), apply.palette().overlay)) >= 4.5)
    // Tab order is unchanged: choices, grouping, Cancel, Apply, then around.
    var chain: [NSView] = [gallery.choices[0]]
    while let next = chain.last?.nextKeyView, next !== chain[0], chain.count < 20 { chain.append(next) }
    #expect(Array(chain.suffix(2)) == [cancel, apply])
    #expect(chain.count == gallery.choices.count + 3)
}

// MARK: Keyboard access

@MainActor private final class PressCounter: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func press() { handler() }
}

// MARK: Pane-number badge

// These tests inspect key state or share a real-key fixture; run only while the Mac is unattended.
// Add only reviewed real-key or activation cases; keep all other tests in default suites and update NativeLaneMembership.
@Suite(.enabled(if: NativeFocusTestLane.isEnabled, "Requires an unattended Mac; set BETTERTILE_NATIVE_FOCUS_TESTS=1"), .nativeFocus)
@MainActor struct NativeFocusOverlayControlsTests {

    @Test(.macOSTestApplication, .macOSUI) @MainActor func galleryKeyEquivalentsAndDisabledStateStillWork() throws {
        let gallery = galleryView()
        var applied: [TabbedPreset] = [], cancels = 0
        gallery.onApply = { preset, _ in applied.append(preset) }
        gallery.onCancel = { cancels += 1 }
        let panel = try offscreenPanel(content: gallery, key: true, dark: true)
        defer { panel.orderOutForTesting() }
        func key(_ text: String, _ code: UInt16) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
        }
        #expect(try withNativeEventLoop { panel.performKeyEquivalent(with: try key("\r", 36)) })
        #expect(applied == [.grid])
        #expect(try withNativeEventLoop { panel.performKeyEquivalent(with: try key("\u{1b}", 53)) })
        #expect(cancels == 1)
        // Disabled Apply draws at 40 % and ignores Return.
        gallery.select(.columns)
        #expect(!gallery.applyButton.isEnabled)
        _ = try withNativeEventLoop { panel.performKeyEquivalent(with: try key("\r", 36)) }
        #expect(applied == [.grid])
        // Mouse activation reaches the same actions.
        gallery.select(.grid)
        try performNativeClick(gallery.cancelButton)
        try performNativeClick(gallery.applyButton)
        panel.orderOutForTesting()
        #expect(cancels == 2 && applied == [.grid, .grid])
    }

    @Test(.macOSTestApplication, .macOSUI) @MainActor func overlayButtonTakesKeyboardFocusOnlyWithFullKeyboardAccess() throws {
        let button = OverlayButton(title: "Open App", kind: .primary)
        // Set before the window exists: with the real setting on, AppKit may focus the button itself.
        button.fullKeyboardAccess = { false }
        button.frame = NSRect(origin: .zero, size: button.intrinsicContentSize)
        let host = NSView(frame: button.frame)
        host.addSubview(button)
        let panel = try offscreenPanel(content: host, key: true, dark: true)
        defer { panel.orderOutForTesting() }
        panel.makeFirstResponder(nil)
        #expect(!button.acceptsFirstResponder)
        button.fullKeyboardAccess = { true }
        #expect(button.acceptsFirstResponder)
        #expect(panel.makeFirstResponder(button))
        #expect(panel.firstResponder === button)
        panel.orderOutForTesting()
        // A standard focus ring follows the button's rounded shape.
        #expect(button.focusRingType == .exterior)
        #expect(button.focusRingMaskBounds == button.bounds)
        // A disabled button is never focusable.
        button.isEnabled = false
        #expect(!button.acceptsFirstResponder)
    }

    @Test(.macOSTestApplication, .macOSUI) @MainActor func spacePressesAFocusedOverlayButton() throws {
        var presses = 0
        let target = PressCounter { presses += 1 }
        let button = OverlayButton(title: "Open App", kind: .primary, target: target, action: #selector(PressCounter.press))
        button.fullKeyboardAccess = { true }
        button.frame = NSRect(origin: .zero, size: button.intrinsicContentSize)
        let host = NSView(frame: button.frame)
        host.addSubview(button)
        let panel = try offscreenPanel(content: host, key: true, dark: true, ordered: false)
        defer { panel.orderOutForTesting() }
        #expect(!panel.isVisible)
        let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        try withNativeEventLoop {
            // Keep the key window unordered while admitting the pump operation.
            panel.makeKeyAndOrderFrontForTesting()
            defer { panel.orderOutForTesting() }
            #expect(!NSScreen.screens.contains { $0.frame.intersects(panel.frame) })
            #expect(panel.makeFirstResponder(button))
            try #require(panel.isKeyWindow, "Space needs a real key window; \(keyWindowDiagnostics(panel))")
            button.keyDown(with: space)
        }
        #expect(!panel.isVisible)
        #expect(presses == 1)
    }
}
