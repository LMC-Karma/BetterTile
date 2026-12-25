import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@MainActor private func popupGlass(dark: Bool, options: (Bool, Bool) = (false, false),
                                   appearance: OverlayAppearance = OverlayAppearance()) -> OverlayGlassView {
    let view = OverlayGlassView(frame: NSRect(x: 0, y: 0, width: 320, height: 420))
    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.displayOptions = { options }
    view.overlayAppearance = appearance
    view.isPopup = true
    return view
}

/// Popups and the menu bar panel share one shade. No floor hides part of the slider's travel.
@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func popupGlassUsesTheSharedShadeAtEveryLevel(dark: Bool) throws {
    for strength in glassLevels {
        let appearance = OverlayAppearance(strength: strength)
        let view = popupGlass(dark: dark, appearance: appearance)
        #expect(view.showsGlass)
        #expect(view.glass.style == .regular)
        // The drawn plate, not only the stored value.
        let drawn = try #require(view.subviews.first { $0 !== view.glass }?.layer?.backgroundColor?.alpha)
        #expect(abs(Double(drawn) - view.plateOpacity) < 0.001)
        #expect(view.plateOpacity == GlassShade.popup.opacity(appearance, dark: dark))
    }
}

enum PopupTextRole: String, CaseIterable, CustomTestStringConvertible {
    case primary, secondary, placeholder
    var testDescription: String { rawValue }
    var color: NSColor {
        switch self {
        case .primary: PopupGlass.labelColor(onGlass: true)
        case .secondary: PopupGlass.labelColor(onGlass: true)
        case .placeholder: PopupGlass.placeholderTextColor
        }
    }
}

/// A window or wallpaper behind the popup, as the glass would blur it to a flat colour.
struct PopupBackdrop: CustomTestStringConvertible, Sendable {
    let name: String, red: Double, green: Double, blue: Double
    var testDescription: String { name }
    static let white = Self(name: "white window", red: 1, green: 1, blue: 1)
    static let lightGrey = Self(name: "light grey window", red: 0.9, green: 0.9, blue: 0.9)
    static let yellow = Self(name: "bright yellow window", red: 1, green: 0.8, blue: 0)
    static let darkWallpaper = Self(name: "dark wallpaper", red: 0.16, green: 0.14, blue: 0.24)
    static let darkWindow = Self(name: "dark window", red: 0.12, green: 0.12, blue: 0.12)
    static let black = Self(name: "black terminal", red: 0, green: 0, blue: 0)
}

