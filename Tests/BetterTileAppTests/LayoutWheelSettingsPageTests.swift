import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .settingsUI) struct LayoutWheelSettingsPageTests {
    @Test func editingPreservesOtherContentAndNeverMovesWindows() {
        let system = FakeAppWindowSystem()
        let model = makeModel(system: system)
        defer { model.shutdown() }
        var wheel = model.configuration.layoutWheel
        let custom = wheel.innerSlots
        wheel.style = .grouped
        wheel.levelCount = .two
        LayoutWheelEditorSelection.slot(.init(ring: .inner, sector: .top)).assign(.repairBento, in: &wheel)
        var editing = LayoutWheelEditorSelection.group(.right)
        editing.assign(.windowAction(.previousDisplay), in: &wheel)
        editing.addChild(in: &wheel)
        editing.assign(.setMode(.manual), in: &wheel)
        editing.moveChild(by: -1, in: &wheel)
        #expect(editing == .child(.right, 0))
        #expect(wheel.group(at: .right).options == [.setMode(.manual), .windowAction(.previousDisplay)])
        editing.assign(nil, in: &wheel)
        #expect(wheel.group(at: .right).options.count == 2)
        editing.removeChild(in: &wheel)
        #expect(wheel.group(at: .right).options == [.windowAction(.previousDisplay)])
        #expect(wheel.innerSlots == custom)
        #expect(wheel.groupedInnerSlots[0] == .repairBento)
        #expect(wheel.group(at: .top) == .defaults(at: .top))
        model.updateConfiguration { $0.layoutWheel = wheel }
        #expect(system.frameWriteCounts.isEmpty)
    }

    @Test func childLimitAndBoundaryMovesKeepSelectionValid() {
        var wheel = LayoutWheelConfiguration(style: .grouped)
        var editing = LayoutWheelEditorSelection.group(.left)
        editing.addChild(in: &wheel)
        #expect(editing == .group(.left))
        #expect(wheel.group(at: .left).options.count == 6)
        editing = .child(.left, 0)
        let original = wheel
        editing.moveChild(by: -1, in: &wheel)
        #expect(wheel == original)
        for _ in 0..<6 { editing.removeChild(in: &wheel) }
        #expect(wheel.group(at: .left).options.isEmpty)
        #expect(editing == .group(.left))
        editing.removeChild(in: &wheel)
        editing.addChild(in: &wheel)
        #expect(editing == .child(.left, 0))
        #expect(wheel.group(at: .left).options == [nil])
    }

    @Test func pickerIncludesEveryCommandAndSearchesNames() {
        let id = UUID()
        let list = LayoutWheelCommandList(layouts: [("writing.json", "Writing")], desktops: 3, workspaces: [(id, "Mail")])
        let listed = list.sections.flatMap(\.items)
        #expect(Set(listed.map(\.command)).count == listed.count && Set(list.sections.map(\.title)).count == list.sections.count)
        // The whole catalog and the user's own things, and nothing that the wheel cannot run.
        let offered = AppCommand.catalog.filter { $0.exclusion(on: .wheel) == nil }
        #expect(Set(listed.compactMap(\.command.appCommand)) == Set(offered)
            .union([.savedLayout(file: "writing.json"), .desktop(1), .desktop(2), .desktop(3), .workspace(id)]))
        #expect(!listed.contains { $0.command == .setMode(.linked) || $0.label == "Linked" })
        func names(_ query: String) -> [String] { list.matches(query).map(\.item.label) }
        #expect(names("repair") == ["Repair Layout"])
        #expect(names("writing") == ["Writing"] && names("mail") == ["Mail"])
        #expect(names("thirds").contains("Left Third"), "A group name finds its commands.")
        #expect(names("alt tab") == ["Window Switcher"], "Other words find a command.")
        #expect(names("desktop").first == "Desktops" && names("no matching command").isEmpty && names("  ").isEmpty)
        #expect(list.page(of: .app(.workspace(id))) == .desktops && list.page(of: nil) == .windows)
    }

    @Test func resetSlotRestoresTheSlotOfABuiltInPreset() {
        let balanced = LayoutWheelPreset.builtIns[1]
        var wheel = balanced.contents
        let slot = LayoutWheelEditorSelection.slot(.init(ring: .outer, sector: .top))
        slot.assign(nil, in: &wheel)
        #expect(slot.defaultCommand(in: wheel, builtIn: balanced) == .setMode(.tabbed))
        #expect(slot.defaultCommand(in: wheel) == .windowAction(.maximize))
        wheel.style = .grouped
        #expect(LayoutWheelEditorSelection.slot(.init(ring: .inner, sector: .top)).defaultCommand(in: wheel, builtIn: balanced) == .windowAction(.topHalf))
    }

}
