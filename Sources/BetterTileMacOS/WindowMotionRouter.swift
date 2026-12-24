import AppKit
import BetterTileCore

/// Chooses Spring or Instant for each placement. It reads the setting,
/// Reduce Motion and the Screen Recording grant when a placement starts, and
/// does no work between placements.
@MainActor
public final class WindowMotionRouter: WindowMotion {
    private let mode: @MainActor () -> WindowMotionMode
    private let access: any ScreenCaptureAccessReading
    private let reducesMotion: @MainActor () -> Bool
    private let identityChecksEnabled: @MainActor () -> Bool
    private let instant = InstantWindowMotion()
    /// Nil in a build without Spring motion.
    public var spring: (any WindowMotion)?

    public init(
        mode: @escaping @MainActor () -> WindowMotionMode,
        access: any ScreenCaptureAccessReading = SystemScreenCaptureAccess(),
        reducesMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
        identityChecksEnabled: @escaping @MainActor () -> Bool = { !UserDefaults.standard.bool(forKey: "disablePrivateAPIs") },
        spring: (any WindowMotion)? = nil
    ) {
        self.mode = mode
        self.access = access
        self.reducesMotion = reducesMotion
        self.identityChecksEnabled = identityChecksEnabled
        self.spring = spring
    }

    /// The state the next placement would use. The Settings row shows it.
    public var state: WindowMotionState {
        WindowMotionPolicy.state(
            mode: mode(),
            springAvailable: spring != nil,
            identityChecksEnabled: identityChecksEnabled(),
            reducesMotion: reducesMotion(),
            screenRecordingAllowed: access.isGranted
        )
    }

    public func finish() { spring?.finish() }
    public func finish(losing window: WindowID?) { spring?.finish(losing: window) }

    public var activeMotion: (any WindowMotion)? {
        // Stop before the coordinator reads frames and desktop membership.
        // The worker checks again in case the grant changes during preparation.
        let decision = state
        #if DEBUG
        switch decision {
        case .spring: MotionTrace.mark("GlideSelected")
        case .instant(.setting): MotionTrace.mark("InstantSelected")
        case .instant(.springUnavailable): MotionTrace.mark("EngineMissing")
        case .instant(.identityChecksDisabled): MotionTrace.mark("IdentityChecksOff")
        case .instant(.reduceMotion): MotionTrace.mark("ReduceMotionOn")
        case .instant(.screenRecordingNotAllowed): MotionTrace.mark("ScreenRecordingOff")
        }
        #endif
        guard let spring, decision.isSpring else {
            finish()
            return nil
        }
        return spring
    }

    public func perform(_ request: WindowMotionRequest, commit: () throws -> Void) rethrows {
        // The grant is read again for every placement: the user can turn it
        // off in System Settings at any time.
        if let spring = activeMotion {
            try spring.perform(request, commit: commit)
        } else {
            try instant.perform(request, commit: commit)
        }
    }
}
