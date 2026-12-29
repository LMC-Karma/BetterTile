// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing

@Suite struct NativeDesktopMotionTests {
    private let left = DisplayID(rawValue: "left"), right = DisplayID(rawValue: "right")
    private func space(_ id: UInt64) -> NativeSpaceID { .init(rawValue: id) }
    /// The left display has desktops 1 to 3 and shows 1. The right one has 5 and 6 and shows 5.
    private var desktops: NativeDesktopObservation {
        .init(currentSpaceByDisplay: [left: space(1), right: space(5)],
              knownSpacesByDisplay: [left: [space(1), space(2), space(3)], right: [space(5), space(6)]])
    }
    private func motion(_ windows: [Set<UInt64>]) -> [DisplayID: NativeDesktopMotion] {
        desktops.motion(ofWindowsOnScreen: windows.map { Set($0.map(space)) })
    }

    @Test func desktopsThatStandStillHaveNoMotion() {
        #expect(motion([[1], [1], [5]]).isEmpty)
        // A window on every desktop is on screen too.
        #expect(motion([[1], [5], [1, 2, 3, 5, 6]]).isEmpty)
    }

    @Test func onlyAMissingWindowOfThisDesktopCanShowDeparture() {
        let player = WindowID(rawValue: "player"), old = WindowID(rawValue: "leaving"), sticky = WindowID(rawValue: "sticky")
        var observation = desktops
        observation.windowMembership = [player: [space(5)], old: [space(1)], sticky: [space(5), space(6)]]
        let empty = motion([])
        #expect(observation.checkingForDepartures(empty) { _ in false } == empty)
        #expect(observation.checkingForDepartures(empty) { $0 == sticky } == empty)
        #expect(observation.checkingForDepartures(empty) { $0 == old } == [left: .sliding, right: .unclear])
        let incoming = motion([[2], [5]])
        #expect(observation.checkingForDepartures(incoming) { _ in false } == incoming)
    }

    @Test func aWindowOfTheNextDesktopShowsTheSlide() {
        #expect(motion([[1], [2], [5]]) == [left: .sliding])
        // The windows of the old desktop can be gone already.
        #expect(motion([[2], [5]]) == [left: .sliding])
        #expect(motion([[1], [6]]) == [right: .sliding])
        #expect(motion([[3], [6]]) == [left: .sliding, right: .sliding])
    }

    @Test func anEmptyDesktopIsUnclear() {
        #expect(motion([[5]]) == [left: .unclear])
        #expect(motion([]) == [left: .unclear, right: .unclear])
        #expect(motion([[5], [1, 2, 3, 5, 6]]) == [left: .unclear], "A window on every desktop says nothing about this one")
    }
}
