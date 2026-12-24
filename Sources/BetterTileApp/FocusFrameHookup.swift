import BetterTileCore
import BetterTileMacOS
import Foundation

/// Draws the steady focus effects for the window that `FocusFrameHookup` chose.
@MainActor
protocol FocusFramePresenting: AnyObject {
    var effects: FocusEffects { get set }
    var showsInScreenRecordings: Bool { get set }
    var target: FocusHaloTarget? { get }
    var isTargetOnScreen: Bool { get }
    @discardableResult func show(_ target: FocusHaloTarget) -> Bool
    func hide()
    func follow()
    func pauseBorder()
    func resumeBorder()
    func raiseBorder()
    func restack()
    func dimBriefly()
}

extension FocusFrameController: FocusFramePresenting {}

/// Keeps the focus border and the dimming on the window with keyboard focus.
///
/// It reads focus when an application or window event can have changed it, and
/// twice more shortly after, because an application can raise its windows
/// later than it reports focus. No timer runs while nothing changes. With both effects off it
/// reads nothing.
@MainActor
final class FocusFrameHookup {
    struct Environment {
        var focusedWindow: () -> WindowSnapshot?
        /// The foreground application confirms this exact window has keyboard focus.
        var hasKeyboardFocus: (WindowSnapshot) -> Bool
        var isWindowGestureActive: () -> Bool
        var primaryButtonIsPressed: () -> Bool
        /// A menu, bubble or other popup of its application.
        var isTransientPopup: (WindowSnapshot) -> Bool
        var frontProcess: () -> Int32?
        /// The application of this window reports that none of its windows has
        /// the focus, such as Finder after a click on the desktop.
        var hasNoFocusedWindow: (WindowSnapshot) -> Bool
        var windowNumber: (WindowSnapshot) -> Int?
    }

    /// The waits before the later reads.
    static let settleDelays: [Duration] = [.milliseconds(150), .milliseconds(450)]
    /// When the panels go back into the window order after a press. A busy
    /// application can raise its window late.
    static let pressDelays: [Duration] = [.milliseconds(150), .milliseconds(350)]
    static let gesturePoll = Duration.milliseconds(150)
    /// The part of a window that moves or resizes it: the height of a toolbar,
    /// and the width of the edge.
    static let titleBarHeight = 52.0
    static let edgeWidth = 6.0
    /// A press becomes a drag after this distance.
    static let dragDistance = 4.0

    let presenter: any FocusFramePresenting
    private let environment: Environment
    private let clock: BetterTileClock
    private(set) var settling: Task<Void, Never>?
    private(set) var pressing: Task<Void, Never>?
    private var marked: WindowSnapshot?
    private var press: BTPoint?
    /// The pointer holds the focused window. This is known before drag
    /// snapping has found the dragged window.
    private var isHeld = false
    /// Brief dimming comes with each halo. Without a halo, it comes with each
    /// focus change.
    var dimsOnFocusChange = false
    private var waits: Bool {
        environment.isWindowGestureActive() || (isHeld && environment.primaryButtonIsPressed())
    }

    init(presenter: any FocusFramePresenting, environment: Environment, clock: BetterTileClock) {
        self.presenter = presenter
        self.environment = environment
        self.clock = clock
    }

    var effects: FocusEffects {
        get { presenter.effects }
        set {
            presenter.effects = newValue
            if newValue.isSteady { refresh() } else { stop() }
        }
    }

    // MARK: Events

    /// Focus, the window order or the desktop can have changed.
    /// - Parameter now: False when only the later reads are needed.
    func refresh(now: Bool = true) {
        guard presenter.effects.isSteady else { return }
        if now { update(isLast: false) }
        settling?.cancel()
        settling = Task { @MainActor [weak self, clock] in
            for (index, delay) in Self.settleDelays.enumerated() {
                try? await clock.sleep(for: delay)
                while !Task.isCancelled, self?.waits == true {
                    try? await clock.sleep(for: Self.gesturePoll)
                }
                guard !Task.isCancelled, let self else { return }
                self.update(isLast: index == Self.settleDelays.count - 1)
            }
        }
    }

    func windowEvent(_ event: WindowSystemEvent) {
        guard presenter.effects.isSteady else { return }
        let isTarget = event.windowID != nil && event.windowID == presenter.target?.windowID
        switch event.kind {
        case .moved, .resized:
            guard isTarget else { return }
            if environment.primaryButtonIsPressed() { hold() } else { presenter.follow() }
        case .destroyed, .minimized:
            if isTarget { presenter.hide() }
            refresh(now: isTarget)
        case .focused:
            refresh()
        default:
            // A burst of these must not read focus each time.
            refresh(now: false)
        }
    }

