// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Testing
@testable import BetterTileApp
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor private final class NoWheel: LayoutWheelPresenting {
    func open(_ presentation: LayoutWheelPresentation) {}
    func update(_ presentation: LayoutWheelPresentation) {}
    func showPlacements(_ placements: [Placement]) {}
    func hidePlacements() {}
    func close() {}
}

@MainActor @Suite(.appTestApplication, .serialized) struct LayoutWheelPresetTests {
    // MARK: The built-in slots

    /// Every slot that a user sees in a built-in preset.
    nonisolated static let builtInSlots: [AppCommand] = {
        var seen = Set<AppCommand>()
        return LayoutWheelPreset.builtIns.flatMap { preset in
            preset.contents.activeRings.flatMap { $0 == .inner ? preset.contents.innerSlots : preset.contents.outerSlots }
        }.compactMap { $0?.appCommand }.filter { seen.insert($0).inserted }
    }()

    /// One display, one window, one desktop and no data of the user, as on a
    /// new Mac: each slot changes something that the user can see.
    @Test(arguments: builtInSlots)
    func everyBuiltInSlotDoesSomethingOnANewMac(_ command: AppCommand) async throws {
        let row = CommandCenterTests.row(command)
        let world = try CommandWorld(mode: row.mode, windows: 1)
        defer { world.close() }
        for file in [world.file, world.kept] { try FileManager.default.removeItem(at: world.root.appendingPathComponent("Saved Layouts/\(file)")) }
        world.model.savedLayoutActions.refresh()
        try #require(world.model.savedLayoutActions.entries.isEmpty)
        world.runtime.bindings = .init(entries: [])
        world.system.availableDisplays = [world.display]
        let only: [DisplayID: [NativeSpaceID]] = [world.display.id: [world.first]]
        world.system.desktopObservation?.desktopOrder = only
        world.system.desktopObservation?.knownSpacesByDisplay = only.mapValues(Set.init)
        world.system.desktopObservation?.currentSpaceByDisplay = [world.display.id: world.first]
        world.model.beginActiveSpaceStabilization()
        try #require(await world.settle { !world.model.isStabilizingSpace })
        try await row.arrange(world)
        let target = try #require(world.model.captureLayoutWheelTarget())
        try #require(target.windowID != nil)
        let slot = LayoutWheelCommand(command)
        let before = row.state(world)
        #expect(world.model.previewLayoutWheel(slot, for: target).isReady, "The slot is not dimmed.")
        world.model.performLayoutWheel(slot, for: target)
        #expect(await world.settle { row.state(world) != before }, "\(command.id) changed nothing. \(world.model.statusMessage ?? "")")
        if let menu = world.menus.first { #expect(menu.items.contains { $0.isEnabled && !$0.isSeparatorItem }) }
    }

    // MARK: Swapping

    /// The wheel closes, the preset is active at once, and the command that follows sees it.
    @Test func aSwapInTheWheelMakesThePresetActive() throws {
        let world = try CommandWorld()
        defer { world.close() }
        world.model.updateConfiguration { $0.layoutWheel.innerSlots[0] = .windowAction(.leftThird); $0.layoutWheel.triggers.mouse = .middleClick }
        let mine = world.model.configuration.layoutWheel
        let presets = try #require(world.model.layoutWheel.presets?())
        #expect(presets.all.count == 3 && presets.active == LayoutWheelPreset.builtIns[0].id)
        world.model.layoutWheel.onPresetChange?(LayoutWheelPreset.builtIns[1].id)
        #expect(world.model.configuration.layoutWheel.innerSlots == LayoutWheelPreset.builtIns[1].contents.innerSlots)
        #expect(world.model.configuration.layoutWheel.triggers == mine.triggers)
        world.commands.perform(.action(.nextPreset), try world.target(.wheel))
        #expect(world.model.commandSettings.settings.active.name == "Layouts & Desktops")
        // The edit is still in its preset.
        #expect(world.model.activateWheelPreset(LayoutWheelPreset.builtIns[0].id) && world.model.configuration.layoutWheel == mine)
    }

    /// The open wheel shows the second preset when Settings changes the presets.
    @Test(arguments: ["choose", "reset"])
    func aChangeUnderASwappedWheelKeepsTheSlotsOfEveryPreset(_ change: String) throws {
        let model = makeOffscreenModel(system: makeManualWindowSystem(drivingPolicyDeadlines: true), layoutWheelFactory: {
            LayoutWheelController(configuration: $0, presenter: NoWheel(), pointerProvider: { .init(x: 500, y: 400) },
                addGlobalMonitor: { _, _ in NSObject() }, addLocalMonitor: { _, _ in NSObject() }, removeMonitor: { _ in },
                keyDownCount: { 0 })
        })
        defer { model.shutdown() }
        model.updateConfiguration {
            $0.layoutWheel.isEnabled = true
            $0.layoutWheel.innerSlots[0] = .windowAction(.leftThird)
        }
        var wanted = LayoutWheelPreset.builtIns.map(\.contents)
        if change == "choose" { wanted[0].innerSlots[0] = .windowAction(.leftThird) }
        let wheel = model.layoutWheel, triggers = model.configuration.layoutWheel.triggers
        let chord = model.configuration.layoutWheel.keyboardModifiers, swap = try #require(triggers.keyboardSwapModifier)
        wheel.resume()
        wheel.handleModifiers(chord)
        wheel.handleActivationDeadline(generation: 1)
        try #require(wheel.isOpen)
        wheel.handleModifiers(chord.union(swap))
        wheel.handleModifiers(chord)
        try #require(wheel.isOpen && model.commandSettings.settings.activePreset == LayoutWheelPreset.builtIns[0].id)

        #expect(change == "reset" ? model.resetLayoutWheel() : model.activateWheelPreset(LayoutWheelPreset.builtIns[2].id))
        #expect(!wheel.isOpen)
        // The save puts the wheel into the active preset.
        model.flushConfiguration()
        let settings = model.commandSettings.settings
        #expect(settings.activePreset == LayoutWheelPreset.builtIns[change == "reset" ? 0 : 2].id)
        #expect(zip(settings.presets, wanted).allSatisfy { $0.contents.hasContents(of: $1) } && settings.presets.count == 3)
    }

    @Test func aFileThatCannotBeSavedTurnsSwappingOff() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{ "version": 2 }"#.utf8).write(to: root.appendingPathComponent("Command Settings.json"))
        let model = makeOffscreenModel(store: .init(fileURL: root.appendingPathComponent("configuration.json")), system: makeManualWindowSystem(drivingPolicyDeadlines: true))
        defer { model.shutdown() }
        #expect(model.commandSettingsProblem != nil && model.layoutWheel.presets?().all.isEmpty == true)
        // The wheel itself can still be edited and reset.
        #expect(model.updateConfiguration { $0.layoutWheel.innerSlots[0] = nil } && model.resetLayoutWheel())
        #expect(model.configuration.layoutWheel == .init())
    }

