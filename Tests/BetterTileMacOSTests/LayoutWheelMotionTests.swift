import AppKit
import SwiftUI
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor final class WheelTestClock: LayoutWheelFrameClock {
    private(set) var isRunning = false
    private(set) var starts = 0
    var callback: ((Double) -> Void)?
    var time = 0.0
    func start(on view: NSView, tick: @escaping (Double) -> Void) {
        starts += 1; isRunning = true; callback = tick
    }
    func stop() { isRunning = false; callback = nil }
    func frame(hz: Double = 60) { time += 1 / hz; callback?(time) }
    func settle(hz: Double = 60) {
        for _ in 0..<240 where isRunning { frame(hz: hz) }
    }
}

@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelMotionTests {
    @Test func retargetingKeepsVelocityAndTakesShortestAngle() {
        var motion = LayoutWheelMotion()
        let geometry = LayoutWheelMetrics.grouped.fanGeometry
        motion.retarget(selection: .init(ring: .outer, sector: .left), fan: .init(), geometry: geometry, reduceMotion: false)
        motion.advance(1 / 60)
        let id = LayoutWheelItemID.sector(.init(ring: .outer, sector: .left))
        let before = motion.highlights[id]?.velocity
        motion.retarget(selection: .init(ring: .outer, sector: .bottomLeft), fan: .init(), geometry: geometry, reduceMotion: false)
        #expect(motion.highlights[id]?.velocity == before)
        #expect(abs(motion.angle.target - motion.angle.value) <= .pi / 4 + 0.001)
        let intervals: [Double] = [0, -.infinity, .nan, -1, 1000, 1 / 120]
        for dt in intervals { motion.advance(dt) }
        #expect(motion.angle.value.isFinite)
        #expect(motion.strength.value.isFinite)
        for _ in 0..<240 { motion.advance(1 / 120) }
        #expect(motion.isAtRest)
    }

}
