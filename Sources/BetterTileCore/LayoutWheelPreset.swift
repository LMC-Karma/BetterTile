import Foundation

/// A named set of Layout Wheel contents that the user can swap to.
///
/// Only the slot contents, the layout (Custom or Grouped) and the levels of
/// `contents` belong to the preset. Triggers, size and style are shared: read
/// them from the active configuration.
public struct LayoutWheelPreset: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var contents: LayoutWheelConfiguration

    public init(id: UUID = UUID(), name: String, contents: LayoutWheelConfiguration) {
        self.id = id
        self.name = name
        self.contents = contents
    }
}

public extension LayoutWheelPreset {
    /// The name of the wheel that a user had before presets.
    static let ownWheelName = "My Wheel"

    /// The presets that BetterTile brings. Their IDs are fixed, so a preset
    /// that the user renamed or edited is still known as this one.
    static let builtIns: [LayoutWheelPreset] = [
        .init(id: UUID(uuidString: "B7E0A3C2-0001-4D57-9A51-5B1E9D3F6A01")!, name: "Windows",
              contents: .init()),
        .init(id: UUID(uuidString: "B7E0A3C2-0002-4D57-9A51-5B1E9D3F6A02")!, name: "Balanced",
              contents: .init(levelCount: .two, innerSlots: slots(
                .window(.maximize), .action(.windowSwitcher), .window(.rightHalf), .action(.desktopsMenu),
                .action(.repairLayout), .action(.savedLayoutsMenu), .window(.leftHalf), .mode(.bento)
              ), outerSlots: slots(
                .mode(.tabbed), .window(.topRightQuarter), .window(.rightTwoThirds), .window(.bottomRightQuarter),
                .mode(.manual), .window(.bottomLeftQuarter), .window(.leftTwoThirds), .window(.topLeftQuarter)
              ))),
        .init(id: UUID(uuidString: "B7E0A3C2-0003-4D57-9A51-5B1E9D3F6A03")!, name: "Layouts & Desktops",
              contents: .init(levelCount: .two, innerSlots: slots(
                .action(.desktopsMenu), .action(.addDesktop), .mode(.bento), .action(.nameDesktop),
                .action(.repairLayout), .action(.savedLayoutsMenu), .mode(.tabbed), .action(.saveCurrentLayout)
              ), outerSlots: slots(
                .toggle(.desktopBar), .action(.windowSwitcher), .window(.rightHalf), .window(.almostMaximize),
                .mode(.manual), .window(.maximize), .window(.leftHalf), .window(.center)
              ))),
    ]

    /// Eight commands, clockwise from the top.
    private static func slots(_ commands: AppCommand...) -> [LayoutWheelCommand?] { commands.map(LayoutWheelCommand.init) }

    /// The preset as BetterTile brings it, or nil for one that the user made.
    static func builtIn(_ id: UUID) -> LayoutWheelPreset? { builtIns.first { $0.id == id } }

    /// What Reset puts into this preset.
    var standardContents: LayoutWheelConfiguration { Self.builtIn(id)?.contents ?? .init() }
}
