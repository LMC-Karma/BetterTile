import BetterTileCore
import BetterTileMacOS

/// Plays a Focus halo for the window that `FocusHaloHookup` chose.
@MainActor
protocol FocusHaloPresenting: AnyObject {
    var showsInScreenRecordings: Bool { get set }
    var color: FocusEffectColor { get set }
    var playingTarget: FocusHaloTarget? { get }
    func show(_ target: FocusHaloTarget, elapsed: Double)
    /// A moving picture carries the halo first. `show` continues it.
    func prepare(_ target: FocusHaloTarget)
    func cancel(atOnce: Bool)
}

extension FocusHaloController: FocusHaloPresenting {}

/// Connects the model's actions and focus observations to the Focus halo.
///
/// Reads focus only when the policy needs it or a halo is playing.
/// Under Off it reads nothing.
@MainActor
final class FocusHaloHookup {
    struct Environment {
        var now: () -> ContinuousClock.Instant
        var focusedWindow: () -> WindowSnapshot?
        /// The foreground application confirms this exact window has keyboard focus.
        var hasKeyboardFocus: (WindowSnapshot) -> Bool
        var snapshot: (WindowID) -> WindowSnapshot?
        /// A drag or a resize of a window is in progress.
        var isWindowGestureActive: () -> Bool
        /// The WindowServer number of a window, when it is on screen.
        var windowNumber: (WindowSnapshot) -> Int?
        var highlight: ((WindowSnapshot, Int, @escaping @MainActor (_ confirmsFocus: Bool) -> Void) -> SpringMotionEngine.FocusHaloPlacement)?
        var cancelMovingHalo: (() -> Void)?
        /// A halo started, on the real window or on a moving picture.
        var played: (() -> Void)?
    }

    private(set) var policy: FocusHaloPolicy
    let presenter: any FocusHaloPresenting
    private let environment: Environment
    private var generation: UInt64 = 0
    private var target: WindowID?
    private var movingUntil: ContinuousClock.Instant?

    init(mode: FocusHaloMode, presenter: any FocusHaloPresenting, environment: Environment) {
        policy = FocusHaloPolicy(mode: mode)
        self.presenter = presenter
        self.environment = environment
    }

    var mode: FocusHaloMode {
        get { policy.mode }
        set {
            let changed = newValue != policy.mode
            policy.mode = newValue
            if changed { cancel() }
        }
    }

    // MARK: Entry point

    /// Plays a halo on `windowID` after a BetterTile action. The caller has
    /// confirmed that the window has native focus. A repeat call for the
    /// same window keeps the halo that already plays.
    func showFocusHalo(on windowID: WindowID, reason: FocusHaloReason,
                       stillRequested: @escaping @MainActor () -> Bool = { true }) {
        guard policy.mode.shows(reason), let window = environment.snapshot(windowID),
              window.id == windowID, let focused = confirmedFocus(window), stillRequested() else { return }
        play(policy.confirmed(windowID, reason: reason, isDragging: environment.isWindowGestureActive()),
             focused: focused, stillRequested: stillRequested)
    }

    // MARK: Actions

    /// A keyboard shortcut or a Layout Wheel command started. A halo that
    /// plays goes on until the action has its own.
    func actionBegan(_ reason: FocusHaloReason, windowID: WindowID? = nil) {
        policy.actionBegan(reason, windowID: windowID, now: environment.now())
    }

    /// An action reported its result with a Result pill.
    func actionFinished(succeeded: Bool) {
        let now = environment.now()
        guard policy.awaitsActionResult(now: now) else { return }
        let focused = succeeded ? confirmedFocus(environment.focusedWindow()) : nil
        play(policy.actionFinished(
            succeeded: succeeded, focusedWindowID: focused?.id,
            isDragging: environment.isWindowGestureActive(), now: now
        ), focused: focused)
    }

    /// The open action asked macOS to focus `windowID`. The halo waits for
    /// native focus on it.
    func actionFocuses(_ windowID: WindowID) {
        let now = environment.now()
        guard let reason = policy.openActionReason(now: now) else { return }
        let reported = environment.focusedWindow()
        let focused = reported?.id == windowID ? confirmedFocus(reported) : nil
        play(policy.request(
            windowID, reason: reason, focusedWindowID: focused?.id,
            isDragging: environment.isWindowGestureActive(), now: now
        ), focused: focused)
    }

    // MARK: Focus observations

