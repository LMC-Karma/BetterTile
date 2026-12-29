/// Which Result pills BetterTile shows. The outcome of every action is still
/// recorded for Settings and Copy Diagnostics; this setting changes only what
/// appears on screen. Save and Restore Setup progress is not a result, so this
/// setting does not cover it.
public enum ResultPillVisibility: String, Codable, CaseIterable, Sendable {
    /// Every pill.
    case always
    /// Only pills that report a failure or something that needs attention.
    case problemsOnly
    /// No pills.
    case never

    /// A new configuration, a configuration without a stored choice, and Reset
    /// to Default use this value.
    public static let defaultValue: Self = .problemsOnly

    public var title: String {
        switch self {
        case .always: "Always"
        case .problemsOnly: "Only problems"
        case .never: "Never"
        }
    }

    /// True when a pill shows under this setting.
    /// - Parameter isProblem: The pill reports a failure or a warning, not a success.
    public func shows(isProblem: Bool) -> Bool {
        switch self {
        case .always: true
        case .problemsOnly: isProblem
        case .never: false
        }
    }
}
