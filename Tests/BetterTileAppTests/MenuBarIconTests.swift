import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// Renders a template image as black ink on a clear bitmap at `scale`, top row first.
@MainActor private func render(_ image: NSImage, scale: Int) throws -> NSBitmapImageRep {
    let size = image.size
    let rep = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ))
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

/// The alpha at a point on the canvas, in top-left points.
private func alpha(_ rep: NSBitmapImageRep, at point: CGPoint) -> Int {
    let scale = CGFloat(rep.pixelsWide) / rep.size.width
    var pixel = [Int](repeating: 0, count: 4)
    rep.getPixel(&pixel, atX: Int(point.x * scale), y: Int(point.y * scale))
    return pixel[3]
}

private func alphaValues(_ rep: NSBitmapImageRep) -> [Int] {
    var values: [Int] = []
    var pixel = [Int](repeating: 0, count: 4)
    for y in 0 ..< rep.pixelsHigh {
        for x in 0 ..< rep.pixelsWide {
            rep.getPixel(&pixel, atX: x, y: y)
            values.append(pixel[3])
        }
    }
    return values
}

/// What the status button shows of an image: its size, alignment rect, template flag and pixels.
@MainActor private struct ImageSignature: Equatable {
    let size: CGSize
    let alignmentRect: CGRect
    let isTemplate: Bool
    let pixels1x: [Int]
    let pixels2x: [Int]

    init(_ image: NSImage) throws {
        size = image.size
        alignmentRect = image.alignmentRect
        isTemplate = image.isTemplate
        pixels1x = alphaValues(try render(image, scale: 1))
        pixels2x = alphaValues(try render(image, scale: 2))
    }
}

@MainActor @Suite(.appTestApplication) struct MenuBarIconStyleTests {
    @Test func stylesKeepTheirStoredValuesTitlesAndOrder() {
        #expect(MenuBarIconStyle.defaultsKey == "BetterTileMenuBarIcon")
        #expect(MenuBarIconStyle.allCases.map(\.rawValue) == ["classic", "filled", "outline", "small", "framed"])
        #expect(MenuBarIconStyle.allCases.map(\.title) == ["Classic", "Filled", "Outline", "Small", "Framed"])
        #expect(MenuBarIconStyle.defaultStyle == .classic)
    }

    /// Existing users have no stored value. They keep today's icon without a migration.
    @Test(arguments: [nil, "", "panes", "Filled", "unknown-future-style"] as [String?])
    func missingOrUnknownValuesSelectClassic(rawValue: String?) {
        let defaults = MemoryDefaults()
        if let rawValue { defaults.set(rawValue, forKey: MenuBarIconStyle.defaultsKey) }
        #expect(MenuBarIconStyle.selected(in: defaults) == .classic)
    }

    @Test(arguments: MenuBarIconStyle.allCases)
    func storedValuesSelectTheirStyle(style: MenuBarIconStyle) {
        let defaults = MemoryDefaults()
        defaults.set(style.rawValue, forKey: MenuBarIconStyle.defaultsKey)
        #expect(MenuBarIconStyle.selected(in: defaults) == style)
    }

