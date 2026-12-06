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

/// How the menu bar icon shows that an update is ready. Settings → Menu Bar offers every mark as a
/// tile. A missing or unknown stored value means the blue dot, so existing users keep today's look.
enum MenuBarUpdateMark: String, CaseIterable, Identifiable {
    static let defaultsKey = "BetterTileMenuBarUpdateMark"
    static let defaultMark: Self = .dot

    case dot
    case arrow
    case arrowIcon
    /// No mark. The case is not named `none`, so `== .none` on an optional can never mean nil.
    case off = "none"

    var id: Self { self }

    var title: String {
        switch self {
        case .dot: "Blue dot"
        case .arrow: "Arrow"
        case .arrowIcon: "Arrow icon"
        case .off: "None"
        }
    }

    /// The caption under the Update mark row.
    static func caption(for mark: Self) -> String {
        switch mark {
        case .dot: "A blue dot on the menu bar icon means an update is ready."
        case .arrow: "A blue arrow on the menu bar icon means an update is ready."
        case .arrowIcon: "The menu bar icon turns into an arrow while an update is ready."
        case .off: "No mark. Updates show in the BetterTile menu and in General."
        }
    }

    /// The coloured badge view this mark puts on the status button, or nil.
    var badge: MenuBarUpdateBadgeView.Kind? {
        switch self {
        case .dot: .dot
        case .arrow: .arrow
        case .arrowIcon, .off: nil
        }
    }

    static func selected(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? defaultMark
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
    /// The blue dot's cut-out centre on the canvas, top-left origin.
    static let updateCentre = CGPoint(x: 20, y: 2)
    /// The radius cleared around the blue dot, so the mark keeps a gap from it.
    static let cutRadius: CGFloat = 3
    /// The radius cleared around the 9 pt Arrow badge: a 1 pt gap.
    static let arrowCutRadius: CGFloat = 5.5
    /// How much Classic's Arrow cut grows at 1x. Classic is an SF Symbol drawn off the pixel grid, so
    /// at 1x its soft edge fills the one-pixel gap next to the badge. The drawn styles sit on the grid
    /// and keep the 1 pt gap; a wider cut there would remove too much of their right pane.
    static let classicArrowCutGrowthAt1x: CGFloat = 1
    static let classicSymbolName = "rectangle.3.group"
    static let arrowIconSymbolName = "arrow.down.circle"
    static var symbolConfiguration: NSImage.SymbolConfiguration { NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold) }

    static func accessibilityDescription(updateVersion: String?) -> String {
        updateVersion.map { "BetterTile update available, version \($0)" } ?? BetterTileVariant.displayName
    }

    /// A template image. Without an update, or with the `.off` mark, it is the plain icon. With an
    /// update, the Blue dot and Arrow marks clear a circle under their badge, and Arrow icon replaces
    /// the icon with `arrow.down.circle`. The badge is not part of the image: a template image cannot
    /// keep a colour.
    static func image(
        style: MenuBarIconStyle, mark: MenuBarUpdateMark = .defaultMark, updateAvailable: Bool, description: String? = nil
    ) -> NSImage {
        let description = description ?? accessibilityDescription(updateVersion: nil)
        guard updateAvailable else { return plainImage(style: style, description: description) }
        switch mark {
        case .off:
            return plainImage(style: style, description: description)
        case .dot:
            guard style != .classic, style.cutsForUpdate else { return plainImage(style: style, description: description) }
            return canvasImage(style: style, cut: Cut(centre: updateCentre, radius: cutRadius), description: description)
        case .arrow:
            guard style != .classic else { return classicArrowImage(description: description) }
            let centre = badgeCentre(.arrow, imageSize: canvas, alignmentRect: CGRect(origin: .zero, size: canvas))
            return canvasImage(style: style, cut: Cut(centre: centre, radius: arrowCutRadius), description: description)
        case .arrowIcon:
            return arrowIconImage(description: description) ?? plainImage(style: style, description: description)
        }
    }

    /// The badge centre in an image's own top-left coordinates: the centre of the image's alignment
    /// rect plus the kind's offset. The status button centres the alignment rect, so the cut, the
    /// status button's badge and the Settings tile's badge all use this one point.
    static func badgeCentre(_ kind: MenuBarUpdateBadgeView.Kind, in image: NSImage) -> CGPoint {
        badgeCentre(kind, imageSize: image.size, alignmentRect: image.alignmentRect)
    }

