import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

/// The restyled Saved Layouts page: number fields that show the value the layout kept, tab rows that name
/// their apps as the canvas does, the Apply blocker above the title row, and the App Groups selection.
@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor struct SavedLayoutRevampTests {
    private func directory(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "SavedLayoutRevamp-\(name)-" + UUID().uuidString)
    }

    /// Typing 0 into a Manual window's Width is rejected by the editor. The field then shows the stored width,
    /// not the 0 that was typed.
    @Test func aRejectedManualWidthShowsTheStoredWidth() throws {
        let root = directory("width")
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = SavedLayoutEditor(files: .init(directory: root))
        #expect(editor.creation.begin(.init(name: "Manual", mode: .manual, preset: .columns), editor: editor))
        editor.assign(bundleID: "com.apple.Safari", pane: nil, floating: false)
        let window = try #require(editor.document?.windows.first)
        let width = SavedLayoutSettings.rectangleBinding(editor: editor, slot: window.slot, key: \.width, fallback: window.rect)
        let before = width.wrappedValue
        #expect(before > 0)

        var edit = SettingsNumberFieldEdit()
        edit.show(before, fractionDigits: 2)
        edit.type("0")
        edit.commit(current: before, in: 0 ... 100, fractionDigits: 2) { typed in
            width.wrappedValue = typed
            return width.wrappedValue
        }
        #expect(editor.document?.windows.first?.rect.width == window.rect.width, "The editor kept the width")
        #expect(edit.text == SettingsNumberField.text(for: before, fractionDigits: 2))
    }

    /// A typed share that the split cannot take is adjusted or refused by the editor. The field shows the share
    /// the layout kept, read again from the editor.
    @Test func anAdjustedPaneShareShowsTheKeptShare() throws {
        let root = directory("share")
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = SavedLayoutEditor(files: .init(directory: root))
        #expect(editor.creation.begin(.init(name: "Split", mode: .bento, preset: .columns), editor: editor))
        let share = SavedLayoutSettings.shareBinding(editor: editor, parent: [], child: 0, fallback: 0.5)
        #expect(share.wrappedValue == 50)

        var edit = SettingsNumberFieldEdit()
        edit.show(50, fractionDigits: 0)
        edit.type("99")
        edit.commit(current: 50, in: 1 ... 99, fractionDigits: 0) { typed in
            share.wrappedValue = typed
            return share.wrappedValue
        }
        let kept = share.wrappedValue
        #expect(edit.text == SettingsNumberField.text(for: kept, fractionDigits: 0))
        guard case let .split(_, ratios, _)? = editor.document?.layout else { Issue.record("No split"); return }
        #expect((ratios[0] * 100).rounded() == kept)
    }

    /// Two tabs of apps that LaunchServices does not know, but the palette lists, read their own names in the side
    /// card, as they do on the canvas.
    @Test func tabRowsNameTheirAppsFromThePalette() async throws {
        let root = directory("tabs")
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = SavedLayoutEditor(files: .init(directory: root))
        #expect(editor.creation.begin(.init(name: "Tabs", mode: .tabbed, preset: .single), editor: editor))
        let draft = try #require(editor.document)
        let pane = try #require(SavedLayoutCanvasGeometry.panes(draft).first)
        editor.assign(bundleID: "org.example.bettertile.amber", pane: pane)
        editor.assign(bundleID: "org.example.bettertile.blue", pane: pane)
        let assigned = try #require(editor.document)
        editor.selectedPane = try #require(SavedLayoutCanvasGeometry.panes(assigned).first?.id)
        let apps = [ApplicationChoice(bundleIdentifier: "org.example.bettertile.amber", name: "P6 Amber", url: URL(filePath: "/fake/Amber.app")),
                    ApplicationChoice(bundleIdentifier: "org.example.bettertile.blue", name: "P6 Blue", url: URL(filePath: "/fake/Blue.app"))]
        let palette = SavedLayoutPaletteSource(installed: { apps }, running: { [] }, recent: RecentApplications(defaults: MemoryDefaults()))
        let document = try #require(editor.document)
        let tabs = try #require(document.groups.first?.slots)
        #expect(tabs.count == 2)

        // The page's own lookup knows neither app; the palette knows both.
        let index = await SavedLayoutSettings.paletteApplications(palette)
        #expect(tabs.map { SavedLayoutSettings.slotName($0, in: document, applications: [:], groups: .init()) }
            == ["An app that is not installed", "An app that is not installed"])
        #expect(tabs.map { SavedLayoutSettings.slotName($0, in: document, applications: index, groups: .init()) }
            == ["P6 Amber", "P6 Blue"])

        // The hosted side card shows the palette names once its palette load lands. The rows report their
        // names through a frame probe, not through the Accessibility tree.
        let probe = SettingsFrameProbe()
        let host = try SettingsSnapshotHost(SavedLayoutSettings(editor: editor, paletteSource: palette, editing: true)
            .defaultAppStorage(MemoryDefaults()).environment(\.settingsFrameProbe, probe),
            dark: false, width: 980, height: 1200, fitHeight: false)
        defer { host.close() }
        let wanted = ["tab-row-P6 Amber", "tab-row-P6 Blue"]
        let outcome = await settleSettingsUI(in: host.view, timeout: .seconds(30)) {
            wanted.allSatisfy { probe.frames[$0] != nil }
        }
        let seen = probe.frames.keys.filter { $0.hasPrefix("tab-row-") }.sorted()
        if case .exhausted = outcome {
            Issue.record("Tab rows seen: \(seen)")
        }
        // No row still shows the fallback name: a row that first drew it records itself under its new name.
        #expect(!seen.contains { $0.hasPrefix("tab-row-An app that is not installed") }, "Tab rows seen: \(seen)")
    }

    /// A display picked for Apply that is no longer connected blocks Apply. The page shows one notice for it,
    /// directly above the layout's title row, with or without Accessibility access.
    @Test(arguments: [true, false], [false, true])
    func aBlockedApplyShowsOneNoticeAboveTheTitleRow(accessibility: Bool, dark: Bool) async throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        f.model.hasAccessibilityPermission = accessibility
        f.refresh(); f.page.pickDisplay(SavedLayoutDisplayPickerFixture.a.id)
        f.live.removeFirst(); f.sync()
        let probe = SettingsFrameProbe()
        let host = try SettingsSnapshotHost(f.page.defaultAppStorage(MemoryDefaults()).environment(\.settingsFrameProbe, probe),
                                            dark: dark, width: 980, height: 900, fitHeight: false)
        defer { host.close() }
        try await waitForSettingsUI("the Apply blocker", in: host.view) {
            probe.frames["apply-blocker"] != nil && probe.frames["layout-title-row"] != nil
        }
        #expect(f.target.unavailableReason != nil)
        // The status under the layout does not say "Ready to apply" while Apply is blocked.
        #expect(f.page.pageStatus(f.document, states: [:]) == "Not available")
        // One notice: the blocker. The session has no refusal of its own to repeat it.
        #expect(probe.frames["apply-problem"] == nil)
        let notice = try #require(probe.frames["apply-blocker"])
        let title = try #require(probe.frames["layout-title-row"])
        // SwiftUI's global coordinates grow downward: the notice ends just above the title row.
        #expect(notice.maxY <= title.minY, "Notice \(notice), title \(title)")
        #expect(title.minY - notice.maxY < 24, "Notice \(notice), title \(title)")
        if !accessibility, let output = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"] {
            let bitmap = try host.render()
            try #require(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(filePath: output).appending(path: "blocked-notice-\(dark ? "dark" : "light").png"))
        }
    }

    /// The selected App Group's glass pill is lighter than the list column in light and dark appearance, with
    /// Reduce Transparency on and off.
    @Test(arguments: [false, true], [false, true])
    func theSelectedAppGroupStandsOutFromTheList(dark: Bool, reduceTransparency: Bool) async throws {
        let root = directory("groups")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AppGroupsStore(directory: root, catalog: { [] }, preferences: InMemoryAppGroupsPreferences(), defaultBrowserURL: { nil })
        await store.load()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try AppGroupsDocument(groups: [.init(name: "Readers", apps: [.init(name: "Preview")]),
                                       .init(name: "Writers", apps: [.init(name: "Notes")])]).encode().write(to: store.fileURL)
        await store.reload()
        let probe = SettingsFrameProbe()
        let host = try SettingsSnapshotHost(AppGroupsSection(store: store, didChange: {}).padding(20)
            .environment(\.settingsFrameProbe, probe)
            .environment(\._accessibilityReduceTransparency, reduceTransparency), dark: dark, width: 700, height: 460, fitHeight: false)
        defer { host.close() }
        try await waitForSettingsUI("the group rows", in: host.view) {
            probe.frames["app-group-Readers"] != nil && probe.frames["app-group-Writers"] != nil
        }
        let bitmap = try host.render()
        // SwiftUI's global frames are in the window's top-left points, as the bitmap is.
        func brightness(_ frame: CGRect, dx: CGFloat) throws -> CGFloat {
            let scale = CGFloat(bitmap.pixelsWide) / host.view.bounds.width
            let color = try #require(bitmap.colorAt(x: Int((frame.minX + dx) * scale), y: Int(frame.midY * scale))?
                .usingColorSpace(.sRGB))
            return (color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        let selected = try #require(probe.frames["app-group-Readers"])
        let other = try #require(probe.frames["app-group-Writers"])
        // Inside the pill, by its leading edge, against the list column at the same height on an unselected row.
        let contrast = try brightness(selected, dx: 3) - brightness(other, dx: 3)
        #expect(contrast > 0.03, "The selected group is \(contrast) lighter than the list column")
    }
}
