import Foundation

/// Why windows move instantly although a motion could play.
public enum WindowMotionInstantReason: Equatable, Sendable {
    /// The Window motion setting is Instant.
    case setting
    /// This build has no Spring motion.
    case springUnavailable
    /// The exact window and desktop checks are switched off.
    case identityChecksDisabled
    /// Reduce Motion is on in the Accessibility display settings.
    case reduceMotion
    /// macOS has not given BetterTile Screen Recording access.
    case screenRecordingNotAllowed
}

/// How the next placement moves its windows.
public enum WindowMotionState: Equatable, Sendable {
    case spring
    case instant(WindowMotionInstantReason)

    public var isSpring: Bool { self == .spring }
}

/// Decides between Spring and Instant motion. It never asks for access:
/// `screenRecordingAllowed` must read the grant without a prompt.
public enum WindowMotionPolicy {
    /// - Parameters:
    ///   - screenRecordingAllowed: Read only when every other condition allows
    ///     Spring, so an Instant setting costs no access check.
    ///   - reducesMotion: Read only when the setting is Spring.
    public static func state(
        mode: WindowMotionMode,
        springAvailable: Bool,
        identityChecksEnabled: @autoclosure () -> Bool = true,
        reducesMotion: @autoclosure () -> Bool,
        screenRecordingAllowed: @autoclosure () -> Bool
    ) -> WindowMotionState {
        guard mode == .spring else { return .instant(.setting) }
        guard springAvailable else { return .instant(.springUnavailable) }
        // Reduce Motion comes first: Screen Recording access would not change
        // the result, so the row must not suggest it.
        if reducesMotion() { return .instant(.reduceMotion) }
        guard identityChecksEnabled() else { return .instant(.identityChecksDisabled) }
        guard screenRecordingAllowed() else { return .instant(.screenRecordingNotAllowed) }
        return .spring
    }
}
