// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import Observation
import SwiftUI

/// A presentation owns its images. Closing a panel invalidates all callbacks,
/// including completions from system requests that have already left the process.
@MainActor @Observable final class WindowThumbnails {
    typealias Target = WindowThumbnailProvider.Target
    typealias Receiver = @MainActor (Target, CGImage) -> Void
    typealias Capture = @MainActor ([Target], @escaping Receiver) async -> Void
    private(set) var images: [WindowID: NSImage] = [:]
    private let targets: [WindowID: Target]
    private let access: WindowPreviewAccess
    private let verify: @MainActor (WindowID, Target) -> Bool
    private let clock: BetterTileClock
    private let capture: Capture?
    @ObservationIgnored var titleBarHeight: (@MainActor (WindowID, CGRect) async -> CGFloat)?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var visible: [WindowID: Int] = [:]
    @ObservationIgnored private var waiting: [WindowID] = []
    @ObservationIgnored private var retries: [WindowID] = []
    @ObservationIgnored private var generation = 0
    /// Requested before their rows appear, while the pointer waits for the panel.
    @ObservationIgnored private var expected: Set<WindowID> = []
    /// The first request starts at once. Later ones come from scrolling and wait
    /// for rows that only pass by.
    @ObservationIgnored private var startsAtOnce = true
    private(set) var closed = false

    init(access: WindowPreviewAccess, targets: [WindowID: Target],
         verify: @escaping @MainActor (WindowID, Target) -> Bool,
         clock: BetterTileClock = .live, capture: Capture? = nil) {
        self.access = access
        self.targets = targets
        self.verify = verify
        self.clock = clock
        self.capture = capture
        access.track(self)
    }

    func hasTarget(_ id: WindowID) -> Bool {
        guard !closed, let target = targets[id] else { return false }
        return target.otherDesktop == nil || access.includeOtherDesktops
    }

    /// Request pictures for the rows a panel is about to show. The same
    /// checks apply as for a visible row. `keep(only:)` or `close()` ends it.
    func prepare(_ ids: [WindowID]) {
        for id in ids where hasTarget(id) && visible[id] == nil {
            show(id, visible: true)
            expected.insert(id)
        }
    }

    /// The panel opened with these rows in view. Drop what it does not show.
    func keep(only ids: some Sequence<WindowID>) {
        let stale = expected.subtracting(ids)
        for id in stale { show(id, visible: false) }
    }

    func show(_ id: WindowID, visible shown: Bool) {
        // A prepared row appears: keep its request or its picture.
        if shown, expected.remove(id) != nil, visible[id] != nil { return }
        if shown {
            guard hasTarget(id), visible[id] == nil else { return }
            // Each appearance gets its own token. Scrolling a different row
            // past the edge cannot invalidate a still-visible snapshot.
            generation += 1
            visible[id] = generation
            waiting.append(id)
            schedule()
        } else {
            expected.remove(id)
            guard visible.removeValue(forKey: id) != nil else { return }
            waiting.removeAll { $0 == id }
            retries.removeAll { $0 == id }
            if images[id] != nil { images.removeValue(forKey: id) }
            if visible.isEmpty {
                pending?.cancel()
                watchdog?.cancel()
                watchdog = nil
            }
        }
    }

    /// Retire the old appearance tokens even if the user immediately
    /// enables pictures from other desktops again.
    func removeOtherDesktopPictures() {
        let remote = visible.keys.filter { targets[$0]?.otherDesktop != nil }
        guard !remote.isEmpty else { return }
        pending?.cancel()
        for id in remote { show(id, visible: false) }
    }

    private var hasWork: Bool { !waiting.isEmpty || !retries.isEmpty }

    private func schedule() {
        guard pending == nil, hasWork else { return }
        let waits = !startsAtOnce
        startsAtOnce = false
        pending = Task { [weak self, clock] in
            defer {
                // A cancelled system request can finish after the list refills.
                // Wait for it to exit before starting another pair of workers.
                self?.pending = nil
                self?.schedule()
            }
            if waits { do { try await clock.sleep(for: .milliseconds(55)) } catch { return } }
            await self?.load()
        }
    }

