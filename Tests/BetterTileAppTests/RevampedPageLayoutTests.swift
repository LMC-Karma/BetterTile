import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// The revamped General and Window Layout pages: every row from the inventory shows as a shared 44 pt
/// `SettingsRow`, each mode group shows only its own rows, and the resets restore the defaults. With
/// `BT_SNAPSHOT_DIR` set, the pages are also written as PNG files for a visual check.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct RevampedPageLayoutTests {

    private static let windowModeRows = [
        "Default mode", "Keep desktop modes when displays change", "When a desktop has one window", "Leave space for Dock",
    ]

    private static let allModeRows = ["Window feedback", "Window motion", "Divider width", "Use Liquid Glass", "Glass transparency"]

    private static let modeRows: [LayoutMode: [String]] = [
        .manual: ["Resize adjacent windows together"],
        .bento: ["New window side", "Balance on new window", "Pane gap", "Swap delay"],
        .tabbed: ["Place windows", "Tab bar presentation", "Restore pane size when switching tabs"],
    ]

    /// Hosts `page` and returns the title of every `SettingsRow` that appeared.
    private func rows(
        _ page: some View, dark: Bool = false, width: Double = 770, snapshot name: String? = nil
    ) throws -> Set<String> {
        let probe = SettingsRowProbe()
        let host = try SettingsSnapshotHost(page.environment(\.settingsRowProbe, probe), dark: dark, width: width,
                                            height: 3600, fitHeight: false)
        defer { host.close() }
        host.settle()
        if let name, let directory = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"] {
            let folder = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try #require(host.render().representation(using: .png, properties: [:]))
            try data.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light")-\(Int(width)).png"))
        }
        return probe.titles
    }

    @Test(arguments: [LayoutMode.manual, .bento, .tabbed])
    func windowLayoutShowsOnlyTheChosenModeRows(mode: LayoutMode) throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        let original = model.configuration
        for dark in ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"] == nil ? [false] : [false, true] {
            let shown = try rows(WindowLayoutSettings(model: model, settingsMode: mode), dark: dark,
                                 snapshot: "window-layout-\(mode.title.lowercased())")
            for title in Self.windowModeRows + Self.allModeRows + (Self.modeRows[mode] ?? []) {
                #expect(shown.contains(title), "\(title) row not shown: \(shown.sorted())")
            }
            for (other, titles) in Self.modeRows where other != mode {
                for title in titles { #expect(!shown.contains(title), "\(title) shows for \(mode.title)") }
            }
        }
        #expect(model.configuration == original, "Showing the page changes no setting")
    }

    @Test func adaptiveControlsWriteAndResetRestoresDefaults() {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let page = WindowLayoutSettings(model: model, settingsMode: .bento)
        let defaults = BetterTileConfiguration()
        #expect(page.adaptiveSettingsAreAtDefault)
        page.newWindowSideBinding.wrappedValue = .top
        page.paneGapBinding.wrappedValue = 7
        #expect(model.configuration.bentoNewWindowSide == .top)
        #expect(model.configuration.bentoInnerGap == 7)
        #expect(!page.adaptiveSettingsAreAtDefault)
        page.resetAdaptiveSettings()
        #expect(page.adaptiveSettingsAreAtDefault)
        #expect(model.configuration.bentoNewWindowSide == defaults.bentoNewWindowSide)
        #expect(model.configuration.bentoInnerGap == defaults.bentoInnerGap)
    }

    @Test func windowModeResetKeepsThisDesktopsMode() {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        model.setActiveMode(.tabbed)
        let page = WindowLayoutSettings(model: model)
        #expect(page.windowModeSettingsAreAtDefault)
        model.updateConfiguration {
            $0.defaultLayoutMode = .bento
            $0.leavesSpaceForDock = true
            $0.keepsDesktopLayoutsAcrossDisplays = false
            $0.singleWindowPlacement = nil
        }
        #expect(!page.windowModeSettingsAreAtDefault)
        page.resetWindowModeSettings()
        #expect(page.windowModeSettingsAreAtDefault)
        #expect(model.activeLayoutMode == .tabbed)
    }

    private func generalPage(_ model: BetterTileModel, openShortcuts: @escaping () -> Void = {},
                             openWindowLayout: @escaping () -> Void = {}) -> GeneralSettings {
        var page = SettingsTestFactory.makeGeneralSettingsPage(
            model: model, openSetup: {}, search: "", openShortcuts: openShortcuts, openSnapZones: {},
            launchAtLogin: FakeLaunchAtLogin(.off)
        )
        page.openWindowLayout = openWindowLayout
        return page
    }

    @Test func defaultModeAndShortcutsCardsOpenTheirPages() async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        var opened: [String] = []
        let probe = SettingsFrameProbe()
        let page = generalPage(model, openShortcuts: { opened.append("Shortcuts") },
                               openWindowLayout: { opened.append("Window Layout") })
        let host = try SettingsSnapshotHost(page.environment(\.settingsFrameProbe, probe),
                                            dark: false, width: 850, height: 900, fitHeight: false)
        defer { host.close() }
        host.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
        host.window.orderFront(nil)
        try await waitForSettingsUI("the status cards", in: host.view) { probe.frames["status card 3"] != nil }
        host.settle()
        func click(_ index: Int) throws {
            let card = try #require(probe.frames["status card \(index)"])
            try performNativeMouseClick(at: host.view.convert(CGPoint(x: card.midX, y: card.midY), to: nil), in: host.window)
        }
        try click(1)
        try await waitForSettingsUI("Window Layout opened", in: host.view) { opened == ["Window Layout"] }
        try click(3)
        try await waitForSettingsUI("Shortcuts opened", in: host.view) { opened == ["Window Layout", "Shortcuts"] }
        try click(4)
        try await waitForSettingsUI("Screen Recording opens Window Previews", in: host.view) {
            model.requestedSettingsDestination == .windowPreviews
        }
        #expect(!model.windowPreviews.requested)
        // The Accessibility and Updates cards are not links.
        try click(0)
        try click(2)
        host.settle()
        #expect(opened == ["Window Layout", "Shortcuts"])
    }

    /// A mode card sets this desktop's mode and shows that mode's settings. "Show settings for" then still
    /// shows another mode's settings without changing the desktop.
    @Test func modeCardShowsItsSettingsAndTheSwitchStaysIndependent() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        model.setActiveMode(.manual)
        let frames = SettingsFrameProbe(), rows = SettingsRowProbe()
        let page = WindowLayoutSettings(model: model, settingsMode: .manual)
            .environment(\.settingsFrameProbe, frames)
            .environment(\.settingsRowProbe, rows)
        let host = try SettingsSnapshotHost(page, dark: false, width: 850, height: 1400, fitHeight: false)
        defer { host.close() }
        host.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
        host.window.orderFront(nil)
        try await waitForSettingsUI("the mode cards", in: host.view) { frames.frames["mode card Tabbed"] != nil }
        host.settle()
        #expect(!rows.titles.contains("Place windows"))
        let card = try #require(frames.frames["mode card Tabbed"])
        try performNativeMouseClick(at: host.view.convert(CGPoint(x: card.midX, y: card.midY), to: nil), in: host.window)
        try await waitForSettingsUI("Tabbed and its settings", in: host.view) {
            model.activeLayoutMode == .tabbed && rows.titles.contains("Apply starting layout")
        }
        #expect(rows.titles.contains("Place windows"))
        func segmented(_ view: NSView) -> [NSSegmentedControl] {
            ((view as? NSSegmentedControl).map { [$0] } ?? []) + view.subviews.flatMap(segmented)
        }
        let modeSwitch = try #require(segmented(host.view).first { control in
            control.segmentCount == 3 && (0 ..< 3).map { control.label(forSegment: $0) } == ["Manual", "Adaptive", "Tabbed"]
        })
        #expect(modeSwitch.selectedSegment == 2)
        modeSwitch.selectedSegment = 1
        _ = modeSwitch.sendAction(modeSwitch.action, to: modeSwitch.target)
        try await waitForSettingsUI("the Adaptive settings", in: host.view) { rows.titles.contains("Pane gap") }
        #expect(model.activeLayoutMode == .tabbed, "Show settings for changes no setting")
    }

}