    @Test func resetKeepsTheUsersPresets() throws {
        let world = try CommandWorld()
        defer { world.close() }
        let model = world.model
        model.updateConfiguration {
            $0.layoutWheel.triggers.mouse = .middleClick
            $0.layoutWheel.appearance.size = .large
        }
        #expect(model.changeWheelPresets { $0.addPreset(named: "Mine") })
        model.updateConfiguration { $0.layoutWheel.innerSlots[3] = .app(.workspace(world.named.id.rawValue)) }
        #expect(model.resetLayoutWheel())
        #expect(model.configuration.layoutWheel == .init())
        let mine = try #require(model.commandSettings.settings.presets.last)
        #expect(mine.name == "Mine" && mine.contents.innerSlots[3] == .app(.workspace(world.named.id.rawValue)))
    }

    // MARK: Opening without a window

    private func focusOnOtherDisplay(_ system: FakeAppWindowSystem) -> DisplaySnapshot {
        let empty = DisplaySnapshot(id: .init(rawValue: "empty"), frame: .init(x: 60_000, y: 0, width: 1000, height: 800),
                                    visibleFrame: .init(x: 60_000, y: 0, width: 1000, height: 770))
        system.availableDisplays.append(empty)
        return empty
    }

    enum Active: String, CaseIterable { case windowCommands, desktopCommands }
    private func use(_ active: Active, _ model: BetterTileModel) {
        model.activateWheelPreset(LayoutWheelPreset.builtIns[active == .windowCommands ? 0 : 2].id)
    }

