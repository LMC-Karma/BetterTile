import Foundation

/// What marks the focused window, apart from the short Focus halo.
///
/// The halo plays once and ends. The border stays while a window has focus.
/// The dimming stays too, or goes after a moment. Every value is a choice from a short list, so the look
/// stays within what BetterTile draws well.
public struct FocusEffects: Codable, Hashable, Sendable {
    /// The switch over the halo, the border and the dimming. The choices
    /// below keep their values while it is off.
    public var isEnabled = true
    public var border: FocusBorderWidth = .off
    public var borderStyle: FocusBorderStyle = .solid
    /// The color of the border and the halo.
    public var color: FocusEffectColor = .blue
    public var dimming: FocusDimming = .off
    /// False dims only the display with the focused window.
    public var dimsOtherDisplays = true
    /// True dims for a moment with each halo, or with each focus change when
    /// the halo is off. False dims for as long as a window has focus.
    public var dimsBriefly = false

    public init(
        isEnabled: Bool = true, border: FocusBorderWidth = .off, borderStyle: FocusBorderStyle = .solid,
        color: FocusEffectColor = .blue, dimming: FocusDimming = .off, dimsOtherDisplays: Bool = true,
        dimsBriefly: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.border = border
        self.borderStyle = borderStyle
        self.color = color
        self.dimming = dimming
        self.dimsOtherDisplays = dimsOtherDisplays
        self.dimsBriefly = dimsBriefly
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, border, borderStyle, color, dimming, dimsOtherDisplays, dimsBriefly
    }

    /// A missing or unknown value gets its default, so a file from a later
    /// version still opens.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ standard: T) -> T {
            (try? values.decodeIfPresent(T.self, forKey: key)) ?? standard
        }
        self.init(
            isEnabled: value(.isEnabled, true), border: value(.border, .off), borderStyle: value(.borderStyle, .solid),
            color: value(.color, .blue), dimming: value(.dimming, .off), dimsOtherDisplays: value(.dimsOtherDisplays, true),
            dimsBriefly: value(.dimsBriefly, false)
        )
    }

    public var showsBorder: Bool { isEnabled && border != .off }
    public var dims: Bool { isEnabled && dimming != .off }
    /// True when the border or the dimming needs to know the focused window.
    public var isSteady: Bool { showsBorder || dims }
}

public enum FocusBorderWidth: String, Codable, CaseIterable, Sendable {
    case off, thin, medium, thick

    public var title: String {
        switch self {
        case .off: "Off"
        case .thin: "Thin"
        case .medium: "Medium"
        case .thick: "Thick"
        }
    }

    /// In logical points.
    public var points: Double {
        switch self {
        case .off: 0
        case .thin: 2
        case .medium: 4
        case .thick: 8
        }
    }
}

public enum FocusBorderStyle: String, Codable, CaseIterable, Sendable {
    case solid, gradient, glow

    public var title: String {
        switch self {
        case .solid: "Solid"
        case .gradient: "Gradient"
        case .glow: "Glow"
        }
    }
}

public enum FocusDimming: String, Codable, CaseIterable, Sendable {
    case off, light, medium, strong

    public var title: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
        }
    }

    /// The opacity of the black behind the focused window.
    public var opacity: Double {
        switch self {
        case .off: 0
        case .light: 0.15
        case .medium: 0.3
        case .strong: 0.45
        }
    }
}

public enum FocusEffectColor: String, Codable, CaseIterable, Sendable {
    case blue, purple, pink, red, orange, yellow, green, graphite
    /// The accent color from System Settings.
    case accent

    public var title: String {
        switch self {
        case .blue: "Blue"
        case .purple: "Purple"
        case .pink: "Pink"
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .graphite: "Graphite"
        case .accent: "Accent color"
        }
    }
}

/// Where a Focus border goes.
public enum FocusBorderGeometry {
    /// The border covers this much of the window's edge, so no line of the
    /// desktop shows between them.
    public static let overlap = 0.5

    /// How far the border reaches into the window.
    ///
    /// The border sits outside the window. Where a side of the window is
    /// closer to the edge of the usable area than the border is wide, the
    /// menu bar, the Dock or the end of the display would hide that side. The
    /// whole border then moves in by the missing part, so it is equally wide
    /// all around. A side that is already past the usable area does not count.
    public static func inset(window: BTRect, width: Double, usable: BTRect?) -> Double {
        guard let usable, width > 0 else { return min(overlap, width) }
        let room = [
            window.minX - usable.minX, window.minY - usable.minY,
            usable.maxX - window.maxX, usable.maxY - window.maxY,
        ].filter { $0 > -1 }.min() ?? width
        return min(width, max(overlap, width - max(0, room)))
    }

    /// True when the window fills the display, as in macOS full screen.
    public static func fills(_ window: BTRect, display: BTRect) -> Bool {
        window.approximatelyEquals(display, tolerance: 1)
    }
}