    /// Every edge sits on a whole point, so it lands on a pixel edge at 1x and 2x, inside the canvas.
    @Test(arguments: MenuBarIconStyle.allCases.filter { $0 != .classic })
    func drawnGeometryIsPixelAlignedInsideTheCanvas(style: MenuBarIconStyle) {
        let canvas = CGRect(origin: .zero, size: MenuBarIconImage.canvas)
        #expect(!style.shapes.isEmpty)
        for shape in style.shapes {
            for edge in [shape.rect.minX, shape.rect.maxX, shape.rect.minY, shape.rect.maxY] {
                #expect(edge == edge.rounded(), "\(style) edge \(edge) is not on a whole point")
            }
            #expect(canvas.contains(shape.rect))
            if let stroke = shape.stroke { #expect(stroke == 1) }
        }
        #expect(MenuBarIconStyle.classic.shapes.isEmpty)
    }

    @Test func drawnGeometryMatchesTheIconSet() {
        #expect(MenuBarIconStyle.filled.shapes == [
            MenuBarIconShape(rect: CGRect(x: 3, y: 3, width: 9, height: 5), radius: 1.5),
            MenuBarIconShape(rect: CGRect(x: 3, y: 10, width: 9, height: 5), radius: 1.5),
            MenuBarIconShape(rect: CGRect(x: 14, y: 3, width: 5, height: 12), radius: 1.5),
        ])
        #expect(MenuBarIconStyle.outline.shapes.map(\.rect) == MenuBarIconShape.panes)
        #expect(MenuBarIconStyle.outline.shapes.allSatisfy { $0.stroke == 1 && $0.radius == 1.5 })
        #expect(MenuBarIconStyle.small.shapes.map(\.rect) == MenuBarIconShape.smallPanes)
        #expect(MenuBarIconStyle.framed.shapes.first == MenuBarIconShape(
            rect: CGRect(x: 1, y: 1, width: 20, height: 16), radius: 3.5, stroke: 1))
        #expect(Array(MenuBarIconStyle.framed.shapes.dropFirst()) == MenuBarIconStyle.small.shapes)
    }

    /// Every image is a template with its description: the redrawn Classic Arrow image and the Arrow
    /// icon canvas included. Drawn styles and Arrow icon use the 22 × 18 canvas; Classic keeps the
    /// symbol's own size.
    @Test(arguments: MenuBarIconStyle.allCases, MenuBarUpdateMark.allCases)
    func imagesAreTemplatesWithTheirDescription(style: MenuBarIconStyle, mark: MenuBarUpdateMark) throws {
        let symbol = try #require(MenuBarIconImage.classicSymbol(description: nil))
        for updateAvailable in [false, true] {
            let description = MenuBarIconImage.accessibilityDescription(updateVersion: updateAvailable ? "9.9" : nil)
            let image = MenuBarIconImage.image(style: style, mark: mark, updateAvailable: updateAvailable, description: description)
            #expect(image.isTemplate)
            #expect(image.accessibilityDescription == description)
            let canvas = style != .classic || (updateAvailable && mark == .arrowIcon)
            #expect(image.size == (canvas ? CGSize(width: 22, height: 18) : symbol.size), "\(style) \(mark) \(updateAvailable)")
        }
    }

    @Test func descriptionsMatchTheEarlierStatusItem() {
        #expect(MenuBarIconImage.accessibilityDescription(updateVersion: "1.2.3") == "BetterTile update available, version 1.2.3")
        #expect(!MenuBarIconImage.accessibilityDescription(updateVersion: nil).isEmpty)
    }

    /// Solid edges are fully inked just inside and clear just outside, at 1x and 2x.
    @Test(arguments: [MenuBarIconStyle.filled, .small], [1, 2])
    func solidStylesRenderCrispEdges(style: MenuBarIconStyle, scale: Int) throws {
        let rep = try render(MenuBarIconImage.image(style: style, updateAvailable: false), scale: scale)
        let half = 0.5 / CGFloat(scale)
        for shape in style.shapes {
            let rect = shape.rect
            let midX = rect.midX, midY = rect.midY
            #expect(alpha(rep, at: CGPoint(x: midX, y: rect.minY + half)) == 255)
            #expect(alpha(rep, at: CGPoint(x: midX, y: rect.minY - half)) == 0)
            #expect(alpha(rep, at: CGPoint(x: midX, y: rect.maxY - half)) == 255)
            #expect(alpha(rep, at: CGPoint(x: midX, y: rect.maxY + half)) == 0)
            #expect(alpha(rep, at: CGPoint(x: rect.minX + half, y: midY)) == 255)
            #expect(alpha(rep, at: CGPoint(x: rect.minX - half, y: midY)) == 0)
            #expect(alpha(rep, at: CGPoint(x: rect.maxX - half, y: midY)) == 255)
            #expect(alpha(rep, at: CGPoint(x: rect.maxX + half, y: midY)) == 0)
        }
    }

    @Test(arguments: [1, 2])
    func outlinesAreOnePointRings(scale: Int) throws {
        let rep = try render(MenuBarIconImage.image(style: .outline, updateAvailable: false), scale: scale)
        let half = 0.5 / CGFloat(scale)
        for rect in MenuBarIconShape.panes {
            #expect(alpha(rep, at: CGPoint(x: rect.midX, y: rect.minY + half)) == 255)
            #expect(alpha(rep, at: CGPoint(x: rect.midX, y: rect.minY + 1 - half)) == 255)
            #expect(alpha(rep, at: CGPoint(x: rect.midX, y: rect.minY + 1 + half)) == 0)
            #expect(alpha(rep, at: CGPoint(x: rect.midX, y: rect.midY)) == 0)
        }
    }

    /// Blue dot: the update image clears a radius-3 circle at (20, 2). It removes ink from Filled,
    /// Outline and Framed; Small and Classic do not reach the circle, so their images stay the same.
    /// Arrow: every style, Classic included, clears a radius-5.5 circle at the Arrow badge centre.
    /// Classic clears a radius-6.5 circle at 1x.
    @Test(arguments: MenuBarIconStyle.allCases, [(MenuBarUpdateMark.dot, 1), (.dot, 2), (.arrow, 1), (.arrow, 2)])
    func updateImagesCutTheMarkAtTheBadge(style: MenuBarIconStyle, markAndScale: (MenuBarUpdateMark, Int)) throws {
        let (mark, scale) = markAndScale
        let normal = try render(MenuBarIconImage.image(style: style, mark: mark, updateAvailable: false), scale: scale)
        let image = MenuBarIconImage.image(style: style, mark: mark, updateAvailable: true)
        let update = try render(image, scale: scale)
        let normalInk = alphaValues(normal), updateInk = alphaValues(update)
        switch (mark, style) {
        case (.dot, .small), (.dot, .classic):
            #expect(updateInk == normalInk)
            return
        default:
            #expect(updateInk.reduce(0, +) < normalInk.reduce(0, +))
        }
        // Inside the cut circle nothing is drawn, with a margin for edge antialiasing.
        let centre = mark == .dot ? MenuBarIconImage.updateCentre : MenuBarIconImage.badgeCentre(.arrow, in: image)
        let growth = scale == 1 && style == .classic ? MenuBarIconImage.classicArrowCutGrowthAt1x : 0
        let radius = mark == .dot ? MenuBarIconImage.cutRadius : MenuBarIconImage.arrowCutRadius + growth
        if mark == .arrow { #expect(radius == (scale == 1 && style == .classic ? 6.5 : 5.5)) }
        if style != .classic, mark == .arrow { #expect(centre == CGPoint(x: 18.5, y: 14)) }
        let step = 1 / CGFloat(scale)
        for y in stride(from: step / 2, to: image.size.height, by: step) {
            for x in stride(from: step / 2, to: image.size.width, by: step) {
                guard hypot(x - centre.x, y - centre.y) < radius - step else { continue }
                #expect(alpha(update, at: CGPoint(x: x, y: y)) == 0, "\(style) has ink inside the cut at (\(x), \(y))")
            }
        }
    }

    /// Classic is today's SF Symbol, unchanged in both states, for Blue dot and None.
    @Test(arguments: [MenuBarUpdateMark.dot, .off])
    func classicIsTheEarlierSymbol(mark: MenuBarUpdateMark) throws {
        let symbol = try #require(NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        let classic = MenuBarIconImage.image(style: .classic, mark: mark, updateAvailable: false)
        #expect(classic.size == symbol.size)
        #expect(try alphaValues(render(classic, scale: 2)) == alphaValues(render(symbol, scale: 2)))
        let update = MenuBarIconImage.image(style: .classic, mark: mark, updateAvailable: true)
        #expect(update.size == symbol.size)
        #expect(try alphaValues(render(update, scale: 2)) == alphaValues(render(symbol, scale: 2)))
    }

    @Test func visibilityShowsRepairOnlyBesideTheMenuBarIcon() {
        let cases: [(Bool, Bool, Bool, Bool)] = [
            (true, true, true, true), (true, false, true, false), (false, true, false, false), (false, false, false, false),
        ]
        for (icon, repair, main, shownRepair) in cases {
            let visibility = MenuBarItemVisibility(showMenuBarIcon: icon, showRepair: repair)
            #expect(visibility.main == main)
            #expect(visibility.repair == shownRepair)
            var configuration = BetterTileConfiguration()
            configuration.showMenuBarIcon = icon
            configuration.showRepairMenuBarItem = repair
            #expect(MenuBarItemVisibility(configuration) == visibility)
        }
    }

    /// The dot centre is the image centre plus (9, -7) top-left points: (20, 2) on the 22 × 18 canvas.
    /// The Arrow badge centre is the image centre plus (7.5, 5): (18.5, 14), bottom right.
    @Test func badgeFramesSitOnTheCutInBothCoordinateSystems() {
        let image = CGRect(x: 1, y: 3, width: 22, height: 18)
        #expect(MenuBarUpdateBadgeView.frame(kind: .dot, imageRect: image, isFlipped: true) == CGRect(x: 19, y: 3, width: 4, height: 4))
        #expect(MenuBarUpdateBadgeView.frame(kind: .dot, imageRect: image, isFlipped: false) == CGRect(x: 19, y: 17, width: 4, height: 4))
        #expect(MenuBarUpdateBadgeView.frame(kind: .arrow, imageRect: image, isFlipped: true)
            == CGRect(x: 15, y: 12.5, width: 9, height: 9))
        #expect(MenuBarUpdateBadgeView.frame(kind: .arrow, imageRect: image, isFlipped: false)
            == CGRect(x: 15, y: 2.5, width: 9, height: 9))
        let canvas = CGRect(origin: .zero, size: MenuBarIconImage.canvas)
        #expect(MenuBarIconImage.badgeCentre(.dot, imageSize: canvas.size, alignmentRect: canvas) == MenuBarIconImage.updateCentre)
        #expect(MenuBarIconImage.badgeCentre(.arrow, imageSize: canvas.size, alignmentRect: canvas) == CGPoint(x: 18.5, y: 14))
        #expect(MenuBarUpdateBadgeView.Kind.dot.diameter == 4)
        #expect(MenuBarUpdateBadgeView.Kind.arrow.diameter == 9)
    }

    /// The Classic symbol's size and alignment rect differ between macOS versions, so the badge centre
    /// comes from the running system's symbol: the alignment-rect centre plus (7.5, 5) top-left points.
    /// The redrawn Arrow image keeps the symbol's size and alignment rect.
    @Test func classicBadgeCentreFollowsTheAlignmentRect() throws {
        let symbol = try #require(MenuBarIconImage.classicSymbol(description: nil))
        let alignment = symbol.alignmentRect
        let expected = CGPoint(x: alignment.midX + 7.5, y: symbol.size.height - alignment.midY + 5)
        #expect(MenuBarIconImage.badgeCentre(.arrow, in: symbol) == expected)
        let arrow = MenuBarIconImage.image(style: .classic, mark: .arrow, updateAvailable: true)
        #expect(arrow.size == symbol.size)
        #expect(arrow.alignmentRect == alignment)
        #expect(MenuBarIconImage.badgeCentre(.arrow, in: arrow) == expected)
    }

    /// Classic at 13 pt semibold measures 22 × 15 with alignment rect (0, 2.5, 21.5, 9) on macOS 26.6
    /// and macOS 27, and 23 × 15 with (0, 3, 23, 9) on macOS 26.7 (bottom-left points). Both sets run
    /// on every system.
    @Test(arguments: [
        (CGSize(width: 22, height: 15), CGRect(x: 0, y: 2.5, width: 21.5, height: 9), CGPoint(x: 18.25, y: 13)),
        (CGSize(width: 23, height: 15), CGRect(x: 0, y: 3, width: 23, height: 9), CGPoint(x: 19, y: 12.5)),
    ])
    func arrowBadgeCentreForBothClassicMetrics(metrics: (size: CGSize, alignmentRect: CGRect, centre: CGPoint)) {
        #expect(MenuBarIconImage.badgeCentre(.arrow, imageSize: metrics.size, alignmentRect: metrics.alignmentRect)
            == metrics.centre)
    }

    /// The tile badge uses the same centre as the cut. For Classic, SwiftUI lays out the full symbol
    /// image, so the badge sits at the alignment-rect centre plus the offset, not at the image centre.
    @Test func tileBadgeOverlayUsesTheCutCentre() throws {
        let symbol = try #require(MenuBarIconImage.classicSymbol(description: nil))
        let midX = symbol.alignmentRect.midX, midY = symbol.size.height - symbol.alignmentRect.midY
        let classicArrow = MenuBarIconImage.image(style: .classic, mark: .arrow, updateAvailable: true)
        #expect(MenuBarUpdateBadge.origin(.arrow, in: classicArrow) == CGPoint(x: midX + 7.5 - 4.5, y: midY + 5 - 4.5))
        let classicDot = MenuBarIconImage.image(style: .classic, mark: .dot, updateAvailable: true)
        #expect(MenuBarUpdateBadge.origin(.dot, in: classicDot) == CGPoint(x: midX + 9 - 2, y: midY - 7 - 2))
        let filledArrow = MenuBarIconImage.image(style: .filled, mark: .arrow, updateAvailable: true)
        #expect(MenuBarUpdateBadge.origin(.arrow, in: filledArrow) == CGPoint(x: 14, y: 9.5))
    }

    @Test(arguments: MenuBarUpdateBadgeView.Kind.allCases)
    func updateBadgeIsBlueNeverTakesClicksAndFollowsAResize(kind: MenuBarUpdateBadgeView.Kind) throws {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        button.image = MenuBarIconImage.image(style: .filled, mark: kind == .dot ? .dot : .arrow, updateAvailable: true)
        button.imagePosition = .imageOnly
        button.isBordered = false
        let badge = MenuBarUpdateBadgeView(kind: kind)
        button.addSubview(badge)
        badge.backingScale = 2
        badge.place(on: button)
        #expect(badge.frame.size == CGSize(width: kind.diameter, height: kind.diameter))
        #expect(badge.hitTest(NSPoint(x: badge.frame.midX, y: badge.frame.midY)) == nil)
        #expect(!badge.isAccessibilityElement())
        #expect(button.bounds.contains(badge.frame))
        let side = Int(kind.diameter) * 2
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = badge.bounds.size
        badge.appearance = NSAppearance(named: .aqua)
        badge.cacheDisplay(in: badge.bounds, to: rep)
        // The dot is blue in the middle; the Arrow badge is blue beside its white stem.
        let blue = try #require(rep.colorAt(x: kind == .dot ? side / 2 : 3, y: side / 2)?.usingColorSpace(.sRGB))
        #expect(blue.blueComponent > 0.9 && blue.redComponent < 0.2 && blue.alphaComponent > 0.99)

        // A wider button moves its image 3 pt to the right. The badge follows without another render.
        let before = badge.frame
        button.setFrameSize(NSSize(width: 30, height: 22))
        let reference = MenuBarUpdateBadgeView(kind: kind)
        reference.backingScale = 2
        reference.place(on: button)
        #expect(badge.frame == reference.frame)
        #expect(badge.badgeCentre == reference.badgeCentre)
        #expect(badge.frame.minX == before.minX + 3)
    }

    /// The status item's window moves from a 2x display to a 1x display. The same Arrow badge snaps
    /// to the 1x pixels and keeps the exact centre, without a new render of the status item.
    @Test(arguments: [false, true])
    func arrowBadgeSnapsAgainWhenTheBackingScaleChanges(flipped: Bool) throws {
        let button = TestStatusButton(frame: NSRect(x: 0, y: 0, width: 22.5, height: 22), flipped: flipped)
        button.image = MenuBarIconImage.image(style: .classic, mark: .arrow, updateAvailable: true)
        let badge = MenuBarUpdateBadgeView(kind: .arrow)
        button.addSubview(badge)
        badge.backingScale = 2
        badge.place(on: button)
        let imageRect = try #require(button.cell?.imageRect(forBounds: button.bounds))
        let exact = MenuBarUpdateBadgeView.frame(kind: .arrow, imageRect: imageRect, isFlipped: flipped)
        let at2x = MenuBarUpdateBadgeView.snappedOutward(exact, backingScale: 2)
        let at1x = MenuBarUpdateBadgeView.snappedOutward(exact, backingScale: 1)
        try #require(at1x != at2x, "the test needs a badge that snaps differently at 1x and 2x")
        #expect(badge.frame == at2x)

        badge.backingScale = 1
        badge.viewDidChangeBackingProperties()
        #expect(badge.frame == at1x)
        let centre = badge.convert(try #require(badge.badgeCentre), to: button)
        #expect(abs(centre.x - exact.midX) < 0.001 && abs(centre.y - exact.midY) < 0.001)
    }

    /// At 1x the Arrow badge's stem is one pure white pixel column, for every style and both button
    /// orientations, while the circle stays centred on the cut. Before the arrow moved to a pixel
    /// centre, the stem could fall on the line between two columns and draw two grey columns.
    @Test(arguments: MenuBarIconStyle.allCases, [false, true])
    func arrowStemIsOneWhiteColumnAt1x(style: MenuBarIconStyle, flipped: Bool) throws {
        let button = TestStatusButton(frame: NSRect(x: 0, y: 0, width: 22.5, height: 22), flipped: flipped)
        button.image = MenuBarIconImage.image(style: style, mark: .arrow, updateAvailable: true)
        let badge = MenuBarUpdateBadgeView(kind: .arrow)
        button.addSubview(badge)
        badge.backingScale = 1
        badge.place(on: button)
        let centre = try #require(badge.badgeCentre)
        let imageRect = try #require(button.cell?.imageRect(forBounds: button.bounds))
        let exact = MenuBarUpdateBadgeView.frame(kind: .arrow, imageRect: imageRect, isFlipped: flipped)
        let inButton = badge.convert(centre, to: button)
        #expect(abs(inButton.x - exact.midX) < 0.001 && abs(inButton.y - exact.midY) < 0.001, "the circle stays on the cut")
        let arrow = MenuBarUpdateBadgeView.arrowCentre(badgeCentre: centre, backingScale: 1)
        #expect(abs(arrow.x - centre.x) <= 0.5 && abs(arrow.y - centre.y) <= 0.5)

        let width = Int(badge.bounds.width), height = Int(badge.bounds.height)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = badge.bounds.size
        badge.cacheDisplay(in: badge.bounds, to: rep)
        // The row through the arrow centre crosses the stem. Count the pixels that are almost white.
        let row = Int(arrow.y)
        func isWhite(_ x: Int) -> Bool {
            guard let colour = rep.colorAt(x: x, y: height - 1 - row)?.usingColorSpace(.sRGB) else { return false }
            return min(colour.redComponent, colour.greenComponent, colour.blueComponent) > 0.9
        }
        let whiteColumns = (0..<width).filter(isWhite)
        #expect(whiteColumns == [Int(arrow.x)], "\(style) flipped \(flipped): white columns \(whiteColumns), arrow \(arrow)")
    }

    /// The arrow keeps the badge centre at 2x and moves at most half a pixel to a pixel centre at 1x.
    @Test func arrowCentreMovesToAPixelCentreOnlyAt1x() {
        let centre = CGPoint(x: 4.0, y: 3.75)
        #expect(MenuBarUpdateBadgeView.arrowCentre(badgeCentre: centre, backingScale: 2) == centre)
        #expect(MenuBarUpdateBadgeView.arrowCentre(badgeCentre: centre, backingScale: 1) == CGPoint(x: 4.5, y: 3.5))
        let aligned = CGPoint(x: 4.5, y: 3.5)
        #expect(MenuBarUpdateBadgeView.arrowCentre(badgeCentre: aligned, backingScale: 1) == aligned)
    }

    /// The smallest rect on whole backing pixels that holds the badge.
    @Test func badgeFramesSnapOutwardToBackingPixels() {
        let rect = CGRect(x: 14.75, y: 3.25, width: 7, height: 7)
        #expect(MenuBarUpdateBadgeView.snappedOutward(rect, backingScale: 1) == CGRect(x: 14, y: 3, width: 8, height: 8))
        #expect(MenuBarUpdateBadgeView.snappedOutward(rect, backingScale: 2) == CGRect(x: 14.5, y: 3, width: 7.5, height: 7.5))
        let aligned = CGRect(x: 15, y: 0, width: 7, height: 7)
        #expect(MenuBarUpdateBadgeView.snappedOutward(aligned, backingScale: 1) == aligned)
        #expect(MenuBarUpdateBadgeView.snappedOutward(aligned, backingScale: 2) == aligned)
    }

    /// The Arrow badge's frame grows to whole backing pixels and the badge draws at the exact centre.
    /// The dot keeps today's frame.
    @Test(arguments: [1, 2] as [CGFloat], [false, true])
    func arrowBadgeFrameSnapsOutwardAndKeepsTheExactCentre(scale: CGFloat, flipped: Bool) throws {
        let button = TestStatusButton(frame: NSRect(x: 0, y: 0, width: 22.5, height: 22), flipped: flipped)
        button.image = MenuBarIconImage.image(style: .classic, mark: .arrow, updateAvailable: true)
        let badge = MenuBarUpdateBadgeView(kind: .arrow)
        button.addSubview(badge)
        badge.backingScale = scale
        badge.place(on: button)
        let imageRect = try #require(button.cell?.imageRect(forBounds: button.bounds))
        let exact = MenuBarUpdateBadgeView.frame(kind: .arrow, imageRect: imageRect, isFlipped: flipped)
        #expect(badge.frame.contains(exact))
        for edge in [badge.frame.minX, badge.frame.minY, badge.frame.maxX, badge.frame.maxY] {
            #expect((edge * scale).rounded() == edge * scale)
        }
        let centre = try #require(badge.badgeCentre)
        let inButton = badge.convert(centre, to: button)
        #expect(abs(inButton.x - exact.midX) < 0.001 && abs(inButton.y - exact.midY) < 0.001)

        let dot = MenuBarUpdateBadgeView(kind: .dot)
        button.addSubview(dot)
        dot.backingScale = scale
        dot.place(on: button)
        let dotExact = MenuBarUpdateBadgeView.frame(kind: .dot, imageRect: imageRect, isFlipped: flipped)
        #expect(dot.frame == button.backingAlignedRect(dotExact, options: .alignAllEdgesNearest))
        #expect(dot.badgeCentre == nil)
    }
}

