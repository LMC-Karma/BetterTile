import Foundation
import Testing
@testable import BetterTileCore

struct LayoutWheelPresetSwapTests {
    private static let one = LayoutWheelLiquidLayout(outerRadius: 84, wellRadius: 32, iconRadii: [58], dropletRadius: 22)
    private static let two = LayoutWheelLiquidLayout(outerRadius: 154, stepRadius: 91, wellRadius: 32,
                                                     iconRadii: [60, 124], dropletRadius: 22)

    // MARK: The modifier

    @Test func theSwapModifierIsTheFirstOneThatTheTriggerDoesNotUse() {
        let expected: [(ShortcutModifiers, ShortcutModifiers?)] = [
            ([.control, .option, .shift], .command), ([.control, .option], .command),
            ([.command, .option], .shift), ([.command, .shift], .option),
            ([.command, .shift, .option], .control), ([.command, .shift, .option, .control], nil),
        ]
        for (chord, swap) in expected {
            #expect(LayoutWheelTriggers(modifiers: chord).keyboardSwapModifier == swap, "\(chord)")
        }
        // The stored chord does not matter while Right Control opens the wheel.
        let right = LayoutWheelTriggers(keyboard: .rightControl, modifiers: [.command, .option])
        #expect(right.keyboardSwapModifier == .command)
        // A plain middle click holds no key, and Command alone can mean something to macOS.
        #expect(LayoutWheelTriggers(modifiers: [.command, .option], mouse: .middleClick).mouseSwapModifier == .shift)
        #expect(LayoutWheelTriggers(modifiers: [.command, .option], mouse: .optionMiddleClick).mouseSwapModifier == .command)
    }

    // MARK: Contents

    @Test func aPresetGivesOnlySlotsLayoutAndLevels() {
        let appearance = LayoutWheelAppearance(size: .large)
        let shared = LayoutWheelConfiguration(appearance: appearance,
                                              triggers: .init(keyboard: .rightControl, mouse: .middleClick))
        let left = LayoutWheelCommand.windowAction(.leftHalf), right = LayoutWheelCommand.windowAction(.rightHalf)
        var contents = LayoutWheelConfiguration(style: .grouped, isEnabled: false, levelCount: .two, scale: 0.8,
                                                triggers: .init(modifiers: .command))
        contents.innerSlots = Array(repeating: left, count: 8)
        contents.outerSlots = Array(repeating: right, count: 8)
        contents.groupedInnerSlots = Array(repeating: right, count: 8)
        contents.groupOverrides = [2: LayoutWheelGroupContents(quickAction: left, options: [right])]
        let shown = shared.showing(contents)
        #expect(shown.style == .grouped && shown.levelCount == .two)
        #expect(shown.innerSlots == contents.innerSlots && shown.outerSlots == contents.outerSlots)
        #expect(shown.groupOverrides == contents.groupOverrides && shown.groupedInnerSlots == contents.groupedInnerSlots)
        #expect(shown.triggers == shared.triggers && shown.appearance == appearance && shown.isEnabled)
    }

    // MARK: The order

    @Test func aSwapGoesThroughThePresetsInOrder() throws {
        let presets = ["A", "B", "C"].map { LayoutWheelPreset(name: $0, contents: .init()) }
        let opening = LayoutWheelConfiguration(levelCount: .two)
        var cycle = try #require(LayoutWheelPresetCycle(presets: presets, active: presets[1].id, configuration: opening))
        // The wheel that opens is the active preset, also when its saved copy is older.
        #expect(cycle.shown.name == "B" && cycle.shown.contents == opening && cycle.changed == nil)
        cycle.swap()
        #expect(cycle.shown.name == "C" && cycle.changed == presets[2].id)
        cycle.swap()
        #expect(cycle.shown.name == "A" && cycle.changed == presets[0].id)
        cycle.swap()
        #expect(cycle.shown.contents == opening && cycle.changed == nil)
    }

