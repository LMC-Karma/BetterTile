import Testing
@testable import BetterTileCore

/// The Layout Wheel page shows one toggle button for each chord modifier.
/// These rules decide what a press does.
struct LayoutWheelModifierButtonTests {

    @Test func theLastTwoModifiersStayOn() {
        var triggers = LayoutWheelTriggers(modifiers: [.control, .option])
        #expect(triggers.isLocked(.control) && triggers.isLocked(.option))
        #expect(!triggers.isLocked(.shift))
        triggers.setModifier(.control, enabled: false)
        #expect(triggers.modifiers == [.control, .option])
        triggers.setModifier(.shift, enabled: true)
        #expect(triggers.modifiers == [.control, .option, .shift])
        #expect(!triggers.isLocked(.control))
    }

    @Test func rightControlKeepsTheStoredChordAndLocksNothing() {
        var triggers = LayoutWheelTriggers(keyboard: .rightControl, modifiers: [.option, .command])
        #expect(!triggers.isLocked(.option) && !triggers.isLocked(.command))
        // A press returns to the stored chord and changes nothing else.
        triggers.setModifier(.shift, enabled: true)
        #expect(triggers.keyboard == .modifiers)
        #expect(triggers.modifiers == [.option, .command])
    }

}
