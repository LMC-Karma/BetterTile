// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// Keeps the Dock tile plug-in's picture on the saved App icon choice. The plug-in compiles this
/// file, and the Swift package compiles it so that tests can check it without the Dock.
///
/// The Dock can host several apps' plug-ins in one helper process. A fault here can stop all of
/// them, so this code avoids isolation checks, force unwraps and other known trap patterns. A
/// source test and a release binary check enforce this. It does work only when the Dock attaches a
/// tile or the app posts a change: no timer, no polling.
@MainActor
final class DockTileRefresh {
    typealias Observe = @MainActor (Notification.Name, @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol

    /// Reads the picture to show: an image resource name, or nil for the Dock's own icon.
    private let read: @MainActor () -> String?
    /// Shows a picture on the tile. Nil gives the tile back to the Dock. Returns false when the
    /// picture could not be drawn.
    private let show: @MainActor (String?) -> Bool
    private let observe: Observe
    /// Removes an observer. It can run on any thread, because a release can happen on any thread.
    private let stopObserving: @Sendable (NSObjectProtocol) -> Void
    private var observation: Observation?
    /// The picture on the tile now. `.none` means nothing is shown yet, or the last draw failed.
    private var shown: String??

    init(
        read: @escaping @MainActor () -> String?,
        show: @escaping @MainActor (String?) -> Bool,
        observe: @escaping Observe = DockTileRefresh.observeDistributedNotification,
        stopObserving: @escaping @Sendable (NSObjectProtocol) -> Void = {
            DistributedNotificationCenter.default().removeObserver($0)
        }
    ) {
        self.read = read
        self.show = show
        self.observe = observe
        self.stopObserving = stopObserving
    }

    /// Follows the app with this bundle identifier. Nil stops following.
    func follow(bundleIdentifier: String?) {
        stop()
        guard let bundleIdentifier else { return }
        // Register before the first read. Otherwise a choice that the app saves between the read
        // and the registration leaves the tile on the old picture until the next change.
        let token = observe(AppIconStyle.changedNotificationName(bundleIdentifier: bundleIdentifier)) { [weak self] in
            self?.refresh()
        }
        observation = Observation(token: token, remove: stopObserving)
        refresh()
    }

    func stop() {
        // Releasing the observation removes the observer.
        observation = nil
        shown = nil
    }

    /// Reads the choice and changes the picture only when the choice changed. The app posts a
    /// change at each launch, so an unchanged choice must cost no image load and no redraw.
    private func refresh() {
        let name = read()
        guard shown != .some(name) else { return }
        // Remember only a picture that is on the tile. A failed image load, for example while an
        // update replaces the bundle, is tried again on the next change notification.
        shown = show(name) ? .some(name) : .none
    }

    /// Runs `work` on the main queue. Apple documents no thread for the calls that the Dock's
    /// helper makes into a plug-in. The work goes to the main queue as it is: Swift emits no
    /// isolation check for a main-actor function passed to the main queue, so this call adds no isolation
    /// check.
    nonisolated static func onMainQueue(
        enqueue: (@escaping @MainActor @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        _ work: @escaping @MainActor @Sendable () -> Void
    ) {
        enqueue(work)
    }

    /// Observes a distributed notification. The block runs on the thread that delivers the
    /// notification and moves the handler to the main queue, so it has no isolation check either.
    static func observeDistributedNotification(
        _ name: Notification.Name, _ handler: @escaping @MainActor @Sendable () -> Void
    ) -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: nil) { _ in
            onMainQueue(handler)
        }
    }
}

/// Owns one notification observer and removes it when released. `DockTileRefresh.stop()` releases
/// it; so does a release of the `DockTileRefresh` without `stop()`. A class without actor
/// isolation, so its release runs on any thread with no isolation check.
private final class Observation {
    private let token: NSObjectProtocol
    private let remove: @Sendable (NSObjectProtocol) -> Void

    init(token: NSObjectProtocol, remove: @escaping @Sendable (NSObjectProtocol) -> Void) {
        self.token = token
        self.remove = remove
    }

    deinit {
        remove(token)
    }
}
