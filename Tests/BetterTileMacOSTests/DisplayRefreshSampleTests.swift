import AppKit
import Testing
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct DisplayRefreshSampleTests {
    @Test func aBurstDeliversOnlyItsLatestPointAtTheNextRefresh() {
        let ticks = ResizeDisplayLink(automatic: false)
        var points: [CGPoint] = []
        let sample = DisplayRefreshSample(ticks: ticks) { points.append($0) }
        for x in 0..<1000 { sample.submit(CGPoint(x: x, y: 10)) }
        #expect(points.isEmpty)
        #expect(sample.isPending)
        ticks.fire()
        #expect(points == [CGPoint(x: 999, y: 10)])
        #expect(!sample.isPending)
        for _ in 0..<100 { ticks.fire() }
        #expect(points.count == 1)
    }

    @Test func cancellationPreventsAStalePassAndAStationaryPointerDoesNoWork() {
        let ticks = ResizeDisplayLink(automatic: false)
        var passes = 0
        let sample = DisplayRefreshSample<Int>(ticks: ticks) { _ in passes += 1 }
        for _ in 0..<10 { ticks.fire() }
        #expect(passes == 0)
        sample.submit(1)
        sample.cancel()
        ticks.fire()
        #expect(passes == 0)
        sample.submit(2)
        ticks.fire()
        #expect(passes == 1)
    }

    @Test func aPendingDisplayCallbackDoesNotRetainTheSampler() {
        let ticks = ResizeDisplayLink(automatic: false)
        var passes = 0
        weak var weakSample: DisplayRefreshSample<Int>?
        do {
            let sample = DisplayRefreshSample<Int>(ticks: ticks) { _ in passes += 1 }
            weakSample = sample
            sample.submit(1)
        }
        #expect(weakSample == nil)
        ticks.fire()
        #expect(passes == 0)
    }

}
