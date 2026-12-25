import AppKit
import IOSurface
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// Selection and edits belong to Settings, not the runtime gesture.
enum LayoutWheelEditorSelection: Equatable, Hashable {
    case slot(LayoutWheelSelection)
    case group(LayoutWheelSector)
    case child(LayoutWheelSector, Int)

    var group: LayoutWheelSector? {
        switch self {
        case .slot: nil
        case let .group(sector), let .child(sector, _): sector
        }
    }

    var sector: LayoutWheelSector {
        switch self {
        case let .slot(slot): slot.sector
        case let .group(sector), let .child(sector, _): sector
        }
    }

    func command(in wheel: LayoutWheelConfiguration) -> LayoutWheelCommand? {
        switch self {
        case let .slot(slot): wheel.command(at: slot)
        case let .group(sector): wheel.group(at: sector).quickAction
        case let .child(sector, index):
            wheel.group(at: sector).options.indices.contains(index) ? wheel.group(at: sector).options[index] : nil
        }
    }

    /// The command Reset Slot restores, from the Core defaults for this content and level count.
    func defaultCommand(in wheel: LayoutWheelConfiguration) -> LayoutWheelCommand? {
        guard case let .slot(slot) = self else { return nil }
        return LayoutWheelConfiguration(style: wheel.style, levelCount: wheel.levelCount).command(at: slot)
    }

    func assign(_ command: LayoutWheelCommand?, in wheel: inout LayoutWheelConfiguration) {
        switch self {
        case let .slot(slot):
            if wheel.style == .grouped {
                wheel.groupedInnerSlots[slot.sector.rawValue] = command
            } else if slot.ring == .inner {
                wheel.innerSlots[slot.sector.rawValue] = command
            } else {
                wheel.outerSlots[slot.sector.rawValue] = command
            }
        case let .group(sector):
            var contents = wheel.group(at: sector)
            contents.quickAction = command
            wheel.setGroup(contents, at: sector)
        case let .child(sector, index):
            var contents = wheel.group(at: sector)
            guard contents.options.indices.contains(index) else { return }
            contents.options[index] = command
            wheel.setGroup(contents, at: sector)
        }
    }

    mutating func moveChild(by offset: Int, in wheel: inout LayoutWheelConfiguration) {
        guard case let .child(sector, index) = self else { return }
        var group = wheel.group(at: sector)
        let next = index + offset
        guard group.options.indices.contains(index), group.options.indices.contains(next) else { return }
        group.options.swapAt(index, next)
        wheel.setGroup(group, at: sector)
        self = .child(sector, next)
    }

    /// Appends an empty child, never replacing the quick flick, and selects it.
    mutating func addChild(in wheel: inout LayoutWheelConfiguration) {
        guard let sector = group else { return }
        var group = wheel.group(at: sector)
        guard group.options.count < LayoutWheelGroupContents.maximumChildren else { return }
        group.options.append(nil)
        wheel.setGroup(group, at: sector)
        self = .child(sector, group.options.count - 1)
    }

    mutating func removeChild(in wheel: inout LayoutWheelConfiguration) {
        guard case let .child(sector, index) = self else { return }
        var group = wheel.group(at: sector)
        guard group.options.indices.contains(index) else { return }
        group.options.remove(at: index)
        wheel.setGroup(group, at: sector)
        self = group.options.isEmpty ? .group(sector) : .child(sector, min(index, group.options.count - 1))
    }

    /// The editor's centre label: where the item sits, then its command. The compass names stay
    /// the same whatever command a slot holds.
    func centreLabel(in wheel: LayoutWheelConfiguration) -> (title: String, name: String) {
        switch self {
        case let .slot(slot):
            let ring = wheel.levelCount == .two ? (slot.ring == .inner ? "Inner · " : "Outer · ") : ""
            return (ring + slot.sector.displayName, LayoutWheelSlot(command: command(in: wheel)).label)
        case let .group(sector):
            let contents = wheel.group(at: sector)
            let name = contents.quickAction.map { LayoutWheelSlot(command: $0).label }
                ?? (contents.options.isEmpty ? LayoutWheelSlot.empty.label : "Open fan")
            return (LayoutWheelGroup.at(sector).title, name)
        case let .child(sector, _):
            return (LayoutWheelGroup.at(sector).title, LayoutWheelSlot(command: command(in: wheel)).label)
        }
    }
}