/// WCAG contrast of `role` text over the plate at `plate` opacity on `backdrop`, in sRGB. The model leaves
/// out the native glass's own frost and tint, which AppKit cannot draw offscreen.
@MainActor func popupContrast(_ role: PopupTextRole, dark: Bool, plate: Double, backdrop: PopupBackdrop) throws -> Double {
    let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
    var surface = 0.0, label = (value: 0.0, alpha: 0.0)
    appearance.performAsCurrentDrawingAppearance {
        surface = (plate == 1 ? .windowBackgroundColor : GlassShade.color(dark: dark)).usingColorSpace(.sRGB)!.redComponent
        let text = role.color.usingColorSpace(.sRGB)!
        label = (text.redComponent, text.alphaComponent)
    }
    func luminance(_ rgb: [Double]) -> Double {
        let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
    let background = [backdrop.red, backdrop.green, backdrop.blue].map { plate * surface + (1 - plate) * $0 }
    let text = background.map { label.alpha * label.value + (1 - label.alpha) * $0 }
    let (a, b) = (luminance(text), luminance(background))
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
}

/// On the backdrops a popup usually covers, windows and wallpaper in its own appearance, every text
/// role keeps 4.5:1 at every Glass transparency stop, from the plate alone. The opposite case (a light
/// popup over a black terminal, a dark popup over a white page) relies on the native glass's adaptive
/// frost, which this model cannot measure.
@Test(.macOSTestApplication, arguments: PopupTextRole.allCases, [false, true]) @MainActor
func popupTextKeepsFourAndAHalfToOneOnTypicalBackdrops(role: PopupTextRole, dark: Bool) throws {
    let backdrops: [PopupBackdrop] = dark ? [.darkWallpaper, .darkWindow, .black] : [.white, .lightGrey, .yellow]
    for strength in [0.0, 0.5, 1.0] {
        let plate = popupGlass(dark: dark, appearance: OverlayAppearance(strength: strength)).plateOpacity
        for backdrop in backdrops {
            let ratio = try popupContrast(role, dark: dark, plate: plate, backdrop: backdrop)
            #expect(ratio >= 4.5, "\(role) \(dark ? "dark" : "light") over \(backdrop.name), plate \(plate): \(ratio):1")
        }
    }
}

/// White text belongs to Dark glass only. The opaque surface keeps the system's label colour.
@Test(.macOSTestApplication, arguments: [(false, false), (true, false), (false, true)], [false, true]) @MainActor
func whiteTextIsForDarkGlassOnly(options: (Bool, Bool), glass: Bool) throws {
    let appearance = OverlayAppearance(useLiquidGlass: glass), onGlass = glass && !options.0 && !options.1
    #expect(PopupGlass.usesWhiteText(appearance, dark: true, options: options) == onGlass)
    #expect(!PopupGlass.usesWhiteText(appearance, dark: false, options: options))
    #expect(PopupGlass.showsGlass(appearance, options: options) == onGlass)
    #expect(popupGlass(dark: true, options: options, appearance: appearance).showsGlass == onGlass)
    let look = try #require(NSAppearance(named: .darkAqua))
    var ink: (text: NSColor?, system: NSColor?)
    look.performAsCurrentDrawingAppearance {
        ink = (PopupGlass.labelColor(onGlass: onGlass).usingColorSpace(.sRGB), NSColor.labelColor.usingColorSpace(.sRGB))
    }
    #expect(onGlass ? ink.text?.alphaComponent == 1 && ink.text?.redComponent == 1 : ink.text == ink.system)
}

@Test(.macOSTestApplication) @MainActor func popupRequestHostPreservesHitRoutingAndFallback() async throws {
    let window = NSWindow(contentRect: NSRect(x: 12000, y: 0, width: 460, height: 560),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let pane = TabbedPaneView(frame: NSRect(x: 0, y: 0, width: 460, height: 560))
    pane.displayOptions = { (false, false) }
    pane.content.setRequestStatus(PaneRequestStatus(requestID: UUID(), paneID: pane.pane.id, appName: "Notes",
                                                   kind: .opening(launching: true)))
    window.contentView = pane
    let status = try #require(pane.content.requestStatusView)
    // Count layout opportunities instead of elapsed time, so a stalled main actor cannot use up the budget.
    for _ in 0 ..< 500 where status.subviews.isEmpty {
        pane.layoutSubtreeIfNeeded()
        status.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(10)) // real-time: the hosted SwiftUI status adds its views on a later main run loop turn
    }
    #expect(!status.subviews.isEmpty)
    for options in [(false, false), (true, false), (false, true), (false, false)] {
        pane.displayOptions = { options }
        pane.refreshAppearance()
        pane.layoutSubtreeIfNeeded()
        #expect(status.frame == NSRect(x: 0, y: 34, width: 460, height: 526))
        let hit = pane.content.hitTest(NSPoint(x: 230, y: 300))
        #expect(hit === status || hit?.isDescendant(of: status) == true,
                "Request content hit \(String(describing: hit)), direct \(String(describing: status.hitTest(NSPoint(x: 230, y: 300))))")
        #expect(!status.isHiddenOrHasHiddenAncestor)
    }
    pane.content.setRequestStatus(nil)
    #expect(status.superview == nil && pane.glass.popupContent == nil)
}

