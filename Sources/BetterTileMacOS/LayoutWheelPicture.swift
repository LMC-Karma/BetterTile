// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore

/// A small picture of a wheel's contents: its rings and what each slot holds.
/// The preset cards show the slots' own icons. A menu is too small for them, so
/// there a slot is a dot: strong for a window action, light for another command.
public struct LayoutWheelPicture: Equatable, Sendable {
    struct Slot: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case window, other, empty }
        var icon: Icon
        var kind: Kind
        var hasFan = false
    }

    enum Icon: Equatable, Sendable {
        case glyph(LayoutGlyph)
        case partition(WindowActionPartitionGlyph)
        case symbol(String)
    }

    /// Inner ring first, each clockwise from the top.
    let rings: [[Slot]]
    let isGrouped: Bool

    public init(_ wheel: LayoutWheelConfiguration) {
        isGrouped = wheel.style == .grouped
        let commands = LayoutWheelSector.allCases.map { sector in
            (inner: wheel.command(at: .init(ring: .inner, sector: sector)), outer: wheel.command(at: .init(ring: .outer, sector: sector)))
        }
        let groups = LayoutWheelSector.allCases.map { Self.group($0, in: wheel) }
        switch (wheel.style, wheel.levelCount) {
        case (.grouped, .one): rings = [groups]
        case (.grouped, .two): rings = [commands.map { Self.slot($0.inner) }, groups]
        case (_, .one): rings = [commands.map { Self.slot($0.inner) }]
        case (_, .two): rings = [commands.map { Self.slot($0.inner) }, commands.map { Self.slot($0.outer) }]
        }
    }

    private static func slot(_ command: LayoutWheelCommand?) -> Slot {
        let slot = LayoutWheelSlot(command: command)
        let icon: Icon = if let glyph = slot.glyph {
            .glyph(glyph)
        } else if let partition = slot.windowAction.flatMap({ WindowActionPartitionGlyph.actions[$0] }) {
            .partition(partition)
        } else {
            .symbol(slot.symbolName)
        }
        return Slot(icon: icon, kind: slot.isEmpty ? .empty : slot.windowAction != nil ? .window : .other)
    }

    private static func group(_ sector: LayoutWheelSector, in wheel: LayoutWheelConfiguration) -> Slot {
        let group = LayoutWheelGroup.at(sector), contents = wheel.group(at: sector)
        let commands = ([contents.quickAction] + contents.options).compactMap { $0 }
        let isWindow = commands.contains { if case .windowAction = $0 { true } else { false } }
        return Slot(icon: group.glyph(currentMode: nil).map(Icon.glyph) ?? .symbol(group.symbolName),
                    kind: commands.isEmpty ? .empty : isWindow ? .window : .other, hasFan: !contents.options.isEmpty)
    }

    // MARK: Geometry

    /// Radii as parts of the picture's radius. The hub is smaller than in the
    /// real wheel, because it holds no name here.
    struct Metrics {
        var rim: Double
        /// The edges of the rings from the hub outwards. The last one is the rim.
        var edges: [Double]
        var iconRadii: [Double]
        var iconSizes: [Double]
    }

    var metrics: Metrics {
        return rings.count == 1
            ? .init(rim: rim, edges: [0.34, 1].map { $0 * rim }, iconRadii: [0.68 * rim], iconSizes: [0.27 * rim])
            : .init(rim: rim, edges: [0.22, 0.6, 1].map { $0 * rim }, iconRadii: [0.42 * rim, 0.8 * rim], iconSizes: [0.2 * rim, 0.225 * rim])
    }

    /// The wheel's edge. Outside it is room for the dots that stand for the fans of Grouped.
    public var rim: Double { isGrouped ? 0.92 : 1 }

    // MARK: Drawing

    /// The picture of a card: every slot with its own icon. A template that draws itself at the scale of its surface.
    public func cardImage(side: CGFloat) -> NSImage {
        Self.template(side: side) { context in
            let radius = side / 2, metrics = metrics
            for (ring, slots) in rings.enumerated() {
                for (index, slot) in slots.enumerated() {
                    let angle = Self.angle(index)
                    draw(slot, at: angle, radius: metrics.iconRadii[ring] * radius, size: metrics.iconSizes[ring] * radius, in: context)
                    guard slot.hasFan else { continue }
                    let dot = 0.03 * radius, far = radius - dot
                    context.setFillColor(gray: 0, alpha: 0.5)
                    context.fillEllipse(in: CGRect(x: cos(angle) * far - dot, y: sin(angle) * far - dot, width: dot * 2, height: dot * 2))
                }
            }
            drawEdges(metrics, radius: radius, in: context)
        }
    }

    /// The picture of a menu item, as light as the symbols beside it: the rim of the wheel, and a dot
    /// for each command. Icons, and solid slots, are too small or too heavy here.
    public func menuImage() -> NSImage {
        Self.template(side: Self.menuSide) { context in
            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineWidth(1)
            context.strokeEllipse(in: CGRect(x: -7.5, y: -7.5, width: 15, height: 15))
            let dots: [(radius: CGFloat, size: CGFloat)] = rings.count == 1 ? [(4.6, 2.4)] : [(2.2, 1.5), (5.2, 1.9)]
            for (slots, dot) in zip(rings, dots) {
                for (index, slot) in slots.enumerated() where slot.kind != .empty {
                    context.setFillColor(gray: 0, alpha: slot.kind == .window ? 1 : 0.35)
                    let angle = Self.angle(index)
                    context.fillEllipse(in: CGRect(x: cos(angle) * dot.radius - dot.size / 2, y: sin(angle) * dot.radius - dot.size / 2,
                                                   width: dot.size, height: dot.size))
                }
            }
        }
    }

    private static let menuSide: CGFloat = 18
    /// The first slot is at the top, and the others follow clockwise.
    private static func angle(_ index: Int) -> Double { Double(index) * .pi / 4 - .pi / 2 }

    /// AppKit can call the drawing handler on any thread, so nothing in it needs the main actor.
    private static func template(side: CGFloat, _ draw: @escaping @Sendable (CGContext) -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: side / 2, y: side / 2)
            draw(context)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The lines between the slots.
    private func drawEdges(_ metrics: Metrics, radius: CGFloat, in context: CGContext) {
        context.setStrokeColor(gray: 0, alpha: 0.13)
        context.setLineWidth(0.75)
        for index in 0..<8 {
            let angle = (Double(index) + 0.5) * .pi / 4
            context.move(to: CGPoint(x: cos(angle) * metrics.edges[0] * radius, y: sin(angle) * metrics.edges[0] * radius))
            context.addLine(to: CGPoint(x: cos(angle) * metrics.rim * radius, y: sin(angle) * metrics.rim * radius))
        }
        for edge in metrics.edges.dropLast() {
            context.addEllipse(in: CGRect(x: -edge * radius, y: -edge * radius, width: edge * radius * 2, height: edge * radius * 2))
        }
        context.strokePath()
    }

    private func draw(_ slot: Slot, at angle: Double, radius: CGFloat, size: CGFloat, in context: CGContext) {
        let center = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
        guard slot.kind != .empty else {
            let dot = max(0.75, size * 0.09)
            context.setFillColor(gray: 0, alpha: 0.35)
            context.fillEllipse(in: CGRect(x: center.x - dot, y: center.y - dot, width: dot * 2, height: dot * 2))
            return
        }
        switch slot.icon {
        case let .glyph(glyph):
            let canvas = CGFloat(LayoutGlyph.canvasSize(besideSymbolSize: Double(size)))
            glyph.stroke(in: context, origin: CGPoint(x: center.x - canvas / 2, y: center.y - canvas / 2),
                         canvasSize: canvas, weight: .semibold, color: NSColor.black.cgColor, flipped: true)
        case let .partition(glyph):
            let canvas = WindowActionPartitionGlyph.canvasSize(pointSize: size, weight: .semibold)
            let scale = max(1, hypot(context.ctm.a, context.ctm.b))
            context.saveGState()
            context.translateBy(x: center.x - canvas.width / 2, y: center.y - canvas.height / 2)
            glyph.drawing(pointSize: size, weight: .semibold, displayScale: scale).draw(in: context)
            context.restoreGState()
        case let .symbol(name):
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .semibold).applying(.preferringMonochrome()))
            guard let image else { return }
            // The widest symbols would reach over the rim.
            let scale = min(1, size * 1.4 / image.size.width), width = image.size.width * scale, height = image.size.height * scale
            image.draw(in: CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