    /// A halo started. Darken the rest for a moment, if that is the choice.
    func haloPlayed() {
        guard presenter.effects.dims, presenter.effects.dimsBriefly else { return }
        // The focus can be newer than the last read.
        refresh()
        presenter.dimBriefly()
    }

    /// BetterTile is about to move windows.
    func willPlaceWindows() { presenter.follow() }

    /// Hides the border as soon as the pointer drags the focused window by its
    /// title bar or an edge. A drag in the content changes nothing. A tab or
    /// text in the title bar area also counts, because it cannot be told apart.
    ///
    /// A press in the window can raise it above its border.
    func pointer(_ event: GlobalGestureEvent) {
        guard presenter.effects.showsBorder, event.button == 0 else { return }
        switch event.kind {
        case .leftMouseDown:
            press = event.position
            if presenter.target?.frame.contains(event.position) == true { keepBorderInSight() }
        case .leftMouseDragged:
            guard let start = press,
                  hypot(event.position.x - start.x, event.position.y - start.y) >= Self.dragDistance else { return }
            press = nil
            if let frame = presenter.target?.frame, Self.movesWindow(at: start, frame: frame) { hold() }
        case .leftMouseUp:
            press = nil
            guard isHeld else { return }
            isHeld = false
            refresh()
        }
    }

    private func keepBorderInSight() {
        presenter.raiseBorder()
        pressing?.cancel()
        pressing = Task { @MainActor [weak self, clock] in
            for delay in Self.pressDelays {
                try? await clock.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                self.presenter.restack()
            }
        }
    }

    private static func movesWindow(at point: BTPoint, frame: BTRect) -> Bool {
        guard frame.insetBy(dx: -edgeWidth, dy: -edgeWidth).contains(point) else { return false }
        let content = BTRect(x: frame.minX + edgeWidth, y: frame.minY + titleBarHeight,
                             width: frame.size.width - 2 * edgeWidth, height: frame.size.height - titleBarHeight - edgeWidth)
        return content.size.width <= 0 || content.size.height <= 0 || !content.contains(point)
    }

    private func hold() {
        guard !isHeld else { return }
        isHeld = true
        gestureBegan()
    }

    func gestureBegan() {
        presenter.pauseBorder()
        // Some gestures report no end. The settling task waits for it.
        refresh()
    }

    /// No other window has to take the focus after this. Do not wait for one.
    func applicationHidden(_ process: Int32) {
        if presenter.target != nil, marked?.processIdentifier == process { presenter.hide() }
    }

    /// Something came between the window and its border.
    func restack() {
        guard presenter.effects.isSteady else { return }
        presenter.restack()
    }

    func stop() {
        settling?.cancel()
        settling = nil
        pressing?.cancel()
        pressing = nil
        marked = nil
        press = nil
        isHeld = false
        presenter.hide()
    }

    // MARK: Reading

    /// While one application hands over to another, no window has focus for a
    /// moment. Only the last read removes the effects for that.
    private func update(isLast: Bool) {
        guard !waits else { return }
        isHeld = false
        presenter.resumeBorder()
        let focused = environment.focusedWindow(), previous = presenter.target?.windowID
        // Nothing is around or behind a full-screen window.
        if focused?.isFullScreen == true { return presenter.hide() }
        if let window = focused, window.isEligible, environment.hasKeyboardFocus(window),
           window.id == presenter.target?.windowID || !environment.isTransientPopup(window),
           let number = environment.windowNumber(window),
           presenter.show(FocusHaloTarget(
               windowID: window.id, frame: window.frame, windowNumber: number
           )) {
            marked = window
            if dimsOnFocusChange, window.id != previous { presenter.dimBriefly() }
        } else if isWaitingForItsApplication {
            // A new sheet raises its window above the border.
            presenter.restack()
        } else if isLast {
            presenter.hide()
        }
    }

    /// A sheet, a bubble or a small panel has the focus. The window that it
    /// belongs to is still the one the user works in.
    private var isWaitingForItsApplication: Bool {
        guard let marked, environment.frontProcess() == marked.processIdentifier, presenter.isTargetOnScreen else { return false }
        return !environment.hasNoFocusedWindow(marked)
    }
}
