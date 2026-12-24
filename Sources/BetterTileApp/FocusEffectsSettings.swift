import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// The Focus effects group in Window Layout. Each effect has its own Off, and
/// the first switch turns all of them off without losing the choices.
struct FocusEffectsGroup: View {
    @Binding var halo: FocusHaloMode
    @Binding var effects: FocusEffects

    private static let defaultHalo = BetterTileConfiguration().focusHalo
    static let caption = "Mark the window you are working in. Use one effect or combine them."
    static func haloCaption(_ mode: FocusHaloMode) -> String {
        switch mode {
        case .off: "A brief glow around the focused window."
        case .afterActions: "A brief glow after a BetterTile action. A drag shows no halo."
        case .everyFocusChange: "A brief glow each time the focus changes. A drag shows no halo."
        }
    }

    /// The caption names the rest, so the segments stay narrow.
    static func haloTitle(_ mode: FocusHaloMode) -> String {
        switch mode {
        case .off: "Off"
        case .afterActions: "After actions"
        case .everyFocusChange: "Focus changes"
        }
    }

    static let borderCaption = "Stays around the focused window. It moves inside where a screen edge would hide it."
    static let dimmingCaption = "Darkens everything behind the focused window."

    /// Rows that belong to the effect above them.
    private static let detailInset = SettingsSpacing.s5

    static func durationCaption(_ effects: FocusEffects, halo: FocusHaloMode) -> String {
        guard effects.dimsBriefly else { return "For as long as the window has focus." }
        return "About a second and a half " + (halo == .off ? "after each focus change." : "with each halo.")
    }

    var body: some View {
        SettingsGroup("Focus effects", aside: "All modes") {
            SettingsRow("Show focus effects", caption: Self.caption) {
                Toggle("Show focus effects", isOn: $effects.isEnabled)
                    .labelsHidden().toggleStyle(.switch)
            }
            preview
            Group {
                // The color comes first, next to the preview, because effects share it.
                if halo != .off || effects.border != .off {
                    SettingsRow("Color", caption: "Used by the halo and the border.") {
                        HStack(spacing: SettingsSpacing.s2) {
                            ForEach(FocusEffectColor.allCases, id: \.self) { color in
                                FocusColorSwatch(color: color, isSelected: effects.color == color) { effects.color = color }
                            }
                        }
                    }
                }
                SettingsRow("Halo", caption: Self.haloCaption(halo), controlAlignment: .top) {
                    choices("Halo", $halo, FocusHaloMode.allCases, Self.haloTitle)
                }
                VStack(spacing: 0) {
                    SettingsRow("Border", caption: Self.borderCaption, controlAlignment: .top) {
                        choices("Border", $effects.border, FocusBorderWidth.allCases, \.title)
                    }
                    if effects.border != .off {
                        SettingsRow("Border style") {
                            choices("Border style", $effects.borderStyle, FocusBorderStyle.allCases, \.title)
                        }
                        .padding(.leading, Self.detailInset)
                    }
                }
                VStack(spacing: 0) {
                    SettingsRow("Dim other windows", caption: Self.dimmingCaption, controlAlignment: .top) {
                        choices("Dim other windows", $effects.dimming, FocusDimming.allCases, \.title)
                    }
                    if effects.dimming != .off {
                        SettingsRow("Keep dimmed", caption: Self.durationCaption(effects, halo: halo), controlAlignment: .top) {
                            choices("Keep dimmed", $effects.dimsBriefly, [true, false], \.dimmingDuration)
                        }
                        .padding(.leading, Self.detailInset)
                        SettingsRow("Dim other displays", caption: "Off: only the display with the focused window gets darker.") {
                            Toggle("Dim other displays", isOn: $effects.dimsOtherDisplays)
                                .labelsHidden().toggleStyle(.switch)
                        }
                        .padding(.leading, Self.detailInset)
                    }
                }
            }
            .disabled(!effects.isEnabled)
            .opacity(effects.isEnabled ? 1 : 0.5)
        } footer: {
            GroupFooter(
                help: "Effects do not show around BetterTile's own windows or in full screen.",
                isAtDefault: halo == Self.defaultHalo && effects == FocusEffects()
            ) {
                halo = Self.defaultHalo
                effects = FocusEffects()
            }
        }
    }

