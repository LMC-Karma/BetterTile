// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

// Design tokens and shared building blocks for the Settings window.
// Shared Settings window style values.

/// Corner radii. Nested shapes are concentric: inner radius = outer radius - inset.
/// Draw every rounded shape with `.continuous` corners through `RoundedRectangle.settings(_:)`.
///
/// The family steps down from a 26 pt root: 26 -8-> 18 -6-> 12 -4-> 8 -4-> 4, plus the capsule.
/// The root is the approved design's window corner. macOS draws the real Settings window corner
/// itself and has no public API that reports it; this window has no toolbar, so its system corner
/// can be smaller than 26. Every other step is derived from the root, never measured.
enum SettingsRadius {
    /// The root of the family: the design's window corner. Nothing draws the window with it.
    static let window: CGFloat = 26
    /// Group, status card, notice, preview stage, popover, sheet, and inspector.
    static let group: CGFloat = window - 8
    /// Sidebar and list selection pill, picture tile, menu item, and a notice inside a group.
    static let tile: CGFloat = group - 6
    /// Thumbnail, keycap, and a window on a preview stage.
    static let thumbnail: CGFloat = tile - 4
    /// Pane in a thumbnail, checkbox, and a coloured sidebar tile.
    static let pane: CGFloat = thumbnail - 4
    // Every control, chip, pill, and switch uses `Capsule`. Circles are only for dots and grips.

    // Page radii from before the revamp. Pages keep them until they move to the family above.
    /// Group, card, sheet, popover, menu, and a notice at the top of a page.
    static let panel: CGFloat = 12
    /// Preview stage, picture-choice thumbnail, and a notice inside a group.
    static let inner: CGFloat = 8
    /// Button, pop-up, field, segmented control, and stepper.
    static let control: CGFloat = 6
    /// Sidebar icon tile, pane tile in a miniature preview, keycap, and activation band.
    static let mini: CGFloat = OverlayCornerRadius.mini
}

/// Spacing on a 4 pt grid. The names follow the steps in `_shared.css`.
enum SettingsSpacing {
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 20
    static let s6: CGFloat = 24
    static let s8: CGFloat = 32
}

enum SettingsMetrics {
    /// The minimum height of a row in a group.
    static let rowMinHeight: CGFloat = 44
    /// The minimum height of a compact list row, such as a checkbox in a long catalogue. Pages keep it
    /// until their own lane restyles the list.
    static let listRowMinHeight: CGFloat = 36
    /// Today's row height, kept by hand-built rows on pages that have not moved to the 44 pt row yet:
    /// the Saved Layouts header, editor inspector and display binding card (P6). Each page lane replaces
    /// it with `rowMinHeight`.
    static let unrestyledRowMinHeight: CGFloat = 36
    /// Today's space above and below a row's text, kept with `unrestyledRowMinHeight`.
    static let unrestyledRowVerticalPadding: CGFloat = 6
    /// The leading and trailing inset of a row, a separator, and help text.
    static let rowInset: CGFloat = 16
    /// The space above and below a row's text.
    static let rowVerticalPadding: CGFloat = 9
    /// The space above and below a block in a group: a title and caption over wide content, such as
    /// Starting layout or Try a divider.
    static let blockTopPadding: CGFloat = 12
    static let blockBottomPadding: CGFloat = 14
    /// The inset of a group title, its aside, and the footer button from the group's edges.
    static let groupEdgeInset: CGFloat = 6
    /// The height of a regular control: field, button, segmented control.
    static let controlHeight: CGFloat = 28
    /// The text width inside a number field.
    static let numberFieldWidth: CGFloat = 38
    /// The track width of a slider.
    static let sliderWidth: CGFloat = 170
    /// The minimum width of a slider's trailing value.
    static let sliderValueWidth: CGFloat = 40
    /// The smallest icon choice.
    static let iconChoiceMinWidth: CGFloat = 72
    static let iconChoiceHeight: CGFloat = 62
    /// The solid state symbol of a notice.
    static let noticeSymbol: CGFloat = 22
    /// The status card icon: a symbol of this size in a 15 pt box.
    static let statusSymbol: CGFloat = 11
    static let statusIconBox: CGFloat = 15
    /// Letter spacing of an overline (0.06 em at 10 pt) and of a status card label (0.05 em at 11 pt).
    static let overlineTracking: CGFloat = 0.6
    static let statusOverlineTracking: CGFloat = 0.55
    static let sidebarTile: CGFloat = 20
    /// The box that holds a sidebar glyph.
    static let sidebarGlyph: CGFloat = 20
    /// The height of a sidebar row and of its selection pill.
    static let sidebarRowHeight: CGFloat = 32
    /// The height of the back and forward capsule in the page header.
    static let historyCapsuleHeight: CGFloat = 32
    /// The width of each button in the back and forward capsule.
    static let historyButtonWidth: CGFloat = 34
}

/// Type roles. Sizes are the SF Pro sizes used by macOS settings.
enum SettingsFont {
    /// Page title in the page header.
    static let pageTitle = Font.system(size: 20, weight: .bold)
    /// Page subtitle under the page title.
    static let pageSubtitle = Font.system(size: 12)
    /// Sheet title.
    static let sheetTitle = Font.system(size: 18, weight: .bold)
    /// Item title, for example the selected layout or a rule's app.
    static let itemTitle = Font.system(size: 15, weight: .semibold)
    /// Control label and list row.
    static let control = Font.system(size: 12)
    /// Sidebar row label.
    static let sidebarRow = Font.system(size: 13)
    /// Sidebar section heading.
    static let sidebarHeading = Font.system(size: 11, weight: .semibold)
    /// Count or version text in the sidebar.
    static let sidebarDetail = Font.system(size: 11, weight: .medium)
    /// Sheet and page title from before the revamp. Sheets keep it until they move to `sheetTitle`.
    static let title = Font.system(size: 22, weight: .semibold)
    /// Section header and emphasized row label.
    static let headline = Font.system(size: 13, weight: .semibold)
    /// Row label, value, and button.
    static let body = Font.system(size: 13)
    /// Caption and help text under a row or group.
    static let caption = Font.system(size: 11)
    /// Overline: a small uppercase label above a block, such as "Proportions".
    static let overline = Font.system(size: 10, weight: .bold)
    /// The coloured label on a status card.
    static let statusOverline = Font.system(size: 11, weight: .bold)
    /// Slider end labels.
    static let small = Font.system(size: 10)
    /// Status value or detail title: the large value in a status card, or the title of a detail pane.
    static let statusValue = Font.system(size: 15, weight: .semibold)
}

/// Settings colors. System colors are used where macOS has one, so Increase Contrast and the
/// user's accent color apply. The rest use fixed design values, with stronger high-contrast variants.
enum SettingsColor {
    static let group = Color(light: srgb(0xFFFFFF), dark: srgb(0xFFFFFF, 0.045))
    static let groupBorder = Color(
        light: srgb(0x000000, 0.06), dark: srgb(0xFFFFFF, 0.07),
        highContrastLight: srgb(0x000000, 0.35), highContrastDark: srgb(0xFFFFFF, 0.4)
    )
    /// Control fill, tile fill, and picture-choice thumbnail background.
    static let fill = Color(nsColor: .tertiarySystemFill)
    static let fillStrong = Color(nsColor: .secondarySystemFill)
    static let separator = Color(nsColor: .separatorColor)
    static let controlBackground = Color(light: srgb(0xFFFFFF), dark: srgb(0xFFFFFF, 0.1))
    static let controlBorder = Color(
        light: srgb(0x000000, 0.12), dark: srgb(0xFFFFFF, 0.1),
        highContrastLight: srgb(0x000000, 0.45), highContrastDark: srgb(0xFFFFFF, 0.45)
    )

