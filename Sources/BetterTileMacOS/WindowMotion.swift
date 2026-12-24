import BetterTileCore
import Foundation
import os

/// Debug traces use fixed event names. Instruments supplies the time.
/// Never include window identifiers, app names, titles or captured content.
enum MotionTrace {
    #if DEBUG
    private static let signposter = OSSignposter(subsystem: "com.lmckarma.BetterTile", category: "Motion")
    #endif

    // The worker can outlive a cancelled capture. It emits signposts only.
    static func worker(_ event: StaticString) {
        #if DEBUG
        signposter.emitEvent(event)
        #endif
    }


    @MainActor static func mark(_ event: StaticString) {
        #if DEBUG
        signposter.emitEvent(event)
        #endif
    }
}

/// The user action that moves windows with motion.
public enum WindowMotionKind: String, CaseIterable, Sendable {
    case keyboardSnap
    case dragSnap
    case layoutWheel
    case adaptiveChange
    case savedLayoutApply
    case repairLayout
}

/// One window that moves from `from` to `to`. Frames use Core's top-left
/// logical points.
public struct WindowMotionMove: Hashable, Sendable {
    public var windowID: WindowID
    public var from: BTRect
    public var to: BTRect

    public init(windowID: WindowID, from: BTRect, to: BTRect) {
        self.windowID = windowID
        self.from = from
        self.to = to
    }
}

/// The windows of one placement, in write order.
public struct WindowMotionRequest: Hashable, Sendable {
    public var kind: WindowMotionKind
    public var moves: [WindowMotionMove]
    /// Set by the coordinator for a verified, on-screen placement.
    var sources: [WindowID: WindowMotionSource] = [:]
    var evidence: WindowMotionEvidence?

    public init(kind: WindowMotionKind, moves: [WindowMotionMove]) {
        self.kind = kind
        self.moves = moves
    }
}

/// The exact WindowServer record behind a moving Accessibility window.
struct WindowMotionSource: Equatable, Hashable, Sendable {
    var number: UInt32
    var owner: Int32
    var revision: UInt64
}

struct WindowMotionEvidence: Hashable, Sendable {
    var sources: [WindowID: WindowMotionSource]
    var current: [DisplayID: NativeSpaceID]
    var membership: [WindowID: Set<NativeSpaceID>]
}

/// A measured correction turns the pictures that are on screen. It never waits
/// for a new one.
public struct WindowMotionCorrection: Sendable {
    public let moves: [WindowMotionMove]
    let evidence: WindowMotionEvidence?
}

/// A missing proof skips pictures. A *changed* proof after preparing them
/// invalidates the write, even if the picture request itself timed out.
@MainActor
protocol WindowMotionEvidenceReading: AnyObject {
    func motionEvidence(for windows: [WindowID: WindowSnapshot]) -> WindowMotionEvidence?
}

struct MotionInterrupted: LocalizedError {
    var errorDescription: String? { "A window or desktop changed before BetterTile could place the windows." }
}

/// Animates one placement around its single real write.
///
/// The contract:
/// - `perform` calls `commit` exactly once, before it returns, on the main
///   actor. `commit` writes every real frame and, when it throws, has already
///   rolled the windows back. `perform` returns or rethrows what `commit` did.
/// - A motion draws only. The coordinator owns placement and history.
///   A valid placement has the same target with either setting. If the
///   participants, their frames or the desktop change during preparation,
///   the coordinator rejects the stale plan before its first write.
/// - When `commit` throws, the motion ends at once.
/// - A request for windows that are still moving retargets them from where
///   they are drawn now. Their real frames are already written.
/// - Before `commit`, a motion must not run the run loop or handle events, so
///   no other action can start in between.
/// - Between motions a motion holds no picture, panel or layer.
@MainActor
public protocol WindowMotion: AnyObject {
    /// Resolve Settings before doing any extra work for a picture.
    var activeMotion: (any WindowMotion)? { get }
    func finish()
    /// A window is gone. The motion ends, and the halo of another window stays.
    func finish(losing window: WindowID?)
    func correct(_ correction: WindowMotionCorrection, commit: () throws -> Void) throws
    func perform(_ request: WindowMotionRequest, commit: () throws -> Void) rethrows
}

public extension WindowMotion {
    var activeMotion: (any WindowMotion)? { self }
    func finish() {}
    func finish(losing window: WindowID?) { finish() }
    func correct(_ correction: WindowMotionCorrection, commit: () throws -> Void) throws {
        finish()
        try commit()
    }
}

/// Writes at once and draws nothing. Used for the Instant setting, without
/// Screen Recording, with Reduce Motion, and in builds without Spring motion.
@MainActor
public final class InstantWindowMotion: WindowMotion {
    public init() {}
    public var activeMotion: (any WindowMotion)? { nil }

    public func perform(_ request: WindowMotionRequest, commit: () throws -> Void) rethrows {
        try commit()
    }
}
