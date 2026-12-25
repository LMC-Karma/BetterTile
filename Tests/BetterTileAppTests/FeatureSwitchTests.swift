// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Reserves no real key.
@MainActor final class NoSwitcherInput: WindowSwitcherInput {
    var reserves = true
    let modifiers: NSEvent.ModifierFlags = [], now = 1.0, uptime = 1.0, timeSinceModifierChange = 1.0
    let repeatDelay = 0.5, repeatInterval = 0.1
    func inputIsQuiet(since: TimeInterval) -> Bool { true }
    func install(_ receive: @escaping @MainActor (UInt32, Bool, TimeInterval) -> Void) -> Bool { true }
    func reserve(key: UInt32, modifiers: UInt32, options: UInt32) -> UInt32? { reserves ? key : nil }
    func unregister(_ id: UInt32) {}
    func removeAll() {}
    func pollModifiers(_ poll: @escaping @MainActor () -> Void) -> () -> Void { {} }
}

@MainActor final class LibraryWatcher: SavedLayoutWatching {
    var starts = 0, stops = 0
    var changed: (@MainActor () -> Void)?
    func start(directory: URL, actionsURL: URL, changed: @escaping @MainActor () -> Void) throws { starts += 1; self.changed = changed }
    func synchronize() throws {}
    func stop() { stops += 1; changed = nil }
}

@MainActor final class FeatureWheelPresenter: LayoutWheelPresenting {
    var isOpen = false
    func open(_ presentation: LayoutWheelPresentation) { isOpen = true }
    func update(_ presentation: LayoutWheelPresentation) {}
    func showPlacements(_ placements: [Placement]) {}
    func hidePlacements() {}
    func close() { isOpen = false }
}

/// The app over fake windows. `launch` starts it again with the same files and preferences.
@MainActor final class FeatureStage {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FeatureStage-" + UUID().uuidString)
    let features = MemoryDefaults(), switching = MemoryDefaults()
    let input = NoSwitcherInput()
    let file: String
    let layout: URL
    let layoutKey = KeyboardShortcut(keyCode: 18, modifiers: [.control, .option], keyLabel: "1")
    private(set) var system = FakeAppWindowSystem()
    private(set) var hotKeys = FakeSavedLayoutHotKeys()
    private(set) var watcher = LibraryWatcher()
    private(set) var wheel = FeatureWheelPresenter()
    /// Reads of the list of installed apps by the current launch. An earlier launch keeps its own count.
    final class Reads { var count = 0, releases = 0 }
    private var reads = Reads()
    var catalogReads: Int { reads.count }
    var catalogReleases: Int { reads.releases }
    /// Keeps each read of the list of installed apps open until `finishCatalogReads`.
    var holdsCatalog = false
    private(set) var openReads: [CheckedContinuation<Void, Never>] = []
    func finishCatalogReads() {
        holdsCatalog = false
        openReads.forEach { $0.resume() }
        openReads = []
    }
    private(set) var model: BetterTileModel!
    private(set) var runtime: WorkspaceRuntime!

