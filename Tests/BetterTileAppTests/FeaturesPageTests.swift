// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// The Features page beside the page of one feature, over the same model.
@MainActor private struct FeaturePages {
    let stage: FeatureStage
    let features: SettingsSnapshotHost
    let own: SettingsSnapshotHost
    let ownFrames = SettingsFrameProbe()

    init(_ stage: FeatureStage, _ page: SettingsDestination, search: String = "") throws {
        self.stage = stage
        features = try SettingsSnapshotHost(FeaturesSettings(model: stage.model).environment(\.accessibilityEnabled, true),
                                            dark: false, width: 760, height: 1000, fitHeight: false)
        own = try SettingsSnapshotHost(
            SettingsTestFactory.makeSettingsView(model: stage.model, openSetup: {}, selection: page, search: search)
                .defaultAppStorage(MemoryDefaults())
                .environment(\.accessibilityEnabled, true)
                .environment(\.settingsFrameProbe, ownFrames),
            dark: false, width: 1060, height: 1400, fitHeight: false)
    }

    func close() { features.close(); own.close() }

    static func switches(in host: SettingsSnapshotHost) -> [NSSwitch] {
        func all(_ view: NSView) -> [NSSwitch] { ((view as? NSSwitch).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return all(host.view).sorted { $0.convert($0.bounds, to: host.view).minY < $1.convert($1.bounds, to: host.view).minY }
    }

    /// The rows are in the order of the features.
    func featureSwitch(_ feature: AppFeature) -> NSSwitch? {
        let all = Self.switches(in: features)
        guard all.count == AppFeature.allCases.count, let index = AppFeature.allCases.firstIndex(of: feature) else { return nil }
        return all[index]
    }

    func ownSwitch(_ title: String) -> NSSwitch? {
        guard let frame = ownFrames.frames["search-setting-\(title)"] else { return nil }
        return Self.switches(in: own).first {
            let place = $0.convert($0.bounds, to: own.view)
            return frame.contains(CGPoint(x: place.midX, y: place.midY))
        }
    }

    /// The banner of a feature that is off, with Turn On at its trailing end.
    var banner: CGRect? { ownFrames.frames["feature-off"] }
    func pressTurnOn() throws {
        own.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
        own.window.orderFront(nil)
        own.settle()
        let frame = try #require(banner)
        try performNativeMouseClick(at: own.view.convert(CGPoint(x: frame.maxX - 40, y: frame.midY), to: nil), in: own.window)
    }

}

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct FeaturesPageTests {
    nonisolated static let ownSwitches: [(AppFeature, String)] = [
        (.dragSnapping, "Drag snapping"), (.linkedResizing, "Resize adjacent windows together"), (.layoutWheel, "Layout Wheel"),
        (.dockWindowPreviews, "Show windows on hover"), (.desktopBar, "Show Desktop Bar"), (.focusEffects, "Show focus effects"),
    ]

    /// What’s New uses the same switch as the Features page.
    @Test func whatsNewTurnsAFeatureOn() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        let host = try SettingsSnapshotHost(SetupAssistantView(model: stage.model, initialPage: .whatsNew, close: {}),
                                            dark: false, width: 760, height: 712, fitHeight: false)
        defer { host.close() }
        try #require(!stage.model.isOn(.windowSwitcher))
        try #require(FeaturePages.switches(in: host).first).performClick(nil)
        #expect(stage.model.isOn(.windowSwitcher))
    }

    /// Two pages on the screen at once. A click on either switch moves both.
    @Test(arguments: ownSwitches) func bothPlacesAgreeAtOnce(_ row: (feature: AppFeature, title: String)) async throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        let pages = try FeaturePages(stage, row.feature.page, search: row.title)
        defer { pages.close() }
        try await waitForSettingsUI("both switches", in: pages.own.view, timeout: .seconds(5)) {
            pages.ownSwitch(row.title) != nil && pages.featureSwitch(row.feature) != nil
        }
        for press in [pages.featureSwitch, { _ in pages.ownSwitch(row.title) }] {
            let before = stage.model.isOn(row.feature)
            try #require(press(row.feature)).performClick(nil)
            #expect(stage.model.isOn(row.feature) == !before)
            let state: NSControl.StateValue = before ? .off : .on
            try await waitForSettingsUI("the same state in both places", in: pages.own.view, timeout: .seconds(5)) {
                pages.features.view.layoutSubtreeIfNeeded()
                return pages.ownSwitch(row.title)?.state == state && pages.featureSwitch(row.feature)?.state == state
            }
        }
    }

    /// The page of a feature that is off says so at its top, and turns that feature on. A feature that is on has no banner.
    @Test(arguments: AppFeature.allCases.filter { AppFeature.at($0.page) == $0 })
    func thePageOfAnOffFeatureTurnsItOn(_ feature: AppFeature) async throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        _ = stage.model.setFeature(feature, true)
        let pages = try FeaturePages(stage, feature.page)
        defer { pages.close() }
        try await waitForSettingsUI("the page", in: pages.own.view, timeout: .seconds(5)) { pages.ownFrames.frames.count > 1 }
        #expect(stage.model.isOn(feature) && pages.banner == nil)
        _ = stage.model.setFeature(feature, false)
        #expect(SettingsSidebarMarks.isOff(feature.page, model: stage.model))
        try await waitForSettingsUI("the banner", in: pages.own.view, timeout: .seconds(5)) { pages.banner != nil }
        // The page header, then the banner. A notice about macOS can come before it.
        #expect(try #require(pages.banner).minY < 260)
        try pages.pressTurnOn()
        try await waitForSettingsUI("the feature", in: pages.own.view, timeout: .seconds(5)) { stage.model.isOn(feature) }
        #expect(!SettingsSidebarMarks.isOff(feature.page, model: stage.model))
    }

    // MARK: Search

    private func keys(_ text: String) -> [SettingsSearchKey] {
        SettingsSearchIndex.index.results(for: text).hits.map { SettingsSearchIndex.entries[$0.entry].key }
    }

    @Test(arguments: AppFeature.allCases) func theSearchFindsEachSwitchButTheOwnPageFirst(_ feature: AppFeature) throws {
        let found = keys(feature.title)
        let switchKey = SettingsSearchKey(page: .features, kind: .setting, title: feature.title)
        #expect(found.first?.page == feature.page, "\(found.prefix(3))")
        #expect(found.contains(switchKey))
        for verb in ["turn off", "disable"] {
            #expect(keys("\(verb) \(feature.title)").contains(switchKey), "\(verb)")
            #expect(keys(verb).contains(switchKey), "\(verb)")
        }
    }

    // MARK: Panel

}