/// A status bar button that can be unflipped, for placement tests in both coordinate systems.
@MainActor final class TestStatusButton: NSStatusBarButton {
    private var testFlipped = true
    override var isFlipped: Bool { testFlipped }

    convenience init(frame: NSRect, flipped: Bool) {
        self.init(frame: frame)
        testFlipped = flipped
        isBordered = false
        imagePosition = .imageOnly
    }
}

/// Renders `view` and its subviews at `scale` into a bitmap of its bounds, top row first.
@MainActor private func renderView(_ view: NSView, scale: Int, appearance: NSAppearance.Name = .aqua) throws -> NSBitmapImageRep {
    let rep = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int((view.bounds.width * CGFloat(scale)).rounded(.up)),
        pixelsHigh: Int((view.bounds.height * CGFloat(scale)).rounded(.up)),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ))
    rep.size = view.bounds.size
    view.appearance = NSAppearance(named: appearance)
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
}

/// A point in `view`'s coordinates as top-left points of a bitmap rendered from its bounds.
@MainActor private func topLeft(_ point: CGPoint, in view: NSView) -> CGPoint {
    let bounds = view.bounds
    return CGPoint(x: point.x - bounds.minX, y: view.isFlipped ? point.y - bounds.minY : bounds.maxY - point.y)
}

