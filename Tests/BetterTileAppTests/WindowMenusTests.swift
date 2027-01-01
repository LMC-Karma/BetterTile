// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
@testable import BetterTileApp
@testable import BetterTileMacOS
import SwiftUI
import Testing

@MainActor private func titles(_ menu: NSMenu) -> [String] { menu.items.filter { $0.action != nil }.map(\.title) }

@MainActor private func pick(_ title: String, in menu: NSMenu) {
    for (index, item) in menu.items.enumerated() {
        if item.title == title, item.submenu == nil { menu.performActionForItem(at: index); return }
        if let submenu = item.submenu { pick(title, in: submenu) }
    }
}

@MainActor @Suite(.appTestApplication) struct WindowMenusTests {
    /// The window stays offscreen and never becomes key.
    @Test func theMainMenuUndoesTypingAndLeavesARecordingAlone() throws {
        let world = try CommandWorld()
        defer { world.close() }
        let menu = BetterTileAppDelegate(model: world.model, closeMenuPanel: { _ in }).makeMainMenu()
        let window = OffscreenTestWindow(contentRect: NSRect(x: 12000, y: 0, width: 300, height: 100),
                                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = NSTextField(string: "Desk"), recorder = InlineKeyCaptureNSView()
        window.contentView?.subviews = [field, recorder]

        func press(_ key: String, _ code: UInt16) throws -> Bool {
            menu.performKeyEquivalent(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code)))
        }

        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("Notes", replacementRange: editor.selectedRange())
        #expect(editor.string == "Notes")
        #expect(try press("z", 6) && editor.string == "Desk", "⌘Z did not undo the typing in the focused field")

