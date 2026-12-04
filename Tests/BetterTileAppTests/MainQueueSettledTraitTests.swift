import Testing

/// The hold has a bound. When the main queue never keeps up, the test still starts.
@Test(.appTestApplication)
func aMainQueueHoldStopsWaitingAtItsLimit() async {
    let hold = await MainQueueSettling.wait(waitLimit: .zero)
    #expect(!hold.settled)
    #expect(hold.waited < .seconds(1))
}