/// The top-left corner where `button` draws an image of `size` with `alignmentRect`, in top-left
/// points of a bitmap rendered from the button's bounds, measured from the ink centroid of a solid probe image along the middle row
/// and column. AppKit may round or resample the image, so tests measure it instead of assuming it;
/// the centroid of a solid box stays at its middle under any symmetric blur.
@MainActor private func drawnImageOrigin(
    on button: NSButton, in container: NSView, size: CGSize, alignmentRect: CGRect, scale: Int
) throws -> CGPoint {
    let original = button.image
    defer { button.image = original }
    let probe = NSImage(size: size, flipped: true) { rect in
        NSColor.black.setFill()
        rect.fill()
        return true
    }
    probe.alignmentRect = alignmentRect
    probe.isTemplate = true
    button.image = probe
    let hidden = button.subviews.map(\.isHidden)
    button.subviews.forEach { $0.isHidden = true }
    defer { zip(button.subviews, hidden).forEach { $0.isHidden = $1 } }
    let rep = try renderView(container, scale: scale)
    var pixel = [Int](repeating: 0, count: 4)
    func centroid(along count: Int, sample: (Int) -> Int) -> CGFloat? {
        let values = (0 ..< count).map { CGFloat(sample($0)) }
        let total = values.reduce(0, +)
        guard total > 0 else { return nil }
        let moment = values.enumerated().reduce(CGFloat(0)) { $0 + (CGFloat($1.offset) + 0.5) * $1.element }
        return moment / total / CGFloat(scale)
    }
    let row = rep.pixelsHigh / 2, column = rep.pixelsWide / 2
    let x = try #require(centroid(along: rep.pixelsWide) { rep.getPixel(&pixel, atX: $0, y: row); return pixel[3] })
    let y = try #require(centroid(along: rep.pixelsHigh) { rep.getPixel(&pixel, atX: column, y: $0); return pixel[3] })
    return CGPoint(x: x - size.width / 2, y: y - size.height / 2)
}

/// A status button sized so the style's image lands on whole points: the button centres the image's
/// alignment rect, and a fractional image origin makes an offscreen render round the drawing while
/// `imageRect(forBounds:)` keeps the fraction. The size comes from the running system's image, whose
/// Classic symbol differs between macOS versions. The container holds the button without clipping.
@MainActor private func statusButton(style: MenuBarIconStyle, flipped: Bool) throws -> (button: TestStatusButton, container: NSView) {
    try statusButton(for: MenuBarIconImage.image(style: style, mark: .arrow, updateAvailable: true),
                     narrow: style == .classic, flipped: flipped)
}

/// `narrow` starts the width search at the alignment width plus 2 pt, as for Classic, instead of 24 pt.
@MainActor private func statusButton(
    for image: NSImage, narrow: Bool, flipped: Bool
) throws -> (button: TestStatusButton, container: NSView) {
    let alignment = image.alignmentRect
    func isWhole(_ value: CGFloat) -> Bool { value == value.rounded() }
    // The image origin, left and top, for a button of `width` × `height`.
    func left(_ width: CGFloat) -> CGFloat { (width - alignment.width) / 2 - alignment.minX }
    func top(_ height: CGFloat) -> CGFloat { (height - alignment.height) / 2 - (image.size.height - alignment.maxY) }
    func bottom(_ height: CGFloat) -> CGFloat { (height - alignment.height) / 2 - alignment.minY }
    let widths = stride(from: narrow ? alignment.width + 2 : 24, through: 30, by: 0.25)
    let heights = stride(from: CGFloat(21), through: 26, by: 0.25)
    let width = try #require(widths.first { isWhole(left($0)) })
    let height = try #require(heights.first { isWhole(top($0)) && isWhole(bottom($0)) })
    let button = TestStatusButton(frame: NSRect(x: 0, y: 0, width: width, height: height), flipped: flipped)
    button.image = image
    // `imageRect(forBounds:)` is the alignment rect's frame; the image origin is offset from it.
    let imageRect = try #require(button.cell?.imageRect(forBounds: button.bounds))
    let originY = flipped ? imageRect.minY - (image.size.height - alignment.maxY) : imageRect.minY - alignment.minY
    try #require(isWhole(imageRect.minX - alignment.minX) && isWhole(originY), "image at \(imageRect) is off whole points")
    button.image = nil
    let container = NSView(frame: NSRect(x: 0, y: 0, width: max(24, width.rounded(.up)), height: max(22, height.rounded(.up))))
    container.addSubview(button)
    return (button, container)
}

@MainActor @Suite(.appTestApplication) struct MenuBarUpdateMarkTests {
    @Test func marksKeepTheirStoredValuesTitlesAndOrder() {
        #expect(MenuBarUpdateMark.defaultsKey == "BetterTileMenuBarUpdateMark")
        #expect(MenuBarUpdateMark.allCases.map(\.rawValue) == ["dot", "arrow", "arrowIcon", "none"])
        #expect(MenuBarUpdateMark.allCases.map(\.title) == ["Blue dot", "Arrow", "Arrow icon", "None"])
        #expect(MenuBarUpdateMark.defaultMark == .dot)
        #expect(MenuBarUpdateMark.allCases.map(\.badge) == [.dot, .arrow, nil, nil])
    }

    /// Existing users have no stored value. They keep the blue dot without a migration.
    @Test(arguments: [nil, "", "Dot", "off", "unknown-future-mark"] as [String?])
    func missingOrUnknownValuesSelectTheBlueDot(rawValue: String?) {
        let defaults = MemoryDefaults()
        if let rawValue { defaults.set(rawValue, forKey: MenuBarUpdateMark.defaultsKey) }
        #expect(MenuBarUpdateMark.selected(in: defaults) == .dot)
    }

    @Test(arguments: MenuBarUpdateMark.allCases)
    func storedValuesSelectTheirMark(mark: MenuBarUpdateMark) {
        let defaults = MemoryDefaults()
        defaults.set(mark.rawValue, forKey: MenuBarUpdateMark.defaultsKey)
        #expect(MenuBarUpdateMark.selected(in: defaults) == mark)
    }

