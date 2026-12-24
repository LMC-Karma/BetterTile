import AppKit
import SwiftUI
import BetterTileTestSupport
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelGlassTests {
    private func revealed(_ sector: LayoutWheelSector = .top) -> LayoutWheelSceneInput {
        var fan = LayoutWheelFanState()
        let angle = sector.drawnCenterAngle.radians
        let point = BTPoint(x: cos(angle) * 124, y: sin(angle) * 124)
        fan.update(vector: point, at: 0, geometry: LayoutWheelMetrics.grouped.fanGeometry)
        fan.update(vector: point, at: 0.2, geometry: LayoutWheelMetrics.grouped.fanGeometry)
        return .init(configuration: .init(style: .grouped, levelCount: .two), selection: fan.selection, fan: fan)
    }

    @Test(arguments: [60.0, 120.0]) func idleStopsWithoutAnotherFrame(hz: Double) {
        let clock = WheelTestClock()
        let scene = LayoutWheelGlassRenderer(clock: clock)
        defer { scene.stop() }
        let rest = LayoutWheelSceneInput(configuration: .init(style: .grouped, levelCount: .two))
        scene.configure(rest, reduceMotion: false)
        #expect(!clock.isRunning)
        let input = revealed()
        scene.configure(input, reduceMotion: false)
        #expect(clock.isRunning)
        clock.settle(hz: hz)
        #expect(scene.motion.isAtRest && !clock.isRunning)
        #expect(scene.renderedFrameCount < Int(hz * 0.3))
        let frames = scene.renderedFrameCount, starts = clock.starts
        for _ in 0..<300 { clock.frame(hz: hz); scene.configure(input, reduceMotion: false) }
        #expect(scene.renderedFrameCount == frames && clock.starts == starts)
        #expect(scene.input?.fan.optionIndex == nil)
        #expect(scene.input?.fan.command == .windowAction(.maximize))
    }

    @Test func reduceMotionSnapsAnInFlightFanAndRemovesCosmeticTravel() {
        let clock = WheelTestClock()
        let renderer = LayoutWheelGlassRenderer(clock: clock)
        defer { renderer.stop() }
        let input = revealed(.left)
        renderer.configure(input, reduceMotion: false)
        clock.frame()
        #expect(!renderer.motion.isAtRest)
        renderer.configure(input, reduceMotion: true)
        #expect(renderer.motion.isAtRest && !clock.isRunning)
        #expect(renderer.motion.reveals[LayoutWheelSector.left.rawValue].value == 1)
        #expect(renderer.input?.fan.optionIndex == nil && renderer.input?.fan.command == nil)
    }

    @Test func reopenRejectsAnOldClockAndCloseRemovesTheHostingTree() throws {
        let clock = WheelTestClock()
        let scene = LayoutWheelGlassRenderer(clock: clock)
        let input = revealed()
        scene.configure(input, reduceMotion: false)
        scene.beginExit(.cancel) { Issue.record("Interrupted exit completed") }
        let stale = try #require(clock.callback)
        scene.configure(input, reduceMotion: false, newOpen: true)
        let frames = scene.renderedFrameCount
        stale(100)
        #expect(scene.exitPresentation == nil && scene.renderedFrameCount == frames)
        #expect(scene.hosting != nil)
        scene.stop()
        #expect(scene.hosting == nil && !clock.isRunning)
    }

    @Test func everySwitchSelectsTheRenderedFallback() {
        let renderer = LayoutWheelGlassRenderer(clock: WheelTestClock())
        defer { renderer.stop() }
        for glass in [false, true] {
            for rt in [false, true] {
                for contrast in [false, true] {
                    renderer.configure(.init(configuration: .init(), appearance: .init(useLiquidGlass: glass)),
                        reduceMotion: true, reduceTransparency: rt, increasedContrast: contrast)
                    #expect(renderer.usesGlass == (glass && !rt && !contrast))
                    #expect(renderer.hosting?.rootView.reduceTransparency == rt)
                    #expect(renderer.hosting?.rootView.increasedContrast == contrast)
                }
            }
        }
    }

    /// BetterTile's Settings override sets `NSApp.appearance`. The wheel panel
    /// must ignore it and keep the system appearance, so ink and plate follow
    /// the system.
    @Test(.macOSUI, arguments: [NSAppearance.Name.darkAqua, .aqua]) func settingsAppearanceOverrideIsIgnored(override: NSAppearance.Name) throws {
        let app = NSApplication.shared
        let saved = app.appearance
        defer { app.appearance = saved }
        app.appearance = NSAppearance(named: override)
        let system: NSAppearance.Name = override == .darkAqua ? .aqua : .darkAqua
        let presenter = LayoutWheelPanelPresenter(renderer: LayoutWheelGlassRenderer(clock: WheelTestClock()),
                                                  capturePolicy: OverlayCapturePolicy(), systemAppearance: { NSAppearance(named: system)! })
        defer { presenter.close() }
        let placement = LayoutWheelPlacement.clamped(anchor: BTPoint(x: -5000, y: -5000), diameter: 300,
            visibleFrame: BTRect(x: -6000, y: -6000, width: 2000, height: 2000))
        presenter.open(.init(configuration: .init(), placement: placement, selection: nil, unavailableCommands: []))
        let hosting = try #require(presenter.hosting)
        #expect(hosting.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == system)
        #expect(app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == override)
        // The default provider reads the global preference, not the override.
        let dark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        #expect(LayoutWheelPanelPresenter.currentSystemAppearance().bestMatch(from: [.darkAqua, .aqua]) == (dark ? .darkAqua : .aqua))
    }

}
