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

    @Test func gridUsesWholeRowsAndAdaptsToShortAndNarrowWorkAreas() {
        let compact = WindowSwitcherLayout(style: .grid, count: 6, pictures: true,
                                            availableWidth: 1162, availableHeight: 678)
        #expect(compact.columns == 3)
        #expect(compact.size.width == 928)
        let large = WindowSwitcherLayout(style: .grid, count: 15, pictures: true,
                                          availableWidth: 1162, availableHeight: 678)
        #expect(large.columns == 3 && large.size.height == compact.size.height)
        let narrow = WindowSwitcherLayout(style: .grid, count: 8, pictures: true,
                                          availableWidth: 600, availableHeight: 650)
        #expect(narrow.columns == 2 && narrow.cardWidth == 250)
        for width in [280.0, 600, 1800] {
            let layout = WindowSwitcherLayout(style: .grid, count: 25, pictures: true,
                                               availableWidth: width, availableHeight: 400)
            #expect(layout.size.width <= width * 0.92 && layout.size.height <= 400 * 0.85)
            #expect(layout.size.height == 40 + PickerMaterial.searchHeight + 12 + layout.rowHeight)
        }
    }

    @Test func listFitsWholeRowsOnShortDisplays() {
        for width in [280.0, 600, 1800] {
            let layout = WindowSwitcherLayout(style: .list, count: 25, pictures: true,
                                              availableWidth: width, availableHeight: 400)
            #expect(layout.size.width <= width && layout.size.height <= 400)
            #expect((layout.size.height - 60).truncatingRemainder(dividingBy: layout.rowHeight) == 0)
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
        let columns = 4
        #expect(metrics.columns == columns)
        #expect(metrics.size.height == 746)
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
        for _ in 0..<3 { try key("\u{F701}", 125) }
        try await waitForSettingsUI("one full card and its gap", in: host, timeout: .seconds(5)) {
            abs(scroll.documentVisibleRect.minY - metrics.rowHeight - metrics.spacing) <= 1
        }
        session.search("Draft 39")
        #expect(session.results.count == 1 && session.selectedID == rows.last?.id)
        #expect(view.layout.size == metrics.size)
    }
}

extension WindowSwitcherViewTests {
    @Test(arguments: [false, true])
    func unhoveredFirstClickOnThePictureSelectsANormalWindow(disabled: Bool) async throws {
        let rows = (0..<5).map {
            WindowSwitcherRow(id: .init(rawValue: "draft-\($0)"), appName: "Editor",
                              title: "Draft \($0)", workspaceLabel: "Writing", canCloseOrMinimize: true)
        }
        var chosen: WindowID?
        var actions: [WindowSwitcherAction] = []
        let session = WindowSwitcherSession(rows: rows, focusedID: nil) { chosen = $0 }
        session.beginBrowsing()
        let view = WindowSwitcherView(session: session, style: .grid, availableWidth: 1512, availableHeight: 982,
                                      windowAction: { action, id in
                                          #expect(id == rows[3].id)
                                          actions.append(action)
                                      })
        let panel = OffscreenTestPanel(contentRect: NSRect(origin: .zero, size: view.layout.size),
                                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let host = NSHostingView(rootView: view.environment(\.isEnabled, !disabled))
        panel.contentView = host
        panel.orderFront(nil)
        try await waitForSettingsUI("the centered row", in: host, timeout: .seconds(5)) {
            panelViews(host, NSScrollView.self).first?.documentView?.frame.height == 440
        }

        // The second row starts half a card and half a gap farther in.
        // Send only to this offscreen panel, without a preceding mouse move.
        func click(_ x: CGFloat, _ y: CGFloat) throws {
            let point = host.convert(CGPoint(x: 170 + x, y: 286 + y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: x, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                try withNativeEventLoop { panel.sendEvent(event) }
            }
        }
        try click(22, 22)
        #expect(actions.isEmpty)
        #expect(chosen == (disabled ? nil : rows[3].id))
    }
}

extension WindowSwitcherViewTests {

    @Test(arguments: [false, true], [false, true])
    func trailingHoverControlsNeverCoverTheRestOfTheCaption(hovering: Bool, disabled: Bool) async throws {
        try await checkTrailingControls(.caption(inset: 27), size: .init(width: 288, height: 214),
            actionCenter: .init(x: 268, y: 187), selectPoint: .init(x: 192, y: 187), hovering: hovering, disabled: disabled)
    }

    private func checkTrailingControls(_ placement: WindowHoverActions.Placement, size: CGSize,
                                       actionCenter: CGPoint, selectPoint: CGPoint, hovering: Bool, disabled: Bool) async throws {
        var chosen = 0
        var actions: [WindowSwitcherAction] = []
        let id = WindowID(rawValue: "draft")
        let card = Button { chosen += 1 } label: {
            Text("Draft · Desktop 12").frame(width: size.width, height: size.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(WindowHoverActions(hovered: .constant(hovering), id: id, label: "Draft",
            placement: placement) { action, window in
                #expect(window == id)
                actions.append(action)
            })
        .environment(\.isEnabled, !disabled)
        let panel = OffscreenTestPanel(contentRect: .init(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let host = NSHostingView(rootView: card)
        panel.contentView = host
        panel.orderFront(nil)
        try await waitForSettingsUI("the caption hit targets", in: host) { host.bounds.width == size.width }
        func click(_ center: CGPoint) throws {
            let point = host.convert(center, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: center.x, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                try withNativeEventLoop { panel.sendEvent(event) }
            }
        }
        try click(.init(x: actionCenter.x - 28, y: actionCenter.y))
        try click(actionCenter)
        try click(selectPoint)
        #expect(actions == (hovering && !disabled ? [.close, .minimize] : []))
        #expect(chosen == (disabled ? 0 : hovering ? 1 : 3))
    }
}
