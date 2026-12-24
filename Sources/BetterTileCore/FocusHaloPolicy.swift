/// When the Focus halo plays. The halo is a short, soft glow around the
/// focused window. It never changes focus or moves a window.
public enum FocusHaloMode: String, Codable, CaseIterable, Sendable {
    /// Never.
    case off
    /// After a BetterTile action focused or moved a window.
    case afterActions
    /// After BetterTile actions, and after every other change of the focused
    /// window, such as a mouse click, Command-Tab or the Dock.
    case everyFocusChange

    public var title: String {
        switch self {
        case .off: "Off"
        case .afterActions: "After BetterTile actions"
        case .everyFocusChange: "Every focus change"
        }
    }

    /// True when a halo with this reason plays under this setting.
    public func shows(_ reason: FocusHaloReason) -> Bool {
        switch self {
        case .off: false
        case .afterActions: reason.isBetterTileAction
        case .everyFocusChange: true
        }
    }
}

/// Why a window can receive a Focus halo.
public enum FocusHaloReason: String, CaseIterable, Sendable {
    /// A BetterTile keyboard shortcut focused or moved the window.
    case keyboardShortcut
    /// A Layout Wheel command focused or moved the window.
    case layoutWheel
    /// The menu, a status item, a title-bar double click or Saved Layout
    /// Apply moved the window.
    case command
    /// BetterTile confirmed a window chosen in its switcher or Dock panels.
    case windowSwitcher
    /// Focus moved without a BetterTile action: a mouse click, Command-Tab
    /// or the Dock.
    case focusChange

    public var isBetterTileAction: Bool { self != .focusChange }
}

/// Decides which focus changes and BetterTile actions play a Focus halo.
///
/// The policy holds no timer and reads no clock. Each call passes the current
/// instant, the natively focused window and whether a window gesture (a drag
/// or a resize) is in progress. A halo plays only on a window with native
/// focus:
///
/// - `confirmed` plays at once. Its caller already confirmed focus.
/// - `request` plays at once when the window has focus. Otherwise it waits
///   for the focus change that confirms it, for at most `focusWait`.
/// - An action opened with `actionBegan` plays on its window, or on the
///   focused window, when it reports success through `actionFinished`.
///
/// A focus change during a window gesture is held until the gesture ends. It
/// plays then only when the window did not move or resize, so a click on a
/// title bar plays and a drag does not. A focus change that names the window
/// that already had focus plays no halo.
public struct FocusHaloPolicy: Sendable {
    public typealias Instant = ContinuousClock.Instant

    public enum Decision: Equatable, Sendable {
        case none
        case show(WindowID, FocusHaloReason)
    }

    /// How long a keyboard shortcut or a Layout Wheel command waits for its
    /// result. A result after this time plays no halo.
    public static let actionWindow: Duration = .seconds(2)
    /// How long a requested halo waits for native focus on its window.
    public static let focusWait: Duration = .seconds(3)
    /// How long a focus change from a mouse press waits for the release.
    public static let pressHold: Duration = .seconds(1)
    /// A larger change of position or size between press and release is a
    /// drag or a resize, in points.
    public static let movementTolerance = 1.0

    public var mode: FocusHaloMode {
        didSet {
            guard mode == .off else { return }
            action = nil
            pending = nil
            held = nil
        }
    }

    /// The window of the latest confirmed focus change or halo.
    public private(set) var lastFocusedWindowID: WindowID?

    private struct Action: Sendable {
        var reason: FocusHaloReason
        var windowID: WindowID?
        var deadline: Instant
    }

    private struct Pending: Sendable {
        var windowID: WindowID
        var reason: FocusHaloReason
        var deadline: Instant
    }

    private struct Held: Sendable {
        var windowID: WindowID
        var reason: FocusHaloReason
        var frame: BTRect?
        var deadline: Instant
    }

    private var action: Action?
    private var pending: Pending?
    private var held: Held?

    public init(mode: FocusHaloMode = .afterActions) {
        self.mode = mode
    }

    /// Ignore late focus for a window that closed or was minimized.
    /// A peer disappearing does not retire the focused window's request.
    public mutating func windowBecameUnavailable(_ id: WindowID) {
        if action?.windowID == id { action = nil }
        if pending?.windowID == id { pending = nil }
        if held?.windowID == id { held = nil }
        if lastFocusedWindowID == id { lastFocusedWindowID = nil }
    }

    /// True while an action waits for its result. The caller reads the
    /// focused window only then.
    public func awaitsActionResult(now: Instant) -> Bool {
        openActionReason(now: now) != nil
    }

    /// The reason of the action that waits for its result, if any.
    public func openActionReason(now: Instant) -> FocusHaloReason? {
        guard mode != .off, let action, now < action.deadline else { return nil }
        return action.reason
    }

