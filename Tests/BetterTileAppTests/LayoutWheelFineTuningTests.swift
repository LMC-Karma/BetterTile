import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .settingsUI) struct LayoutWheelFineTuningTests {

    @Test func sliderRoundTripsNeverMarkUntouchedPresetsModified() {
        for preset in LayoutWheelLiquidSettings.Preset.allCases {
            var settings = LayoutWheelLiquidSettings(preset: preset)
            let original = settings
            for control in LayoutWheelFeelControl.allCases {
                let position = control.position(for: settings[keyPath: control.keyPath])
                settings[keyPath: control.keyPath] = control.physicalValue(at: position)
                #expect(settings == original)
                #expect(!settings.isModified)
            }
        }
    }

    @Test func resetAppearanceKeepsLegacyStrengthsAndOtherWheelPreferences() {
        var wheel = LayoutWheelConfiguration(scale: 0.85)
        wheel.innerSlots[0] = .repairBento
        wheel.appearance.surfacePreset = .dark
        wheel.appearance.surfaceStrengths = .init(liquidGlass: 0.4, light: 0.6, dark: 0.2)
        let original = wheel
        wheel.appearance.liquid = .init(preset: .warm, appearance: .dark)
        wheel.appearance.size = .large
        wheel.appearance.resetLiquidAppearance()
        #expect(wheel.appearance.liquid == .init())
        #expect(wheel.appearance.size == .medium)
        #expect(wheel.appearance.surfacePreset == .liquidGlass)
        #expect(wheel.appearance.surfaceStrengths == original.appearance.surfaceStrengths)
        #expect(wheel.innerSlots == original.innerSlots)
        #expect(wheel.triggers == original.triggers)
    }

    /// The other theme and size are only for pictures: `BT_WHEEL_FINE_TUNING_SNAPSHOTS` writes them.
    @Test func rowAndEverySheetTabRenderWithoutMutations() async throws {
        let writesPictures = ProcessInfo.processInfo.environment["BT_WHEEL_FINE_TUNING_SNAPSHOTS"] != nil
        for dark in writesPictures ? [false, true] : [false] {
            for (width, height) in writesPictures ? [(980.0, 640.0), (1280.0, 800.0)] : [(980.0, 640.0)] {
                let model = makeModel(system: FakeAppWindowSystem())
                defer { model.shutdown() }
                let before = model.configuration
                let appearance = Binding(get: { model.configuration.layoutWheel.appearance },
                    set: { value in model.updateConfiguration { $0.layoutWheel.appearance = value } })
                let page = try SettingsSnapshotHost(SettingsTestFactory.makeSettingsView(
                    model: model, openSetup: {}, selection: .layoutWheel), dark: dark,
                    width: width, height: height, fitHeight: false)
                defer { page.close() }
                try capture(page, name: "page-top-\(dark ? "dark" : "light")-\(Int(width))")
                if writesPictures {
                    let fullPage = try SettingsSnapshotHost(SettingsTestFactory.makeSettingsView(
                    model: model, openSetup: {}, selection: .layoutWheel), dark: dark,
                        width: width, height: 2400, fitHeight: false)
                    defer { fullPage.close() }
                    try capture(fullPage, name: "page-full-\(dark ? "dark" : "light")-\(Int(width))")
                }
                let snapshots = LayoutWheelStyleSnapshots()
                let row = try SettingsSnapshotHost(
                    VStack(alignment: .leading, spacing: SettingsSpacing.s6) {
                        SettingsPageHeader(destination: .layoutWheel)
                        LayoutWheelAppearanceControls(appearance: appearance, snapshots: snapshots, openFineTuning: {})
                        Spacer(minLength: 0)
                    }.padding(SettingsSpacing.s6).frame(width: width - 210)
                        .frame(maxWidth: .infinity, alignment: .trailing),
                    dark: dark, width: width, height: height, fitHeight: false)
                defer { row.close() }
                await snapshots.load(dark: dark, size: .medium)
                await Task.yield()
                row.settle()
                try capture(row, name: "appearance-\(dark ? "dark" : "light")-\(Int(width))")
                for tab in LayoutWheelFineTuningTab.allCases {
                    let host = try SettingsSnapshotHost(
                        LayoutWheelFineTuningSheet(appearance: appearance, initialTab: tab)
                            .clipShape(.settings(SettingsRadius.panel))
                            .frame(maxWidth: .infinity, maxHeight: .infinity),
                        dark: dark, width: width, height: height, fitHeight: false)
                    defer { host.close() }
                    try capture(host, name: "sheet-\(tab.rawValue)-\(dark ? "dark" : "light")-\(Int(width))")
                    #expect(host.view.fittingSize.width <= width)
                }
                #expect(model.configuration == before)
            }
        }
    }

    private func click(_ control: LayoutWheelSettingsControl, frames: WheelControlFrames,
                       host: SettingsSnapshotHost) async throws {
        try await waitForSettingsUI("frame for \(control)", in: host.view) {
            frames.values[control].map { !$0.isEmpty } ?? false
        }
        let frame = try #require(frames.values[control])
        try click(CGPoint(x: frame.midX, y: frame.midY), host: host)
    }

    /// A native control, such as the segmented Appearance picker or a switch, tracks the press in its own event loop.
    /// Sent alone, the mouse-down left that loop waiting for a release the test never sent. `performNativeMouseClick`
    /// queues the mouse-up before it sends the mouse-down, so the loop takes the release and returns.
    private func click(_ point: CGPoint, host: SettingsSnapshotHost) throws {
        try performNativeMouseClick(at: host.view.convert(point, to: nil), in: host.window)
    }

    private func capture(_ host: SettingsSnapshotHost, name: String) throws {
        let bitmap = try host.render()
        #expect(bitmap.pixelsWide >= Int(host.view.frame.width))
        guard let directory = ProcessInfo.processInfo.environment["BT_WHEEL_FINE_TUNING_SNAPSHOTS"] else { return }
        let folder = URL(filePath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appending(path: name + ".png"))
    }
}

@MainActor private final class WheelControlFrames {
    var values: [LayoutWheelSettingsControl: CGRect] = [:]
}