    init() throws {
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        layout = try files.create(SavedLayoutValidator.encode(.init(name: "Writing", mode: .manual,
            slots: [.init(id: "one", bundleID: "com.example.Test")],
            windows: [.init(slot: "one", rect: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.6))])))
        file = layout.lastPathComponent
        launch()
        _ = model.setSavedLayoutActions(file, .init(shortcut: layoutKey, showInMenuBar: true, showInWheel: true))
    }

    func launch() {
        runtime?.stop()
        model?.shutdown()
        system = FakeAppWindowSystem()
        hotKeys = FakeSavedLayoutHotKeys()
        watcher = LibraryWatcher()
        wheel = FeatureWheelPresenter()
        reads = Reads()
        let wheel = wheel, input = input, reads = reads
        model = makeOffscreenModel(store: .init(fileURL: root.appendingPathComponent("config.json")), system: system,
            appGroupsStore: AppGroupsStore(directory: root, catalog: { [weak self] in
                reads.count += 1
                if let self, holdsCatalog { await withCheckedContinuation { self.openReads.append($0) } }
                return [.init(bundleIdentifier: "com.example.Test", name: "Test", url: URL(filePath: "/fake/Test.app"))]
            }, releaseCatalog: { reads.releases += 1 }, defaultBrowserURL: { nil }),
            featureDefaults: features, savedLayoutWatcher: watcher, shortcutMonitor: hotKeys.monitor,
            layoutWheelFactory: {
                LayoutWheelController(configuration: $0, presenter: wheel, pointerProvider: { .init(x: 500, y: 400) },
                    addGlobalMonitor: { _, _ in NSObject() }, addLocalMonitor: { _, _ in NSObject() }, removeMonitor: { _ in })
            })
        runtime = WorkspaceRuntime(model: model, defaults: switching,
            store: WorkspaceStore(url: root.appendingPathComponent("Workspaces.json")),
            panels: WorkspacePanels(present: { _ in true },
                                    switcherArea: { _ in NSRect(x: 0, y: 0, width: 900, height: 700) }, observeClicks: { _ in {} }),
            secureInputEnabled: { false })
        runtime.makeOptionShortcut = { WindowSwitcherShortcut(input: input, onEvent: $0) }
        runtime.makeCommandShortcut = { CommandTabShortcut(onEvent: $0, isTrusted: { true }, install: { _ in true }) }
        model.savedLayoutApplier?.observesKeyboard = false
        model.primaryButtonIsPressed = { false }
        model.displayChangeScreenIsLocked = { false }
    }

    func close() {
        runtime.stop()
        model.shutdown()
        try? FileManager.default.removeItem(at: root)
    }

    var states: [AppFeature: Bool] { Dictionary(uniqueKeysWithValues: AppFeature.allCases.map { ($0, model.isOn($0)) }) }
    func turnAll(_ enabled: Bool) {
        for feature in AppFeature.allCases { #expect(model.setFeature(feature, enabled) == nil, "\(feature)") }
    }
}

@MainActor @Suite(.appTestApplication, .serialized) struct FeatureSwitchTests {
    // MARK: Each switch

