// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Carbon.HIToolbox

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
    private var nextRepeat: TimeInterval?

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
        guard input.install({ [weak self] id, pressed in
            self?.handle(id: id, pressed: pressed)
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

    private func handle(id: UInt32, pressed: Bool) {
        if escapeIDs.contains(id) {
            if pressed { cancel() }
            return
        }
        guard id == forward || id == reverse else { return }
        guard pressed else {
            if heldTab == id {
                heldTab = nil
                nextRepeat = nil
                poll()
            }
            return
        }
        // Own the repeat cadence. A duplicate key-down must not restart a cancelled hold.
        guard heldTab != id else { return }
        heldTab = id
        if stopPolling == nil {
            // Escape is optional. Leave any existing owner alone and never reserve
            // it outside the gesture. The panel can also call cancel() directly.
            escapeIDs = [false, true].compactMap { reserve(kVK_Escape, shifted: $0) }
            stopPolling = input.pollModifiers { [weak self] in self?.poll() }
        }
        nextRepeat = nil
        onEvent(.step(reverse: id == reverse))
        // Option can already be up by the time Carbon dispatches a quick tap.
        poll()
        // Presenting the switcher can take longer than the repeat delay. Give
        // queued key-up events a chance to run before advancing again.
        guard stopPolling != nil, heldTab == id else { return }
        let delay = input.repeatDelay
        if delay > 0, input.repeatInterval > 0 { nextRepeat = input.now + delay }
    }

    private func poll() {
        guard stopPolling != nil else { return }
        let flags = input.modifiers
        if !flags.isDisjoint(with: [.command, .control]) {
            cancel()
        } else if !flags.contains(.option) {
            endGesture()
            heldTab = nil
            onEvent(.release)
        } else if let nextRepeat, input.now >= nextRepeat {
            self.nextRepeat = input.now + input.repeatInterval
            onEvent(.step(reverse: flags.contains(.shift)))
        }
    }

    private func endGesture() {
        stopPolling?()
        stopPolling = nil
        nextRepeat = nil
        for id in escapeIDs { input.unregister(id) }
        escapeIDs.removeAll()
    }
}

@MainActor
protocol WindowSwitcherInput: AnyObject {
    func install(_ receive: @escaping @MainActor (UInt32, Bool) -> Void) -> Bool
    func reserve(key: UInt32, modifiers: UInt32, options: UInt32) -> UInt32?
    func unregister(_ id: UInt32)
    func removeAll()
    func pollModifiers(_ poll: @escaping @MainActor () -> Void) -> () -> Void
    var modifiers: NSEvent.ModifierFlags { get }
    var now: TimeInterval { get }
    var repeatDelay: TimeInterval { get }
    var repeatInterval: TimeInterval { get }
}

private let switcherSignature: OSType = 0x4254_5753 // 'BTWS'

@MainActor
private final class CarbonSwitcherInput: WindowSwitcherInput {
    // Never reuse a queued event's ID when the app restarts shortcut monitoring.
    private static var nextID: UInt32 = 0
    private var handler: EventHandlerRef?
    private var keys: [UInt32: EventHotKeyRef] = [:]
    var receive: (@MainActor (UInt32, Bool) -> Void)?

    var modifiers: NSEvent.ModifierFlags { NSEvent.modifierFlags }
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var repeatDelay: TimeInterval { NSEvent.keyRepeatDelay }
    var repeatInterval: TimeInterval { NSEvent.keyRepeatInterval }

    func install(_ receive: @escaping @MainActor (UInt32, Bool) -> Void) -> Bool {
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
    MainActor.assumeIsolated { input.receive?(key, pressed) }
    return noErr
}
