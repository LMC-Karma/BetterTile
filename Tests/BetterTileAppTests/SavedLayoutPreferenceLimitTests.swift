// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import Foundation
import SwiftUI
import Testing
@testable import BetterTileApp

/// A full pane must not offer a preference that validation then rejects.
@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor struct SavedLayoutPreferenceLimitTests {
    private static func preferences(_ count: Int) -> [AppPreference] { (0..<count).map { .group("Group \($0)") } }

    @Test func theLastRunningChoiceTakesItsHeadingWithIt() {
        let apps = SavedLayoutV2SnapshotTests.apps
        let running = apps[0]
        let sections = PanePreferenceApplicationPicker.appSections(
            installed: apps, running: [running], recent: [], selected: [.app(running.id)], search: "")
        #expect(sections.map(\.kind) == [.allApps])
        #expect(sections.flatMap(\.rows).count == apps.count - 1)
        let none = PanePreferenceApplicationPicker.appSections(
            installed: apps, running: [running], recent: [], selected: [], search: "no-such-app")
        #expect(none.isEmpty)
    }

    @Test func addPreferenceReturnsWhenAFullPaneLosesARow() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = SavedLayoutEditor(files: .init(directory: root))
        editor.newLayout()
        let full = Self.preferences(SavedLayoutValidator.maximumPreferences)
        #expect(editor.edit { $0 = .init(name: "Full", mode: .bento, layout: .slot("a"), slots: [.init(id: "a", prefer: full)]) })
        let (window, view) = host(SavedLayoutPanePreferences(editor: editor, slotID: "a"))
        defer { window.close() }
        func add() -> NSObject? { button("Add preference", in: view) }

        try await waitForSettingsUI("the Add preference button", in: view) { add() != nil }
        #expect(!AXProbe.isEnabled(try #require(add())))
        #expect(editor.removePreference(at: 0, from: "a"))
        try await waitForSettingsUI("Add preference to be available again", in: view) { add().map(AXProbe.isEnabled) == true }
    }

    /// Return in the search field and a click on a row add through the same code.
    @Test(arguments: [SavedLayoutValidator.maximumPreferences - 1, SavedLayoutValidator.maximumPreferences])
    func anOpenPickerStopsAddingAtTheLimit(count: Int) async throws {
        var added: [AppPreference] = []
        var loaded = false
        let (window, view) = host(PanePreferenceApplicationPicker(
            groups: .init(groups: [.init(name: "Extra", apps: [])]), selected: Self.preferences(count),
            installedApplications: { loaded = true; return [] }, runningApplications: { [] },
            recentApplications: RecentApplications(defaults: MemoryDefaults()), onAdd: { added.append($0) }, onDone: {}))
        defer { window.close() }
        func search(_ view: NSView) -> NSTextField? {
            (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(search).first
        }

        try await waitForSettingsUI("the picker's choices", in: view) { loaded && search(view) != nil }
        let field = try #require(search(view))
        #expect(window.makeFirstResponder(field))
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        try withNativeEventLoop { window.sendEvent(enter) }
        #expect(added == (count < SavedLayoutValidator.maximumPreferences ? [.group("Extra")] : []))
    }

    private func host(_ content: some View) -> (NSWindow, NSView) {
        let view = NSHostingView(rootView: content.environment(\.accessibilityEnabled, true))
        view.frame = NSRect(x: 0, y: 0, width: 340, height: 460)
        let window = OffscreenTestWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return (window, view)
    }

    private func button(_ title: String, in view: NSView) -> NSObject? {
        AXProbe.all(under: view).first {
            AXProbe.role($0) == NSAccessibility.Role.button.rawValue && AXProbe.label($0) == title
        }
    }
}
