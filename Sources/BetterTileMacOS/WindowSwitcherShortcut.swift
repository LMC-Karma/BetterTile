// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Carbon.HIToolbox
import os

#if DEBUG
enum SwitcherInputTrace {
    static let log = OSSignposter(subsystem: "com.lmckarma.BetterTile", category: "WindowSwitcher")
}
#endif

/// A gesture starts with Option-Tab and ends when the user releases Option.
/// The app owns presentation and can cancel a gesture without disabling the shortcut.
@MainActor
public final class WindowSwitcherShortcut {
    public enum Event: Equatable, Sendable {
        case step(reverse: Bool)
        case release
        case cancel
    }

    private let input: any WindowSwitcherInput
    private let onEvent: @MainActor (Event) -> Void
    private var forward: UInt32?
    private var reverse: UInt32?
    private var escapeIDs: [UInt32] = []
    private var stopPolling: (() -> Void)?
    private var heldTab: UInt32?
    private var retiredAt: TimeInterval?
    private var nextRepeat: TimeInterval?
    private var pendingRelease: TimeInterval?
    /// The latest event time at which Option was known to be held in this
    /// gesture. It is refreshed only by a positive observation, never by a
    /// Tab-up or Shift change, and it is cleared when the gesture ends.
    private var heldAt: TimeInterval?
    /// The latest valid Carbon time of this gesture's own Tab press.
    private var pressedAt: TimeInterval?

    /// The earliest uptime, in `ProcessInfo.systemUptime` seconds, at which
    /// input can follow the user's actual Option release. It is set only
    /// during the synchronous `.release` callback. The modifier poll can see
    /// the release late, so this uses the last time Option was known to be
    /// held. Nil means no valid hold time exists for the gesture.
    public private(set) var releaseInputSince: TimeInterval?

    /// Allow for clock skew when comparing a Carbon Tab press with the
    /// idle-time check. Cap the adjustment at the observed release.
    static let ownPressMargin: TimeInterval = 0.001

    /// A slow first inventory can finish after Option is up. A queued Tab
    /// may still advance the gesture before the next poll commits it.
    public var isReleasePending: Bool { pendingRelease != nil || !input.modifiers.contains(.option) }

