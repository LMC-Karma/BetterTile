import AppKit
import BetterTileCore
import QuartzCore

public extension FocusEffectColor {
    /// The system color. It follows Light, Dark and Increase Contrast.
    var nsColor: NSColor {
        switch self {
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .graphite: .systemGray
        case .accent: .controlAccentColor
        }
    }

    /// The colors of the halo's sweep. Blue keeps the tuned hue.
    internal var haloColors: [FocusHaloAppearance.Color] {
        guard self != .blue, let color = nsColor.usingColorSpace(.sRGB) else { return FocusHaloAppearance.colors }
        return FocusHaloAppearance.colors(hue: color.hueComponent * 360, saturation: color.saturationComponent > 0.15 ? 1 : 0.04)
    }

    /// The other end of a gradient border: a neighbouring hue, or a lighter
    /// gray.
    var gradientPartner: NSColor {
        guard let base = nsColor.usingColorSpace(.sRGB) else { return nsColor }
        guard base.saturationComponent > 0.15 else {
            return NSColor(srgbRed: 0.88, green: 0.88, blue: 0.9, alpha: 1)
        }
        return NSColor(hue: (base.hueComponent + 0.14).truncatingRemainder(dividingBy: 1),
                       saturation: min(1, base.saturationComponent * 0.85), brightness: 1, alpha: 1)
    }
}

/// Everything that decides how one Focus border looks.
public struct FocusBorderLook: Equatable {
    var width: Double
    var style: FocusBorderStyle
    var color: CGColor
    var partner: CGColor

    /// Nil when the effects show no border.
    @MainActor
    public init?(_ effects: FocusEffects) {
        guard effects.showsBorder else { return nil }
        width = effects.border.points
        style = effects.borderStyle
        color = effects.color.nsColor.cgColor
        partner = effects.color.gradientPartner.cgColor
    }

    /// The solid line. A glow has a thinner one, because its light adds to it.
    var line: Double { style == .glow ? max(1.5, width / 2) : width }
    /// The blur of the light around a glow.
    var light: Double { style == .glow ? 3 + width * 1.25 : 0 }
    /// The space that the drawing needs outside the window.
    var padding: Double { (line + light * 3).rounded(.up) }
}

/// Draws a Focus border with Core Animation's own shapes. There is no picture
/// to keep in memory, and the same layers fit every window size. The border
/// panel and the moving picture of a Glide share this drawing.
@MainActor
enum FocusBorderDrawing {
    /// - Parameter isFlipped: The border goes into layers with a top-left origin.
    static func make(_ look: FocusBorderLook, scale: CGFloat, isFlipped: Bool = false) -> CALayer {
        func ring(_ color: CGColor) -> CALayer {
            let ring = CALayer()
            ring.contentsScale = scale
            ring.cornerCurve = .continuous
            ring.borderWidth = look.line
            ring.borderColor = color
            return ring
        }
        let border: CALayer
        switch look.style {
        case .solid:
            border = CALayer()
            border.addSublayer(ring(look.color))
        case .gradient:
            border = CALayer()
            let gradient = CAGradientLayer()
            gradient.colors = [look.color, look.partner, look.color]
            // From the bottom left to the top right of the screen.
            gradient.startPoint = CGPoint(x: 0, y: isFlipped ? 1 : 0)
            gradient.endPoint = CGPoint(x: 1, y: isFlipped ? 0 : 1)
            gradient.mask = ring(.black)
            border.addSublayer(gradient)
        case .glow:
            border = CALayer()
            let ring = ring(look.color)
            ring.shadowColor = look.color
            ring.shadowOpacity = 0.9
            ring.shadowRadius = look.light
            ring.shadowOffset = .zero
            border.addSublayer(ring)
            // Without this, the light would also cover the window's content.
            let outside = CAShapeLayer()
            outside.fillRule = .evenOdd
            border.mask = outside
        }
        return border
    }

    /// Fits the border to a window.
    /// - Parameters:
    ///   - frame: The window in the coordinates of the border's superlayer.
    ///   - inset: How far the border reaches into the window.
    static func position(_ border: CALayer, look: FocusBorderLook, on frame: CGRect, radius: Double, inset: Double) {
        let out = look.line - inset
        let area = frame.insetBy(dx: -look.padding, dy: -look.padding)
        border.frame = area
        let line = CGRect(x: look.padding - out, y: look.padding - out,
                          width: max(0, frame.width + 2 * out), height: max(0, frame.height + 2 * out))
        let corner = max(0, min(max(0, radius), min(frame.width, frame.height) / 2) + out)
        guard let shape = border.sublayers?.first else { return }
        shape.frame = line
        switch look.style {
        case .solid:
            shape.cornerRadius = corner
        case .gradient:
            shape.mask?.frame = shape.bounds
            shape.mask?.cornerRadius = corner
        case .glow:
            shape.cornerRadius = corner
            let half = look.line / 2
            shape.shadowPath = WindowCorners.outline(of: shape.bounds.insetBy(dx: half, dy: half), radius: max(0, corner - half))
                .copy(strokingWithWidth: look.line, lineCap: .round, lineJoin: .round, miterLimit: 1)
            // The light ends just past the line's inner edge.
            let reach = inset * 1.5
            let window = CGRect(x: look.padding, y: look.padding, width: frame.width, height: frame.height)
                .insetBy(dx: reach, dy: reach)
            let path = CGMutablePath()
            path.addRect(CGRect(origin: .zero, size: area.size))
            path.addPath(WindowCorners.outline(of: window, radius: max(0, radius - reach)))
            border.mask?.frame = CGRect(origin: .zero, size: area.size)
            (border.mask as? CAShapeLayer)?.path = path
        }
    }
}
