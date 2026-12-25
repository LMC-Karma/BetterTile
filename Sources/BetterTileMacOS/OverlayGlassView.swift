import AppKit
import BetterTileCore
import SwiftUI

/// Shared minimum radius for miniature tiles and chips in overlays and Settings.
public enum OverlayCornerRadius {
    public static let mini: CGFloat = 4
}

/// The shade that Glass transparency draws over the system's glass. The system owns the blur, color
/// and optics. Every surface uses the full slider: clear at one end and nearly solid at the other.
/// The middle shade below is the default, which Settings shows as 75%. The clear end is chosen from window-server captures over a photo, a white
/// page, dark code and saturated color: white text measures about 4.5:1 or more in Dark, and icons 3:1.
public enum GlassShade: CaseIterable, Sendable {
    /// Popups, the menu bar panel, choosers and empty Tabbed panes.
    case popup
    /// Tab strips, result pills and drag previews. In Dark, macOS draws glass this small much lighter
    /// than a popup, so it needs more shade to look the same.
    case small
    /// The Tabbed curtain. It keeps a base shade at the clear end to conceal inactive tabs.
    case curtain
    /// The window switcher, drawers and guided windows. Small titles sit over detailed wallpaper.
    case panel
    /// A `panel` that follows the Desktop Bar's Regular finish.
    case regularPanel

    public func opacity(_ appearance: OverlayAppearance, dark: Bool) -> Double {
        let (clear, middle, solid) = switch self {
        case .popup: dark ? (0.13, 0.24, 0.72) : (0.0, 0.18, 0.75)
        case .small: dark ? (0.42, 0.50, 0.82) : (0.0, 0.18, 0.75)
        case .curtain: (0.14, 0.25, 0.72)
        case .panel: (dark ? 0.38 : 0.12, 0.51, 0.85)
        case .regularPanel: (dark ? 0.48 : 0.25, 0.64, 0.90)
        }
        let level = appearance.level
        return level < 0.5 ? clear + (middle - clear) * level * 2 : middle + (solid - middle) * (level * 2 - 1)
    }

    /// Charcoal in Dark, white in Light. Gray would wash out the color that the glass carries.
    public static func color(dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0.09, green: 0.095, blue: 0.11, alpha: 1) : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }
}

/// One surface for popups, choosers and pane request panels: the system's regular glass,
/// the Glass transparency shade, a lit rim, and the Settings radius family. The chooser
/// panel adds the soft window shadow. Glass off, Reduce Transparency and Increase Contrast
/// select the opaque system surface instead.
///
/// The backdrop stays visible, so legibility comes from the text: popup text uses the
/// primary label colour in every role, and size and weight carry the hierarchy.
public enum PopupGlass {
    // SettingsRadius.panel, .inner and .control by value. MacOS cannot import the app layer.
    public static let panelRadius: CGFloat = 12
    public static let innerRadius: CGFloat = 8
    public static let controlRadius: CGFloat = 6