    private func load() async {
        guard !Task.isCancelled, hasWork else { return }
        let granted = await access.refreshForCapture()
        guard !Task.isCancelled, !closed else { return }
        guard granted else { close(); return }
        if watchdog == nil {
            watchdog = Task { [weak self, clock] in
                while !Task.isCancelled {
                    do { try await clock.sleep(for: .milliseconds(500)) } catch { return }
                    guard let self, !closed else { return }
                    let granted = await access.refreshForCapture()
                    guard !Task.isCancelled else { return }
                    if !granted { close(); return }
                }
            }
        }
        // Drain fresh requests in appearance order. Use a separate pass
        // after the normal scheduling delay for any missing remote pictures.
        let retrying = waiting.isEmpty
        var permissionIsFresh = true
        while !Task.isCancelled {
            if retrying && !waiting.isEmpty { return }
            let ids = Array((retrying ? retries : waiting).prefix(WindowThumbnailProvider.batchLimit))
            guard !ids.isEmpty else { return }
            if retrying { retries.removeFirst(ids.count) }
            else { waiting.removeFirst(ids.count) }
            var batch: [Target] = []
            var requests: [Target: (id: WindowID, token: Int)] = [:]
            for id in ids {
                guard hasTarget(id), let token = visible[id], let target = targets[id],
                      requests[target] == nil, verify(id, target) else { continue }
                batch.append(target)
                requests[target] = (id, token)
            }
            guard !requests.isEmpty else { continue }
            let current: @MainActor (Target) -> WindowID? = { [weak self, requests] target in
                guard let self, let row = requests[target], hasTarget(row.id), visible[row.id] == row.token,
                      access.enabled, verify(row.id, target) else { return nil }
                return row.id
            }
            let receive: Receiver = { [weak self] target, image in
                // The provider rechecks the system grant after capture. Recheck
                // local opt-in and the exact visible target before publishing.
                guard let self, !closed, let id = current(target) else { return }
                images[id] = NSImage(cgImage: image, size: .zero)
            }
            if let capture {
                await capture(batch, receive)
            } else {
                let inset: (@MainActor (Target, CGRect) async -> CGFloat)?
                if let titleBarHeight {
                    inset = { target, frame in
                        guard let id = requests[target]?.id else { return 0 }
                        return await titleBarHeight(id, frame)
                    }
                } else {
                    inset = nil
                }
                await WindowThumbnailProvider().images(for: batch, shouldCapture: { current($0) != nil },
                                                       permissionIsFresh: permissionIsFresh,
                                                       titleBarHeight: inset, receive: receive)
            }
            permissionIsFresh = false
            if Task.isCancelled {
                // A narrower scope cancels a mixed batch. Only unfinished
                // rows that are still on screen need a new request.
                for row in requests.values where visible[row.id] == row.token && images[row.id] == nil {
                    waiting.append(row.id)
                }
                return
            }
            guard await access.refreshForCapture() else { return }
            if !retrying {
                // A cold remote window may be missing from the first capture.
                // Retire its callback before scheduling one more verified attempt.
                for (target, row) in requests where target.otherDesktop != nil
                    && visible[row.id] == row.token && images[row.id] == nil {
                    generation += 1
                    visible[row.id] = generation
                    retries.append(row.id)
                }
            }
        }
    }

    func finishRequests() async {
        while let pending { await pending.value }
    }

    func close() {
        guard !closed else { return }
        closed = true
        pending?.cancel()
        watchdog?.cancel()
        watchdog = nil
        visible.removeAll()
        expected.removeAll()
        waiting.removeAll()
        retries.removeAll()
        images.removeAll()
    }
}

extension AnyTransition {
    /// A picture that is late fades in over the icon. A picture that is taken
    /// away, for example by a revoked permission, leaves at once.
    static var latePicture: AnyTransition { .asymmetric(insertion: .opacity, removal: .identity) }
    static var pictureFallback: AnyTransition { .asymmetric(insertion: .identity, removal: .opacity) }
}

extension Animation {
    /// Short, so that a picture that arrives during the opening is complete
    /// when the opening ends.
    static var latePicture: Animation { .easeOut(duration: 0.06) }
}

/// The available space never changes when an image arrives or is removed.
struct WindowThumbnail: View {
    private struct Row: Hashable {
        let session: ObjectIdentifier
        let window: WindowID
    }

    let id: WindowID
    let session: WindowThumbnails
    let fallback: Image
    var cornerRadius: CGFloat = 5
    var destination: WindowDestination?
    var body: some View {
        ZStack {
            if let image = session.images[id] {
                Image(nsImage: image).resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: cornerRadius))
                    .transition(.latePicture)
            } else {
                fallback.resizable().scaledToFit().frame(width: 28, height: 28)
                    .transition(.pictureFallback)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.latePicture, value: session.images[id] != nil)
        .overlay(alignment: .topLeading) {
            if let destination {
                Text(destination.desktop + " ↗")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.66), in: Capsule())
                    .padding(5)
            }
        }
        .accessibilityHidden(true)
        .onScrollVisibilityChange(threshold: 0.1) { session.show(id, visible: $0) }
        .onDisappear { session.show(id, visible: false) }
        // A reused panel can present the same window in a new session.
        .id(Row(session: ObjectIdentifier(session), window: id))
    }
}
