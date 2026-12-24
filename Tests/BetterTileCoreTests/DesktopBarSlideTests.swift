// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing

/// The Dock's real curve is unknown to BetterTile. These curves only share
/// its shape: slow start, fast middle, soft stop.
struct DesktopBarSlideTests {
    static func eased(_ t: Double) -> Double { let t = min(1, max(0, t)); return t * t * (3 - 2 * t) }

    /// Samples every 8 to 12 ms, up to 6 ms late, one in six missing,
    /// rounded to whole points of a 74-point travel.
    private struct Feed {
        var seed: UInt64
        mutating func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(UInt64(1) << 31)
        }
    }

    @Test(arguments: [60.0, 120.0], [0.25, 0.5])
    func drawnFramesStayWithTheDockAndEndExactlyAtRest(rate: Double, duration: Double) {
        for seed in 1...20 {
            for hiding in [true, false] {
                var feed = Feed(seed: UInt64(seed))
                func dock(_ t: Double) -> Double { let p = Self.eased(t / duration); return hiding ? p : 1 - p }
                var bar = DesktopBarSlide(hidden: hiding ? 0 : 1)
                var nextSample = 0.0
                var worst = 0.0, previous = bar.hidden, last = 0.0, biggestStep = 0.0
                for index in 1...Int((duration + 0.25) * rate) {
                    let frame = Double(index) / rate
                    // The callback runs one frame before the frame shows.
                    while nextSample <= frame - 1 / rate {
                        let taken = nextSample - feed.random() * 0.006
                        if feed.random() > 1.0 / 6, taken >= 0 {
                            bar.follow((dock(taken) * 74).rounded() / 74, sampled: taken, now: nextSample)
                        }
                        nextSample += 0.008 + feed.random() * 0.004
                    }
                    bar.advance(to: frame)
                    worst = max(worst, abs(bar.hidden - dock(frame)) * 74)
                    biggestStep = max(biggestStep, abs(bar.hidden - previous))
                    #expect(hiding ? bar.hidden >= previous - 0.02 : bar.hidden <= previous + 0.02, "The bar went back")
                    previous = bar.hidden
                    last = frame
                }
                #expect(bar.hidden == (hiding ? 1 : 0) && !bar.isMoving, "Not at rest \(last - duration) s after the Dock")
                // The Dock covers at most this much in one frame.
                #expect(biggestStep < 1.5 / duration / rate * 1.9)
                // 26 ms at the Dock's top speed: the age of a sample, one
                // frame of lead and one missing sample cannot be closer.
                #expect(worst < 74 * 1.5 / duration * 0.026, "Trailed by \(worst) points")
            }
        }
    }

    @Test func aStoppedDockStopsTheBarAndLostSamplesDoNotRunAway() {
        var bar = DesktopBarSlide(hidden: 0)
        for index in 0...10 { let t = Double(index) / 120; bar.follow(t, sampled: t, now: t); bar.advance(to: t + 1 / 120) }
        // No more samples: the last speed carries it only for a moment.
        for index in 12...60 { bar.advance(to: Double(index) / 120) }
        #expect(bar.hidden > 0.08 && bar.hidden < 0.16 && !bar.isMoving)
        bar.settle(to: 1, now: 0.5)
        #expect(bar.isMoving && bar.destination == 1)
        bar.finish()
        #expect(bar.hidden == 1 && !bar.isMoving)
    }

    @Test func reducedMotionOnlyFades() {
        var bar = DesktopBarSlide(hidden: 0)
        bar.follow(0.1, sampled: 1, now: 1, fades: true)
        #expect(bar.fades && bar.destination == 1)
        bar.advance(to: 1.075)
        #expect(abs(bar.hidden - 0.5) < 0.001)
        bar.follow(0.05, sampled: 1.08, now: 1.08, fades: true)
        #expect(bar.destination == 0)
        bar.advance(to: 1.3)
        #expect(bar.hidden == 0 && !bar.isMoving)
    }
}