    /// True when the caller must report focus changes: always under Every
    /// focus change, otherwise only while a requested halo waits for focus.
    /// Under Off and with nothing waiting, the caller skips the focus read.
    public func wantsFocusChanges(now: Instant) -> Bool {
        switch mode {
        case .off: false
        case .everyFocusChange: true
        case .afterActions: pending.map { now < $0.deadline } ?? false
        }
    }

    /// True while a focus change waits for the end of a window gesture.
    public var holdsFocusChange: Bool { held != nil }

    /// A keyboard shortcut or a Layout Wheel command started. Its result
    /// arrives through `actionFinished`.
    /// - Parameter windowID: The window the action acts on, when the caller
    ///   knows it. Nil means the window that has focus when it finishes.
    public mutating func actionBegan(_ reason: FocusHaloReason, windowID: WindowID? = nil, now: Instant) {
        guard mode.shows(reason), reason.isBetterTileAction else { return }
        action = Action(reason: reason, windowID: windowID, deadline: now.advanced(by: Self.actionWindow))
        pending = nil
    }

    /// The action that `actionBegan` opened reported its result. Each action
    /// plays at most one halo.
    /// - Parameter focusedWindowID: The window with native focus now.
    public mutating func actionFinished(
        succeeded: Bool, focusedWindowID: WindowID?, isDragging: Bool, now: Instant
    ) -> Decision {
        guard let action else { return .none }
        self.action = nil
        guard succeeded, now < action.deadline, let target = action.windowID ?? focusedWindowID else { return .none }
        return request(target, reason: action.reason, focusedWindowID: focusedWindowID, isDragging: isDragging, now: now)
    }

    /// BetterTile focused or moved `windowID`. The halo plays now when the
    /// window has native focus, and otherwise when a focus change confirms it.
    /// A request ends the open action, so the action plays no second halo.
    public mutating func request(
        _ windowID: WindowID, reason: FocusHaloReason, focusedWindowID: WindowID?, isDragging: Bool, now: Instant
    ) -> Decision {
        action = nil
        guard mode.shows(reason), reason.isBetterTileAction else { return .none }
        guard focusedWindowID == windowID else {
            pending = Pending(windowID: windowID, reason: reason, deadline: now.advanced(by: Self.focusWait))
            return .none
        }
        return confirmed(windowID, reason: reason, isDragging: isDragging)
    }

    /// The caller confirmed native focus on `windowID` after a BetterTile
    /// action. A repeat for the same window returns the same decision; the
    /// presenter keeps a halo that already plays on that window.
    public mutating func confirmed(_ windowID: WindowID, reason: FocusHaloReason, isDragging: Bool) -> Decision {
        guard mode.shows(reason) else { return .none }
        action = nil
        if pending?.windowID == windowID { pending = nil }
        lastFocusedWindowID = windowID
        return isDragging ? .none : .show(windowID, reason)
    }

    /// Native focus is confirmed on `windowID`.
    /// - Parameter frame: The window's frame now. A held focus change
    ///   compares it with the frame at the gesture's end.
    public mutating func focusChanged(
        to windowID: WindowID, frame: BTRect? = nil, isDragging: Bool, now: Instant
    ) -> Decision {
        let previous = lastFocusedWindowID
        lastFocusedWindowID = windowID
        if let waiting = pending, now >= waiting.deadline { pending = nil }
        let reason: FocusHaloReason
        if let waiting = pending, waiting.windowID == windowID {
            pending = nil
            reason = waiting.reason
        } else if mode.shows(.focusChange), windowID != previous {
            reason = .focusChange
        } else {
            return .none
        }
        guard !isDragging else {
            held = Held(windowID: windowID, reason: reason, frame: frame, deadline: now.advanced(by: Self.pressHold))
            return .none
        }
        held = nil
        return .show(windowID, reason)
    }

    /// A window gesture ended. A held focus change plays when its window
    /// still has focus and kept its frame.
    public mutating func gestureEnded(focusedWindowID: WindowID?, frame: BTRect?, now: Instant) -> Decision {
        guard let waiting = held else { return .none }
        held = nil
        guard mode.shows(waiting.reason), now < waiting.deadline, focusedWindowID == waiting.windowID else {
            return .none
        }
        if let before = waiting.frame, let after = frame, Self.moved(from: before, to: after) { return .none }
        return .show(waiting.windowID, waiting.reason)
    }

    static func moved(from before: BTRect, to after: BTRect) -> Bool {
        let tolerance = movementTolerance
        return abs(before.minX - after.minX) > tolerance || abs(before.minY - after.minY) > tolerance
            || abs(before.size.width - after.size.width) > tolerance
            || abs(before.size.height - after.size.height) > tolerance
    }
}
