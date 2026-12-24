import BetterTileCore
import Foundation
import Testing

@Suite struct SpringMotionFrameTests {
    private let start = BTRect(x: 100, y: 200, width: 600, height: 400)
    private let target = BTRect(x: 1100, y: 40, width: 1280, height: 1400)

    @Test func neverPassesTheTarget() {
        var spring = SpringMotionFrame(from: start, to: target)
        for _ in 0..<2400 {
            spring.advance(1.0 / 2400)
            #expect(spring.frame.maxX <= target.maxX && spring.frame.maxY <= target.maxY && spring.frame.minY >= target.minY)
        }
    }

    @Test func aNewTargetKeepsThePositionAndVelocity() {
        var spring = SpringMotionFrame(from: start, to: target)
        for _ in 0..<8 { spring.advance(1.0 / 120) }
        let frame = spring.frame
        let velocity = spring.velocity
        #expect(velocity[0] > 1000)

        let next = BTRect(x: 100, y: 700, width: 640, height: 480)
        spring.retarget(next)
        #expect(spring.frame == frame)
        #expect(spring.velocity == velocity)
        #expect(spring.target == next)

        // The picture first keeps flying the old way, then turns: no jump.
        let step = 1.0 / 12_000
        spring.advance(step)
        #expect(abs(spring.frame.minX - (frame.minX + velocity[0] * step)) < 0.05)
        #expect(spring.frame.minX > frame.minX)
        #expect(abs(spring.frame.size.height - (frame.size.height + velocity[3] * step)) < 0.05)

        var time = step
        while !spring.isSettled(), time < 2 {
            spring.advance(1.0 / 120)
            time += 1.0 / 120
        }
        #expect(time < 0.6)
        #expect(spring.frame.approximatelyEquals(next, tolerance: 0.5))
    }

}

@Suite struct SpringMotionSessionTests {
    private let first = WindowID(rawValue: "first")
    private let second = WindowID(rawValue: "second")
    private let firstStart = BTRect(x: 100, y: 100, width: 600, height: 400)
    private let firstTarget = BTRect(x: 0, y: 25, width: 1280, height: 1415)
    private let secondStart = BTRect(x: 900, y: 300, width: 500, height: 500)
    private let secondTarget = BTRect(x: 1280, y: 25, width: 1280, height: 1415)
    private let frame = 1.0 / 120

    private func session() -> SpringMotionSession {
        SpringMotionSession(windows: [
            .init(id: first, from: firstStart, to: firstTarget),
            .init(id: second, from: secondStart, to: secondTarget),
        ])
    }

    /// Runs the flight up to the first landing read.
    /// - Returns: Its length in seconds.
    @discardableResult
    private func fly(_ session: inout SpringMotionSession) -> Double {
        let time = session.remainingFlight
        let answer1 = session.advance(by: time)
        #expect(answer1)
        return time
    }

    private var landedFrames: [WindowID: BTRect] { [first: firstTarget, second: secondTarget] }

    @Test func liftsWhenEveryWindowHasLanded() {
        var session = session()
        fly(&session)
        #expect(session.phase == .landing(elapsed: 0) && session.remainingFlight == 0)
        #expect(session.frames.map(\.frame) == [firstTarget, secondTarget])
        session.observe(landedFrames)
        #expect(session.isFinished)
    }

    @Test func aWindowThatMovedButKeptItsOldSizeHoldsTheOverlay() {
        // Some applications apply the position at once and the size later.
        var timing = SpringMotionSession.Timing()
        timing.stallTime = 10
        var session = SpringMotionSession(windows: [.init(id: first, from: firstStart, to: firstTarget)], timing: timing)
        fly(&session)
        let late = BTRect(x: firstTarget.minX, y: firstTarget.minY, width: 600, height: 400)
        for _ in 0..<2 {
            session.observe([first: late])
            #expect(!session.isFinished)
            let answer6 = session.advance(by: frame)
            #expect(answer6)
        }
        session.observe([first: firstTarget])
        #expect(session.isFinished)
    }

    @Test func aWindowThatStoppedShortLiftsAfterTwoEqualReads() {
        // A window at its minimum size never reaches the frame. The flight
        // already took longer than the 0.25 s refusal delay.
        var session = session()
        fly(&session)
        let clamped = BTRect(x: 0, y: 25, width: 1400, height: 1415)
        session.observe([first: clamped, second: secondTarget])
        #expect(!session.isFinished)
        let answer7 = session.advance(by: frame)
        #expect(answer7)
        session.observe([first: clamped, second: secondTarget])
        #expect(session.isFinished)
    }

    @Test func liftsAtTheTimeoutWhenAWindowNeverLands() {
        var session = session()
        fly(&session)
        var waited = 0.0
        var width = 2000.0
        while !session.isFinished, waited < 2 {
            // The frame changes on every read, so it never counts as stalled.
            width -= 1
            session.observe([first: BTRect(x: 0, y: 25, width: width, height: 1415), second: secondTarget])
            _ = session.advance(by: frame)
            waited += frame
        }
        #expect(abs(waited - 0.5) < 0.01)
    }

    @Test func aClosedWindowDoesNotHoldTheOverlay() {
        var session = session()
        fly(&session)
        session.observe([second: secondTarget])
        #expect(session.isFinished)
    }

    @Test func aRetargetContinuesFromThePlaceAndSpeedOfThePicture() throws {
        var session = session()
        _ = session.advance(by: 10 * frame)
        let before = try #require(session.spring(of: first))
        let next = BTRect(x: 0, y: 25, width: 853, height: 1415)
        let answer10 = session.retarget([first: next])
        #expect(answer10)
        #expect(session.frames[0].frame == before.frame)
        #expect(session.spring(of: first)?.velocity == before.velocity)
        #expect(session.path.frames[first]?.first == before.frame)
        #expect(session.path.frames[first]?.last == next)
        // The other window keeps its own flight.
        #expect(session.targets == [first: next, second: secondTarget])
        fly(&session)
        #expect(session.frames.map(\.frame) == [next, secondTarget])
    }

}

@Suite struct SpringMotionCoverTests {
    private let display = BTRect(x: 0, y: 0, width: 2560, height: 1440)
    private let second = BTRect(x: 2560, y: 0, width: 1920, height: 1080)

    @Test func theRegionStaysOnItsDisplay() {
        let region = SpringMotionCover.region(for: [BTRect(x: 0, y: 25, width: 1280, height: 1415)], on: display)
        #expect(region == BTRect(x: 0, y: 0, width: 1328, height: 1440))
    }

    @Test func aTargetAcrossTwoDisplaysGetsARegionOnEach() {
        let target = BTRect(x: 2400, y: 100, width: 400, height: 300)
        #expect(SpringMotionCover.region(for: [target], on: display, margin: 0)
            == BTRect(x: 2400, y: 100, width: 160, height: 300))
        #expect(SpringMotionCover.region(for: [target], on: second, margin: 0)
            == BTRect(x: 2560, y: 100, width: 240, height: 300))
    }

}
