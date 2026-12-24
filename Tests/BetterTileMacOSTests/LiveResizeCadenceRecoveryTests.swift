import AppKit
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

/// Replays tick-time sequences through the linked-resize rate rule. Times
/// are seconds of main-thread work per consumed sample.
@Suite struct LiveResizeCadenceRecoveryTests {
    /// Feeds each time and returns the rate after every tick.
    private func replay(_ cadence: inout LiveResizeCadence, _ times: [Double], lag: Bool? = nil) -> [Int] {
        times.map { seconds in
            cadence.observe(seconds: seconds, readbackLag: lag)
            return cadence.preferred
        }
    }

    private func repeated(_ seconds: Double, _ count: Int) -> [Double] { Array(repeating: seconds, count: count) }

    @Test func liveResizeKeepsItsOneWayLimit() {
        var cadence = LiveResizeCadence(displayMaximum: 120)
        _ = replay(&cadence, [0.006, 0.006])
        #expect(replay(&cadence, repeated(0.001, 600)).allSatisfy { $0 == 60 })
    }

    @Test func aBorderlineApplicationSwitchesRarely() {
        // Alternating bursts: 1 s of light ticks, then two heavy ticks.
        // A one-way limit would stay at 60 Hz after the first pair; a rule
        // without back-off would switch on every burst.
        var cadence = LiveResizeCadence(displayMaximum: 120, recovers: true)
        var switches = 0
        var last = cadence.preferred
        for _ in 0..<10 {
            for seconds in repeated(0.002, 60) + [0.007, 0.007] {
                cadence.observe(seconds: seconds)
                if cadence.preferred != last { switches += 1; last = cadence.preferred }
            }
        }
        // The first three drops return within a burst (30, then 60 calm
        // ticks). The fourth needs 120, longer than a burst, so the rate
        // stays at 60 Hz instead of switching twice a second.
        #expect(switches == 5)
        #expect(cadence.drops == 3)
        #expect(cadence.preferred == 60)
    }
}

/// A linked gesture on a 120 Hz display drops to 60 Hz on slow ticks and
/// returns once its ticks have headroom again, through the display link
/// that paces it.
@Test(.macOSTestApplication) @MainActor func linkedResizeReturnsToTheDisplayRateAfterSlowTicks() {
    final class TickClock {
        var cost = 0.002
        var time = 0.0
        var isStart = true
        func now() -> Double {
            defer { isStart.toggle() }
            if isStart { time += 1.0 / 60; return time }
            return time + cost
        }
    }
    let clock = TickClock()
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    system.focusedWindowID = system.windows[0].id
    var configuration = BetterTileConfiguration()
    configuration.linkedResizeEnabled = true
    let ticks = ResizeDisplayLink(automatic: false, maximumRate: { _ in 120 }, now: clock.now)
    let controller = LinkedResizeController(
        coordinator: WindowCoordinator(system: system), configuration: configuration, displayTicks: ticks
    )
    controller.addGlobalMonitor = { _, _ in NSObject() }
    controller.removeEventMonitor = { _ in }
    controller.isEnabledForDisplay = { _ in true }
    controller.setUsesSharedGestureEvents(true)
    func send(_ kind: GlobalGestureEventKind) {
        controller.handleSharedGestureEvent(
            GlobalGestureEvent(kind: kind, position: BTPoint(x: 500, y: 400), button: 0, modifiers: [], timestamp: 1)
        )
    }
    var width = 500.0
    func tick() {
        width += 1
        system.windows[0].frame.size.width = width
        send(.leftMouseDragged)
        ticks.fire()
    }

    send(.leftMouseDown)
    tick()
    #expect(ticks.cadence?.preferred == 120)
    clock.cost = 0.020
    tick()
    #expect(ticks.cadence?.preferred == 60)
    clock.cost = 0.002
    for _ in 1..<LiveResizeCadence.recoveryTicks { tick() }
    #expect(ticks.cadence?.preferred == 60)
    tick()
    #expect(ticks.cadence?.preferred == 120)
    #expect(system.windows[1].frame.minX == width)
    send(.leftMouseUp)
    #expect(ticks.cadence == nil)
}
