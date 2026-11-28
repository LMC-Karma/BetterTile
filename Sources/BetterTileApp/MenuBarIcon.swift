// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

/// The picture BetterTile shows in the menu bar. Settings → Menu Bar offers every style as a tile.
/// A missing or unknown stored value means Classic, so existing users keep the earlier icon.
enum MenuBarIconStyle: String, CaseIterable, Identifiable {
    static let defaultsKey = "BetterTileMenuBarIcon"
    static let defaultStyle: Self = .classic

    case classic
    case filled
    case outline
    case small
    case framed

    var id: Self { self }

    var title: String {
        switch self {
        case .classic: "Classic"
        case .filled: "Filled"
        case .outline: "Outline"
        case .small: "Small"
        case .framed: "Framed"
        }
    }

    static func selected(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? defaultStyle
    }

    /// True when the update dot's cut-out reaches the drawing. Small's column stays 0.24 pt clear of
    /// the circle, and Classic's symbol sits beside the dot, so neither needs a cut; clipping anyway
    /// would only dim a few antialiased pixels.
    var cutsForUpdate: Bool {
        switch self {
        case .classic, .small: false
        case .filled, .outline, .framed: true
        }
    }

    /// The drawn shapes on the 22 × 18 pt canvas, top-left origin. Classic is an SF Symbol and has none.
    var shapes: [MenuBarIconShape] {
        switch self {
        case .classic:
            []
        case .filled:
            MenuBarIconShape.panes.map { MenuBarIconShape(rect: $0, radius: 1.5) }
        case .outline:
            MenuBarIconShape.panes.map { MenuBarIconShape(rect: $0, radius: 1.5, stroke: 1) }
        case .small:
            MenuBarIconShape.smallPanes.map { MenuBarIconShape(rect: $0, radius: 1) }
        case .framed:
            [MenuBarIconShape(rect: CGRect(x: 1, y: 1, width: 20, height: 16), radius: 3.5, stroke: 1)]
                + MenuBarIconShape.smallPanes.map { MenuBarIconShape(rect: $0, radius: 1) }
        }
    }
}

/// One rounded rectangle of a drawn menu bar icon. A stroke draws only a ring of that width inside the edge.
struct MenuBarIconShape: Equatable {
    var rect: CGRect
    var radius: CGFloat
    var stroke: CGFloat?

    /// Two stacked panes and a column: 16 × 12 pt with 2 pt gaps.
    static let panes = [
        CGRect(x: 3, y: 3, width: 9, height: 5),
        CGRect(x: 3, y: 10, width: 9, height: 5),
        CGRect(x: 14, y: 3, width: 5, height: 12),
    ]

    /// The same arrangement at 14 × 10 pt.
    static let smallPanes = [
        CGRect(x: 4, y: 4, width: 8, height: 4),
        CGRect(x: 4, y: 10, width: 8, height: 4),
        CGRect(x: 14, y: 4, width: 4, height: 10),
    ]

    var path: NSBezierPath {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if let stroke {
            let inner = max(0, radius - stroke)
            path.append(NSBezierPath(roundedRect: rect.insetBy(dx: stroke, dy: stroke), xRadius: inner, yRadius: inner))
            path.windingRule = .evenOdd
        }
        return path
    }
}

/// Template images for the status item and the Settings tiles. Both use this one source, so a tile
/// always matches the menu bar.
enum MenuBarIconImage {
    static let canvas = CGSize(width: 22, height: 18)
    /// The update cut-out and dot centre on the canvas, top-left origin.
    static let updateCentre = CGPoint(x: 20, y: 2)
    /// The radius cleared around the dot, so the mark keeps a gap from it.
    static let cutRadius: CGFloat = 3
    static let classicSymbolName = "rectangle.3.group"

    static func accessibilityDescription(updateVersion: String?) -> String {
        updateVersion.map { "BetterTile update available, version \($0)" } ?? BetterTileVariant.displayName
    }

