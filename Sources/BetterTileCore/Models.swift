import Foundation

/// Appended when automatic placement stops. The result pill ignores it, so
/// the reason before it still decides which pill appears.
public let repairLayoutRecoverySuffix = " Use Repair Layout to rebuild the layout."

public struct WindowID: RawRepresentable, Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func < (lhs: WindowID, rhs: WindowID) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct DisplayID: RawRepresentable, Codable, Hashable, Sendable, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static func < (lhs: DisplayID, rhs: DisplayID) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Where a window's minimum size came from.
public enum MinimumSizeSource: String, Codable, Hashable, Sendable {
    /// BetterTile's floor; nothing else is known.
    case `default`
    /// The application reported it.
    case hint
    /// Another window of the same application was measured.
    case seed
    /// A write to this window proved it.
    case learned
    /// A size probe of this window measured it.
    case probe

    /// The window or its application gave this value: not a default and
    /// not a guess from another window.
    public var isProven: Bool { self == .hint || self == .learned || self == .probe }
}

/// Where a window's `isMovable` and `isResizable` came from.
public enum SettabilitySource: String, Codable, Hashable, Sendable {
    /// The application answered.
    case reported
    /// The application did not answer in time; the window keeps the answer
    /// it gave before.
    case previous
    /// The application did not answer in time and never answered before;
    /// the window counts as movable and resizable until it answers.
    case assumed
}

public struct WindowConstraints: Codable, Hashable, Sendable {
    public var minimumSize: BTSize
    public var maximumSize: BTSize?
    public var isMovable: Bool
    public var isResizable: Bool
    public var minimumSizeSource: MinimumSizeSource
    public var settabilitySource: SettabilitySource
    /// The window's own minimum before its application's seed raised it,
    /// with the source the seed replaced. Nil when no seed applies.
    public var unseededMinimumSize: BTSize?
    public var unseededMinimumSizeSource: MinimumSizeSource?

    public init(
        minimumSize: BTSize = BTSize(width: 120, height: 80),
        maximumSize: BTSize? = nil,
        isMovable: Bool = true,
        isResizable: Bool = true,
        minimumSizeSource: MinimumSizeSource = .default,
        settabilitySource: SettabilitySource = .reported
    ) {
        self.minimumSize = minimumSize
        self.maximumSize = maximumSize
        self.isMovable = isMovable
        self.isResizable = isResizable
        self.minimumSizeSource = minimumSizeSource
        self.settabilitySource = settabilitySource
    }
}

public struct WindowSnapshot: Codable, Hashable, Sendable {
    public var id: WindowID
    public var processIdentifier: Int32
    public var bundleIdentifier: String?
    public var title: String
    public var frame: BTRect
    public var displayID: DisplayID
    public var constraints: WindowConstraints
    public var isMinimized: Bool
    public var isFullScreen: Bool
    public var isHidden: Bool
    public var isFloating: Bool

    public init(
        id: WindowID,
        processIdentifier: Int32,
        bundleIdentifier: String? = nil,
        title: String = "",
        frame: BTRect,
        displayID: DisplayID,
        constraints: WindowConstraints = WindowConstraints(),
        isMinimized: Bool = false,
        isFullScreen: Bool = false,
        isHidden: Bool = false,
        isFloating: Bool = false
    ) {
        self.id = id
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.frame = frame
        self.displayID = displayID
        self.constraints = constraints
        self.isMinimized = isMinimized
        self.isFullScreen = isFullScreen
        self.isHidden = isHidden
        self.isFloating = isFloating
    }

    public var isEligible: Bool {
        !isMinimized && !isFullScreen && !isHidden && constraints.isMovable
    }
}

public struct DisplaySnapshot: Codable, Hashable, Sendable {
    public var id: DisplayID
    /// The public display UUID. It identifies a screen, not a desktop.
    public var persistentIdentifier: String?
    public var frame: BTRect
    public var visibleFrame: BTRect
    public var scaleFactor: Double
    public var isMain: Bool

    public init(id: DisplayID, frame: BTRect, visibleFrame: BTRect, scaleFactor: Double = 1, isMain: Bool = false,
                persistentIdentifier: String? = nil) {
        self.id = id
        self.persistentIdentifier = persistentIdentifier
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.scaleFactor = scaleFactor
        self.isMain = isMain
    }
}