        recorder.isRecording = true
        #expect(window.makeFirstResponder(recorder))
        #expect(try !press("w", 13) && !press("a", 0), "The menu took a key from a shortcut recording")
    }

    @Test func theWindowMenuOffersOnlyWhatTheWindowSupports() throws {
        let full = WindowMenu(app: "Notes", title: "Ideas", canCloseOrMinimize: true, canPlace: true, hasOtherDisplay: true).make { _ in }
        #expect(titles(full) == ["Switch to Window", "Move & Resize", "Minimize", "Close", "Hide Notes", "Quit Notes"])
        #expect(full.items.first?.title == "Ideas" && full.items.first?.isSectionHeader == true)
        let places = full.items.compactMap(\.submenu).first
        #expect(places?.items.contains { $0.title == "Next Display" } == true)
        // Another desktop: no placement. An unverified window: no Close.
        #expect(titles(WindowMenu(app: "Notes", title: "", canCloseOrMinimize: true).make { _ in })
            == ["Switch to Window", "Minimize", "Close", "Hide Notes", "Quit Notes"])
        #expect(titles(WindowMenu(app: "Notes", title: "").make { _ in }) == ["Switch to Window", "Hide Notes", "Quit Notes"])
        #expect(titles(WindowMenu(app: "BetterTile", title: "Settings", canControlApplication: false).make { _ in }) == ["Switch to Window"])
        let one = WindowMenu(app: "Notes", title: "", canCloseOrMinimize: true, canPlace: true).make { _ in }
        #expect(one.items.compactMap(\.submenu).first?.items.contains { $0.title == "Next Display" } == false)
        for item in full.items + (places?.items ?? []) where !item.isSeparatorItem && !item.isSectionHeader {
            #expect(item.image != nil, "\(item.title) has no symbol")
        }

        // Finder always runs.
        let desk = try Desk()
        defer { desk.close() }
        desk.f.system.windows[0].bundleIdentifier = "com.apple.finder"
        _ = try desk.open()
        var offered: [String] = []
        desk.runtime.presentWindowMenu = { menu, _ in offered = titles(menu) }
        let openMenu = try #require(desk.runtime.openPickerMenu)
        openMenu(desk.window.id)
        #expect(offered.last?.hasPrefix("Hide ") == true)
        let source = try #require(desk.f.model.observeWorkspace())
        #expect(!desk.f.model.performApplicationAction(.quit, on: desk.window.id, from: source))
        #expect(desk.f.model.performApplicationAction(.hide, on: desk.window.id, from: source))
        #expect(desk.controlled.count == 1)
    }

    @MainActor private final class Desk {
        let f: SavedLayoutActionFixture
        let runtime: WorkspaceRuntime
        var presented: [NSPanel] = []
        var controlled: [String] = []
        var window: WindowSnapshot { f.system.windows[0] }

        init() throws {
            f = try SavedLayoutActionFixture(system: makeManualWindowSystem(drivingPolicyDeadlines: true))
            f.system.windows[0].title = "Outline"
            let area = OffscreenTestWindows.frame(NSRect(x: -800, y: 20, width: 800, height: 600))
            var shown: (NSPanel) -> Void = { _ in }
            let panels = WorkspacePanels(present: { panel in OffscreenTestWindows.check(panel); shown(panel); return true },
                                         switcherArea: { _ in area }, observeClicks: { _ in {} })
            runtime = WorkspaceRuntime(model: f.model, panels: panels, secureInputEnabled: { false })
            shown = { [weak self] in self?.presented.append($0) }
            f.model.applicationControl = { [weak self] action, pid, bundle in
                self?.controlled.append("\(action) \(pid) \(bundle)")
                return true
            }
        }
        func close() { runtime.stop(); f.close() }
        func open() throws -> NSPanel {
            runtime.beginPicker()
            return try #require(presented.last)
        }
    }

    @Test func theSwitcherStaysOpenBehindAMenuThatIsDismissed() throws {
        let desk = try Desk()
        defer { desk.close() }
        let panel = try desk.open()
        var menus = 0
        desk.runtime.presentWindowMenu = { _, _ in
            menus += 1
            #expect(panel.contentView != nil)
        }
        let openMenu = try #require(desk.runtime.openPickerMenu)
        openMenu(desk.window.id)
        desk.runtime.showPanelMenu(.switcher, from: try #require(desk.f.model.observeWorkspace()))
        #expect(menus == 2)
        #expect(panel.contentView != nil && desk.runtime.openPickerMenu != nil, "The switcher lost its place")
        #expect(desk.f.system.raiseRequests.isEmpty && desk.f.system.closeRequests.isEmpty)
    }

    @Test func aViewChangeAfterAClickDoesNotBringTheHoldBack() async throws {
        let desk = try Desk()
        defer { desk.close() }
        desk.runtime.beginPicker(held: true)
        await desk.f.system.advance(by: .milliseconds(100))
        let panel = try #require(desk.presented.last)
        panel.sendEvent(try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: .option,
            timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        desk.runtime.presentWindowMenu = { menu, _ in pick("Show as List", in: menu) }
        desk.runtime.showPanelMenu(.switcher, from: try #require(desk.f.model.observeWorkspace()))
        #expect(desk.runtime.switching.switcherStyle == .list && desk.presented.count == 2)
        _ = panel.performKeyEquivalent(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: .command, timestamp: 2, windowNumber: panel.windowNumber, context: nil, characters: "a",
            charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)))
        #expect(panel.contentView != nil && desk.runtime.picker != nil, "⌘A in the search closed the switcher")
    }

    @Test func theMenuClosesWithItsSwitcher() throws {
        let desk = try Desk()
        defer { desk.close() }
        let panel = try desk.open()
        var open: NSMenu?, ended: NSMenu?
        desk.runtime.endWindowMenu = { ended = $0 }
        desk.runtime.presentWindowMenu = { menu, _ in
            open = menu
            desk.runtime.picker?.cancel()
        }
        let openMenu = try #require(desk.runtime.openPickerMenu)
        openMenu(desk.window.id)
        #expect(open != nil && ended === open)
        #expect(panel.contentView == nil && desk.runtime.picker == nil)
    }

    @Test(arguments: ["Close", "Minimize", "Hide", "Quit", "Left Half"])
    func aWindowChoiceActsOnThatWindowAndClosesTheSwitcher(_ choice: String) throws {
        let desk = try Desk()
        defer { desk.close() }
        let panel = try desk.open()
        let before = desk.window
        desk.runtime.presentWindowMenu = { menu, _ in
            let app = titles(menu).first { $0.hasPrefix("Hide ") }?.dropFirst(5) ?? ""
            pick(["Hide", "Quit"].contains(choice) ? "\(choice) \(app)" : choice, in: menu)
            #expect(desk.f.system.closeRequests.isEmpty && desk.controlled.isEmpty, "Nothing runs while the menu tracks")
        }
        let openMenu = try #require(desk.runtime.openPickerMenu)
        openMenu(before.id)
        #expect(panel.contentView == nil && desk.runtime.openPickerMenu == nil)
        #expect(desk.f.system.closeRequests == (choice == "Close" ? [before.id] : []))
        #expect(desk.window.isMinimized == (choice == "Minimize"))
        #expect(desk.controlled == (["Hide", "Quit"].contains(choice)
            ? ["\(choice.lowercased()) \(before.processIdentifier) \(before.bundleIdentifier ?? "")"] : []))
        if choice == "Left Half" {
            let area = desk.f.other.visibleFrame
            #expect(abs(desk.window.frame.minX - area.minX) < 12 && abs(desk.window.frame.size.width - area.size.width / 2) < 12)
        } else { #expect(desk.window.frame == before.frame) }
    }

    @Test(arguments: ["Close", "Quit"]) func aClosedWindowRefusesTheChoice(_ choice: String) throws {
        let desk = try Desk()
        defer { desk.close() }
        _ = try desk.open()
        let id = desk.window.id
        desk.runtime.presentWindowMenu = { menu, _ in
            pick(titles(menu).first { $0.hasPrefix(choice) } ?? "", in: menu)
            if choice == "Close" { desk.f.model.workspaceInterrupted?(true) }
            desk.f.system.windows.removeAll()
        }
        let openMenu = try #require(desk.runtime.openPickerMenu)
        openMenu(id)
        #expect(desk.f.system.closeRequests.isEmpty && desk.controlled.isEmpty)
    }

    @Test func aDockPreviewWindowHasTheSameMenu() async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .off)
        defer { dock.close() }
        try await dock.openAppPreview()
        try await dock.moveIntoPreview()
        let data = try #require(dock.runtime.drawerRows), row = try #require(data.rows.first)
        var offered: [String] = []
        dock.runtime.presentWindowMenu = { menu, _ in offered = titles(menu) }
        dock.runtime.showDockWindowMenu(row.id, revision: data.source.inventory.revision)
        #expect(offered.first == "Switch to Window" && offered.contains("Close"))
        #expect(dock.isOpen, "Dismissing the menu keeps the preview")
        dock.runtime.presentWindowMenu = { menu, _ in pick("Pictures Only", in: menu) }
        dock.runtime.showPanelMenu(.preview(app: SimulatedDock.app), from: data.source)
        #expect(dock.runtime.switching.previewStyle == .compact && dock.isOpen)
    }

    @Test(arguments: [NSEvent.EventType.leftMouseDown, .rightMouseDown], [false, true])
    func onlyASecondaryClickStopsAtTheCatcher(_ type: NSEvent.EventType, control: Bool) throws {
        let view = SecondaryClickCatcher.Catcher(frame: NSRect(x: 0, y: 0, width: 80, height: 40))
        let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 20, y: 20),
            modifierFlags: control ? .control : [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
        view.currentEvent = { event }
        #expect((view.hitTest(NSPoint(x: 20, y: 20)) === view) == (type == .rightMouseDown || control))
        view.currentEvent = { nil }
        #expect(view.hitTest(NSPoint(x: 20, y: 20)) == nil)
    }
}