    /// The reported window may be the application's main-window fallback.
    func focusChanged(to window: WindowSnapshot?) {
        let now = environment.now()
        if let target, window?.id != target || window?.isEligible != true { cancel() }
        guard needsFocusObservation(now: now) else { return }
        guard let window = confirmedFocus(window) else {
            if target != nil { cancel() }
            return
        }
        guard policy.wantsFocusChanges(now: now) else { return }
        play(policy.focusChanged(
            to: window.id, frame: window.frame, isDragging: environment.isWindowGestureActive(), now: now
        ), focused: window)
    }

    /// Another application became active, for example through Command-Tab,
    /// the Dock or a click.
    func applicationActivated() {
        guard needsFocusObservation(now: environment.now()) else { return }
        focusChanged(to: environment.focusedWindow())
    }

    private func needsFocusObservation(now: ContinuousClock.Instant) -> Bool {
        policy.mode != .off && (policy.wantsFocusChanges(now: now)
            || presenter.playingTarget != nil || (movingUntil ?? now) > now)
    }

    /// A window gesture ended. A focus change held during the press plays
    /// when the window did not move.
    func gestureEnded() {
        guard policy.holdsFocusChange else { return }
        let focused = confirmedFocus(environment.focusedWindow())
        play(policy.gestureEnded(focusedWindowID: focused?.id, frame: focused?.frame, now: environment.now()),
             focused: focused)
    }

    /// A drag, a resize or a Glide started. An ordinary placement does not
    /// end the halo: the controller keeps it on the window.
    /// - Parameter atOnce: The window closes or leaves its place, so nothing
    ///   may fade out there.
    func cancel(atOnce: Bool = false) {
        generation &+= 1
        target = nil
        // A picture can also have taken the halo of a resting window.
        environment.cancelMovingHalo?()
        movingUntil = nil
        presenter.cancel(atOnce: atOnce)
    }

    func windowBecameUnavailable(_ id: WindowID?) {
        if let id {
            policy.windowBecameUnavailable(id)
            guard id == target else { return }
        }
        cancel(atOnce: true)
    }

    // MARK: Playing

    // Check before updating the policy so a fallback cannot consume a pending request.
    private func confirmedFocus(_ window: WindowSnapshot?) -> WindowSnapshot? {
        guard let window, window.isEligible, environment.hasKeyboardFocus(window) else { return nil }
        return window
    }

    private func play(_ decision: FocusHaloPolicy.Decision, focused: WindowSnapshot?,
                      stillRequested: @escaping @MainActor () -> Bool = { true }) {
        guard case let .show(windowID, _) = decision, let window = focused,
              window.id == windowID, let number = environment.windowNumber(window), stillRequested() else { return }
        generation &+= 1
        target = windowID
        let expected = generation
        let owner = window.processIdentifier
        let start = environment.now()
        let placement = environment.highlight?(window, number) { [weak self] confirmsFocus in
            guard let self, self.generation == expected, self.movingUntil != nil else { return }
            self.movingUntil = nil
            let time = start.duration(to: self.environment.now()).components
            let elapsed = Double(time.seconds) + Double(time.attoseconds) * 1e-18
            guard elapsed >= 0, elapsed < FocusHaloAppearance.duration, self.policy.mode != .off,
                  !self.environment.isWindowGestureActive() else { return }
            guard confirmsFocus else {
                // The picture showed this halo until now. A focus change ends
                // it as before.
                return self.present(window, number: number, elapsed: elapsed, stillRequested: stillRequested)
            }
            guard let current = self.environment.focusedWindow(),
                  current.id == windowID, current.processIdentifier == owner,
                  current.isEligible, self.environment.hasKeyboardFocus(current),
                  self.environment.windowNumber(current) == number, stillRequested() else { return }
            self.present(current, number: number, elapsed: elapsed, stillRequested: stillRequested)
        }
        switch placement ?? .stationary {
        case .moving:
            movingUntil = start.advanced(by: .seconds(FocusHaloAppearance.duration))
            presenter.cancel(atOnce: false)
            presenter.prepare(haloTarget(window, number: number))
            environment.played?()
        case .stationary:
            environment.cancelMovingHalo?()
            movingUntil = nil
            present(window, number: number, elapsed: 0, stillRequested: stillRequested)
            environment.played?()
        case .stale:
            cancel()
        }
    }

    private func present(_ window: WindowSnapshot, number: Int, elapsed: Double,
                         stillRequested: @MainActor () -> Bool) {
        let target = haloTarget(window, number: number)
        guard stillRequested() else { return }
        presenter.show(target, elapsed: elapsed)
    }

    private func haloTarget(_ window: WindowSnapshot, number: Int) -> FocusHaloTarget {
        FocusHaloTarget(windowID: window.id, frame: window.frame, windowNumber: number)
    }
}
