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
    private let capture: Capture?
    @ObservationIgnored var titleBarHeight: (@MainActor (WindowID, CGRect) async -> CGFloat)?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var visible: [WindowID: Int] = [:]
    @ObservationIgnored private var waiting: [WindowID] = []
    @ObservationIgnored private var retries: [WindowID] = []
    @ObservationIgnored private var generation = 0
    private var closed = false

    init(access: WindowPreviewAccess, targets: [WindowID: Target],
         verify: @escaping @MainActor (WindowID, Target) -> Bool,
         capture: Capture? = nil) {
        self.access = access
        self.targets = targets
        self.verify = verify
        self.capture = capture
        access.track(self)
    }

    func hasTarget(_ id: WindowID) -> Bool {
        guard !closed, let target = targets[id] else { return false }
        return target.otherDesktop == nil || access.includeOtherDesktops
    }

    func show(_ id: WindowID, visible shown: Bool) {
        if shown {
            guard hasTarget(id), visible[id] == nil else { return }
            // Each appearance gets its own token. Scrolling a different row
            // past the edge cannot invalidate a still-visible snapshot.
            generation += 1
            visible[id] = generation
            waiting.append(id)
            schedule()
        } else {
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
        pending = Task { [weak self] in
            defer {
                // A cancelled system request can finish after the list refills.
                // Wait for it to exit before starting another pair of workers.
                self?.pending = nil
                self?.schedule()
            }
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            await self?.load()
        }
    }

    private func load() async {
        guard !Task.isCancelled, hasWork else { return }
        let granted = await access.refreshForCapture()
        guard !Task.isCancelled, !closed else { return }
        guard granted else { close(); return }
        if watchdog == nil {
            watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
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
                        guard let id = current(target) else { return 0 }
                        return await titleBarHeight(id, frame)
                    }
                } else {
                    inset = nil
                }
                await WindowThumbnailProvider().images(for: batch, shouldCapture: { current($0) != nil },
                                                       titleBarHeight: inset, receive: receive)
            }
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
        waiting.removeAll()
        retries.removeAll()
        images.removeAll()
    }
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
            } else {
                fallback.resizable().scaledToFit().frame(width: 28, height: 28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