    public convenience init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.init(input: CarbonSwitcherInput(), onEvent: onEvent)
    }

    init(input: any WindowSwitcherInput, onEvent: @escaping @MainActor (Event) -> Void) {
        self.input = input
        self.onEvent = onEvent
    }

    isolated deinit { tearDown() }

    /// Either both directions are available or neither remains registered.
    public func start() -> Bool {
        if forward != nil { return true }
        guard input.install({ [weak self] id, pressed, time in
            self?.handle(id: id, pressed: pressed, time: time)
        }) else { return false }

        guard let forward = reserve(kVK_Tab, shifted: false),
              let reverse = reserve(kVK_Tab, shifted: true) else {
            input.removeAll()
            return false
        }
        self.forward = forward
        self.reverse = reverse
        return true
    }

    public func stop() {
        let wasActive = stopPolling != nil
        tearDown()
        if wasActive { onEvent(.cancel) }
    }

    public func cancel() {
        guard stopPolling != nil else { return }
        endGesture()
        onEvent(.cancel)
    }

    private func tearDown() {
        endGesture()
        heldTab = nil
        forward = nil
        reverse = nil
        input.removeAll()
    }

    private func reserve(_ key: Int, shifted: Bool) -> UInt32? {
        input.reserve(key: UInt32(key), modifiers: UInt32(optionKey | (shifted ? shiftKey : 0)),
                      options: UInt32(kEventHotKeyExclusive))
    }

    private func handle(id: UInt32, pressed: Bool, time: TimeInterval) {
        if escapeIDs.contains(id) {
            if pressed { cancel() }
            return
        }
        guard id == forward || id == reverse else { return }
        guard pressed else {
            if heldTab == id {
                heldTab = nil
                retiredAt = nil
                nextRepeat = nil
                poll(afterTab: true)
            }
            return
        }
        // A press that occurred after we observed Option up starts a new gesture.
        if let pendingRelease, time > pendingRelease {
            release()
            guard id == forward || id == reverse else { return }
        }
        // A queued press after Option up belongs to the retired chord.
        // A missing Carbon Tab-up must not disable that direction forever.
        // Repeats keep extending the quiet period. A real release ends it now.
        if heldTab == id {
            guard stopPolling == nil, let retiredAt else {
                // A repeat during the gesture is its own key down.
                if stopPolling != nil { notePress(at: time) }
                return
            }
            let quiet = min(0.8, max(0.25, input.repeatDelay + 0.05, input.repeatInterval * 2))
            // Carbon can deliver a repeat after a slow focus operation.
            // Measure the gap when the key event actually occurred.
            if time - retiredAt < quiet {
                self.retiredAt = max(time, retiredAt)
                return
            }
        }
        retiredAt = nil
        heldTab = id
        if stopPolling == nil {
            // Escape is optional. Leave any existing owner alone and never reserve
            // it outside the gesture. The panel can also call cancel() directly.
            escapeIDs = [false, true].compactMap { reserve(kVK_Escape, shifted: $0) }
            restartPolling()
        }
        nextRepeat = nil
        let observed = input.now
        let held = input.modifiers.contains(.option)
        let alreadyUp = held ? nil : input.now
        // Carbon matched this press with Option down. Record that, and any
        // positive observation, before the step can block the main actor.
        notePress(at: time)
        if held, pendingRelease == nil { sampleHeld(at: observed) }
        onEvent(.step(reverse: id == reverse))
        poll(afterTab: true, alreadyUp: alreadyUp)
        // Presenting the switcher can take longer than the repeat delay. Give
        // queued key-up events a chance to run before advancing again.
        guard stopPolling != nil, pendingRelease == nil, heldTab == id else { return }
        let delay = input.repeatDelay
        if delay > 0, input.repeatInterval > 0 { nextRepeat = input.now + delay }
    }

    private func restartPolling() {
        stopPolling?()
        stopPolling = input.pollModifiers { [weak self] in self?.poll() }
    }

    private func poll(afterTab: Bool = false, alreadyUp: TimeInterval? = nil) {
        guard stopPolling != nil else { return }
        let observed = input.now
        let flags = input.modifiers
        if !flags.isDisjoint(with: [.command, .control]) {
            cancel()
        } else if pendingRelease != nil || alreadyUp != nil || !flags.contains(.option) {
            guard afterTab else { return release() }
            // The timer may already be overdue after presentation. Give queued
            // Tab pairs one poll interval, without extending it on each pair.
            guard pendingRelease == nil else { return }
            pendingRelease = alreadyUp ?? input.now
            restartPolling()
        } else {
            sampleHeld(at: observed)
            if let nextRepeat, input.now >= nextRepeat {
                self.nextRepeat = input.now + input.repeatInterval
                onEvent(.step(reverse: flags.contains(.shift)))
            }
        }
    }

    private func noteHeld(at time: TimeInterval) {
        heldAt = max(heldAt ?? time, time)
    }

    /// Carbon matched this gesture's Tab with Option down at `time`. The key
    /// down is the gesture's own input. An unusable time explains nothing.
    private func notePress(at time: TimeInterval) {
        guard time > 0, time.isFinite, time <= input.now else { return }
        pressedAt = max(pressedAt ?? time, time)
        noteHeld(at: time)
    }

    /// Two held samples can hide a release, new input and another press.
    /// Use the time of the last modifier change even for short gaps. Keep
    /// the old boundary on uncertainty so release still checks that input.
    /// The caller reads `now` before the flags that show Option held, so a
    /// suspension between those reads can only date the hold earlier.
    private func sampleHeld(at now: TimeInterval) {
        if let heldAt, now > heldAt {
            let age = input.timeSinceModifierChange
            // Read the elapsed time after the age. A stall between
            // those reads may require an extra check, never skip one.
            if !age.isFinite || age <= input.now - heldAt {
                guard let since = releaseBoundary(), input.inputIsQuiet(since: since) else { return }
            }
        }
        noteHeld(at: now)
    }

    /// Convert the last hold to uptime with the age measured now, so the
    /// boundary does not depend on Carbon and uptime sharing an origin.
    /// Read uptime before Carbon. A suspension between the reads then makes
    /// each age longer and the boundary earlier. In the other order it would
    /// move the boundary past input that followed the release.
    private func releaseBoundary() -> TimeInterval? {
        guard let heldAt else { return nil }
        let uptime = input.uptime, now = input.now
        func converted(_ time: TimeInterval) -> TimeInterval? {
            let age = now - time
            guard age.isFinite, age >= 0 else { return nil }
            return uptime - age
        }
        guard var boundary = converted(heldAt), uptime.isFinite else { return nil }
        if let pressedAt, let press = converted(pressedAt) {
            boundary = min(uptime, max(boundary, press + Self.ownPressMargin))
        }
        return boundary
    }

    private func release() {
        #if DEBUG
        if input is CarbonSwitcherInput, SwitcherInputTrace.log.isEnabled {
            // Carbon registers the Tab keys, not the modifier itself. Report
            // the age of the last modifier change as an estimate only.
            let age = input.timeSinceModifierChange
            if age >= 0, age < 1 {
                SwitcherInputTrace.log.emitEvent("OptionReleasePoll", "flags_age_us=\(Int(age * 1_000_000), privacy: .public)")
            }
        }
        #endif
        let since = releaseBoundary()
        endGesture()
        releaseInputSince = since
        defer { releaseInputSince = nil }
        onEvent(.release)
    }

    private func endGesture() {
        if heldTab != nil { retiredAt = input.now }
        pendingRelease = nil
        heldAt = nil
        pressedAt = nil
        stopPolling?()
        stopPolling = nil
        nextRepeat = nil
        for id in escapeIDs { input.unregister(id) }
        escapeIDs.removeAll()
    }
}

