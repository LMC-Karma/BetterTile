// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI)
struct DockDrawerSearchTests {
    @MainActor private final class Log {
        var focused: [WindowID] = []
        var actions: [String] = []
    }

    private static let ids = ["1:1:1", "1:1:2", "1:1:3", "1:1:4"].map(WindowID.init(rawValue:))

    private func drawer(_ log: Log, grid: Bool = false, search: DockDrawerSearch? = DockDrawerSearch(),
                        windows: [DockCompanionDrawer.Window]? = nil) -> DockCompanionDrawer {
        let ids = Self.ids
        let rows = windows ?? [
            .init(id: ids[0], appName: "Notes", title: "Café plans", workspace: "Desktop 2 · Studio ↗",
                  destination: WindowDestination(desktop: "Desktop 2", display: "Studio")),
            .init(id: ids[1], appName: "Safari", title: "Release notes"),
            .init(id: ids[2], appName: "Mail", title: "Inbox", workspace: "Writing"),
            .init(id: ids[3], appName: "Notes", title: "Groceries"),
        ]
        let desktops = (1...3).map { number in
            DockCompanionDrawer.Action(id: "d\(number)", title: "Desktop \(number)" + (number == 1 ? " ✓" : " ↗"),
                                       verb: "Visit desktop", number: number, current: number == 1) {
                log.actions.append("desktop \(number)")
            }
        } + [.init(id: "d4", title: "Writing ↗", verb: "Visit desktop", number: 4, caption: "Writing") {
            log.actions.append("desktop 4")
        }]
        let layouts: [DockCompanionDrawer.Action] = [
            .init(id: "columns", title: "Columns", caption: "Columns") { log.actions.append("columns") },
            .init(id: "meeting", title: "Réunion · Default", caption: "Réunion") { log.actions.append("meeting") },
        ]
        let view = DockCompanionDrawer(windows: rows, workspaces: desktops, savedLayouts: layouts, grid: grid,
                                       addDesktop: { log.actions.append("add") }, search: search) {
            log.focused.append($0)
        }
        view.prepareSearch()
        return view
    }

    @Test(arguments: [
        ("CAFE", [0], [Int](), [Int]()),
        ("notes", [0, 1, 3], [], []),
        ("NOTES groc", [3], [], []),
        ("2", [0], [1], []),
        ("desktop 4", [], [3], []),
        ("writing", [2], [3], []),
        ("studio", [0], [], []),
        ("reunion", [], [], [1]),
        ("default", [], [], [1]),
        ("ｃｏｌｕｍｎｓ", [], [], [0]),
        ("nothing like this", [], [], []),
    ])
    func matchingIgnoresCaseAccentsAndWidthAndKeepsTheOriginalOrder(
        query: String, windows: [Int], workspaces: [Int], layouts: [Int]
    ) throws {
        let view = drawer(Log())
        let search = try #require(view.search)
        search.query = query
        #expect(search.matches == .init(windows: windows, workspaces: workspaces, layouts: layouts))
        let shown = view.shown
        #expect(shown.filtering)
        #expect(shown.windows.map(\.id) == windows.map { Self.ids[$0] })
        #expect(shown.workspaces.map(\.id) == workspaces.map { view.workspaces[$0].id })
        #expect(shown.layouts.map(\.id) == layouts.map { view.savedLayouts[$0].id })
        #expect(shown.contains(.windows) == !windows.isEmpty)
        #expect(shown.contains(.workspaces) == !workspaces.isEmpty)
        #expect(shown.contains(.layouts) == !layouts.isEmpty)
    }

    @Test func typingSelectsTheFirstWindowAndReturnNeverRunsAnAction() throws {
        let log = Log()
        let search = try #require(drawer(log).search)
        search.query = "writing"
        #expect(search.selection == Self.ids[2])
        #expect(search.scroll?.target == .top)
        #expect(search.commit())
        #expect(log.focused == [Self.ids[2]])
        // Only a desktop and a layout match: Return does nothing.
        search.query = "desktop 4"
        #expect(search.selection == nil)
        #expect(!search.commit())
        search.query = "columns"
        search.move(reverse: false)
        #expect(search.selection == nil)
        #expect(!search.commit())
        #expect(log.focused == [Self.ids[2]])
        #expect(log.actions.isEmpty)
    }

