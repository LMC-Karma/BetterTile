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
        #expect(LayoutWheelCommandPicker.commands.contains(nil))
        for action in WindowAction.allCases {
            #expect(LayoutWheelCommandPicker.commands.contains(.windowAction(action)))
        }
        for mode in LayoutMode.allCases { #expect(LayoutWheelCommandPicker.commands.contains(.setMode(mode))) }
        for preset in TabbedPreset.allCases { #expect(LayoutWheelCommandPicker.commands.contains(.chooseLayout(preset))) }
        #expect(LayoutWheelCommandPicker.matches("repair") == [.repairBento])
        #expect(LayoutWheelCommandPicker.matches("no matching command").isEmpty)
    }

}
