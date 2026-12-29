// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import CoreGraphics
import Foundation

/// Holds back every other mouse press while a carry holds a window. When a
/// second press starts inside a window drag, macOS never ends that drag, and
/// the window cannot be dragged again until its app quits.
final class WindowCarryShield: @unchecked Sendable {
    private static let presses: Set<CGEventType> = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    private let lock = NSLock()
    private var tap: ShortSessionTap?
    private var held = 0, open = 0, own = 0

    /// Whether the user pressed a button. The press did not reach any app.
    var hasHeldBack: Bool { lock.withLock { held > 0 } }
    /// Whether every press has ended, the user's and the carry's own. Before
    /// that, stopping would lose the release, and macOS would see a held button.
    var isReleased: Bool { lock.withLock { open == 0 && own == 0 } }

    /// - Returns: Whether an event goes on to macOS and the apps.
    func passes(_ type: CGEventType, isOwn: Bool) -> Bool {
        lock.withLock {
            guard !isOwn else {
                own = Self.presses.contains(type) ? own + 1 : max(0, own - 1)
                return true
            }
            if Self.presses.contains(type) { held += 1; open += 1; return false }
            // The end of a press that began before the carry belongs to the user.
            guard open > 0 else { return true }
            open -= 1
            return false
        }
    }

    /// - Returns: False when macOS does not allow it. Then nothing may be held.
    @MainActor func start() -> Bool {
        let tap = ShortSessionTap(Array(Self.presses) + [.leftMouseUp, .rightMouseUp, .otherMouseUp]) { [weak self] type, event in
            self?.passes(type, isOwn: event.getIntegerValueField(.eventSourceUserData) == WindowCarry.mark) ?? true
        }
        self.tap = tap
        return tap.start()
    }

    @MainActor func stop() { tap?.stop(); tap = nil }
}
