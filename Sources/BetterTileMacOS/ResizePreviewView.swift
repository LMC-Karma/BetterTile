import AppKit
import BetterTileCore

/// One Resize Preview pane. It has the window's frame and the shared corner radius, an
/// outline drawn inside its edge, and the app icon, title and size centred.
///
/// Every part is a plain layer placed by arithmetic, so a frame change costs
/// no Auto Layout or text-field pass. Text is measured only when it changes.
@MainActor
final class ResizePreviewView: NSView {
    static let outlineWidth: CGFloat = 2
    static let iconSide: CGFloat = 36
    static let spacing: CGFloat = 6
    static let margin: CGFloat = 12
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let sizeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private static let pillPadding = CGSize(width: 8, height: 3)

    let iconLayer = CALayer()
    let titleLayer = CATextLayer()
    let pillLayer = CALayer()
    let sizeLayer = CATextLayer()

    private(set) var title = ""
    private(set) var sizeText = ""
    private(set) var isLimited = false
    private(set) var icon: NSImage?
    /// Clamped to half the shorter side when drawn.
    var cornerRadius: CGFloat {
        didSet {
            guard cornerRadius != oldValue else { return }
            placedBounds = nil
            placeContent()
        }
    }
    var overlayAppearance = OverlayAppearance() { didSet { if overlayAppearance != oldValue { applyColors() } } }
    var displayOptions: () -> (reduceTransparency: Bool, increaseContrast: Bool) = {
        (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
         NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    private var titleSize = CGSize.zero
    /// The size label uses monospaced digits, so its width depends only on
    /// its length.
    private var sizeTextWidths: [Int: CGSize] = [:]
    private var placedBounds: CGRect?
    /// Count content placements and text writes; tests check that an
    /// unchanged sample does no work.
    private(set) var placementCount = 0
    private(set) var textWriteCount = 0

    init(frame: CGRect, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for sublayer in [iconLayer, titleLayer, pillLayer, sizeLayer] as [CALayer] {
            sublayer.delegate = NoLayerActions.shared
        }
        iconLayer.contentsGravity = .resizeAspect
        // Plain strings: a text layer ignores `foregroundColor` for an
        // attributed string.
        titleLayer.font = Self.titleFont
        titleLayer.fontSize = Self.titleFont.pointSize
        titleLayer.truncationMode = .end
        titleLayer.isWrapped = false
        sizeLayer.font = Self.sizeFont
        sizeLayer.fontSize = Self.sizeFont.pointSize
        sizeLayer.isWrapped = false
        pillLayer.addSublayer(sizeLayer)
        layer?.addSublayer(iconLayer)
        layer?.addSublayer(titleLayer)
        layer?.addSublayer(pillLayer)
        setAccessibilityElement(false)
        applyColors()
        updateScale()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeContent()
    }

    /// Updates the text, icon and minimum-size state. Unchanged values cost
    /// one comparison each.
    func update(title newTitle: String, icon newIcon: NSImage?, size: BTSize, limited: Bool) {
        var changed = false
        if !title.utf8.elementsEqual(newTitle.utf8) {
            title = newTitle
            titleLayer.string = newTitle
            textWriteCount += 1
            titleSize = NSAttributedString(string: newTitle, attributes: [.font: Self.titleFont]).size()
            changed = true
        }
        let text = "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
        if sizeText != text {
            let lengthChanged = sizeText.count != text.count
            sizeText = text
            sizeLayer.string = text
            textWriteCount += 1
            changed = changed || lengthChanged
        }
        if icon !== newIcon {
            icon = newIcon
            iconLayer.contents = newIcon.map { $0.layerContents(forContentsScale: contentsScale) }
            changed = true
        }
        if isLimited != limited {
            isLimited = limited
            applyColors()
        }
        if changed { placedBounds = nil; placeContent() }
    }

    /// The pane's colours: accent while it can still shrink, orange at its
    /// minimum size.
    var outlineColor: NSColor { isLimited ? .systemOrange : .controlAccentColor }

    private var contentsScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func updateScale() {
        let scale = contentsScale
        for sublayer in [iconLayer, titleLayer, pillLayer, sizeLayer] as [CALayer] { sublayer.contentsScale = scale }
        layer?.contentsScale = scale
        if let icon { iconLayer.contents = icon.layerContents(forContentsScale: scale) }
    }

    private func applyColors() {
        guard let layer else { return }
        let options = displayOptions()
        let strength = overlayAppearance.strength.isFinite ? min(1, max(0, overlayAppearance.strength)) : 0.5
        // Without a blur the fill must hide the window below well enough
        // that its title bar does not compete with the label.
        let fillAlpha = options.reduceTransparency ? 0.97 : 0.8 + 0.15 * strength
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB) ?? .windowBackgroundColor
            let tint = outlineColor.usingColorSpace(.deviceRGB) ?? outlineColor
            let pane = (base.blended(withFraction: 0.16, of: tint) ?? base).withAlphaComponent(fillAlpha)
            let pill = NSColor.labelColor.withAlphaComponent(0.1)
            layer.backgroundColor = pane.cgColor
            layer.borderColor = outlineColor.withAlphaComponent(options.increaseContrast || isLimited ? 1 : 0.85).cgColor
            pillLayer.backgroundColor = pill.cgColor
            titleLayer.foregroundColor = NSColor.labelColor.cgColor
            sizeLayer.foregroundColor = dimensionColor(pane: pane, pill: pill).cgColor
        }
        layer.borderWidth = options.increaseContrast ? Self.outlineWidth + 1 : Self.outlineWidth
        layer.cornerCurve = .continuous
    }