@MainActor
protocol WindowSwitcherInput: AnyObject {
    func install(_ receive: @escaping @MainActor (UInt32, Bool, TimeInterval) -> Void) -> Bool
    func reserve(key: UInt32, modifiers: UInt32, options: UInt32) -> UInt32?
    func unregister(_ id: UInt32)
    func removeAll()
    func pollModifiers(_ poll: @escaping @MainActor () -> Void) -> () -> Void
    var modifiers: NSEvent.ModifierFlags { get }
    /// The Carbon event-time clock, which `install` times use.
    var now: TimeInterval { get }
    /// `ProcessInfo.systemUptime`, read with `now` to convert event ages.
    var uptime: TimeInterval { get }
    /// Age of the latest modifier change across the session, in seconds.
    var timeSinceModifierChange: TimeInterval { get }
    /// True when no key down, mouse-button down or scroll arrived after
    /// `since`, in `uptime` seconds. It reads idle ages only.
    func inputIsQuiet(since: TimeInterval) -> Bool
    var repeatDelay: TimeInterval { get }
    var repeatInterval: TimeInterval { get }
}

extension WindowSwitcherInput {
    /// Fakes can share one synthetic clock for both bases.
    var uptime: TimeInterval { now }
}

private let switcherSignature: OSType = 0x4254_5753 // 'BTWS'

@MainActor
private final class CarbonSwitcherInput: WindowSwitcherInput {
    // Never reuse a queued event's ID when the app restarts shortcut monitoring.
    private static var nextID: UInt32 = 0
    private var handler: EventHandlerRef?
    private var keys: [UInt32: EventHotKeyRef] = [:]
    var receive: (@MainActor (UInt32, Bool, TimeInterval) -> Void)?

    var modifiers: NSEvent.ModifierFlags { NSEvent.modifierFlags }
    var now: TimeInterval { GetCurrentEventTime() }
    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var repeatDelay: TimeInterval { NSEvent.keyRepeatDelay }
    var repeatInterval: TimeInterval { NSEvent.keyRepeatInterval }

    var timeSinceModifierChange: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .flagsChanged)
    }

    /// The same idle-time check the app applies to the release boundary.
    func inputIsQuiet(since: TimeInterval) -> Bool { WindowCoordinator.noWorkspaceInput(since: since) }

    func install(_ receive: @escaping @MainActor (UInt32, Bool, TimeInterval) -> Void) -> Bool {
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(
            GetEventDispatcherTarget(), switcherHotKeyHandler, 2, &events,
            Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        guard status == noErr, handler != nil else { return false }
        self.receive = receive
        return true
    }

    func reserve(key: UInt32, modifiers: UInt32, options: UInt32) -> UInt32? {
        Self.nextID &+= 1
        let id = EventHotKeyID(signature: switcherSignature, id: Self.nextID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(key, modifiers, id, GetEventDispatcherTarget(), options, &ref)
        guard status == noErr, let ref else { return nil }
        keys[id.id] = ref
        return id.id
    }

    func unregister(_ id: UInt32) {
        if let ref = keys.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
    }

    func removeAll() {
        for ref in keys.values { UnregisterEventHotKey(ref) }
        keys.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        receive = nil
    }

    // Carbon reports Tab up, which can precede Option up by an arbitrary time.
    // Sample only aggregate flags, only while switching, including in tracking modes.
    func pollModifiers(_ poll: @escaping @MainActor () -> Void) -> () -> Void {
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
            MainActor.assumeIsolated { poll() }
        }
        timer.fireDate = Date(timeIntervalSinceNow: timer.timeInterval)
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
    }
}

private func switcherHotKeyHandler(
    _: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &id
    )
    guard status == noErr, id.signature == switcherSignature else { return OSStatus(eventNotHandledErr) }
    let input = Unmanaged<CarbonSwitcherInput>.fromOpaque(userData).takeUnretainedValue()
    let key = id.id
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    let time = GetEventTime(event)
    MainActor.assumeIsolated { input.receive?(key, pressed, time) }
    return noErr
}
