// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// Keeps the Dock tile plug-in's picture on the saved App icon choice. The plug-in compiles this
/// file, and the Swift package compiles it so that tests can check it without the Dock.
@MainActor
final class DockTileRefresh {
    typealias Observe = @MainActor (Notification.Name, @escaping @MainActor () -> Void) -> NSObjectProtocol

    private let redraw: @MainActor () -> Void
    private let observe: Observe
    private let stopObserving: @MainActor (NSObjectProtocol) -> Void
    private var observer: NSObjectProtocol?

    init(
        redraw: @escaping @MainActor () -> Void,
        observe: @escaping Observe = DockTileRefresh.observeDistributedNotification,
        stopObserving: @escaping @MainActor (NSObjectProtocol) -> Void = {
            DistributedNotificationCenter.default().removeObserver($0)
        }
    ) {
        self.redraw = redraw
        self.observe = observe
        self.stopObserving = stopObserving
    }

    /// Follows the app with this bundle identifier. Nil stops following.
    func follow(bundleIdentifier: String?) {
        stop()
        guard let bundleIdentifier else { return }
        // Register before the first read. Otherwise a choice that the app saves between the read
        // and the registration leaves the tile on the old picture until the next change.
        observer = observe(AppIconStyle.changedNotificationName(bundleIdentifier: bundleIdentifier)) { [weak self] in
            self?.redraw()
        }
        redraw()
    }

    func stop() {
        if let observer {
            stopObserving(observer)
        }
        observer = nil
    }

    /// Runs `work` on the main queue. Apple documents no thread for the calls that the Dock's
    /// helper makes into a plug-in. The plug-in's entry point is therefore nonisolated: it has no
    /// isolation check that can stop the helper, and it always moves its work to the main queue.
    nonisolated static func onMainQueue(
        enqueue: (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        _ work: @escaping @MainActor @Sendable () -> Void
    ) {
        // A block on the main queue always runs on the main actor, so this check always passes.
        enqueue { MainActor.assumeIsolated(work) }
    }

    static func observeDistributedNotification(
        _ name: Notification.Name, _ handler: @escaping @MainActor () -> Void
    ) -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { _ in
            // The main operation queue runs on the main thread.
            MainActor.assumeIsolated { handler() }
        }
    }
}
