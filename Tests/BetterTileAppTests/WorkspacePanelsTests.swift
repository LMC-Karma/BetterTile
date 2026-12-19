// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor
struct WorkspacePanelsTests {
    private let controlFrame = OffscreenTestWindows.frame(NSRect(x: -55, y: 3, width: 44, height: 44))
    private let drawerFrame = OffscreenTestWindows.frame(NSRect(x: -300, y: 60, width: 300, height: 240))
    private let content = AnyView(Text("Window"))

    @Test func switcherFollowsTheFocusedDisplayAndFallsBackToThePointer() {
        let left = DisplayID(rawValue: "left")
        let right = DisplayID(rawValue: "right")
        let primary = NSRect(x: 0, y: 0, width: 1210, height: 834)
        let secondary = NSRect(x: -1800, y: -300, width: 1800, height: 1300)
        let work = secondary.insetBy(dx: 40, dy: 30)
        let screens = [(right, primary, primary), (left, secondary, work)]
        let pointer = NSPoint(x: 16, y: 72)
        #expect(WorkspacePanels.preferredArea(focused: left, pointer: pointer, screens: screens) == work)
        #expect(WorkspacePanels.preferredArea(focused: nil, pointer: pointer, screens: screens) == primary)
        #expect(WorkspacePanels.preferredArea(focused: left, pointer: pointer, screens: [screens[0]]) == primary)
        #expect(WorkspacePanels.preferredArea(focused: right, pointer: pointer, screens: []) == nil)
    }

