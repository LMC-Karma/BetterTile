// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

@testable import BetterTileCore
import Foundation
import Testing

struct CommandSettingsTests {
    private func configuration(_ wheel: LayoutWheelConfiguration, panel: [WindowAction] = [.leftHalf, .rightHalf]) -> BetterTileConfiguration {
        var value = BetterTileConfiguration()
        value.layoutWheel = wheel
        value.menuBarActions = panel
        return value
    }

    /// What the file holds after `ConfigurationStore.save`, read again.
    private func stored(_ configuration: BetterTileConfiguration) throws -> BetterTileConfiguration {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try ConfigurationStore.decode(encoder.encode(configuration.validated()))
    }

    static func richWheel() -> LayoutWheelConfiguration {
        var wheel = LayoutWheelConfiguration(levelCount: .two)
        wheel.innerSlots[0] = .app(.action(.nextDesktop))
        wheel.outerSlots[1] = .app(.savedLayout(file: "a.json"))
        wheel.groupedInnerSlots[3] = .app(.unknown("future:1"))
        wheel.setGroup(.init(quickAction: .app(.action(.windowSwitcher)),
                             options: [.windowAction(.center), .app(.toggle(.halo)), nil, .windowAction(.restore)]), at: .right)
        return wheel
    }

    @Test func configurationJSONNeverHoldsANewCommand() throws {
        let rich = configuration(Self.richWheel())
        let text = try #require(String(data: JSONEncoder().encode(rich.validated()), encoding: .utf8))
        for word in ["\"app\"", "desktop.next", "savedLayout", "future", "switcher", "switch.halo"] { #expect(!text.contains(word), "\(word)") }
        let read = try stored(rich).layoutWheel
        #expect(read.innerSlots[0] == nil && read.outerSlots[1] == nil && read.groupedInnerSlots[3] == nil)
        // Positions stay, so an edit in an older build can be matched to its slot.
        #expect(read.group(at: .right) == .init(quickAction: nil, options: [.windowAction(.center), nil, nil, .windowAction(.restore)]))
        #expect(read.innerSlots[1] == .windowAction(.topRightQuarter))
    }

    @Test func aCommandThatOlderBuildsKnowKeepsItsOldForm() {
        for command in AppCommand.catalog { #expect(LayoutWheelCommand(command).appCommand == command) }
        var wheel = LayoutWheelConfiguration()
        wheel.innerSlots[0] = .app(.window(.leftHalf))
        wheel.innerSlots[1] = .app(.action(.repairLayout))
        wheel.innerSlots[2] = .app(.mode(.bento))
        wheel.innerSlots[3] = .app(.preset(.grid))
        #expect(Array(wheel.normalized().innerSlots.prefix(4)) == [.windowAction(.leftHalf), .repairBento, .setMode(.bento), .chooseLayout(.grid)])
    }

    @Test func theFileKeepsEveryValue() throws {
        var settings = CommandSettings(configuration(.init()))
        settings.beginSave(configuration(Self.richWheel()))
        settings.shortcuts = ["desktop.next": .init(keyCode: 124, modifiers: [.control, .option], keyLabel: "→"),
                              "future:1": .init(keyCode: 1, modifiers: .command, keyLabel: "S")]
        settings.setPanelItems([.window(.leftHalf), .unknown("future:2"), .window(.rightHalf), .unknown("future:2")])
        #expect(settings.panelItems.count == 3)
        #expect(settings.previousMirror != nil)
        #expect(try CommandSettings.decode(settings.encoded()) == settings)
        #expect(settings.active.contents == Self.richWheel().normalized())
    }

    @Test func aNewerOrBrokenFileIsRefused() throws {
        let good = try CommandSettings(configuration(.init())).encoded()
        let text = try #require(String(data: good, encoding: .utf8))
        #expect(throws: CommandSettings.FileError.newer) { try CommandSettings.decode(Data(#"{"version":2,"other":true}"#.utf8)) }
        for broken in ["", "[]", #"{"version":0}"#, #"{"version":1}"#, String(text.dropLast(9)),
                       text.replacingOccurrences(of: "\"name\" : \"Balanced\"", with: "\"name\" : \"\"")] {
            #expect(broken != text)
            #expect(throws: CommandSettings.FileError.invalid) { try CommandSettings.decode(Data(broken.utf8)) }
        }
    }

    // MARK: Presets

    @Test func aFileFromBeforeTheBuiltInPresetsGetsThem() throws {
        let settings = CommandSettings(configuration(.init()))
        var file = try #require(JSONSerialization.jsonObject(with: settings.encoded()) as? [String: Any])
        #expect(file.removeValue(forKey: "hasBuiltIns") != nil)
        var presets = try #require(file["presets"] as? [[String: Any]])
        presets = [presets[0]]
        presets[0]["name"] = "My Wheel"
        presets[0]["id"] = "00000000-0000-0000-0000-000000000001"
        (file["presets"], file["activePreset"]) = (presets, "00000000-0000-0000-0000-000000000001")
        var old = try CommandSettings.decode(JSONSerialization.data(withJSONObject: file))
        #expect(old.presets.map(\.name) == ["My Wheel"])
        old.addBuiltIns()
        #expect(old.presets == LayoutWheelPreset.builtIns && old.activePreset == LayoutWheelPreset.builtIns[0].id)
    }

    @Test func thePresetListKeepsNamesApartAndOnePresetLeft() throws {
        var settings = CommandSettings(configuration(.init()))
        func change(_ body: (inout CommandSettings) -> Bool) -> Bool { body(&settings) }
        #expect(change { $0.addPreset(named: "  Balanced\n") })
        #expect(settings.active.name == "Balanced 2" && settings.active.contents == .init())
        #expect(!change { $0.addPreset(named: " \n ") })
        #expect(change { $0.duplicatePreset(LayoutWheelPreset.builtIns[1].id) })
        #expect(settings.presets.map(\.name) == ["Windows", "Balanced", "Balanced Copy", "Layouts & Desktops", "Balanced 2"])
        #expect(settings.active.name == "Balanced 2", "A copy of another preset is not chosen.")
        #expect(settings.presets[2].contents == LayoutWheelPreset.builtIns[1].contents)
        #expect(settings.activate(settings.presets[2].id, current: .init()) != nil)
        #expect(change { $0.duplicatePreset($0.activePreset) } && settings.active.name == "Balanced Copy Copy")
        #expect(change { $0.deletePreset($0.activePreset) } && settings.activate(settings.presets[2].id, current: .init()) != nil)
        #expect(change { $0.renamePreset($0.activePreset, to: "Windows") })
        #expect(settings.active.name == "Windows 2")
        #expect(change { $0.renamePreset($0.activePreset, to: "Windows 2") } && settings.active.name == "Windows 2")
        #expect(change { $0.renamePreset($0.activePreset, to: String(repeating: "é", count: 400)) })
        #expect(settings.active.name.utf8.count <= 256)
        #expect(try CommandSettings.decode(settings.encoded()) == settings)
        // Deleting the active preset makes its neighbor active.
        #expect(change { $0.deletePreset($0.activePreset) } && settings.active.name == "Layouts & Desktops")
        while change({ $0.deletePreset($0.activePreset) }) {}
        #expect(settings.presets.count == 1 && settings.activePreset == settings.presets[0].id)
    }

    @Test func aResetTouchesOnlyWhatItSays() throws {
        var settings = CommandSettings(configuration(Self.richWheel()))
        let mine = settings.presets[0]
        func change(_ body: (inout CommandSettings) -> Bool) -> Bool { body(&settings) }
        let balanced = LayoutWheelPreset.builtIns[1]
        var edited = configuration(balanced.contents)
        edited.layoutWheel.innerSlots[0] = nil
        #expect(change { $0.activate(balanced.id, current: .init()) != nil })
        settings.adopt(edited)
        #expect(change { $0.renamePreset(balanced.id, to: "Mine now") })
        #expect(settings.presets[2].contents.innerSlots[0] == nil && settings.presets[2].name == "Mine now")
        #expect(change { $0.activate(mine.id, current: .init()) != nil } && change { $0.resetPreset(balanced.id) })
        #expect(settings.presets[2].contents == LayoutWheelPreset.builtIns[1].contents && settings.presets[2].name == "Mine now")
        #expect(change { $0.deletePreset(LayoutWheelPreset.builtIns[0].id) })
        settings.resetBuiltIns()
        #expect(settings.presets[0] == mine && settings.presets.count == 4)
        #expect(settings.active == LayoutWheelPreset.builtIns[0] && settings.presets.contains(LayoutWheelPreset.builtIns[1]))
        #expect(change { $0.resetPreset(mine.id) })
        #expect(settings.presets[0].contents == .init() && settings.presets[0].name == "My Wheel")
    }

    // MARK: Merge

    /// Settings and `configuration.json` after a complete save of the rich wheel.
    private func saved(panel items: [AppCommand] = [.window(.leftHalf), .action(.windowSwitcher), .window(.rightHalf)]) throws
        -> (CommandSettings, BetterTileConfiguration) {
        let current = configuration(Self.richWheel())
        var settings = CommandSettings(configuration(.init()))
        settings.setPanelItems(items)
        settings.beginSave(current)
        settings.finishSave()
        return (settings, try stored(current))
    }

    @Test func onlyWhatAnOlderBuildEditedIsTaken() throws {
        var (settings, file) = try saved()
        file.layoutWheel.innerSlots[4] = .windowAction(.center)
        file.layoutWheel.innerSlots[5] = nil
        file.layoutWheel.innerSlots[0] = .windowAction(.maximize)
        file.layoutWheel.style = .grouped
        file.layoutWheel.levelCount = .one
        file.layoutWheel.triggers.mouse = .middleClick
        // Remove the first child and add one at the end. The Empty child is the halo switch.
        file.layoutWheel.setGroup(.init(quickAction: nil, options: [nil, nil, .windowAction(.restore), .windowAction(.leftThird)]), at: .right)
        let result2 = settings.merge(&file)
        #expect(result2)
        var expected = Self.richWheel()
        expected.innerSlots[4] = .windowAction(.center)
        expected.innerSlots[5] = nil
        expected.innerSlots[0] = .windowAction(.maximize)
        expected.style = .grouped
        expected.levelCount = .one
        expected.triggers.mouse = .middleClick
        expected.setGroup(.init(quickAction: .app(.action(.windowSwitcher)),
                                options: [.app(.toggle(.halo)), nil, .windowAction(.restore), .windowAction(.leftThird)]), at: .right)
        #expect(file.layoutWheel == expected.normalized())
        #expect(settings.active.contents == file.layoutWheel)
        #expect(settings.panelItems == [.window(.leftHalf), .action(.windowSwitcher), .window(.rightHalf)], "The panel was not edited")
    }

    @Test func thePanelFollowsTheOlderBuildAndKeepsItsCommands() throws {
        var (settings, file) = try saved()
        file.menuBarActions = [.center, .leftHalf]
        let result3 = settings.merge(&file)
        #expect(result3)
        #expect(settings.panelItems == [.window(.center), .window(.leftHalf), .action(.windowSwitcher)])
        #expect(file.menuBarActions == [.center, .leftHalf])
        #expect(file.layoutWheel == Self.richWheel().normalized(), "The wheel was not edited")
    }

    @Test func anInterruptedSaveIsFinishedAlsoWhenAnOlderBuildEditedInBetween() throws {
        var (settings, old) = try saved()
        var next = configuration(Self.richWheel())
        next.layoutWheel.innerSlots[1] = .app(.action(.previousDesktop))
        next.layoutWheel.innerSlots[2] = .windowAction(.leftThird)
        next.layoutWheel.triggers.mouse = .middleClick
        settings.beginSave(next)
        let interrupted = settings
        // The second write did not happen.
        var file = old
        let result4 = settings.merge(&file)
        #expect(result4)
        #expect(file.layoutWheel == next.layoutWheel.normalized())
        // The same, and then an older build changed another slot.
        settings = interrupted
        old.layoutWheel.outerSlots[0] = .windowAction(.center)
        let result5 = settings.merge(&old)
        #expect(result5)
        #expect(old.layoutWheel.innerSlots[1] == .app(.action(.previousDesktop)))
        #expect(old.layoutWheel.innerSlots[2] == .windowAction(.leftThird))
        #expect(old.layoutWheel.outerSlots[0] == .windowAction(.center))
        // The second write happened, and then an older build changed a slot.
        settings = interrupted
        var written = try stored(next)
        written.layoutWheel.outerSlots[0] = .windowAction(.center)
        let result6 = settings.merge(&written)
        #expect(result6)
        #expect(written.layoutWheel.innerSlots[1] == .app(.action(.previousDesktop)))
        #expect(written.layoutWheel.outerSlots[0] == .windowAction(.center))
    }

    // MARK: Presets

    @Test func aPresetSwapKeepsTheSharedSettings() throws {
        var (settings, _) = try saved()
        let first = settings.active
        let result7 = settings.addPreset(named: "Other")
        #expect(result7)
        settings.adopt(configuration(.init(style: .grouped, levelCount: .one)))
        let other = settings.active
        let back = settings.activate(first.id, current: first.contents)
        #expect(back == first.contents)
        var current = first.contents
        current.triggers.mouse = .middleClick
        let activated = settings.activate(other.id, current: current)
        let wheel = try #require(activated)
        #expect(wheel.style == .grouped && wheel.levelCount == .one && wheel.triggers.mouse == .middleClick)
        #expect(settings.presets[0] == first)
        let missing = settings.activate(UUID(), current: current)
        #expect(missing == nil && settings.activePreset == other.id)
    }

}