public struct DesktopContext: Codable, Hashable, Sendable {
    public var displays: [DisplaySnapshot]
    public var activeDisplayID: DisplayID?

    public init(displays: [DisplaySnapshot], activeDisplayID: DisplayID? = nil) {
        self.displays = displays
        self.activeDisplayID = activeDisplayID
    }

    public func display(id: DisplayID) -> DisplaySnapshot? { displays.first { $0.id == id } }
}

public struct Placement: Codable, Hashable, Sendable {
    public var windowID: WindowID
    public var frame: BTRect

    public init(windowID: WindowID, frame: BTRect) {
        self.windowID = windowID
        self.frame = frame
    }
}

public enum LayoutMode: String, Codable, CaseIterable, Sendable {
    case manual
    case linked
    case bento
    case tabbed = "tabbed-v1"

    /// Modes currently available in the product UI. Linked mode remains
    /// decodable so older configuration files and runtime tests stay valid.
    public static let availableModes: [LayoutMode] = [.manual, .bento, .tabbed]

    public var availableMode: LayoutMode {
        switch self {
        case .linked: .manual
        case .manual, .bento, .tabbed: self
        }
    }

    public var title: String {
        switch self {
        case .manual: "Manual"
        case .linked: "Linked"
        case .bento: "Adaptive"
        case .tabbed: "Tabbed"
        }
    }
}

/// The outcome of a multi-window frame write.
public struct FrameBatchResult {
    /// Windows written or attempted, in write order.
    public var attempted: [WindowID]
    /// The first window that failed, if any.
    public var failure: (windowID: WindowID, error: Error)?

    public init(attempted: [WindowID], failure: (windowID: WindowID, error: Error)?) {
        self.attempted = attempted
        self.failure = failure
    }
}

@MainActor
public protocol WindowSystem: AnyObject {
    func requestAccessibilityPermission(prompt: Bool) -> Bool
    func focusedWindow() throws -> WindowSnapshot?
    func visibleWindows() throws -> [WindowSnapshot]
    func displays() -> [DisplaySnapshot]
    /// The IDs from a fresh display list when no geometry or ordering is needed.
    func connectedDisplayIDs() -> Set<DisplayID>
    /// The first current display with this ID, in the same order as `displays()`.
    func display(id: DisplayID) -> DisplaySnapshot?
    /// The current visible frame, with the same Dock reservation as a full display read.
    func workArea(for displayID: DisplayID) -> BTRect?
    /// - Parameter knownCurrentFrame: The caller's freshest reading of the
    ///   window's frame, when it has one. Implementations may use it to skip
    ///   redundant Accessibility writes; passing `nil` always performs the full
    ///   write sequence. See `FrameWritePlanner`.
    func setFrame(_ frame: BTRect, knownCurrentFrame: BTRect?, for windowID: WindowID) throws
    /// An intermediate sample of a continuous gesture. Implementations may
    /// skip the clamp-correcting trailing write; the release uses `setFrame`.
    func setIntermediateFrame(_ frame: BTRect, knownCurrentFrame: BTRect?, for windowID: WindowID) throws
    /// Shares adapter setup across a synchronous group of frame writes and
    /// restores it before returning, including when a write or rollback fails.
    func withFrameWriteBatch(_ updates: () throws -> Void) rethrows
    /// Frame writes inside accept a size up to one resize step larger than
    /// requested as the application's step, so its readback teaches no
    /// minimum. See `WindowMinimumSizeLearner.acceptsSteppedSizes`.
    func withSteppedSizes(_ updates: () throws -> Void) rethrows
    func setMinimized(_ minimized: Bool, for windowID: WindowID) throws
    /// Keeps per-write adapter setup open across the ticks of a continuous
    /// gesture, such as a live divider drag, until `endContinuousWrites`.
    func beginContinuousWrites()
    func endContinuousWrites()
    /// The frame read back right after the most recent write, when the
    /// implementation measures one. Nil when unknown.
    func measuredFrameAfterWrite(for windowID: WindowID) -> BTRect?
    /// Writes intermediate gesture samples. Implementations may write
    /// different applications concurrently, so one slow application does not
    /// delay the others within a display frame.
    ///
    /// Returns the windows left out of this sample because their application
    /// is held as unresponsive or did not answer in time. Their frame is
    /// unknown: a write that timed out can still land later. A failure that
    /// follows a skip throws `IntermediateFrameWritesFailed`.
    @discardableResult
    func setIntermediateFrames(_ writes: [Placement], knownCurrentFrames: [WindowID: BTRect]) throws -> Set<WindowID>
    /// True while the window's application is held as unresponsive: calls
    /// to it fail at once instead of waiting, and its window has not closed.
    func isApplicationUnresponsive(for windowID: WindowID) -> Bool
    /// Preflight every participant before serial owner-guarded dispatch starts.
    /// Native adapters also check current permission, identity and movability.
    func preflightFrameWrites(_ windowIDs: Set<WindowID>) throws
    /// Writes final frames for several windows. Implementations may write
    /// different applications concurrently, so a layout lands at once
    /// instead of one application after another. Returns the windows that
    /// were written or attempted, and the first failure. The default writes
    /// in order and stops at the first failure.
    func setFrames(_ writes: [Placement], knownCurrentFrames: [WindowID: BTRect]) -> FrameBatchResult
}

