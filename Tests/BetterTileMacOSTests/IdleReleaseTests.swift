// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileTestSupport
import Testing
@testable import BetterTileMacOS

@MainActor struct IdleReleaseTests {
    private final class Box { var busy = false; var released = 0 }

    @Test func anOpenMenuDelaysTheReleaseAndACancelStopsIt() async {
        let clock = ManualClock(), box = Box()
        let idle = IdleRelease(clock: clock.clock, isBusy: { box.busy })
        box.busy = true
        idle.start { box.released += 1 }
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(60))
        await clock.waitForSleepers(count: 1)
        #expect(box.released == 0)
        box.busy = false
        clock.advance(by: .seconds(60))
        for _ in 0..<200 where box.released == 0 { await Task.yield() }
        #expect(box.released == 1 && clock.pendingSleepCount == 0)

        idle.start { box.released += 1 }
        await clock.waitForSleepers(count: 1)
        idle.cancel()
        for _ in 0..<50 { await Task.yield() }
        clock.advance(by: .seconds(120))
        for _ in 0..<50 { await Task.yield() }
        #expect(box.released == 1 && clock.pendingSleepCount == 0)
    }
}
