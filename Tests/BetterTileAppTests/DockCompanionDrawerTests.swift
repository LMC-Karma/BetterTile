// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI)
struct DockCompanionDrawerTests {
    @Test func clearDockGlassLeavesTheBackdropToTheSystem() throws {
        let panel = Color.clear.frame(width: 100, height: 72)
        let sample = HStack(spacing: 0) {
            panel.dockGlass(radius: 20)
            panel.glassEffect(.clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .background(.white)
        let host = try SettingsSnapshotHost(sample, dark: false, width: 200, height: 72, fitHeight: false)
        defer { host.close() }
        let image = try host.render()
        func shade(at x: Int) throws -> CGFloat {
            func brightness(_ y: Int) throws -> CGFloat {
                try #require(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).brightnessComponent
            }
            return try brightness(image.pixelsHigh / 4) - brightness(3 * image.pixelsHigh / 4)
        }
        let dock = try shade(at: image.pixelsWide / 4)
        let native = try shade(at: 3 * image.pixelsWide / 4)
        #expect(abs(dock - native) < 0.04)
    }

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
    @Test func dockHoverShowsTwoLargeTargetsSideBySideAndFocusesTheClickedWindow() async throws {
        let windows = ["1:1:1", "1:1:2"].map {
            DockCompanionDrawer.Window(id: .init(rawValue: $0), appName: "Notes", title: "Draft")
        }
        let images = WindowThumbnails(access: .init(), targets: [:], verify: { _, _ in false })
        defer { images.close() }
        var focused: [WindowID] = []
        let layout = try previewLayout(count: windows.count, pictures: true, axis: .horizontal)
        let view = DockWindowPreview(layout: layout, windows: windows, thumbnails: images) {
            focused.append($0)
        }.cards(page: 0)
        try await withButtons(in: view, count: 2) { buttons in
            let first = AXProbe.frame(buttons[0])
            let second = AXProbe.frame(buttons[1])
            #expect(first.maxX <= second.minX)
            #expect(first.midY == second.midY)
            #expect(first.width >= 168 && first.height >= 110)
            #expect(AXProbe.press(buttons[1]))
            #expect(focused == [windows[1].id])
        }
    }

    @Test func stackedPicturesAndPartialPagesKeepTheirWindowIDs() async throws {
        let windows = (0..<7).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "1:1:\($0)"), appName: "Notes", title: "Draft")
        }
        let layout = try previewLayout(count: windows.count, pictures: true, axis: .vertical)
        let images = WindowThumbnails(access: .init(), targets: [:], verify: { _, _ in false })
        defer { images.close() }
        var focused: [WindowID] = []
        let view = DockWindowPreview(layout: layout, windows: windows, thumbnails: images) { focused.append($0) }
        try #require(layout.pageSize == 4)
        try await withButtons(in: view.cards(page: 1), count: 3) { buttons in
            let first = AXProbe.frame(buttons[0])
            let second = AXProbe.frame(buttons[1])
            #expect(first.midX == second.midX)
            #expect(first.minY >= second.maxY)
            #expect(first.height >= 110)
            #expect(AXProbe.press(buttons[0]))
            #expect(focused == [windows[4].id])
        }
    }

    @Test func secondRowOpensTheSeventhWindowWithoutPaging() async throws {
        let windows = (0..<9).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "2:3:\($0)"), appName: "Notes", title: "")
        }
        let layout = try previewLayout(count: windows.count, pictures: false, axis: .horizontal)
        try #require(layout.pageCount == 1 && layout.rows == 2)
        var focused: [WindowID] = []
        let view = DockWindowPreview(layout: layout, windows: windows, thumbnails: nil) { focused.append($0) }
        try await withButtons(in: view.cards(page: 0), count: 9) { buttons in
            #expect(AXProbe.frame(buttons[0]).minY > AXProbe.frame(buttons[6]).maxY)
            #expect(AXProbe.press(buttons[6]))
            #expect(focused == [windows[6].id])
        }
    }

    @Test func pagingNeverSharesAHitAreaWithTheWindowMenu() async throws {
        let windows = (0..<123).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "2:3:\($0)"), appName: "Notes", title: "")
        }
        let frame = BTRect(x: 0, y: 0, width: 176, height: 720)
        let display = DisplaySnapshot(id: .init(rawValue: "A"), frame: frame, visibleFrame: frame, scaleFactor: 1)
        let dock = BTRect(x: 5, y: 640, width: 166, height: 80)
        let area = try #require(DockPreviewArea(dock: dock, display: display))
        let layout = try #require(DockWindowPreviewLayout(in: area, anchor: dock.center, windowCount: windows.count,
                                                         pictures: false))
        let view = DockWindowPreview(layout: layout, windows: windows, thumbnails: nil, otherWindows: {}) { _ in }
        let labels: Set<String> = ["Previous windows", "Next windows", "Window actions and settings"]
        try await withButtons(in: view, count: 3, labels: labels) { buttons in
            let frames = buttons.map(AXProbe.frame).sorted { $0.minX < $1.minX }
            try #require(frames.count == 3)
            #expect(frames[0].maxX <= frames[1].minX && frames[1].maxX <= frames[2].minX)
            #expect(frames.allSatisfy { $0.width >= 24 })
        }
    }

    @Test func iconsOnlyCanReachTheLastPage() async throws {
        let windows = (0..<19).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "2:3:\($0)"), appName: "Notes", title: "")
        }
        let layout = try previewLayout(count: windows.count, pictures: false, axis: .horizontal)
        var focused: [WindowID] = []
        let view = DockWindowPreview(layout: layout, windows: windows, thumbnails: nil) { focused.append($0) }
        try await withButtons(in: view.cards(page: 1), count: 9) { buttons in
            #expect(AXProbe.press(buttons[8]))
            #expect(focused == [windows[18].id])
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
