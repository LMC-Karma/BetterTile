/// Which Result pills BetterTile shows. The outcome of every action is still
/// recorded for Settings and Copy Diagnostics; this setting changes only what
/// appears on screen.
public enum ResultPillVisibility: String, Codable, CaseIterable, Sendable {
    /// Every pill, as before this setting existed.
    case always
    /// Only pills that report a failure or something that needs attention.
    case problemsOnly
    /// No pills.
    case never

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
