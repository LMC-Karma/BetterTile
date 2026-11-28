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

    @Test(arguments: MenuBarIconStyle.allCases, [false, true])
    func imagesAreTemplatesWithTheirDescription(style: MenuBarIconStyle, updateAvailable: Bool) {
        let description = MenuBarIconImage.accessibilityDescription(updateVersion: updateAvailable ? "9.9" : nil)
        let image = MenuBarIconImage.image(style: style, updateAvailable: updateAvailable, description: description)
        #expect(image.isTemplate)
        #expect(image.accessibilityDescription == description)
        if style != .classic {
            #expect(image.size == CGSize(width: 22, height: 18))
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

    /// The update image clears a radius-3 circle at (20, 2) for the dot. It removes ink from Filled,
    /// Outline and Framed; Small and Classic do not reach the circle, so their images stay the same.
    @Test(arguments: MenuBarIconStyle.allCases, [1, 2])
    func updateImagesCutTheMarkAtTheDot(style: MenuBarIconStyle, scale: Int) throws {
        let normal = try render(MenuBarIconImage.image(style: style, updateAvailable: false), scale: scale)
        let update = try render(MenuBarIconImage.image(style: style, updateAvailable: true), scale: scale)
        let normalInk = alphaValues(normal), updateInk = alphaValues(update)
        switch style {
        case .filled, .outline, .framed:
            #expect(updateInk.reduce(0, +) < normalInk.reduce(0, +))
        case .small, .classic:
            #expect(updateInk == normalInk)
        }
        // Inside the cut circle nothing is drawn, with a margin for edge antialiasing. Classic has no
        // cut: its symbol has another size, and the dot sits beside it.
        guard style != .classic else { return }
        let centre = MenuBarIconImage.updateCentre
        let step = 1 / CGFloat(scale)
        for y in stride(from: step / 2, to: MenuBarIconImage.canvas.height, by: step) {
            for x in stride(from: step / 2, to: MenuBarIconImage.canvas.width, by: step) {
                guard hypot(x - centre.x, y - centre.y) < MenuBarIconImage.cutRadius - step else { continue }
                #expect(alpha(update, at: CGPoint(x: x, y: y)) == 0, "\(style) has ink inside the cut at (\(x), \(y))")
            }
        }
    }

    /// Classic is today's SF Symbol, unchanged in both states.
    @Test func classicIsTheEarlierSymbol() throws {
        let symbol = try #require(NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        let classic = MenuBarIconImage.image(style: .classic, updateAvailable: false)
        #expect(classic.size == symbol.size)
        #expect(try alphaValues(render(classic, scale: 2)) == alphaValues(render(symbol, scale: 2)))
        let update = MenuBarIconImage.image(style: .classic, updateAvailable: true)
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
    @Test func updateDotSitsOnTheCutInBothCoordinateSystems() {
        let image = CGRect(x: 1, y: 3, width: 22, height: 18)
        #expect(MenuBarUpdateDotView.frame(imageRect: image, isFlipped: true) == CGRect(x: 19, y: 3, width: 4, height: 4))
        #expect(MenuBarUpdateDotView.frame(imageRect: image, isFlipped: false) == CGRect(x: 19, y: 17, width: 4, height: 4))
        let canvasCentre = CGPoint(x: 11 + MenuBarUpdateDotView.offsetFromImageCentre.dx,
                                   y: 9 + MenuBarUpdateDotView.offsetFromImageCentre.dy)
        #expect(canvasCentre == MenuBarIconImage.updateCentre)
    }

    @Test func updateDotIsBlueNeverTakesClicksAndFollowsTheButton() throws {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        button.image = MenuBarIconImage.image(style: .filled, updateAvailable: true)
        button.imagePosition = .imageOnly
        button.isBordered = false
        let dot = MenuBarUpdateDotView(frame: .zero)
        button.addSubview(dot)
        dot.place(on: button)
        #expect(dot.frame.size == CGSize(width: 4, height: 4))
        #expect(dot.hitTest(NSPoint(x: dot.frame.midX, y: dot.frame.midY)) == nil)
        #expect(!dot.isAccessibilityElement())
        #expect(button.bounds.contains(dot.frame))
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = dot.bounds.size
        dot.appearance = NSAppearance(named: .aqua)
        dot.cacheDisplay(in: dot.bounds, to: rep)
        let centre = try #require(rep.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        #expect(centre.blueComponent > 0.9 && centre.redComponent < 0.2 && centre.alphaComponent > 0.99)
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

    @Test func menuBarSearchFindsTheIconSettings() {
        for term in ["Menu bar icons", "Icon style", "Classic", "Filled", "Outline", "Small", "Framed",
                     "Show menu bar icon", "Show Repair Layout icon", "Repair Layout", "update"] {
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
        for label in ["Menu bar icons", "Show menu bar icon", "Icon style", "Show Repair Layout icon"] {
            #expect(menuBarText.contains(label), "Menu Bar must show \(label)")
        }
    }

    /// Whether the tile named `title` is enabled, or nil when it is not in the accessibility tree.
    private func tileEnabled(_ host: SettingsSnapshotHost, _ title: String) -> Bool? {
        guard let tile = accessibilityElements(host.view).first(where: {
            string($0, #selector(NSAccessibilityProtocol.accessibilityLabel)) == title
                && string($0, #selector(NSAccessibilityProtocol.accessibilityRole)) == NSAccessibility.Role.button.rawValue
        }) else { return nil }
        let selector = #selector(NSAccessibilityProtocol.isAccessibilityEnabled)
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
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
