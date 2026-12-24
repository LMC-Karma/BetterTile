import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Synchronization
import os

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
    private let isTrusted: () -> Bool
    private let install: (CommandTabTap) -> Bool
    private var tap: CommandTabTap?
    private let uptime: @Sendable () -> UInt64
    private var isSwitching = false
    /// The earliest uptime, in `ProcessInfo.systemUptime` seconds, at which
    /// input can follow the user's actual Command release. It is set only
    /// during the synchronous `.release` callback. Nil means the release
    /// carried no valid time and cannot prove that later input is absent.
    public private(set) var releaseInputSince: TimeInterval?
    /// A permanent OS tap failure gives Command-Tab back to macOS. Keep the
    /// saved choice intact while allowing Settings to offer a retry.
    public var onInterruption: (@MainActor () -> Void)?

    /// A fast readiness check for the first press. No inventory or window reads.
    public var canBegin: @MainActor () -> Bool = { true }

    public convenience init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.init(onEvent: onEvent, isTrusted: { AXIsProcessTrusted() }, install: { $0.install() })
    }

    /// `uptime` reads nanoseconds in the `CGEventTimestamp` base. Tests
    /// inject a synthetic clock.
    init(
        onEvent: @escaping @MainActor (Event) -> Void,
        isTrusted: @escaping () -> Bool,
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
        let candidate = CommandTabTap(canBegin: { [weak self] in
            guard let self else { return false }
            return self.canBegin() && self.isTrusted()
        }, uptime: uptime) { [weak self] source, generation, event, since in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tap === source else { return }
                guard source.isRunning else {
                    self.stop()
                    self.onInterruption?()
                    return
                }
                guard generation == source.generation else { return }
                self.isSwitching = if case .step = event { true } else { false }
                // The boundary was fixed on the tap thread. A late main actor
                // must not move it past input typed after the release.
                self.releaseInputSince = event == .release ? since : nil
                defer { self.releaseInputSince = nil }
                self.onEvent(event)
            }
        }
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
        if isSwitching { tap?.browsing.store(true, ordering: .releasing) }
    }

    /// Drop pending events too, including a release queued before cancellation.
    public func cancel() {
        tap?.cancel()
        guard isSwitching else { return }
        isSwitching = false
        onEvent(.cancel)
    }
}

/// One instance per installation. Only the tap thread touches key state.
/// Generation zero stops capture. A new generation invalidates the current
/// chord. Only a new Command-Tab press checks whether the app can take it.
final class CommandTabTap: @unchecked Sendable {
    typealias Event = CommandTabShortcut.Event
    private let canBegin: @MainActor @Sendable () -> Bool
    private let uptime: @Sendable () -> UInt64
    /// The last argument is a release's input boundary. Other events pass nil.
    private let deliver: @Sendable (CommandTabTap, UInt, Event, TimeInterval?) -> Void
    private let epoch = Atomic<UInt>(1)
    fileprivate let browsing = Atomic<Bool>(false)
    var generation: UInt { epoch.load(ordering: .acquiring) }
    var isRunning: Bool { generation != 0 }

    private var active: UInt?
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

    init(canBegin: @escaping @MainActor @Sendable () -> Bool,
         uptime: @escaping @Sendable () -> UInt64 = { GestureEventClock.uptimeNanoseconds },
         deliver: @escaping @Sendable (CommandTabTap, UInt, Event, TimeInterval?) -> Void) {
        self.canBegin = canBegin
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

    /// A busy main thread cannot claim the shortcut later. The reply only
    /// grants permission to swallow the first Tab. It never opens a picker.
    /// Repeats, releases and ordinary keys bypass this check completely.
    private func acceptsFirstPress(_ current: UInt) -> Bool {
        if Thread.isMainThread { return MainActor.assumeIsolated { canBegin() && generation == current } }
        // Allow a short main-actor stall on the first press only. An
        // explicit refusal should give macOS the chord immediately.
        let ready = DispatchSemaphore(value: 0)
        let accepted = OSAllocatedUnfairLock(initialState: false)
        let deadline = DispatchTime.now() + .milliseconds(12)
        DispatchQueue.main.async { [weak self] in
            defer { ready.signal() }
            guard let self, generation == current, DispatchTime.now() < deadline,
                  canBegin(), DispatchTime.now() < deadline else { return }
            accepted.withLock { $0 = true }
        }
        return ready.wait(timeout: deadline) == .success && accepted.withLock { $0 } && generation == current
    }

    func cancel() {
        // A concurrent failure must never be able to restart a stopped tap.
        let previous = generation
        guard previous != 0 else { return }
        _ = epoch.compareExchange(expected: previous, desired: previous &+ 1, ordering: .acquiringAndReleasing)
    }

    func stop() {
        epoch.store(0, ordering: .releasing)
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
        if isRunning { CFRunLoopRun() }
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
            tap.disabled {
                guard let port = tap.port else { return false }
                CGEvent.tapEnable(tap: port, enable: true)
                return CGEvent.tapIsEnabled(tap: port)
            }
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

    func disabled(recover: () -> Bool) {
        let current = generation
        guard current != 0 else { return }
        tabDown = false
        escapeDown = false
        if active == current { deliver(self, current, .cancel, nil) }
        active = nil
        if !recover() { fail() }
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
        let current = generation
        guard current != 0 else { return false }
        let command = flags.contains(.maskCommand)
        let captured = tabDown || escapeDown
        if (active != nil || command || captured) && secureInput() {
            if active == current { deliver(self, current, .cancel, nil) }
            active = nil
            belongsToSystem = command
            tabDown = false
            escapeDown = false
            return false
        }
        if !command {
            belongsToSystem = false
            if active == current {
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
        if active == current, browsing.load(ordering: .acquiring),
           flags.isDisjoint(with: [.maskAlternate, .maskControl, .maskHelp]) {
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
                if repeating(), !tabDown || active != current { return tabDown }
                if active != current, !acceptsFirstPress(current) {
                    // Keep all further Tab presses with macOS until Command lifts.
                    belongsToSystem = true
                    tabDown = false
                    escapeDown = false
                    active = nil
                    return false
                }
                if active != current { browsing.store(false, ordering: .releasing) }
                tabDown = true
                active = current
                deliver(self, current, .step(reverse: flags.contains(.maskShift)), nil)
                return true
            case Int64(kVK_Escape):
                if repeating() { return escapeDown }
                escapeDown = active == current
                guard escapeDown else { return false }
                deliver(self, current, .cancel, nil)
                active = nil
                return true
            default: break
            }
        }
        // The key panel interprets text (including keypad digits) and Find.
        if active == current, browsing.load(ordering: .acquiring),
           flags.isDisjoint(with: [.maskAlternate, .maskControl, .maskSecondaryFn, .maskHelp]) {
            active = nil
            deliver(self, current, .keyEquivalent, nil)
            return false
        }
        // Let another shortcut through without committing the current selection.
        if active == current { deliver(self, current, .cancel, nil) }
        active = nil
        return false
    }
}
