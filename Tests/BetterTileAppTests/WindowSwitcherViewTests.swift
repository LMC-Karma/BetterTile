// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor
struct WindowSwitcherViewTests {
    @Test(arguments: WindowSwitcherStyle.allCases, [false, true])
    func sizesScaleVisibleRowsAndFitNarrowScreens(style: WindowSwitcherStyle, pictures: Bool) {
        var previous = NSSize.zero
        for size in SwitchingSize.allCases {
            let layout = WindowSwitcherLayout(style: style, count: 20, pictures: pictures, sizing: size)
            #expect(layout.size.width > previous.width && layout.size.height > previous.height)
            #expect(layout.rowHeight >= 35)
            previous = layout.size
            let narrow = WindowSwitcherLayout(style: style, count: 20, pictures: pictures,
                                              availableWidth: 320, sizing: size)
            #expect(narrow.columns <= 3 && narrow.columns > 0)
            if style == .grid && pictures && size == .large { #expect(narrow.columns == 1) }
        }
    }

    @Test(arguments: [false, true])
    func reorderedSelectionStaysVisibleAndWrapsWithoutLosingFocus(previews: Bool) async throws {
        let rows = (0..<40).map {
            WindowSwitcherRow(id: WindowID(rawValue: "row-\($0)"), appName: "Editor",
                              title: "Draft \($0)", workspaceLabel: "Work")
        }
        let session = WindowSwitcherSession(rows: rows, focusedID: nil) { _ in }
        session.beginBrowsing()
        let layout = WindowSwitcherLayout(style: .list, count: rows.count, pictures: previews)
        let window = OffscreenTestWindow(contentRect: NSRect(origin: NSPoint(x: 12000, y: 0), size: layout.size),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let thumbnails = previews
            ? WindowThumbnails(access: .init(preflight: { false }), targets: [:], verify: { _, _ in false })
            : nil
        let host = NSHostingView(rootView: WindowSwitcherView(session: session, thumbnails: thumbnails))
        window.contentView = host
        func list() -> NSScrollView? {
            panelViews(host, NSScrollView.self).first { ($0.documentView?.frame.height ?? 0) > 1000 }
        }
        try await waitForSettingsUI("the switcher and its search field", in: host, timeout: .seconds(5)) {
            list() != nil && !panelViews(host, PickerSearchField.self).isEmpty
        }
        let field = try #require(panelViews(host, PickerSearchField.self).first)
        #expect(field.currentEditor() == nil)
        let responder = window.firstResponder
        let scroll = try #require(list())
        session.updateRows(Array(rows.reversed()))
        #expect(session.selectedID == rows.first?.id)
        try await waitForSettingsUI("the selected window at the bottom", in: host, timeout: .seconds(5)) {
            scroll.documentVisibleRect.maxY >= (scroll.documentView?.frame.height ?? .infinity) - 1
        }
        session.move(.forward)
        #expect(session.selectedID == rows.last?.id)
        try await waitForSettingsUI("the first window after wrap", in: host, timeout: .seconds(5)) {
            scroll.documentVisibleRect.minY <= 1
        }
        let height = layout.rowHeight
        let visible = Int(scroll.documentVisibleRect.height / height)
        for _ in 0..<visible { session.move(.forward) }
        try await waitForSettingsUI("one full new row", in: host, timeout: .seconds(5)) {
            abs(scroll.documentVisibleRect.minY - height) <= 1
        }
        for _ in 0...visible { session.move(.reverse) }
        try await waitForSettingsUI("reverse wrap to the final row", in: host, timeout: .seconds(5)) {
            scroll.documentVisibleRect.maxY >= (scroll.documentView?.frame.height ?? .infinity) - 1
        }
        session.search("Draft 1")
        try await waitForSettingsUI("first filtered result", in: host, timeout: .seconds(5)) {
            scroll.documentVisibleRect.minY <= 1
        }
        #expect(window.firstResponder === responder)
        #expect(field.currentEditor() == nil)
    }

    @Test func gridUsesWholeRowsAndAdaptsToShortAndNarrowWorkAreas() {
        let compact = WindowSwitcherLayout(style: .grid, count: 6, pictures: true,
                                            availableWidth: 1162, availableHeight: 678)
        #expect(compact.columns == 3)
        #expect(compact.size.height == 2 * compact.rowHeight + 60)
        let large = WindowSwitcherLayout(style: .grid, count: 15, pictures: true,
                                          availableWidth: 1162, availableHeight: 678)
        #expect(large.columns == 5 && large.size.height == 3 * large.rowHeight + 60)
        for style in WindowSwitcherStyle.allCases {
            for width in [280.0, 600, 1800] {
                let layout = WindowSwitcherLayout(style: style, count: 25, pictures: true,
                                                   availableWidth: width, availableHeight: 400)
                #expect(layout.size.width <= width && layout.size.height <= 400)
                #expect((layout.size.height - 60).truncatingRemainder(dividingBy: layout.rowHeight) == 0)
            }
        }
    }

    @Test(arguments: [false, true])
    func fieldKeepsFocusWhileBrowsingAndFinishesOnce(cancel: Bool) async throws {
        let rows = ["Inbox", "Notes", "Notebook"].map {
            WindowSwitcherRow(id: WindowID(rawValue: $0), appName: "Editor", title: $0, workspaceLabel: "Work")
        }
        var finishes: [WindowID?] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: rows[0].id) { finishes.append($0) }
        session.beginBrowsing()
        let window = OffscreenTestWindow(contentRect: NSRect(x: 12000, y: 0, width: 440, height: 396),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: WindowSwitcherView(session: session))
        window.contentView = PopupGlassHost(content: host)
        try await waitForSettingsUI("the window search field", in: host, timeout: .seconds(5)) {
            !panelViews(host, PickerSearchField.self).isEmpty
        }
        let field = try #require(panelViews(host, PickerSearchField.self).first)
        #expect(field.currentEditor() == nil)
        func key(_ characters: String, code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            try withNativeEventLoop { window.sendEvent(event) }
        }
        try key("n", code: 45)
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(session.query == "n")
        editor.insertText("ote", replacementRange: editor.selectedRange())
        #expect(session.results == Array(rows.dropFirst()))
        try key("\u{F701}", code: 125)
        #expect(session.selectedID == rows[2].id)
        try key("\u{F700}", code: 126)
        #expect(session.selectedID == rows[1].id)
        try key("\t", code: 48)
        #expect(session.selectedID == rows[2].id)
        #expect(window.firstResponder === editor)
        #expect(finishes.isEmpty)
        try key(cancel ? "\u{1b}" : "\r", code: cancel ? 53 : 36)
        #expect(session.isFinished)
        session.commit()
        #expect(finishes == [cancel ? nil : rows[2].id])
        #expect(!window.isVisible && !window.isKeyWindow)
    }
}

extension WindowSwitcherViewTests {
    @Test func searchUsesPanelMaterialUnlessTransparencyIsReduced() async throws {
        let session = WindowSwitcherSession(rows: [], focusedID: nil) { _ in }
        let view = WindowSwitcherView(session: session)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let host = NSHostingView(rootView: view)
        let window = OffscreenTestWindow(contentRect: NSRect(x: 12000, y: 0, width: 440, height: 396),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await waitForSettingsUI("mounted search field", in: host) {
            panelViews(host, PickerSearchField.self).first?.bounds.isEmpty == false
        }
        let field = try #require(panelViews(host, PickerSearchField.self).first)
        #expect(field.bounds.height == PickerMaterial.searchHeight)
        #expect(field.fillOpacity == (reduce ? 1 : 0))
    }
}

extension WindowSwitcherViewTests {
    @Test(arguments: [false, true])
    func gridFitsTheDisplayAndFollowsRowsWithoutFocusingSearch(pictures: Bool) async throws {
        let rows = (0..<40).map {
            WindowSwitcherRow(id: .init(rawValue: "draft-\($0)"), appName: "Notes",
                              title: "Draft \($0)", workspaceLabel: "Writing")
        }
        let session = WindowSwitcherSession(rows: rows, focusedID: nil) { _ in }
        let thumbnails = pictures ? WindowThumbnails(access: .init(), targets: [:], verify: { _, _ in false }) : nil
        defer { thumbnails?.close() }
        let view = WindowSwitcherView(session: session, style: .grid, thumbnails: thumbnails)
        let metrics = view.layout
        let columns = pictures ? 5 : 6
        #expect(metrics.columns == columns)
        #expect(metrics.size.height == (pictures ? 564 : 396))
        #expect(WindowSwitcherLayout(style: .grid, count: 40, pictures: pictures, availableWidth: 220).columns == 1)
        let window = OffscreenTestWindow(contentRect: NSRect(origin: .init(x: 12000, y: 0), size: metrics.size),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        window.contentView = host
        try await waitForSettingsUI("the grid", in: host) {
            window.firstResponder is WindowSwitcherSearchHost && !panelViews(host, NSScrollView.self).isEmpty
        }
        let scroll = try #require(panelViews(host, NSScrollView.self).first)
        let field = try #require(panelViews(host, PickerSearchField.self).first)
        func key(_ characters: String, _ code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            try withNativeEventLoop { window.sendEvent(event) }
        }
        try key("\u{F701}", 125)
        #expect(session.selection?.index == columns)
        try key("\u{F703}", 124)
        #expect(session.selection?.index == columns + 1)
        try key("\u{F700}", 126)
        #expect(session.selection?.index == 1)
        try key("\u{F702}", 123)
        #expect(session.selection?.index == 0)
        session.move(.reverse)
        try await waitForSettingsUI("the last grid row", in: host) {
            scroll.documentVisibleRect.maxY >= (scroll.documentView?.frame.height ?? .infinity) - 1
        }
        try key("\u{F701}", 125)
        try await waitForSettingsUI("the first grid row", in: host) { scroll.documentVisibleRect.minY <= 1 }
        #expect(field.currentEditor() == nil)
        session.search("Draft 39")
        #expect(session.results.count == 1 && session.selectedID == rows.last?.id)
        #expect(view.layout.size == metrics.size)
    }
}
