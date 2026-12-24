import Foundation
import Testing
@testable import BetterTileCore

private let groupedGeometry = LayoutWheelFanGeometry(
    wheel: LayoutWheelGeometry(hubRadius: 26, innerRingOuterRadius: 88, outerRingInnerRadius: 94)!,
    innerRadius: 164, outerRadius: 230)
private func groupedVector(_ sector: LayoutWheelSector, radius: Double = 124) -> BTPoint {
    let angle = Double(sector.rawValue) * .pi / 4
    return BTPoint(x: sin(angle) * radius, y: -cos(angle) * radius)
}

@Test func groupedLegacyStyleLiteralKeepsEverySavedField() throws {
    // Literal pre-style fixture, with a user Empty and a hidden outer assignment.
    let fixture = Data(#"{"innerSlots":[null,{"windowAction":{"_0":"rightHalf"}},null,null,null,null,null,null],"isEnabled":true,"keyboardModifiers":7,"keyboardTriggerEnabled":true,"levelCount":1,"middleClickTriggerEnabled":false,"outerSlots":[{"repairBento":{}},null,null,null,null,null,null,null],"scale":0.85}"#.utf8)
    let wheel = try JSONDecoder().decode(LayoutWheelConfiguration.self, from: fixture)
    #expect(wheel.style == .custom)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let migrated = try encoder.encode(wheel)
    let originalFields = try #require(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    var migratedFields = try #require(JSONSerialization.jsonObject(with: migrated) as? [String: Any])
    for key in ["appearance", "groupOverrides", "groupedInnerSlots", "slotDefaults", "triggers"] {
        migratedFields.removeValue(forKey: key)
    }
    #expect(NSDictionary(dictionary: originalFields).isEqual(to: migratedFields))
    var grouped = wheel
    grouped.style = .grouped
    #expect(try JSONDecoder().decode(LayoutWheelConfiguration.self, from: encoder.encode(grouped)) == grouped)
    #expect(grouped.effectiveLevelCount == .one)
    grouped.style = .custom
    #expect(try encoder.encode(grouped) == migrated)
}

@Test func groupedFlickVersusRestAndMovingRestOrigin() {
    var state = LayoutWheelFanState()
    state.update(vector: groupedVector(.top), at: 0, geometry: groupedGeometry)
    #expect(state.phase == .hovering(.top, deadline: 0.2))
    state.update(vector: groupedVector(.top, radius: 1000), at: 0.05, geometry: groupedGeometry)
    #expect(state.release() == .windowAction(.maximize)) // Beyond every ring still selects by direction.
    state.update(vector: groupedVector(.top), at: 1, geometry: groupedGeometry)
    state.update(vector: groupedVector(.top, radius: 132), at: 1.19, geometry: groupedGeometry)
    state.update(vector: groupedVector(.top, radius: 132), at: 1.38, geometry: groupedGeometry)
    #expect(state.openSector == nil)
    state.update(vector: groupedVector(.top, radius: 132), at: 1.4, geometry: groupedGeometry)
    #expect(state.openSector == .top)
    #expect(state.optionIndex == nil) // Opening never selects a child.
    #expect(state.release() == .windowAction(.maximize))
}

@Test func groupedSectorHysteresisHubEscapeAndDisabledLayout() {
    var state = LayoutWheelFanState()
    state.update(vector: groupedVector(.top), at: 0, geometry: groupedGeometry)
    let angle = Double.pi / 8
    state.update(vector: BTPoint(x: sin(angle + 0.01) * 124, y: -cos(angle + 0.01) * 124), at: 0.1, geometry: groupedGeometry)
    #expect(state.selection?.sector == .top)
    state.update(vector: BTPoint(x: sin(angle + 0.08) * 124, y: -cos(angle + 0.08) * 124), at: 0.2, geometry: groupedGeometry)
    #expect(state.selection?.sector == .topRight)
    state.update(vector: BTPoint(x: 0, y: 0), at: 0.3, geometry: groupedGeometry)
    #expect(state.release() == nil)
    state.update(vector: groupedVector(.bottomLeft), at: 1, geometry: groupedGeometry, layoutAvailable: false)
    state.update(vector: groupedVector(.bottomLeft), at: 2, geometry: groupedGeometry, layoutAvailable: false)
    #expect(state.openSector == nil)
    #expect(state.release() == nil)
    state.update(vector: groupedVector(.top), at: 3, geometry: groupedGeometry)
    state.handleKey(.escape)
    #expect(state.release() == nil)
}

@Test func groupedKeyboardCanOpenAndSelectFansWithoutPointerTime() {
    var state = LayoutWheelFanState()
    state.handleKey(.nextSector) // Inner Top.
    state.handleKey(.outerRing)
    state.handleKey(.outerRing)
    #expect(state.openSector == .top)
    #expect(state.optionIndex == nil)
    state.handleKey(.nextSector)
    #expect(state.release() == .windowAction(.almostMaximize))
}

@Test(arguments: [LayoutWheelSector.top, .bottomRight])
func groupedStationaryReleaseKeepsParentAfterFanReveal(_ sector: LayoutWheelSector) {
    var state = LayoutWheelFanState()
    let resting = groupedVector(sector, radius: 197)
    state.update(vector: resting, at: 0, geometry: groupedGeometry)
    state.update(vector: resting, at: 0.2, geometry: groupedGeometry)
    #expect(state.openSector == sector)
    // Mouse-up supplies another sample, even when the pointer never moved.
    state.update(vector: resting, at: 0.3, geometry: groupedGeometry)
    #expect(state.optionIndex == nil)
    #expect(state.release() == LayoutWheelGroup.at(sector).quickAction)
}

