// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore

extension WindowCoordinator {
    /// Restoration is separate from focus. Wait for the normal window
    /// notifications instead of raising another window while an app animates.
    public func restoreMinimizedWindow(_ expected: WindowSnapshot, validating isCurrent: () -> Bool) -> Bool {
        guard expected.isMinimized, !expected.isHidden, !expected.isFullScreen,
              let bundle = expected.bundleIdentifier, !bundle.isEmpty,
              let targeted = system as? any TargetedWindowSystem,
              !system.isApplicationUnresponsive(for: expected.id), !popupHasFocus(),
              let live = try? targeted.windowSnapshots(ids: [expected.id]).first,
              live.id == expected.id, live.bundleIdentifier == bundle,
              live.displayID == expected.displayID, live.processIdentifier == expected.processIdentifier,
              live.isMinimized, !live.isFullScreen, !live.isHidden,
              isCurrent() else { return false }
        do {
            try system.setMinimized(false, for: live.id)
            return true
        } catch {
            return false
        }
    }

    /// Unhiding affects the whole application. Never use a title or a stored
    /// window to guess which instance to show.
    public func showHiddenApplication(_ expected: NSRunningApplication, validating isCurrent: () -> Bool) async -> Bool {
        guard let bundle = expected.bundleIdentifier, let date = expected.launchDate,
              !expected.isTerminated, !popupHasFocus(),
              let live = RunningApplicationLookup.application(processIdentifier: expected.processIdentifier),
              live == expected, live.launchDate == date, live.bundleIdentifier == bundle,
              live.activationPolicy == .regular, live.isHidden, !live.isTerminated,
              isCurrent() else { return false }
        // AppKit can return false and still show the app on the next run
        // loop. Send a single request and confirm the original launch.
        _ = live.unhide()
        return await Self.waitForUnhide {
            guard !live.isTerminated, live.launchDate == date, isCurrent() else { return nil }
            return !live.isHidden
        }
    }

    /// Nil invalidates the request. A slow response never causes another unhide.
    static func waitForUnhide(
        wait: () async throws -> Void = { try await Task.sleep(for: .milliseconds(50)) },
        visible: () -> Bool?
    ) async -> Bool {
        for _ in 0..<6 {
            do { try await wait() } catch { return false }
            guard !Task.isCancelled, let shown = visible() else { return false }
            if shown { return true }
        }
        return false
    }
}
