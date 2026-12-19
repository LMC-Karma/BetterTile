// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Testing
@testable import BetterTileMacOS

@MainActor struct WindowRestorationTests {
    @Test func unhideWaitsForTheNextRunLoopAndStopsWhenVisible() async {
        var tick = 0
        let shown = await WindowCoordinator.waitForUnhide(wait: { tick += 1 }) { tick == 2 }
        #expect(shown)
        #expect(tick == 2)
    }

    @Test func aLostLaunchTimeoutOrCancellationCannotConfirmAnUnhide() async {
        var tick = 0
        let lost = await WindowCoordinator.waitForUnhide(wait: { tick += 1 }) { nil }
        #expect(!lost)
        #expect(tick == 1)
        let timeout = await WindowCoordinator.waitForUnhide(wait: { tick += 1 }) { false }
        #expect(!timeout)
        #expect(tick == 7)
        let cancelled = await WindowCoordinator.waitForUnhide(wait: { throw CancellationError() }) { true }
        #expect(!cancelled)
    }
}
