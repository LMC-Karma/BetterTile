import AppKit
import BetterTileCore
@testable import BetterTileMacOS
import Testing
import SwiftUI
@testable import BetterTileApp

@Suite(.appTestApplication) @MainActor struct PaneRequestStatusTests {

    @Test func unresolvedCreationTokensKeepTheirOriginalArrivalOrder() {
        var arrivals = ApplicationRequestArrivalOrder()
        let earlier = WindowID(rawValue: "z-earlier")
        let later = WindowID(rawValue: "a-later")
        arrivals.created(id: nil, token: 10)
        arrivals.created(id: later, token: 11)
        arrivals.resolve(earlier, token: 10)
        #expect(arrivals.ids == [earlier, later])
    }

}

@Test(.appTestApplication, arguments: ["unrecorded", "desktopChanged"]) @MainActor
func paneRequestSecurityAutomaticArrivalRejectsUnrequestedWindows(reason: String) {
    let display = DisplayID(rawValue: "test")
    let space = NativeSpaceID(rawValue: 1)
    let window = WindowSnapshot(id: WindowID(rawValue: "new"), processIdentifier: 42,
        bundleIdentifier: "test.app", frame: BTRect(x: 0, y: 0, width: 400, height: 300), displayID: display)
    let observation = NativeDesktopObservation(currentSpaceByDisplay: [display: NativeSpaceID(rawValue: 2)],
        knownSpacesByDisplay: [display: [space, NativeSpaceID(rawValue: 2)]], windowMembership: [window.id: [space]])
    #expect(PaneApplicationRequest.automaticArrival(in: [window], applicationID: "test.app", processIdentifier: 42,
        baseline: [], displayID: display, spaceID: space, observation: reason == "desktopChanged" ? observation : nil,
        arrivalOrder: reason == "unrecorded" ? [] : [window.id], createdAfterRequest: [window.id]) == nil)
}

@Test(.appTestApplication, arguments: ["valid", "pid", "bundle", "baseline", "uncreated", "unrecorded", "display", "desktop", "multiSpace",
    "hidden", "minimized", "fullscreen", "floating", "immovable", "fixed", "fullscreenSpace"]) @MainActor
func paneRequestSecurityAutomaticArrivalEnforcesEveryFilter(reason: String) {
    let display = DisplayID(rawValue: "test")
    let space = NativeSpaceID(rawValue: 1)
    let otherSpace = NativeSpaceID(rawValue: 2)
    var window = WindowSnapshot(id: WindowID(rawValue: "candidate"), processIdentifier: reason == "pid" ? 43 : 42,
        bundleIdentifier: reason == "bundle" ? "other.app" : "test.app",
        frame: BTRect(x: 0, y: 0, width: 400, height: 300), displayID: reason == "display" ? .init(rawValue: "other") : display)
    window.isHidden = reason == "hidden"; window.isMinimized = reason == "minimized"
    window.isFullScreen = reason == "fullscreen"; window.isFloating = reason == "floating"
    window.constraints.isMovable = reason != "immovable"; window.constraints.isResizable = reason != "fixed"
    let membership: Set<NativeSpaceID> = reason == "desktop" ? [otherSpace] : reason == "multiSpace" ? [space, otherSpace] : [space]
    let observation = NativeDesktopObservation(currentSpaceByDisplay: [display: space],
        knownSpacesByDisplay: [display: [space, otherSpace]], windowMembership: [window.id: membership],
        fullscreenSpaceIDs: reason == "fullscreenSpace" ? [space] : [])
    let arrival = PaneApplicationRequest.automaticArrival(in: [window], applicationID: "test.app", processIdentifier: 42,
        baseline: reason == "baseline" ? [window.id] : [], displayID: display, spaceID: space, observation: observation,
        arrivalOrder: reason == "unrecorded" ? [] : [window.id], createdAfterRequest: reason == "uncreated" ? [] : [window.id])
    #expect(arrival?.id == (reason == "valid" ? window.id : nil))
}
