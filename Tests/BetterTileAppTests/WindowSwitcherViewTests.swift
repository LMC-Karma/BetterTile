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
    @Test(arguments: [false, true])
    func reorderedSelectionStaysVisibleAndWrapsWithoutLosingFocus(previews: Bool) async throws {
        let rows = (0..<40).map {
            WindowSwitcherRow(id: WindowID(rawValue: "row-\($0)"), appName: "Editor",
                              title: "Draft \($0)", workspaceLabel: "Work")
        }
        let session = WindowSwitcherSession(rows: rows, focusedID: nil) { _ in }
        session.beginBrowsing()
        let window = OffscreenTestWindow(contentRect: NSRect(x: 12000, y: 0, width: 440, height: 396),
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
        try await waitForSettingsUI("the switcher list and editor", in: host, timeout: .seconds(5)) {
            list() != nil && window.firstResponder is NSTextView
        }
        let editor = try #require(window.firstResponder as? NSTextView)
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
        let height: CGFloat = previews ? 48 : 42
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
        #expect(window.firstResponder === editor)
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
        try await waitForSettingsUI("the window search field to receive focus", in: host, timeout: .seconds(5)) {
            window.firstResponder is NSTextView
        }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("note", replacementRange: editor.selectedRange())
        #expect(session.results == Array(rows.dropFirst()))
        func key(_ characters: String, code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            try withNativeEventLoop { window.sendEvent(event) }
        }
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
