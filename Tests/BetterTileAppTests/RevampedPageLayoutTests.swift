import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// The revamped General and Window Layout pages: every row from the inventory shows at the 44 pt row
/// density, each mode group shows only its own rows, and the resets restore the defaults. With
/// `BT_SNAPSHOT_DIR` set, the pages are also written as PNG files for a visual check.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct RevampedPageLayoutTests {
    private static let generalRows = [
        "Launch at login", "Show Dock icon", "App icon", "Show overlays in screen recordings", "Result pills",
        "BetterTile appearance", "Setup Assistant", "BetterTile updates", "Enhanced accessibility",
        "Version", "License", "Third-Party Notices",
    ]

    private static let windowModeRows = [
        "Default mode", "Keep desktop modes when displays change", "When a desktop has one window", "Leave space for Dock",
    ]

    private static let allModeRows = ["Window feedback", "Divider width", "Use Liquid Glass", "Glass transparency"]

    private static let modeRows: [LayoutMode: [String]] = [
        .manual: ["Resize adjacent windows together"],
        .bento: ["New window side", "Balance on new window", "Pane gap", "Swap delay"],
        .tabbed: ["Place windows", "Tab bar presentation", "Restore pane size when switching tabs"],
    ]

    /// Hosts `page` and returns the density of every `SettingsRow` that appeared, by title.
    private func rows(
        _ page: some View, dark: Bool = false, width: Double = 770, snapshot name: String? = nil
    ) throws -> [String: Set<SettingsRowDensity>] {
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
        return probe.densities
    }

    @Test(arguments: [false, true])
    func generalShowsEveryRowAtTheStandardHeight(dark: Bool) throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        let page = SettingsTestFactory.makeGeneralSettingsPage(
            model: model, openSetup: {}, search: "", openShortcuts: {}, openSnapZones: {},
            launchAtLogin: FakeLaunchAtLogin(.off)
        )
        let densities = try rows(page, dark: dark, snapshot: "general")
        for title in Self.generalRows {
            #expect(densities[title] == [.standard], "\(title): \(densities[title] ?? [])")
        }
    }

    /// Result pills is a top-aligned `SettingsRow`, not a hand-built row.
    @Test func resultPillsUsesTheSharedRow() throws {
        var selection = ResultPillVisibility.never
        let row = ResultPillsRow(selection: Binding(get: { selection }, set: { selection = $0 }))
        let densities = try rows(row)
        #expect(densities[ResultPillsRow.title] == [.standard])
    }

    @Test(arguments: [LayoutMode.manual, .bento, .tabbed])
    func windowLayoutShowsOnlyTheChosenModeRows(mode: LayoutMode) throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        let original = model.configuration
        for dark in [false, true] {
            let densities = try rows(WindowLayoutSettings(model: model, settingsMode: mode), dark: dark,
                                     snapshot: "window-layout-\(mode.title.lowercased())")
            for title in Self.windowModeRows + Self.allModeRows + (Self.modeRows[mode] ?? []) {
                #expect(densities[title] == [.standard], "\(title): \(densities[title] ?? [])")
            }
            for (other, titles) in Self.modeRows where other != mode {
                for title in titles { #expect(densities[title] == nil, "\(title) shows for \(mode.title)") }
            }
        }
        #expect(model.configuration == original, "Showing the page changes no setting")
    }

    @Test func applyStartingLayoutShowsOnlyWhileTabbedIsActive() throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        model.setActiveMode(.bento)
        #expect(try rows(WindowLayoutSettings(model: model, settingsMode: .tabbed))["Apply starting layout"] == nil)
        model.setActiveMode(.tabbed)
        #expect(try rows(WindowLayoutSettings(model: model, settingsMode: .tabbed))["Apply starting layout"] == [.standard])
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

    @Test func newWindowSidePicturesPutTheNewWindowOnItsSide() throws {
        #expect(NewWindowSideGlyph.panes(for: .automatic) == nil)
        let left = try #require(NewWindowSideGlyph.panes(for: .left))
        #expect(left.new.maxX <= left.existing.minX)
        let right = try #require(NewWindowSideGlyph.panes(for: .right))
        #expect(right.new.minX >= right.existing.maxX)
        let top = try #require(NewWindowSideGlyph.panes(for: .top))
        #expect(top.new.maxY <= top.existing.minY)
        let bottom = try #require(NewWindowSideGlyph.panes(for: .bottom))
        #expect(bottom.new.minY >= bottom.existing.maxY)
        let canvas = CGRect(x: 0, y: 0, width: 32, height: 24)
        for side in BentoNewWindowSide.allCases.dropFirst() {
            let panes = try #require(NewWindowSideGlyph.panes(for: side))
            #expect(canvas.contains(panes.new) && canvas.contains(panes.existing))
            #expect(!panes.new.intersects(panes.existing))
        }
        #expect(BentoNewWindowSide.allCases.map(\.title) == ["Automatic", "Left", "Right", "Top", "Bottom"])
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

    /// The page width beside the 210 pt sidebar for a 1060 and a 1280 pt window: four equal cards fill the
    /// row between the 24 pt page insets. At 600 pt (552 pt of content, under 636) they wrap into 2 × 2.
    /// The cards fill the page scroll view's content width. With legacy scroll bars ("Show scroll bars:
    /// Always", or a Mac without a trackpad such as the CI runner) the scroll bar takes 17 pt of the window
    /// width, so the expected widths come from the content width, not the window width.
    @Test(arguments: [850.0, 1070, 600])
    func statusCardsFillTheRowInEqualColumns(width window: Double) throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        let probe = SettingsFrameProbe()
        let host = try SettingsSnapshotHost(generalPage(model).environment(\.settingsFrameProbe, probe),
                                            dark: false, width: window, height: 1200, fitHeight: false)
        defer { host.close() }
        host.settle()
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        let scrollView = try #require(scrollViews(host.view).first)
        let width = scrollView.contentSize.width
        #expect(width <= window && width >= window - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) - 1)
        let cards = try (0 ..< 4).map { try #require(probe.frames["status card \($0)"], "card \($0): \(probe.frames)") }
        let inset = SettingsSpacing.s6, gap = SettingsSpacing.s3
        let columns = width - inset * 2 >= 4 * GeneralSettings.statusCardMinWidth + 3 * gap ? 4 : 2
        let expectedWidth = (width - inset * 2 - gap * Double(columns - 1)) / Double(columns)
        for card in cards { #expect(abs(card.width - expectedWidth) < 1, "\(card.width) ≠ \(expectedWidth) at \(width)") }
        #expect(abs(cards[0].minX - inset) < 1)
        let rowEnd = columns == 4 ? cards[3] : cards[1]
        #expect(abs(rowEnd.maxX - (width - inset)) < 1)
        if columns == 4 {
            #expect(Set(cards.map { $0.minY.rounded() }).count == 1)
        } else {
            #expect(abs(cards[0].minY - cards[1].minY) < 1 && abs(cards[2].minY - cards[3].minY) < 1)
            #expect(cards[2].minY > cards[0].maxY)
        }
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
        #expect(rows.densities["Place windows"] == nil)
        let card = try #require(frames.frames["mode card Tabbed"])
        try performNativeMouseClick(at: host.view.convert(CGPoint(x: card.midX, y: card.midY), to: nil), in: host.window)
        try await waitForSettingsUI("Tabbed and its settings", in: host.view) {
            model.activeLayoutMode == .tabbed && rows.densities["Apply starting layout"] != nil
        }
        #expect(rows.densities["Place windows"] != nil)
        func segmented(_ view: NSView) -> [NSSegmentedControl] {
            ((view as? NSSegmentedControl).map { [$0] } ?? []) + view.subviews.flatMap(segmented)
        }
        let modeSwitch = try #require(segmented(host.view).first { control in
            control.segmentCount == 3 && (0 ..< 3).map { control.label(forSegment: $0) } == ["Manual", "Adaptive", "Tabbed"]
        })
        #expect(modeSwitch.selectedSegment == 2)
        modeSwitch.selectedSegment = 1
        _ = modeSwitch.sendAction(modeSwitch.action, to: modeSwitch.target)
        try await waitForSettingsUI("the Adaptive settings", in: host.view) { rows.densities["Pane gap"] != nil }
        #expect(model.activeLayoutMode == .tabbed, "Show settings for changes no setting")
    }

    @Test func glassTransparencyShowsAWholePercent() {
        #expect(WindowLayoutSettings.percentText(0.5) == "50%")
        #expect(WindowLayoutSettings.percentText(0.734) == "73%")
        #expect(WindowLayoutSettings.percentText(1) == "100%")
    }
}
