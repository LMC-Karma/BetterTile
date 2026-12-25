import Foundation

/// A named set of Layout Wheel contents that the user can swap to.
///
/// Only the slot contents, the layout (Custom or Grouped) and the levels of
/// `contents` belong to the preset. Triggers, size and style are shared: read
/// them from the active configuration.
public struct LayoutWheelPreset: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// An SF Symbol name.
    public var icon: String
    public var contents: LayoutWheelConfiguration

    public init(id: UUID = UUID(), name: String, icon: String, contents: LayoutWheelConfiguration) {
        self.id = id
        self.name = name
        self.icon = icon
        self.contents = contents
    }
}