/// The editor's drawing: today's 640 pt canvas, a wheel of 324 pt (One Level) or 376 pt (Two Levels),
/// 46 pt slots and 48 pt fan children. The wheel body is the product renderer's still; this view draws
/// only the glyphs, selection, hover, chevrons, fan children and hit areas over it.
struct LayoutWheelEditorGeometry: Equatable {
    static let canvasSize = 640.0
    static let nodeSize = 46.0
    static let childSize = 48.0
    let wheel: LayoutWheelConfiguration
    let allFans: Bool
    let expanded: Set<LayoutWheelSector>
    let body: LayoutWheelEditorBodyGeometry

    init(wheel: LayoutWheelConfiguration, allFans: Bool, expanded: Set<LayoutWheelSector>) {
        self.wheel = wheel
        self.allFans = allFans
        self.expanded = expanded
        body = LayoutWheelEditorBodyGeometry(style: wheel.style, levelCount: wheel.levelCount)
    }

    var two: Bool { wheel.levelCount == .two }
    var grouped: Bool { wheel.style == .grouped }
    /// The drawn rim.
    var radius: Double { Self.rimRadius(wheel.levelCount) }
    /// Today's editor rim: a 324 pt wheel for One Level, 376 pt for Two Levels, on the 640 pt canvas.
    static func rimRadius(_ levels: LayoutWheelLevelCount) -> Double { levels == .two ? 188 : 162 }
    /// A fan child is 48 pt across for the renderer's 40 pt droplet.
    static let childScale = childSize / 40
    /// Renderer points to canvas points.
    var bodyScale: Double { radius / body.outerRadius }
    var hubRadius: Double { body.wellRadius * bodyScale }
    var stepRadius: Double? { body.stepRadius.map { $0 * bodyScale } }

    /// One band of hit areas: which item each sector edits, between two radii, with its icon radius.
    struct Band: Equatable {
        var inner: Double
        var outer: Double
        var iconRadius: Double
        var item: (LayoutWheelSector) -> LayoutWheelEditorSelection
        static func == (lhs: Band, rhs: Band) -> Bool {
            lhs.inner == rhs.inner && lhs.outer == rhs.outer && lhs.iconRadius == rhs.iconRadius
        }
    }

    var bands: [Band] {
        let icons = body.iconRadii.map { $0 * bodyScale }
        switch (grouped, two) {
        case (false, false):
            return [Band(inner: hubRadius, outer: radius, iconRadius: icons[0]) { .slot(.init(ring: .inner, sector: $0)) }]
        case (false, true):
            let step = stepRadius ?? (hubRadius + radius) / 2
            return [Band(inner: hubRadius, outer: step, iconRadius: icons[0]) { .slot(.init(ring: .inner, sector: $0)) },
                    Band(inner: step, outer: radius, iconRadius: icons[1]) { .slot(.init(ring: .outer, sector: $0)) }]
        case (true, false):
            return [Band(inner: hubRadius, outer: radius, iconRadius: icons[0]) { .group($0) }]
        case (true, true):
            let step = stepRadius ?? (hubRadius + radius) / 2
            return [Band(inner: hubRadius, outer: step, iconRadius: icons[0]) { .slot(.init(ring: .inner, sector: $0)) },
                    Band(inner: step, outer: radius, iconRadius: icons[1]) { .group($0) }]
        }
    }

    var chevronRadius: Double { radius + 15 }

    /// Sectors whose fan is drawn.
    var visibleFans: [LayoutWheelSector] {
        guard grouped else { return [] }
        return LayoutWheelSector.allCases.filter { expanded.contains($0) && !wheel.group(at: $0).options.isEmpty }
    }