    /// `alignmentRect` is in AppKit's bottom-left image coordinates.
    static func badgeCentre(_ kind: MenuBarUpdateBadgeView.Kind, imageSize: CGSize, alignmentRect: CGRect) -> CGPoint {
        CGPoint(x: alignmentRect.midX + kind.offsetFromImageCentre.dx,
                y: imageSize.height - alignmentRect.midY + kind.offsetFromImageCentre.dy)
    }

    /// The Classic symbol at 13 pt semibold, or nil if the system lacks it.
    static func classicSymbol(description: String?) -> NSImage? {
        NSImage(systemSymbolName: classicSymbolName, accessibilityDescription: description)?
            .withSymbolConfiguration(symbolConfiguration)
    }

    /// The `arrow.down.circle` symbol at 13 pt semibold, like Classic.
    static func arrowIconSymbol(description: String?) -> NSImage? {
        NSImage(systemSymbolName: arrowIconSymbolName, accessibilityDescription: description)?
            .withSymbolConfiguration(symbolConfiguration)
    }

    /// The Arrow icon's whole-point origin on the canvas, centred: (3, 1) for a 16 × 16 symbol.
    static func arrowIconOrigin(symbolSize: CGSize) -> CGPoint {
        CGPoint(x: ((canvas.width - symbolSize.width) / 2).rounded(),
                y: ((canvas.height - symbolSize.height) / 2).rounded())
    }

    private struct Cut {
        let centre: CGPoint
        let radius: CGFloat
        /// Added to `radius` when the context draws at 1x.
        var growthAt1x: CGFloat = 0

        /// Clips the current context to everything outside the circle. The context is top-left.
        func addClip(in bounds: CGRect) {
            let transform = NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform ?? .identity
            let radius = hypot(transform.a, transform.b) < 1.5 ? self.radius + growthAt1x : self.radius
            let clip = NSBezierPath(rect: bounds)
            clip.append(NSBezierPath(ovalIn: CGRect(
                x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2
            )))
            clip.windingRule = .evenOdd
            clip.addClip()
        }
    }

    private static func plainImage(style: MenuBarIconStyle, description: String) -> NSImage {
        style == .classic ? classicImage(description: description) : canvasImage(style: style, cut: nil, description: description)
    }

