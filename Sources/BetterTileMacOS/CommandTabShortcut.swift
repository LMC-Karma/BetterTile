import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Synchronization

/// A session-only reservation. The app owns opt-in and decides when to stop it.
@MainActor
public final class CommandTabShortcut {
    public enum Event: Equatable, Sendable {
        case step(reverse: Bool)
        case release
        case keyEquivalent
        case cancel
    }

    private let onEvent: @MainActor (Event) -> Void
    private let isTrusted: @Sendable () -> Bool
    private let install: (CommandTabTap) -> Bool
    private var tap: CommandTabTap?
    private let uptime: @Sendable () -> UInt64
    /// The gesture whose step arrived last. Nil after its release or cancellation.
    private var gesture: UInt?
    /// The earliest uptime, in `ProcessInfo.systemUptime` seconds, at which
    /// input can follow the user's actual Command release. It is set only
    /// during the synchronous `.release` callback. Nil means the release
    /// carried no valid time and cannot prove that later input is absent.
    public private(set) var releaseInputSince: TimeInterval?
    /// The tap failed for good and Command-Tab is with macOS. The app decides
    /// when to start again.
    public var onInterruption: (@MainActor () -> Void)?

    /// Leaves new Command-Tab presses with macOS. The tap reads it without
    /// waiting for the main actor, so a busy app still keeps the shortcut.
    public var isPaused = false {
        didSet { tap?.paused.store(isPaused, ordering: .releasing) }
    }

    public convenience init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.init(onEvent: onEvent, isTrusted: { AXIsProcessTrusted() }, install: { $0.install() })
    }

    /// `uptime` reads nanoseconds in the `CGEventTimestamp` base. Tests
    /// inject a synthetic clock.
    init(
        onEvent: @escaping @MainActor (Event) -> Void,
        isTrusted: @escaping @Sendable () -> Bool,
        install: @escaping (CommandTabTap) -> Bool,
        uptime: @escaping @Sendable () -> UInt64 = { GestureEventClock.uptimeNanoseconds }
    ) {
        self.onEvent = onEvent
        self.isTrusted = isTrusted
        self.install = install
        self.uptime = uptime
    }

    isolated deinit { stop() }

    @discardableResult
    public func start() -> Bool {
        guard isTrusted() else {
            stop()
            return false
        }
        if let tap, tap.isRunning { return true }
        stop()
        let candidate = CommandTabTap(isTrusted: isTrusted, uptime: uptime) { [weak self] source, gesture, event, since in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tap === source else { return }
                guard source.isRunning else {
                    self.stop()
                    self.onInterruption?()
                    return
                }
                source.answered.store(gesture, ordering: .releasing)
                guard source.isLive(gesture) else {
                    // The tap can end a gesture that already has a picker.
                    // Its release is in this queue too, so close the picker now.
                    if let held = self.gesture, !source.isLive(held) {
                        self.gesture = nil
                        self.onEvent(.cancel)
                    }
                    return
                }
                self.gesture = if case .step = event { gesture } else { nil }
                // The boundary was fixed on the tap thread. A late main actor
                // must not move it past input typed after the release.
                self.releaseInputSince = event == .release ? since : nil
                defer { self.releaseInputSince = nil }
                self.onEvent(event)
            }
        }
        candidate.paused.store(isPaused, ordering: .releasing)
        guard install(candidate) else {
            candidate.stop()
            return false
        }
        tap = candidate
        return true
    }

    public func stop() {
        tap?.stop()
        tap = nil
        cancel()
    }

    /// Only the visible picker can interpret the active keyboard layout.
    public func beginBrowsing() {
        if let gesture { tap?.browsing.store(gesture, ordering: .releasing) }
    }

    /// The picker closed, but the gesture goes on. A held Tab must not queue steps.
    public func endBrowsing() { tap?.browsing.store(0, ordering: .releasing) }

    /// Drop the rest of this gesture, including a release already queued.
    /// Keep a newer press: macOS no longer sees it, so dropping it would lose it.
    public func cancel() {
        guard let gesture else { return }
        tap?.retire(through: gesture)
        self.gesture = nil
        onEvent(.cancel)
    }
}

/// One instance per installation. Only the tap thread touches key state.
/// Each new Command-Tab chord is a numbered gesture. The callback never waits
/// for the main actor, so a stalled app cannot delay the keyboard.
final class CommandTabTap: @unchecked Sendable {
    typealias Event = CommandTabShortcut.Event
    private let isTrusted: @Sendable () -> Bool
    private let uptime: @Sendable () -> UInt64
    /// The last argument is a release's input boundary. Other events pass nil.
    private let deliver: @Sendable (CommandTabTap, UInt, Event, TimeInterval?) -> Void
    /// Gestures up to this number are over. `UInt.max` stops the tap for good.
    private let retired = Atomic<UInt>(0)
    /// The newest gesture that reached the main actor.
    fileprivate let answered = Atomic<UInt>(0)
    /// The gesture whose picker is visible.
    fileprivate let browsing = Atomic<UInt>(0)
    fileprivate let paused = Atomic<Bool>(false)
    var isRunning: Bool { retired.load(ordering: .acquiring) != .max }