    public typealias DisplayOptions = (reduceTransparency: Bool, increaseContrast: Bool)
    static func systemDisplayOptions() -> DisplayOptions {
        (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
         NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    /// False for the opaque fallback: Liquid Glass off, Reduce Transparency or Increase Contrast.
    static func showsGlass(_ appearance: OverlayAppearance, options: DisplayOptions) -> Bool {
        appearance.useLiquidGlass && !options.reduceTransparency && !options.increaseContrast
    }

    static func usesWhiteText(_ appearance: OverlayAppearance, dark: Bool, options: DisplayOptions) -> Bool {
        dark && showsGlass(appearance, options: options)
    }

    /// The AppKit form of `popupInk`, for every text role: white on Dark glass. The system's secondary
    /// colour is too faint over a moving backdrop. The opaque fallback keeps the system's label colour.
    static func labelColor(onGlass: Bool) -> NSColor { onGlass ? glassLabelColor : .labelColor }
    private static let glassLabelColor = NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .labelColor
    }
    // Keep SwiftUI's semantic foreground role. Converting NSColor to Color here
    // fixes a colour before the native glass can adapt the foreground.
    public static var secondaryText: HierarchicalShapeStyle { .primary }

    /// Full label opacity keeps placeholders legible over mismatched glass backdrops.
    public static let placeholderAlpha = 1.0
    public static var placeholderTextColor: NSColor {
        // Keep the semantic label colour so native glass can adapt its foreground.
        NSColor.labelColor.withAlphaComponent(placeholderAlpha)
    }
}

public extension EnvironmentValues {
    /// True for content on Dark popup glass, where text is white and cards darken the glass.
    @Entry var isOnDarkPopupGlass = false
}

public extension View {
    /// Text ink for popup glass. The system's Dark label colour is slightly gray, which costs an eighth
    /// of its contrast over a bright window. Every primary role inside becomes white instead. Light and
    /// the opaque fallback keep the system's ink.
    func popupInk(_ appearance: OverlayAppearance) -> some View { modifier(PopupInk(appearance: appearance)) }
}

private struct PopupInk: ViewModifier {
    let appearance: OverlayAppearance
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let onDarkGlass = PopupGlass.usesWhiteText(appearance, dark: scheme == .dark, options: (reduceTransparency, contrast == .increased))
        content.environment(\.isOnDarkPopupGlass, onDarkGlass)
            .foregroundStyle(onDarkGlass ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
    }
}

/// Used over the system popover material as well as our custom glass surfaces.
public struct GlassBacking: View {
    private let appearance: OverlayAppearance
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    public init(_ appearance: OverlayAppearance) { self.appearance = appearance }

    public var body: some View {
        let solid = !appearance.useLiquidGlass || reduceTransparency || contrast == .increased
        let dark = scheme == .dark
        Color(nsColor: solid ? .windowBackgroundColor : GlassShade.color(dark: dark))
            .opacity(solid ? 1 : GlassShade.popup.opacity(appearance, dark: dark))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shared glass. Decorative instances pass through input. Content-bearing popup
/// instances put controls in the native contentView for foreground adaptation.
/// Strength changes only the shade plate; AppKit owns the blur.
@MainActor
class OverlayGlassView: NSView {
    let glass = NSGlassEffectView()
    let plate: NSView = OverlayDecorationView()
    private(set) var popupContent: NSView?
    private var foreground: PopupGlassContentView?
    private var contentFillsBounds = true
    private var highlight: CAGradientLayer?
    var showsBorder = true { didSet { refreshAppearance() } }
    var highlightsTop = false { didSet { refreshAppearance() } }
    var overlayAppearance = OverlayAppearance() { didSet { refreshAppearance() } }
    var cornerRadius: CGFloat = 10 { didSet { if !isConfiguringAppearance { updateGeometry() } } }
    var tint: NSColor? { didSet { refreshAppearance() } }
    var solidColor: NSColor? { didSet { refreshAppearance() } }
    /// An empty pane or a drop target. macOS draws glass this large as dark as a popup, so it uses
    /// the popups' shade.
    var coversPane = false { didSet { refreshAppearance() } }
    /// The shared Tabbed backdrop keeps a base shade even at the clear end, without
    /// adding an outline around its work-area-sized surface.
    var isCurtain = false { didSet { refreshAppearance() } }
    /// Popups and pane request panels carry text over any window, so they keep
    /// regular glass and a lit rim.
    var isPopup = false { didSet { refreshAppearance() } }
    /// A tab strip or an empty pane can use the popups' lit rim in place of its gray outline.
    var hasLitRim = false { didSet { refreshAppearance() } }
    private var rim: CAGradientLayer?
    var displayOptions: () -> PopupGlass.DisplayOptions = PopupGlass.systemDisplayOptions
    private(set) var plateOpacity = 0.0
    var showsGlass: Bool { !glass.isHidden }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        plate.wantsLayer = true
        for view in [glass, plate] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        setAccessibilityElement(false)
        refreshAppearance()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshAppearance),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    required init?(coder: NSCoder) { nil }

    convenience init(content: NSView, appearance: OverlayAppearance, cornerRadius: CGFloat = 11) {
        self.init(frame: .zero)
        self.cornerRadius = cornerRadius
        overlayAppearance = appearance
        tint = .controlAccentColor
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }
    /// A popup's controls remain reachable; decorative plates and rims never catch clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        popupContent == nil ? nil : super.hitTest(point)
    }