    @Test(arguments: [false, true])
    func secondTabShowsThePickerImmediatelyAndCommitsOneWindow(reverse: Bool) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let f = try SavedLayoutActionFixture(system: system)
        defer { f.close() }
        let first = system.windows[0]
        for sequence in 2...4 {
            var next = first
            next.id = .init(rawValue: "42:1:\(sequence)")
            system.windows.append(next)
            system.desktopObservation?.windowMembership[next.id] = [.init(rawValue: 2)]
        }
        system.focusedID = first.id
        let fixture = Fixture()
        let runtime = WorkspaceRuntime(model: f.model, panels: fixture.makePanels())
        defer { runtime.stop() }
        var installed: CommandTabTap?
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { installed = $0; return true })
        }
        runtime.chooseShortcut(.command)
        let tap = try #require(installed)
        let reads = system.completeSweepCount
        func step(_ flags: CGEventFlags) async {
            #expect(tap.consume(.keyDown, flags: flags, keyCode: 48))
            #expect(tap.consume(.keyUp, flags: flags, keyCode: 48))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        await step(.maskCommand)
        #expect(fixture.presented.isEmpty)
        await step(.maskCommand)
        #expect(fixture.presented.count == 1)
        if reverse { await step([.maskCommand, .maskShift]) }
        #expect(system.completeSweepCount == reads + 1 && system.raiseRequests.isEmpty)
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(system.raiseRequests.map(\.0) == [system.windows[reverse ? 1 : 2].id])
        await system.advance(by: .milliseconds(250))
        #expect(fixture.presented.count == 1 && fixture.presented.first?.contentView == nil)
    }

    @Test func switcherKeepsItsHostAndCancelsOnceOnFocusLoss() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var cancellations = 0
        panels.showSwitcher(content: content) { Issue.record("Replaced cancellation") }
        let panel = try #require(fixture.presented.last)
        let host = try #require(panel.contentView)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.frame.midX == fixture.area.midX && panel.frame.midY == fixture.area.midY)
        panels.showSwitcher(content: AnyView(Text("New window"))) { cancellations += 1 }
        #expect(fixture.presented.last === panel)
        #expect(panel.contentView === host)
        #expect(fixture.mouseDown == nil)
        let loss = Notification(name: NSWindow.didResignKeyNotification, object: panel)
        panel.delegate?.windowDidResignKey?(loss)
        panel.delegate?.windowDidResignKey?(loss)
        #expect(cancellations == 1)
        #expect(panel.contentView == nil)
    }

    @Test func browsingAcrossTheSaveDeadlineDefersTheCheckpointUntilDismissal() async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let f = try SavedLayoutActionFixture(system: system)
        defer { f.close() }
        let fixture = Fixture()
        let url = f.root.appendingPathComponent("Workspaces.json")
        let runtime = WorkspaceRuntime(model: f.model, store: WorkspaceStore(url: url), panels: fixture.makePanels())
        defer { runtime.stop() }
        let settings = try #require(runtime.continuitySettings(on: f.other.id))
        settings.keep = true
        settings.follow = true
        try #require(runtime.saveContinuity(settings, name: "Writing", defaultFile: nil) == nil)
        system.windows[0].frame.size.width = 500
        f.model.workspaceGeometryChanged?(system.windows[0].id)
        runtime.beginPicker()
        let panel = try #require(fixture.presented.last)
        let reads = system.completeSweepCount
        await system.advance(by: .seconds(2))
        #expect(system.completeSweepCount == reads)
        #expect(WorkspaceStore(url: url).load().first?.checkpoint?.windows.first?.rect.width == 0.6)

        panel.delegate?.windowDidResignKey?(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        await system.advance(by: .seconds(1))
        #expect(system.completeSweepCount == reads + 1)
        #expect(WorkspaceStore(url: url).load().first?.checkpoint?.windows.first?.rect.width == 0.5)
        #expect(system.frameWriteCounts.isEmpty && system.raiseRequests.isEmpty)
    }

    @Test func findTransfersTheHeldShortcutToSearchOnlyOnce() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var searches = 0
        var cancelled = false
        panels.showSwitcher(content: content, onTakeover: { searches += 1 }) { cancelled = true }
        let panel = try #require(fixture.presented.last)
        let field = PickerSearchField(text: "", prompt: "Search windows")
        panel.contentView?.addSubview(field)
        func key(_ flags: NSEvent.ModifierFlags, ignoring: String = "f") throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "f",
                charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: 3))
        }
        _ = try panel.performKeyEquivalent(with: key([]))
        #expect(searches == 0)
        #expect(try panel.performKeyEquivalent(with: key(.command, ignoring: "φ")))
        #expect(searches == 1 && !cancelled)
        for flags: NSEvent.ModifierFlags in [.command, [.command, .option]] {
            let handled = try panel.performKeyEquivalent(with: key(flags, ignoring: "φ"))
            #expect(handled && searches == 1 && !cancelled)
        }
        panel.cancelOperation(nil)
        #expect(cancelled)
    }

    @Test(arguments: [false, true])
    func globalShortcutClosesThePickerUnlessFindTakesOver(search: Bool) async throws {
        let fixture = Fixture()
        let system = makeManualWindowSystem()
        let model = makeOffscreenModel(system: system)
        defer { model.shutdown() }
        let runtime = WorkspaceRuntime(model: model, panels: fixture.makePanels())
        defer { runtime.stop() }
        var installed: CommandTabTap?
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { installed = $0; return true })
        }
        runtime.chooseShortcut(.command)
        let tap = try #require(installed)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: 48))
        try #require(await system.waitFor { !fixture.presented.isEmpty })
        let panel = try #require(fixture.presented.last)
        // A global shortcut can consume this event before AppKit sees it.
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: 3))
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: 3))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        await system.advance(by: .milliseconds(100))
        try #require(panel.contentView != nil)
        if search {
            let field = PickerSearchField(text: "", prompt: "Search windows")
            panel.contentView?.addSubview(field)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "f",
                charactersIgnoringModifiers: "φ", isARepeat: false, keyCode: 3))
            #expect(panel.performKeyEquivalent(with: event))
        }
        await system.advance(by: .milliseconds(400))
        #expect((panel.contentView != nil) == search)
        #expect(system.raiseRequests.isEmpty)
    }

    @Test func aDifferentCommandCharacterCancelsOnlyAHeldPicker() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var cancelled = false
        panels.showSwitcher(content: content, onTakeover: {
            Issue.record("An unrelated shortcut entered search.")
        }, onCancel: { cancelled = true })
        let panel = try #require(fixture.presented.last)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "u",
            charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        #expect(!panel.performKeyEquivalent(with: event))
        #expect(cancelled)
    }

    @Test func mouseDownTakesOverTheHeldShortcutBeforeAnyRowCanCommit() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        defer { panels.hideAll() }
        var transfers = 0
        panels.showSwitcher(content: content, onTakeover: { transfers += 1 }) {}
        let panel = try #require(fixture.presented.last)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: .init(x: 100, y: 120), modifierFlags: .command,
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        for _ in 0..<2 {
            try panel.sendEvent(mouse(.leftMouseDown))
            #expect(transfers == 1)
            try panel.sendEvent(mouse(.leftMouseUp))
        }
    }

    @Test func optionReleaseIsScopedToOneClickInTheSameOpenPanel() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        panels.showSwitcher(content: content) {}
        let panel = try #require(fixture.presented.last)
        let up = try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58))
        var closes = 0
        panels.afterOptionRelease(flags: .option) { closes += 1 }
        #expect(closes == 0)
        panel.sendEvent(up)
        panel.sendEvent(up)
        #expect(closes == 1)
        panels.afterOptionRelease(flags: .option) { closes += 1 }
        panels.hideSwitcher()
        panel.sendEvent(up)
        #expect(closes == 1)
        panels.showSwitcher(content: content) {}
        panels.afterOptionRelease(flags: .command) { closes += 1 }
        #expect(closes == 2)
    }

    @Test func switcherFailureAndExplicitCloseReleaseCallbacks() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        fixture.presentationSucceeds = false
        var cancellations = 0
        panels.showSwitcher(content: content) { cancellations += 1 }
        #expect(cancellations == 1)
        #expect(fixture.presented.last?.contentView == nil)

        fixture.presentationSucceeds = true
        weak var held: NSObject?
        do {
            let token = NSObject()
            held = token
            panels.showSwitcher(content: content) { _ = token; cancellations += 1 }
        }
        #expect(held != nil)
        let panel = try #require(fixture.presented.last)
        panels.hideSwitcher()
        panels.hideSwitcher()
        panel.cancelOperation(nil)
        #expect(held == nil)
        #expect(cancellations == 1)
    }

    @Test func previewAndControlTakeFirstClickWithoutRequestingFocusOrMonitoring() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        panels.showControl(frame: controlFrame, content: content)
        let control = try #require(fixture.presented.last)
        panels.showDrawer(frame: drawerFrame, content: content)
        let drawer = try #require(fixture.presented.last)
        #expect(control !== drawer)
        #expect(!control.hasShadow && drawer.hasShadow)
        #expect(control.frame == controlFrame && drawer.frame == drawerFrame)
        #expect(fixture.installs == 0)
        for panel in [control, drawer] {
            #expect(panel.styleMask.contains(.nonactivatingPanel))
            #expect(!panel.canBecomeKey && !panel.canBecomeMain)
            #expect(panel.contentView?.acceptsFirstMouse(for: nil) == true)
        }
        panels.hideDrawer()
        #expect(drawer.contentView == nil && control.contentView != nil)
        panels.hideDock()
        #expect(control.contentView == nil)
    }

    @Test func hidingOnlyTheControlKeepsTheClickedDrawerUntilAnOutsideClick() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var dismissals = 0
        panels.showControl(frame: controlFrame, content: content)
        let control = try #require(fixture.presented.last)
        panels.showDrawer(frame: drawerFrame, content: content) { dismissals += 1 }
        let drawer = try #require(fixture.presented.last)
        let click = try #require(fixture.mouseDown)
        panels.hideControl()
        click(.init(x: drawerFrame.midX, y: drawerFrame.midY), 0)
        #expect(control.contentView == nil)
        #expect(drawer.contentView != nil && drawer.frame == drawerFrame)
        #expect(dismissals == 0 && fixture.removals == 0)
        click(.init(x: controlFrame.midX, y: controlFrame.midY), 0)
        #expect(dismissals == 1 && fixture.removals == 1)
        #expect(drawer.contentView == nil)
    }

    @Test func outsideClickDismissesOnlyTheCurrentDrawerAndLeavesTheToggleAlone() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var dismissals = 0
        panels.showControl(frame: controlFrame, content: content)
        panels.showDrawer(frame: drawerFrame, content: content) { Issue.record("Replaced callback") }
        let click = try #require(fixture.mouseDown)
        let moved = drawerFrame.offsetBy(dx: 450, dy: 0)
        panels.showDrawer(frame: moved, content: content) { dismissals += 1 }
        #expect(fixture.installs == 1)
        click(.zero, .leastNonzeroMagnitude)
        click(NSPoint(x: moved.midX, y: moved.midY), .greatestFiniteMagnitude)
        click(NSPoint(x: controlFrame.midX, y: controlFrame.midY), .greatestFiniteMagnitude)
        #expect(dismissals == 0)
        click(NSPoint(x: drawerFrame.midX, y: drawerFrame.midY), .greatestFiniteMagnitude)
        #expect(dismissals == 1 && fixture.removals == 1)
        #expect(fixture.presented.last?.contentView == nil)

        panels.showDrawer(frame: drawerFrame, content: content) { dismissals += 1 }
        click(.zero, .greatestFiniteMagnitude)
        panels.hideAll()
        panels.hideAll()
        #expect(dismissals == 1 && fixture.removals == 2)
        #expect(fixture.presented.allSatisfy { $0.contentView == nil })
    }

    @Test func revertingToPreviewAndTeardownReleaseTheDrawerObserverAndCallback() {
        let fixture = Fixture()
        weak var held: NSObject?
        do {
            let panels = fixture.makePanels()
            do {
                let token = NSObject()
                held = token
                panels.showDrawer(frame: drawerFrame, content: content) { _ = token }
            }
            #expect(held != nil)
            panels.showDrawer(frame: drawerFrame, content: content)
            #expect(held == nil && fixture.removals == 1)
            panels.showDrawer(frame: drawerFrame, content: content) { Issue.record("Owner teardown") }
        }
        #expect(fixture.removals == 2 && fixture.mouseDown == nil)
        #expect(fixture.presented.last?.contentView == nil)
    }

    @Test func emptyWindowMenuOpensSettingsWithoutADialog() throws {
        let fixture = Fixture()
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model, panels: fixture.makePanels())
        defer { runtime.stop() }
        let source = try #require(f.model.observeWorkspace())
        var opened = 0
        var titles: [String] = []
        f.model.openSettings = { opened += 1 }
        runtime.presentWindowMenu = { menu, _ in
            titles = menu.items.filter { $0.action != nil }.map(\.title)
            if let index = menu.items.firstIndex(where: { $0.title == "Window Previews…" }) {
                menu.performActionForItem(at: index)
            }
            #expect(opened == 0)
        }
        runtime.showOtherWindows(from: source, app: "com.example.Unrelated")
        #expect(fixture.presented.isEmpty)
        #expect(titles == ["Window Switcher…", "Window Previews…", "Desktop Bar…"])
        #expect(opened == 1 && f.model.requestedSettingsDestination == .windowPreviews)
        #expect(f.system.restoreRequests.isEmpty && f.system.raiseRequests.isEmpty)
    }

    @Test func windowMenuDismissalAndQuitDiscardPendingActions() async throws {
        let fixture = Fixture()
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model, panels: fixture.makePanels())
        defer { runtime.stop() }
        f.system.windows[0].isMinimized = true
        f.system.windows[0].title = "Outline"
        let source = try #require(f.model.observeWorkspace())
        var menus = 0
        runtime.presentWindowMenu = { [weak runtime] menu, _ in
            menus += 1
            guard let index = menu.items.firstIndex(where: { $0.title.contains("Outline") }) else {
                Issue.record("The minimized window is missing")
                return
            }
            #expect(menu.items[index].title.contains("Restore"))
            if menus == 2 {
                runtime?.finishBeforeQuit()
                menu.performActionForItem(at: index)
            }
        }
        for _ in 0..<2 {
            runtime.showOtherWindows(from: source, app: f.system.windows[0].bundleIdentifier)
        }
        await Task.yield()
        #expect(menus == 2 && fixture.presented.isEmpty)
        #expect(f.system.restoreRequests.isEmpty && f.system.raiseRequests.isEmpty)
    }

    /// Configure real, unordered AppKit panels. Never request focus or observe live input.
    @MainActor private final class Fixture {
        let area = OffscreenTestWindows.frame(NSRect(x: -800, y: 20, width: 800, height: 600))
        var presented: [NSPanel] = []
        var presentationSucceeds = true
        var mouseDown: (@MainActor (NSPoint, TimeInterval) -> Void)?
        var installs = 0
        var removals = 0

        func makePanels() -> WorkspacePanels {
            WorkspacePanels(present: { [self] panel in
                OffscreenTestWindows.check(panel)
                presented.append(panel)
                return presentationSucceeds
            }, switcherArea: { _ in self.area }, observeClicks: { [self] handler in
                installs += 1
                mouseDown = handler
                return { [self] in
                    removals += 1
                    mouseDown = nil
                }
            })
        }
    }
}