    enum Pointed: String, CaseIterable {
        case empty, minimized, slowAppElsewhere, noNativeReading
        case ignoredApp, fullScreen
        case window, slowApp, windowWithoutNativeReading, windowAcross, focusedWindowAcross, nothingKnown

        /// Nil: the active preset decides.
        var opensWithoutAWindow: Bool? {
            switch self {
            case .empty, .minimized, .slowAppElsewhere, .noNativeReading: true
            case .ignoredApp, .fullScreen: nil
            case .window, .slowApp, .windowWithoutNativeReading, .windowAcross, .focusedWindowAcross, .nothingKnown: false
            }
        }
    }

    /// The pointer is on another display than the focused window.
    @Test(arguments: Pointed.allCases, Active.allCases)
    func theDesktopUnderThePointerDecidesWhenItIsEmpty(_ state: Pointed, _ active: Active) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let empty = focusOnOtherDisplay(system)
        if state == .focusedWindowAcross { system.windows[0].frame = .init(x: 100, y: 100, width: 60_800, height: 600) }
        let focused = try #require(system.windows.first)
        system.focusedID = focused.id
        var other = focused
        other.id = .init(rawValue: "there")
        other.processIdentifier += 1
        other.bundleIdentifier = "com.example.There"
        other.displayID = state == .windowAcross ? system.mainDisplay.id : empty.id
        other.frame = .init(x: 60_100, y: 100, width: 800, height: 600)
        other.isMinimized = state == .minimized
        if [.minimized, .ignoredApp, .window, .slowApp, .windowWithoutNativeReading, .windowAcross].contains(state) { system.windows.append(other) }
        var native = NativeDesktopObservation(
            currentSpaceByDisplay: [system.mainDisplay.id: .init(rawValue: 1), empty.id: .init(rawValue: 2)],
            knownSpacesByDisplay: [system.mainDisplay.id: [.init(rawValue: 1)], empty.id: [.init(rawValue: 2)]],
            windowMembership: [focused.id: [.init(rawValue: 1)], other.id: [.init(rawValue: state == .windowAcross ? 1 : 2)]])
        if state == .fullScreen { native.fullscreenSpaceIDs = [.init(rawValue: 2)] }
        system.desktopObservation = [.noNativeReading, .windowWithoutNativeReading, .nothingKnown].contains(state) ? nil : native
        if [.slowApp, .slowAppElsewhere].contains(state) { system.unreadVisibleApplicationBundles = ["com.example.Slow"] }
        let model = makeModel(system: system)
        defer { model.shutdown() }
        use(active, model)
        if state == .ignoredApp { model.updateConfiguration { $0.applicationRules.set(.ignoreEverywhere, for: "com.example.There") } }
        if state != .nothingKnown { model.watchdog() }
        try #require(model.observedRuleWindows.isEmpty == (state == .nothingKnown))
        let reads = system.completeSweepCount
        let target = try #require(model.captureLayoutWheelTarget(pointer: .init(x: 60_500, y: 400)))
        #expect(system.completeSweepCount == reads, "Opening reads no windows.")
        if state.opensWithoutAWindow ?? (active == .desktopCommands) {
            #expect(target.windowID == nil && target.displayID == empty.id && target.visibleFrame == empty.visibleFrame)
            let isEmpty = state.opensWithoutAWindow == true
            #expect(target.desktopIsEmpty == isEmpty)
            #expect(model.previewLayoutWheel(.windowAction(.leftHalf), for: target)
                == .unavailable(reason: isEmpty ? "No window on this desktop." : "No eligible focused window."))
        } else {
            #expect(target.windowID == focused.id && target.displayID == system.mainDisplay.id)
        }
        // Over its own display, the focused window stays the target.
        let own = model.captureLayoutWheelTarget(pointer: .init(x: system.mainDisplay.frame.midX, y: system.mainDisplay.frame.midY))
        #expect(own?.windowID == focused.id)
        #expect(system.frameWriteCounts.isEmpty)
    }

    /// No window can be used. An empty desktop always opens; elsewhere a wheel
    /// of window commands stays closed, as before the presets.
    @Test(arguments: ["empty", "ignored app", "full screen", "dialog"], Active.allCases)
    func withoutAUsableWindowTheActivePresetDecides(_ state: String, _ active: Active) throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let display = system.mainDisplay
        system.windows[0].bundleIdentifier = "com.example.There"
        system.focusedID = system.windows[0].id
        var native = NativeDesktopObservation(currentSpaceByDisplay: [display.id: .init(rawValue: 1)],
            knownSpacesByDisplay: [display.id: [.init(rawValue: 1)]], windowMembership: [:])
        switch state {
        case "empty": system.windows = []; system.focusedID = nil
        // Its window can be missing from the list.
        case "full screen": system.windows = []; system.focusedID = nil; native.fullscreenSpaceIDs = [.init(rawValue: 1)]
        case "dialog": system.windows[0].constraints.isMovable = false
        default: break
        }
        system.desktopObservation = native
        let model = makeModel(system: system)
        defer { model.shutdown() }
        use(active, model)
        if state == "ignored app" { model.updateConfiguration { $0.applicationRules.set(.ignoreEverywhere, for: "com.example.There") } }
        model.watchdog()
        let target = model.captureLayoutWheelTarget(pointer: .init(x: display.frame.midX, y: display.frame.midY))
        #expect((target != nil) == (state == "empty" || active == .desktopCommands))
        #expect(target?.windowID == nil && (target?.desktopIsEmpty ?? false) == (state == "empty"))
    }

    // MARK: The display of a command

    /// Every window is on the main display, which follows "Kept" and can undo it.
    /// The pointer is on the other display, whose desktop is empty.
    private func pointerOnAnEmptyDisplay() async throws -> (world: CommandWorld, target: LayoutWheelTarget) {
        let world = try CommandWorld()
        let main = world.system.mainDisplay
        for index in world.system.windows.indices {
            world.system.windows[index].displayID = main.id
            world.system.windows[index].frame = .init(x: 130, y: 130, width: 500, height: 400)
            world.system.desktopObservation?.windowMembership[world.system.windows[index].id] = [.init(rawValue: 1)]
        }
        world.model.watchdog()
        world.model.applySavedLayoutReportingRefusal(world.kept)
        try #require(await world.settle { world.model.savedLayoutApplier?.isBusy == false && world.model.followedSavedLayout(on: main.id) != nil })
        try #require(world.model.savedLayoutApplier?.canUndo(on: main.id) == true)
        try #require(await world.settle { world.model.settlementTasks.isEmpty })
        let target = try #require(world.model.captureLayoutWheelTarget(pointer: .init(x: 1500, y: 400)))
        try #require(target.windowID == nil && target.displayID == world.display.id && target.desktopIsEmpty)
        world.openAppsOnOtherDesktops()
        return (world, target)
    }

    /// What a user would see change on the display of the focused window. A
    /// Saved Layout can bring the window of its app, which "Kept" left alone.
    private func mainDisplay(_ world: CommandWorld, applies: Bool = false) -> String {
        let main = world.system.mainDisplay.id
        if applies {
            return [String(describing: world.system.windows[1].frame), String(describing: world.model.activeMode(for: main)),
                    String(describing: world.model.followedSavedLayout(on: main))].joined(separator: "\n")
        }
        return [String(describing: world.system.windows.map(\.frame)), String(describing: world.model.activeMode(for: main)),
                String(describing: world.model.followedSavedLayout(on: main)),
                String(describing: world.model.savedLayoutApplier?.canUndo(on: main))].joined(separator: "\n")
    }

    private func settled(_ world: CommandWorld) async {
        for _ in 0..<100 { await Task.yield() }
        _ = await world.settle { world.model.savedLayoutApplier?.isBusy == false && world.model.settlementTasks.isEmpty }
    }

    /// Every command of the wheel. The tiles share one route, so the left half stands for all of them.
    nonisolated static let wheelCommands = CommandCenterTests.everything.filter { command in
        if case let .window(action) = command, action.partition != nil, action != .leftHalf { return false }
        return command.exclusion(on: .wheel) == nil
    }

    /// No command of the wheel reaches the display of the focused window.
    @Test(arguments: wheelCommands)
    func everyCommandActsOnTheDesktopUnderThePointer(_ listed: AppCommand) async throws {
        let (world, target) = try await pointerOnAnEmptyDisplay()
        defer { world.close() }
        let command: AppCommand = switch listed {
        case .savedLayout: .savedLayout(file: world.file)
        case .workspace: .workspace(world.named.id.rawValue)
        default: listed
        }
        var now = target
        switch command {
        case .preset, .action(.chooseLayout), .window(.showTabBar):
            world.model.performLayoutWheel(.setMode(.tabbed), for: target)
            try #require(await world.settle { !world.overlays.isEmpty && !world.model.hasPendingTabbedPlacement })
            now = target.with(world.model)
        case .mode(.manual):
            world.model.performLayoutWheel(.setMode(.bento), for: target)
            now = target.with(world.model)
        default: break
        }
        await settled(world)
        let row = CommandCenterTests.row(command)
        let applies = if case .savedLayout = command { true } else { false }
        let before = mainDisplay(world, applies: applies), own = row.state(world)
        world.model.performLayoutWheel(.init(command), for: now)
        await settled(world)
        #expect(mainDisplay(world, applies: applies) == before, "\(command.id) changed the other display.")
        switch command {
        case .savedLayout: #expect(world.model.savedLayoutApplier?.lastRun?.displayID == world.display.id)
        case let .mode(mode): #expect(world.model.activeMode(for: world.display.id) == mode)
        case .desktop, .workspace, .action(.nextDesktop), .action(.nameDesktop), .action(.addDesktop), .action(.chooseLayout),
             .action(.savedLayoutsMenu), .action(.desktopsMenu):
            #expect(await world.settle { row.state(world) != own }, "\(command.id) did nothing. \(world.model.statusMessage ?? "")")
        case .action(.undoApply): #expect(world.model.statusMessage == "There is no Apply to undo on this display.")
        case .action(.stopFollowing): #expect(world.model.statusMessage == "This desktop does not follow a Saved Layout.")
        case .window where command != .window(.showTabBar): #expect(world.model.statusMessage == "No window on this desktop.")
        default: break
        }
    }

    /// The pointer can go to the other display while a menu is open.
    @Test(arguments: ["Writing", "Save Current Layout", "Desktop 2", "Add a Desktop…", "Name This Desktop…"])
    func aMenuOfTheWheelKeepsItsDisplay(_ title: String) async throws {
        let (world, target) = try await pointerOnAnEmptyDisplay()
        defer { world.close() }
        for command in [AppCommand.action(.savedLayoutsMenu), .action(.desktopsMenu)] {
            world.model.performLayoutWheel(.init(command), for: target)
        }
        try #require(world.menus.count == 2)
        world.runtime.readPointer = { NSPoint(x: 500, y: 400) }
        let item = try #require(world.menus.flatMap(\.items).first { $0.title.hasPrefix(title) && $0.isEnabled }, "\(world.menus.flatMap(\.items).map(\.title))")
        let applies = title == "Writing"
        let before = mainDisplay(world, applies: applies), saved = try world.model.savedLayoutActions.files.entries()
        _ = item.target?.perform(item.action)
        await settled(world)
        #expect(mainDisplay(world, applies: applies) == before)
        switch title {
        case "Writing": #expect(world.model.savedLayoutApplier?.lastRun?.displayID == world.display.id)
        case "Desktop 2": #expect(await world.settle { world.visits == [world.middle] })
        case "Add a Desktop…": #expect(world.questions.count == 1)
        case "Name This Desktop…": #expect(world.settings.count == 1)
        default:
            // The other display has the windows.
            #expect(try world.model.savedLayoutActions.files.entries() == saved)
            #expect(world.model.statusMessage?.hasPrefix("There are no windows to save") == true)
        }
    }

    // MARK: Menus

}

private extension LayoutWheelPreviewOutcome {
    var isReady: Bool { if case .ready = self { true } else { false } }
}

private extension LayoutWheelTarget {
    /// The mode can change between two commands of a test, as between two wheels.
    @MainActor func with(_ model: BetterTileModel) -> Self {
        var next = self
        next.layoutMode = model.activeMode(for: displayID)
        return next
    }
}
