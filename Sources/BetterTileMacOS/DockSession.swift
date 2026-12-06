// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Darwin
import os

/// Names the running Dock process, so BetterTile can tell when the Dock restarted.
///
/// The Dock caches the pictures of pinned tiles for as long as it runs. A Dock restart, for example
/// at a login, clears that cache. The identity is the Dock's process identifier and its start time.
/// Process identifiers repeat across boots, so the start time stays in the identity. Compare two
/// identities for equality only: a clock change must not make an old Dock look new.
public enum DockSession {
    public static let bundleIdentifier = "com.apple.dock"

    /// The identity of the running Dock, or nil when no Dock runs or its start time cannot be read.
    /// `NSRunningApplication.launchDate` is nil for the Dock, because launchd starts it, so the start
    /// time comes from the kernel's process table (`sysctl`, a public BSD call).
    public static func current() -> String? {
        guard let pid = runningDockProcessIdentifier() else { return nil }
        return identity(pid: pid, startTime: startTime(pid: pid))
    }

    /// `"<pid>:<start seconds>.<microseconds>"`, or nil without a start time.
    public static func identity(pid: pid_t, startTime: timeval?) -> String? {
        guard let startTime else { return nil }
        let microseconds = String(format: "%06ld", Int(startTime.tv_usec))
        return "\(pid):\(startTime.tv_sec).\(microseconds)"
    }

    /// The running Dock's process identifier, or nil when no Dock runs.
    public static func runningDockProcessIdentifier() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .map(\.processIdentifier)
            .first { $0 > 0 }
    }

    /// The start time of the process with `pid`, or nil when no such process exists.
    public static func startTime(pid: pid_t) -> timeval? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        // A missing process returns success with an empty result.
        guard size >= MemoryLayout<kinfo_proc>.size, info.kp_proc.p_pid == pid else { return nil }
        // `p_starttime` is a C macro, so Swift sees only the union field.
        let start = info.kp_proc.p_un.__p_starttime
        guard start.tv_sec > 0 else { return nil }
        return start
    }
}

/// Runs an action once when a Dock process runs. BetterTile uses it when the launch could not
/// identify the Dock session, for example when BetterTile starts at login before the Dock.
///
/// It observes `NSWorkspace.runningApplications` with key-value observing: no timer, no polling.
/// It stops observing after the action runs.
@MainActor
public final class DockAppearanceObserver {
    private static let log = Logger(subsystem: "com.lmckarma.BetterTile", category: "AppIcon")
    /// The one observer that waits. A second request while one waits is ignored.
    private static var waiting: DockAppearanceObserver?

    private var observation: NSKeyValueObservation?
    private var action: (@MainActor () -> Void)?
    private var loggedChange = false

    private init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    /// Calls `action` once when a Dock runs. A Dock that runs already counts: it may have started
    /// between the failed read and this call.
    public static func waitOnce(_ action: @escaping @MainActor () -> Void) {
        guard waiting == nil else { return }
        let observer = DockAppearanceObserver(action: action)
        waiting = observer
        observer.observation = NSWorkspace.shared.observe(\.runningApplications, options: []) { _, _ in
            DispatchQueue.main.async { @MainActor in
                DockAppearanceObserver.waiting?.runningApplicationsChanged()
            }
        }
        DispatchQueue.main.async { @MainActor in
            DockAppearanceObserver.waiting?.fireIfDockRuns()
        }
    }

    private func runningApplicationsChanged() {
        if !loggedChange {
            loggedChange = true
            Self.log.info("Running applications changed while waiting for the Dock")
        }
        fireIfDockRuns()
    }

    private func fireIfDockRuns() {
        guard DockSession.runningDockProcessIdentifier() != nil, let action else { return }
        Self.log.info("The Dock runs; applying the app icon again")
        self.action = nil
        observation?.invalidate()
        observation = nil
        Self.waiting = nil
        action()
    }
}