extension WorkspacePanelsTests {
    @Test(arguments: [0, 30, 60, 90, 120, 144])
    func revealRespectsTheHostingDisplay(_ maximum: Int) {
        let request = WorkspacePanelMotion.range(maximum: maximum)
        let target = Float(maximum > 0 ? min(120, maximum) : 60)
        #expect(request.minimum <= request.maximum)
        #expect(request.maximum == target)
        #expect(request.preferred == target)
    }
}

extension WorkspacePanelsTests {
    @Test(arguments: [WindowSwitcherStyle.list, .grid], [false, true])
    func typingDuringAHeldShortcutSearchesFromTheFirstCharacter(style: WindowSwitcherStyle, command: Bool) async throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        defer { panels.hideAll() }
        let rows = ["Inbox", "Draft", "Todo"].map {
            WindowSwitcherRow(id: .init(rawValue: $0), appName: "Mail", title: $0, workspaceLabel: "")
        }
        var transfers = 0
        var completions = 0
        let session = WindowSwitcherSession(rows: rows, focusedID: nil) { _ in completions += 1 }
        session.beginBrowsing()
        let view = WindowSwitcherView(session: session, style: style)
        let modifier: NSEvent.ModifierFlags = command ? .command : .option
        panels.showSwitcher(content: AnyView(view), preferredSize: view.layout.size, heldModifier: modifier,
                            onTakeover: { transfers += 1 }, onCancel: { session.cancel() })
        let panel = try #require(fixture.presented.last)
        let host = try #require(panel.contentView)
        try await waitForSettingsUI("the unfocused window search field", in: host) {
            panel.firstResponder is WindowSwitcherSearchHost
        }
        let field = try #require(panelViews(host, PickerSearchField.self).first)
        #expect(field.currentEditor() == nil)
        func type(_ letter: String, code: UInt16, flags: NSEvent.ModifierFlags) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: letter,
                charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code))
            try withNativeEventLoop {
                if !panel.performKeyEquivalent(with: event) { panel.sendEvent(event) }
            }
        }
        try type("\u{F703}", code: 124, flags: [modifier, .numericPad, .function])
        #expect(session.selection?.index == 1)
        #expect(field.currentEditor() == nil && transfers == 0)
        try type("d", code: 2, flags: modifier)
        #expect(field.currentEditor() != nil)
        #expect(session.results.map(\.id) == [rows[1].id, rows[2].id])
        try type("r", code: 15, flags: modifier)
        try type("a", code: 0, flags: [])
        #expect(session.query == "dra")
        #expect(session.selectedID == rows[1].id)
        #expect(transfers == 1 && completions == 0)
    }
}
