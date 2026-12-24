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

/// A point in `view`'s coordinates as top-left points of a bitmap rendered from its bounds.
@MainActor private func topLeft(_ point: CGPoint, in view: NSView) -> CGPoint {
    let bounds = view.bounds
    return CGPoint(x: point.x - bounds.minX, y: view.isFlipped ? point.y - bounds.minY : bounds.maxY - point.y)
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

}

@MainActor @Suite(.appTestApplication) struct BrandPaneMarkTests {

}

@MainActor @Suite(.appTestApplication) struct MenuBarIconPickerTests {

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