    // Tile and status colors.
    static let blue = Color(nsColor: .systemBlue)
    static let green = Color(nsColor: .systemGreen)
    static let orange = Color(nsColor: .systemOrange)
    static let red = Color(nsColor: .systemRed)
    static let purple = Color(nsColor: .systemPurple)
    static let teal = Color(nsColor: .systemTeal)
    static let pink = Color(nsColor: .systemPink)
    static let indigo = Color(nsColor: .systemIndigo)
    static let gray = Color(nsColor: .systemGray)
    static let yellow = Color(nsColor: .systemYellow)

    // The small screens in the Activation area pictures.
    static let snapScreenTop = Color(light: srgb(0xDFE4EC), dark: srgb(0x3A4250))
    static let snapScreenBottom = Color(light: srgb(0xC9D0DB), dark: srgb(0x2B2F38))
    static let snapScreenMenuBar = Color(light: srgb(0xFFFFFF, 0.6), dark: srgb(0xFFFFFF, 0.16))
    static let snapZoneLine = Color(light: srgb(0x000000, 0.42), dark: srgb(0xFFFFFF, 0.4))
    static let snapZoneFill = Color(light: srgb(0x000000, 0.16), dark: srgb(0xFFFFFF, 0.14))

    /// The tinted accent background of an information notice. It follows the user's accent color.
    static let accentSoft = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor.controlAccentColor.withAlphaComponent(appearance.isDark ? 0.2 : 0.12)
    })

    // Text roles. Text 2 is the lowest level for readable text; Text 3 is only for disabled content.
    static let text1 = Color(
        light: srgb(0x000000, 0.88), dark: srgb(0xFFFFFF, 0.94),
        highContrastLight: srgb(0x000000), highContrastDark: srgb(0xFFFFFF)
    )
    static let text2 = Color(
        light: srgb(0x000000, 0.64), dark: srgb(0xFFFFFF, 0.72),
        highContrastLight: srgb(0x000000, 0.8), highContrastDark: srgb(0xFFFFFF, 0.86)
    )
    static let text3 = Color(light: srgb(0x000000, 0.44), dark: srgb(0xFFFFFF, 0.48))

    // State roles. Accent marks on, chosen, and the one primary button. Green, orange, and red mark
    // only good, attention, and problem. Page colours (above) appear only on sidebar glyphs.
    static let good = green
    static let attention = orange
    static let problem = red

    // Materials. Each layer has a translucent value and an opaque value for Reduce Transparency.
    /// The dense content layer, drawn over a behind-window blur.
    static let content = Color(light: srgb(0xF6F7F9, 0.96), dark: srgb(0x1E1F22, 0.95))
    /// The content layer with Reduce Transparency on. The scroll edge fades from this colour.
    static let contentOpaque = Color(light: srgb(0xF5F6F8), dark: srgb(0x1D1E21))
    /// The sidebar with Reduce Transparency on.
    static let sidebarOpaque = Color(light: srgb(0xE7E9EC), dark: srgb(0x25272A))
    /// A group on the content layer: a quiet fill, never glass on glass.
    static let groupFill = Color(light: srgb(0xFFFFFF), dark: srgb(0xFFFFFF, 0.055))
    static let groupFillOpaque = Color(light: srgb(0xFFFFFF), dark: srgb(0x28292D))
    /// An unselected picture tile or zone card.
    static let neutralChoice = Color(light: srgb(0x000000, 0.045), dark: srgb(0xFFFFFF, 0.07))
    /// An unselected choice under the pointer.
    static let neutralChoiceHover = Color(light: srgb(0x000000, 0.075), dark: srgb(0xFFFFFF, 0.11))
    /// A well: the recessed background of a text or number field.
    static let well = Color(light: srgb(0x000000, 0.05), dark: srgb(0x000000, 0.26))
    /// Floating glass: the selected sidebar row and the back and forward capsule.
    static let floatingGlass = Color(light: srgb(0xFFFFFF, 0.78), dark: srgb(0xFFFFFF, 0.13))
    static let floatingGlassOpaque = Color(light: srgb(0xFFFFFF), dark: srgb(0x3A3C41))
    /// The shadow under floating glass.
    static let floatingShadow = Color(light: srgb(0x000000, 0.1), dark: srgb(0x000000, 0.24))
    /// The hairline that replaces the lit rim when Reduce Transparency is on.
    static let rimHairline = Color(
        light: srgb(0x000000, 0.13), dark: srgb(0xFFFFFF, 0.14),
        highContrastLight: srgb(0x000000, 0.45), highContrastDark: srgb(0xFFFFFF, 0.5)
    )
    /// The four stops of the lit rim, top-left to bottom-right.
    static let rimStops: (light: [Color], dark: [Color]) = (
        light: [Color(nsColor: srgb(0xFFFFFF)), Color(nsColor: srgb(0xFFFFFF, 0.6)), Color(nsColor: srgb(0xFFFFFF, 0.4)), Color(nsColor: srgb(0xFFFFFF, 0.85))],
        dark: [Color(nsColor: srgb(0xFFFFFF, 0.36)), Color(nsColor: srgb(0xFFFFFF, 0.09)), Color(nsColor: srgb(0xFFFFFF, 0.05)), Color(nsColor: srgb(0xFFFFFF, 0.2))]
    )

    private static func srgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

private extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    var isHighContrast: Bool {
        let match = bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        return match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
    }
}

private extension Color {
    init(light: NSColor, dark: NSColor, highContrastLight: NSColor? = nil, highContrastDark: NSColor? = nil) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            if appearance.isHighContrast {
                appearance.isDark ? highContrastDark ?? dark : highContrastLight ?? light
            } else {
                appearance.isDark ? dark : light
            }
        })
    }
}

// MARK: - Materials

/// The dense content layer behind every page: a near-opaque tint over a behind-window blur, or one
/// opaque colour when Reduce Transparency is on.
struct SettingsContentBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            SettingsColor.contentOpaque
        } else {
            ZStack {
                BehindWindowBlur()
                SettingsColor.content
            }
        }
    }
}

/// A behind-window blur that follows the window's active state.
private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .windowBackground
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The lit rim: a 1 pt gradient edge, light at the top left. With Reduce Transparency on, a flat hairline.
struct SettingsRim<S: InsettableShape>: View {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if reduceTransparency {
            shape.strokeBorder(SettingsColor.rimHairline, lineWidth: 1)
        } else {
            let stops = colorScheme == .dark ? SettingsColor.rimStops.dark : SettingsColor.rimStops.light
            shape.strokeBorder(
                LinearGradient(stops: zip(stops, [0, 0.28, 0.66, 1]).map { Gradient.Stop(color: $0, location: $1) },
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1
            )
        }
    }
}

