import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication) struct WindowLayoutChoiceTests {

    @Test @MainActor func renderingLegacyValuesDoesNotRewriteConfiguration() throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.updateConfiguration {
            $0.dividerThickness = 6
            $0.bentoSwapHoverDelay = 0.5
            $0.overlayAppearance.transparency = 0.4
        }
        let original = model.configuration
        for mode in LayoutMode.availableModes {
            let host = try SettingsSnapshotHost(WindowLayoutSettings(model: model, settingsMode: mode),
                                                dark: false, width: 770, height: 2400, fitHeight: false)
            defer { host.close() }
            let bitmap = try host.render()
            #expect(bitmap.pixelsWide > 0)
            #expect(model.configuration == original)
        }
    }
}