public extension WindowSystem {
    func connectedDisplayIDs() -> Set<DisplayID> { Set(displays().lazy.map(\.id)) }
    func display(id: DisplayID) -> DisplaySnapshot? { displays().first { $0.id == id } }
    func workArea(for displayID: DisplayID) -> BTRect? { display(id: displayID)?.visibleFrame }

    func preflightFrameWrites(_ windowIDs: Set<WindowID>) throws {
        for id in windowIDs.sorted() where isApplicationUnresponsive(for: id) {
            throw WindowSystemError.operationFailed("A window's application is not responding.")
        }
    }

    func withFrameWriteBatch(_ updates: () throws -> Void) rethrows { try updates() }
    func withSteppedSizes(_ updates: () throws -> Void) rethrows { try updates() }
    func beginContinuousWrites() {}
    func endContinuousWrites() {}
    func measuredFrameAfterWrite(for windowID: WindowID) -> BTRect? { nil }
    func isApplicationUnresponsive(for windowID: WindowID) -> Bool { false }
    @discardableResult
    func setIntermediateFrames(_ writes: [Placement], knownCurrentFrames: [WindowID: BTRect]) throws -> Set<WindowID> {
        var skipped = Set<WindowID>()
        for write in writes {
            if isApplicationUnresponsive(for: write.windowID) { skipped.insert(write.windowID); continue }
            do {
                try setIntermediateFrame(write.frame, knownCurrentFrame: knownCurrentFrames[write.windowID], for: write.windowID)
            } catch {
                throw skipped.isEmpty ? error : IntermediateFrameWritesFailed(error, skipped: skipped)
            }
        }
        return skipped
    }
    func setFrames(_ writes: [Placement], knownCurrentFrames: [WindowID: BTRect]) -> FrameBatchResult {
        var attempted: [WindowID] = []
        for write in writes {
            attempted.append(write.windowID)
            do {
                try setFrame(write.frame, knownCurrentFrame: knownCurrentFrames[write.windowID], for: write.windowID)
            } catch {
                return FrameBatchResult(attempted: attempted, failure: (write.windowID, error))
            }
        }
        return FrameBatchResult(attempted: attempted, failure: nil)
    }

    func setIntermediateFrame(_ frame: BTRect, knownCurrentFrame: BTRect?, for windowID: WindowID) throws {
        try setFrame(frame, knownCurrentFrame: knownCurrentFrame, for: windowID)
    }

    func setFrame(_ frame: BTRect, for windowID: WindowID) throws {
        try setFrame(frame, knownCurrentFrame: nil, for: windowID)
    }
}

@MainActor
public protocol TargetedWindowSystem: WindowSystem {
    func windowSnapshots(ids: Set<WindowID>) throws -> [WindowSnapshot]
}