    /// Off and on, each also after a relaunch. No other feature changes with it.
    @Test(arguments: AppFeature.allCases) func aSwitchHoldsOverARelaunch(_ feature: AppFeature) throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        stage.turnAll(true)
        for enabled in [false, true, false] {
            let others = stage.states.filter { $0.key != feature }
            #expect(stage.model.setFeature(feature, enabled) == nil)
            #expect(stage.model.isOn(feature) == enabled)
            #expect(stage.states.filter { $0.key != feature } == others)
            stage.launch()
            #expect(stage.model.isOn(feature) == enabled, "after a relaunch")
            #expect(stage.states.filter { $0.key != feature } == others, "after a relaunch")
        }
    }

    /// The first launch after an update changes nothing for anyone.
    @Test func aMacWithoutAChoiceKeepsWhatItHad() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        #expect(stage.features.object(forKey: BetterTileModel.savedLayoutsKey) == nil)
        #expect(stage.states == [.dragSnapping: true, .linkedResizing: true, .layoutWheel: true, .focusEffects: true, .savedLayouts: true,
                                 .windowSwitcher: false, .dockWindowPreviews: false, .desktopBar: false])
        #expect(stage.features.object(forKey: BetterTileModel.savedLayoutsKey) == nil, "Reading a switch stores nothing")
    }

    /// A switch is the existing setting: what its own page stores is what the switch shows, and the other way.
    @Test func aSwitchIsTheSettingOfItsOwnPage() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        let model = stage.model!, runtime = stage.runtime!
        let settings: [AppFeature: (read: () -> Bool, write: (Bool) -> Void)] = [
            .dragSnapping: ({ model.configuration.snappingEnabled }, { on in model.updateConfiguration { $0.snappingEnabled = on } }),
            .linkedResizing: ({ model.configuration.linkedResizeEnabled }, { on in model.updateConfiguration { $0.linkedResizeEnabled = on } }),
            .layoutWheel: ({ model.configuration.layoutWheel.isEnabled }, { on in model.updateConfiguration { $0.layoutWheel.isEnabled = on } }),
            .focusEffects: ({ model.configuration.focusEffects.isEnabled }, { on in model.updateConfiguration { $0.focusEffects.isEnabled = on } }),
            .windowSwitcher: ({ runtime.switching.shortcut != .off }, { runtime.chooseShortcut($0 ? .option : .off) }),
            .dockWindowPreviews: ({ runtime.switching.hoverApps }, { runtime.setDockHover($0) }),
            .desktopBar: ({ runtime.switching.dock }, { runtime.setDesktopBarEnabled($0) }),
            .savedLayouts: ({ model.savedLayoutActions.isEnabled }, { model.setSavedLayoutsEnabled($0) }),
        ]
        #expect(settings.count == AppFeature.allCases.count)
        for (feature, setting) in settings {
            for enabled in [false, true, false] {
                setting.write(enabled)
                #expect(model.isOn(feature) == enabled, "\(feature)")
            }
            for enabled in [true, false, true] {
                #expect(model.setFeature(feature, enabled) == nil)
                #expect(setting.read() == enabled, "\(feature)")
            }
        }
    }

    // MARK: Window Switcher

    @Test(arguments: [WorkspaceRuntime.Trigger.option, .command]) func theSwitcherComesBackWithItsLastShortcut(_ last: WorkspaceRuntime.Trigger) throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        // An earlier launch stored the choice.
        stage.switching.set(last.rawValue, forKey: "BetterTileSwitcherShortcut")
        stage.launch()
        #expect(stage.model.setFeature(.windowSwitcher, false) == nil)
        #expect(stage.runtime.switching.shortcut == .off && stage.runtime.trigger == .off)
        stage.launch()
        #expect(!stage.model.isOn(.windowSwitcher))
        #expect(stage.runtime.shortcutWhenTurnedOn == last)
        #expect(stage.model.setFeature(.windowSwitcher, true) == nil)
        #expect(stage.runtime.switching.shortcut == last && stage.runtime.trigger == last)
    }

    // MARK: Focus Effects

    @Test func aRefusedStartSaysWhyAndStaysOff() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        let model = stage.model!
        model.updateConfiguration { $0.keyboardShortcutsEnabled = false }
        #expect(model.setFeature(.windowSwitcher, true) == "BetterTile shortcuts are off. Turn them on in Shortcuts.")
        #expect(!model.isOn(.windowSwitcher))
        #expect(stage.runtime.switching.problem == nil, "The reason is in the row, not a second time on the other page")
        model.updateConfiguration { $0.keyboardShortcutsEnabled = true }
        stage.input.reserves = false
        #expect(model.setFeature(.windowSwitcher, true) != nil)
        #expect(!model.isOn(.windowSwitcher))
        stage.input.reserves = true
        model.hasAccessibilityPermission = false
        stage.system.permission = false
        for feature in [AppFeature.windowSwitcher, .dockWindowPreviews, .desktopBar] {
            #expect(model.setFeature(feature, true)?.isEmpty == false, "\(feature)")
            #expect(!model.isOn(feature))
        }
    }

    // MARK: Off while in use

    @Test func theOpenWheelClosesAndChoosesNothing() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        let wheel = stage.model.layoutWheel
        wheel.start()
        // The app waits for Accessibility access before it listens.
        wheel.resume()
        wheel.handleModifiers([.control, .option, .shift])
        wheel.handleActivationDeadline(generation: 1)
        try #require(wheel.isOpen && stage.wheel.isOpen)
        #expect(stage.model.setFeature(.layoutWheel, false) == nil)
        #expect(!wheel.isOpen && !stage.wheel.isOpen)
        wheel.handleModifiers([])
        #expect(stage.system.frameWriteCounts.isEmpty)
        wheel.handleModifiers([.control, .option, .shift])
        #expect(!wheel.isPendingActivation, "The trigger is free")
    }

    @Test func theOpenSwitcherClosesAndRaisesNothing() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        #expect(stage.model.setFeature(.windowSwitcher, true) == nil)
        for held in [false, true] {
            stage.runtime.beginPicker(held: held)
            try #require(stage.runtime.picker != nil)
            #expect(stage.model.setFeature(.windowSwitcher, false) == nil)
            #expect(stage.runtime.picker == nil && stage.runtime.trigger == .off)
            #expect(stage.system.raiseRequests.isEmpty)
            #expect(stage.model.setFeature(.windowSwitcher, true) == nil)
        }
    }

    @Test(arguments: [AppFeature.dockWindowPreviews, .desktopBar]) func theOpenDrawerCloses(_ feature: AppFeature) async throws {
        let dock = try SimulatedDock(edge: .bottom, bar: .besideDock)
        defer { dock.close() }
        if feature == .desktopBar { try await dock.openDesktopPreview() } else { try await dock.openAppPreview() }
        #expect(dock.fixture.model.setFeature(feature, false) == nil)
        await dock.run(32)
        #expect(!dock.isOpen && dock.runtime.drawerFrame == nil)
        // The pointer still rests on the same target.
        await dock.run(1_000)
        #expect(!dock.isOpen)
    }

    @Test func aSavedLayoutBeingAppliedStopsAndMovesNothing() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let applier = try #require(f.model.savedLayoutApplier)
        applier.observesKeyboard = false
        var release: CheckedContinuation<Void, Never>?
        applier.prepareAppGroups = { await withCheckedContinuation { release = $0 } }
        let frames = f.system.windows.map(\.frame)
        #expect(f.model.applySavedLayoutAction(f.url.lastPathComponent))
        try await waitForSavedLayoutState("The layout did not start.") { release != nil }
        try #require(applier.isBusy)
        #expect(f.model.setFeature(.savedLayouts, false) == nil)
        release?.resume()
        try await waitForSavedLayoutState("The layout did not stop.") { !applier.isBusy }
        #expect(f.system.windows.map(\.frame) == frames && f.system.frameWriteCounts.isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.url.path))
    }

    @Test func anEarlierApplyCanStillBeUndone() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let applier = try #require(f.model.savedLayoutApplier)
        applier.observesKeyboard = false
        let before = f.system.windows[0].frame
        #expect(f.model.applySavedLayoutAction(f.url.lastPathComponent))
        try await waitForSavedLayoutState("The layout did not finish.") { !applier.isBusy }
        try #require(f.system.windows[0].frame != before)
        #expect(f.model.setFeature(.savedLayouts, false) == nil)
        #expect(f.model.undoApplyProblem(on: nil) == nil)
        f.model.undoApply(on: nil)
        try await waitForSavedLayoutState("Undo did not finish.") { !applier.isBusy && f.system.windows[0].frame == before }
        #expect(f.model.undoApplyProblem(on: nil) == BetterTileModel.savedLayoutsOff, "Nothing is left to undo")
    }

    /// The Undo ends first. Then no display follows a layout.
    @Test func turningOffDuringAnUndoLetsItFinish() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let applier = try #require(f.model.savedLayoutApplier), main = f.system.mainDisplay.id
        applier.observesKeyboard = false
        var second = f.system.windows[0]
        second.id = .init(rawValue: "second")
        second.displayID = main
        second.frame = .init(x: 200, y: 200, width: 600, height: 400)
        f.system.windows.append(second)
        f.system.desktopObservation?.windowMembership[second.id] = [.init(rawValue: 1)]
        let followed = try f.files.create(SavedLayoutValidator.encode(.init(name: "Reading", mode: .bento, layout: .slot("one"),
            slots: [.init(id: "one", bundleID: "com.example.Test")], keepForNewWindows: true)))
        f.model.savedLayoutActions.refresh()
        let before = f.system.windows[0].frame
        for display in [main, f.other.id] {
            try #require(f.model.applySavedLayoutAction(followed.lastPathComponent, display: display))
            try await waitForSavedLayoutState("The layout did not finish.") { !applier.isBusy }
            try #require(f.model.followedSavedLayout(on: display) != nil)
        }
        try #require(f.system.windows[0].frame != before)
        f.model.savedLayoutInputCheckpoint = { [model = f.model] in model.setFeature(.savedLayouts, false) == nil }
        f.model.undoApply(on: f.other.id)
        try await waitForSavedLayoutState("Undo did not finish.") { !applier.isBusy && !f.model.savedLayoutsEnabled }
        #expect(f.system.windows[0].frame == before)
        #expect(f.model.undoApplyProblem(on: f.other.id) == BetterTileModel.savedLayoutsOff, "The Undo was refused")
        #expect(f.model.followedSavedLayout(on: main) == nil && f.model.followedSavedLayout(on: f.other.id) == nil)
    }

    // MARK: Saved Layouts at launch

    @Test func savedLayoutsOffStartsNothingAtLaunch() async throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        // With the feature on, a launch does all of it. So the checks below can fail.
        stage.launch()
        try await waitForSavedLayoutState("App Groups did not load.") { stage.catalogReads == 1 }
        #expect(stage.watcher.starts == 1 && stage.model.displayTriggerRuntime != nil)
        #expect(stage.model.savedLayoutActions.entries.map(\.name) == ["Writing"])
        #expect(stage.hotKeys.registered.values.contains(stage.layoutKey.keyCode))

        #expect(stage.model.setFeature(.savedLayouts, false) == nil)
        #expect(stage.watcher.stops == 1 && stage.model.displayTriggerRuntime == nil)
        #expect(stage.model.appGroupsStore.applications.isEmpty && stage.catalogReleases == 1)
        #expect(!stage.hotKeys.registered.values.contains(stage.layoutKey.keyCode))

        stage.launch()
        for _ in 0..<200 { await Task.yield() }
        #expect(stage.watcher.starts == 0)
        #expect(stage.catalogReads == 0)
        #expect(stage.model.displayTriggerRuntime == nil)
        #expect(stage.model.savedLayoutActions.entries.isEmpty && stage.model.savedLayoutActions.knownLibraryFiles == nil)
        #expect(!stage.hotKeys.registered.values.contains(stage.layoutKey.keyCode))
        #expect(stage.model.layoutWheel.savedLayouts.isEmpty)
        // Other work asks the store for a refresh. It stays off.
        stage.model.savedLayoutActions.refresh()
        stage.model.savedLayoutActions.checkForChanges()
        #expect(stage.model.savedLayoutActions.entries.isEmpty)

        #expect(stage.model.setFeature(.savedLayouts, true) == nil)
        try await waitForSavedLayoutState("App Groups did not load again.") { stage.model.appGroupsStore.applications.count == 1 }
        #expect(stage.watcher.starts == 1 && stage.catalogReads == 1 && stage.model.displayTriggerRuntime != nil)
        #expect(stage.model.savedLayoutActions.entries.map(\.name) == ["Writing"])
        #expect(stage.hotKeys.registered.values.contains(stage.layoutKey.keyCode))
    }

    /// Off and on again: the files are the same bytes, and every choice is back.
    @Test func nothingIsDeleted() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        let command = LayoutWheelCommand.app(.savedLayout(file: stage.file))
        stage.model.updateConfiguration { $0.layoutWheel.innerSlots[0] = command }
        #expect(stage.model.setPanelCommands([.savedLayout(file: stage.file), .window(.leftHalf)]) == nil)
        let next = KeyboardShortcut(keyCode: 45, modifiers: [.command, .option], keyLabel: "N")
        #expect(stage.model.setCommandShortcut(.action(.nextPreset), next) == nil)
        stage.launch()
        // The two settings files hold the switches too, so the test compares what the user chose in them.
        func stored() throws -> [String: Data] {
            let files = try #require(FileManager.default.enumerator(at: stage.root, includingPropertiesForKeys: nil))
            return try files.compactMap { $0 as? URL }.filter { !["config.json", "Command Settings.json"].contains($0.lastPathComponent) && $0.pathExtension == "json" }
                .reduce(into: [:]) { $0[$1.lastPathComponent] = try Data(contentsOf: $1) }
        }
        let files = try stored(), wheel = stage.model.configuration.layoutWheel, panel = stage.model.panelCommands
        let shortcuts = stage.model.commandSettings.settings.shortcuts
        try #require(files.count >= 2 && wheel.innerSlots[0] == command)
        stage.turnAll(false)
        stage.launch()
        #expect(try stored() == files)
        #expect(stage.model.configuration.layoutWheel.innerSlots == wheel.innerSlots)
        #expect(stage.model.panelCommands == panel && stage.model.commandSettings.settings.shortcuts == shortcuts)
        #expect(stage.model.savedLayoutActions.store.settings(for: stage.file).shortcut == stage.layoutKey)
        #expect(stage.model.commands.title(.savedLayout(file: stage.file)) == "Writing", "A slot keeps its name")
        stage.turnAll(true)
        #expect(try stored() == files)
        #expect(stage.model.configuration.layoutWheel == wheel)
        #expect(stage.model.savedLayoutActions.store.settings(for: stage.file)
            == .init(shortcut: stage.layoutKey, showInMenuBar: true, showInWheel: true))
    }

    /// The library can change while nothing watches it.
    @Test func changesOnDiskWhileItIsOffArriveWhenItIsOn() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        let actions = stage.model.savedLayoutActions
        let removed = try actions.files.create(SavedLayoutValidator.encode(.init(name: "Reading", mode: .manual,
            slots: [.init(id: "one", bundleID: "com.example.Test")],
            windows: [.init(slot: "one", rect: .init(x: 0.5, y: 0.1, width: 0.4, height: 0.6))])))
        actions.refresh()
        let otherKey = KeyboardShortcut(keyCode: 19, modifiers: [.control, .option], keyLabel: "2")
        try #require(stage.model.setSavedLayoutActions(removed.lastPathComponent, .init(shortcut: otherKey)))
        try #require(actions.entries.map(\.name).sorted() == ["Reading", "Writing"])

        #expect(stage.model.setFeature(.savedLayouts, false) == nil)
        var changed = try SavedLayoutValidator.decode(actions.files.read(stage.layout))
        changed.name = "Writing at home"
        try SavedLayoutValidator.encode(changed).write(to: stage.layout)
        try FileManager.default.removeItem(at: removed)
        actions.checkForChanges()
        #expect(actions.entries.isEmpty && actions.store.values.count == 2, "Off reads and changes nothing")

        #expect(stage.model.setFeature(.savedLayouts, true) == nil)
        #expect(actions.entries.map(\.name) == ["Writing at home"])
        #expect(stage.hotKeys.registered.values.contains(stage.layoutKey.keyCode), "The changed layout keeps its shortcut")
        #expect(!stage.hotKeys.registered.values.contains(otherKey.keyCode))
        #expect(stage.model.commands.title(.savedLayout(file: stage.file)) == "Writing at home")
        #expect(stage.model.commands.availability(.savedLayout(file: stage.file), .panel) != .unavailable(BetterTileModel.savedLayoutsOff))
        #expect(stage.model.commands.availability(.savedLayout(file: removed.lastPathComponent), .panel).reason?.isEmpty == false)
    }

    /// The list of installed apps takes seconds to read. The switch can move again before it is there.
    @Test(arguments: [false, true]) func quickChangesWhileTheAppListLoadsEndInTheLastState(_ endsOn: Bool) async throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        // The launch of the fixture reads too.
        try await waitForSavedLayoutState("App Groups did not load.") { stage.catalogReads == 1 }
        stage.holdsCatalog = true
        stage.launch()
        try await waitForSavedLayoutState("The first read did not start.") { stage.openReads.count == 1 }
        let applier = try #require(stage.model.savedLayoutApplier)
        #expect(applier.isLoadingAppGroups)
        #expect(stage.model.setFeature(.savedLayouts, false) == nil)
        #expect(!applier.isLoadingAppGroups)
        #expect(stage.model.setFeature(.savedLayouts, true) == nil)
        try await waitForSavedLayoutState("The second read did not start.") { stage.openReads.count == 2 }
        #expect(applier.isLoadingAppGroups)
        if !endsOn { #expect(stage.model.setFeature(.savedLayouts, false) == nil) }
        stage.finishCatalogReads()
        if endsOn {
            try await waitForSavedLayoutState("The app list did not arrive.") { !applier.isLoadingAppGroups }
        }
        for _ in 0..<200 { await Task.yield() }
        #expect(!applier.isLoadingAppGroups)
        #expect(stage.model.appGroupsStore.applications.count == (endsOn ? 1 : 0))
        #expect((stage.model.displayTriggerRuntime != nil) == endsOn)
        #expect(stage.watcher.starts - stage.watcher.stops == (endsOn ? 1 : 0))
        #expect(stage.model.savedLayoutActions.entries.count == (endsOn ? 1 : 0))
        #expect(stage.hotKeys.registered.values.contains(stage.layoutKey.keyCode) == endsOn)
    }

    // MARK: Commands of a feature that is off

    nonisolated static let waiting: [(AppFeature, AppCommand, String)] = [
        (.savedLayouts, .savedLayout(file: ""), "Saved Layouts is off."),
        (.savedLayouts, .action(.savedLayoutsMenu), "Saved Layouts is off."),
        (.savedLayouts, .action(.saveCurrentLayout), "Saved Layouts is off."),
        (.savedLayouts, .action(.stopFollowing), "Saved Layouts is off."),
        (.layoutWheel, .action(.nextPreset), "Layout Wheel is off."),
        (.windowSwitcher, .action(.windowSwitcher), "Window Switcher is off."),
    ]

    /// Nil is the right-click menu.
    @Test(arguments: waiting, [AppCommandSurface.panel, .shortcut, .desktopBar, .wheel, nil])
    func aCommandOfAnOffFeatureSaysWhy(_ row: (feature: AppFeature, command: AppCommand, reason: String), on surface: AppCommandSurface?) async throws {
        guard surface.flatMap(row.command.exclusion) == nil else { return }
        let world = try CommandWorld()
        defer { world.close() }
        world.addPreset()
        world.runtime.makeOptionShortcut = { WindowSwitcherShortcut(input: NoSwitcherInput(), onEvent: $0) }
        _ = world.model.setFeature(row.feature, true)
        let command = if case .savedLayout = row.command { AppCommand.savedLayout(file: world.file) } else { row.command }
        let target = try surface.map(world.target) ?? .menu
        #expect(world.commands.availability(command, target) != .unavailable(row.reason))
        #expect(world.model.setFeature(row.feature, false) == nil)
        if surface == nil, row.feature == .windowSwitcher {
            let menu = world.runtime.makeMenu()
            world.runtime.menuNeedsUpdate(menu)
            let item = try #require(menu.items.first { $0.title == "Window Switcher…" })
            #expect(!item.isEnabled && item.subtitle == row.reason)
        }
        #expect(world.commands.availability(command, target) == .unavailable(row.reason))
        // A key that is already pressed gets the reason, not silence.
        let frames = world.system.windows.map(\.frame), shown = world.shown.count, menus = world.menus.count
        world.commands.perform(command, target)
        for _ in 0..<50 { await Task.yield() }
        #expect(world.model.lastActionFeedback?.message.contains(row.reason) == true
                || world.model.lastActionFeedback?.detail?.contains(row.reason) == true
                || world.model.statusMessage == row.reason, "\(String(describing: world.model.lastActionFeedback))")
        #expect(world.system.windows.map(\.frame) == frames && world.shown.count == shown && world.menus.count == menus)
    }

    /// A new Mac has made no choice about the switcher, so its command still opens the list.
    @Test func theSwitcherCommandWorksUntilTheUserTurnsTheSwitcherOff() throws {
        let stage = try FeatureStage()
        defer { stage.close() }
        #expect(!stage.model.isOn(.windowSwitcher))
        #expect(stage.model.commands.availability(.action(.windowSwitcher), .panel) == .available)
        #expect(stage.model.setFeature(.windowSwitcher, true) == nil)
        #expect(stage.model.setFeature(.windowSwitcher, false) == nil)
        #expect(stage.model.commands.availability(.action(.windowSwitcher), .panel) == .unavailable("Window Switcher is off."))
    }

    // MARK: Every feature off

    @Test func windowsStillTileFromThePanelAndShortcuts() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        for feature in AppFeature.allCases { #expect(world.model.setFeature(feature, false) == nil, "\(feature)") }
        #expect(AppFeature.allCases.allSatisfy { !world.model.isOn($0) })
        world.commands.perform(.window(.leftHalf), .panel)
        #expect(await world.settle { world.system.windows[0].frame == .init(x: 1000, y: 0, width: 500, height: 800) })
        let key = try #require(world.model.shortcut(for: .window(.rightHalf)))
        let id = try #require(world.hotKeys.registered.first { $0.value == key.keyCode && GlobalShortcutMonitor.action(forHotKeyID: $0.key) == .rightHalf }?.key)
        world.hotKeys.monitor.handleHotKey(id: id)
        #expect(await world.settle { world.system.windows[0].frame == .init(x: 1500, y: 0, width: 500, height: 800) })
        world.commands.perform(.mode(.tabbed), .panel)
        #expect(await world.settle { world.model.activeMode(for: world.display.id) == .tabbed && world.model.activeTabbedState?.windowIDs.count == 2 })
    }
}