    @Test func arrowsStayInsideTheMatchesStopAtTheEndsAndAskToScroll() throws {
        let log = Log()
        let search = try #require(drawer(log).search)
        search.query = "notes"
        #expect(search.selection == Self.ids[0])
        var serials: [Int] = []
        for (reverse, expected) in [(false, 1), (false, 3), (false, 3), (true, 1), (true, 0), (true, 0)] {
            search.move(reverse: reverse)
            #expect(search.selection == Self.ids[expected])
            let request = try #require(search.scroll)
            #expect(request.target == .window(Self.ids[expected]))
            serials.append(request.serial)
        }
        #expect(serials == serials.sorted() && Set(serials).count == serials.count)
        search.move(reverse: false)
        #expect(search.commit())
        #expect(log.focused == [Self.ids[1]])
        // Without a query the arrows reach every window, starting from either end.
        search.query = ""
        #expect(search.selection == nil)
        search.move(reverse: true)
        #expect(search.selection == Self.ids[3])
        #expect(search.commit())
        #expect(log.focused == [Self.ids[1], Self.ids[3]])
        #expect(log.actions.isEmpty)
    }

    @Test func aRefreshKeepsTheQueryAndASelectionThatStillMatches() throws {
        let log = Log()
        let search = DockDrawerSearch()
        let first = drawer(log, search: search)
        search.query = "notes"
        search.move(reverse: false)
        #expect(search.selection == Self.ids[1])
        _ = drawer(log, search: search)
        #expect(search.query == "notes")
        #expect(search.selection == Self.ids[1])
        let remaining = first.windows.filter { $0.id != Self.ids[1] }
        _ = drawer(log, search: search, windows: remaining)
        #expect(search.query == "notes")
        #expect(search.matches?.windows == [0, 2])
        #expect(search.selection == Self.ids[0])
    }

    @Test(arguments: [false, true])
    func layoutsStayInTheDrawerUntilItFinishesFading(grid: Bool) throws {
        let log = Log()
        var view = drawer(log, grid: grid)
        view.toggleSearch = {}
        view.prepareSearch()
        let search = try #require(view.search)
        search.select(.layouts)
        search.query = "columns"
        let names = view.shown.layouts.map(\.title)
        try #require(names == ["Columns"])
        let next = search.endPresentation(animated: true)
        #expect(view.shown.section == .layouts && view.shown.windows.isEmpty)
        #expect(view.shown.layouts.map(\.title) == names)
        #expect(!search.commit())
        var reopened = drawer(log, grid: grid, search: next)
        reopened.toggleSearch = {}
        reopened.prepareSearch()
        #expect(reopened.shown.section == .windows && !reopened.shown.windows.isEmpty)
        #expect(view.shown.section == .layouts && view.shown.layouts.map(\.title) == names)
        #expect(log.focused.isEmpty && log.actions.isEmpty)
    }

    @Test func resetReleasesTheFocusActionAndClearsTheQuery() throws {
        final class Owner {}
        weak var released: Owner?
        let search = DockDrawerSearch()
        do {
            let owner = Owner()
            released = owner
            search.prepare(windows: [.init(id: Self.ids[0], appName: "Notes", title: "Draft")],
                           workspaces: [], layouts: []) { _ in _ = owner }
        }
        search.query = "draft"
        #expect(released != nil)
        #expect(search.selection == Self.ids[0])
        search.reset()
        #expect(released == nil)
        #expect(search.query.isEmpty && search.matches == nil && search.selection == nil && search.scroll == nil)
        #expect(!search.commit())
        search.move(reverse: false)
        #expect(search.selection == nil)
    }

    private func withButtons(in view: some View, count: Int, check: ([NSObject]) throws -> Void) async throws {
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = OffscreenTestWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        var buttons: [NSObject] = []
        try await waitForSettingsUI("the searched Dock drawer", in: host) {
            buttons = AXProbe.all(under: host).filter { AXProbe.role($0) == NSAccessibility.Role.button.rawValue }
            return buttons.count >= count
        }
        #expect(buttons.count == count)
        try check(buttons)
    }
}

extension DockDrawerSearchTests {
}

