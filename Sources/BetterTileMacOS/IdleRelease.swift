// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore

/// Lets go of something that stayed unused for a while. Each wait runs once, so nothing repeats at rest.
@MainActor public final class IdleRelease {
    private let delay: Duration
    private let clock: BetterTileClock
    private let isBusy: @MainActor () -> Bool
    private var wait: Task<Void, Never>?

    /// An open menu runs its own event loop, which this waits out.
    public init(after delay: Duration = .seconds(60), clock: BetterTileClock = .live,
                isBusy: @escaping @MainActor () -> Bool = { RunLoop.main.currentMode == .eventTracking }) {
        self.delay = delay
        self.clock = clock
        self.isBusy = isBusy
    }

    deinit { wait?.cancel() }

    /// Starts the wait again.
    public func start(_ release: @escaping @MainActor () -> Void) {
        wait?.cancel()
        wait = Task { @MainActor [clock, delay, isBusy] in
            repeat {
                do { try await clock.sleep(for: delay) } catch { return }
            } while isBusy()
            guard !Task.isCancelled else { return }
            release()
        }
    }

    public func cancel() {
        wait?.cancel()
        wait = nil
    }
}