/// Floating glass: a light fill, a lit rim, and a soft shadow. With Reduce Transparency on, the
/// fill is opaque and a hairline replaces the rim.
struct SettingsFloatingGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// The glass fill: translucent, or opaque with Reduce Transparency on.
    nonisolated static func fill(reduceTransparency: Bool) -> Color {
        reduceTransparency ? SettingsColor.floatingGlassOpaque : SettingsColor.floatingGlass
    }

    func body(content: Content) -> some View {
        content
            .background {
                shape
                    .fill(Self.fill(reduceTransparency: reduceTransparency))
                    .shadow(color: SettingsColor.floatingShadow, radius: 4, y: 2)
            }
            .overlay { SettingsRim(shape: shape) }
    }
}

/// A group surface: the quiet group fill with a lit rim. In light appearance a faint hairline shadow
/// separates the white card from the content layer. Group, status card, and inspector use it.
struct SettingsGroupSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background {
                shape
                    .fill(reduceTransparency ? SettingsColor.groupFillOpaque : SettingsColor.groupFill)
                    .shadow(color: colorScheme == .dark ? .clear : SettingsColor.groupBorder, radius: 1, y: 0.5)
            }
            .overlay { SettingsRim(shape: shape) }
    }
}

extension View {
    /// Draws this view on floating glass in `shape`.
    func settingsFloatingGlass<S: InsettableShape>(_ shape: S) -> some View {
        modifier(SettingsFloatingGlass(shape: shape))
    }

    /// Draws this view on a group surface in `shape`.
    func settingsGroupSurface<S: InsettableShape>(_ shape: S) -> some View {
        modifier(SettingsGroupSurface(shape: shape))
    }
}

extension Shape where Self == RoundedRectangle {
    /// A rounded rectangle with continuous corners, the only corner style in Settings.
    static func settings(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}

/// How tall a `SettingsRow` is. Restyled pages use `standard`. A page that has not moved to the 44 pt row
/// yet sets `unrestyled` on its rows until its own lane restyles it.
enum SettingsRowDensity: Sendable {
    case standard
    case unrestyled

    var minHeight: CGFloat {
        switch self {
        case .standard: SettingsMetrics.rowMinHeight
        case .unrestyled: SettingsMetrics.unrestyledRowMinHeight
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .standard: SettingsMetrics.rowVerticalPadding
        case .unrestyled: SettingsMetrics.unrestyledRowVerticalPadding
        }
    }
}

/// Records the title and density of each `SettingsRow` that appears inside the view it is set on, through
/// the `settingsRowProbe` environment value. A test sets its own probe on the view it hosts, so rows in
/// other tests never reach it. The class exists in every build; only builds with `BETTERTILE_TEST_HOOKS`
/// (debug package builds, which the tests use) record into it.
@MainActor final class SettingsRowProbe {
    private(set) var densities: [String: Set<SettingsRowDensity>] = [:]

    func record(_ title: String, _ density: SettingsRowDensity) {
        densities[title, default: []].insert(density)
    }
}

/// Records the frame, in window coordinates, of each view marked with `settingsFrameProbe(_:)` inside the
/// view it is set on, through the `settingsFrameProbe` environment value. Like `SettingsRowProbe`, only
/// builds with `BETTERTILE_TEST_HOOKS` record into it.
@MainActor final class SettingsFrameProbe {
    private(set) var frames: [String: CGRect] = [:]

    func record(_ name: String, _ frame: CGRect) {
        frames[name] = frame
    }
}

private struct SettingsFrameProbeRecorder: ViewModifier {
    let name: String
    @Environment(\.settingsFrameProbe) private var probe

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe?.record(name, $0) }
    }
}

extension View {
    /// Lets a test's `SettingsFrameProbe` find this view's frame by `name`. It does nothing outside tests.
    func settingsFrameProbe(_ name: String) -> some View {
#if BETTERTILE_TEST_HOOKS
        modifier(SettingsFrameProbeRecorder(name: name))
#else
        self
#endif
    }
}

private struct SettingsRowProbeRecorder: ViewModifier {
    let title: String
    let density: SettingsRowDensity
    @Environment(\.settingsRowProbe) private var probe

    func body(content: Content) -> some View {
        content.onAppear { probe?.record(title, density) }
    }
}

private extension View {
    func settingsRowTestHook(_ title: String, _ density: SettingsRowDensity) -> some View {
#if BETTERTILE_TEST_HOOKS
        modifier(SettingsRowProbeRecorder(title: title, density: density))
#else
        self
#endif
    }
}

extension EnvironmentValues {
    /// The height of every `SettingsRow` inside this view.
    @Entry var settingsRowDensity = SettingsRowDensity.standard
    /// A test's probe for the rows inside this view. Nil outside tests.
    @Entry var settingsRowProbe: SettingsRowProbe? = nil
    /// A test's probe for named view frames inside this view. Nil outside tests.
    @Entry var settingsFrameProbe: SettingsFrameProbe? = nil
    /// A fill drawn on a status card between its surface and its text, such as the hover fill of a card
    /// that opens a page. Nil draws none.
    @Entry var statusCardHighlight: Color? = nil
    /// True for content inside a `SettingsGroup`. A nested notice uses the tile radius.
    @Entry var settingsInsideGroup = false
    /// The Settings shell's page history. A page header shows the back and forward capsule when set.
    @Entry var settingsNavigator: SettingsNavigator? = nil
}

// MARK: - Page structure

/// The title and subtitle at the top of a settings page. Inside the Settings shell, the back and
/// forward capsule sits before them, centred on the title baseline.
struct SettingsPageHeader: View {
    /// The space above the page header, from the top of the window. The header sits in the
    /// title-bar band, so the title's capitals start about 14 pt from the top.
    static let topInset: CGFloat = 10
    /// The space under the header before the page content.
    static let bottomInset: CGFloat = 0
    /// The height of the band at the top of the page column that moves the window when dragged.
    static let bandHeight: CGFloat = 52

    let title: String
    let subtitle: String
    @Environment(\.settingsNavigator) private var navigator

    init(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
    }

    init(destination: SettingsDestination) {
        self.init(title: destination.rawValue, subtitle: destination.subtitle)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SettingsSpacing.s3) {
            if let navigator {
                SettingsHistoryCapsule(navigator: navigator)
                    // The capsule's centre meets the title baseline, which sits close to the
                    // middle of the two text lines.
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(SettingsFont.pageTitle)
                Text(subtitle)
                    .font(SettingsFont.pageSubtitle)
                    .foregroundStyle(SettingsColor.text2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            // The title sits in the title-bar band, so it moves the window as a title bar does.
            // The back and forward capsule stays outside this area.
            .modifier(SettingsWindowDragArea())
        }
    }
}

/// The back and forward buttons before the page title, on one floating glass capsule.
struct SettingsHistoryCapsule: View {
    let navigator: SettingsNavigator

    var body: some View {
        HStack(spacing: 0) {
            button("Back", symbol: "chevron.left", enabled: navigator.history.canGoBack, action: navigator.goBack)
            Rectangle()
                .fill(SettingsColor.separator)
                .frame(width: 1, height: 14)
                .accessibilityHidden(true)
            button("Forward", symbol: "chevron.right", enabled: navigator.history.canGoForward, action: navigator.goForward)
        }
        .frame(height: SettingsMetrics.historyCapsuleHeight)
        .settingsFloatingGlass(Capsule())
        // The first click on an inactive window only activates it; it never also goes back.
        .allowsWindowActivationEvents(false)
    }