    private static func canvasImage(style: MenuBarIconStyle, cut: Cut?, description: String) -> NSImage {
        let shapes = style.shapes
        let image = NSImage(size: canvas, flipped: true) { _ in
            NSGraphicsContext.saveGraphicsState()
            cut?.addClip(in: CGRect(origin: .zero, size: canvas))
            NSColor.black.setFill()
            for shape in shapes { shape.path.fill() }
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    /// Today's SF Symbol, unchanged. The blue dot sits beside it without touching it.
    private static func classicImage(description: String) -> NSImage {
        let image = classicSymbol(description: description) ?? NSImage(size: canvas)
        image.isTemplate = true
        return image
    }

    /// The Classic symbol at its own size, with a circle cleared under the Arrow badge. It keeps the
    /// symbol's alignment rect, so the status button places it exactly where it places the symbol.
    private static func classicArrowImage(description: String) -> NSImage {
        guard let symbol = classicSymbol(description: description) else { return classicImage(description: description) }
        let size = symbol.size
        let cut = Cut(centre: badgeCentre(.arrow, in: symbol), radius: arrowCutRadius, growthAt1x: classicArrowCutGrowthAt1x)
        let image = NSImage(size: size, flipped: true) { rect in
            NSGraphicsContext.saveGraphicsState()
            cut.addClip(in: rect)
            symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.alignmentRect = symbol.alignmentRect
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    /// `arrow.down.circle` on the 22 × 18 canvas. The canvas keeps the image rect stable.
    private static func arrowIconImage(description: String) -> NSImage? {
        guard let symbol = arrowIconSymbol(description: nil) else { return nil }
        let frame = CGRect(origin: arrowIconOrigin(symbolSize: symbol.size), size: symbol.size)
        let image = NSImage(size: canvas, flipped: true) { _ in
            symbol.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }
}

/// What the status item shows for one icon style, update mark and update state. It is a pure value,
/// so tests cover an update arriving, clearing and a mark change without a live update.
struct MenuBarStatusPresentation: Equatable {
    let style: MenuBarIconStyle
    let mark: MenuBarUpdateMark
    let updateVersion: String?

    var updateAvailable: Bool { updateVersion != nil }

    /// The same text for every mark, including None.
    var description: String { MenuBarIconImage.accessibilityDescription(updateVersion: updateVersion) }

    /// The mark the image is drawn for, or nil for the plain icon.
    var imageMark: MenuBarUpdateMark? { updateAvailable && mark != .off ? mark : nil }

    /// The coloured badge on the status button, or nil to hide it.
    var badge: MenuBarUpdateBadgeView.Kind? { updateAvailable ? mark.badge : nil }

    func image() -> NSImage {
        MenuBarIconImage.image(
            style: style, mark: imageMark ?? .defaultMark, updateAvailable: imageMark != nil, description: description
        )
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

/// The update badge on the status button: the blue dot or the blue Arrow badge. It is a separate
/// view so it stays blue while the button's template image takes the menu bar tint. It draws at draw
/// time, so `systemBlue` resolves for the bar's appearance, and it never takes a click.
final class MenuBarUpdateBadgeView: NSView {
    enum Kind: Equatable, CaseIterable {
        case dot
        case arrow

        var diameter: CGFloat {
            switch self {
            case .dot: 4
            case .arrow: 9
            }
        }

        /// The badge centre relative to the image centre, in top-left points: (20, 2) for the dot,
        /// top right, and (18.5, 14) for the Arrow badge, bottom right, on the 22 × 18 canvas.
        var offsetFromImageCentre: CGVector {
            switch self {
            case .dot: CGVector(dx: 9, dy: -7)
            case .arrow: CGVector(dx: 7.5, dy: 5)
            }
        }
    }

    var kind: Kind {
        didSet { if kind != oldValue { needsDisplay = true } }
    }

    /// The exact badge centre in this view's coordinates, set by `place(on:)` for the Arrow badge.
    /// Its frame is snapped outward to whole backing pixels, so the centre need not be the middle.
    private(set) var badgeCentre: CGPoint?

    /// The backing scale that `place(on:)` snaps to. Nil follows the window, which is what the status
    /// item uses. Tests set it to stand in for a display with another scale.
    var backingScale: CGFloat?

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        setAccessibilityElement(false)
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The window moved to a display with another backing scale. Snap the frame to its pixels again.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        placeOnSuperview()
    }

    /// The button changed size, which moves its image. Place the badge on the image again.
    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        placeOnSuperview()
    }

    private func placeOnSuperview() {
        guard let button = superview as? NSButton else { return }
        place(on: button)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemBlue.setFill()
        switch kind {
        case .dot:
            NSBezierPath(ovalIn: bounds).fill()
        case .arrow:
            let centre = badgeCentre ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let radius = kind.diameter / 2
            NSBezierPath(ovalIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)).fill()
            let scale = backingScale ?? window?.backingScaleFactor ?? 2
            let arrowCentre = Self.arrowCentre(badgeCentre: centre, backingScale: scale)
            let arrow = NSBezierPath(cgPath: Self.arrowPath(centre: arrowCentre, yDown: isFlipped))
            arrow.lineWidth = Self.arrowLineWidth
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            NSColor.white.setStroke()
            arrow.stroke()
        }
    }

    static let arrowLineWidth: CGFloat = 1

    /// Where the white arrow is drawn in this view, whose frame lies on whole backing pixels. At 1x
    /// the 1 pt stem is one pixel wide: on the line between two pixel columns it lights both at half
    /// strength and the arrow blurs. So at 1x the arrow moves to the nearest pixel centre, at most half
    /// a pixel inside the 9 pt circle, which stays centred on the cut. At 2x and above the stem spans
    /// two pixels and the arrow stays at the badge centre.
    static func arrowCentre(badgeCentre centre: CGPoint, backingScale scale: CGFloat) -> CGPoint {
        guard scale < 1.5 else { return centre }
        func align(_ value: CGFloat) -> CGFloat { ((value * scale - 0.5).rounded() + 0.5) / scale }
        return CGPoint(x: align(centre.x), y: align(centre.y))
    }

    /// The white down arrow in the 9 pt badge: a stem from y −2.0 to +2.0 around the centre, and two
    /// arms from the tip at (0, +2.0) to (±1.3, +0.8), in y-down points. Stroke it 1 pt wide with
    /// round caps.
    static func arrowPath(centre: CGPoint, yDown: Bool) -> CGPath {
        let sign: CGFloat = yDown ? 1 : -1
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: centre.x + x, y: centre.y + y * sign) }
        let path = CGMutablePath()
        path.move(to: point(0, -2.0))
        path.addLine(to: point(0, 2.0))
        path.move(to: point(0, 2.0))
        path.addLine(to: point(-1.3, 0.8))
        path.move(to: point(0, 2.0))
        path.addLine(to: point(1.3, 0.8))
        return path
    }

    /// The badge centre in the button's coordinates, before backing alignment.
    static func centre(kind: Kind, imageRect: CGRect, isFlipped: Bool) -> CGPoint {
        let offset = kind.offsetFromImageCentre
        let dy = isFlipped ? offset.dy : -offset.dy
        return CGPoint(x: imageRect.midX + offset.dx, y: imageRect.midY + dy)
    }

    /// The badge's frame in the button's coordinates, before backing alignment.
    static func frame(kind: Kind, imageRect: CGRect, isFlipped: Bool) -> CGRect {
        let centre = centre(kind: kind, imageRect: imageRect, isFlipped: isFlipped)
        let diameter = kind.diameter
        return CGRect(x: centre.x - diameter / 2, y: centre.y - diameter / 2, width: diameter, height: diameter)
    }

    /// The smallest rect on whole backing pixels that contains `rect`.
    static func snappedOutward(_ rect: CGRect, backingScale scale: CGFloat) -> CGRect {
        let tolerance = 1e-6
        let minX = (rect.minX * scale + tolerance).rounded(.down) / scale
        let minY = (rect.minY * scale + tolerance).rounded(.down) / scale
        let maxX = (rect.maxX * scale - tolerance).rounded(.up) / scale
        let maxY = (rect.maxY * scale - tolerance).rounded(.up) / scale
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Places the badge on `button`'s image. The dot keeps its frame on the nearest backing pixels.
    /// The Arrow badge's frame grows outward to whole backing pixels, and the badge draws at the exact
    /// centre inside it, so it stays centred on the cut. The view calls it again when its backing
    /// scale changes or the button changes size.
    func place(on button: NSButton) {
        let imageRect = button.cell?.imageRect(forBounds: button.bounds) ?? button.bounds
        let exact = Self.frame(kind: kind, imageRect: imageRect, isFlipped: button.isFlipped)
        switch kind {
        case .dot:
            frame = button.backingAlignedRect(exact, options: .alignAllEdgesNearest)
            badgeCentre = nil
        case .arrow:
            let scale = backingScale ?? button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            let snapped = Self.snappedOutward(exact, backingScale: scale)
            frame = snapped
            // The centre in this view's own coordinates. The button may be flipped; this view is not.
            let localY = button.isFlipped == isFlipped ? exact.midY - snapped.minY : snapped.maxY - exact.midY
            badgeCentre = CGPoint(x: exact.midX - snapped.minX, y: localY)
        }
        needsDisplay = true
    }
}

/// The update badge on a Settings tile, drawn like `MenuBarUpdateBadgeView`.
struct MenuBarUpdateBadge: View {
    let kind: MenuBarUpdateBadgeView.Kind

    var body: some View {
        let diameter = kind.diameter
        ZStack {
            Circle().fill(Color(nsColor: .systemBlue))
            if kind == .arrow {
                Path(MenuBarUpdateBadgeView.arrowPath(centre: CGPoint(x: diameter / 2, y: diameter / 2), yDown: true))
                    .stroke(.white, style: StrokeStyle(
                        lineWidth: MenuBarUpdateBadgeView.arrowLineWidth, lineCap: .round, lineJoin: .round
                    ))
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    /// The badge's top-left origin on a tile picture, in the image's top-left points. SwiftUI lays
    /// out the image at its full size, so this uses the same badge centre as the cut.
    static func origin(_ kind: MenuBarUpdateBadgeView.Kind, in image: NSImage) -> CGPoint {
        let centre = MenuBarIconImage.badgeCentre(kind, in: image)
        return CGPoint(x: centre.x - kind.diameter / 2, y: centre.y - kind.diameter / 2)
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
