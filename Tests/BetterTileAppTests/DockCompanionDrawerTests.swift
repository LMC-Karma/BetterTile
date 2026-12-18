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
    @Test(arguments: [false, true])
    func fittingHeightMatchesTheActualRows(grid: Bool) {
        let id = WindowID(rawValue: "1:2:3")
        let windows = [DockCompanionDrawer.Window(id: id, appName: "Notes", title: "A long note title that can wrap", workspace: "Writing")]
        let session = WindowThumbnails(access: .init(), targets: [:], verify: { _, _ in false })
        defer { session.close() }
        for pictures in [false, true] {
            for step in 0...3 {
                var drawer = DockCompanionDrawer(windows: step == 0 ? [] : windows, thumbnails: pictures ? session : nil, grid: grid) { _ in }
                if step >= 2 { drawer.workspaces = [.init(id: "w", title: "Writing", perform: {})] }
                if step == 3 { drawer.savedLayouts = [.init(id: "l", title: "Columns", perform: {})] }
                let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 4) { drawer.rows }
                    .padding(10).frame(width: 288))
                #expect(host.fittingSize.height == drawer.contentHeight)
                #expect(drawer.contentHeight < 320)
            }
        }
    }

    @Test func gridShowsDesktopNumbersAndAddWithoutAWorkspaceOrLayout() async throws {
        var selected: Int?
        var adds = 0
        let desktops = (1...4).map { index in
            DockCompanionDrawer.Action(id: "d\(index)", title: "Desktop \(index)",
                verb: "Visit desktop", number: index, current: index == 1) { selected = index }
        }
        let drawer = DockCompanionDrawer(windows: [], workspaces: desktops, grid: true, addDesktop: { adds += 1 }) { _ in }
        let view = VStack(alignment: .leading, spacing: 4) { drawer.rows }.padding(10).frame(width: 288)
        #expect(NSHostingView(rootView: view).fittingSize.height == drawer.contentHeight)
        try await withButtons(in: view, count: 5) { buttons in
            let add = try #require(buttons.first { AXProbe.label($0) == "Add a Desktop…" })
            let visit = try #require(buttons.first { AXProbe.label($0) == "Visit desktop Desktop 4" })
            #expect(AXProbe.press(visit))
            #expect(selected == 4 && adds == 0)
            #expect(AXProbe.press(add))
            #expect(selected == 4 && adds == 1)
        }
    }

    @Test(arguments: [1, 4, 5, 16, 17, 33])
    func gridFitsPartialRowsAndScrollsBeyondThePanel(count: Int) {
        let windows = (0..<count).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "window-\($0)"), appName: "Notes", title: "Draft \($0)")
        }
        let drawer = DockCompanionDrawer(windows: windows, grid: true) { _ in }
        let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 4) { drawer.rows }
            .padding(10).frame(width: 288))
        #expect(host.fittingSize.height == drawer.contentHeight)
        #expect((drawer.contentHeight > 320) == (count > 16))
    }

    @Test(arguments: [DockCompanionPlacement.Edge.bottom, .left, .right], [false, true])
    func controlFitsTheAvailableSpace(edge: DockCompanionPlacement.Edge, collapsed: Bool) async throws {
        let frame = BTRect(x: 0, y: 0, width: 1200, height: 800)
        let display = DisplaySnapshot(id: .init(rawValue: "test"), frame: frame, visibleFrame: frame, scaleFactor: 2)
        let gap = collapsed ? 60.0 : 120.0
        let dock = edge == .bottom ? BTRect(x: gap, y: 720, width: 1200 - 2 * gap, height: 80)
            : BTRect(x: edge == .left ? 0 : 1120, y: gap, width: 80, height: 800 - 2 * gap)
        let placement = try #require(DockCompanionPlacement(dock: dock, edge: edge, display: display))
        try #require(placement.isCollapsed == collapsed)
        var choices: [Bool] = []
        let size = placement.control.size
        let control = DockCompanionControl(placement: placement) { choices.append($0) }
            .frame(width: size.width, height: size.height)
        try await withButtons(in: control, count: collapsed ? 1 : 2) { buttons in
            let list = try #require(buttons.first { AXProbe.label($0) == "Show windows as a list" })
            #expect(AXProbe.press(list))
            if !collapsed {
                let grid = try #require(buttons.first { AXProbe.label($0) == "Show windows as icons" })
                #expect(AXProbe.press(grid))
            }
            #expect(choices == (collapsed ? [false] : [false, true]))
        }
    }

    private func withButtons(in view: some View, count: Int, check: ([NSObject]) throws -> Void) async throws {
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = OffscreenTestWindow(contentRect: host.frame,
                                         styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        var buttons: [NSObject] = []
        try await waitForSettingsUI("the Dock buttons", in: host) {
            buttons = AXProbe.all(under: host).filter { AXProbe.role($0) == NSAccessibility.Role.button.rawValue }
            return buttons.count >= count
        }
        #expect(buttons.count == count)
        try check(buttons)
    }
}

extension DockCompanionDrawerTests {
    @Test func longDrawersKeepDirectAccessToPopulatedSections() {
        let windows = (0..<32).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "1:1:\($0)"), appName: "Notes", title: "Draft")
        }
        var drawer = DockCompanionDrawer(windows: windows) { _ in }
        #expect(drawer.shortcuts.isEmpty)
        drawer.savedLayouts = [.init(id: "sample", title: "Writing", perform: {})]
        #expect(drawer.shortcuts == [.windows, .layouts])
        drawer.workspaces = [.init(id: "w", title: "Study", perform: {})]
        #expect(drawer.shortcuts == [.windows, .workspaces, .layouts])
    }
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
        let windows = (0..<5).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "1:1:\($0)"), appName: "Notes", title: "Draft")
        }
        let layout = try previewLayout(count: windows.count, pictures: true, axis: .vertical)
        let images = WindowThumbnails(access: .init(), targets: [:], verify: { _, _ in false })
        defer { images.close() }
        var focused: [WindowID] = []
        let view = DockWindowPreview(layout: layout, windows: windows, thumbnails: images) { focused.append($0) }
        try #require(layout.pageSize == 3)
        try await withButtons(in: view.cards(page: 1), count: 2) { buttons in
            let first = AXProbe.frame(buttons[0])
            let second = AXProbe.frame(buttons[1])
            #expect(first.midX == second.midX)
            #expect(first.minY >= second.maxY)
            #expect(first.height >= 110)
            #expect(AXProbe.press(buttons[0]))
            #expect(focused == [windows[3].id])
        }
    }

    @Test func iconsOnlyCanReachTheLastPage() async throws {
        let windows = (0..<9).map {
            DockCompanionDrawer.Window(id: .init(rawValue: "2:3:\($0)"), appName: "Notes", title: "")
        }
        let layout = try previewLayout(count: windows.count, pictures: false, axis: .horizontal)
        var focused: [WindowID] = []
        let view = DockWindowPreview(layout: layout, windows: windows, thumbnails: nil) { focused.append($0) }
        try await withButtons(in: view.cards(page: 2), count: 3) { buttons in
            #expect(AXProbe.press(buttons[2]))
            #expect(focused == [windows[8].id])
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