extension DockDrawerSearchTests {
    @Test(arguments: [false, true])
    func sectionsKeepSeparateQueriesAcrossBothPresentationRoutes(grid: Bool) throws {
        let log = Log()
        var view = drawer(log, grid: grid)
        view.toggleSearch = {}
        view.prepareSearch()
        let search = try #require(view.search)
        let size = view.contentHeight
        search.showsField = true
        search.query = "writing"
        #expect(search.selection == Self.ids[2])
        #expect(search.nextSection(reverse: false))
        #expect(search.section == .workspaces && search.query.isEmpty)
        #expect(view.contentHeight == size && view.shown.windows.isEmpty && view.shown.layouts.isEmpty)
        #expect(view.shown.workspaces.count == 4)
        search.query = "desktop 4"
        #expect(view.shown.workspaces.map(\.id) == ["d4"])
        search.move(reverse: false)
        #expect(search.reachableWindows.isEmpty && search.selection == nil && !search.commit())
        #expect(search.nextSection(reverse: false))
        #expect(search.section == .layouts && search.query.isEmpty)
        search.query = "reunion"
        #expect(view.shown.layouts.map(\.id) == ["meeting"])
        #expect(view.shown.workspaces.isEmpty && view.shown.windows.isEmpty)
        #expect(view.contentHeight == size && !search.commit())
        view.grid.toggle()
        view.prepareSearch()
        #expect(search.section == .layouts && search.showsField && search.query == "reunion")
        #expect(view.shown.layouts.map(\.id) == ["meeting"])
        #expect(search.nextSection(reverse: true))
        #expect(search.section == .workspaces && search.query == "desktop 4")
        #expect(search.nextSection(reverse: true))
        #expect(search.section == .windows && search.query == "writing")
        #expect(log.actions.isEmpty && log.focused.isEmpty)
        #expect(search.commit() && log.focused == [Self.ids[2]])
        search.collapse()
        #expect(search.nextSection(reverse: true))
        #expect(search.section == .modes && search.query.isEmpty)
        search.reset()
        view.prepareSearch()
        #expect(search.section == .windows && search.query.isEmpty && !search.showsField)
    }

    @Test(arguments: [false, true])
    func selectedSectionAloneExposesItsOwnButtonsAndTargets(grid: Bool) async throws {
        let log = Log()
        var view = drawer(log, grid: grid)
        let search = try #require(view.search)
        var changes = 0
        view.toggleSearch = {}
        view.changePresentation = { changes += 1 }
        view.prepareSearch()
        let content = view.frame(width: 288, height: view.contentHeight)
        let host = NSHostingView(rootView: content.environment(\.accessibilityEnabled, true))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = OffscreenTestWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        var buttons: [NSObject] = []
        func visible(_ label: String) async throws -> NSObject {
            try await waitForSettingsUI(label, in: host, timeout: .seconds(5)) {
                buttons = AXProbe.all(under: host).filter { AXProbe.role($0) == NSAccessibility.Role.button.rawValue }
                return buttons.contains { AXProbe.label($0) == label }
            }
            return try #require(buttons.first { AXProbe.label($0) == label })
        }
        let picker = try await visible("Show Desktops")
        #expect(!buttons.contains { AXProbe.label($0).hasPrefix("Visit desktop") })
        #expect(AXProbe.press(picker))
        #expect(search.section == .workspaces)
        // The offscreen scroll view omits its accessibility children. Use
        // the same row builder directly to inspect its active targets.
        let desktopRows = VStack(alignment: .leading, spacing: 4) { view.rows }.padding(10).frame(width: 288)
        try await withButtons(in: desktopRows, count: grid ? 5 : 4) { targets in
            #expect(!targets.contains { AXProbe.label($0).hasPrefix("Focus ") })
            let desktop = try #require(targets.first { AXProbe.label($0) == "Visit desktop Writing ↗" })
            #expect(AXProbe.press(desktop))
        }
        let layouts = try await visible("Show Layouts")
        #expect(AXProbe.press(layouts))
        let mode = try await visible(grid ? "Show as List" : "Show as Grid")
        #expect(AXProbe.press(mode))
        #expect(changes == 1 && search.section == .layouts)
        let layoutRows = VStack(alignment: .leading, spacing: 4) { view.rows }.padding(10).frame(width: 288)
        try await withButtons(in: layoutRows, count: 2) { targets in
            let layout = try #require(targets.first { AXProbe.label($0) == "Apply Saved Layout Columns" })
            #expect(AXProbe.press(layout))
        }
        #expect(log.actions == ["desktop 4", "columns"] && log.focused.isEmpty)
    }
}