public struct WindowSystemEvent: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case moved
        case resized
        case created
        case destroyed
        case minimized
        case restored
        case focused
    }

    public var kind: Kind
    public var windowID: WindowID?
    public var processIdentifier: Int32
    /// Names the element a creation callback delivered, for one targeted read
    /// by `CreatedWindowReading`. Nil when the adapter keeps no element.
    public var creationToken: UInt64?

    public init(kind: Kind, windowID: WindowID?, processIdentifier: Int32, creationToken: UInt64? = nil) {
        self.kind = kind
        self.windowID = windowID
        self.processIdentifier = processIdentifier
        self.creationToken = creationToken
    }
}

/// The result of reading one window from its creation callback.
public enum CreatedWindowRead: Sendable, Equatable {
    /// A window on a current Space. Its snapshot says whether it floats or is
    /// ineligible; a floating window needs no further reads.
    case window(WindowSnapshot)
    /// The element is valid but not readable as a window yet. Read it again.
    case notReady
    /// The window is gone, or is not on a current Space, or the adapter cannot
    /// read it. Only a complete inventory can decide.
    case unavailable
}

/// Optional capability: read the one window a creation callback named, without
/// a complete desktop inventory.
@MainActor
public protocol CreatedWindowReading: AnyObject {
    func readCreatedWindow(token: UInt64) -> CreatedWindowRead
    /// The last complete inventory with the given windows added, or nil when
    /// any window opened, closed, or minimized since it was read.
    func cachedVisibleWindows(adding windows: [WindowSnapshot]) -> [WindowSnapshot]?
}

/// The result of reading one launched application's windows.
public enum LaunchedApplicationRead: Sendable, Equatable {
    /// The windows of the application that are on screen on a current Space,
    /// classified as a complete inventory would classify them.
    case windows([WindowSnapshot])
    /// The application answers, but shows no window on a current Space yet.
    case notReady
    /// The application has an ordinary window that this read cannot identify
    /// by exact identity. A complete inventory's frame filter decides it.
    case needsCompleteInventory
    /// The application quit, is not one that BetterTile manages (not a regular
    /// application, hidden, or BetterTile itself), is held as unresponsive, or
    /// permission is missing. Reading it again will not help.
    case unavailable
}

/// Reads the windows of one application, without a complete inventory. Launch
/// discovery uses it for an application whose first window the launch sweep did
/// not return.
@MainActor
public protocol LaunchedApplicationReading: AnyObject {
    func readLaunchedApplication(processIdentifier: Int32) -> LaunchedApplicationRead
}

/// Optional event capability implemented by real and deterministic fake window
/// systems. Keeping it separate preserves simple WindowSystem adapters.
@MainActor
public protocol WindowEventSource: AnyObject {
    func setWindowEventHandler(_ handler: (@MainActor (WindowSystemEvent) -> Void)?)
    func startWindowObservation()
    func stopWindowObservation()
}

/// Thrown by `setIntermediateFrames` when it fails before writing any
/// window, for example while an application is held as unresponsive. The
/// caller has nothing to roll back.
public struct FrameWritesNotStarted: Error, LocalizedError {
    public let underlying: any Error
    public init(_ underlying: any Error) { self.underlying = underlying }
    public var errorDescription: String? { underlying.localizedDescription }
}

/// Thrown by `setIntermediateFrames` when a write fails in a sample that
/// also skipped windows. A rollback leaves the skipped windows alone: they
/// were not written, and their application may not answer.
public struct IntermediateFrameWritesFailed: Error, LocalizedError {
    public let underlying: any Error
    public let skipped: Set<WindowID>
    public init(_ underlying: any Error, skipped: Set<WindowID>) {
        self.underlying = underlying
        self.skipped = skipped
    }
    public var errorDescription: String? { underlying.localizedDescription }
}

public enum WindowSystemError: Error, LocalizedError, Equatable {
    case accessibilityPermissionRequired
    case windowNotFound(WindowID)
    case unsupportedWindow(WindowID)
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .accessibilityPermissionRequired: "Accessibility permission is required."
        case let .windowNotFound(id): "Window \(id) is no longer available."
        case let .unsupportedWindow(id): "Window \(id) cannot be moved or resized."
        case let .operationFailed(message): message
        }
    }
}