    private func button(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: SettingsMetrics.historyButtonWidth, height: SettingsMetrics.historyCapsuleHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? SettingsColor.text1 : SettingsColor.text3)
        .disabled(!enabled)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// A short fade from the content layer along the top of a scrolling page. Content scrolled up to
/// the page header softens into it instead of being cut flat. At rest every page's first content sits
/// below the fade.
struct SettingsScrollEdgeFade: ViewModifier {
    static let height: CGFloat = 12

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            LinearGradient(colors: [SettingsColor.contentOpaque, SettingsColor.contentOpaque.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: Self.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// An inset group: an optional header, rows separated by inset hairlines, and an optional footer.
/// The card is a quiet fill on the content layer with the group radius (18 pt), never glass on glass.
struct SettingsGroup<Content: View, Footer: View>: View {
    private let title: String?
    private let aside: String?
    private let header: AnyView?
    private let content: Content
    private let footer: Footer

    init(
        _ title: String? = nil,
        aside: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.aside = aside
        header = nil
        self.content = content()
        self.footer = footer()
    }

    /// A group whose header holds controls, such as Window Layout's "Show settings for" switch. The header
    /// sits on the same inset as a title; it lays out its own title and controls.
    init<Header: View>(
        @ViewBuilder header: () -> Header,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        title = nil
        aside = nil
        self.header = AnyView(header())
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            if let header {
                header
                    .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            } else if let title {
                HStack(alignment: .firstTextBaseline, spacing: SettingsSpacing.s3) {
                    Text(title)
                        .font(SettingsFont.headline)
                        .foregroundStyle(SettingsColor.text1)
                        .accessibilityAddTraits(.isHeader)
                    if let aside {
                        Spacer(minLength: SettingsSpacing.s3)
                        Text(aside)
                            .font(SettingsFont.caption)
                            .foregroundStyle(SettingsColor.text2)
                    }
                }
                .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            }
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        VStack(alignment: .leading, spacing: 0) {
                            if index > 0 { SettingsSeparator() }
                            row
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.settingsInsideGroup, true)
            .clipShape(.settings(SettingsRadius.group))
            .settingsGroupSurface(RoundedRectangle.settings(SettingsRadius.group))
            footer
        }
    }
}

extension SettingsGroup where Footer == EmptyView {
    init(_ title: String? = nil, aside: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, aside: aside, content: content) { EmptyView() }
    }
}

/// The hairline between two rows, inset by the row inset (16 pt) on both sides.
struct SettingsSeparator: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(SettingsColor.separator)
            .frame(height: 1 / max(displayScale, 1))
            .padding(.horizontal, SettingsMetrics.rowInset)
            .accessibilityHidden(true)
    }
}

/// A label with an optional caption on the left and one control on the right.
/// VoiceOver names the control with the row title (the control's title element) and reads the caption as its hint.
/// A button keeps its own label.
///
/// The control is centred on the label by default. A row whose caption grows with the chosen value, such as
/// Result pills, sets `controlAlignment: .top` and passes that text as `valueCaption`: the control then stays
/// level with the title while the text under it changes.
struct SettingsRow<Control: View>: View {
    private let title: String
    private let caption: Text?
    private let valueCaption: String?
    private let hint: String?
    private let controlAlignment: VerticalAlignment
    private let control: Control
    @Namespace private var accessibilityNamespace
    @Environment(\.settingsRowDensity) private var density

    /// - Parameters:
    ///   - valueCaption: A second caption line about the current value. Nil shows nothing.
    ///   - controlAlignment: `.center` (default) or `.top` for a row whose text grows.
    init(
        _ title: String,
        caption: String? = nil,
        valueCaption: String? = nil,
        controlAlignment: VerticalAlignment = .center,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.caption = caption.map { Text($0) }
        self.valueCaption = valueCaption
        let hint = [caption, valueCaption].compactMap { $0 }.joined(separator: " ")
        self.hint = hint.isEmpty ? nil : hint
        self.controlAlignment = controlAlignment
        self.control = control()
    }

    /// A caption with styled parts, such as an inline symbol. `hint` is the plain text that
    /// assistive technology reads instead, so a decorative symbol never reaches the hint.
    init(
        _ title: String,
        caption: Text,
        hint: String,
        controlAlignment: VerticalAlignment = .center,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.caption = caption
        valueCaption = nil
        self.hint = hint
        self.controlAlignment = controlAlignment
        self.control = control()
    }

    var body: some View {
        HStack(alignment: controlAlignment, spacing: SettingsSpacing.s4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(SettingsFont.body)
                    .foregroundStyle(SettingsColor.text1)
                    .accessibilityLabeledPair(role: .label, id: "title", in: accessibilityNamespace)
                if let caption {
                    caption
                        .font(SettingsFont.caption)
                        .foregroundStyle(SettingsColor.text2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let valueCaption {
                    Text(valueCaption)
                        .font(SettingsFont.caption)
                        .foregroundStyle(SettingsColor.text2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
                .accessibilityLabeledPair(role: .content, id: "title", in: accessibilityNamespace)
                .accessibilityHint(hint.map { Text($0) } ?? Text(verbatim: ""))
        }
        .padding(.vertical, density.verticalPadding)
        .padding(.horizontal, SettingsMetrics.rowInset)
        .frame(minHeight: density.minHeight)
        .accessibilityElement(children: .contain)
        .settingsRowTestHook(title, density)
    }
}

/// Help text under a row or group. It is always left aligned, on the row inset.
struct HelpText: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(SettingsFont.caption)
            .foregroundStyle(SettingsColor.text2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.rowInset)
    }
}

/// The row under a group: help text on the left, a small capsule Reset to Default on the right.
struct GroupFooter: View {
    private let help: String?
    private let isAtDefault: Bool
    private let reset: (() -> Void)?

    /// - Parameters:
    ///   - help: Text under the group. Nil shows only the button.
    ///   - isAtDefault: Disables Reset to Default when the group already has its default values.
    ///   - reset: Nil hides the button.
    init(help: String? = nil, isAtDefault: Bool = false, reset: (() -> Void)? = nil) {
        self.help = help
        self.isAtDefault = isAtDefault
        self.reset = reset
    }

    var body: some View {
        HStack(alignment: .top, spacing: SettingsSpacing.s4) {
            if let help {
                HelpText(help)
            } else {
                Spacer(minLength: 0)
            }
            if let reset {
                Button("Reset to Default", action: reset)
                    .controlSize(.small)
                    .buttonBorderShape(.capsule)
                    .disabled(isAtDefault)
                    .fixedSize()
                    .padding(.trailing, SettingsMetrics.groupEdgeInset)
            }
        }
    }
}

/// A small uppercase label above a block of content, for example "Proportions".
struct SettingsOverline: View {
    private let text: String
    private let tint: Color?

    /// - Parameter tint: Nil uses Text 2. A status card passes its own colour.
    init(_ text: String, tint: Color? = nil) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        Text(text)
            .textCase(.uppercase)
            .font(SettingsFont.overline)
            .tracking(SettingsMetrics.overlineTracking)
            .foregroundStyle(tint ?? SettingsColor.text2)
    }
}

// MARK: - Choices and values

/// The two selection treatments in Settings. There are no others.
enum SettingsSelection: CaseIterable {
    /// Sidebar, list rows, and wheel group contents: the selected row floats as a glass pill with a lit rim.
    /// Unselected rows have no fill.
    case navigation
    /// Picture tiles, icon tiles, layout cards, zone cards, and wheel slots: unselected choices sit on the
    /// neutral fill; the chosen one gets the soft accent fill and a 1.5 pt accent ring.
    case choice

