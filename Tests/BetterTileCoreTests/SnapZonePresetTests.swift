import Testing
@testable import BetterTileCore

@Suite struct SnapZonePresetTests {

    @Test func reachClampsAtBothEnds() {
        let value = SnapZoneActivation(edge: 12, cornerExtension: 84)
        #expect(value.reachRange == 28...172)
        #expect(value.settingReach(1) == .init(edge: 12, cornerExtension: 16))
        #expect(value.settingReach(200) == .init(edge: 12, cornerExtension: 160))
        #expect(value.settingReach(96) == value)
        #expect(value.settingReach(96.25).reach == 96.25)
    }

    @Test func largerEdgeRaisesReachAtTheLowerLimit() {
        let value = SnapZoneActivation(edge: 31, cornerExtension: 16)
        #expect(value.reach == 47)
        #expect(value.settingEdge(40) == .init(edge: 40, cornerExtension: 16))
        #expect(value.settingEdge(40).reach == 56)
    }

    @Test func edgeChangesPreserveReachWithinTheNewRange() {
        let value = SnapZoneActivation(edge: 12, cornerExtension: 84)
        #expect(value.settingEdge(20) == .init(edge: 20, cornerExtension: 76))
        #expect(value.settingEdge(3) == .init(edge: 3, cornerExtension: 93))
        #expect(value.settingEdge(0).edge == 1)
        #expect(value.settingEdge(50).edge == 40)
    }
}