    @Test func captionsFollowTheChoice() {
        #expect(MenuBarUpdateMark.caption(for: .dot) == "A blue dot on the menu bar icon means an update is ready.")
        #expect(MenuBarUpdateMark.caption(for: .arrow) == "A blue arrow on the menu bar icon means an update is ready.")
        #expect(MenuBarUpdateMark.caption(for: .arrowIcon) == "The menu bar icon turns into an arrow while an update is ready.")
        #expect(MenuBarUpdateMark.caption(for: .off) == "No mark. Updates show in the BetterTile menu and in General.")
    }

    /// None draws the plain icon while an update is ready.
    @Test(arguments: MenuBarIconStyle.allCases)
    func noneWithAnUpdateDrawsThePlainIcon(style: MenuBarIconStyle) throws {
        for scale in [1, 2] {
            let plain = try render(MenuBarIconImage.image(style: style, mark: .off, updateAvailable: false), scale: scale)
            let update = try render(MenuBarIconImage.image(style: style, mark: .off, updateAvailable: true), scale: scale)
            #expect(alphaValues(update) == alphaValues(plain))
        }
    }

    /// The redrawn Classic Arrow image keeps the symbol's size and alignment rect, so the status
    /// button places it exactly like the native symbol and Classic does not move when an update
    /// arrives. Outside the cut it equals the native symbol drawn into a non-flipped bitmap, which
    /// catches a flip, an offset or a scale change.
    @Test(arguments: [1, 2])
    func classicArrowKeepsTheSymbolOutsideTheCut(scale: Int) throws {
        let symbol = try #require(MenuBarIconImage.classicSymbol(description: nil))
        let arrow = MenuBarIconImage.image(style: .classic, mark: .arrow, updateAvailable: true)
        #expect(arrow.size == symbol.size)
        #expect(arrow.alignmentRect == symbol.alignmentRect)
        for flipped in [false, true] {
            let button = TestStatusButton(frame: NSRect(x: 0, y: 0, width: 24, height: 22), flipped: flipped)
            button.image = symbol
            let native = button.cell?.imageRect(forBounds: button.bounds)
            button.image = arrow
            #expect(button.cell?.imageRect(forBounds: button.bounds) == native)
        }
        let reference = try render(symbol, scale: scale)
        let redrawn = try render(arrow, scale: scale)
        let centre = MenuBarIconImage.badgeCentre(.arrow, in: arrow)
        let step = 1 / CGFloat(scale)
        let radius = MenuBarIconImage.arrowCutRadius + (scale == 1 ? MenuBarIconImage.classicArrowCutGrowthAt1x : 0)
        var compared = 0
        for y in stride(from: step / 2, to: arrow.size.height, by: step) {
            for x in stride(from: step / 2, to: arrow.size.width, by: step) {
                guard hypot(x - centre.x, y - centre.y) > radius + step else { continue }
                let point = CGPoint(x: x, y: y)
                #expect(alpha(redrawn, at: point) == alpha(reference, at: point), "Classic Arrow differs at (\(x), \(y))")
                compared += 1
            }
        }
        #expect(compared > 0)
        // The symbol's ink reaches the badge, so the cut removes some.
        #expect(alphaValues(redrawn).reduce(0, +) < alphaValues(reference).reduce(0, +))
    }

    /// Arrow icon is `arrow.down.circle` on the 22 × 18 canvas at a whole-point origin, centred
    /// within 0.5 pt, the same for every icon style. The arrowhead points down.
    @Test(arguments: [1, 2])
    func arrowIconIsACentredDownArrowOnTheCanvas(scale: Int) throws {
        let symbol = try #require(MenuBarIconImage.arrowIconSymbol(description: nil))
        let origin = MenuBarIconImage.arrowIconOrigin(symbolSize: symbol.size)
        #expect(origin == CGPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        #expect(MenuBarIconImage.arrowIconOrigin(symbolSize: CGSize(width: 16, height: 16)) == CGPoint(x: 3, y: 1))
        let image = MenuBarIconImage.image(style: .filled, mark: .arrowIcon, updateAvailable: true)
        #expect(image.isTemplate)
        #expect(image.size == MenuBarIconImage.canvas)
        let rep = try render(image, scale: scale)
        for style in MenuBarIconStyle.allCases {
            let other = try render(MenuBarIconImage.image(style: style, mark: .arrowIcon, updateAvailable: true), scale: scale)
            #expect(alphaValues(other) == alphaValues(rep), "Arrow icon must not depend on \(style)")
        }
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        var pixel = [Int](repeating: 0, count: 4)
        for y in 0 ..< rep.pixelsHigh {
            for x in 0 ..< rep.pixelsWide {
                rep.getPixel(&pixel, atX: x, y: y)
                guard pixel[3] > 0 else { continue }
                minX = min(minX, x); maxX = max(maxX, x + 1); minY = min(minY, y); maxY = max(maxY, y + 1)
            }
        }
        let inkCentre = CGPoint(x: CGFloat(minX + maxX) / 2 / CGFloat(scale), y: CGFloat(minY + maxY) / 2 / CGFloat(scale))
        #expect(abs(inkCentre.x - 11) <= 0.5 && abs(inkCentre.y - 9) <= 0.5, "Arrow icon ink centre \(inkCentre)")
        // Inside the ring, the arrowhead puts more ink in the lower half than in the upper half.
        let radius = CGFloat(maxX - minX) / 2 / CGFloat(scale) - 2.5
        var upper = 0, lower = 0
        let step = 1 / CGFloat(scale)
        for y in stride(from: inkCentre.y - radius + step / 2, to: inkCentre.y + radius, by: step) {
            for x in stride(from: inkCentre.x - radius + step / 2, to: inkCentre.x + radius, by: step) {
                guard hypot(x - inkCentre.x, y - inkCentre.y) < radius else { continue }
                let ink = alpha(rep, at: CGPoint(x: x, y: y))
                if y < inkCentre.y { upper += ink } else { lower += ink }
            }
        }
        #expect(lower > upper + upper / 4, "arrowhead ink: upper \(upper), lower \(lower)")
    }

    /// The accessibility description and tooltip text do not depend on the mark, None included.
    @Test(arguments: MenuBarIconStyle.allCases)
    func descriptionIsTheSameForEveryMark(style: MenuBarIconStyle) {
        for version in [nil, "2.0"] as [String?] {
            let descriptions = Set(MenuBarUpdateMark.allCases.map {
                MenuBarStatusPresentation(style: style, mark: $0, updateVersion: version).description
            })
            #expect(descriptions == [MenuBarIconImage.accessibilityDescription(updateVersion: version)])
            for mark in MenuBarUpdateMark.allCases {
                let presentation = MenuBarStatusPresentation(style: style, mark: mark, updateVersion: version)
                #expect(presentation.image().accessibilityDescription == presentation.description)
            }
        }
    }