    /// Keep the original translucent pill. Adjust just the digits for the
    /// least favorable backdrop, without sampling the window under the pane.
    /// This runs on color changes, never on an ordinary size change.
    private func dimensionColor(pane: NSColor, pill: NSColor) -> NSColor {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let ink: NSColor = dark ? .white : .black
        // A partially transparent 11 pt glyph can lose contrast when rasterized.
        let text: NSColor = isLimited ? .systemOrange : .labelColor.withAlphaComponent(0.7)
        guard let pane = pane.usingColorSpace(.sRGB), let pill = pill.usingColorSpace(.sRGB),
              let source = text.usingColorSpace(.sRGB) else { return ink }

        func over(_ color: NSColor, _ background: SIMD3<Double>) -> SIMD3<Double> {
            let rgb = SIMD3<Double>(color.redComponent, color.greenComponent, color.blueComponent)
            let alpha = Double(color.alphaComponent)
            return rgb * alpha + background * (1 - alpha)
        }
        func luminance(_ rgb: SIMD3<Double>) -> Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(rgb.x) + 0.7152 * linear(rgb.y) + 0.0722 * linear(rgb.z)
        }

        let endpoint = SIMD3<Double>(repeating: dark ? 1 : 0)
        let surface = over(pill, over(pane, endpoint))
        let start = over(source, surface)
        let background = luminance(surface) + 0.05
        // Find the smallest change that leaves a little margin over 4.5:1.
        func readable(_ amount: Double) -> Bool {
            let foreground = luminance(start + (endpoint - start) * amount) + 0.05
            return (dark ? foreground / background : background / foreground) >= 4.7
        }
        if readable(0) { return source }
        var low = 0.0, high = 1.0
        for _ in 0..<8 {
            let amount = (low + high) / 2
            if readable(amount) {
                high = amount
            } else {
                low = amount
            }
        }
        if !isLimited { return source.withAlphaComponent(source.alphaComponent + (1 - source.alphaComponent) * high) }
        let rgb = start + (endpoint - start) * high
        return NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
    }

    /// Centres icon, title and size pill. A short pane drops the icon first,
    /// then the title; the size stays while it fits.
    private func placeContent() {
        let bounds = self.bounds
        guard placedBounds != bounds else { return }
        placedBounds = bounds
        placementCount += 1
        layer?.cornerRadius = min(max(0, cornerRadius), min(bounds.width, bounds.height) / 2)
        let scale = contentsScale
        func align(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

        let pillText = sizeTextWidths[sizeText.count] ?? measureSizeText()
        let pill = CGSize(width: ceil(pillText.width) + 2 * Self.pillPadding.width,
                          height: ceil(pillText.height) + 2 * Self.pillPadding.height)
        let title = CGSize(width: min(ceil(titleSize.width), max(0, bounds.width - 2 * Self.margin)),
                           height: ceil(titleSize.height))
        let room = bounds.height - 2 * Self.margin
        let showsPill = pill.width <= bounds.width - 2 * Self.margin && pill.height <= room
        let showsTitle = showsPill && !self.title.isEmpty && title.width > 24
            && pill.height + Self.spacing + title.height <= room
        let showsIcon = showsTitle && icon != nil
            && pill.height + title.height + Self.iconSide + 2 * Self.spacing <= room
        let stackHeight = (showsPill ? pill.height : 0)
            + (showsTitle ? Self.spacing + title.height : 0)
            + (showsIcon ? Self.spacing + Self.iconSide : 0)
        // AppKit's y axis points up: the icon is on top, the pill at the bottom.
        var y = align((bounds.height - stackHeight) / 2)
        pillLayer.isHidden = !showsPill
        if showsPill {
            pillLayer.frame = CGRect(x: align((bounds.width - pill.width) / 2), y: y, width: pill.width, height: pill.height)
            pillLayer.cornerRadius = pill.height / 2
            sizeLayer.frame = CGRect(x: Self.pillPadding.width, y: Self.pillPadding.height,
                                     width: ceil(pillText.width), height: ceil(pillText.height))
            y += pill.height + Self.spacing
        }
        titleLayer.isHidden = !showsTitle
        if showsTitle {
            titleLayer.frame = CGRect(x: align((bounds.width - title.width) / 2), y: y, width: title.width, height: title.height)
            y += title.height + Self.spacing
        }
        iconLayer.isHidden = !showsIcon
        if showsIcon {
            iconLayer.frame = CGRect(x: align((bounds.width - Self.iconSide) / 2), y: y,
                                     width: Self.iconSide, height: Self.iconSide)
        }
    }

    private func measureSizeText() -> CGSize {
        let size = NSAttributedString(string: sizeText, attributes: [.font: Self.sizeFont]).size()
        sizeTextWidths[sizeText.count] = size
        return size
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
        placedBounds = nil
        placeContent()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateScale()
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }
}

/// A layer delegate that turns off implicit animations. A preview layer
/// follows the pointer and must never trail it.
private final class NoLayerActions: NSObject, CALayerDelegate {
    @MainActor static let shared = NoLayerActions()
    func action(for layer: CALayer, forKey event: String) -> CAAction? { NSNull() }
}
