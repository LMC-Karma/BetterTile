import Foundation

/// The look and timing of the Focus halo, in logical points and seconds.
///
/// The rim comes in quickly and stays visible during travel. Both the rim and
/// the softer gradient fade on the same timeline after the first quarter second.
public enum FocusHaloAppearance {
    /// The whole halo, from the first frame to the last.
    public static let duration = 0.82
    /// The opacity at the strongest point.
    public static let peakOpacity = 0.60
    /// How long the halo takes to reach full strength. A halo that starts or
    /// ends within one frame looks like a flicker.
    public static let riseTime = 0.1
    /// How long a halo that ends before its time takes to go.
    public static let leaveTime = 0.12
    /// When the fade starts, as a fraction of `duration`.
    public static let fadeStart = 0.255 / duration
    public static let strokeWidth = 1.5
    /// The standard deviation of the Gaussian blur.
    public static let blur = 12.0
    /// How far the unblurred halo shape extends beyond the window.
    public static let spread = 3.0
    /// How far the glow reaches into the window before it is gone.
    public static let innerFeather = 3.0
    /// System blue's hue, in degrees.
    public static let baseHue = 211.0
    /// The hue sweep each side of `baseHue`, in degrees.
    public static let hueShift = 12.0
    /// How far the colours turn around the window during the halo, in
    /// degrees. Reduce Motion turns nothing.
    public static let sweep = 220.0

    /// Beyond three standard deviations the blur adds no visible light.
    public static var blurExtent: Double { blur * 3 }
    /// The space the panel needs around the window for the whole glow.
    public static var padding: Double { spread + blurExtent }

    /// The panel that holds the whole glow, around a window frame.
    public static func panelRect(around windowFrame: BTRect) -> BTRect {
        windowFrame.insetBy(dx: -padding, dy: -padding)
    }

    /// An sRGB colour with components from 0 to 1.
    public struct Color: Equatable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double
    }

    /// The gradient's colours, once around the window from the top:
    /// blue, toward cyan, blue, toward indigo, blue.
    public static var colors: [Color] { colors(hue: baseHue) }

    /// The same sweep around another hue.
    /// - Parameter saturation: 0 for gray, 1 for a full color.
    public static func colors(hue: Double, saturation: Double = 1) -> [Color] {
        func turned(_ degrees: Double) -> Double { (hue + degrees + 360).truncatingRemainder(dividingBy: 360) }
        let base = color(hue: turned(0), saturation: saturation, lightness: 0.58)
        let before = color(hue: turned(-hueShift), saturation: saturation, lightness: 0.58 + hueShift / 300)
        let after = color(hue: turned(hueShift), saturation: 0.95 * saturation, lightness: 0.62)
        return [base, before, base, after, base]
    }

    /// Where each of `colors` sits around the window, from 0 to 1.
    public static let colorLocations = [0.0, 0.25, 0.5, 0.75, 1.0]

    /// The CSS `hsl()` conversion. Hue in degrees, saturation and lightness
    /// from 0 to 1.
    public static func color(hue: Double, saturation: Double, lightness: Double) -> Color {
        let a = saturation * min(lightness, 1 - lightness)
        func channel(_ n: Double) -> Double {
            let k = (n + hue / 30).truncatingRemainder(dividingBy: 12)
            return lightness - a * max(-1, min(k - 3, 9 - k, 1))
        }
        return Color(red: channel(0), green: channel(8), blue: channel(4))
    }

    /// The opacity of the blurred halo at a signed distance from the edge of
    /// the unblurred shape: negative inside, positive outside.
    public static func coverage(signedDistance: Double) -> Double {
        0.5 * erfc(signedDistance / (blur * 2.0.squareRoot()))
    }

    /// The glow's strength from 0 to 1 at a signed distance from the window's
    /// outline: negative inside the window, positive outside. The panel sits
    /// above a real document, so the glow ends just inside the window.
    public static func glow(windowDistance: Double) -> Double {
        let inner = min(1, max(0, 1 + windowDistance / innerFeather))
        return inner * coverage(signedDistance: windowDistance - spread)
    }
}