    /// The same place in the group as the divider's stage, with concentric corners.
    private var preview: some View {
        FocusEffectsPreview(effects: effects, showsHalo: halo != .off)
            .padding(.horizontal, SettingsRadius.group - SettingsRadius.tile)
            .padding(.vertical, SettingsSpacing.s2)
    }

    private func choices<Value: Hashable>(
        _ title: String, _ selection: Binding<Value>, _ values: [Value], _ name: @escaping (Value) -> String
    ) -> some View {
        Picker(title, selection: selection) {
            ForEach(values, id: \.self) { Text(name($0)).tag($0) }
        }
        .settingsSegmented()
    }
}

private extension Bool {
    var dimmingDuration: String { self ? "Briefly" : "Always" }
}

/// One round color choice. The accent color is the split one.
private struct FocusColorSwatch: View {
    let color: FocusEffectColor
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color == .accent
                    ? AnyShapeStyle(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
                    : AnyShapeStyle(Color(nsColor: color.nsColor)))
                .frame(width: 18, height: 18)
                .overlay { Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
                .overlay {
                    if isSelected { Circle().fill(.white).frame(width: 6, height: 6).shadow(color: .black.opacity(0.3), radius: 0.5) }
                }
                .padding(2)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(color.title)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A small desktop with the chosen effects on its middle window. It never
/// draws on the real screen.
struct FocusEffectsPreview: View {
    let effects: FocusEffects
    let showsHalo: Bool

    static let height: CGFloat = 132
    private static let radius: CGFloat = 9

    var body: some View {
        ZStack {
            LinearGradient(colors: [SettingsColor.snapScreenTop, SettingsColor.snapScreenBottom],
                           startPoint: .top, endPoint: .bottom)
            HStack(spacing: 150) {
                window.frame(width: 170, height: 84)
                window.frame(width: 170, height: 84)
            }
            Color.black.opacity(effects.dims ? effects.dimming.opacity : 0)
            window
                .shadow(color: .black.opacity(0.25), radius: 7, y: 3)
                .background { light }
                .overlay { border }
                .frame(width: 190, height: 92)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .clipShape(.settings(SettingsRadius.tile))
        .animation(.easeOut(duration: 0.15), value: effects)
        .animation(.easeOut(duration: 0.15), value: showsHalo)
        .accessibilityHidden(true)
    }

    private var tint: Color { Color(nsColor: effects.color.nsColor) }

    private var window: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach([SettingsColor.red, SettingsColor.yellow, SettingsColor.green], id: \.self) { color in
                    Circle().fill(color).frame(width: 6, height: 6)
                }
                Spacer()
            }
            .padding(7)
            Spacer(minLength: 0)
        }
        .background(Color(nsColor: .windowBackgroundColor), in: shape(0))
    }

    private func shape(_ outset: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.radius + outset, style: .continuous)
    }

    @ViewBuilder private var light: some View {
        if effects.isEnabled, showsHalo {
            shape(3).fill(tint.opacity(0.55)).padding(-3).blur(radius: 10)
        }
    }

    @ViewBuilder private var border: some View {
        // The small windows get a border in the same proportion.
        let width = effects.border.points * 0.75
        if effects.showsBorder {
            switch effects.borderStyle {
            case .solid:
                shape(width).strokeBorder(tint, lineWidth: width).padding(-width)
            case .gradient:
                shape(width).strokeBorder(
                    LinearGradient(colors: [tint, Color(nsColor: effects.color.gradientPartner), tint],
                                   startPoint: .bottomLeading, endPoint: .topTrailing), lineWidth: width
                ).padding(-width)
            case .glow:
                shape(width / 2).strokeBorder(tint, lineWidth: max(1.25, width / 2)).padding(-width / 2)
                    .shadow(color: tint.opacity(0.9), radius: 2 + width)
            }
        }
    }
}