    /// An update arriving, clearing, and a mark change while it is ready. The image the presentation
    /// gives is compared with the image expected for that state: its size, alignment rect, template flag
    /// and pixels at 1x and 2x. Classic covers a size change (Arrow icon) and the redrawn Arrow image;
    /// Filled covers the Blue dot cut.
    @Test(arguments: [MenuBarIconStyle.classic, .filled])
    func presentationFollowsArrivalClearingAndMarkChanges(style: MenuBarIconStyle) throws {
        func presentation(_ mark: MenuBarUpdateMark, _ version: String?) -> MenuBarStatusPresentation {
            MenuBarStatusPresentation(style: style, mark: mark, updateVersion: version)
        }
        let plain = try ImageSignature(MenuBarIconImage.image(style: style, updateAvailable: false))
        func expected(_ mark: MenuBarUpdateMark) throws -> ImageSignature {
            try ImageSignature(MenuBarIconImage.image(style: style, mark: mark, updateAvailable: true))
        }
        for mark in MenuBarUpdateMark.allCases {
            let before = presentation(mark, nil)
            #expect(before.imageMark == nil && before.badge == nil && !before.updateAvailable)
            #expect(try ImageSignature(before.image()) == plain, "\(style) \(mark) before the update")
            let arrived = presentation(mark, "1.0")
            #expect(arrived.updateAvailable)
            #expect(arrived.imageMark == (mark == .off ? nil : mark))
            #expect(arrived.badge == mark.badge)
            #expect(try ImageSignature(arrived.image()) == (mark == .off ? plain : expected(mark)), "\(style) \(mark) arrived")
            let cleared = presentation(mark, nil)
            #expect(cleared == before)
            #expect(try ImageSignature(cleared.image()) == plain, "\(style) \(mark) cleared")
        }
        // Changing the mark while an update is ready.
        let marks: [MenuBarUpdateMark] = [.arrow, .arrowIcon, .off, .dot]
        #expect(marks.map { presentation($0, "1.0").badge } == [.arrow, nil, nil, .dot])
        #expect(marks.map { presentation($0, "1.0").imageMark } == [.arrow, .arrowIcon, nil, .dot])
        for mark in marks {
            #expect(try ImageSignature(presentation(mark, "1.0").image()) == (mark == .off ? plain : expected(mark)),
                    "\(style) changed to \(mark)")
        }
        // The expected images really differ, so the comparisons above can fail.
        let arrowIcon = try expected(.arrowIcon)
        #expect(arrowIcon != plain && arrowIcon.size == MenuBarIconImage.canvas)
        #expect(try expected(.arrow) != plain)
        if style == .classic {
            #expect(plain.size == MenuBarIconImage.classicSymbol(description: nil)?.size)
        } else {
            #expect(try expected(.dot) != plain)
        }
    }

    /// The badge the status button draws sits exactly on the cut, in flipped and unflipped buttons at
    /// 1x and 2x, for the redrawn Classic image and for one canvas style.
    @Test(arguments: [MenuBarIconStyle.classic, .filled], [1, 2])
    func arrowBadgeCentreMatchesTheCutOnTheStatusButton(style: MenuBarIconStyle, scale: Int) throws {
        try expectArrowBadgeOnTheCut(
            MenuBarIconImage.image(style: style, mark: .arrow, updateAvailable: true),
            narrow: style == .classic, scale: scale, label: "\(style)"
        )
    }

    /// The same check for a stand-in image with Classic's 23 × 15 metrics, so that geometry also runs
    /// where the real symbol is 22 × 15. A stand-in with the off-centre 22 × 15 alignment rect cannot
    /// run on the macOS 26.7 CI runner: there this test button centres the whole image, which matches
    /// the alignment rect only when it is centred, as the 23 × 15 symbol's is.
    @Test(arguments: [1, 2])
    func arrowBadgeSitsOnTheCutForMacOS26ClassicMetrics(scale: Int) throws {
        let image = NSImage(size: CGSize(width: 23, height: 15), flipped: true) { rect in
            NSColor.black.setFill()
            rect.insetBy(dx: 1, dy: 4).fill()
            return true
        }
        image.alignmentRect = CGRect(x: 0, y: 3, width: 23, height: 9)
        image.isTemplate = true
        try expectArrowBadgeOnTheCut(image, narrow: true, scale: scale, label: "macOS 26 Classic")
    }

    private func expectArrowBadgeOnTheCut(_ image: NSImage, narrow: Bool, scale: Int, label: String) throws {
        for flipped in [true, false] {
            let (button, container) = try statusButton(for: image, narrow: narrow, flipped: flipped)
            button.image = image
            let badge = MenuBarUpdateBadgeView(kind: .arrow)
            button.addSubview(badge)
            badge.backingScale = CGFloat(scale)
            badge.place(on: button)
            let drawn = topLeft(badge.convert(try #require(badge.badgeCentre), to: container), in: container)
            let origin = try drawnImageOrigin(
                on: button, in: container, size: image.size, alignmentRect: image.alignmentRect, scale: scale
            )
            let cut = MenuBarIconImage.badgeCentre(.arrow, in: image)
            let expected = CGPoint(x: origin.x + cut.x, y: origin.y + cut.y)
            #expect(abs(drawn.x - expected.x) <= 0.01 && abs(drawn.y - expected.y) <= 0.01,
                    "\(label) flipped \(flipped) @\(scale)x: badge \(drawn), cut \(expected)")
        }
    }

    /// No icon ink lies under the badge, and where the icon has ink around the badge,
    /// the gap ring is even: its edge lies at the cut radius within half a backing pixel. A pixel counts
    /// as within a distance when all of it is; antialiasing may tint a pixel that reaches the edge.
    @Test(arguments: MenuBarIconStyle.allCases, [1, 2])
    func arrowGapRingIsEvenOnTheStatusButton(style: MenuBarIconStyle, scale: Int) throws {
        let (button, container) = try statusButton(style: style, flipped: true)
        let badge = MenuBarUpdateBadgeView(kind: .arrow)
        button.addSubview(badge)
        button.image = MenuBarIconImage.image(style: style, mark: .arrow, updateAvailable: true)
        badge.backingScale = CGFloat(scale)
        badge.place(on: button)
        let centre = topLeft(badge.convert(try #require(badge.badgeCentre), to: container), in: container)
        badge.isHidden = true
        let cut = try renderView(container, scale: scale)
        button.image = MenuBarIconImage.image(style: style, mark: .arrow, updateAvailable: false)
        let original = try renderView(container, scale: scale)
        let half = 0.5 / CGFloat(scale)
        // The specified cut: the 9 pt badge plus a 1 pt gap, or a 2 pt gap for Classic at 1x.
        let radius: CGFloat = scale == 1 && style == .classic ? 6.5 : 5.5
        // The button draws a template image in the label colour, which is not fully opaque.
        let full = try #require(alphaValues(original).max())
        var pixel = [Int](repeating: 0, count: 4)
        var checkedOutside = 0
        for y in 0 ..< cut.pixelsHigh {
            for x in 0 ..< cut.pixelsWide {
                let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(scale), y: (CGFloat(y) + 0.5) / CGFloat(scale))
                let distance = hypot(point.x - centre.x, point.y - centre.y)
                let farthest = distance + half * 2.squareRoot()
                cut.getPixel(&pixel, atX: x, y: y)
                let ink = pixel[3]
                if farthest < radius - 0.5 {
                    #expect(ink == 0, "\(style) @\(scale)x has ink \(ink) at \(point), \(distance) pt from the badge")
                } else if farthest < radius {
                    #expect(ink * 2 < full, "\(style) @\(scale)x has ink \(ink) inside the cut at \(point)")
                } else if distance > radius + half, distance < radius + 1.5 {
                    original.getPixel(&pixel, atX: x, y: y)
                    let before = pixel[3]
                    guard before * 4 >= full * 3 else { continue }
                    cut.getPixel(&pixel, atX: x, y: y)
                    #expect(pixel[3] * 2 >= before, "\(style) @\(scale)x lost ink outside the cut at \(point)")
                    checkedOutside += 1
                }
            }
        }
        #expect(checkedOutside > 0, "\(style) has no ink near the badge")
    }

    /// The white arrow in the Arrow badge: white at the centre and on each arm, on light and dark bars.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func arrowBadgeDrawsAWhiteDownArrow(appearance: NSAppearance.Name) throws {
        for flipped in [true, false] {
            let button = TestStatusButton(frame: NSRect(x: 0, y: 0, width: 24, height: 22), flipped: flipped)
            button.image = MenuBarIconImage.image(style: .filled, mark: .arrow, updateAvailable: true)
            let badge = MenuBarUpdateBadgeView(kind: .arrow)
            button.addSubview(badge)
            badge.backingScale = 2
            badge.place(on: button)
            let rep = try renderView(badge, scale: 2, appearance: appearance)
            let centre = topLeft(try #require(badge.badgeCentre), in: badge)
            func color(_ dx: CGFloat, _ dy: CGFloat) throws -> NSColor {
                let x = Int(((centre.x + dx) * 2).rounded(.down)), y = Int(((centre.y + dy) * 2).rounded(.down))
                return try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            }
            // y down: the stem runs from -2.0 to +2.0; the arms go from the tip (0, +2.0) to (±1.3, +0.8).
            for (dx, dy) in [(0.0, 0.0), (0.0, 1.0), (-0.65, 1.4), (0.65, 1.4)] as [(CGFloat, CGFloat)] {
                let white = try color(dx, dy)
                #expect(white.redComponent > 0.7 && white.greenComponent > 0.7 && white.alphaComponent > 0.99,
                        "flipped \(flipped): not white at (\(dx), \(dy)): \(white)")
            }
            let blue = try color(-3, 0)
            #expect(blue.blueComponent > 0.9 && blue.redComponent < 0.3, "flipped \(flipped): not blue beside the stem")
            // Below the tip the badge is blue again, so the arrow points down.
            let belowTip = try color(0, 3.1)
            #expect(belowTip.redComponent < 0.3, "flipped \(flipped): ink below the arrow tip")
        }
    }
}

