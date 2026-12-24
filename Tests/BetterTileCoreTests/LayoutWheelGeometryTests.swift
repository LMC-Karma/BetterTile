import Foundation
import Testing
@testable import BetterTileCore

private let wheelGeometry = LayoutWheelGeometry(
    hubRadius: 32,
    innerRingOuterRadius: 78,
    outerRingInnerRadius: 86
)!

private func wheelVector(angle: Double, radius: Double = 60) -> BTPoint {
    BTPoint(x: sin(angle) * radius, y: -cos(angle) * radius)
}

@Test func wheelDirectionsMapClockwiseFromTop() {
    let directions: [(BTPoint, LayoutWheelSector)] = [
        (BTPoint(x: 0, y: -60), .top),
        (BTPoint(x: 60, y: -60), .topRight),
        (BTPoint(x: 60, y: 0), .right),
        (BTPoint(x: 60, y: 60), .bottomRight),
        (BTPoint(x: 0, y: 60), .bottom),
        (BTPoint(x: -60, y: 60), .bottomLeft),
        (BTPoint(x: -60, y: 0), .left),
        (BTPoint(x: -60, y: -60), .topLeft),
    ]

    for (vector, sector) in directions {
        #expect(
            wheelGeometry.selection(for: vector, levelCount: .one)
                == LayoutWheelSelection(ring: .inner, sector: sector)
        )
    }
}

@Test func wheelSectorBoundariesBelongToClockwiseSector() {
    let sectorWidth = Double.pi / 4
    let epsilon = 0.000_001

    for index in LayoutWheelSector.allCases.indices {
        let boundary = (Double(index) + 0.5) * sectorWidth
        let next = LayoutWheelSector(rawValue: (index + 1) % LayoutWheelSector.allCases.count)!

        #expect(
            wheelGeometry.selection(
                for: wheelVector(angle: boundary - epsilon),
                levelCount: .one
            )?.sector.rawValue == index
        )
        #expect(
            wheelGeometry.selection(
                for: wheelVector(angle: boundary + epsilon),
                levelCount: .one
            )?.sector == next
        )
        #expect(
            wheelGeometry.selection(
                for: wheelVector(angle: boundary),
                levelCount: .one
            )?.sector == next
        )
    }
    #expect(wheelGeometry.selection(for: wheelVector(angle: -.pi / 8 + epsilon), levelCount: .one)?.sector == .top)
    #expect(wheelGeometry.selection(for: wheelVector(angle: 2 * .pi - .pi / 8 - epsilon), levelCount: .one)?.sector == .topLeft)
}

@Test func wheelTwoLevelRadiiHaveExplicitOwnership() {
    #expect(wheelGeometry.selection(for: BTPoint(x: 0, y: -32), levelCount: .two) == nil)
    #expect(
        wheelGeometry.selection(for: BTPoint(x: 0, y: -32.001), levelCount: .two)?.ring == .inner
    )
    #expect(
        wheelGeometry.selection(for: BTPoint(x: 0, y: -78), levelCount: .two)?.ring == .inner
    )
    #expect(wheelGeometry.selection(for: BTPoint(x: 0, y: -82), levelCount: .two) == nil)
    #expect(
        wheelGeometry.selection(for: BTPoint(x: 0, y: -86), levelCount: .two)?.ring == .outer
    )
    #expect(
        wheelGeometry.selection(for: BTPoint(x: 0, y: -10_000), levelCount: .two)?.ring == .outer
    )
}

@Test func wheelOneLevelIgnoresOuterRingDistances() {
    #expect(
        wheelGeometry.selection(for: BTPoint(x: 0, y: -82), levelCount: .one)?.ring == .inner
    )
    #expect(
        wheelGeometry.selection(for: BTPoint(x: 0, y: -10_000), levelCount: .one)?.ring == .inner
    )
}

/// A second display has its own origin. Clamping has to use that display's own
/// frame rather than assuming the wheel sits near zero.
@Test func clampingUsesTheDisplayTheWheelOpenedOn() {
    let secondary = BTRect(x: 1600, y: -200, width: 1280, height: 800)
    let placement = LayoutWheelPlacement.clamped(
        anchor: BTPoint(x: 2870, y: 580),
        diameter: 356,
        visibleFrame: secondary
    )

    #expect(placement.frame.maxX <= secondary.maxX)
    #expect(placement.frame.maxY <= secondary.maxY)
    #expect(placement.frame.minY >= secondary.minY)
    #expect(placement.anchor == BTPoint(x: 2870, y: 580))
}

@Test func keyboardStepsAroundTheRingAndWrapsBothWays() {
    let top = LayoutWheelSelection(ring: .inner, sector: .top)

    #expect(LayoutWheelKeyboard.selection(for: .previousSector, from: top, levelCount: .two)
        == LayoutWheelSelection(ring: .inner, sector: .topLeft))
    #expect(LayoutWheelKeyboard.selection(for: .nextSector, from: top, levelCount: .two)
        == LayoutWheelSelection(ring: .inner, sector: .topRight))

    let topLeft = LayoutWheelSelection(ring: .inner, sector: .topLeft)
    #expect(LayoutWheelKeyboard.selection(for: .nextSector, from: topLeft, levelCount: .two) == top)
}

/// One Level hides the outer ring, so no key may select it.
@Test func keyboardCannotReachTheOuterRingWithOneLevel() {
    let inner = LayoutWheelSelection(ring: .inner, sector: .right)

    #expect(LayoutWheelKeyboard.selection(for: .switchRing, from: inner, levelCount: .one) == inner)
    #expect(LayoutWheelKeyboard.selection(for: .outerRing, from: inner, levelCount: .one) == inner)
    #expect(LayoutWheelKeyboard.selection(for: .switchRing, from: inner, levelCount: .two)
        == LayoutWheelSelection(ring: .outer, sector: .right))
}

