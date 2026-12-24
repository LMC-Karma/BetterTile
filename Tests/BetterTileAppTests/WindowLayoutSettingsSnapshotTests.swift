import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication, .serialized) struct WindowLayoutSettingsSnapshotTests {
    private enum State: String, CaseIterable {
        case adaptive, tabbed, tabbedOnePerPane, tabbedKeepAdaptive, modified
    }

    private func render(state: State, dark: Bool, width: Double, glass: Bool, directory: String?) throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.updateConfiguration { $0.overlayAppearance.useLiquidGlass = glass }
        let mode: LayoutMode = state == .tabbed || state == .tabbedOnePerPane || state == .tabbedKeepAdaptive ? .tabbed : .bento
        model.hasAccessibilityPermission = true
        model.setActiveMode(mode)
        if state == .tabbedOnePerPane {
            model.configuration.tabbedEntryPlacement = .onePerPane
        }
        if state == .tabbedKeepAdaptive {
            model.configuration.tabbedEntryPlacement = .keepAdaptivePanes
        }
        if state == .modified {
            model.assign(shortcut: nil, to: .leftHalf)
            model.updateConfiguration {
                $0.keepsDesktopLayoutsAcrossDisplays = false
                $0.bentoInnerGap = 11
                $0.overlayAppearance.transparency = 0.73
                $0.dividerThickness = 12
            }
        }
        let original = model.configuration
        let host = try SettingsSnapshotHost(
            WindowLayoutSettings(model: model, settingsMode: mode),
            dark: dark, width: width, height: 3200, fitHeight: false
        )
        defer { host.close() }
        let bitmap = try host.render()
        #expect(bitmap.pixelsWide >= Int(width))
        #expect(bitmap.pixelsHigh >= 3200)
        #expect(model.configuration == original)
        guard let directory else { return }
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "window-layout-\(state.rawValue)-\(dark ? "dark" : "light")-\(Int(width))-\(glass ? "glass" : "solid").png"
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent(name))
    }
}

// Native pointer capture and window ordering are process-wide. Share the UI
// lease with other pointer tests so an ordered snapshot host cannot steal input.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct FeedbackPageControlInputTests {

    private func previewViews(_ view: NSView) -> [NSView] {
        let own = String(describing: type(of: view)) == "DividerLensPreviewView" ? [view] : []
        return own + view.subviews.flatMap(previewViews)
    }

    private func png(_ host: SettingsSnapshotHost, in rect: CGRect? = nil) throws -> Data {
        guard let rect else { return try #require(host.render().representation(using: .png, properties: [:])) }
        let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: rect))
        let appearance = try #require(host.view.appearance)
        appearance.performAsCurrentDrawingAppearance { host.view.cacheDisplay(in: rect, to: bitmap) }
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test func dragSnappingSwitchTurnsOffAndOnWithoutChangingAssignments() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.updateConfiguration {
            $0.snappingEnabled = true
            $0.macOSTilingRecommendationAcknowledged = true
        }
        let assignments = model.configuration.snapAreaBindings
        let host = try SettingsSnapshotHost(ZoneSettings(model: model), dark: false,
                                            width: 980, height: 1400, fitHeight: false)
        defer { host.close() }
        host.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
        host.window.orderFront(nil)
        func switches(_ view: NSView) -> [NSView] {
            let own = String(describing: type(of: view)) == "PlatformSwitch" ? [view] : []
            return own + view.subviews.flatMap(switches)
        }
        try await waitForSettingsUI("the Snap Zones switches", in: host.view) { !switches(host.view).isEmpty }
        host.settle()
        let toggle = try #require(switches(host.view).min {
            $0.convert($0.bounds, to: host.view).minY < $1.convert($1.bounds, to: host.view).minY
        })
        let frame = try await waitForStableFrame(of: toggle, in: host, "the Drag snapping switch")
        // The first switch belongs to the first group, ahead of the zone diagram.
        #expect(frame.midY < 100)
        for expected in [false, true] {
            try performNativeMouseClick(at: host.view.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil), in: host.window)
            try await waitForSettingsUI("Drag snapping \(expected ? "on" : "off")", in: host.view) {
                model.configuration.snappingEnabled == expected
            }
            #expect(model.configuration.snappingEnabled == expected)
            #expect(model.configuration.snapAreaBindings == assignments)
        }
    }

}

