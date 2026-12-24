// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// The size samples in Settings must use the live panel geometry, so a caption
/// or an actual-size sample never promises a size the panel does not draw.
@MainActor struct SwitchingSettingsVisualTests {

    @Test(.appTestApplication, .settingsUI,
          arguments: [(.windowSwitcher, 480), (.windowPreviews, 480), (.desktopBar, 480), (.desktopBar, 1100)] as [(SettingsDestination, Double)])
    func pagesFitNarrowAndWideColumnsAndChangeNoFeature(page: SettingsDestination, width: Double) async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let runtime = WorkspaceRuntime(model: model, defaults: MemoryDefaults(),
                                       store: WorkspaceStore(url: FileManager.default.temporaryDirectory
                                           .appendingPathComponent("SwitchingVisual-" + UUID().uuidString + ".json")))
        defer { runtime.stop() }
        if page == .desktopBar { runtime.switching.matchDockSize = false }
        let frames = SettingsFrameProbe()
        let rows = SettingsRowProbe()
        // Offscreen scroll views omit their accessibility children, so the page opens its sample itself.
        let content = SwitchingSettings(runtime: runtime, page: page, show: { _ in }, opensSample: true)
            .environment(\.settingsFrameProbe, frames)
            .environment(\.settingsRowProbe, rows)
        let host = try SettingsSnapshotHost(content, dark: false, width: width, height: 1600, fitHeight: false,
                                            settleFixedHeight: false)
        defer { host.close() }
        try await waitForSettingsUI("the size choices", in: host.view) {
            SwitchingSize.allCases.allSatisfy { frames.frames["size choice \($0.title)"] != nil }
        }
        host.settle()
        let choices = SwitchingSize.allCases.compactMap { frames.frames["size choice \($0.title)"] }
        for frame in choices {
            #expect(frame.minX >= -0.5 && frame.maxX <= width + 0.5, "\(frame) escapes \(width) pt")
            #expect(frame.width >= 96, "a size choice is too narrow at \(width) pt")
        }
        // The three sizes sit in one row, left to right.
        #expect(choices.map(\.minX) == choices.map(\.minX).sorted())
        #expect(Set(choices.map { $0.minY.rounded() }).count == 1)
        let title = page == .windowSwitcher ? "Switcher size" : page == .windowPreviews ? "Picture size" : "Bar size"
        #expect(rows.titles.contains(title))
        #expect(!rows.titles.contains("Windows on every desktop"))
        #expect(!rows.titles.contains("Windows on the current desktops"))
        #expect(rows.titles.contains("Pictures from other desktops") == (page == .windowPreviews))
        #expect(rows.titles.contains("Show windows on hover") == (page == .windowPreviews))
        if page == .windowSwitcher {
            #expect(rows.titles.contains("Show on") && rows.titles.contains("Include windows on other desktops"))
        }
        // The actual-size sample stays inside the column and scrolls instead of widening the page.
        try await waitForSettingsUI("the actual-size sample", in: host.view) { frames.frames["size sample"] != nil }
        host.settle()
        let stage = try #require(frames.frames["size sample"])
        #expect(stage.minX >= -0.5 && stage.maxX <= width + 0.5, "\(stage) escapes \(width) pt")
        #expect(stage.height >= 60)
        if page == .desktopBar {
            let scene = try #require(DesktopBarSampleScene(style: runtime.switching.style,
                                                           thickness: runtime.switching.barSize.barThickness))
            #expect(stage.height >= scene.size.height, "the stage clips the drawer or the desktop preview")
        }
        #expect(!runtime.switching.dock && runtime.trigger == .off && !model.windowPreviews.requested)
    }

}

extension SwitchingSettingsVisualTests {
}
