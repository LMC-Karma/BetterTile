// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// Renders every Settings page in the full window shell, and the Settings sheets, for a visual review: at
/// 1060 × 812 and the 980 × 692 review size, light and dark, and with Reduce Transparency at 1060. A tall render
/// at each width shows the whole page below the fold. It runs only with `BT_SNAPSHOT_DIR` set and writes the
/// PNGs there: `swift test --filter SettingsRevampRenderTests` with `BT_SNAPSHOT_DIR=<folder>`. Set
/// `BT_RENDER_PAGES` to page names separated by commas, such as `Layout Wheel`, to render only those pages.
@Suite(.appTestApplication, .serialized, .settingsUI,
       .enabled(if: ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"] != nil))
@MainActor struct SettingsRevampRenderTests {
    nonisolated static let snapshotDirectory = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"]

    struct Variant: CustomTestStringConvertible, Sendable {
        var width: Double, height: Double, dark: Bool, reduceTransparency: Bool
        var name: String {
            "\(Int(width))x\(Int(height))-\(dark ? "dark" : "light")\(reduceTransparency ? "-rt" : "")"
        }
        var testDescription: String { name }
    }

    nonisolated static let variants: [Variant] = [false, true].flatMap { dark in
        [Variant(width: 1060, height: 812, dark: dark, reduceTransparency: false),
         Variant(width: 980, height: 692, dark: dark, reduceTransparency: false),
         Variant(width: 1060, height: 812, dark: dark, reduceTransparency: true),
         Variant(width: 980, height: 2400, dark: dark, reduceTransparency: false),
         Variant(width: 1060, height: 2400, dark: dark, reduceTransparency: true)]
    }

    nonisolated static let destinations: [SettingsDestination] = {
        guard let names = ProcessInfo.processInfo.environment["BT_RENDER_PAGES"] else { return SettingsDestination.allCases }
        let wanted = Set(names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        return SettingsDestination.allCases.filter { wanted.contains($0.rawValue) }
    }()

    @Test(arguments: destinations, variants)
    func page(_ destination: SettingsDestination, variant: Variant) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SettingsRender-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let editor = SavedLayoutEditor(files: .init(directory: root.appending(path: "layouts")))
        editor.newLayout()
        #expect(editor.edit { document in
            document = SavedLayoutDocument(name: "Work focus", mode: .bento,
                layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("browser"),
                    .split(axis: .horizontal, ratios: [0.5, 0.5], children: [.slot("editor"), .empty])]),
                slots: [.init(id: "browser", bundleID: "com.apple.Safari"), .init(id: "editor", bundleID: "com.apple.dt.Xcode")],
                paneGap: 6)
        })
        #expect(editor.save(as: "Work focus"))
        let view = SettingsTestFactory.makeSettingsView(model: model, openSetup: {}, selection: destination,
                                                        layoutEditor: editor)
            .environment(\._accessibilityReduceTransparency, variant.reduceTransparency)
        let host = try SettingsSnapshotHost(view, dark: variant.dark, width: variant.width, height: variant.height,
                                            fitHeight: false)
        defer { host.close() }
        try await capture(host, name: "page-\(Self.slug(destination))-\(variant.name)")
    }

    /// The save-blocked strip under the page header, on a page with the shell's header and on Saved Layouts,
    /// and above the No Matching Settings view during a search that matches no page.
    @Test(arguments: [SettingsDestination.general, .savedLayouts], [false, true])
    func saveBlocked(_ destination: SettingsDestination, dark: Bool) async throws {
        try await renderSaveBlocked(destination, dark: dark, search: "")
        if destination == .general { try await renderSaveBlocked(destination, dark: dark, search: "zzqx") }
    }

    private func renderSaveBlocked(_ destination: SettingsDestination, dark: Bool, search: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SettingsRender-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "configuration.json")
        try Data("broken JSON".utf8).write(to: file)
        let model = makeOffscreenModel(store: ConfigurationStore(fileURL: file), system: FakeAppWindowSystem(),
                                       startRuntime: false)
        defer { model.shutdown() }
        let editor = SavedLayoutEditor(files: .init(directory: directory.appending(path: "layouts")))
        let host = try SettingsSnapshotHost(
            SettingsTestFactory.makeSettingsView(model: model, openSetup: {}, selection: destination, search: search,
                                                 layoutEditor: editor),
            dark: dark, width: 980, height: 692, fitHeight: false)
        defer { host.close() }
        let page = search.isEmpty ? Self.slug(destination) : "no-match"
        try await capture(host, name: "save-blocked-\(page)-980x692-\(dark ? "dark" : "light")")
    }

    enum Sheet: String, CaseIterable, Sendable { case newLayout = "new-layout", fineTuning = "fine-tuning", addRule = "add-rule" }

    @Test(arguments: Sheet.allCases, [(false, false), (true, false), (false, true), (true, true)])
    func sheet(_ sheet: Sheet, style: (dark: Bool, reduceTransparency: Bool)) async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let content: AnyView
        let size: CGSize
        switch sheet {
        case .newLayout:
            content = AnyView(SavedLayoutNewLayoutSheet(setup: .init(mode: .bento), onCancel: {}, onContinue: { _ in }))
            size = CGSize(width: 720, height: 620)
        case .fineTuning:
            let appearance = Binding(get: { model.configuration.layoutWheel.appearance },
                                     set: { value in model.updateConfiguration { $0.layoutWheel.appearance = value } })
            content = AnyView(LayoutWheelFineTuningSheet(appearance: appearance, initialTab: .motion)
                .clipShape(.settings(SettingsRadius.panel)))
            size = CGSize(width: 760, height: 576)
        case .addRule:
            let recent = RecentApplications(defaults: MemoryDefaults())
            let apps = [ApplicationChoice(bundleIdentifier: "com.apple.TextEdit", name: "TextEdit",
                                          url: URL(filePath: "/System/Applications/TextEdit.app")),
                        ApplicationChoice(bundleIdentifier: "com.apple.Safari", name: "Safari",
                                          url: URL(filePath: "/Applications/Safari.app"))]
            content = AnyView(AddApplicationRuleSheet(makePicker: { exclusions, onChoose in
                ApplicationPicker(exclusions: exclusions, installedApplications: { apps },
                                  runningApplications: { [] }, recentApplications: recent,
                                  resolveApplication: { _ in nil }, onChoose: onChoose)
            }, model: model, application: nil, onAdd: { _ in }))
            size = CGSize(width: 420, height: 520)
        }
        let host = try SettingsSnapshotHost(
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\._accessibilityReduceTransparency, style.reduceTransparency),
            dark: style.dark, width: size.width, height: size.height, fitHeight: false)
        defer { host.close() }
        try await capture(host, name: "sheet-\(sheet.rawValue)-\(style.dark ? "dark" : "light")\(style.reduceTransparency ? "-rt" : "")")
    }

    private static func slug(_ destination: SettingsDestination) -> String {
        destination.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    private func capture(_ host: SettingsSnapshotHost, name: String) async throws {
        // Let `.task` work, such as palette and wheel snapshot loads, land before drawing.
        _ = await settleSettingsUI(in: host.view, timeout: .milliseconds(1500)) { false }
        host.settle()
        let bitmap = try host.render()
        guard let directory = Self.snapshotDirectory else { return }
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: name + ".png"))
    }
}
