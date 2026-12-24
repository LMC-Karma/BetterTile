import Foundation
import Testing
@testable import BetterTileCore

@Test func windowMotionDefaultsToInstantForNewAndEarlierConfigurations() throws {
    #expect(BetterTileConfiguration().windowMotion == .instant)
    // A configuration saved before the setting existed has no key.
    let earlier = try ConfigurationStore.decode(Data(#"{"schemaVersion":12,"resizeFeedbackMode":"live"}"#.utf8))
    #expect(earlier.windowMotion == .instant)
    #expect(earlier.resizeFeedbackMode == .live)
    let old = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: ["schemaVersion": 5]))
    #expect(old.windowMotion == .instant)
    let existing = try ConfigurationStore.decode(Data(#"{"schemaVersion":12,"windowMotion":"spring"}"#.utf8))
    #expect(existing.windowMotion == .spring)
}

@Test func windowMotionPolicyNamesTheFirstReasonForInstant() {
    func state(_ mode: WindowMotionMode, spring: Bool = true, reduce: Bool = false, granted: Bool = true) -> WindowMotionState {
        WindowMotionPolicy.state(mode: mode, springAvailable: spring, reducesMotion: reduce, screenRecordingAllowed: granted)
    }
    #expect(state(.spring) == .spring)
    #expect(state(.instant) == .instant(.setting))
    #expect(state(.spring, spring: false) == .instant(.springUnavailable))
    #expect(state(.spring, granted: false) == .instant(.screenRecordingNotAllowed))
    #expect(state(.spring, reduce: true) == .instant(.reduceMotion))
    // Reduce Motion wins: granting access would change nothing.
    #expect(state(.spring, reduce: true, granted: false) == .instant(.reduceMotion))
    #expect(state(.instant, reduce: true, granted: false) == .instant(.setting))
}

