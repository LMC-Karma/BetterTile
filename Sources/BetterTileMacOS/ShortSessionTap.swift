// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import CoreGraphics
import Foundation

/// A session event tap that lives as long as one command. Accessibility allows
/// it. Its own thread answers at once, so it never delays the user's input.
final class ShortSessionTap: @unchecked Sendable {
    private let types: [CGEventType]
    /// Returns whether an event goes on to macOS and the apps.
    private let passes: @Sendable (CGEventType, CGEvent) -> Bool
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    init(_ types: [CGEventType], passes: @escaping @Sendable (CGEventType, CGEvent) -> Bool) {
        self.types = types
        self.passes = passes
    }

    /// - Returns: False when macOS does not allow it.
    func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in run(ready) }
        thread.name = "BetterTile command input"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return lock.withLock { tap != nil }
    }

    func stop() {
        guard let runLoop = lock.withLock({ runLoop }) else { return }
        // A direct stop is lost when the loop does not run yet.
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
        CFRunLoopWakeUp(runLoop)
    }

    private func run(_ ready: DispatchSemaphore) {
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<ShortSessionTap>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = owner.lock.withLock({ owner.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return owner.passes(type, event) ? Unmanaged.passUnretained(event) : nil
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()), let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        else { return _ = ready.signal() }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        lock.withLock { self.tap = tap; runLoop = CFRunLoopGetCurrent() }
        ready.signal()
        CFRunLoopRun()
        CFMachPortInvalidate(tap)
        lock.withLock { self.tap = nil; runLoop = nil }
    }
}

/// Notices Escape while a command moves through the desktops. macOS reports no
/// keys to the monitors of other apps while it switches desktops or drags a
/// window. Every key goes on unchanged, and only Escape is reported.
public enum EscapeKeyWatch {
    /// - Returns: The call that ends it, or nil if macOS refused the tap.
    public static func start(_ pressed: @escaping @MainActor () -> Void) -> (() -> Void)? {
        let tap = ShortSessionTap([.keyDown]) { _, event in
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 { Task { @MainActor in pressed() } }
            return true
        }
        guard tap.start() else { return nil }
        return tap.stop
    }
}