    /// The width of the accent ring around a chosen choice.
    static let choiceRingWidth: CGFloat = 1.5

    /// The fill drawn behind an item. Nil for an unselected navigation row. A selected navigation row is
    /// floating glass, so its fill follows Reduce Transparency. A choice under the pointer gets the hover
    /// fill until it is chosen.
    func fill(isSelected: Bool, isHovered: Bool = false, reduceTransparency: Bool = false) -> Color? {
        switch (self, isSelected) {
        case (.navigation, false): nil
        case (.navigation, true): SettingsFloatingGlass<Rectangle>.fill(reduceTransparency: reduceTransparency)
        case (.choice, false): isHovered ? SettingsColor.neutralChoiceHover : SettingsColor.neutralChoice
        case (.choice, true): SettingsColor.accentSoft
        }
    }
}

/// Draws one of the two selection treatments behind `content`, in `shape`.
private struct SettingsSelectionSurface<S: InsettableShape>: ViewModifier {
    let treatment: SettingsSelection
    let isSelected: Bool
    let isHovered: Bool
    let shape: S

    func body(content: Content) -> some View {
        switch treatment {
        case .navigation:
            if isSelected {
                content.settingsFloatingGlass(shape)
            } else {
                content
            }
        case .choice:
            content
                .background(shape.fill(treatment.fill(isSelected: isSelected, isHovered: isHovered) ?? .clear))
                .overlay {
                    if isSelected {
                        shape.strokeBorder(Color.accentColor, lineWidth: SettingsSelection.choiceRingWidth)
                    }
                }
        }
    }
}

extension View {
    /// Draws `treatment` behind this view in `shape`: a glass pill for navigation, or the neutral fill and,
    /// when chosen, the soft accent fill and accent ring for a choice.
    func settingsSelection<S: InsettableShape>(
        _ treatment: SettingsSelection, isSelected: Bool, isHovered: Bool = false, in shape: S
    ) -> some View {
        modifier(SettingsSelectionSurface(treatment: treatment, isSelected: isSelected, isHovered: isHovered, shape: shape))
    }
}

/// The button style of a picture or icon tile: the choice treatment in the tile shape, with the hover
/// fill under the pointer. The button stays a native button, so a click, an Accessibility Press, and
/// Space with keyboard navigation all choose it.
struct SettingsChoiceButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChoiceBody(label: configuration.label, isSelected: isSelected)
    }

