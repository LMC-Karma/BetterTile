// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

extension BetterTileModel {
    /// Adds a preset at the end and leaves the active one as it is.
    func addInactivePreset(named name: String, _ contents: LayoutWheelConfiguration) -> UUID? {
        var id: UUID?
        commandSettings.update {
            let active = $0.activePreset
            var edited = configuration
            edited.layoutWheel = contents
            guard $0.addPreset(named: name) else { return }
            id = $0.activePreset
            $0.adopt(edited)
            _ = $0.activate(active, current: configuration.layoutWheel)
        }
        return id
    }

    /// The first preset must be the active one.
    func keepOnlyTheFirstPreset() {
        commandSettings.update { settings in
            while settings.presets.count > 1, let last = settings.presets.last { _ = settings.deletePreset(last.id) }
        }
    }
}

/// A model with fake windows, two displays and three desktops on the second
/// one, where the pointer and the window are.
@MainActor final class CommandWorld {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let hotKeys = FakeSavedLayoutHotKeys()
    let model: BetterTileModel
    let runtime: WorkspaceRuntime
    let display = DisplaySnapshot(id: .init(rawValue: "other"), frame: .init(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: .init(x: 1000, y: 0, width: 1000, height: 800))
    let first = NativeSpaceID(rawValue: 2), middle = NativeSpaceID(rawValue: 3), last = NativeSpaceID(rawValue: 4)
    let named = WorkspaceCatalog.Entry(name: "Mail")
    /// "Writing" places one window. "Kept" also follows the desktop.
    let file: String, kept: String
    var overlays: [TabbedOverlayController] = []
    /// The destination of each visit that started: the desktop of each app that BetterTile activated.
    var visits: [NativeSpaceID] {
        system.applicationActivations.compactMap { pid in
            system.windows.first { $0.processIdentifier == pid }.flatMap { system.desktopObservation?.windowMembership[$0.id]?.first }
        }
    }
    /// The time of the last key or click. It ends the visits that started before it.
    var lastInput: TimeInterval = 0
    /// The one Saved Layout that is not in `old`.
    func savedLayout(addedTo old: [URL]) throws -> SavedLayoutDocument {
        let files = model.savedLayoutActions.files, added = try files.entries().filter { !old.contains($0) }
        #expect(added.count == 1)
        return try SavedLayoutValidator.decode(files.read(#require(added.first)))
    }
    var questions: [String] = []
    var answer = NSApplication.ModalResponse.alertSecondButtonReturn
    var setups: [String] = []
    var menus: [NSMenu] = []
    var menuWork: [@MainActor @Sendable () -> Void] = []
    var settings: [SettingsDestination?] = []
    var settingsRows: [String?] = []
    var keysAreDown = false
    var buttonIsDown = false
    @MainActor final class Count { var count = 0 }
    /// Panels that the switcher or the bar asked to show.
    let shown = Count()

    var commands: CommandCenter { model.commands }
    /// The desktop's tab bar takes the keys only after Show Tab Bar.
    var tabBarHasKeys: Bool {
        overlays.contains { overlay in
            Mirror(reflecting: overlay).children.contains { $0.label == "keyboardPaneID" && $0.value as? UUID != nil }
        }
    }

    init(mode: LayoutMode = .manual, windows: Int = 2) throws {
        let first = first, middle = middle, last = last
        for index in 1..<max(windows, 1) {
            var window = system.windows[0]
            window.id = .init(rawValue: "command-\(index)")
            window.processIdentifier += Int32(index)
            system.windows.append(window)
        }
        let other = display.id
        for index in system.windows.indices {
            system.windows[index].displayID = other
            system.windows[index].frame = .init(x: 1130, y: 130, width: 500, height: 400)
        }
        system.availableDisplays.append(display)
        system.focusedID = system.windows[0].id
        var live = NativeDesktopObservation(currentSpaceByDisplay: [system.mainDisplay.id: .init(rawValue: 1), other: first],
            knownSpacesByDisplay: [system.mainDisplay.id: [.init(rawValue: 1)], other: [first, middle, last]],
            windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, [first]) }))
        live.desktopOrder = [system.mainDisplay.id: [.init(rawValue: 1)], other: [first, middle, last]]
        system.desktopObservation = live
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        file = try files.create(SavedLayoutValidator.encode(.init(name: "Writing", mode: .manual,
            slots: [.init(id: "one", bundleID: "com.example.Test")],
            windows: [.init(slot: "one", rect: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.6))]))).lastPathComponent
        var following = SavedLayoutDocument(name: "Kept", mode: .bento, layout: .slot("one"),
                                            slots: [.init(id: "one", bundleID: "com.example.Test")])
        following.keepForNewWindows = true
        kept = try files.create(SavedLayoutValidator.encode(following)).lastPathComponent
        model = makeOffscreenModel(store: .init(fileURL: root.appendingPathComponent("config.json")), system: system,
                                   startRuntime: false, presentsTabbedChrome: true, shortcutMonitor: hotKeys.monitor)
        runtime = WorkspaceRuntime(model: model, defaults: MemoryDefaults(),
            store: WorkspaceStore(url: root.appendingPathComponent("workspaces.json")),
            panels: WorkspacePanels(present: { [shown] _ in shown.count += 1; return false },
                                    switcherArea: { _ in NSRect(x: 0, y: 0, width: 900, height: 700) }, observeClicks: { _ in {} }),
            secureInputEnabled: { false })
        let makeOverlay = model.tabbedOverlayFactory
        model.tabbedOverlayFactory = { [unowned self] in
            overlays.append(makeOverlay())
            return overlays[overlays.count - 1]
        }
        model.savedLayoutApplier?.observesKeyboard = false
        system.installWindowEventClock(in: model)
        model.primaryButtonIsPressed = { false }
        model.displayChangeScreenIsLocked = { false }
        runtime.readScreens = { [NSRect(x: 0, y: 0, width: 1000, height: 800)] }
        runtime.readPointer = { NSPoint(x: 1500, y: 400) }
        runtime.visitInputIsQuiet = { [unowned self] in $0 >= lastInput }
        runtime.ask = { [unowned self] prompt in
            questions.append(prompt.title + "\n" + prompt.detail)
            return answer
        }
        runtime.runSetup = { [unowned self] saving, revision in
            setups.append((saving ? "save " : "restore ") + String(revision))
            return nil
        }
        runtime.bindings = WorkspaceBindings(entries: [named])
        // Only a visible desktop takes a name.
        live.currentSpaceByDisplay[other] = last
        let bound = runtime.bindings.rebind(named.id, to: .init(displayID: other, spaceID: last), observation: live)
        try #require(bound)
        model.commands.keysAreUp = { [unowned self] in !keysAreDown }
        model.commands.mouseButtonsAreUp = { [unowned self] in !buttonIsDown }
        model.commands.whenMenuIsOpen = { [unowned self] in menuWork.append($0) }
        model.commands.presentMenu = { [unowned self] in menus.append($0) }
        model.openSettings = { [unowned self] in
            settings.append(model.requestedSettingsDestination)
            settingsRows.append(model.requestedSettingsRow?.title)
        }
        model.configuration.defaultLayoutMode = .manual
        if mode != .manual { model.setActiveMode(mode) }
    }

    /// Two presets, so the next one differs.
    func addPreset() {
        var next = model.configuration.layoutWheel
        next.innerSlots[0] = nil
        model.commandSettings.update { $0.adopt(model.configuration) }
        _ = model.addInactivePreset(named: "Second", next)
    }

    func target(_ surface: AppCommandSurface) throws -> CommandTarget {
        switch surface {
        case .wheel: .wheel(try #require(model.captureLayoutWheelTarget()))
        case .panel: .panel
        case .shortcut: .shortcut
        case .desktopBar: .desktopBar(display.id)
        }
    }

    /// One app with a window on each desktop that is not in view. A visit
    /// activates it. The desktop comes with `arrive`.
    func openAppsOnOtherDesktops() {
        guard let live = system.desktopObservation, let current = live.currentSpace(on: display.id) else { return }
        for space in live.desktopOrder[display.id] ?? [] where space != current {
            var window = system.windows[0]
            window.id = .init(rawValue: "remote-\(space.rawValue)")
            window.processIdentifier = 5_000 + Int32(space.rawValue)
            window.bundleIdentifier = "com.example.Remote\(space.rawValue)"
            window.displayID = display.id
            window.frame = .init(x: 1200, y: 200, width: 400, height: 300)
            system.windows.append(window)
            system.desktopObservation?.windowMembership[window.id] = [space]
        }
    }

    /// The input since the first step of `travelByShortcut`.
    var counts = DesktopShortcut.Counts(down: 1, up: 1, modifiers: 0)
    private(set) var steps: [NativeSpaceID] = []

    /// Each step presses a desktop shortcut, with the real input rule. The
    /// desktop comes with `arrive`.
    func travelByShortcut() {
        runtime.makeDesktopTravel = { [unowned self] _ in
            let receipt = DesktopStepReceipt(before: .init(down: 0, up: 0, modifiers: 0))
            return .init(status: { receipt, _ in receipt.status(counts: self.counts, idle: true, ready: true, now: 1) },
                         step: { route, current, _, _ in
                             let next = route.next(after: current) ?? route.destination
                             self.steps.append(next)
                             return .posted(next, receipt)
                         })
        }
        runtime.visitInputIsQuiet = { _ in true }
    }

    func press() {
        lastInput = ProcessInfo.processInfo.systemUptime // real-time: the runtime stamps each visit with the system uptime
    }

    /// Next Desktop from a shortcut, then the first keys of something else.
    func interruptTravel() async throws {
        openAppsOnOtherDesktops()
        commands.perform(.action(.nextDesktop), .shortcut)
        try #require(await settle { visits.count == 1 })
        await system.advance(by: .milliseconds(200))
        try #require(runtime.isTravelling)
        press()
        keysAreDown = true
        await system.advance(by: .milliseconds(80))
        #expect(runtime.isTravelling && model.lastActionFeedback == nil)
    }

    func arrive(_ space: NativeSpaceID) {
        system.desktopObservation?.currentSpaceByDisplay[display.id] = space
        model.beginActiveSpaceStabilization()
    }

    func settle(_ done: () -> Bool) async -> Bool { await system.waitFor(executorTimeout: .seconds(10), done) }
    func close() {
        runtime.stop()
        model.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor @Suite(.appTestApplication, .serialized) struct CommandCenterTests {
    /// What a command does on the fakes. The switches have no default case, so
    /// a new command does not compile without a row.
    struct Row {
        var mode = LayoutMode.manual
        var arrange: @MainActor (CommandWorld) async throws -> Void = { _ in }
        /// Reads the state that the command changes. It must differ after.
        var state: @MainActor (CommandWorld) -> String
        /// Takes the reason away: the command must then name one.
        var block: (@MainActor (CommandWorld) -> Void)?
    }

    private nonisolated static let aWorkspace = AppCommand.workspace(UUID())
    nonisolated static let everything = AppCommand.catalog + [.savedLayout(file: ""), .desktop(3), aWorkspace]
    /// One command of each kind that finds its target or shows its result in its own way.
    nonisolated static let kinds: [AppCommand] = [.window(.leftHalf), .window(.nextTab), .mode(.bento), .preset(.rows), .toggle(.dragSnapping),
        .action(.nextPreset), .action(.nextDesktop), .savedLayout(file: ""), aWorkspace]
    /// Every command from one surface, in turn, and each kind from every surface that offers it.
    nonisolated static let runs: [(AppCommand, AppCommandSurface)] = everything.enumerated().flatMap { index, command in
        let surfaces = AppCommandSurface.allCases.filter { command.exclusion(on: $0) == nil }
        return (kinds.contains(command) ? surfaces : [surfaces[index % surfaces.count]]).map { (command, $0) }
    }
    nonisolated static let denied: @MainActor (CommandWorld) -> Void = { world in
        world.model.hasAccessibilityPermission = false
        world.system.permission = false
    }
    nonisolated static let noRuntime: @MainActor (CommandWorld) -> Void = { $0.model.workspaceRuntime = nil }

    static func row(_ command: AppCommand) -> Row {
        func text<T>(_ value: T) -> String { String(describing: value) }
        func tabs(_ world: CommandWorld) -> String { text(world.model.activeTabbedState) }
        switch command {
        case let .window(action):
            if action == .showTabBar {
                return Row(mode: .tabbed, arrange: { world in
                    try #require(await world.settle { !world.overlays.isEmpty && !world.model.hasPendingTabbedPlacement })
                }, state: { text($0.tabBarHasKeys) }, block: { $0.model.setActiveMode(.manual) })
            }
            if action.isTabCommand {
                return Row(mode: .tabbed, arrange: { world in
                    world.model.performTabbed(.preset(.columns, grouping: .keepTabGroups))
                    try #require(await world.settle { world.model.activeTabbedState?.panes.count == 2 && !world.model.hasPendingTabbedPlacement })
                    let state = try #require(world.model.activeTabbedState)
                    let tabs = try #require(state.panes.first { $0.id == state.activePaneID }).tabs
                    let window = try #require(tabs.dropFirst(action == .moveTabLeft ? 1 : 0).first)
                    world.model.performTabbed(.select(window))
                    try #require(await world.settle { world.model.activeTabbedState?.activeWindowID == window && !world.model.hasPendingTabbedPlacement })
                }, state: tabs, block: { $0.model.setActiveMode(.manual) })
            }
            return Row(arrange: { world in
                guard action == .restore else { return }
                world.model.perform(.leftHalf)
                try #require(await world.settle { world.system.windows[0].frame.size.width == 500 && world.system.windows[0].frame.minX == 1000 })
            }, state: { text($0.system.windows[0].frame) }, block: denied)
        case let .mode(mode):
            return Row(mode: mode == .manual ? .tabbed : .manual,
                       state: { text($0.model.activeMode(for: $0.display.id)) }, block: { $0.model.beginActiveSpaceStabilization() })
        case let .preset(preset):
            return Row(mode: .tabbed, arrange: { world in
                world.model.performTabbed(.preset(preset == .rows ? .columns : .rows, grouping: .keepTabGroups))
                try #require(await world.settle { world.model.activeTabbedState?.panes.count == 2 && !world.model.hasPendingTabbedPlacement })
            }, state: tabs, block: { $0.model.setActiveMode(.manual) })
        case let .toggle(value):
            switch value {
            case .dragSnapping: return Row(state: { text($0.model.configuration.snappingEnabled) })
            case .linkedResize: return Row(state: { text($0.model.configuration.linkedResizeEnabled) })
            case .windowPreviews, .glide: return Row(state: { text($0.settings) })
            case .halo: return Row(state: { text($0.model.configuration.activeFocusHalo) })
            case .border: return Row(state: { text($0.model.configuration.focusEffects.border) })
            case .dimming: return Row(state: { text($0.model.configuration.focusEffects.dimming) })
            case .desktopBar: return Row(state: { text($0.runtime.switching.dock) }, block: denied)
            case .desktopBarFold: return Row(arrange: {
                $0.runtime.setDesktopBarEnabled(true)
                $0.runtime.setShowsChevron(true)
            }, state: { text($0.runtime.switching.barFolded) }, block: { $0.runtime.switching.dock = false })
            }
        case let .action(action):
            switch action {
            case .repairLayout: return Row(mode: .bento, arrange: { world in
                try #require(await world.settle { world.system.windows[0].frame.minX != 1130 && world.model.settlementTasks.isEmpty })
                world.system.windows[0].frame = .init(x: 1300, y: 300, width: 200, height: 200)
            }, state: { text($0.system.windows[0].frame) }, block: denied)
            case .chooseLayout: return Row(mode: .tabbed, arrange: { world in
                try #require(await world.settle { !world.overlays.isEmpty && !world.model.hasPendingTabbedPlacement })
            }, state: { text($0.overlays.contains { $0.hasLayoutGallery }) }, block: { $0.model.setActiveMode(.manual) })
            case .undoApply: return Row(arrange: { world in
                world.model.applySavedLayoutReportingRefusal(world.file)
                try #require(await world.settle { world.model.savedLayoutApplier?.canUndo == true && world.model.savedLayoutApplier?.isBusy == false })
            }, state: { text($0.system.windows.map(\.frame)) }, block: { _ in })
            case .stopFollowing: return Row(arrange: { world in
                world.model.applySavedLayoutReportingRefusal(world.kept)
                try #require(await world.settle { world.model.savedLayoutApplier?.isBusy == false && world.model.followedSavedLayout != nil })
            }, state: { text($0.model.followedSavedLayout) }, block: { $0.model.stopFollowingSavedLayout() })
            case .saveCurrentLayout: return Row(state: { text($0.model.savedLayoutActions.entries.count) }, block: denied)
            case .savedLayoutsMenu, .desktopsMenu: return Row(state: { text($0.menus.map(\.title)) },
                block: action == .desktopsMenu ? noRuntime : nil)
            case .nextDesktop: return Row(arrange: { $0.openAppsOnOtherDesktops() }, state: { text($0.visits) }, block: {
                $0.system.desktopObservation?.currentSpaceByDisplay[$0.display.id] = $0.last
            })
            case .previousDesktop: return Row(arrange: {
                $0.system.desktopObservation?.currentSpaceByDisplay[$0.display.id] = $0.middle
                $0.openAppsOnOtherDesktops()
            }, state: { text($0.visits) }, block: {
                $0.system.desktopObservation?.currentSpaceByDisplay[$0.display.id] = $0.first
            })
            case .addDesktop: return Row(state: { text($0.questions) }, block: denied)
            case .nameDesktop: return Row(state: { text($0.settings) }, block: denied)
            case .saveSetup: return Row(arrange: { $0.answer = .alertFirstButtonReturn }, state: { text($0.setups) }, block: denied)
            case .restoreSetup: return Row(arrange: {
                $0.answer = .alertFirstButtonReturn
                $0.runtime.setup.summary = "3 windows"
            }, state: { text($0.setups) }, block: { $0.runtime.setup.summary = nil })
            case .windowSwitcher: return Row(state: { text($0.shown.count) }, block: noRuntime)
            case .nextPreset: return Row(arrange: { $0.addPreset() }, state: { text($0.model.configuration.layoutWheel.innerSlots) },
                                         block: { world in world.model.keepOnlyTheFirstPreset() })
            case .openSettings: return Row(state: { text($0.settings) })
            }
        case .savedLayout: return Row(state: { text($0.system.windows.map(\.frame)) }, block: denied)
        case .desktop: return Row(arrange: { $0.openAppsOnOtherDesktops() }, state: { text($0.visits) }, block: { $0.system.desktopObservation?.desktopOrder[$0.display.id] = [$0.first, $0.middle]
            $0.system.desktopObservation?.knownSpacesByDisplay[$0.display.id] = [$0.first, $0.middle] })
        case .workspace: return Row(arrange: { $0.openAppsOnOtherDesktops() }, state: { text($0.visits) }, block: { $0.runtime.bindings = .init(entries: []) })
        case .unknown: return Row(state: { _ in "" })
        }
    }

    /// The user's own data has an ID only after the fixture exists.
    private func real(_ command: AppCommand, in world: CommandWorld) -> AppCommand {
        switch command {
        case .savedLayout: .savedLayout(file: world.file)
        case .workspace: .workspace(world.named.id.rawValue)
        default: command
        }
    }

    /// A surface that leaves a command out says why, and the command does nothing there.
    @Test func anExcludedCommandSaysWhyAndDoesNothing() async throws {
        let world = try CommandWorld(windows: 4)
        defer { world.close() }
        var count = 0
        for listed in Self.everything {
            let command = real(listed, in: world), row = Self.row(listed)
            for surface in AppCommandSurface.allCases {
                guard let excluded = command.exclusion(on: surface) else { continue }
                count += 1
                let before = row.state(world)
                var target = CommandTarget(surface: surface)
                target.display = world.display.id
                #expect(!excluded.isEmpty && world.commands.availability(command, target) == .unavailable(excluded))
                world.commands.perform(command, target)
                for _ in 0..<20 { await Task.yield() }
                #expect(row.state(world) == before, "\(command.id) ran from \(surface)")
            }
        }
        #expect(count > 50)
    }

    @Test(arguments: runs) func everyCommandRuns(_ listed: AppCommand, _ surface: AppCommandSurface) async throws {
        let row = Self.row(listed)
        let world = try CommandWorld(mode: row.mode, windows: 4)
        defer { world.close() }
        let command = real(listed, in: world)
        if row.mode == .tabbed { try #require(await world.settle { world.model.activeTabbedState?.windowIDs.count == 4 }) }
        try await row.arrange(world)
        let before = row.state(world)
        let target = try world.target(surface)
        #expect(world.commands.availability(command, target) == .available)
        #expect(row.state(world) == before, "The check changed something")
        world.commands.perform(command, target)
        #expect(await world.settle { row.state(world) != before }, "\(command.id) did nothing: \(world.model.statusMessage ?? "no reason")")
    }

    @Test(arguments: runs) func aBlockedCommandGivesItsReason(_ listed: AppCommand, _ surface: AppCommandSurface) async throws {
        let row = Self.row(listed)
        guard let block = row.block else { return }
        let world = try CommandWorld(mode: row.mode, windows: 4)
        defer { world.close() }
        let command = real(listed, in: world)
        // The wheel can only open while windows can be read.
        let target = try world.target(surface)
        block(world)
        for _ in 0..<50 { await Task.yield() }
        let reason = try #require(world.commands.availability(command, target).reason)
        #expect(!reason.isEmpty)
        let before = row.state(world)
        world.commands.perform(command, target)
        #expect(await world.settle { world.model.lastActionFeedback?.kind == .failure || world.model.statusMessage != nil })
        #expect(row.state(world) == before)
    }

    // MARK: Consent

    @Test func glideAndPreviewsOpenTheirPageAndChangeNothingBeforeConsent() throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.commands.perform(.toggle(.glide), .shortcut)
        world.commands.perform(.toggle(.windowPreviews), .shortcut)
        #expect(world.settings == [.windowLayout, .windowPreviews])
        #expect(world.settingsRows == [WindowMotionText.title, "Screen Recording"])
        #expect(world.model.effectiveWindowMotion == .instant && !world.model.windowPreviews.requested)
        // Turning one off needs no question.
        world.model.windowPreviews.enable()
        try #require(world.model.windowPreviews.requested)
        world.commands.perform(.toggle(.windowPreviews), .shortcut)
        #expect(!world.model.windowPreviews.requested && world.settings.count == 2)
    }

    // MARK: Setup

    /// The main switch in Settings is off and every strength is stored.
    @Test(arguments: [AppCommand.Switch.halo, .border, .dimming])
    func aFocusEffectTurnsOnAlone(_ value: AppCommand.Switch) throws {
        let world = try CommandWorld()
        defer { world.close() }
        let all = [AppCommand.Switch.halo, .border, .dimming]
        world.model.updateConfiguration {
            $0.focusHalo = .everyFocusChange
            $0.focusEffects.isEnabled = false
            $0.focusEffects.border = .thick
            $0.focusEffects.dimming = .strong
            $0.focusEffects.color = .purple
        }
        func on() -> [AppCommand.Switch] { all.filter { world.commands.isOn(.toggle($0), .shortcut) == true } }
        #expect(on().isEmpty)
        world.commands.perform(.toggle(value), .shortcut)
        #expect(on() == [value])
        world.commands.perform(.toggle(value), .shortcut)
        #expect(on().isEmpty)
        for value in all { world.commands.perform(.toggle(value), .shortcut) }
        let now = world.model.configuration
        #expect(now.focusHalo == .everyFocusChange && now.focusEffects.border == .thick)
        #expect(now.focusEffects.dimming == .strong && now.focusEffects.color == .purple)
    }

    /// Runs `press` in the outer run loop, just before the loop runs its blocks. A block that `press` adds then runs
    /// there too. Otherwise it can run while another test turns the loop inside a main-queue job, and the main queue
    /// starts no other job until that turn ends.
    private func pressInOuterRunLoop(_ press: @escaping @MainActor () -> Void) async {
        var innerLoops = 0
        await withCheckedContinuation { pressed in
            let activities: CFRunLoopActivity = [.entry, .exit, .beforeSources]
            let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0) { observer, activity in
                MainActor.assumeIsolated {
                    if activity == .entry { innerLoops += 1 }
                    else if activity == .exit { innerLoops -= 1 }
                    else if innerLoops <= 0 {
                        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
                        press()
                        pressed.resume()
                    }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    @Test(arguments: [AppCommand.action(.saveSetup), .action(.restoreSetup)], [AppCommandSurface.wheel, .shortcut])
    func setupFromTheWheelOrAShortcutAsksFirst(_ command: AppCommand, _ surface: AppCommandSurface) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.runtime.setup.summary = "3 windows, 2 desktops"
        world.runtime.setup.revision = 7
        let target = try world.target(surface), saves = command == .action(.saveSetup)
        world.commands.perform(command, target)
        #expect(world.questions.isEmpty, "The press must return before the question opens")
        try #require(await world.settle { !world.questions.isEmpty })
        let question = world.questions[0]
        #expect(question.contains("3 windows, 2 desktops"))
        #expect(question.contains(saves ? "4 desktops on 2 displays" : "BetterTile opens missing apps"))
        #expect(world.setups.isEmpty, "Cancel started it")
        // The question keeps its caller. The main queue must still bring a second press.
        var questionIsOpen = false, pressArrived = false, secondPress: String?
        world.runtime.ask = { [unowned world] _ in
            world.runtime.setup.revision = 8
            world.runtime.setup.busy = true
            questionIsOpen = true
            DispatchQueue.main.async { [weak world] in
                // A late press would open a question of its own, perhaps after this test.
                guard let world, questionIsOpen else { return }
                pressArrived = true
                world.commands.perform(command, target)
                secondPress = world.model.lastActionFeedback?.detail
            }
            let limit = Date(timeIntervalSinceNow: 5) // real-time: a dialog runs the run loop, not the fake clock
            while !pressArrived, Date() < limit { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) } // real-time: the same run loop
            questionIsOpen = false
            world.runtime.setup.busy = false
            return .alertFirstButtonReturn
        }
        await pressInOuterRunLoop { world.commands.perform(command, target) }
        #expect(await world.settle { !world.setups.isEmpty })
        #expect(pressArrived, "The main queue brought no second press while the question was open")
        #expect(secondPress == WorkspaceRuntime.setupRuns)
        // The answer is for the setup that the question described.
        #expect(world.setups == [(saves ? "save" : "restore") + " 7"])
    }

    /// The controller knows only `LayoutWheelCommand`, so a slot takes this path.
    @Test func aWheelSlotRunsACommandAndExplainsAnUnavailableOne() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        let target = try #require(world.model.captureLayoutWheelTarget())
        let restore = LayoutWheelCommand(AppCommand.action(.restoreSetup))
        #expect(world.model.previewLayoutWheel(restore, for: target) == .unavailable(reason: "Save your setup first."))
        world.runtime.setup.summary = "3 windows"
        #expect(world.model.previewLayoutWheel(restore, for: target) == .ready(placements: []))
        world.model.performLayoutWheel(restore, for: target)
        #expect(await world.settle { world.questions.count == 1 } && world.setups.isEmpty)
        world.answer = .alertFirstButtonReturn
        world.model.performLayoutWheel(restore, for: target)
        #expect(await world.settle { world.setups == ["restore 0"] })
        #expect(world.system.frameWriteCounts.isEmpty)
    }

    // MARK: Travel

    @Test func heldPressesBecomeOneVisit() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        world.keysAreDown = true
        for _ in 0..<2 { world.commands.perform(.action(.nextDesktop), .shortcut) }
        await world.system.advance(by: .milliseconds(500))
        #expect(world.visits.isEmpty, "The keys are still down")
        world.keysAreDown = false
        #expect(await world.settle { !world.visits.isEmpty })
        await world.system.advance(by: .milliseconds(500))
        #expect(world.visits == [world.last])
    }

    @Test func aPressDuringTravelStopsItAndStartsNothing() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        world.commands.perform(.action(.nextDesktop), .shortcut)
        try #require(await world.settle { world.visits == [world.middle] })
        try #require(world.runtime.isTravelling)
        world.commands.perform(.action(.nextDesktop), .shortcut)
        #expect(await world.settle { !world.runtime.isTravelling })
        await world.system.advance(by: .seconds(1))
        #expect(world.visits == [world.middle] && world.commands.travelWait == nil)
        #expect(world.model.lastActionFeedback == nil)
    }

    /// Next Desktop at 0 ms, Command down at 200, Tab at 280, the desktop at 500. Command stays down.
    @Test func commandTabDuringTravelOpensTheSwitcherAtOnce() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        var taps: [CommandTabTap] = []
        world.runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { taps.append($0); return true }, uptime: { 1_100_000_000 })
        }
        world.runtime.chooseShortcut(.command)
        try #require(world.runtime.trigger == .command)
        world.commands.perform(.action(.nextDesktop), .shortcut)
        try #require(await world.settle { world.visits.count == 1 })
        var shownAt: Int?
        for now in stride(from: 0, through: 3_000, by: 20) {
            switch now {
            case 200: world.keysAreDown = true
            case 280:
                world.press()
                _ = taps.last?.consume(.keyDown, flags: .maskCommand, keyCode: 48)
                _ = taps.last?.consume(.keyUp, flags: .maskCommand, keyCode: 48)
            case 500: world.arrive(world.middle)
            default: break
            }
            await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
            if shownAt == nil, world.shown.count > 0 { shownAt = now }
            await world.system.advance(by: .milliseconds(20))
        }
        print("Switcher: \(shownAt.map { "\($0) ms" } ?? "never")")
        // One or two steps later than the 380 ms of a quiet run is still at once.
        #expect(shownAt.map { $0 <= 500 } == true, "\(shownAt.map(String.init) ?? "never")")
        #expect(world.model.lastActionFeedback == nil)
    }

    /// A second shortcut puts its modifier keys down first, which ends the
    /// visit before the shortcut arrives.
    @Test(arguments: [true, false])
    func theModifierKeysOfASecondShortcutKeepTheVisitUntilItArrives(_ arrives: Bool) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.travelByShortcut()
        world.commands.perform(.action(.nextDesktop), .shortcut)
        try #require(await world.settle { world.steps.count == 1 })
        await world.system.advance(by: .milliseconds(200))
        try #require(world.runtime.isTravelling)
        world.counts = .init(down: 1, up: 1, modifiers: 2)
        world.keysAreDown = true
        await world.system.advance(by: .milliseconds(200))
        #expect(world.runtime.isTravelling && world.model.lastActionFeedback == nil)
        if arrives { world.commands.perform(.action(.nextDesktop), .shortcut) }
        #expect(world.commands.travelWait == nil)
        world.keysAreDown = false
        await world.system.advance(by: .seconds(2))
        #expect(world.steps == [world.middle] && !world.runtime.isTravelling)
        // Without the shortcut, the visit failed and says so.
        #expect((world.model.lastActionFeedback == nil) == arrives)
    }

    @Test func theSecondPartOfALongVisitCanBeStoppedToo() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.travelByShortcut()
        world.commands.perform(.desktop(3), .shortcut)
        try #require(await world.settle { world.steps == [world.middle] })
        world.arrive(world.middle)
        await world.system.advance(by: .milliseconds(400))
        try #require(await world.settle { world.steps == [world.middle, world.last] })
        world.counts = .init(down: 1, up: 1, modifiers: 1)
        world.keysAreDown = true
        await world.system.advance(by: .milliseconds(200))
        #expect(world.runtime.isTravelling)
        world.commands.perform(.action(.nextDesktop), .shortcut)
        world.keysAreDown = false
        await world.system.advance(by: .seconds(1))
        #expect(world.steps.count == 2 && world.model.lastActionFeedback == nil)
    }

    /// Desktop 2 settles while the modifier keys are down. Desktop 3 was asked for.
    @Test func aDesktopOnTheWayDoesNotEndTheVisit() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.travelByShortcut()
        world.commands.perform(.desktop(3), .shortcut)
        try #require(await world.settle { world.steps == [world.middle] })
        await world.system.advance(by: .milliseconds(200))
        world.counts = .init(down: 1, up: 1, modifiers: 1)
        world.keysAreDown = true
        await world.system.advance(by: .milliseconds(80))
        world.arrive(world.middle)
        await world.system.advance(by: .milliseconds(400))
        try #require(world.model.workspaceAvailable)
        #expect(world.runtime.isTravelling && world.model.lastActionFeedback == nil)
        world.commands.perform(.action(.nextDesktop), .shortcut)
        world.keysAreDown = false
        await world.system.advance(by: .seconds(1))
        #expect(world.steps == [world.middle] && world.model.lastActionFeedback == nil)
    }

    /// A scroll or one key does not stop a move that macOS began. The desktop
    /// arrives after the input rule ended the visit.
    @Test(arguments: [AppCommandSurface.shortcut, .panel, .desktopBar], [true, false])
    func inputDuringAMoveReportsOnlyADesktopThatDoesNotArrive(_ surface: AppCommandSurface, _ arrives: Bool) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        world.commands.perform(.action(.nextDesktop), try world.target(surface))
        try #require(await world.settle { world.visits.count == 1 })
        await world.system.advance(by: .milliseconds(100))
        world.press()
        for _ in 0..<10 { await world.system.advance(by: .milliseconds(50)) }
        #expect(!world.runtime.isTravelling && world.model.lastActionFeedback == nil)
        if arrives { world.arrive(world.middle) }
        await world.system.advance(by: .seconds(3))
        #expect((world.model.lastActionFeedback == nil) == arrives)
    }

    @Test func anInterruptedVisitThatDoesNotArriveSaysWhy() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        try await world.interruptTravel()
        await world.system.advance(by: .milliseconds(300))
        #expect(world.model.lastActionFeedback == nil)
        world.keysAreDown = false
        // The desktop has 1.5 s from the start of the move.
        await world.system.advance(by: .seconds(2))
        #expect(world.model.lastActionFeedback?.detail == world.runtime.desktopVisitAdvice)
    }

    /// A chosen window's app comes to the front first. macOS reports the new
    /// desktop only after its slide, so a step before that would be a second move.
    @Test(arguments: ["slow slide", "slow app", "stays", "slow app stays"]) func aChosenWindowNeverMeetsAStepDuringItsSlide(_ what: String) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        world.travelByShortcut()
        world.system.onApplicationActivation = { [unowned world] process in
            Task {
                if what.hasPrefix("slow app") {
                    try? await world.model.clock.sleep(for: .milliseconds(700))
                    world.system.frontmostOverride = process
                }
                try? await world.model.clock.sleep(for: .milliseconds(900))
                if !what.hasSuffix("stays") { world.arrive(world.middle) }
            }
        }
        let source = try #require(world.model.observeWorkspace())
        world.runtime.choose(.init(rawValue: "remote-\(world.middle.rawValue)"), from: source)
        try #require(world.system.applicationActivations.count == 1)
        for _ in 0..<11 { await world.system.advance(by: .milliseconds(100)) }
        #expect(world.steps.isEmpty)
        for _ in 0..<11 { await world.system.advance(by: .milliseconds(100)) }
        #expect(world.steps == (what.hasSuffix("stays") ? [world.middle] : []))
    }

    /// The message about a failed visit carries the fix, when there is one.
    @Test(arguments: [true, false]) func aFailedVisitOffersItsFix(_ usesShortcuts: Bool) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        var opened: [URL] = []
        world.runtime.openURL = { opened.append($0); return true }
        world.runtime.readModifiers = { [] }
        world.runtime.readDesktopStepsAreOn = { false }
        world.runtime.setDesktopShortcuts(usesShortcuts)
        // No app has a window on the second desktop.
        var target = CommandTarget.menu
        target.display = world.display.id
        world.commands.perform(.desktop(2), target)
        for _ in 0..<60 where world.model.lastActionFeedback == nil { await world.system.advance(by: .milliseconds(100)) }
        let fix = try #require(world.model.lastActionFeedback?.actions.first)
        #expect(fix.title == (usesShortcuts ? "Keyboard Settings…" : "Turn On"))
        fix.handler()
        #expect(world.runtime.switching.desktopShortcuts)
        #expect(opened == (usesShortcuts ? [SwitchingSettings.keyboardSettingsURL] : []))
        #expect(world.model.lastActionFeedback?.message == (usesShortcuts ? "Turn on two shortcuts" : "Desktop shortcuts on"))
    }

    /// A menu item or a panel button can run while the click is still down.
    @Test(arguments: [AppCommandSurface.panel, .desktopBar, nil])
    func aNormalClickDoesNotWait(_ surface: AppCommandSurface?) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        world.buttonIsDown = true
        var target = try surface.map(world.target) ?? .menu
        target.display = world.display.id
        world.commands.perform(.desktop(2), target)
        #expect(world.commands.travelWait == nil && world.runtime.isTravelling)
        #expect(await world.settle { world.visits == [world.middle] })
    }

    @Test(arguments: ["keys", "mouse button"])
    func keysThatStayDownGiveUpWithAReason(_ held: String) async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        (world.keysAreDown, world.buttonIsDown) = (held == "keys", held != "keys")
        world.commands.perform(.action(.nextDesktop), .shortcut)
        await world.system.advance(by: CommandCenter.releaseLimit + .milliseconds(100))
        #expect(world.commands.travelWait == nil && world.visits.isEmpty)
        #expect(world.model.lastActionFeedback?.detail == "Release the \(held), then try again.")
        (world.keysAreDown, world.buttonIsDown) = (false, false)
        await world.system.advance(by: .seconds(1))
        #expect(world.visits.isEmpty)
    }

    @Test func aDesktopStepActsUnderThePointer() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.runtime.readPointer = { NSPoint(x: 100, y: 100) }
        #expect(world.commands.availability(.action(.nextDesktop), .panel) == .unavailable("This is the last desktop."))
        world.runtime.readPointer = { NSPoint(x: 1500, y: 400) }
        #expect(world.commands.availability(.action(.nextDesktop), .panel) == .available)
        // The displays touch at x = 1000. That point belongs to the right one.
        world.runtime.readPointer = { NSPoint(x: 1000, y: 400) }
        #expect(world.runtime.displayUnderPointer() == world.display.id)
    }

    @Test(arguments: [AppCommandSurface.panel, .shortcut])
    func aModeIsCheckedAndSetOnTheSameDisplay(_ surface: AppCommandSurface) throws {
        let world = try CommandWorld()
        defer { world.close() }
        // The pointer is on one display and the window in use on the other.
        world.runtime.readPointer = { NSPoint(x: 100, y: 100) }
        let target = try world.target(surface), main = world.system.mainDisplay.id
        for mode in [LayoutMode.bento, .manual, .tabbed] {
            world.commands.perform(.mode(mode), target)
            #expect(world.model.activeMode(for: world.display.id) == mode && world.model.activeMode(for: main) == .manual)
            for other in LayoutMode.allCases { #expect(world.commands.isOn(.mode(other), target) == (other == mode)) }
        }
    }

    // MARK: Wheel presets

    // MARK: Reachability

    /// The app has one window here and one there, so only its exact focused
    /// window can bring the other desktop.
    @Test(arguments: [true, false])
    func onlyAnExactFocusedWindowReachesADesktopAndNothingMoves(_ focusedThere: Bool) throws {
        let world = try CommandWorld(windows: 1)
        defer { world.close() }
        world.runtime.setDesktopShortcuts(false)
        let away = world.system.windows[0]
        var sibling = away
        sibling.id = .init(rawValue: "42:1:84")
        world.system.windows.append(sibling)
        world.system.desktopObservation?.windowMembership = [away.id: [world.middle], sibling.id: [world.first]]
        world.system.focusedID = focusedThere ? away.id : sibling.id
        world.system.frontmostOverride = 999
        let reach = world.commands.reachability(.action(.nextDesktop), .panel)
        if focusedThere { #expect(reach == .yes) } else {
            guard case let .no(reason) = reach else { Issue.record("\(reach)"); return }
            #expect(!reason.isEmpty)
        }
        #expect(world.commands.reachability(.desktop(9), .panel) == .no("This display has no Desktop 9."))
        #expect(world.visits.isEmpty && world.system.applicationActivations.isEmpty && world.system.raiseRequests.isEmpty)
        #expect(world.system.frameWriteCounts.isEmpty && world.model.lastActionFeedback == nil)
    }

    /// Without desktop shortcuts, only a window can bring its desktop.
    @Test func anEmptyDesktopNeedsAShortcut() throws {
        let world = try CommandWorld()
        defer { world.close() }
        #expect(world.commands.reachability(.action(.nextDesktop), .panel) == .unknown)
        world.runtime.setDesktopShortcuts(false)
        #expect(world.commands.reachability(.action(.nextDesktop), .panel)
            == .no("Turn on Use desktop shortcuts in Window Switcher settings."))
    }

    // MARK: Menus

    @Test func theDesktopsMenuReadsTheWindowsOnce() throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.runtime.setDesktopShortcuts(false)
        let display = world.display.id
        for number in 5...7 {
            world.system.desktopObservation?.knownSpacesByDisplay[display]?.insert(.init(rawValue: UInt64(number)))
            world.system.desktopObservation?.desktopOrder[display]?.append(.init(rawValue: UInt64(number)))
        }
        // One app has its only window on the second desktop.
        world.system.desktopObservation?.windowMembership[world.system.windows[1].id] = [world.middle]
        world.system.frontmostOverride = world.system.windows[0].processIdentifier
        let start = world.system.completeSweepCount
        let menu = world.commands.desktopsMenu(try world.target(.wheel))
        #expect(world.system.completeSweepCount == start && menu.items[1...5].allSatisfy(\.isEnabled))
        world.menuWork.forEach { $0() }
        #expect(world.system.completeSweepCount == start + 1)
        #expect(menu.items[0...5].map(\.isEnabled) == [false, true, false, false, false, false])
        #expect(menu.items[2...5].allSatisfy { $0.subtitle?.isEmpty == false })
        #expect(world.system.applicationActivations.isEmpty && world.visits.isEmpty)
    }

    @Test func theDesktopsMenuKeepsTheDisplayItListed() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.openAppsOnOtherDesktops()
        world.commands.perform(.action(.desktopsMenu), try world.target(.wheel))
        let menu = try #require(world.menus.first)
        // The user moves to the menu, which can reach over another display.
        world.runtime.readPointer = { NSPoint(x: 100, y: 100) }
        let item = menu.items[1]
        _ = item.target?.perform(item.action, with: item)
        #expect(await world.settle { world.visits == [world.middle] })
    }

}
