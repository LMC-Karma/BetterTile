import Foundation

public extension LayoutWheelTriggers {
    /// The modifier that swaps presets while a keyboard trigger holds the wheel open: the first
    /// of Command, Shift, Option and Control that the trigger does not use. Nil when it uses all four.
    var keyboardSwapModifier: ShortcutModifiers? {
        guard keyboard == .modifiers else { return .command }
        let used = normalized().modifiers
        return [.command, .shift, .option, .control].first { !used.contains($0) }
    }

    /// The same while a mouse button holds the wheel open. A plain middle click holds no key, and
    /// on some Macs two presses of Command alone open Type to Siri, so it uses Shift.
    var mouseSwapModifier: ShortcutModifiers { mouse == .middleClick ? .shift : .command }
}

public extension LayoutWheelConfiguration {
    /// This wheel with another preset's slots, layout and levels. Triggers, size and style stay.
    func showing(_ contents: LayoutWheelConfiguration) -> LayoutWheelConfiguration {
        withContents(of: contents)
    }
}

/// The presets of one open wheel, in order. Captured when the wheel opens, so nothing saved
/// during the gesture changes what a swap shows.
public struct LayoutWheelPresetCycle: Equatable, Sendable {
    public let presets: [LayoutWheelPreset]
    private let opened: UUID
    public private(set) var shown: LayoutWheelPreset

    /// Nil when there is nothing to swap to. `configuration` is the wheel that opens. It is the
    /// active preset, so swapping all the way round shows exactly that wheel again.
    public init?(presets: [LayoutWheelPreset], active: UUID, configuration: LayoutWheelConfiguration) {
        guard presets.count > 1, let index = presets.firstIndex(where: { $0.id == active }) else { return nil }
        var presets = presets
        presets[index].contents = configuration
        self.presets = presets
        opened = active
        shown = presets[index]
    }

    /// The preset that the next swap shows.
    public var next: LayoutWheelPreset {
        let index = presets.firstIndex { $0.id == shown.id } ?? 0
        return presets[(index + 1) % presets.count]
    }

    public mutating func swap() { shown = next }

    /// The preset to make active after the wheel closes, or nil when it is the one that opened.
    public var changed: UUID? { shown.id == opened ? nil : shown.id }
}
