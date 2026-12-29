// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// The panel as the app shows it, with the tiles that a test chose.
@MainActor private final class PanelStage {
    let world: CommandWorld
    let desktops: MenuPanelDesktops
    let host: SettingsSnapshotHost
    final class Log { var closed = 0 }
    let log = Log()

    init(_ world: CommandWorld, _ commands: [AppCommand], height: Double = 900, availableHeight: CGFloat = 900) throws {
        self.world = world
        #expect(world.model.setPanelCommands(commands) == nil)
        let desktops = MenuPanelDesktops(model: world.model), log = log
        self.desktops = desktops
        // The person at this Mac can use the pointer while the test runs.
        desktops.isIdle = { true }
        desktops.willOpen()
        let close = { log.closed += 1 }
        host = try SettingsSnapshotHost(MenuPanelContent(model: world.model, desktops: desktops, availableHeight: availableHeight, close: close) {
            MenuPanelCommandGrid(model: world.model, desktops: desktops, close: close)
        } notice: { EmptyView() }, dark: false, width: MenuPanelMetrics.width, height: height, fitHeight: false)
        host.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
        host.window.orderFront(nil)
    }

    static func all<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// Clicks the center of a tile, as a user does.
    func click(tile index: Int = 0) throws {
        host.settle()
        let document = try #require(Self.all(ChromelessScrollView.self, in: host.view).first?.documentView)
        let row = CGFloat(index / 2), column = CGFloat(index % 2)
        let point = NSPoint(x: MenuPanelMetrics.scrollContentInset + MenuPanelMetrics.tileWidth / 2 + column * (MenuPanelMetrics.tileWidth + MenuPanelMetrics.gap),
                            y: MenuPanelMetrics.tileHeight / 2 + row * (MenuPanelMetrics.tileHeight + MenuPanelMetrics.gap))
        try performNativeMouseClick(at: document.convert(point, to: nil), in: host.window)
    }

    /// The buttons that open a menu know their place: the desktops, then the wheel preset.
    var menuButtons: [NSRect] {
        host.settle()
        return Self.menuButtons(in: host.view)
    }

    static func menuButtons(in view: NSView) -> [NSRect] {
        all(NSView.self, in: view).filter { String(describing: type(of: $0.superview ?? $0)).contains("MenuAnchor") }
            .map { $0.convert($0.bounds, to: nil) }
    }

    func clickMenu(_ index: Int) throws {
        let frame = try #require(menuButtons.dropFirst(index).first)
        try performNativeMouseClick(at: CGPoint(x: frame.midX, y: frame.midY), in: host.window)
    }

    /// The arrows sit at both ends of the row of desktops.
    func clickArrow(next: Bool) throws {
        let frame = try #require(menuButtons.first)
        let inset = MenuPanelMetrics.padding + 17
        try performNativeMouseClick(at: CGPoint(x: next ? MenuPanelMetrics.width - inset : inset, y: frame.midY), in: host.window)
    }
}