@MainActor @Suite(.appTestApplication) struct BrandPaneMarkTests {
    @Test func colorsFollowAppearanceAndContrast() {
        #expect(BrandPaneMark.colors(dark: false, increasedContrast: false) == .init(panes: 0x2563EB, column: 0x099077))
        #expect(BrandPaneMark.colors(dark: true, increasedContrast: false) == .init(panes: 0x4C8DFF, column: 0x2DD4BF))
        #expect(BrandPaneMark.colors(dark: false, increasedContrast: true) == .init(panes: 0x1D4ED8, column: 0x07735F))
        #expect(BrandPaneMark.colors(dark: true, increasedContrast: true) == .init(panes: 0x8DBEFF, column: 0x5EEAD4))
    }

    @Test func geometryMatchesTheHeaderMark() {
        #expect(BrandPaneMark.size == CGSize(width: 19, height: 16))
        #expect(BrandPaneMark.radius == 2)
        #expect(BrandPaneMark.panes == [CGRect(x: 0, y: 0, width: 11, height: 7), CGRect(x: 0, y: 9, width: 11, height: 7)])
        #expect(BrandPaneMark.column == CGRect(x: 13, y: 0, width: 6, height: 16))
    }

    /// The rendered mark shows the blue panes and the teal column for the appearance.
    @Test(arguments: [false, true], [false, true])
    func renderedMarkUsesItsColors(dark: Bool, increasedContrast: Bool) throws {
        let view = BrandPaneMark()
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\._colorSchemeContrast, increasedContrast ? .increased : .standard)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let rep = NSBitmapImageRep(cgImage: image)
        #expect(rep.pixelsWide == 38 && rep.pixelsHigh == 32)
        let expected = BrandPaneMark.colors(dark: dark, increasedContrast: increasedContrast)
        // The renderer draws in sRGB, so the raw bytes are the sRGB values.
        #expect(rep.colorSpace == .sRGB)
        func pixel(_ x: Int, _ y: Int) -> (hex: UInt32, alpha: Int) {
            var value = [Int](repeating: 0, count: 4)
            rep.getPixel(&value, atX: x, y: y)
            return (UInt32(value[0]) << 16 | UInt32(value[1]) << 8 | UInt32(value[2]), value[3])
        }
        #expect(pixel(11, 7).hex == expected.panes)
        #expect(pixel(11, 25).hex == expected.panes)
        #expect(pixel(32, 16).hex == expected.column)
        #expect(pixel(11, 16).alpha == 0)
        #expect(pixel(24, 16).alpha == 0)
    }
}

@MainActor @Suite(.appTestApplication) struct MenuBarIconPickerTests {
    @Test(arguments: MenuBarIconStyle.allCases)
    func selectingATileStoresItsValueAndSelectsOnlyIt(style: MenuBarIconStyle) {
        var rawValue = "classic"
        let picker = MenuBarIconPicker(selectedRawValue: Binding(get: { rawValue }, set: { rawValue = $0 }))
        picker.select(style)
        #expect(rawValue == style.rawValue)
        #expect(picker.selected == style)
        #expect(MenuBarIconStyle.allCases.filter { picker.selected == $0 } == [style])
    }

    @Test(arguments: ["", "unknown"])
    func unknownValuesShowClassicSelected(rawValue: String) {
        #expect(MenuBarIconPicker(selectedRawValue: .constant(rawValue)).selected == .classic)
    }

    @Test(arguments: MenuBarUpdateMark.allCases)
    func selectingAMarkStoresItsValueAndSelectsOnlyIt(mark: MenuBarUpdateMark) {
        var rawValue = "dot"
        let picker = MenuBarUpdateMarkPicker(selectedRawValue: Binding(get: { rawValue }, set: { rawValue = $0 }), style: .classic)
        picker.select(mark)
        #expect(rawValue == mark.rawValue)
        #expect(picker.selected == mark)
        #expect(MenuBarUpdateMark.allCases.filter { picker.selected == $0 } == [mark])
    }

    @Test(arguments: ["", "unknown", "off"])
    func unknownMarkValuesShowTheBlueDotSelected(rawValue: String) {
        #expect(MenuBarUpdateMarkPicker(selectedRawValue: .constant(rawValue), style: .filled).selected == .dot)
    }

    @Test func menuBarSearchFindsTheIconSettings() {
        for term in ["Menu bar icons", "Icon style", "Classic", "Filled", "Outline", "Small", "Framed",
                     "Show menu bar icon", "Show Repair Layout icon", "Repair Layout", "update",
                     "Update mark", "Blue dot", "Arrow icon", "badge"] {
            #expect(SettingsDestination.menuBar.matchesSearch(term), "Menu Bar must match \(term)")
        }
        #expect(!SettingsDestination.general.matchesSearch("Show menu bar icon"))
        #expect(SettingsDestination.general.matchesSearch("Classic"), "App icon keeps Classic in General")
        #expect(SettingsDestination.menuBar.subtitle == "Choose the menu bar icons and the window actions in your menu.")
    }
}