    func setPopupContent(_ content: NSView?, fillsBounds: Bool = true) {
        guard popupContent !== content else { return }
        popupContent?.removeFromSuperview()
        popupContent = content
        contentFillsBounds = fillsBounds
        if let content {
            let host = foreground ?? PopupGlassContentView()
            foreground = host
            host.addSubview(content)
        }
        refreshAppearance()
    }

    private func updateContentHost(solid: Bool) {
        guard let content = popupContent, let foreground else {
            glass.contentView = nil
            self.foreground?.removeFromSuperview()
            if plate.superview !== self { addSubview(plate) }
            plate.frame = bounds
            return
        }
        let window = self.window
        let responder = window?.firstResponder
        let editorOwner = (responder as? NSTextView)?.delegate as? NSView
        let moving = solid ? foreground.superview !== self : glass.contentView !== foreground
        // The native view is hidden for opaque fallback, so move the same host above
        // the fallback plate. Keep controls, state and the responder alive in both paths.
        if solid {
            if foreground.superview !== self {
                glass.contentView = nil
                foreground.translatesAutoresizingMaskIntoConstraints = true
                addSubview(foreground)
            }
        } else if glass.contentView !== foreground {
            foreground.removeFromSuperview()
            glass.contentView = foreground
        }
        foreground.frame = bounds
        foreground.autoresizingMask = [.width, .height]
        if plate.superview !== foreground { foreground.addSubview(plate, positioned: .below, relativeTo: nil) }
        plate.frame = foreground.bounds
        if contentFillsBounds {
            content.frame = foreground.bounds
            content.autoresizingMask = [.width, .height]
        }
        if moving, let window, let responder {
            window.makeFirstResponder(editorOwner ?? responder)
        }
    }
    override func viewDidChangeEffectiveAppearance() { refreshAppearance() }
    override func layout() {
        super.layout()
        updateContentHost(solid: !showsGlass)
        updateHighlight()
        updateRimPath()
    }

    private func updateHighlight() {
        highlight?.frame = plate.bounds.insetBy(dx: 1, dy: 1)
        highlight?.cornerRadius = max(0, cornerRadius - 1)
    }

    private func verticalGradient() -> CAGradientLayer {
        let layer = CAGradientLayer()
        layer.startPoint = CGPoint(x: 0.5, y: 1)
        layer.endPoint = CGPoint(x: 0.5, y: 0)
        return layer
    }

    // Most overlays use only the plate. Keep the highlight below the rim
    // even when a popup turns on its highlight after the first layout.
    private func prepareDecorations() {
        if highlightsTop, highlight == nil {
            let light = verticalGradient()
            highlight = light
            updateHighlight()
            if let rim { plate.layer?.insertSublayer(light, below: rim) }
            else { plate.layer?.addSublayer(light) }
        }
        if isPopup || hasLitRim, rim == nil {
            // A one-point light stroke inside the outline, brightest at the top.
            let gradient = verticalGradient()
            let stroke = CAShapeLayer()
            stroke.fillColor = nil
            stroke.strokeColor = NSColor.black.cgColor
            stroke.lineWidth = 1
            gradient.mask = stroke
            plate.layer?.addSublayer(gradient)
            rim = gradient
        }
    }

