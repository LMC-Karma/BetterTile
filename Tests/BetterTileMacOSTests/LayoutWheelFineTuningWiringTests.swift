import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelFineTuningWiringTests {
    @Test func everySettingMapsToProductRendererAndContent() {
        var wheel = LayoutWheelConfiguration(style: .grouped, levelCount: .two)
        wheel.appearance.liquid.look = .init(material: .clear, highlightColour: .violet, names: .underIcons, actionTint: true)
        wheel.appearance.liquid.motion = .init(opening: .quick, closing: .sink, pointerLean: true, leanAmount: 13)
        wheel.appearance.liquid.feel = .init(tension: 5, ringing: 0.8, bulge: 15, stretch: 57,
                                            splash: 2, magnetDamping: 0.9, dropletResponse: 0.7)
        wheel.appearance.liquid.translucency = .init(light: 0.15, dark: 0.8)
        wheel.appearance.liquid.submenus = .init(arrangement: .clusterAboveThree, keepOpen: .withinGroupAngle)
        let renderer = LayoutWheelLiquidPresenter()
        renderer.panelForTesting.animationBehavior = .none
        LayoutWheelLiquidDefaults.apply(to: renderer, configuration: wheel, appearance: .init(), systemDark: true)
        #expect(renderer.tuning.tension == 5)
        #expect(renderer.tuning.ringing == 0.8)
        #expect(renderer.tuning.bulge == 15)
        #expect(renderer.tuning.stretch == 57)
        #expect(renderer.tuning.splash == 2)
        #expect(renderer.tuning.magnetDamping == 0.9)
        #expect(renderer.tuning.dropletResponse == 0.7)
        #expect(renderer.tuning.opening == .quick && renderer.tuning.closing == .sink)
        #expect(renderer.tuning.drift == 13)
        #expect(renderer.material == .automatic && renderer.names == .underIcons && renderer.actionTint)
        #expect(renderer.accent == LayoutWheelLiquidDefaults.accent(.violet))
        #expect(renderer.translucency == 0.8)
        #expect(LayoutWheelLiquidDefaults.content(configuration: wheel).submenuLayout?.style == .clusterAboveThree)
        #expect(LayoutWheelLiquidDefaults.lockBeyondRim(configuration: wheel) == .withinGroupAngle)
        wheel.appearance.liquid.motion.pointerLean = false
        LayoutWheelLiquidDefaults.apply(to: renderer, configuration: wheel, appearance: .init())
        #expect(renderer.tuning.drift == 0)
        #expect(wheel.appearance.liquid.isModified)
        wheel.appearance.liquid.resetToStyleDefaults()
        LayoutWheelLiquidDefaults.apply(to: renderer, configuration: wheel, appearance: .init())
        #expect(!wheel.appearance.liquid.isModified)
        #expect(renderer.tuning.tension == 2.6 && renderer.material == .automatic && renderer.names == .centre)
    }

    @Test(arguments: [false, true]) func systemAndExplicitThemesChooseMatchingTranslucency(dark: Bool) {
        var wheel = LayoutWheelConfiguration()
        wheel.appearance.liquid.translucency = .init(light: 0.17, dark: 0.83)
        let renderer = LayoutWheelLiquidPresenter()
        renderer.panelForTesting.animationBehavior = .none
        LayoutWheelLiquidDefaults.apply(to: renderer, configuration: wheel, appearance: .init(), systemDark: dark)
        #expect(renderer.dark == nil && renderer.translucency == (dark ? 0.83 : 0.17))
        wheel.appearance.liquid.appearance = .light
        LayoutWheelLiquidDefaults.apply(to: renderer, configuration: wheel, appearance: .init(), systemDark: dark)
        #expect(renderer.dark == false && renderer.translucency == 0.17)
        wheel.appearance.liquid.appearance = .dark
        LayoutWheelLiquidDefaults.apply(to: renderer, configuration: wheel, appearance: .init(), systemDark: dark)
        #expect(renderer.dark == true && renderer.translucency == 0.83)
    }

    @Test func closedSettingsChangesPrepareOnlyThePipeline() {
        let adapter = LayoutWheelLiquidAdapter()
        var pipelines = 0, contents = 0, refreshes = 0
        adapter.pipelinePrepareHandler = { pipelines += 1; return true }
        adapter.prewarmHandler = { _ in contents += 1 }
        adapter.refreshAppearanceHandler = { refreshes += 1 }
        var wheel = LayoutWheelConfiguration()
        adapter.prewarm(configuration: wheel, appearance: .init())
        wheel.appearance.liquid.feel.tension = 5
        adapter.prewarm(configuration: wheel, appearance: .init())
        wheel.appearance.liquid.appearance = .dark
        adapter.prewarm(configuration: wheel, appearance: .init())
        wheel.appearance.liquid.look.names = .underIcons
        adapter.prewarm(configuration: wheel, appearance: .init())
        wheel.setGroup(.init(quickAction: .windowAction(.center), options: [.windowAction(.restore)]), at: .top)
        adapter.prewarm(configuration: wheel, appearance: .init())
        #expect(pipelines == 5)
        #expect(contents == 0 && refreshes == 0)
        #expect(adapter.renderer.atlasForTesting == nil)
        #expect(adapter.renderer.tuning.tension == 5 && adapter.renderer.dark == true && adapter.renderer.names == .underIcons)
    }

    @Test func openWheelPicksUpSettingsChangesWithoutClosedPrewarming() {
        let adapter = LayoutWheelLiquidAdapter()
        var open = true, pipelines = 0, contents = 0, refreshes = 0
        adapter.isOpenHandler = { open }
        adapter.pipelinePrepareHandler = { pipelines += 1; return true }
        adapter.prewarmHandler = { _ in contents += 1 }
        adapter.refreshAppearanceHandler = { refreshes += 1 }
        var wheel = LayoutWheelConfiguration()
        adapter.prewarm(configuration: wheel, appearance: .init())
        adapter.prewarm(configuration: wheel, appearance: .init())
        #expect(contents == 1 && refreshes == 1)
        wheel.appearance.liquid.selectPreset(.warm)
        adapter.prewarm(configuration: wheel, appearance: .init())
        #expect(adapter.renderer.accent == LayoutWheelLiquidDefaults.accent(.champagne))
        #expect(adapter.renderer.tuning.tension == 2.6 && adapter.renderer.tuning.bulge == 4)
        #expect(contents == 1 && refreshes == 2 && pipelines == 0)
        open = false
        wheel.appearance.liquid.look.names = .hidden
        adapter.prewarm(configuration: wheel, appearance: .init())
        #expect(contents == 1 && refreshes == 2 && pipelines == 1)
        open = true
        adapter.prewarm(configuration: wheel, appearance: .init())
        #expect(contents == 2 && refreshes == 3 && adapter.renderer.names == .hidden)
    }

    @Test(arguments: [false, true]) func previewFailuresDrawPanelWithMatchingGeometry(late: Bool) async throws {
        let coordinator = LayoutWheelLiquidPreview.Coordinator()
        coordinator.prepareHandler = { late }
        coordinator.openHandler = { _, _ in false }
        let host = NSView()
        var mode = LayoutWheelPreviewMode.liquid
        let wheel = LayoutWheelConfiguration(style: .grouped, levelCount: .two)
        coordinator.update(host, configuration: wheel, appearance: .init(), state: .init(), currentMode: .manual,
                           playback: nil, modeChanged: { mode = $0 })
        await Task.yield()
        #expect(mode == .panel)
        #expect(coordinator.fallback != nil && !host.subviews.isEmpty)
        let geometry = LayoutWheelPreviewGeometry(configuration: wheel, mode: mode)
        var actual = LayoutWheelFanState(), expected = LayoutWheelFanState()
        let vector = BTPoint(x: 0, y: -130)
        let result = geometry.update(vector: vector, at: 1, fan: &actual)
        expected.update(vector: vector, at: 1, geometry: LayoutWheelMetrics.grouped.fanGeometry(for: wheel))
        #expect(result == expected.selection)
        #expect(geometry.diameter == LayoutWheelMetrics.grouped.groupedPresentationDiameter)
        #expect(coordinator.fallback?.frame.width == CGFloat(geometry.diameter))
        coordinator.stop()
    }

    @Test func snapshotCacheIsBoundedByStyleThemeAndSizeAndReleasesImages() async {
        var calls = 0
        weak var image: NSImage?
        weak var cache: LayoutWheelStyleSnapshots?
        do {
            let snapshots = LayoutWheelStyleSnapshots { _, _, _ in calls += 1; return NSImage(size: .init(width: 20, height: 20)) }
            cache = snapshots
            #expect(snapshots.image(preset: .ice, dark: false, size: .medium) == nil)
            #expect(calls == 0) // A body read never creates a render.
            await snapshots.load(dark: false, size: .medium)
            image = snapshots.image(preset: .ice, dark: false, size: .medium)
            #expect(image != nil && calls == 4)
            await snapshots.load(dark: false, size: .medium)
            #expect(calls == 4)
            await snapshots.load(dark: true, size: .medium)
            #expect(snapshots.count == 8 && calls == 8)
            await snapshots.load(dark: true, size: .large)
            #expect(snapshots.count == 4 && calls == 12)
            let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            snapshots.observe(window: window)
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
            #expect(snapshots.count == 0 && !snapshots.isActive)
            await snapshots.load(dark: false, size: .large)
            #expect(calls == 12)
        }
        #expect(image == nil && cache == nil)
        let failed = LayoutWheelStyleSnapshots { _, _, _ in nil }
        await failed.load(dark: false, size: .medium)
        #expect(failed.image(preset: .ice, dark: false, size: .medium) == nil)
    }

    @Test(.liquidPipeline) func settingsPicturesBoundPixelStorageWithoutChangingLogicalSize() async throws {
        for size in LayoutWheelSize.allCases {
            let snapshots = LayoutWheelStyleSnapshots()
            await snapshots.load(dark: false, size: size)
            for preset in LayoutWheelLiquidSettings.Preset.allCases {
                let image = try #require(snapshots.image(preset: preset, dark: false, size: size))
                try #require(image.representations.count == 1)
                let representation = try #require(image.representations.first as? NSBitmapImageRep)
                let bitmap = try #require(representation.cgImage)
                #expect(bitmap.width > 0 && bitmap.width <= 256)
                #expect(bitmap.height == bitmap.width)
                var configuration = LayoutWheelConfiguration(style: .grouped, levelCount: .two)
                configuration.appearance.size = size
                configuration.appearance.liquid = .init(preset: preset, appearance: .light)
                let diameter = LayoutWheelLiquidDefaults.content(configuration: configuration, currentMode: .manual).diameter
                #expect(image.size == CGSize(width: diameter, height: diameter))
                if ProcessInfo.processInfo.environment["BT_SETTINGS_CARD_QA"] != nil {
                    print("SETTINGS_PICTURE_SIZE size=\(size.rawValue) preset=\(preset.rawValue) fullPixels=\(Int(ceil(diameter * 2))) actualPixels=\(bitmap.width)")
                }
            }
        }
    }

    static let settingsCardMaximumChannelDelta = 80 // measured 41–60 on macOS 27

}
