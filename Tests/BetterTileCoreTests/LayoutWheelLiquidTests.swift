import Foundation
import Testing
@testable import BetterTileCore

// Grouped Medium proportions: two rings, fans beyond the outer edge.
private let twoRings = LayoutWheelLiquidLayout(outerRadius: 154, stepRadius: 91, wellRadius: 32,
                                               iconRadii: [60, 124], dropletRadius: 22)

private func vector(slot: Int, radius: Double, layout: LayoutWheelLiquidLayout = twoRings) -> BTPoint {
    let angle = layout.slotAngle(slot)
    return BTPoint(x: cos(angle) * radius, y: sin(angle) * radius)
}

private func focus(_ slot: Int, radius: Double = 124, ring: Int = 1) -> LayoutWheelLiquidInput {
    .init(pointer: vector(slot: slot, radius: radius), focus: .init(ring: ring, slot: slot))
}

private func fan(_ slot: Int, radius: Double = 197, aimed: Int? = nil) -> LayoutWheelLiquidInput.Fan {
    let angle = twoRings.slotAngle(slot)
    let options = [-0.45, 0, 0.45].map { BTPoint(x: cos(angle + $0) * radius, y: sin(angle + $0) * radius) }
    return .init(parentSlot: slot, options: options, aimedOption: aimed)
}

/// Advances until rest, returning the elapsed time, or nil after `limit`.
@discardableResult
private func settle(_ model: inout LayoutWheelLiquid, hz: Double = 120, limit: Double = 4) -> Double? {
    var elapsed = 0.0
    while elapsed < limit {
        if model.isAtRest { return elapsed }
        model.advance(1 / hz)
        elapsed += 1 / hz
    }
    return model.isAtRest ? elapsed : nil
}

private func outline(_ rim: LayoutWheelLiquidRim) -> [Double] {
    (0..<LayoutWheelLiquidRim.sampleCount).map { rim.displacement(at: LayoutWheelLiquidRim.angle(ofSample: $0)) }
}

/// One scripted gesture: open, sweep every slot, stretch, open a fan, aim a
/// child, leave the fan, and release. Returns every frame's model.
private func scriptedGesture(hz: Double, reduceMotion: Bool = false,
                             ending: LayoutWheelLiquid.Ending = .commit) -> [LayoutWheelLiquid] {
    var model = LayoutWheelLiquid(layout: twoRings, reduceMotion: reduceMotion)
    var frames: [LayoutWheelLiquid] = []
    var time = 0.0
    func run(until end: Double, _ input: (Double) -> LayoutWheelLiquidInput?) {
        while time < end - 1e-9 {
            if let next = input(time) { model.update(next) }
            model.advance(1 / hz)
            time += 1 / hz
            frames.append(model)
        }
    }
    model.open()
    run(until: 0.3) { _ in nil }
    run(until: 1.3) { time in
        let slot = Int((time - 0.3) / 0.125) % 8
        return focus(slot, ring: slot % 2)
    }
    run(until: 1.8) { time in
        .init(pointer: vector(slot: 2, radius: 124 + 300 * (time - 1.3)), focus: .init(ring: 1, slot: 2))
    }
    run(until: 2.4) { _ in .init(pointer: vector(slot: 2, radius: 124), focus: .init(ring: 1, slot: 2), fan: fan(2)) }
    run(until: 2.8) { _ in .init(pointer: vector(slot: 2, radius: 197), focus: .init(ring: 1, slot: 2), fan: fan(2, aimed: 1)) }
    run(until: 3.2) { _ in focus(6) }
    if ending == .commit { model.release() } else { model.cancel() }
    run(until: 4.2) { _ in nil }
    return frames
}

// MARK: - Springs

@Suite struct LayoutWheelLiquidSpringTests {

}

// MARK: - Rim

@Suite struct LayoutWheelLiquidRimTests {

}

// MARK: - Model

@Suite struct LayoutWheelLiquidModelTests {
    @Test func openComesToRestAndRestIsAFixedPoint() {
        var model = LayoutWheelLiquid(layout: twoRings)
        #expect(model.isAtRest) // Closed: nothing to draw.
        model.open()
        #expect(!model.isAtRest)
        let opened = settle(&model)
        #expect(opened.map { $0 < 0.6 } == true)
        #expect(model.opacity == 1 && model.scale == 1)
        model.update(focus(3))
        #expect(!model.isAtRest)
        #expect(settle(&model).map { $0 < 2 } == true)
        let resting = model
        for _ in 0..<120 { model.advance(1 / 120) }
        #expect(model == resting)
        // Pointer motion inside the same slot changes nothing that is drawn.
        model.update(.init(pointer: vector(slot: 3, radius: 110), focus: .init(ring: 1, slot: 3)))
        #expect(model.isAtRest)
        // A new slot wakes it.
        model.update(focus(4))
        #expect(!model.isAtRest)
    }

    @Test func releasePopsTheSelectionThenFades() {
        var model = LayoutWheelLiquid(layout: twoRings)
        model.open()
        model.update(focus(6))
        settle(&model)
        model.release()
        #expect(model.phase == .closing(.commit))
        var peak = 0.0, largest = 0.0, elapsed = 0.0
        while model.phase != .closed, elapsed < 1 {
            model.advance(1 / 120)
            elapsed += 1 / 120
            peak = max(peak, model.magnet(ring: 1, slot: 6))
            largest = max(largest, model.scale)
        }
        #expect(peak > 1.15)
        #expect(largest > 1.005)
        #expect(model.phase == .closed && model.isAtRest)
        #expect(elapsed < 0.45)
        // A closed wheel ignores input and time.
        let closed = model
        model.update(focus(1)); model.advance(1 / 60)
        #expect(model == closed)
    }

    @Test func reduceMotionHasNoRingingNoStretchAndShortFades() {
        let frames = scriptedGesture(hz: 120, reduceMotion: true)
        for frame in frames {
            #expect(outline(frame.outer).allSatisfy { $0 == 0 })
            #expect(frame.scale == 1)
            for ring in 0..<2 { for slot in 0..<8 { #expect(frame.magnet(ring: ring, slot: slot) <= 1 + 1e-12) } }
            for drop in frame.droplets {
                #expect(drop.ovalCosine.value == 0 && drop.ovalSine.value == 0)
                #expect(abs(hypot(drop.center.x, drop.center.y) - 197) < 1e-9)
            }
        }
        // Open and both endings are fades of at most about a tenth of a second.
        var model = LayoutWheelLiquid(layout: twoRings, reduceMotion: true)
        model.open()
        #expect(settle(&model).map { $0 <= 0.13 } == true)
        model.update(focus(1))
        #expect(settle(&model).map { $0 <= 0.2 } == true)
        model.cancel()
        var elapsed = 0.0
        while model.phase != .closed, elapsed < 1 { model.advance(1 / 120); elapsed += 1 / 120 }
        #expect(elapsed <= 0.13)
        let commit = scriptedGesture(hz: 120, reduceMotion: true, ending: .commit)
        #expect(commit.last?.phase == .closed)
    }

}