    private var active: UInt?
    private var lastGesture: UInt = 0
    /// When the oldest press that the main actor has not received arrived.
    private var unansweredSince: UInt64 = 0
    private var belongsToSystem = false
    private var tabDown = false
    private var escapeDown = false
    // Assigned before the thread starts and held through the last callback.
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let loopLock = NSLock()
    private var loop: CFRunLoop?

    /// Treat older events as stale or in a different time base.
    static let maximumReleaseAge: UInt64 = 1_000_000_000
    /// A press after this long without an answer goes to macOS, so a hung app
    /// cannot take the shortcut away.
    static let maximumStall: UInt64 = 2_000_000_000
    private static let healthCheckInterval: CFTimeInterval = 5

    init(isTrusted: @escaping @Sendable () -> Bool,
         uptime: @escaping @Sendable () -> UInt64 = { GestureEventClock.uptimeNanoseconds },
         deliver: @escaping @Sendable (CommandTabTap, UInt, Event, TimeInterval?) -> Void) {
        self.isTrusted = isTrusted
        self.uptime = uptime
        self.deliver = deliver
    }

    /// Measure the release's age when the tap receives it, before main-actor
    /// dispatch can add delay. Keep only the scalar boundary. Nil when the
    /// event has no time, appears to come from the future, or is too old to
    /// share the uptime clock.
    func releaseBoundary(_ timestamp: CGEventTimestamp) -> TimeInterval? {
        let received = uptime()
        guard let age = GestureEventLatency.nanoseconds(
            eventTimestamp: GestureEventClock.nanoseconds(cgEventTimestamp: timestamp),
            deliveredAt: received
        ), age <= Self.maximumReleaseAge else { return nil }
        return TimeInterval(received - age) / 1_000_000_000
    }

    /// Keep the rest of the chord with macOS until Command lifts.
    private func leaveToSystem() -> Bool {
        belongsToSystem = true
        tabDown = false
        escapeDown = false
        active = nil
        return false
    }

    private var mainActorIsStuck: Bool {
        lastGesture > answered.load(ordering: .acquiring) && uptime() > unansweredSince + Self.maximumStall
    }

    func isLive(_ gesture: UInt) -> Bool { gesture > retired.load(ordering: .acquiring) }

    /// `max` keeps a stopped tap stopped.
    func retire(through gesture: UInt) { retired.max(gesture, ordering: .acquiringAndReleasing) }

    func stop() {
        retired.store(.max, ordering: .releasing)
        guard let loop = loopLock.withLock({ loop }) else { return }
        // A direct stop can be lost between publishing the loop and entering it.
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(loop)
    }

