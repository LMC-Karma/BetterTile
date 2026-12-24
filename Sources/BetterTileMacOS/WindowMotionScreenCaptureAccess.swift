import CoreGraphics

/// Reads whether macOS lets BetterTile capture windows, without a prompt.
///
/// Motion and previews share the grant. The choice to enable previews
/// and their desktop scope stay independent of motion.
@MainActor
public protocol ScreenCaptureAccessReading: AnyObject {
    /// The current grant. It never shows a system prompt, so it is safe to
    /// read at launch, on a snap and from Settings.
    var isGranted: Bool { get }
}

/// The system grant, through public CoreGraphics calls.
@MainActor
public final class SystemScreenCaptureAccess: ScreenCaptureAccessReading {
    public init() {}

    public nonisolated static func preflight() -> Bool { CGPreflightScreenCaptureAccess() }

    public var isGranted: Bool { Self.preflight() }

    /// Asks macOS for access. macOS shows its prompt only the first time;
    /// later calls return the current grant. Call it only after BetterTile has
    /// explained why it asks, from a button the user pressed.
    @discardableResult
    public func request() -> Bool { CGRequestScreenCaptureAccess() }
}
