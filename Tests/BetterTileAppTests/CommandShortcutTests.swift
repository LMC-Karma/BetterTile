// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct CommandShortcutTests {
    private let free = KeyboardShortcut(keyCode: 45, modifiers: [.command, .option], keyLabel: "N")
    private let next = AppCommand.action(.nextDesktop)

    /// Reserves no real key.
    private final class NoInput: WindowSwitcherInput {
        let modifiers: NSEvent.ModifierFlags = [], now = 1.0, uptime = 1.0, timeSinceModifierChange = 1.0
        let repeatDelay = 0.5, repeatInterval = 0.1
        func inputIsQuiet(since: TimeInterval) -> Bool { true }
        func install(_ receive: @escaping @MainActor (UInt32, Bool, TimeInterval) -> Void) -> Bool { true }
        func reserve(key: UInt32, modifiers: UInt32, options: UInt32) -> UInt32? { key }
        func unregister(_ id: UInt32) {}
        func removeAll() {}
        func pollModifiers(_ poll: @escaping @MainActor () -> Void) -> () -> Void { {} }
    }

    private func command(_ key: UInt32, _ modifiers: ShortcutModifiers, _ label: String) -> KeyboardShortcut {
        .init(keyCode: key, modifiers: modifiers, keyLabel: label)
    }

    private func runtime(_ f: SavedLayoutActionFixture) -> WorkspaceRuntime {
        let runtime = WorkspaceRuntime(model: f.model, secureInputEnabled: { false })
        runtime.makeOptionShortcut = { WindowSwitcherShortcut(input: NoInput(), onEvent: $0) }
        return runtime
    }

    @Test func aCommandRunsFromItsShortcutAndKeepsItAfterARelaunch() async throws {
        let world = try CommandWorld()
        defer { world.close() }
        #expect(world.model.commandSettings.settings.shortcuts.isEmpty, "New commands ship without a shortcut")
        #expect(world.model.setCommandShortcut(.toggle(.dragSnapping), free) == nil)
        let id = try #require(world.hotKeys.registered.first { $0.value == free.keyCode }?.key)
        let before = world.model.configuration.snappingEnabled
        world.hotKeys.monitor.handleHotKey(id: id)
        #expect(world.model.configuration.snappingEnabled == !before)
        #expect(world.model.lastActionFeedback?.kind == .success)

        world.model.updateConfiguration { $0.keyboardShortcutsEnabled = false }
        #expect(world.hotKeys.registered.isEmpty)
        world.model.updateConfiguration { $0.keyboardShortcutsEnabled = true }
        world.model.shutdown()

        let hotKeys = FakeSavedLayoutHotKeys()
        let relaunched = makeOffscreenModel(store: .init(fileURL: world.root.appendingPathComponent("config.json")),
                                            system: FakeAppWindowSystem(), shortcutMonitor: hotKeys.monitor)
        defer { relaunched.shutdown() }
        #expect(relaunched.commandSettings.settings.shortcuts == ["switch.dragSnapping": free])
        #expect(hotKeys.registered.values.contains(free.keyCode))
        #expect(relaunched.setCommandShortcut(.toggle(.dragSnapping), nil) == nil)
        #expect(!hotKeys.registered.values.contains(free.keyCode))
    }

    @Test func oneCheckCoversEveryOwnerOfAKey() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = runtime(f)
        defer { runtime.stop() }
        let model = f.model, file = f.url.lastPathComponent
        let layoutKey = command(18, [.command, .option], "1")
        try #require(model.setSavedLayoutActions(file, .init(shortcut: layoutKey)))
        model.updateConfiguration {
            $0.layoutWheel.isEnabled = true
            $0.layoutWheel.triggers = LayoutWheelTriggers(modifiers: [.command, .control])
        }
        try #require(model.setCommandShortcut(.action(.openSettings), command(43, [.option, .shift], ",")) == nil)
        runtime.switching.shortcut = .option
        let left = try #require(model.configuration.shortcuts.first { $0.action == .leftHalf }?.shortcut)
        for (key, owner) in [(left, "Left Half"), (layoutKey, "Writing"), (command(40, [.command, .control, .shift], "K"), "Layout Wheel"),
                             (command(43, [.option, .shift], ","), "Open Settings"), (command(48, .option, "Tab"), "Window Switcher"),
                             (command(48, [.option, .shift], "Tab"), "Window Switcher")] {
            let problem = model.setCommandShortcut(next, key)
            #expect(problem?.hasPrefix("Conflicts with") == true && problem?.contains(owner) == true, "\(owner): \(problem ?? "accepted")")
        }
        #expect(model.commandSettings.settings.shortcuts.count == 1)

        // The other owners must not take the keys of a command either.
        runtime.switching.shortcut = .off
        try #require(model.setCommandShortcut(next, command(48, .option, "Tab")) == nil)
        runtime.chooseShortcut(.option)
        #expect(runtime.trigger == .off && runtime.switching.problem?.contains("Next Desktop") == true)
        // A stored choice of the switcher wins. The command gets its keys back when the switcher turns off.
        runtime.switching.shortcut = .option
        model.refreshSavedLayoutActions()
        #expect(!f.hotKeys.registered.values.contains(48))
        runtime.chooseShortcut(.off)
        #expect(f.hotKeys.registered.values.contains(48))
        try #require(model.setCommandShortcut(next, free) == nil)
        #expect(!model.setSavedLayoutActions(file, .init(shortcut: free)))
        #expect(model.savedLayoutActions.message?.contains("Next Desktop") == true)
        let before = model.configuration
        model.updateConfiguration { configuration in
            let index = configuration.shortcuts.firstIndex { $0.action == .leftHalf }!
            configuration.shortcuts[index].shortcut = free
        }
        #expect(model.configuration == before && model.statusMessage == "Conflicts with Next Desktop. Choose another shortcut.")
        #expect(model.commandShortcutProblem(next) == nil)

        runtime.switching.shortcut = .option
        let tab = command(48, .option, "Tab"), leftHalf = AppCommand.window(.leftHalf)
        #expect(model.setShortcut(tab, for: leftHalf) == "Conflicts with Window Switcher. Choose another shortcut.")
        #expect(model.shortcut(for: leftHalf) == left)
        // A clash that is already stored does not block other changes.
        runtime.switching.shortcut = .off
        try #require(model.setShortcut(tab, for: leftHalf) == nil)
        runtime.switching.shortcut = .option
        #expect(model.updateConfiguration { $0.snappingEnabled.toggle() } && model.setShortcut(left, for: leftHalf) == nil)
        // A dead key has no label, which the file of Saved Layouts refuses.
        #expect(model.setShortcut(command(33, [.command, .option], ""), for: .savedLayout(file: file)) != nil)
        // A layout keeps its keys while Saved Layouts is off.
        runtime.chooseShortcut(.off)
        #expect(model.setFeature(.savedLayouts, false) == nil)
        try #require(model.setSavedLayoutActions(file, .init(shortcut: layoutKey)))
        #expect(!model.updateConfiguration { $0.layoutWheel.triggers.modifiers = [.command, .option] })
        #expect(model.layoutWheelRefusal?.contains("Writing") == true)
        try #require(model.setSavedLayoutActions(file, .init(shortcut: command(48, .option, "Tab"))))
        #expect(model.setFeature(.windowSwitcher, true) == "Conflicts with another Saved Layout. Choose another shortcut.")
        #expect(runtime.trigger == .off)
    }

    @Test func onlyTheExactDesktopKeysOfMacOSAreReserved() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        for key in [command(123, .control, "←"), command(124, .control, "→"), command(126, .control, "↑"), command(18, .control, "1")] {
            #expect(f.model.setCommandShortcut(next, key)?.contains("reserved by macOS") == true)
        }
        #expect(f.model.setCommandShortcut(next, command(124, [.control, .shift], "→")) == nil)
        #expect(f.model.setCommandShortcut(next, command(124, [], "→")) != nil)
        // A Saved Layout keeps the number keys it could use before.
        #expect(f.model.setSavedLayoutActions(f.url.lastPathComponent, .init(shortcut: command(18, .control, "1"))))
    }

    /// An older version does not know the command, so it can give the same
    /// keys to a window action. The configuration stays valid.
    @Test func aWindowActionWinsAClashFromAnOlderVersion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        var configuration = BetterTileConfiguration()
        try store.save(configuration)
        let first = makeOffscreenModel(store: store, system: FakeAppWindowSystem(), shortcutMonitor: FakeSavedLayoutHotKeys().monitor)
        try #require(first.setCommandShortcut(next, free) == nil)
        first.shutdown()
        configuration = try store.load()
        let index = try #require(configuration.shortcuts.firstIndex { $0.action == .leftHalf })
        configuration.shortcuts[index].shortcut = free
        try store.save(configuration)

        let hotKeys = FakeSavedLayoutHotKeys()
        let model = makeOffscreenModel(store: store, system: FakeAppWindowSystem(), shortcutMonitor: hotKeys.monitor)
        defer { model.shutdown() }
        #expect(model.commandShortcutProblem(next)?.hasPrefix("Conflicts with Left Half") == true)
        #expect(hotKeys.registered.filter { $0.value == free.keyCode }.keys.map { $0 } == [UInt32(index + 1)])
        #expect(model.commandSettings.settings.shortcuts == ["desktop.next": free], "The command keeps its shortcut")
        model.updateConfiguration { $0.shortcuts[index].shortcut = nil }
        #expect(model.commandShortcutProblem(next) == nil && hotKeys.namedIDs.count == 1)
    }

}
