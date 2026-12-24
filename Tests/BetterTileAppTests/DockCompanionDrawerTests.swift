// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI)
struct DockCompanionDrawerTests {

    @Test(arguments: [false, true])
    func buttonsKeepWindowIdentityAndSeparateWorkspaceFromApply(grid: Bool) async throws {
        let first = WindowID(rawValue: "one")
        let second = WindowID(rawValue: "two")
        var focused: [WindowID] = []
        var actions: [String] = []
        let drawer = DockCompanionDrawer(
            windows: [first, second].map { .init(id: $0, appName: "Notes", title: "  ") },
            workspaces: [.init(id: "desk", title: "Desk") { actions.append("open") }],
            savedLayouts: [.init(id: "desk", title: "Desk") { actions.append("apply") }],
            grid: grid, focus: { focused.append($0) }
        )
        // Offscreen SwiftUI scroll areas can omit their accessibility children.
        let view = VStack { drawer.rows }.frame(width: 288, height: 320)
        try await withButtons(in: view, count: 4) { buttons in
            let notes = buttons.filter { AXProbe.label($0) == "Focus Notes — Untitled window" }
            try #require(notes.count == 2)
            #expect(AXProbe.press(notes[1]))
            #expect(focused == [second])
            #expect(actions.isEmpty)
            let open = try #require(buttons.first { AXProbe.label($0) == "Open workspace Desk" })
            let apply = try #require(buttons.first { AXProbe.label($0) == "Apply Saved Layout Desk" })
            #expect(AXProbe.press(open))
            #expect(AXProbe.press(apply))
            #expect(actions == ["open", "apply"])
            #expect(focused == [second])
        }
    }
}

extension DockCompanionDrawerTests {

    private func withButtons(in view: some View, count: Int, labels: Set<String>? = nil,
                             check: ([NSObject]) throws -> Void) async throws {
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = OffscreenTestWindow(contentRect: host.frame,
                                         styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        var buttons: [NSObject] = []
        try await waitForSettingsUI("the Dock buttons", in: host) {
            buttons = AXProbe.all(under: host).filter {
                AXProbe.role($0) == NSAccessibility.Role.button.rawValue && (labels?.contains(AXProbe.label($0)) ?? true)
            }
            return buttons.count >= count
        }
        #expect(buttons.count == count)
        try check(buttons)
    }
}

extension DockCompanionDrawerTests {
}

extension DockCompanionDrawerTests {

    @Test func stackedPicturesScrollToTheLastWholeCardsAndKeepTheirWindowIDs() async throws {
        let windows = (0..<7).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "1:1:\($0)"), appName: "Notes", title: "Draft")
        }
        let layout = try previewLayout(count: windows.count, pictures: true, axis: .vertical)
        let images = WindowThumbnails(access: .init(), targets: [:], verify: { _, _ in false })
        defer { images.close() }
        var focused: [WindowID] = []
        let view = DockWindowPreview(layout: layout, windows: windows, thumbnails: images) { focused.append($0) }
        try #require(layout.visibleCount == 4 && layout.lastStart == 3)
        try await withButtons(in: view.cards(from: layout.start(paging: true, from: 0)), count: 4) { buttons in
            let first = AXProbe.frame(buttons[0])
            let second = AXProbe.frame(buttons[1])
            #expect(first.midX == second.midX)
            // AppKit frames grow upward.
            #expect(first.minY >= second.maxY)
            #expect(first.height == 191)
            #expect(AXProbe.press(buttons[0]))
            #expect(focused == [windows[3].id])
        }
    }

    private func previewLayout(count: Int, pictures: Bool, axis: DockWindowPreviewLayout.Axis) throws -> DockWindowPreviewLayout {
        let frame = BTRect(x: 0, y: 0, width: 1440, height: 940)
        let display = DisplaySnapshot(id: .init(rawValue: "A"), frame: frame, visibleFrame: frame, scaleFactor: 2)
        let dock = BTRect(x: 220, y: 870, width: 1000, height: 70)
        let area = try #require(DockPreviewArea(dock: dock, display: display))
        return try #require(DockWindowPreviewLayout(in: area, anchor: dock.center, windowCount: count,
                                                    pictures: pictures, axis: axis))
    }
}
