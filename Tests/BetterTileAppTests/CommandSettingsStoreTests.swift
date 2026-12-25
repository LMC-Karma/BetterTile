// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication) struct CommandSettingsStoreTests {
    @MainActor private final class Folder {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CommandSettings-" + UUID().uuidString)
        var configuration: URL { root.appendingPathComponent("configuration.json") }
        var commands: URL { root.appendingPathComponent("Command Settings.json") }
        private var models: [BetterTileModel] = []

        init(fixture: String? = nil) throws {
            if let fixture {
                let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Fixtures/CommandSettings/\(fixture)")
                try FileManager.default.copyItem(at: source, to: root)
            } else {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            }
        }
        func launch() -> BetterTileModel {
            let model = makeOffscreenModel(store: .init(fileURL: configuration), system: FakeAppWindowSystem())
            models.append(model)
            return model
        }
        func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }
        func close() {
            models.forEach { $0.shutdown() }
            try? FileManager.default.removeItem(at: root)
        }
        func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() }
    }

    private static func rich(_ configuration: inout BetterTileConfiguration) {
        configuration.layoutWheel.innerSlots[0] = .app(.action(.nextDesktop))
        configuration.layoutWheel.innerSlots[1] = .windowAction(.leftThird)
    }

    @Test func firstLaunchWritesNothingAndTheFirstSaveKeepsTheWheel() throws {
        let folder = try Folder()
        defer { folder.close() }
        var original = BetterTileConfiguration()
        original.layoutWheel.innerSlots[2] = .windowAction(.centerThird)
        original.layoutWheel.style = .grouped
        try ConfigurationStore(fileURL: folder.configuration).save(original)
        let before = folder.bytes(folder.configuration)
        let model = folder.launch()
        #expect(try folder.files() == ["configuration.json"])
        #expect(folder.bytes(folder.configuration) == before)
        #expect(model.commandSettings.settings.presets.map(\.contents) == [original.layoutWheel.normalized()])
        model.updateConfiguration { $0.showMenuBarIcon.toggle() }
        model.flushConfiguration()
        let settings = try CommandSettings.decode(#require(folder.bytes(folder.commands)))
        #expect(settings.active.contents == original.layoutWheel.normalized() && settings.previousMirror == nil)
    }

    /// The fixtures come from `tools/command-settings-fixtures/make.sh` in the
    /// specification folder. It runs the real 0.7.4 Core (commit 2ccef414).
    @Test func theRoundTripThroughVersion074KeepsBothSides() throws {
        let new = try Folder(fixture: "new"), folder = try Folder(fixture: "after-0.7.4")
        defer { new.close(); folder.close() }
        #expect(new.bytes(new.configuration) != folder.bytes(folder.configuration))
        let before = new.launch(), after = folder.launch()
        var expected = before.configuration.layoutWheel
        #expect(expected.innerSlots[0] == .app(.action(.nextDesktop)) && expected.style == .custom)
        // The three edits.
        expected.innerSlots[4] = .windowAction(.center)
        expected.style = .grouped
        #expect(after.configuration.layoutWheel == expected)
        #expect(after.configuration.shortcuts.first { $0.action == .leftHalf }?.shortcut?.keyLabel == "J")
        // Everything that 0.7.4 cannot read.
        let old = before.commandSettings.settings, settings = after.commandSettings.settings
        #expect(settings.presets.count == 3 && settings.activePreset == old.activePreset)
        #expect(Array(settings.presets.dropFirst()) == Array(old.presets.dropFirst()))
        #expect(settings.presets[1].contents.groupedInnerSlots[1] == .app(.action(.addDesktop)))
        #expect(settings.shortcuts == old.shortcuts && settings.shortcuts.count == 2)
        #expect(settings.panelItems == old.panelItems && settings.panelItems.count == 5)
        // The result is saved, and the next launch has nothing to merge.
        after.flushConfiguration()
        let bytes = folder.bytes(folder.commands)
        let third = folder.launch()
        third.flushConfiguration()
        #expect(third.configuration.layoutWheel == expected && folder.bytes(folder.commands) == bytes)
    }

    @Test(arguments: [1, 2, 3])
    func aStopAfterEachWriteLosesNothing(_ write: Int) throws {
        let folder = try Folder(fixture: "new")
        defer { folder.close() }
        let model = folder.launch()
        model.updateConfiguration(Self.rich)
        model.updateConfiguration { $0.menuBarActions = [.center]; $0.layoutWheel.triggers.mouse = .middleClick }
        let wanted = model.configuration
        // The three writes of `persistConfiguration`, stopped after one of them.
        #expect(model.commandSettings.beginSave(wanted, over: .init(fileURL: folder.configuration)).isComplete)
        #expect(model.commandSettings.settings.previousMirror != nil)
        if write > 1 { try ConfigurationStore(fileURL: folder.configuration).save(wanted) }
        if write > 2 { model.commandSettings.finishSave() }
        let again = folder.launch()
        #expect(again.configuration.layoutWheel == wanted.layoutWheel)
        #expect(again.configuration.menuBarActions == [.center])
        #expect(again.commandSettings.settings.presets.count == 3)
        #expect(again.commandSettings.settings.panelItems == [.window(.center), .action(.windowSwitcher), .action(.undoApply)])
        again.flushConfiguration()
        let last = try CommandSettings.decode(#require(folder.bytes(folder.commands)))
        #expect(last.previousMirror == nil)
        #expect(try ConfigurationStore(fileURL: folder.configuration).load().menuBarActions == [.center])
        #expect(folder.launch().configuration.layoutWheel == wanted.layoutWheel)
    }

    @Test(arguments: ["corrupt", "newer", "oversized", "link", "folder"])
    func aFileThatCannotBeReadIsNeverChanged(_ kind: String) throws {
        let folder = try Folder(fixture: "new")
        defer { folder.close() }
        let good = try #require(folder.bytes(folder.commands))
        let elsewhere = folder.root.appendingPathComponent("elsewhere.json")
        try FileManager.default.removeItem(at: folder.commands)
        switch kind {
        case "corrupt": try Data("{ \"version\": 1, broken".utf8).write(to: folder.commands)
        case "newer": try Data(#"{ "version": 2, "future": "keep" }"#.utf8).write(to: folder.commands)
        case "oversized": try (good + Data(repeating: 32, count: CommandSettingsStore.maximumBytes)).write(to: folder.commands)
        case "link":
            try good.write(to: elsewhere)
            try FileManager.default.createSymbolicLink(at: folder.commands, withDestinationURL: elsewhere)
        default: try FileManager.default.createDirectory(at: folder.commands, withIntermediateDirectories: false)
        }
        let bytes = folder.bytes(folder.commands)
        let model = folder.launch()
        let problem = try #require(model.commandSettings.problem)
        #expect(problem.contains(kind == "newer" ? "newer BetterTile" : "could not be read"))
        #expect(problem.contains(kind == "newer" ? "Update BetterTile, or move" : "Fix or move"))
        // The app runs on configuration.json and still saves it.
        #expect(model.configuration.layoutWheel.innerSlots[0] == nil)
        model.updateConfiguration { $0.menuBarActions = [.center]; $0.layoutWheel.innerSlots[3] = .windowAction(.maximize) }
        model.commandSettings.update { $0.shortcuts = [:] }
        model.flushConfiguration()
        model.shutdown()
        #expect(folder.bytes(folder.commands) == bytes)
        #expect(model.commandSettings.problem == problem)
        #expect(try ConfigurationStore(fileURL: folder.configuration).load().menuBarActions == [.center])
        if kind == "link" { #expect(folder.bytes(elsewhere) == good) }
        if kind == "folder" { #expect(try FileManager.default.contentsOfDirectory(atPath: folder.commands.path).isEmpty) }
    }

    @Test func anUnreadableConfigurationChangesNoPreset() throws {
        let folder = try Folder(fixture: "new")
        defer { folder.close() }
        let good = try #require(folder.bytes(folder.configuration)), commands = folder.bytes(folder.commands)
        let broken = Data("{ broken".utf8)
        try broken.write(to: folder.configuration)
        let model = folder.launch()
        #expect(model.configurationLoadError != nil)
        model.updateConfiguration(Self.rich)
        model.commandSettings.update { $0.shortcuts = [:] }
        model.flushConfiguration()
        model.shutdown()
        #expect(folder.bytes(folder.configuration) == broken && folder.bytes(folder.commands) == commands)
        // The user puts the good file back: it equals the mirror, so nothing changes.
        try good.write(to: folder.configuration)
        let again = folder.launch()
        again.flushConfiguration()
        #expect(folder.bytes(folder.configuration) == good && folder.bytes(folder.commands) == commands)
        #expect(again.configuration.layoutWheel.innerSlots[0] == .app(.action(.nextDesktop)))
        // Another file follows the "Neither" row.
        var other = try ConfigurationStore.decode(good)
        other.layoutWheel.innerSlots[7] = .windowAction(.center)
        try ConfigurationStore(fileURL: folder.configuration).save(other)
        let merged = folder.launch()
        #expect(merged.configuration.layoutWheel.innerSlots[7] == .windowAction(.center))
        #expect(merged.configuration.layoutWheel.innerSlots[0] == .app(.action(.nextDesktop)))
    }

    @Test func aMissingConfigurationGetsTheWheelAndPanelBack() throws {
        let folder = try Folder(fixture: "new")
        defer { folder.close() }
        let wheel = folder.launch().configuration.layoutWheel
        let commands = folder.bytes(folder.commands)
        try FileManager.default.removeItem(at: folder.configuration)
        let model = folder.launch()
        #expect(model.configuration.layoutWheel == wheel)
        #expect(model.configuration.menuBarActions == [.leftHalf, .rightHalf, .center])
        model.flushConfiguration()
        #expect(folder.bytes(folder.commands) == commands)
        #expect(try ConfigurationStore(fileURL: folder.configuration).load().menuBarActions == [.leftHalf, .rightHalf, .center])
    }

    // MARK: A save that could not write the presets

    /// This session still knows every preset, so the next save writes the file again.
    @Test(arguments: [false, true])
    func aDeletedFileIsWrittenAgain(_ changesAPreset: Bool) throws {
        let folder = try Folder()
        defer { folder.close() }
        let model = folder.launch()
        _ = try Self.addPreset(model)
        model.updateConfiguration { $0.showMenuBarIcon.toggle() }
        model.flushConfiguration()
        try FileManager.default.removeItem(at: folder.commands)
        if changesAPreset { model.updateConfiguration { $0.layoutWheel.innerSlots[2] = .app(.action(.nextDesktop)) } }
        model.updateConfiguration { $0.showMenuBarIcon.toggle() }
        model.flushConfiguration()
        #expect(model.commandSettings.problem == nil && folder.bytes(folder.commands) != nil)
        let again = folder.launch()
        #expect(again.commandSettings.settings.presets.count == 2)
        #expect(Self.contents(again) == Self.contents(model))
    }

    /// Two presets, and the model uses the first.
    private static func addPreset(_ model: BetterTileModel, slot: Int = 5) throws -> UUID {
        var contents = LayoutWheelConfiguration()
        contents.innerSlots[slot] = .windowAction(.centerThird)
        contents.innerSlots[6] = .app(.action(.nextDesktop))
        let preset = LayoutWheelPreset(name: "Two", icon: "star", contents: contents.normalized())
        var accepted = false
        model.commandSettings.update { accepted = $0.setPresets($0.presets + [preset]) }
        try #require(accepted)
        return preset.id
    }

    /// Triggers, size and style are shared, so a preset is only its slots and layout.
    private static func contents(_ model: BetterTileModel) -> [UUID: LayoutWheelConfiguration] {
        Dictionary(uniqueKeysWithValues: model.commandSettings.settings.presets.map {
            ($0.id, LayoutWheelConfiguration().withContents(of: $0.contents))
        })
    }

    private static func hasDifferentWheels(_ model: BetterTileModel) -> Bool {
        let presets = model.commandSettings.settings.presets
        return Set(presets.map { $0.contents.innerSlots.description }).count == presets.count
    }

    @Test(arguments: ["changed outside", "too large"])
    func aFailedPresetSaveKeepsBothPresetsAndSavesTheRest(_ reason: String) throws {
        let folder = try Folder()
        defer { folder.close() }
        let model = folder.launch()
        let second = try Self.addPreset(model)
        model.updateConfiguration { $0.layoutWheel.innerSlots[0] = .windowAction(.leftThird); $0.menuBarActions = [.center] }
        model.flushConfiguration()
        try #require(model.commandSettings.problem == nil)
        let first = model.commandSettings.settings.activePreset, wanted = Self.contents(model)
        try #require(Self.hasDifferentWheels(model))

        let good = try #require(folder.bytes(folder.commands))
        if reason == "too large" {
            let key = KeyboardShortcut(keyCode: 1, modifiers: [.control, .option, .command], keyLabel: "S")
            model.commandSettings.update { settings in
                for index in 0..<1_000 { settings.shortcuts["future." + String(repeating: "x", count: 250) + "\(index)"] = key }
            }
        } else {
            try (good + Data("\n".utf8)).write(to: folder.commands)
        }
        let onDisk = folder.bytes(folder.commands)
        try #require(model.activateWheelPreset(second))
        let icon = !model.configuration.showMenuBarIcon
        model.updateConfiguration { $0.showMenuBarIcon = icon; $0.menuBarActions = [.maximize]; $0.layoutWheel.triggers.mouse = .middleClick }
        model.flushConfiguration()
        #expect(model.commandSettings.problem?.contains(reason == "too large" ? "too many" : "changed outside BetterTile") == true)
        #expect(folder.bytes(folder.commands) == onDisk)

        let again = folder.launch()
        #expect(again.commandSettings.settings.activePreset == first)
        #expect(Self.contents(again) == wanted)
        #expect(again.configuration.showMenuBarIcon == icon && again.configuration.layoutWheel.triggers.mouse == .middleClick)
        #expect(again.configuration.menuBarActions == [.center])
    }

    @Test func aFailedPresetSaveIsTriedAgain() throws {
        let folder = try Folder()
        defer { folder.close() }
        let model = folder.launch()
        let second = try Self.addPreset(model)
        model.updateConfiguration { $0.layoutWheel.innerSlots[0] = .windowAction(.leftThird) }
        model.flushConfiguration()
        let good = try #require(folder.bytes(folder.commands))
        try (good + Data("\n".utf8)).write(to: folder.commands)
        try #require(model.activateWheelPreset(second))
        model.flushConfiguration()
        try #require(model.commandSettings.problem != nil)
        // The cause is gone. Quitting saves without another change.
        try good.write(to: folder.commands)
        model.flushConfiguration()
        #expect(model.commandSettings.problem == nil)
        let again = folder.launch()
        #expect(again.commandSettings.settings.activePreset == second)
        #expect(again.configuration.layoutWheel == model.configuration.layoutWheel)
        #expect(Self.contents(again) == Self.contents(model))
    }

    /// The strip in Settings shows this text on every page.
    private static let notSaved = "Some Layout Wheel and menu bar panel settings are not saved. "

    /// The merge at launch exists only in memory until both files are written.
    @Test(arguments: ["changed outside", "locked"])
    func anEditOfAnOlderVersionSurvivesAFailedSave(_ reason: String) throws {
        let folder = try Folder()
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder.commands.path)
            folder.close()
        }
        let first = folder.launch()
        first.updateConfiguration { $0.layoutWheel.innerSlots[1] = .app(.action(.nextDesktop)) }
        first.flushConfiguration()
        first.shutdown()
        var older = try ConfigurationStore(fileURL: folder.configuration).load()
        older.layoutWheel.innerSlots[4] = .windowAction(.centerThird)
        older.menuBarActions = [.center]
        try ConfigurationStore(fileURL: folder.configuration).save(older)

        let model = folder.launch()
        try #require(model.configuration.layoutWheel.innerSlots[4] == .windowAction(.centerThird))
        if reason == "locked" { try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: folder.commands.path) } else {
            try (#require(folder.bytes(folder.commands)) + Data("\n".utf8)).write(to: folder.commands)
        }
        let icon = !model.configuration.showMenuBarIcon
        model.updateConfiguration { $0.showMenuBarIcon = icon }
        model.flushConfiguration()
        let problem = try #require(model.commandSettings.problem)
        #expect(problem.hasPrefix(Self.notSaved) && problem.count > Self.notSaved.count)
        #expect(problem.contains("changed outside BetterTile") == (reason == "changed outside"), "\(problem)")
        model.shutdown()

        let again = folder.launch()
        #expect(again.configuration.layoutWheel.innerSlots[4] == .windowAction(.centerThird))
        #expect(again.configuration.layoutWheel.innerSlots[1] == .app(.action(.nextDesktop)))
        #expect(again.configuration.menuBarActions == [.center] && again.configuration.showMenuBarIcon == icon)
        if reason == "locked" {
            try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder.commands.path)
            again.flushConfiguration()
            #expect(again.commandSettings.problem == nil)
            #expect(folder.launch().configuration.layoutWheel == again.configuration.layoutWheel)
        }
    }

    /// 0.7.4 knows no `Command Settings.json`. It writes the wheel it started with.
    @Test func a074ThatRanDuringAPresetChangeChoosesItsPreset() throws {
        let folder = try Folder()
        defer { folder.close() }
        let model = folder.launch()
        let second = try Self.addPreset(model)
        model.updateConfiguration { $0.layoutWheel.innerSlots[0] = .windowAction(.leftThird); $0.layoutWheel.innerSlots[1] = .app(.action(.nextDesktop)) }
        model.flushConfiguration()
        let first = model.commandSettings.settings.activePreset, wanted = Self.contents(model)
        var older = try ConfigurationStore(fileURL: folder.configuration).load()
        try #require(model.activateWheelPreset(second))
        model.flushConfiguration()
        older.layoutWheel.triggers.mouse = .middleClick
        older.showMenuBarIcon.toggle()
        try ConfigurationStore(fileURL: folder.configuration).save(older)

        let again = folder.launch()
        #expect(again.commandSettings.settings.activePreset == first)
        #expect(Self.contents(again) == wanted)
        #expect(again.configuration.layoutWheel.innerSlots[1] == .app(.action(.nextDesktop)))
        #expect(again.configuration.layoutWheel.triggers.mouse == .middleClick)
        again.flushConfiguration()
        let third = folder.launch()
        #expect(third.commandSettings.settings.activePreset == first && Self.contents(third) == wanted)
    }
}