    /// A template image. With `updateAvailable`, styles that reach the dot clear a circle around it.
    /// The dot is not part of the image: a template image cannot keep a colour.
    static func image(style: MenuBarIconStyle, updateAvailable: Bool, description: String? = nil) -> NSImage {
        let description = description ?? accessibilityDescription(updateVersion: nil)
        guard style != .classic else { return classicImage(description: description) }
        let shapes = style.shapes
        let cuts = updateAvailable && style.cutsForUpdate
        let image = NSImage(size: canvas, flipped: true) { _ in
            NSGraphicsContext.saveGraphicsState()
            if cuts {
                let clip = NSBezierPath(rect: CGRect(origin: .zero, size: canvas))
                clip.append(NSBezierPath(ovalIn: CGRect(
                    x: updateCentre.x - cutRadius, y: updateCentre.y - cutRadius,
                    width: cutRadius * 2, height: cutRadius * 2
                )))
                clip.windingRule = .evenOdd
                clip.addClip()
            }
            NSColor.black.setFill()
            for shape in shapes { shape.path.fill() }
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    /// Today's SF Symbol, unchanged in both states: the dot sits beside it without touching it.
    private static func classicImage(description: String) -> NSImage {
        let symbol = NSImage(systemSymbolName: classicSymbolName, accessibilityDescription: description)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        let image = symbol ?? NSImage(size: canvas)
        image.isTemplate = true
        return image
    }
}

/// Which status items show. The Repair Layout item shows only beside the BetterTile icon.
struct MenuBarItemVisibility: Equatable {
    let main: Bool
    let repair: Bool

    init(showMenuBarIcon: Bool, showRepair: Bool) {
        main = showMenuBarIcon
        repair = showMenuBarIcon && showRepair
    }

    init(_ configuration: BetterTileConfiguration) {
        self.init(showMenuBarIcon: configuration.showMenuBarIcon, showRepair: configuration.showRepairMenuBarItem)
    }
}

/// The blue update dot on the status button. It is a separate view so it stays blue while the
/// button's template image takes the menu bar tint. It draws at draw time, so `systemBlue`
/// resolves for the bar's appearance, and it never takes a click.
final class MenuBarUpdateDotView: NSView {
    static let diameter: CGFloat = 4
    /// The dot centre relative to the image centre, in top-left canvas points: (20, 2) on 22 × 18.
    static let offsetFromImageCentre = CGVector(dx: 9, dy: -7)

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemBlue.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    /// The dot's frame in the button's coordinates, before backing alignment.
    static func frame(imageRect: CGRect, isFlipped: Bool) -> CGRect {
        let dy = isFlipped ? offsetFromImageCentre.dy : -offsetFromImageCentre.dy
        let centre = CGPoint(x: imageRect.midX + offsetFromImageCentre.dx, y: imageRect.midY + dy)
        return CGRect(x: centre.x - diameter / 2, y: centre.y - diameter / 2, width: diameter, height: diameter)
    }

    /// Places the dot on `button`'s image, on whole backing pixels as AppKit places the image.
    func place(on button: NSButton) {
        let imageRect = button.cell?.imageRect(forBounds: button.bounds) ?? button.bounds
        frame = button.backingAlignedRect(
            Self.frame(imageRect: imageRect, isFlipped: button.isFlipped), options: .alignAllEdgesNearest
        )
        needsDisplay = true
    }
}

/// The BetterTile mark beside the title in the menu panel: two blue panes and a teal column.
/// It is decorative; the title next to it names the app.
struct BrandPaneMark: View {
    static let size = CGSize(width: 19, height: 16)
    static let radius: CGFloat = 2
    static let panes = [CGRect(x: 0, y: 0, width: 11, height: 7), CGRect(x: 0, y: 9, width: 11, height: 7)]
    static let column = CGRect(x: 13, y: 0, width: 6, height: 16)

    struct Colors: Equatable {
        let panes: UInt32
        let column: UInt32
    }

    static func colors(dark: Bool, increasedContrast: Bool) -> Colors {
        switch (dark, increasedContrast) {
        case (false, false): Colors(panes: 0x2563EB, column: 0x099077)
        case (true, false): Colors(panes: 0x4C8DFF, column: 0x2DD4BF)
        case (false, true): Colors(panes: 0x1D4ED8, column: 0x07735F)
        case (true, true): Colors(panes: 0x8DBEFF, column: 0x5EEAD4)
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let colors = Self.colors(dark: colorScheme == .dark, increasedContrast: contrast == .increased)
        ZStack(alignment: .topLeading) {
            ForEach(Self.panes, id: \.minY) { rect in
                block(rect, color: colors.panes)
            }
            block(Self.column, color: colors.column)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func block(_ rect: CGRect, color: UInt32) -> some View {
        RoundedRectangle(cornerRadius: Self.radius)
            .fill(Self.color(color))
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }

    static func color(_ hex: UInt32) -> Color {
        Color(.sRGB,
              red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }
}