    private func updateRimPath() {
        guard let rim, let rimShape = rim.mask as? CAShapeLayer else { return }
        // Follow a live resize at once. A layer without a view animates its frame by default.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        rim.frame = plate.bounds
        rimShape.frame = rim.bounds
        let inset = rim.bounds.insetBy(dx: 1.5, dy: 1.5)
        let radius = max(0, min(cornerRadius - 1.5, inset.width / 2, inset.height / 2))
        rimShape.path = inset.isEmpty ? nil : CGPath(roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func updateGeometry() {
        glass.cornerRadius = cornerRadius
        plate.layer?.cornerRadius = cornerRadius
        plate.layer?.cornerCurve = .continuous
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
    }

    private var isConfiguringAppearance = false

    /// A pane changes several properties together. Apply the finished appearance
    /// once, before returning to the caller, including any nested changes.
    func configureAppearance(_ changes: () -> Void) {
        let nested = isConfiguringAppearance
        isConfiguringAppearance = true
        changes()
        isConfiguringAppearance = nested
        if !nested { refreshAppearance() }
    }

    @objc func refreshAppearance() {
        guard !isConfiguringAppearance else { return }
        prepareDecorations()
        let options = displayOptions()
        let solid = !PopupGlass.showsGlass(overlayAppearance, options: options)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if !solid { glass.isHidden = false }
        glass.style = .regular
        glass.tintColor = tint?.withAlphaComponent(0.06)
        // A borderless surface is the thin mark of a hidden tab bar. It has no text, and more shade
        // would hide it over a dark window, so it keeps the popups' default shade.
        let mark = !showsBorder && !isPopup && !isCurtain
        let shade: GlassShade = isCurtain && !isPopup ? .curtain : isPopup || coversPane || mark ? .popup : .small
        let litRim = isPopup || (hasLitRim && !isCurtain)
        plateOpacity = solid ? 1 : shade.opacity(mark ? OverlayAppearance() : overlayAppearance, dark: dark)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            plate.layer?.backgroundColor = (solid ? (solidColor ?? .windowBackgroundColor)
                : isCurtain ? .windowBackgroundColor : GlassShade.color(dark: dark)).withAlphaComponent(plateOpacity).cgColor
            plate.layer?.borderWidth = isCurtain || !showsBorder ? 0
                : (isPopup && solid ? 1 : (options.increaseContrast ? 1.5 : 0.7))
            plate.layer?.borderColor = (tint ?? .separatorColor)
                .withAlphaComponent(options.increaseContrast ? 1 : (litRim && !(solid && !isPopup) ? 0.12 : 0.45)).cgColor
            highlight?.isHidden = !highlightsTop || solid
            highlight?.colors = [NSColor.white.withAlphaComponent(0.28).cgColor, NSColor.white.withAlphaComponent(0.02).cgColor]
            rim?.isHidden = !litRim || solid || !showsBorder
            rim?.colors = [NSColor.white.withAlphaComponent(dark ? 0.5 : 0.9).cgColor,
                          NSColor.white.withAlphaComponent(dark ? 0.12 : 0.35).cgColor]
        }
        updateContentHost(solid: solid)
        glass.isHidden = solid
        updateGeometry()
        updateRimPath()
    }
}

@MainActor private final class OverlayDecorationView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor private final class PopupGlassContentView: NSView {
    override var isFlipped: Bool { true }
}

/// A content-bearing popup surface shared with application-level Settings panels.
@MainActor public final class PopupGlassHost: NSView {
    let backing = OverlayGlassView()
    public var overlayAppearance: OverlayAppearance {
        get { backing.overlayAppearance }
        set { backing.overlayAppearance = newValue }
    }

    public init(content: NSView, appearance: OverlayAppearance = OverlayAppearance()) {
        super.init(frame: content.frame)
        wantsLayer = true
        layer?.cornerRadius = PopupGlass.panelRadius
        layer?.masksToBounds = true
        backing.frame = bounds
        backing.autoresizingMask = [.width, .height]
        backing.cornerRadius = PopupGlass.panelRadius
        backing.isPopup = true
        backing.overlayAppearance = appearance
        addSubview(backing)
        backing.setPopupContent(content)
    }
    public required init?(coder: NSCoder) { nil }
}