    @Test func thereIsNoCycleWithoutAnotherPreset() {
        let preset = LayoutWheelPreset(name: "A", contents: .init())
        let other = LayoutWheelPreset(name: "B", contents: .init())
        #expect(LayoutWheelPresetCycle(presets: [], active: preset.id, configuration: .init()) == nil)
        #expect(LayoutWheelPresetCycle(presets: [preset], active: preset.id, configuration: .init()) == nil)
        #expect(LayoutWheelPresetCycle(presets: [preset, other], active: UUID(), configuration: .init()) == nil)
    }

    // MARK: The motion

    private func opened(_ layout: LayoutWheelLiquidLayout, reduceMotion: Bool = false) -> LayoutWheelLiquid {
        var model = LayoutWheelLiquid(layout: layout, reduceMotion: reduceMotion)
        model.open()
        for _ in 0..<240 { model.advance(1 / 120) }
        return model
    }

    private func radius(_ model: LayoutWheelLiquid) -> Double {
        let samples = 64
        return (0..<samples).map { model.outer.radius(at: Double($0) / Double(samples) * 2 * .pi) }
            .reduce(0, +) / Double(samples)
    }

    /// Where an icon is, as the presenter draws it.
    private func icons(_ model: LayoutWheelLiquid) -> [BTPoint] {
        (0..<model.layout.ringCount).flatMap { ring in
            (0..<model.layout.slotCount).map { slot in
                let angle = model.layout.slotAngle(slot) + model.contentTurn, offset = model.iconOffset(ring: ring, slot: slot)
                return BTPoint(x: cos(angle) * model.layout.iconRadii[ring] + offset.x + model.drift.x,
                               y: sin(angle) * model.layout.iconRadii[ring] + offset.y + model.drift.y)
            }
        }
    }

    /// The next swap can come at any moment of the last one.
    @Test func swapsInQuickSuccessionEndAtRest() {
        for frames in [0, 1, 2, 4, 8, 14, 22, 30] {
            var model = opened(Self.two)
            for layout in [Self.one, Self.two, Self.one] {
                _ = model.change(to: layout)
                for _ in 0..<frames { model.advance(1 / 60) }
            }
            for _ in 0..<60 { model.advance(1 / 60) }
            #expect(model.isAtRest && model.bodyOpacity == 1 && abs(radius(model) - Self.one.outerRadius) < 0.5)
        }
    }

    @Test func reduceMotionOnlyFades() {
        var model = opened(Self.one, reduceMotion: true)
        _ = model.change(to: Self.two, offset: BTPoint(x: 20, y: 0))
        #expect(model.drift == BTPoint(x: 0, y: 0))
        var elapsed = 0.0
        while !model.isAtRest, elapsed < 1 {
            #expect(model.contentTurn == 0 && model.contentSize == 1 && model.outgoingTurn == 0 && model.outgoingSize == 1)
            model.advance(1 / 60); elapsed += 1 / 60
        }
        #expect(model.isAtRest && elapsed < 0.2 && model.contentOpacity == 1)
    }

    @Test(arguments: [true, false]) func aSwapDropsTheSelectionAndTheFan(sameSize: Bool) throws {
        var model = opened(Self.two)
        let angle = Self.two.slotAngle(0)
        let options = [-0.45, 0, 0.45].map { BTPoint(x: cos(angle + $0) * 197, y: sin(angle + $0) * 197) }
        model.update(.init(pointer: BTPoint(x: cos(angle) * 124, y: sin(angle) * 124), focus: .init(ring: 1, slot: 0),
                           fan: .init(parentSlot: 0, options: options, aimedOption: nil)))
        for _ in 0..<60 { model.advance(1 / 120) }
        #expect(!model.droplets.isEmpty)
        let old = model.change(to: sameSize ? Self.two : Self.one)
        // The bubbles leave with the wheel that they belong to.
        #expect((old == nil) == sameSize && model.droplets.isEmpty != sameSize)
        #expect((old ?? model).droplets.allSatisfy { $0.isRetracting } && old?.input ?? .init() == .init())
        #expect(model.droplets.allSatisfy { $0.isOutgoing })
        #expect(model.magnet(ring: 0, slot: 0) == 0)
        for _ in 0..<360 { model.advance(1 / 120) }
        #expect(model.droplets.isEmpty && model.isAtRest)
    }

}