    private struct ChoiceBody: View {
        let label: Configuration.Label
        let isSelected: Bool
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle.settings(SettingsRadius.tile)
            label
                .settingsSelection(.choice, isSelected: isSelected, isHovered: isHovered, in: shape)
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}

/// Shared measurements of `PictureChoice`.
enum PictureChoiceMetrics {
    /// Space between the tile edge and its picture. The picture radius is the tile radius minus this inset.
    static let padding: CGFloat = 4
    /// Space under the caption, so the text clears the tile's rounded bottom corners.
    static let bottomPadding: CGFloat = 7
    /// The picture radius: tile (12) - padding (4) = thumbnail (8).
    static let pictureRadius: CGFloat = SettingsRadius.tile - padding
}

/// One choice in a set of picture choices. Picture choices replace sliders for a few discrete values.
/// The tile sits on the neutral fill; the chosen tile gets the soft accent fill and the accent ring.
/// The title, an optional detail line, and an optional badge sit left aligned under the picture.
struct PictureChoice<Thumbnail: View>: View {
    /// Columns for a grid of picture choices: at least 96 pt wide, 8 pt apart.
    static var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 96), spacing: SettingsSpacing.s2, alignment: .top)]
    }

    private let title: String
    private let detail: String?
    private let badge: String?
    private let isSelected: Bool
    private let thumbnailHeight: CGFloat?
    private let accessory: AnyView?
    private let action: () -> Void
    private let thumbnail: Thumbnail

    /// - Parameters:
    ///   - detail: A second line, for example "Thin · 4 pt" or "3 pt · 48 pt".
    ///   - badge: A short pill after the title, for example "Today".
    ///   - thumbnailHeight: A fixed picture height. Nil keeps the 16:10 picture.
    ///   - accessory: Extra badges after the title. They move under it when the line is too narrow.
    init(
        _ title: String,
        detail: String? = nil,
        badge: String? = nil,
        isSelected: Bool,
        thumbnailHeight: CGFloat? = nil,
        accessory: AnyView? = nil,
        action: @escaping () -> Void,
        @ViewBuilder thumbnail: () -> Thumbnail
    ) {
        self.title = title
        self.detail = detail
        self.badge = badge
        self.isSelected = isSelected
        self.thumbnailHeight = thumbnailHeight
        self.accessory = accessory
        self.action = action
        self.thumbnail = thumbnail()
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .modifier(ThumbnailSize(height: thumbnailHeight))
                    .overlay { thumbnail }
                    .background(SettingsColor.fill)
                    .clipShape(.settings(PictureChoiceMetrics.pictureRadius))
                VStack(alignment: .leading, spacing: 1) {
                    // The badge moves under the title when both do not fit on one line.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: SettingsSpacing.s1) { titleText; badgeView; accessory }
                        VStack(alignment: .leading, spacing: 2) {
                            titleText
                            if badge != nil || accessory != nil {
                                HStack(spacing: SettingsSpacing.s1) { badgeView; accessory }
                            }
                        }
                    }
                    if let detail {
                        Text(detail)
                            .font(SettingsFont.caption)
                            .foregroundStyle(SettingsColor.text2)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.horizontal, PictureChoiceMetrics.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding([.top, .horizontal], PictureChoiceMetrics.padding)
            .padding(.bottom, PictureChoiceMetrics.bottomPadding)
        }
        .buttonStyle(SettingsChoiceButtonStyle(isSelected: isSelected))
        // The label, value, and selection go on the native button element, which keeps its press action.
        .accessibilityLabel(title)
        .accessibilityValue([detail, badge].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var titleText: some View {
        Text(title)
            .font(SettingsFont.control)
            .fontWeight(isSelected ? .semibold : .medium)
            .foregroundStyle(SettingsColor.text1)
            .fixedSize()
    }

    @ViewBuilder private var badgeView: some View {
        if let badge {
            SettingsPill(badge)
        }
    }
}

/// The picture area of a `PictureChoice`: 16:10, or a fixed height at the full column width.
private struct ThumbnailSize: ViewModifier {
    let height: CGFloat?

    func body(content: Content) -> some View {
        if let height {
            content.frame(maxWidth: .infinity).frame(height: height)
        } else {
            content.aspectRatio(16 / 10, contentMode: .fit)
        }
    }
}

/// A compact choice: a monochrome glyph above a short label, for a few options that a small icon
/// explains, such as New window side. It uses the same choice treatment as `PictureChoice`.
struct IconChoice<Icon: View>: View {
    private let title: String
    private let isSelected: Bool
    private let action: () -> Void
    private let icon: Icon

    init(_ title: String, isSelected: Bool, action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.isSelected = isSelected
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                icon
                Text(title)
                    .font(SettingsFont.caption)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(isSelected ? Color.accentColor : SettingsColor.text2)
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .frame(minWidth: SettingsMetrics.iconChoiceMinWidth, minHeight: SettingsMetrics.iconChoiceHeight)
        }
        .buttonStyle(SettingsChoiceButtonStyle(isSelected: isSelected))
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A small status pill: switch-sized corners, caption text.
struct SettingsPill: View {
    private let text: String
    private let tint: Color?

    /// - Parameter tint: Nil draws a neutral pill.
    init(_ text: String, tint: Color? = nil) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        Text(text)
            .font(SettingsFont.caption.weight(.medium))
            .foregroundStyle(tint ?? .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(tint.map { $0.opacity(0.16) } ?? SettingsColor.fill, in: Capsule())
            .fixedSize()
    }
}

/// A slider for a continuous value, with optional end labels under it and the value at its right.
/// Use it only for truly continuous values; a few values become picture choices or a number field.
struct SettingsSlider: View {
    private let title: String
    @Binding private var value: Double
    private let range: ClosedRange<Double>
    private let step: Double?
    private let ends: (String, String)?
    private let width: CGFloat
    private let valueText: (Double) -> String
    private let onEditingChanged: (Bool) -> Void

    /// - Parameters:
    ///   - title: The accessibility name. The visible label belongs to the row.
    ///   - ends: Labels under the two ends of the track, for example ("Opaque", "Transparent").
    ///   - valueText: The trailing value, for example "50 %".
    init(
        _ title: String,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double? = nil,
        ends: (String, String)? = nil,
        width: CGFloat = SettingsMetrics.sliderWidth,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        valueText: @escaping (Double) -> String
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.ends = ends
        self.width = width
        self.onEditingChanged = onEditingChanged
        self.valueText = valueText
    }

    var body: some View {
        HStack(alignment: ends == nil ? .center : .top, spacing: 10) {
            VStack(spacing: 3) {
                Group {
                    if let step {
                        Slider(value: $value, in: range, step: step, onEditingChanged: onEditingChanged) { Text(title) }
                    } else {
                        Slider(value: $value, in: range, onEditingChanged: onEditingChanged) { Text(title) }
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                if let ends {
                    HStack {
                        Text(ends.0)
                        Spacer(minLength: SettingsSpacing.s2)
                        Text(ends.1)
                    }
                    .font(SettingsFont.small)
                    .foregroundStyle(SettingsColor.text2)
                    .lineLimit(1)
                    .accessibilityHidden(true)
                }
            }
            .frame(width: width)
            Text(valueText(value))
                .font(SettingsFont.control)
                .monospacedDigit()
                .foregroundStyle(SettingsColor.text1)
                .frame(minWidth: SettingsMetrics.sliderValueWidth, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// A number field with a stepper beside it. Typed and stepped values stay inside `range`.
/// The field is a capsule well; the unit sits inside it after the number.
struct SettingsNumberField: View {
    private let title: String
    @Binding private var value: Double
    private let range: ClosedRange<Double>
    private let step: Double
    private let unit: String
    private let fractionDigits: Int

    init(
        _ title: String,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double = 1,
        unit: String = "",
        fractionDigits: Int = 0
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.fractionDigits = fractionDigits
    }

    private var clampedValue: Binding<Double> {
        Binding(
            get: { value },
            set: { value = StepperRow.clamped($0, to: range) }
        )
    }

    @State private var edit = SettingsNumberFieldEdit()
    @FocusState private var isFocused: Bool

    /// The value as the field shows it.
    nonisolated static func text(for value: Double, fractionDigits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... fractionDigits)))
    }

    /// The result of committing typed text: the parsed number rounded to `fractionDigits` and clamped to
    /// `range`, and the text the field then shows. Text that is not a number keeps `current`.
    nonisolated static func commit(
        _ text: String, current: Double, in range: ClosedRange<Double>, fractionDigits: Int
    ) -> (value: Double, text: String) {
        var value = current
        if let parsed = try? Double(text.trimmingCharacters(in: .whitespaces), format: .number) {
            let scale = pow(10, Double(fractionDigits))
            value = StepperRow.clamped((parsed * scale).rounded() / scale, to: range)
        }
        return (value, Self.text(for: value, fractionDigits: fractionDigits))
    }

    /// Stores typed text. Nothing happens when the text was not edited since it was last shown or committed.
    private func commitText() {
        guard let committed = edit.commit(current: value, in: range, fractionDigits: fractionDigits) else { return }
        if committed != value { value = committed }
    }

    var body: some View {
        let spoken = StepperRow.spokenValue(value, unit: unit, fractionDigits: fractionDigits)
        HStack(spacing: 6) {
            HStack(spacing: SettingsSpacing.s1) {
                TextField(title, text: Binding(get: { edit.text }, set: { edit.type($0) }))
                    .focused($isFocused)
                    .onSubmit(commitText)
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .foregroundStyle(SettingsColor.text1)
                    .frame(width: SettingsMetrics.numberFieldWidth)
                if !unit.isEmpty {
                    Text(unit)
                        .foregroundStyle(SettingsColor.text2)
                        .accessibilityHidden(true)
                }
            }
            .font(SettingsFont.control)
            .padding(.horizontal, 10)
            .frame(height: SettingsMetrics.controlHeight)
            .background(SettingsColor.well, in: Capsule())
            .overlay(Capsule().strokeBorder(SettingsColor.controlBorder, lineWidth: 0.5))
            Stepper(title, value: clampedValue, in: range, step: step)
                .labelsHidden()
        }
        .fixedSize()
        .onAppear { edit.show(value, fractionDigits: fractionDigits) }
        // A stepper press or an outside change shows the new value. Typing does not change `value` until
        // the text is committed, so this never rewrites text being typed.
        .onChange(of: value) { _, newValue in edit.show(newValue, fractionDigits: fractionDigits) }
        .onChange(of: isFocused) { _, focused in if !focused { commitText() } }
        // The field and stepper are AppKit cells that ignore SwiftUI labels. VoiceOver gets one adjustable
        // element instead: "Pane gap, 5 points". Keyboard focus still reaches the field for typing.
        .accessibilityRepresentation {
            Slider(value: clampedValue, in: range, step: step) { Text(title) }
                .accessibilityValue(spoken)
        }
    }
}

/// The text in a `SettingsNumberField` and whether the person has edited it. Return and focus loss commit
/// only an edit, once: tabbing through the field keeps a stored value that the field shows rounded.
struct SettingsNumberFieldEdit: Equatable {
    private(set) var text = ""
    private(set) var isEdited = false

    /// The person typed `newText`.
    mutating func type(_ newText: String) {
        guard newText != text else { return }
        text = newText
        isEdited = true
    }

    /// Shows `value` and drops any pending edit.
    mutating func show(_ value: Double, fractionDigits: Int) {
        text = SettingsNumberField.text(for: value, fractionDigits: fractionDigits)
        isEdited = false
    }

    /// Commits the pending edit: returns the value to store and shows it. Returns nil when there is no edit.
    mutating func commit(current: Double, in range: ClosedRange<Double>, fractionDigits: Int) -> Double? {
        guard isEdited else { return nil }
        let result = SettingsNumberField.commit(text, current: current, in: range, fractionDigits: fractionDigits)
        // The text always shows the kept value, so a clamped or rejected entry does not stay on screen.
        text = result.text
        isEdited = false
        return result.value
    }
}

/// A row with a number field and a stepper. Typed and stepped values stay inside `range`.
struct StepperRow: View {
    private let title: String
    private let caption: String?
    @Binding private var value: Double
    private let range: ClosedRange<Double>
    private let step: Double
    private let unit: String
    private let fractionDigits: Int

    init(
        _ title: String,
        caption: String? = nil,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double = 1,
        unit: String = "",
        fractionDigits: Int = 0
    ) {
        self.title = title
        self.caption = caption
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.fractionDigits = fractionDigits
    }

    nonisolated static func clamped(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// The value as VoiceOver reads it, with the unit spelled out: "5 points".
    static func spokenValue(_ value: Double, unit: String, fractionDigits: Int = 0) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0 ... fractionDigits)))
        let word: String = switch unit {
        case "": ""
        case "pt": value == 1 ? "point" : "points"
        case "s": value == 1 ? "second" : "seconds"
        case "%": "percent"
        default: unit
        }
        return word.isEmpty ? number : "\(number) \(word)"
    }

    var body: some View {
        SettingsRow(title, caption: caption) {
            SettingsNumberField(title, value: $value, in: range, step: step, unit: unit, fractionDigits: fractionDigits)
        }
    }
}

extension View {
    /// The Settings segmented control: the native capsule segmented picker at its natural width, with the
    /// label hidden because the row names it.
    func settingsSegmented() -> some View {
        pickerStyle(.segmented).labelsHidden().fixedSize()
    }
}

// MARK: - Status

/// A tinted message with one main action and an optional plain secondary action, such as Dismiss.
/// A 22 pt solid symbol carries the state. It sits at the top of the page it affects, or directly
/// above the action it blocks. Standalone it uses the group radius; inside a group, the tile radius.
struct NoticeBanner: View {
    enum Kind {
        case info
        case warning
        case problem

        var symbol: String {
            switch self {
            case .info: "info.circle.fill"
            case .warning, .problem: "exclamationmark.circle.fill"
            }
        }

        var tint: Color {
            switch self {
            case .info: .accentColor
            case .warning: SettingsColor.attention
            case .problem: SettingsColor.problem
            }
        }

        var background: Color {
            switch self {
            case .info: SettingsColor.accentSoft
            case .warning: SettingsColor.attention.opacity(0.15)
            case .problem: SettingsColor.problem.opacity(0.13)
            }
        }
    }

    struct Action {
        let title: String
        /// The one primary button in a view. Use it only when the notice is the main task.
        var isPrimary = false
        let perform: () -> Void
    }

    /// The corner radius: group (18) on its own, tile (12) inside a `SettingsGroup`.
    static func cornerRadius(insideGroup: Bool) -> CGFloat {
        insideGroup ? SettingsRadius.tile : SettingsRadius.group
    }

    private let kind: Kind
    private let title: String
    private let message: String?
    private let action: Action?
    private let secondaryAction: Action?
    @Environment(\.settingsInsideGroup) private var insideGroup

    /// - Parameter secondaryAction: A plain button before the main action, for example "Dismiss" or "Not now".
    ///   Its `isPrimary` is ignored.
    init(_ kind: Kind, title: String, message: String? = nil, action: Action? = nil, secondaryAction: Action? = nil) {
        self.kind = kind
        self.title = title
        self.message = message
        self.action = action
        self.secondaryAction = secondaryAction
    }

    var body: some View {
        let shape = RoundedRectangle.settings(Self.cornerRadius(insideGroup: insideGroup))
        HStack(alignment: .center, spacing: SettingsSpacing.s3) {
            Image(systemName: kind.symbol)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, kind.tint)
                .font(.system(size: SettingsMetrics.noticeSymbol))
                .frame(width: SettingsMetrics.noticeSymbol, height: SettingsMetrics.noticeSymbol)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(SettingsFont.headline)
                    .foregroundStyle(SettingsColor.text1)
                if let message {
                    Text(message)
                        .font(SettingsFont.control)
                        .foregroundStyle(SettingsColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if action != nil || secondaryAction != nil {
                HStack(spacing: SettingsSpacing.s2) {
                    if let secondaryAction {
                        Button(secondaryAction.title, action: secondaryAction.perform)
                            .buttonStyle(.borderless)
                    }
                    if let action {
                        if action.isPrimary {
                            Button(action.title, action: action.perform)
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button(action.title, action: action.perform)
                        }
                    }
                }
                .buttonBorderShape(.capsule)
                .fixedSize()
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kind.background, in: shape)
        .overlay { SettingsRim(shape: shape) }
        .accessibilityElement(children: .contain)
    }
}

/// A summary card: an uppercase coloured label with its icon, a large value, and a caption of up to two lines.
/// The icon and label keep their own colour (Accessibility green, Default mode blue, Updates grey, Shortcuts
/// purple); the card itself is a group surface. Four cards fit in one row from about 900 pt; at narrower
/// widths use a 2 × 2 grid.
struct StatusCard: View {
    /// An SF Symbol, or a layout or mode icon.
    private enum Icon {
        case symbol(String)
        case glyph(LayoutGlyph)
    }

    private let title: String
    private let icon: Icon
    private let value: String
    private let caption: String?
    private let tint: Color
    private let valueTint: Color?
    @Environment(\.statusCardHighlight) private var highlight

    init(
        _ title: String,
        systemImage: String,
        value: String,
        caption: String? = nil,
        tint: Color,
        valueTint: Color? = nil
    ) {
        self.title = title
        self.icon = .symbol(systemImage)
        self.value = value
        self.caption = caption
        self.tint = tint
        self.valueTint = valueTint
    }

    /// A card whose icon is a layout or mode icon. It is drawn beside the overline at
    /// 1.265 times the overline's symbol size.
    init(
        _ title: String,
        glyph: LayoutGlyph,
        value: String,
        caption: String? = nil,
        tint: Color,
        valueTint: Color? = nil
    ) {
        self.title = title
        self.icon = .glyph(glyph)
        self.value = value
        self.caption = caption
        self.tint = tint
        self.valueTint = valueTint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Group {
                    switch icon {
                    case let .symbol(name):
                        Image(systemName: name)
                            .font(.system(size: SettingsMetrics.statusSymbol, weight: .semibold))
                    case let .glyph(glyph):
                        LayoutGlyphView(glyph, size: CGFloat(LayoutGlyph.canvasSize(besideSymbolSize: Double(SettingsMetrics.statusSymbol))))
                    }
                }
                .frame(width: SettingsMetrics.statusIconBox, height: SettingsMetrics.statusIconBox)
                .accessibilityHidden(true)
                Text(title)
                    .textCase(.uppercase)
                    .font(SettingsFont.statusOverline)
                    .tracking(SettingsMetrics.statusOverlineTracking)
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            Text(value)
                .font(SettingsFont.statusValue)
                .foregroundStyle(valueTint ?? SettingsColor.text1)
                .padding(.top, 6)
            if let caption {
                Text(caption)
                    .font(SettingsFont.caption)
                    .foregroundStyle(SettingsColor.text2)
                    .lineLimit(2, reservesSpace: true)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, SettingsSpacing.s3)
        .padding(.horizontal, 14)
        .padding(.bottom, 13)
        .background {
            if let highlight {
                RoundedRectangle.settings(SettingsRadius.group).fill(highlight)
            }
        }
        .settingsGroupSurface(RoundedRectangle.settings(SettingsRadius.group))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Sidebar

/// The 20 pt colored icon tile beside a sidebar item.
struct SidebarTile: View {
    enum Icon: Equatable {
        case symbol(String)
        case layoutGlyph(LayoutGlyph)
        case wheel
    }

    let icon: Icon
    let color: Color
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        glyph
            .foregroundStyle(.white)
            .frame(width: 13, height: 13)
            .frame(width: SettingsMetrics.sidebarTile, height: SettingsMetrics.sidebarTile)
            .background(color, in: .settings(SettingsRadius.mini))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var glyph: some View {
        switch icon {
        case let .symbol(name):
            Image(nsImage: SidebarGlyphImages.image(name: name, scale: displayScale))
                .renderingMode(.template)
        case let .layoutGlyph(glyph):
            SidebarLayoutGlyph(glyph: glyph)
                .frame(width: 20, height: 20)
        case .wheel:
            LayoutWheelMark()
                .frame(width: 13, height: 13)
        }
    }
}

/// SF Symbol alignment boxes contain font bearings. Rasterize once at a fixed
/// point size and centre the visible ink, independently of a Label's font metrics.
@MainActor private enum SidebarGlyphImages {
    private struct Key: Hashable {
        let name: String
        let scale: CGFloat
        var glyph: LayoutGlyph? = nil
    }
    private static var images: [Key: NSImage] = [:]

    static func image(name: String, scale: CGFloat) -> NSImage {
        let key = Key(name: name, scale: scale)
        if let image = images[key] { return image }
        let image = makeImage(name: name, scale: scale)
        images[key] = image
        return image
    }

    static func image(glyph: LayoutGlyph, scale: CGFloat) -> NSImage {
        let key = Key(name: "", scale: scale, glyph: glyph)
        if let image = images[key] { return image }
        let canvas = Int(20 * scale)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: canvas, pixelsHigh: canvas, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return NSImage() }
        let drawing = glyph.drawing(canvasSize: 15, weight: .semibold, displayScale: scale)
        let points = drawing.paths.flatMap { $0 }.compactMap { command -> CGPoint? in
            switch command {
            case let .move(x, y), let .line(x, y), let .arc(_, x, y): CGPoint(x: x, y: y)
            case .close: nil
            }
        }
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return NSImage() }
        let x = ((10 - (minX + maxX) / 2) * scale).rounded() / scale
        let y = ((10 - (minY + maxY) / 2) * scale).rounded() / scale
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.scaleBy(x: scale, y: scale)
        // Give stroke the same explicit display scale as drawing, so its
        // existing pixel-snapping rule also stays correct at 2x.
        glyph.stroke(in: graphics.cgContext, origin: CGPoint(x: x, y: 20 - 15 - y),
                     canvasSize: 15, weight: .semibold, color: NSColor.white.cgColor, flipped: false)
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = bitmap.cgImage else { return NSImage() }
        let result = NSImage(cgImage: rendered, size: CGSize(width: 20, height: 20))
        result.isTemplate = true
        images[key] = result
        return result
    }

    private static func makeImage(name: String, scale: CGFloat) -> NSImage {
        let canvas = Int(20 * scale)
        // Keep the user's reference gear. The other symbols use the audit's
        // fixed 10.5 pt medium weight, without scaling their strokes.
        let configuration = name == "gearshape"
            ? NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            : NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return NSImage() }
        func render(origin: CGPoint) -> NSBitmapImageRep? {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: canvas, pixelsHigh: canvas, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            graphics.cgContext.scaleBy(x: scale, y: scale)
            symbol.draw(in: CGRect(origin: origin, size: symbol.size))
            NSGraphicsContext.restoreGraphicsState()
            return bitmap
        }
        let initialOrigin = CGPoint(x: (((20 - symbol.size.width) / 2) * scale).rounded() / scale,
                                    y: (((20 - symbol.size.height) / 2) * scale).rounded() / scale)
        guard let probe = render(origin: initialOrigin) else { return NSImage() }
        var left = canvas, top = canvas, right = 0, bottom = 0
        for y in 0..<canvas {
            for x in 0..<canvas where (probe.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 {
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top else { return NSImage() }
        // Translate the vector symbol by whole device pixels only. An odd ink
        // width can retain half a pixel of residual; keep its native sharpness.
        let correction = CGPoint(x: (CGFloat(canvas - left - right - 1) / 2).rounded(.toNearestOrEven) / scale,
                                 y: (CGFloat(top + bottom + 1 - canvas) / 2).rounded(.toNearestOrEven) / scale)
        guard let final = render(origin: CGPoint(x: initialOrigin.x + correction.x,
                                                y: initialOrigin.y + correction.y))?.cgImage else { return NSImage() }
        let result = NSImage(cgImage: final, size: CGSize(width: 20, height: 20))
        result.isTemplate = true
        return result
    }

}

/// The existing 15 pt drawing, centred from its snapped source bounds.
private struct SidebarLayoutGlyph: View {
    let glyph: LayoutGlyph
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Image(nsImage: SidebarGlyphImages.image(glyph: glyph, scale: displayScale))
            .renderingMode(.template)
    }
}

/// The Layout Wheel mark: eight dots on a ring around a small centre ring. The dots sit where the
/// wheel's eight slots sit, starting at the top and going round.
struct LayoutWheelMark: Shape {
    /// Dot radius, ring radius, centre-ring radius, and centre-ring stroke, as fractions of the
    /// smaller side of the drawing rectangle.
    static let dotRadius: CGFloat = 0.085
    static let ringRadius: CGFloat = 0.39
    static let hubRadius: CGFloat = 0.13
    static let hubStroke: CGFloat = 0.075

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        for slot in 0 ..< 8 {
            let angle = (Double(slot) * 45 - 90) * .pi / 180
            let dot = CGPoint(x: center.x + cos(angle) * Self.ringRadius * side,
                              y: center.y + sin(angle) * Self.ringRadius * side)
            let radius = Self.dotRadius * side
            path.addEllipse(in: CGRect(x: dot.x - radius, y: dot.y - radius, width: radius * 2, height: radius * 2))
        }
        let hub = Self.hubRadius * side
        let ring = Path(ellipseIn: CGRect(x: center.x - hub, y: center.y - hub, width: hub * 2, height: hub * 2))
        path.addPath(ring.strokedPath(StrokeStyle(lineWidth: Self.hubStroke * side)))
        return path
    }
}

/// A sidebar page glyph: an outline drawn in the page's colour, without a tile.
struct SidebarGlyph: View {
    let destination: SettingsDestination

    var body: some View {
        glyph
            .foregroundStyle(destination.tileColor)
            .frame(width: SettingsMetrics.sidebarGlyph, height: SettingsMetrics.sidebarGlyph)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var glyph: some View {
        switch destination.icon {
        case let .symbol(name):
            Image(systemName: name)
                .resizable()
                .symbolRenderingMode(.monochrome)
                .fontWeight(.regular)
                .aspectRatio(contentMode: .fit)
                .frame(width: 17, height: 17)
        case let .layoutGlyph(glyph):
            LayoutGlyphView(glyph, size: 17, weight: .regular)
        case .wheel:
            LayoutWheelMark()
                .frame(width: 16, height: 16)
        }
    }
}
