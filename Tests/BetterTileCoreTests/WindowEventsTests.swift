import Testing
@testable import BetterTileCore

@Test func windowEventBufferRetainsPendingAndLaterEventsUntilAcknowledged() {
    let first = WindowID(rawValue: "first")
    let later = WindowID(rawValue: "later")
    var buffer = WindowEventBuffer()
    buffer.record(WindowSystemEvent(kind: .moved, windowID: first, processIdentifier: 1))

    let pending = buffer
    #expect(buffer.frameEventWindowIDs == [first])
    buffer.record(WindowSystemEvent(kind: .resized, windowID: later, processIdentifier: 2))
    buffer.acknowledge(pending)

    #expect(buffer.frameEventWindowIDs == [later])
    #expect(buffer.resizedWindowIDs == [later])
}

@Test func windowEventProcessingWaitsForAnActiveGestureAndDrainsOnceAfterward() {
    let source = WindowID(rawValue: "source")
    var buffer = WindowEventBuffer()
    buffer.record(WindowSystemEvent(kind: .resized, windowID: source, processIdentifier: 1))

    #expect(!buffer.isReadyForProcessing(isGestureActive: true, isStabilizingSpace: false))
    #expect(buffer.frameEventWindowIDs == [source])
    #expect(buffer.isReadyForProcessing(isGestureActive: false, isStabilizingSpace: false))
    _ = buffer.drain()
    #expect(!buffer.isReadyForProcessing(isGestureActive: false, isStabilizingSpace: false))
}