/// The hosted "Menu bar icons" group. Tests drive the native switches and read the tiles' enabled state
/// from the accessibility tree; they never click a tile, so the shared user defaults stay untouched.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct MenuBarIconsGroupTests {
    private func switches(_ view: NSView) -> [NSSwitch] {
        ((view as? NSSwitch).map { [$0] } ?? []) + view.subviews.flatMap(switches)
    }

    /// Show menu bar icon, then Show Repair Layout icon, top first.
    private func cardSwitches(_ host: SettingsSnapshotHost) -> [NSSwitch] {
        Array(switches(host.view).sorted {
            $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY
        }.prefix(2))
    }

    @Test func switchesWriteTheConfigurationAndDisableTheGroupWhileTheIconIsOff() async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let host = try SettingsSnapshotHost(MenuBarIconsGroup(model: model).environment(\.accessibilityEnabled, true),
                                            dark: false, width: 952, height: 400)
        defer { host.close() }
        try await waitForSettingsUI("the card switches", in: host.view) { switches(host.view).count == 2 }
        let card = cardSwitches(host)
        let icon = try #require(card.first), repair = try #require(card.last)
        #expect(icon.state == .on && repair.state == .on)
        #expect(repair.isEnabled)
        #expect(tileEnabled(host, "Filled") == true)

        repair.performClick(nil)
        try await waitForSettingsUI("Repair hidden", in: host.view) { !model.configuration.showRepairMenuBarItem }
        #expect(model.configuration.showMenuBarIcon)

        icon.performClick(nil)
        try await waitForSettingsUI("the group disabled", in: host.view) {
            !model.configuration.showMenuBarIcon && !repair.isEnabled && tileEnabled(host, "Filled") == false
        }
        #expect(icon.isEnabled)
        // The stored values stay as they are while the icon is off.
        #expect(!model.configuration.showRepairMenuBarItem)

        model.updateConfiguration { $0.showMenuBarIcon = true; $0.showRepairMenuBarItem = true }
        try await waitForSettingsUI("the group enabled", in: host.view) {
            icon.state == .on && repair.state == .on && repair.isEnabled && tileEnabled(host, "Filled") == true
        }
    }

    @Test func tilesShowEveryStyleWithItsTitle() async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let host = try SettingsSnapshotHost(MenuBarIconsGroup(model: model).environment(\.accessibilityEnabled, true),
                                            dark: false, width: 952, height: 400)
        defer { host.close() }
        try await waitForSettingsUI("the tiles", in: host.view) {
            MenuBarIconStyle.allCases.allSatisfy { tileEnabled(host, $0.title) != nil }
        }
    }

    /// The Update mark row shows all four choices, and its caption follows the stored choice. The
    /// view reads a private store, so the shared user defaults stay untouched. The caption is the
    /// tiles' accessibility hint, so the check is structural. The Icon style row has no caption.
    @Test(arguments: MenuBarUpdateMark.allCases)
    func updateMarkRowShowsEveryChoiceAndItsCaption(mark: MenuBarUpdateMark) async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let defaults = MemoryDefaults()
        defaults.set(mark.rawValue, forKey: MenuBarUpdateMark.defaultsKey)
        let host = try SettingsSnapshotHost(
            MenuBarIconsGroup(model: model).environment(\.accessibilityEnabled, true).defaultAppStorage(defaults),
            dark: false, width: 952, height: 600
        )
        defer { host.close() }
        try await waitForSettingsUI("the mark tiles", in: host.view) {
            MenuBarUpdateMark.allCases.allSatisfy { tileEnabled(host, $0.title) == true }
        }
        for choice in MenuBarUpdateMark.allCases {
            #expect(tileHint(host, choice.title) == MenuBarUpdateMark.caption(for: mark), "\(choice.title) tile hint")
            #expect(tileSelected(host, choice.title) == (choice == mark), "\(choice.title) selection")
        }
        for style in MenuBarIconStyle.allCases {
            #expect(tileHint(host, style.title) ?? "" == "", "Icon style must have no caption")
        }
    }

    /// While the menu bar icon is hidden, the Update mark tiles are disabled like the Icon style tiles.
    @Test func updateMarkTilesAreDisabledWhileTheIconIsHidden() async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.updateConfiguration { $0.showMenuBarIcon = false }
        let host = try SettingsSnapshotHost(
            MenuBarIconsGroup(model: model).environment(\.accessibilityEnabled, true).defaultAppStorage(MemoryDefaults()),
            dark: false, width: 952, height: 600
        )
        defer { host.close() }
        try await waitForSettingsUI("the disabled tiles", in: host.view) {
            MenuBarUpdateMark.allCases.allSatisfy { tileEnabled(host, $0.title) == false }
                && tileEnabled(host, "Filled") == false
        }
        model.updateConfiguration { $0.showMenuBarIcon = true }
        try await waitForSettingsUI("the enabled tiles", in: host.view) {
            MenuBarUpdateMark.allCases.allSatisfy { tileEnabled(host, $0.title) == true }
        }
    }

    /// In a narrow group the tiles move under the label and still fit.
    @Test func updateMarkTilesFitANarrowGroup() async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let width = 480.0
        let host = try SettingsSnapshotHost(
            MenuBarIconsGroup(model: model).environment(\.accessibilityEnabled, true).defaultAppStorage(MemoryDefaults()),
            dark: false, width: width, height: 900
        )
        defer { host.close() }
        try await waitForSettingsUI("the narrow tiles", in: host.view) {
            MenuBarUpdateMark.allCases.allSatisfy { tileEnabled(host, $0.title) != nil }
        }
        let window = try #require(host.view.window)
        let content = window.convertToScreen(host.view.convert(host.view.bounds, to: nil))
        let tiles = try MenuBarUpdateMark.allCases.map { try #require(tileFrame(host, $0.title)) }
        for tile in tiles {
            #expect(tile.minX >= content.minX - 0.5 && tile.maxX <= content.maxX + 0.5, "tile \(tile) outside \(content)")
        }
        // Under the label: the first tile starts at the row inset, not beside the label.
        #expect(tiles[0].minX - content.minX < width / 4)
    }

    /// The Update mark tiles keep their frames whichever mark is chosen, so the caption never moves
    /// them. 722 pt is the group at the minimum Settings width. Before the fix, 734 pt kept the tiles
    /// beside the label for None (733.6 pt) but not for Arrow icon (740 pt). At both widths the tiles
    /// sit beside the label, like the Icon style tiles, and the row below does not move either.
    @Test(arguments: [722.0, 734.0])
    func updateMarkTilesKeepTheirFramesForEveryMark(width: Double) async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        var layouts: [MenuBarUpdateMark: [CGRect]] = [:]
        for mark in MenuBarUpdateMark.allCases {
            let defaults = MemoryDefaults()
            defaults.set(mark.rawValue, forKey: MenuBarUpdateMark.defaultsKey)
            let host = try SettingsSnapshotHost(
                MenuBarIconsGroup(model: model).environment(\.accessibilityEnabled, true).defaultAppStorage(defaults),
                dark: false, width: width, height: 900
            )
            defer { host.close() }
            try await waitForSettingsUI("the mark tiles", in: host.view) {
                MenuBarUpdateMark.allCases.allSatisfy { tileFrame(host, $0.title) != nil }
                    && tileSelected(host, mark.title) == true && switches(host.view).count == 2
            }
            let window = try #require(host.view.window)
            let content = window.convertToScreen(host.view.convert(host.view.bounds, to: nil))
            // Top-left offsets inside the hosted group, so a different window height does not matter.
            func local(_ frame: CGRect) -> CGRect {
                CGRect(x: frame.minX - content.minX, y: content.maxY - frame.maxY, width: frame.width, height: frame.height)
            }
            var frames = try MenuBarUpdateMark.allCases.map { local(try #require(tileFrame(host, $0.title))) }
            let repair = try #require(cardSwitches(host).last)
            frames.append(local(window.convertToScreen(repair.convert(repair.bounds, to: nil))))
            layouts[mark] = frames
        }
        let reference = try #require(layouts[.dot])
        for mark in MenuBarUpdateMark.allCases {
            let frames = try #require(layouts[mark])
            for (frame, expected) in zip(frames, reference) {
                #expect(abs(frame.minX - expected.minX) <= 0.5 && abs(frame.minY - expected.minY) <= 0.5
                    && abs(frame.width - expected.width) <= 0.5 && abs(frame.height - expected.height) <= 0.5,
                    "\(mark) at \(width) pt: \(frame), Blue dot \(expected)")
            }
        }
        // Beside the label: the first tile starts right of the label column, not at the row inset.
        #expect(reference[0].minX > width / 4, "tiles under the label at \(width) pt")
    }

    /// Show menu bar icon moved from General to Menu Bar.
    @Test func showMenuBarIconIsOnTheMenuBarPageOnly() async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let general = try SettingsSnapshotHost(SettingsTestFactory.makeGeneralSettingsPage(
            model: model, openSetup: {}, search: "", openShortcuts: {}, openSnapZones: {},
            launchAtLogin: FakeLaunchAtLogin(.off)
        ), dark: false, width: 900, height: 2400)
        defer { general.close() }
        let generalText = try await snapshotRecognizedLines(in: #require(general.render().cgImage)).joined(separator: " ")
        #expect(generalText.contains("Show Dock icon"))
        #expect(!generalText.localizedCaseInsensitiveContains("Show menu bar icon"))

        let menuBar = try SettingsSnapshotHost(MenuBarSettings(model: model), dark: false, width: 1070, height: 1800)
        defer { menuBar.close() }
        let menuBarText = try await snapshotRecognizedLines(in: #require(menuBar.render().cgImage)).joined(separator: " ")
        for label in ["Menu bar icons", "Show menu bar icon", "Icon style", "Update mark", "Show Repair Layout icon"] {
            #expect(menuBarText.contains(label), "Menu Bar must show \(label)")
        }
    }

    private func tile(_ host: SettingsSnapshotHost, _ title: String) -> NSObject? {
        accessibilityElements(host.view).first(where: {
            string($0, #selector(NSAccessibilityProtocol.accessibilityLabel)) == title
                && string($0, #selector(NSAccessibilityProtocol.accessibilityRole)) == NSAccessibility.Role.button.rawValue
        })
    }

    private func bool(_ tile: NSObject, _ selector: Selector) -> Bool {
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(tile.method(for: selector), to: Call.self)(tile, selector)
    }

    /// Whether the tile named `title` is enabled, or nil when it is not in the accessibility tree.
    private func tileEnabled(_ host: SettingsSnapshotHost, _ title: String) -> Bool? {
        tile(host, title).map { bool($0, #selector(NSAccessibilityProtocol.isAccessibilityEnabled)) }
    }

    private func tileSelected(_ host: SettingsSnapshotHost, _ title: String) -> Bool? {
        tile(host, title).map { bool($0, #selector(NSAccessibilityProtocol.isAccessibilitySelected)) }
    }

    /// The tile's accessibility hint, which the row sets from its caption.
    private func tileHint(_ host: SettingsSnapshotHost, _ title: String) -> String? {
        tile(host, title).flatMap { string($0, #selector(NSAccessibilityProtocol.accessibilityHelp)) }
    }

    private func tileFrame(_ host: SettingsSnapshotHost, _ title: String) -> CGRect? {
        guard let tile = tile(host, title) else { return nil }
        let selector = NSSelectorFromString("accessibilityFrame")
        typealias Call = @convention(c) (NSObject, Selector) -> NSRect
        return unsafeBitCast(tile.method(for: selector), to: Call.self)(tile, selector)
    }
}

@MainActor private func accessibilityElements(_ root: NSObject) -> [NSObject] {
    var seen: Set<ObjectIdentifier> = []
    func walk(_ object: NSObject) -> [NSObject] {
        guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
        let children = [#selector(NSAccessibilityProtocol.accessibilityChildren),
                        #selector(NSAccessibilityProtocol.accessibilityChildrenInNavigationOrder)].flatMap { selector -> [NSObject] in
            guard object.responds(to: selector) else { return [] }
            return object.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
        }
        return [object] + children.flatMap(walk)
    }
    return walk(root)
}

@MainActor private func string(_ object: NSObject, _ selector: Selector) -> String? {
    guard object.responds(to: selector) else { return nil }
    return object.perform(selector)?.takeUnretainedValue() as? String
}
