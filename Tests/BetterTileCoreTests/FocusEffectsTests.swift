import BetterTileCore
import Foundation
import Testing

struct FocusEffectsTests {
    private let usable = BTRect(x: 0, y: 30, width: 1000, height: 700)

    @Test func theMasterSwitchTurnsEverythingOffAndKeepsTheChoices() throws {
        var configuration = BetterTileConfiguration(
            focusHalo: .everyFocusChange,
            focusEffects: FocusEffects(border: .thick, borderStyle: .glow, color: .pink, dimming: .strong, dimsOtherDisplays: false, dimsBriefly: true)
        )
        #expect(configuration.focusEffects.showsBorder && configuration.focusEffects.dims)
        configuration.focusEffects.isEnabled = false
        #expect(configuration.activeFocusHalo == .off && !configuration.focusEffects.isSteady)
        let read = try JSONDecoder().decode(BetterTileConfiguration.self, from: JSONEncoder().encode(configuration))
        #expect(read.focusEffects == configuration.focusEffects)
        #expect(read.focusHalo == .everyFocusChange)
    }

    @Test func anUnknownOrMissingChoiceGetsItsDefaultAndKeepsTheOthers() throws {
        let file = Data(#"{"border":"enormous","color":"green","dimming":"light"}"#.utf8)
        let effects = try JSONDecoder().decode(FocusEffects.self, from: file)
        // A file from an earlier version keeps its steady dimming.
        #expect(effects == FocusEffects(color: .green, dimming: .light) && !effects.dimsBriefly)
        #expect(try JSONDecoder().decode(FocusEffects.self, from: Data("{}".utf8)) == FocusEffects())
    }

    @Test(arguments: [(BTRect, Double)]([
        // In the open, the border is outside.
        (BTRect(x: 100, y: 100, width: 300, height: 300), 0.5),
        // Against an edge or in a corner, it moves inside.
        (BTRect(x: 0, y: 100, width: 300, height: 300), 8),
        (BTRect(x: 0, y: 30, width: 1000, height: 700), 8),
        // A gap of 3 points leaves 5 to cover.
        (BTRect(x: 3, y: 100, width: 300, height: 300), 5),
        // A side that is already off screen does not count.
        (BTRect(x: -200, y: 100, width: 600, height: 300), 0.5),
    ]))
    func theBorderMovesInsideWhereAScreenEdgeWouldHideIt(_ window: BTRect, _ inset: Double) {
        #expect(FocusBorderGeometry.inset(window: window, width: 8, usable: usable) == inset)
    }

}