    fileprivate func install() -> Bool {
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) {
            $0 | (CGEventMask(1) << $1.rawValue)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        guard CGEvent.tapIsEnabled(tap: port),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        self.port = port
        self.source = source
        let thread = Thread { [self] in run() }
        thread.name = "BetterTile Command-Tab"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    private func run() {
        guard let port, let source else { return }
        let loop: CFRunLoop = CFRunLoopGetCurrent()
        loopLock.withLock { self.loop = loop }
        CFRunLoopAddSource(loop, source, .defaultMode)
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + Self.healthCheckInterval, Self.healthCheckInterval, 0, 0
        ) { [unowned self] _ in
            checkHealth(isEnabled: { CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port) }, enable: enable)
        }
        CFRunLoopTimerSetTolerance(timer, Self.healthCheckInterval / 2)
        CFRunLoopAddTimer(loop, timer, .defaultMode)
        if isRunning { CFRunLoopRun() }
        CFRunLoopTimerInvalidate(timer)
        loopLock.withLock { self.loop = nil }
        CFRunLoopRemoveSource(loop, source, .defaultMode)
        CFMachPortInvalidate(port)
        if isRunning { fail() }
    }

    private func fail() {
        stop()
        deliver(self, 0, .cancel, nil)
    }

    private static let callback: CGEventTapCallBack = { _, type, event, context in
        guard let context else { return Unmanaged.passUnretained(event) }
        let tap = Unmanaged<CommandTabTap>.fromOpaque(context).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tap.disabled(recover: tap.enable)
            return Unmanaged.passUnretained(event)
        }
        let consumed = tap.consume(
            type,
            flags: event.flags,
            keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            secureInput: IsSecureEventInputEnabled(),
            timestamp: event.timestamp
        )
        return consumed ? nil : Unmanaged.passUnretained(event)
    }

    private func enable() -> Bool {
        guard let port, CFMachPortIsValid(port) else { return false }
        CGEvent.tapEnable(tap: port, enable: true)
        return CGEvent.tapIsEnabled(tap: port)
    }

    /// Finds a tap that macOS disabled without a callback, and lost trust,
    /// without waiting for the main actor.
    func checkHealth(isEnabled: () -> Bool, enable: () -> Bool) {
        guard isRunning else { return }
        if !isTrusted() { fail() } else if !isEnabled() { disabled(recover: enable) }
    }

    func disabled(recover: () -> Bool) {
        guard isRunning else { return }
        tabDown = false
        escapeDown = false
        // The Command release can be among the events that were missed.
        belongsToSystem = false
        if let active, isLive(active) { deliver(self, active, .cancel, nil) }
        active = nil
        if !isTrusted() || !recover() { fail() }
    }

    // Command can lift before Tab or Escape. Keep their remaining repeats
    // and key-ups out of the destination app. A fresh press ends this
    // check even if the system dropped the key-up.
    private func consumeCapturedKey(_ type: CGEventType, keyCode: () -> Int64, repeating: () -> Bool) -> Bool {
        if type == .keyDown, !repeating() {
            tabDown = false
            escapeDown = false
            return false
        }
        switch keyCode() {
        case Int64(kVK_Tab) where tabDown:
            if type == .keyUp { tabDown = false }
        case Int64(kVK_Escape) where escapeDown:
            if type == .keyUp { escapeDown = false }
        default: return false
        }
        return true
    }

    /// Read a key code only for a candidate shortcut, repeat or matching key-up.
    func consume(
        _ type: CGEventType,
        flags: CGEventFlags,
        keyCode: @autoclosure () -> Int64,
        repeating: @autoclosure () -> Bool = false,
        secureInput: @autoclosure () -> Bool = false,
        timestamp: @autoclosure () -> CGEventTimestamp = 0
    ) -> Bool {
        guard isRunning else { return false }
        let current = active.flatMap { isLive($0) ? $0 : nil }
        let isBrowsing = current != nil && current == browsing.load(ordering: .acquiring)
        let command = flags.contains(.maskCommand)
        let captured = tabDown || escapeDown
        if (active != nil || command || captured) && secureInput() {
            if let current { deliver(self, current, .cancel, nil) }
            active = nil
            belongsToSystem = command
            tabDown = false
            escapeDown = false
            return false
        }
        if !command {
            belongsToSystem = false
            if let current {
                if type == .flagsChanged {
                    let stamp = timestamp()
                    #if DEBUG
                    let now = DispatchTime.now().uptimeNanoseconds
                    if stamp != 0, now >= stamp {
                        SwitcherInputTrace.log.emitEvent("CommandReleased", "age_us=\((now - stamp) / 1_000, privacy: .public)")
                    }
                    #endif
                    deliver(self, current, .release, releaseBoundary(stamp))
                } else {
                    deliver(self, current, .cancel, nil)
                }
            }
            active = nil
        }
        if belongsToSystem { return false }
        let shortcut = command && flags.isDisjoint(with: [
            .maskAlternate, .maskControl, .maskSecondaryFn, .maskHelp, .maskNumericPad
        ])
        if captured, type == .keyUp || (type == .keyDown && !shortcut),
           consumeCapturedKey(type, keyCode: keyCode, repeating: repeating) { return true }
        guard command, type == .keyDown else { return false }
        // Arrow events often carry both Fn and numeric-pad flags. Leave
        // navigation to the key panel without retiring the held gesture.
        if isBrowsing, flags.isDisjoint(with: [.maskAlternate, .maskControl, .maskHelp]) {
            switch keyCode() {
            case Int64(kVK_LeftArrow), Int64(kVK_RightArrow), Int64(kVK_UpArrow), Int64(kVK_DownArrow):
                return false
            default: break
            }
        }
        if shortcut {
            switch keyCode() {
            case Int64(kVK_Tab):
                // A repeat belongs to its original press, even if the user
                // cancels and starts another gesture before releasing Command.
                // Before the picker is visible, a held Tab must not queue steps.
                if repeating(), !tabDown || !isBrowsing { return tabDown }
                if mainActorIsStuck {
                    // A late picker must not follow the system switcher.
                    retire(through: lastGesture)
                    deliver(self, lastGesture, .cancel, nil)
                    return leaveToSystem()
                }
                var gesture = current
                if gesture == nil {
                    if paused.load(ordering: .acquiring) { return leaveToSystem() }
                    guard isTrusted() else {
                        fail()
                        return false
                    }
                    if lastGesture <= answered.load(ordering: .acquiring) { unansweredSince = uptime() }
                    lastGesture += 1
                    gesture = lastGesture
                }
                guard let gesture else { return false }
                tabDown = true
                active = gesture
                deliver(self, gesture, .step(reverse: flags.contains(.maskShift)), nil)
                return true
            case Int64(kVK_Escape):
                if repeating() { return escapeDown }
                escapeDown = current != nil
                guard let current else { return false }
                deliver(self, current, .cancel, nil)
                active = nil
                return true
            default: break
            }
        }
        // The key panel interprets text (including keypad digits) and Find.
        if let current, isBrowsing,
           flags.isDisjoint(with: [.maskAlternate, .maskControl, .maskSecondaryFn, .maskHelp]) {
            active = nil
            deliver(self, current, .keyEquivalent, nil)
            return false
        }
        // Let another shortcut through without committing the current selection.
        if let current { deliver(self, current, .cancel, nil) }
        active = nil
        return false
    }
}