/// Every command from the places where a user chooses it. The test looks at the effect.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct CommandEntryPointTests {
    private func real(_ command: AppCommand, in world: CommandWorld) -> AppCommand {
        switch command {
        case .savedLayout: .savedLayout(file: world.file)
        case .workspace: .workspace(world.named.id.rawValue)
        default: command
        }
    }

    private func arrange(_ listed: AppCommand, _ start: (CommandWorld, AppCommand) throws -> Void) async throws {
        let row = CommandCenterTests.row(listed)
        let world = try CommandWorld(mode: row.mode, windows: 4)
        defer { world.close() }
        if row.mode == .tabbed { try #require(await world.settle { world.model.activeTabbedState?.windowIDs.count == 4 }) }
        try await row.arrange(world)
        let before = row.state(world)
        try start(world, real(listed, in: world))
        #expect(await world.settle { row.state(world) != before }, "\(listed.id) did nothing: \(world.model.statusMessage ?? "no reason")")
    }

    @Test(arguments: CommandCenterTests.kinds) func aTileOfThePanelRunsItsCommand(_ listed: AppCommand) async throws {
        try await arrange(listed) { world, command in
            let stage = try PanelStage(world, [command])
            defer { stage.host.close() }
            try stage.click()
            #expect(stage.log.closed == (MenuPanelCommandGrid.staysOpen(after: command) ? 0 : 1), "\(command.id)")
        }
    }

    @Test(arguments: CommandCenterTests.kinds) func aHotKeyRunsItsCommand(_ listed: AppCommand) async throws {
        try await arrange(listed) { world, command in
            let key = KeyboardShortcut(keyCode: 45, modifiers: [.command, .option], keyLabel: "N")
            #expect(world.model.setShortcut(key, for: command) == nil)
            #expect(world.model.shortcut(for: command) == key && world.model.shortcutProblem(for: command) == nil)
            let id = try #require(world.hotKeys.registered.first { $0.value == key.keyCode }?.key)
            world.hotKeys.monitor.handleHotKey(id: id)
        }
    }

    @Test(arguments: [(false, .tabbed), (true, .bento), (true, .manual)] as [(Bool, LayoutMode)])
    func aModeInTheDrawerOfTheDesktopBarChangesThatDisplay(grid: Bool, mode: LayoutMode) async throws {
        let world = try CommandWorld(mode: mode == .manual ? .tabbed : .manual)
        defer { world.close() }
        // The app reads the desktops once when it starts.
        if mode != .manual { world.model.setActiveMode(.manual) }
        // The pointer and the window in use can be on another display than the bar.
        world.runtime.readPointer = { NSPoint(x: 100, y: 100) }
        let source = try #require(world.model.observeWorkspace())
        var drawer = DockCompanionDrawer(windows: [], modes: world.runtime.modeActions(on: world.display.id, source: source), grid: grid) { _ in }
        #expect(drawer.modes.map(\.current) == LayoutMode.availableModes.map { $0 == (mode == .manual ? .tabbed : .manual) })
        let search = DockDrawerSearch()
        drawer.search = search
        drawer.toggleSearch = {}
        drawer.prepareSearch()
        search.select(.modes)
        let height = drawer.contentHeight
        let host = try SettingsSnapshotHost(drawer.frame(height: height), dark: false, width: 320, height: height, fitHeight: false)
        defer { host.close() }
        host.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
        host.window.orderFront(nil)
        host.settle()
        // Below the sections and the heading: one row for each mode, or one line of tiles.
        let index = CGFloat(try #require(LayoutMode.availableModes.firstIndex(of: mode)))
        let top: CGFloat = 10 + 32 + 10 + 20 + 4
        let point = grid ? NSPoint(x: 10 + (300 - 12) / 4 * (index + 0.5) + 4 * index, y: top + 24) : NSPoint(x: 160, y: top + 15 + index * 34)
        try performNativeMouseClick(at: NSPoint(x: point.x, y: height - point.y), in: host.window)
        #expect(await world.settle { world.model.activeMode(for: world.display.id) == mode })
        #expect(mode == .manual || world.model.activeMode(for: world.system.mainDisplay.id) != mode)
    }

    @Test func aModeForADesktopThatLeftChangesNothing() throws {
        let world = try CommandWorld()
        defer { world.close() }
        let source = try #require(world.model.observeWorkspace())
        let actions = world.runtime.modeActions(on: world.display.id, source: source)
        world.arrive(world.middle)
        try #require(actions.last).perform()
        #expect(world.model.activeMode(for: world.display.id) == .manual)
    }

    @Test(arguments: [true, false]) func aSavedLayoutOfTheDrawerIsAppliedAfterItsReview(_ agrees: Bool) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.model.setActiveMode(.manual)
        let row = CommandCenterTests.row(.savedLayout(file: ""))
        try await row.arrange(world)
        try #require(await world.settle { world.model.savedLayoutApplier?.isLoadingAppGroups == false })
        let before = row.state(world)
        world.answer = agrees ? .alertFirstButtonReturn : .alertSecondButtonReturn
        let source = try #require(world.model.observeWorkspace())
        let actions = world.runtime.layoutActions(on: world.display.id, source: source)
        let action = try #require(actions.first { $0.id == world.file })
        #expect(action.caption == "Writing")
        action.perform()
        #expect(world.questions.count == 1)
        if agrees {
            #expect(await world.settle { row.state(world) != before }, "\(world.questions) \(world.model.statusMessage ?? "")")
        } else {
            #expect(row.state(world) == before)
        }
    }

    // MARK: The row of desktops

    @Test func theDesktopsRowNamesTheDesktopAndGoesToItsNeighbors() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        let stage = try PanelStage(world, [])
        defer { stage.host.close() }
        #expect(stage.desktops.row == .init(name: "Desktop 1", number: 1, count: 3))
        #expect(stage.desktops.problems == [.action(.previousDesktop): "This is the first desktop."])
        try stage.clickArrow(next: false)
        #expect(stage.log.closed == 0 && world.visits.isEmpty, "The first desktop has no neighbor there")
        // The pointer leaves the display while the panel is open.
        world.runtime.readPointer = { NSPoint(x: 100, y: 100) }
        try stage.clickArrow(next: true)
        #expect(stage.log.closed == 1)
        #expect(await world.settle { world.visits == [world.middle] })

        world.runtime.readPointer = { NSPoint(x: 1500, y: 400) }
        world.system.desktopObservation?.currentSpaceByDisplay[world.display.id] = world.last
        stage.desktops.willOpen()
        #expect(stage.desktops.row == .init(name: "Mail", number: 3, count: 3))
        #expect(stage.desktops.problems == [.action(.nextDesktop): "This is the last desktop."])
    }

    enum Opened: CaseIterable { case before, during }

    /// A swipe does not close the panel, and a user can open it while the desktop still settles.
    @Test(arguments: Opened.allCases) func theRowFollowsADesktopChange(_ opened: Opened) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        if opened == .during { world.arrive(world.last) }
        let stage = try PanelStage(world, [.desktop(3)])
        defer { stage.host.close() }
        stage.desktops.didOpen()
        if opened == .before {
            try #require(stage.desktops.row?.number == 1)
            world.arrive(world.last)
        }
        #expect(world.model.isStabilizingSpace && stage.menuButtons.count == 2, "The row is there from the start")
        try #require(await world.settle { !world.model.isStabilizingSpace })
        #expect(await world.settle { stage.desktops.row == .init(name: "Mail", number: 3, count: 3) })
        #expect(stage.desktops.problems == [.action(.nextDesktop): "This is the last desktop.", .desktop(3): "Desktop 3 is already visible."])
        try stage.clickArrow(next: false)
        #expect(await world.settle { world.visits == [world.middle] })
    }

    enum Edit: CaseIterable { case added, removed, renamed }

    @Test func aClosedPanelFollowsAndReadsNothing() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.runtime.setDesktopShortcuts(false)
        let stage = try PanelStage(world, [])
        defer { stage.host.close() }
        let row = stage.desktops.row, reads = world.system.completeSweepCount
        stage.desktops.didOpen()
        stage.desktops.didClose()
        await world.system.advance(by: .seconds(1))
        #expect(world.system.completeSweepCount == reads, "The check ended with the panel")
        world.arrive(world.last)
        try #require(await world.settle { !world.model.isStabilizingSpace })
        await world.system.advance(by: .seconds(1))
        #expect(stage.desktops.row == row && world.runtime.bindingsDidChange == nil)
    }

    /// The panel opens often, so nothing may read the windows before it shows.
    @Test func openingReadsNoWindowsAndTheCheckWaitsUntilTheUserRests() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.runtime.setDesktopShortcuts(false)
        #expect(world.model.setPanelCommands([.desktop(2), .desktop(3), .action(.nextDesktop), .action(.nameDesktop)]) == nil)
        let desktops = MenuPanelDesktops(model: world.model), start = world.system.completeSweepCount
        desktops.willOpen()
        #expect(world.system.completeSweepCount == start)
        #expect(desktops.problems[.action(.previousDesktop)] != nil, "The order alone rules this out")
        var rests = false
        desktops.isIdle = { rests }
        desktops.didOpen()
        await world.system.advance(by: .seconds(1))
        #expect(world.system.completeSweepCount == start && desktops.problems[.action(.nextDesktop)] == nil, "A click comes first")
        rests = true
        #expect(await world.settle { desktops.problems[.action(.nextDesktop)] != nil })
        await world.system.advance(by: .seconds(1))
        #expect(world.system.completeSweepCount == start + 1)
        #expect(world.system.applicationActivations.isEmpty && world.visits.isEmpty)
    }

    /// Command-Tab can move the focus to another display while the panel is open.
    @Test func saveCurrentLayoutSavesTheDisplayInUseAtTheClick() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        let stage = try PanelStage(world, [.action(.saveCurrentLayout)])
        defer { stage.host.close() }
        let main = world.system.mainDisplay.id, saved = try world.model.savedLayoutActions.files.entries()
        try #require(stage.desktops.inUse?.saving == world.display.id && world.display.id != main)
        for index in world.system.windows.indices {
            world.system.windows[index].displayID = main
            world.system.windows[index].frame = .init(x: 130, y: 130, width: 500, height: 400)
            world.system.desktopObservation?.windowMembership[world.system.windows[index].id] = [.init(rawValue: 1)]
        }
        try stage.click()
        #expect(try !world.savedLayout(addedTo: saved).slots.isEmpty, "The display of the opening has no window now.")
    }

    /// A shortcut and the bar find it out on the way.
    @Test(arguments: [AppCommandSurface.shortcut, .desktopBar])
    func aVisitToAnEmptyDesktopGivesThatReasonAndNothingMoves(_ surface: AppCommandSurface) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.runtime.setDesktopShortcuts(false)
        world.system.frontmostOverride = world.system.windows[0].processIdentifier
        let next = AppCommand.action(.nextDesktop)
        guard case let .no(reason) = world.commands.reachability(next, .panel) else { Issue.record("Not blocked"); return }
        if surface == .shortcut {
            let key = KeyboardShortcut(keyCode: 45, modifiers: [.command, .option], keyLabel: "N")
            try #require(world.model.setShortcut(key, for: next) == nil)
            let id = try #require(world.hotKeys.registered.first { $0.value == key.keyCode }?.key)
            world.hotKeys.monitor.handleHotKey(id: id)
        } else {
            world.runtime.workspaceActions(on: world.display.id, observation: world.model.workspaceTopology())[1].perform()
        }
        #expect(await world.settle { world.model.lastActionFeedback != nil })
        #expect(world.model.lastActionFeedback?.detail == reason)
        #expect(world.visits.isEmpty && world.system.applicationActivations.isEmpty && world.system.frameWriteCounts.isEmpty)
        #expect(world.system.desktopObservation?.currentSpaceByDisplay[world.display.id] == world.first)
    }

    /// Without access nothing about a desktop works, so no surface waits for a click to say it.
    @Test func everySurfaceSaysAtOnceThatAccessIsMissing() throws {
        let world = try CommandWorld()
        defer { world.close() }
        let named = AppCommand.workspace(world.named.id.rawValue)
        let commands: [AppCommand] = [.desktop(2), named] + [.nextDesktop, .previousDesktop, .desktopsMenu, .addDesktop,
            .nameDesktop, .saveSetup, .restoreSetup, .windowSwitcher].map(AppCommand.action)
        let targets = try AppCommandSurface.allCases.map(world.target)
        CommandCenterTests.denied(world)
        for target in targets {
            for command in commands where target.surface.flatMap(command.exclusion) == nil {
                #expect(world.commands.availability(command, target) == .unavailable("Needs Accessibility access"), "\(command.id)")
            }
        }
        let tiles: [AppCommand] = [.action(.nextDesktop), .desktop(2), .action(.nameDesktop), named]
        let stage = try PanelStage(world, tiles)
        defer { stage.host.close() }
        for index in tiles.indices { try stage.click(tile: index) }
        #expect(stage.log.closed == 0 && stage.menuButtons.count == 1)
    }

    // MARK: Parts that show only when they are of use

    private func height(_ world: CommandWorld, desktops isShown: Bool, availableHeight: CGFloat = 900) throws -> CGFloat {
        let desktops = isShown ? MenuPanelDesktops(model: world.model) : nil
        desktops?.willOpen()
        let host = NSHostingView(rootView: MenuPanelContent(model: world.model, desktops: desktops, availableHeight: availableHeight) {
            MenuPanelCommandGrid(model: world.model, desktops: desktops ?? MenuPanelDesktops(model: world.model), close: {})
        } notice: { EmptyView() })
        let window = OffscreenTestWindow(contentRect: NSRect(x: 0, y: 0, width: MenuPanelMetrics.width, height: 1400), styleMask: [.borderless],
                                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        turnNativeRunLoop(layout: host)
        return host.fittingSize.height
    }

    @Test func thePresetPickerChangesTheWheelAndStaysOpen() throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.addPreset()
        var menu: NSMenu?
        world.commands.presentMenuBelow = { opened, _ in menu = opened }
        let stage = try PanelStage(world, [])
        defer { stage.host.close() }
        try stage.clickMenu(1)
        let items = try #require(menu).items
        #expect(items.map(\.title) == ["Windows", "Balanced", "Layouts & Desktops", "Second"] && items.map(\.state) == [.on, .off, .off, .off])
        _ = items[3].target?.perform(items[3].action, with: items[3])
        #expect(world.model.commandSettings.settings.active.name == "Second" && world.model.configuration.layoutWheel.innerSlots[0] == nil)
        #expect(stage.log.closed == 0)
        // Presets are of no use while the wheel is off.
        world.model.updateConfiguration { $0.layoutWheel.isEnabled = false }
        #expect(stage.menuButtons.count == 1)
        #expect(world.commands.availability(.action(.nextPreset), .panel) == .unavailable("Layout Wheel is off."))
    }

    // MARK: Consent

    @Test(arguments: [AppCommand.Switch.glide, .windowPreviews])
    func aTileThatNeedsConsentOpensItsRow(_ value: AppCommand.Switch) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        let stage = try PanelStage(world, [.toggle(value)])
        defer { stage.host.close() }
        try stage.click()
        #expect(world.model.effectiveWindowMotion == .instant && !world.model.windowPreviews.requested)
        let row = try #require(world.model.requestedSettingsRow)
        #expect(row.page == (value == .glide ? .windowLayout : .windowPreviews))
        let shell = try ShellWindow(model: world.model, selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the marked row") {
            guard let search = shell.search else { return false }
            return search.navigator.page == row.page && search.isShown(row) && search.landing?.key == row
        }
        #expect(world.model.requestedSettingsRow == nil && world.model.requestedSettingsDestination == nil)
    }

}