    /// One fan: today's arc. All fans: rows of three, pushed out so the first row clears the chevrons.
    func childPoint(_ sector: LayoutWheelSector, index: Int) -> CGPoint {
        let count = wheel.group(at: sector).options.count
        let angle = Double(sector.rawValue) * 45
        if allFans {
            let row = index / 3
            let rowCount = min(3, count - row * 3)
            return Self.point(angle: angle + (Double(index % 3) - Double(rowCount - 1) / 2) * 14.5,
                              radius: radius + 56 + Double(row) * 60)
        }
        return Self.point(angle: angle + (Double(index) - Double(count - 1) / 2) * 17, radius: two ? 257 : 246)
    }

    /// The drawn area in canvas points around the wheel centre. One fan grows only as far as its
    /// open fans reach; All fans keeps the whole canvas so opening a fan never moves the wheel.
    var contentBounds: CGRect {
        var minX = -Self.canvasSize / 2, maxX = Self.canvasSize / 2
        var minY = -radius - 34, maxY = radius + 34
        if allFans { minY = -Self.canvasSize / 2; maxY = Self.canvasSize / 2 }
        for sector in visibleFans {
            for index in wheel.group(at: sector).options.indices {
                let child = childPoint(sector, index: index)
                minX = min(minX, child.x - 30); maxX = max(maxX, child.x + 30)
                minY = min(minY, child.y - 32); maxY = max(maxY, child.y + 32)
            }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func point(angle: Double, radius: Double) -> CGPoint {
        CGPoint(x: sin(angle * .pi / 180) * radius, y: -cos(angle * .pi / 180) * radius)
    }

    /// Every hit target, for tests: band items and fan children.
    var items: [LayoutWheelEditorSelection] {
        bands.flatMap { band in LayoutWheelSector.allCases.map(band.item) }
            + visibleFans.flatMap { sector in wheel.group(at: sector).options.indices.map { .child(sector, $0) } }
    }
}

/// A ring sector between two radii, centred on the canvas origin offset by `center`.
struct LayoutWheelSectorShape: Shape {
    let sector: LayoutWheelSector
    let inner: Double
    let outer: Double
    let center: CGPoint

    func path(in rect: CGRect) -> Path {
        let mid = Double(sector.rawValue) * 45 - 90
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: .degrees(mid - 22.5), endAngle: .degrees(mid + 22.5), clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: .degrees(mid + 22.5), endAngle: .degrees(mid - 22.5), clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// The Edit wheel drawing: the cached wheel body over a masked blur of the desk, with SwiftUI overlays.
struct LayoutWheelEditorDiagram: View {
    let wheel: LayoutWheelConfiguration
    let currentMode: LayoutMode
    let selection: LayoutWheelEditorSelection
    let allFans: Bool
    let expanded: Set<LayoutWheelSector>
    var picture: LayoutWheelEditorBodyPicture? = nil
    var wheelDark = false
    var opaque = false
    var blurTranslucency = 0.3
    let select: (LayoutWheelEditorSelection) -> Void
    let toggleFan: (LayoutWheelSector) -> Void
    @State private var hovered: LayoutWheelEditorSelection?
    @State private var hoveredChevron: LayoutWheelSector?

    private var geometry: LayoutWheelEditorGeometry { .init(wheel: wheel, allFans: allFans, expanded: expanded) }
    var contentBounds: CGRect { geometry.contentBounds }

    private var ink: Color { wheelDark ? Color.white.opacity(0.94) : Color.black.opacity(0.86) }
    private var secondaryInk: Color { wheelDark ? Color.white.opacity(0.62) : Color.black.opacity(0.55) }
    private var hoverFill: Color { wheelDark ? Color.white.opacity(0.085) : Color.black.opacity(0.055) }
    private var parentFill: Color { Color.accentColor.opacity(wheelDark ? 0.16 : 0.10) }
    private var connector: Color { wheelDark ? Color.white.opacity(0.3) : Color.black.opacity(0.28) }
    /// The style's own highlight under the accent outline; None leaves only the outline.
    private var highlightFill: Color {
        let colour = wheel.appearance.liquid.look.highlightColour
        guard colour != .noHighlight else { return .clear }
        let accent = LayoutWheelLiquidDefaults.accent(colour).map(Color.init(nsColor:)) ?? .accentColor
        return accent.opacity(0.3)
    }

    var body: some View {
        let geometry = geometry
        let bounds = geometry.contentBounds
        GeometryReader { proxy in
            let scale = min(1, proxy.size.width / bounds.width)
            let origin = CGPoint(x: -bounds.minX, y: -bounds.minY)
            ZStack(alignment: .topLeading) {
                if !opaque, blurTranslucency < 1 {
                    LayoutWheelEditorBlur(circles: blurCircles(geometry, origin: origin, scale: scale),
                                          canvasSize: CGSize(width: bounds.width * scale, height: bounds.height * scale),
                                          dark: wheelDark, alpha: LayoutWheelEditorBody.blurOpacity(translucency: blurTranslucency))
                        .frame(width: bounds.width * scale, height: bounds.height * scale)
                        .allowsHitTesting(false)
                }
                canvas(geometry, origin: origin)
                    .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: bounds.width * scale, height: bounds.height * scale, alignment: .topLeading)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(bounds.width / bounds.height, contentMode: .fit)
        .frame(maxWidth: bounds.width)
        .frame(maxWidth: .infinity)
        .environment(\.colorScheme, wheelDark ? .dark : .light)
    }

    private func blurCircles(_ geometry: LayoutWheelEditorGeometry, origin: CGPoint, scale: Double) -> [LayoutWheelEditorBlur.Circle] {
        // The overlay masks its blur 1 pt inside the drawn rim; children get their droplet's circle.
        var circles = [LayoutWheelEditorBlur.Circle(center: CGPoint(x: origin.x * scale, y: origin.y * scale),
            radius: (geometry.body.outerRadius - 1) * geometry.bodyScale * scale)]
        for sector in geometry.visibleFans {
            for index in wheel.group(at: sector).options.indices {
                let child = geometry.childPoint(sector, index: index)
                circles.append(.init(center: CGPoint(x: (child.x + origin.x) * scale, y: (child.y + origin.y) * scale),
                                     radius: LayoutWheelEditorGeometry.childSize / 2 * scale))
            }
        }
        return circles
    }

    @ViewBuilder private func canvas(_ geometry: LayoutWheelEditorGeometry, origin: CGPoint) -> some View {
        ZStack(alignment: .topLeading) {
            wheelBody(geometry, origin: origin)
            connectors(geometry, origin: origin)
            ForEach(Array(geometry.bands.enumerated()), id: \.offset) { _, band in
                ForEach(LayoutWheelSector.allCases, id: \.self) { sector in
                    sectorButton(band.item(sector), band: band, sector: sector, origin: origin)
                }
            }
            ForEach(Array(geometry.bands.enumerated()), id: \.offset) { _, band in
                ForEach(LayoutWheelSector.allCases, id: \.self) { sector in
                    icon(band.item(sector), sector: sector, radius: band.iconRadius, origin: origin, two: geometry.two)
                }
            }
            if geometry.grouped {
                ForEach(LayoutWheelSector.allCases.filter { !wheel.group(at: $0).options.isEmpty }, id: \.self) { sector in
                    chevron(sector, geometry: geometry, origin: origin)
                }
                ForEach(geometry.visibleFans, id: \.self) { sector in
                    ForEach(wheel.group(at: sector).options.indices, id: \.self) { index in
                        child(.child(sector, index), at: geometry.childPoint(sector, index: index), origin: origin,
                              geometry: geometry)
                    }
                }
            }
            centreLabel(geometry, origin: origin)
        }
    }

    @ViewBuilder private func wheelBody(_ geometry: LayoutWheelEditorGeometry, origin: CGPoint) -> some View {
        if let picture {
            let side = picture.diameter * geometry.bodyScale
            LayoutWheelSurfaceView(surface: picture.body)
                .frame(width: side, height: side)
                .position(origin)
                .allowsHitTesting(false)
        } else {
            // No Metal, or the still is not ready yet: a plain body in the same place.
            Canvas { context, _ in
                let rim = Path(ellipseIn: CGRect(x: origin.x - geometry.radius, y: origin.y - geometry.radius,
                                                 width: geometry.radius * 2, height: geometry.radius * 2))
                context.fill(rim, with: .color(wheelDark ? Color(white: 0.2).opacity(0.85) : Color(white: 0.96).opacity(0.85)))
                context.stroke(rim, with: .color(SettingsColor.separator), lineWidth: 1)
                var lines = Path()
                for sector in LayoutWheelSector.allCases {
                    let angle = Double(sector.rawValue) * 45 + 22.5
                    let a = LayoutWheelEditorGeometry.point(angle: angle, radius: geometry.hubRadius)
                    let b = LayoutWheelEditorGeometry.point(angle: angle, radius: geometry.radius)
                    lines.move(to: CGPoint(x: a.x + origin.x, y: a.y + origin.y))
                    lines.addLine(to: CGPoint(x: b.x + origin.x, y: b.y + origin.y))
                }
                if let step = geometry.stepRadius {
                    lines.addEllipse(in: CGRect(x: origin.x - step, y: origin.y - step, width: step * 2, height: step * 2))
                }
                lines.addEllipse(in: CGRect(x: origin.x - geometry.hubRadius, y: origin.y - geometry.hubRadius,
                                            width: geometry.hubRadius * 2, height: geometry.hubRadius * 2))
                context.stroke(lines, with: .color(SettingsColor.separator.opacity(0.6)), lineWidth: 1)
            }
            .allowsHitTesting(false)
        }
    }

    private func connectors(_ geometry: LayoutWheelEditorGeometry, origin: CGPoint) -> some View {
        Canvas { context, _ in
            for sector in geometry.visibleFans {
                var path = Path()
                let start = LayoutWheelEditorGeometry.point(angle: Double(sector.rawValue) * 45, radius: geometry.radius + 27)
                for index in wheel.group(at: sector).options.indices {
                    let end = geometry.childPoint(sector, index: index)
                    let dx = end.x - start.x, dy = end.y - start.y
                    let length = max(1, hypot(dx, dy))
                    path.move(to: CGPoint(x: start.x + origin.x, y: start.y + origin.y))
                    path.addLine(to: CGPoint(x: end.x - dx / length * 25 + origin.x, y: end.y - dy / length * 25 + origin.y))
                }
                let active = selection.group == sector
                context.stroke(path, with: .color(active ? Color.accentColor.opacity(0.6) : connector), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }

    private func sectorButton(_ item: LayoutWheelEditorSelection, band: LayoutWheelEditorGeometry.Band,
                              sector: LayoutWheelSector, origin: CGPoint) -> some View {
        let shape = LayoutWheelSectorShape(sector: sector, inner: band.inner + 0.75, outer: band.outer - 0.75, center: origin)
        let isSelected = selection == item
        let isParent: Bool = if case let .child(parent, _) = selection, item == .group(parent) { true } else { false }
        let fill: Color = isSelected ? highlightFill : isParent ? parentFill : hovered == item ? hoverFill : .clear
        return Button { select(item) } label: {
            ZStack {
                shape.fill(fill)
                if isSelected { shape.stroke(Color.accentColor, lineWidth: SettingsSelection.choiceRingWidth) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
        .help(itemHelp(item))
    }

    private func itemHelp(_ item: LayoutWheelEditorSelection) -> String {
        let label = item.centreLabel(in: wheel)
        return "\(label.title) · \(label.name)"
    }

    @ViewBuilder private func icon(_ item: LayoutWheelEditorSelection, sector: LayoutWheelSector, radius: Double,
                                   origin: CGPoint, two: Bool) -> some View {
        let point = LayoutWheelEditorGeometry.point(angle: Double(sector.rawValue) * 45, radius: radius)
        Group {
            if case let .group(sector) = item {
                let group = LayoutWheelGroup.at(sector)
                let hasFan = !wheel.group(at: sector).options.isEmpty
                VStack(spacing: 3) {
                    if let glyph = group.glyph(currentMode: currentMode) {
                        LayoutGlyphView(glyph, size: 28)
                    } else {
                        Image(systemName: group.symbolName).font(.system(size: 22, weight: .regular))
                    }
                    if hasFan { Circle().frame(width: 4, height: 4) }
                }
                .offset(y: hasFan ? 3 : 0)
            } else {
                LayoutWheelCommandIcon(command: item.command(in: wheel), size: two && item == .slot(.init(ring: .inner, sector: sector)) ? 20 : 24)
            }
        }
        .foregroundStyle(ink)
        .frame(width: LayoutWheelEditorGeometry.nodeSize, height: LayoutWheelEditorGeometry.nodeSize)
        .position(x: point.x + origin.x, y: point.y + origin.y)
        .allowsHitTesting(false)
    }

    private func chevron(_ sector: LayoutWheelSector, geometry: LayoutWheelEditorGeometry, origin: CGPoint) -> some View {
        let point = LayoutWheelEditorGeometry.point(angle: Double(sector.rawValue) * 45, radius: geometry.chevronRadius)
        let open = expanded.contains(sector)
        let title = "\(open ? "Collapse" : "Expand") \(LayoutWheelGroup.at(sector).title)"
        return Button { toggleFan(sector) } label: {
            Image(systemName: open ? "chevron.down" : "chevron.up")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ink.opacity(0.8))
                .frame(width: 24, height: 24)
                .background(Circle().fill(hoveredChevron == sector ? (wheelDark ? Color.white.opacity(0.14) : Color.white.opacity(0.45)) : .clear))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .rotationEffect(.degrees(Double(sector.rawValue) * 45))
        .onHover { hoveredChevron = $0 ? sector : (hoveredChevron == sector ? nil : hoveredChevron) }
        .help(title)
        .position(x: point.x + origin.x, y: point.y + origin.y)
    }

    private func child(_ item: LayoutWheelEditorSelection, at point: CGPoint, origin: CGPoint,
                       geometry: LayoutWheelEditorGeometry) -> some View {
        let size = LayoutWheelEditorGeometry.childSize
        let isSelected = selection == item
        let label = LayoutWheelSlot(command: item.command(in: wheel)).label
        return Button { select(item) } label: {
            ZStack {
                if let droplet = picture?.droplet {
                    // The droplet cut is its radius plus 1 pt; draw it so the droplet itself is 48 pt.
                    let side = size * (geometry.body.dropletRadius + 1) / geometry.body.dropletRadius
                    LayoutWheelSurfaceView(surface: droplet, circular: true).frame(width: side, height: side)
                } else {
                    Circle().fill(wheelDark ? Color(white: 0.2).opacity(0.85) : Color(white: 0.96).opacity(0.85))
                    Circle().strokeBorder(SettingsColor.separator, lineWidth: 1)
                }
                Circle().fill(hovered == item && !isSelected ? hoverFill : .clear).frame(width: size, height: size)
                LayoutWheelCommandIcon(command: item.command(in: wheel), size: 22).foregroundStyle(ink)
                if isSelected {
                    Circle().stroke(Color.accentColor, lineWidth: 1.75).frame(width: 53.2, height: 53.2)
                    Circle().stroke(Color.accentColor.opacity(0.45), lineWidth: 1.25).frame(width: 60.8, height: 60.8)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
        .help(label)
        .position(x: point.x + origin.x, y: point.y + origin.y)
    }

    private func centreLabel(_ geometry: LayoutWheelEditorGeometry, origin: CGPoint) -> some View {
        let label = (hovered ?? selection).centreLabel(in: wheel)
        return VStack(spacing: 3) {
            Text(label.title).font(.system(size: 12)).foregroundStyle(secondaryInk)
            Text(label.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(ink)
                .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.8)
        }
        .frame(width: geometry.hubRadius * 1.72, height: geometry.hubRadius * 1.8)
        .position(origin)
        .allowsHitTesting(false)
    }
}

/// The overlay's blur, masked to the wheel and its fan droplets. It blurs the editor's own desk
/// backdrop (within the window), in the materials the overlay uses: popover in Light, HUD in Dark.
struct LayoutWheelEditorBlur: NSViewRepresentable {
    struct Circle: Equatable {
        var center: CGPoint
        var radius: Double
    }

    /// Circles in top-left points of a view of `canvasSize`.
    let circles: [Circle]
    let canvasSize: CGSize
    let dark: Bool
    let alpha: Double

    func makeNSView(context: Context) -> LayoutWheelEditorBlurView { LayoutWheelEditorBlurView() }

    func updateNSView(_ view: LayoutWheelEditorBlurView, context: Context) {
        view.material = dark ? .hudWindow : .popover
        if abs(view.alphaValue - alpha) > 0.001 { view.alphaValue = alpha }
        view.setCircles(circles, canvasSize: canvasSize)
    }
}

/// The blur view rebuilds its mask in `layout()`, from the bounds it has then. SwiftUI can pass new
/// circles before it gives the view its new size (a fan opens and the canvas grows), so the circles
/// keep the size they were measured in and scale to the current bounds.
final class LayoutWheelEditorBlurView: NSVisualEffectView {
    private(set) var circles: [LayoutWheelEditorBlur.Circle] = []
    private var canvasSize: CGSize = .zero
    private let maskLayer = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.mask = maskLayer
    }

    required init?(coder: NSCoder) { nil }

    func setCircles(_ circles: [LayoutWheelEditorBlur.Circle], canvasSize: CGSize) {
        guard circles != self.circles || canvasSize != self.canvasSize else { return }
        self.circles = circles
        self.canvasSize = canvasSize
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if layer?.mask !== maskLayer { layer?.mask = maskLayer }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.frame = bounds
        maskLayer.path = maskPath
        CATransaction.commit()
    }

    /// The mask for the current bounds, bottom-up because the view is not flipped.
    var maskPath: CGPath {
        let path = CGMutablePath()
        guard canvasSize.width > 0, canvasSize.height > 0 else { return path }
        let sx = bounds.width / canvasSize.width, sy = bounds.height / canvasSize.height
        for circle in circles where circle.radius > 0 {
            let rx = circle.radius * sx, ry = circle.radius * sy
            path.addEllipse(in: CGRect(x: circle.center.x * sx - rx, y: bounds.height - circle.center.y * sy - ry,
                                       width: rx * 2, height: ry * 2))
        }
        return path
    }
}

/// Shows a renderer still as layer contents: Core Animation draws the IOSurface itself, with no
/// bitmap copy. `circular` clips it to a circle, for a fan droplet.
struct LayoutWheelSurfaceView: NSViewRepresentable {
    let surface: IOSurface
    var circular = false

    func makeNSView(context: Context) -> SurfaceLayerView { SurfaceLayerView() }

    func updateNSView(_ view: SurfaceLayerView, context: Context) {
        view.show(surface, circular: circular)
    }

    static func dismantleNSView(_ view: SurfaceLayerView, coordinator: ()) {
        view.release()
    }

    /// Holds the surface only while its window is open. Settings keeps its window, and SwiftUI may not
    /// update a view in a closed window, so the view lets go of the surface itself when the window
    /// closes. Reopening renders a new still, which SwiftUI then shows here.
    final class SurfaceLayerView: NSView {
        private var circular = false
        private weak var observedWindow: NSWindow?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.contentsGravity = .resize
            layer?.minificationFilter = .trilinear
        }

        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ surface: IOSurface, circular: Bool) {
            if layer?.contents as AnyObject? !== surface { layer?.contents = surface }
            self.circular = circular
            needsLayout = true
        }

        /// Drops the surface so its memory goes as soon as nothing else holds it.
        func release() { layer?.contents = nil }

        var showsSurface: Bool { layer?.contents != nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== observedWindow else { return }
            if let observedWindow {
                NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: observedWindow)
            }
            observedWindow = window
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                                       name: NSWindow.willCloseNotification, object: window)
            } else {
                release()
            }
        }

        @objc private func windowWillClose(_ note: Notification) { release() }

        override func layout() {
            super.layout()
            layer?.cornerRadius = circular ? min(bounds.width, bounds.height) / 2 : 0
            layer?.masksToBounds = circular
        }
    }
}

/// A small desktop behind the wheel, so its glass has something to show. It follows the Settings
/// appearance; the wheel keeps its own.
struct LayoutWheelDesk: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let side = max(size.width, size.height)
            ZStack {
                if colorScheme == .dark {
                    LinearGradient(stops: [.init(color: rgb(0x3B4654), location: 0), .init(color: rgb(0x27313B), location: 0.46),
                                           .init(color: rgb(0x141B22), location: 1)],
                                   startPoint: UnitPoint(x: 0.4, y: 0), endPoint: UnitPoint(x: 0.6, y: 1))
                    glow(rgb(0x8094B2, 0.62), at: UnitPoint(x: 0.2, y: 0.06), radius: side * 0.62)
                    glow(rgb(0x286268, 0.66), at: UnitPoint(x: 0.9, y: 0.96), radius: side * 0.6)
                    glow(rgb(0x705696, 0.42), at: UnitPoint(x: 0.84, y: 0.16), radius: side * 0.44)
                } else {
                    LinearGradient(stops: [.init(color: rgb(0xA7C7EA), location: 0), .init(color: rgb(0xC8DBEE), location: 0.48),
                                           .init(color: rgb(0xDFE6EA), location: 0.72), .init(color: rgb(0xC2D5C6), location: 1)],
                                   startPoint: UnitPoint(x: 0.45, y: 0), endPoint: UnitPoint(x: 0.55, y: 1))
                    glow(Color.white.opacity(0.96), at: UnitPoint(x: 0.18, y: 0), radius: side * 0.67)
                    glow(rgb(0x92C4A8, 0.78), at: UnitPoint(x: 0.92, y: 0.96), radius: side * 0.58)
                    glow(rgb(0xC6B2EA, 0.6), at: UnitPoint(x: 0.86, y: 0.12), radius: side * 0.49)
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private func glow(_ color: Color, at center: UnitPoint, radius: Double) -> some View {
        RadialGradient(colors: [color, color.opacity(0)], center: center, startRadius: 0, endRadius: radius * 0.7)
    }

    private func rgb(_ hex: UInt32, _ alpha: Double = 1) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

struct LayoutWheelCommandIcon: View {
    let command: LayoutWheelCommand?
    var size: CGFloat = 16
    var body: some View {
        let slot = LayoutWheelSlot(command: command)
        Group {
            if let glyph = slot.glyph {
                LayoutGlyphView(glyph, size: size * 1.265)
            } else if case let .windowAction(action) = command {
                LayoutWheelActionGlyph(action: action, tint: .primary, fontSize: size)
            } else {
                Image(systemName: slot.symbolName).font(.system(size: size, weight: .regular))
            }
        }
        .frame(width: size * 1.3, height: size * 1.3)
    }
}

struct LayoutWheelCommandPicker: View {
    let choose: (LayoutWheelCommand?) -> Void
    @State private var query = ""

    static let commands: [LayoutWheelCommand?] = [nil]
        + LayoutWheelActionGroup.groupedActions.map { .windowAction($0) }
        + [.windowAction(.showTabBar), .repairBento]
        + LayoutMode.allCases.map { .setMode($0) }
        + TabbedPreset.allCases.map { .chooseLayout($0) }

    static func matches(_ query: String) -> [LayoutWheelCommand?] {
        commands.filter { query.isEmpty || LayoutWheelSlot(command: $0).label.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Search commands", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Self.matches(query), id: \.self) { command in
                        Button { choose(command) } label: {
                            HStack(spacing: 10) {
                                LayoutWheelCommandIcon(command: command)
                                Text(LayoutWheelSlot(command: command).label)
                                Spacer(minLength: 0)
                            }
                            .padding(6).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if Self.matches(query).isEmpty { Text("No commands match.").foregroundStyle(.secondary).padding(6) }
                }
            }
        }
        .padding(16).frame(width: 290, height: 330)
    }
}
