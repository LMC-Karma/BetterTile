import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

/// A live tick skips the windows of an application that is held as
/// unresponsive or that did not answer in time. The other windows follow.
/// A skipped window is not confirmed, so no growing window enters its
/// space until a write to it lands.
@MainActor private struct ColumnFixture {
    let system = FakeWindowSystem()
    let coordinator: WindowCoordinator
    var transaction: WindowFrameTransaction
    let top = WindowID(rawValue: "top")
    let bottom = WindowID(rawValue: "bottom")
    let right = WindowID(rawValue: "right")

    /// Two windows of different applications stacked left of the divider at
    /// x = 500, and one window right of it.
    init() throws {
        system.windows = [
            WindowSnapshot(id: top, processIdentifier: 42, frame: BTRect(x: 0, y: 0, width: 500, height: 400),
                           displayID: DisplayID(rawValue: "main")),
            WindowSnapshot(id: bottom, processIdentifier: 43, frame: BTRect(x: 0, y: 400, width: 500, height: 400),
                           displayID: DisplayID(rawValue: "main")),
            WindowSnapshot(id: right, processIdentifier: 44, frame: BTRect(x: 500, y: 0, width: 500, height: 800),
                           displayID: DisplayID(rawValue: "main")),
        ]
        coordinator = WindowCoordinator(system: system)
        guard case let .started(started) = coordinator.beginTransaction(windowIDs: [top, bottom, right]) else {
            throw WindowSystemError.operationFailed("The transaction did not start.")
        }
        transaction = started
    }

    /// Moves the divider to `x` in one live tick.
    mutating func tick(divider x: Double) -> WindowMutationOutcome {
        coordinator.applyLive(transaction: &transaction, placements: [
            Placement(windowID: top, frame: BTRect(x: 0, y: 0, width: x, height: 400)),
            Placement(windowID: bottom, frame: BTRect(x: 0, y: 400, width: x, height: 400)),
            Placement(windowID: right, frame: BTRect(x: x, y: 0, width: 1000 - x, height: 800)),
        ], validateParticipants: false)
    }

    func frame(_ id: WindowID) -> BTRect { system.windows.first { $0.id == id }!.frame }

    /// No two windows share more than a sliver.
    func hasNoOverlap() -> Bool {
        let frames = system.windows.map(\.frame)
        return frames.indices.allSatisfy { i in
            frames.indices.allSatisfy { j in i == j || !WindowCoordinator.overlaps(frames[i], frames[j]) }
        }
    }
}

@Test(.macOSTestApplication) @MainActor func aHeldApplicationSitsOutALiveTickWhileTheOthersFollow() throws {
    var fixture = try ColumnFixture()
    fixture.system.heldWindowIDs = [fixture.bottom]

    // The left column shrinks at once; the right window trails one tick.
    #expect(fixture.tick(divider: 480).isApplied)
    #expect(fixture.tick(divider: 460).isApplied)
    #expect(fixture.system.skippedIntermediateWrites == [[fixture.bottom], [fixture.bottom]])
    // The top window's application took both samples.
    #expect(fixture.frame(fixture.top).size.width == 460)
    #expect(fixture.frame(fixture.bottom).size.width == 500)
    // The right window would grow into the bottom window's space, which
    // its application has not given up. It waits.
    #expect(fixture.frame(fixture.right).minX == 500)
    #expect(fixture.system.intermediateFrameWriteCounts[fixture.right] == nil)
    #expect(fixture.hasNoOverlap())

    // The application answers again. The bottom window takes the next
    // sample; the right window follows once that write has landed.
    fixture.system.heldWindowIDs = []
    #expect(fixture.tick(divider: 440).isApplied)
    #expect(fixture.frame(fixture.bottom).size.width == 440)
    #expect(fixture.frame(fixture.right).minX == 500)
    #expect(fixture.hasNoOverlap())
    #expect(fixture.tick(divider: 440).isApplied)
    #expect(fixture.frame(fixture.right).minX == 440)
    #expect(fixture.hasNoOverlap())
}

/// A write that times out can still land later. Until a write to that
/// window succeeds, its neighbour stays out of every frame it was asked to
/// leave or take.
@Test(.macOSTestApplication) @MainActor func aTimedOutWriteHoldsTheGrowingNeighbourUntilAWriteLands() throws {
    var fixture = try ColumnFixture()
    fixture.system.timedOutIntermediateWindowIDs = [fixture.bottom]

    #expect(fixture.tick(divider: 480).isApplied)
    fixture.system.landLateIntermediateWrites()
    #expect(fixture.frame(fixture.bottom).size.width == 480)
    #expect(fixture.tick(divider: 460).isApplied)
    // The later sample did not land. The neighbour must not trust the
    // earlier one either.
    #expect(fixture.frame(fixture.bottom).size.width == 480)
    #expect(fixture.frame(fixture.right).minX == 500)
    #expect(fixture.hasNoOverlap())

    fixture.system.timedOutIntermediateWindowIDs = []
    #expect(fixture.tick(divider: 450).isApplied)
    // Its frame was unknown, so the write carried no frame hint.
    #expect(fixture.system.recordedKnownCurrentFrames[fixture.bottom]?.last == .some(nil))
    #expect(fixture.tick(divider: 450).isApplied)
    #expect(fixture.frame(fixture.bottom).size.width == 450)
    #expect(fixture.frame(fixture.right).minX == 450)
    #expect(fixture.hasNoOverlap())
}

/// A failed tick rolls back the windows it wrote. It leaves a skipped
/// window alone: that window was not written, and its application may not
/// answer a rollback write in time.
@Test(.macOSTestApplication) @MainActor func aFailedTickDoesNotRollBackASkippedWindow() throws {
    var fixture = try ColumnFixture()
    let before = fixture.system.windows.map(\.frame)
    fixture.system.heldWindowIDs = [fixture.bottom]
    // The right window's first write fails; its rollback succeeds.
    fixture.system.failedFrameWriteNumbers[fixture.right] = [1]
    let shifted = fixture.system.windows.map { Placement(windowID: $0.id, frame: $0.frame.offsetBy(dx: 0, dy: -20)) }
    guard case .failed = fixture.coordinator.applyLive(
        transaction: &fixture.transaction, placements: shifted, validateParticipants: false
    ) else { Issue.record("Expected a failed tick with a complete rollback"); return }
    #expect(!fixture.transaction.hasDegradedApply)
    #expect(fixture.system.frameWriteCounts[fixture.bottom] == nil)
    #expect(fixture.system.frameWriteCounts[fixture.top] == 2)
    #expect(fixture.system.windows.map(\.frame) == before)
}

/// The release writes every window with the full sequence, including one
/// that sat out the drag, and clears what the drag held back.
@Test(.macOSTestApplication) @MainActor func theReleaseWritesASkippedWindow() throws {
    var fixture = try ColumnFixture()
    fixture.system.heldWindowIDs = [fixture.bottom]
    #expect(fixture.tick(divider: 480).isApplied)
    #expect(fixture.tick(divider: 460).isApplied)
    fixture.system.heldWindowIDs = []
    let final = [
        Placement(windowID: fixture.top, frame: BTRect(x: 0, y: 0, width: 460, height: 400)),
        Placement(windowID: fixture.bottom, frame: BTRect(x: 0, y: 400, width: 460, height: 400)),
        Placement(windowID: fixture.right, frame: BTRect(x: 460, y: 0, width: 540, height: 800)),
    ]
    #expect(fixture.coordinator.applyLive(transaction: &fixture.transaction, placements: final).isApplied)
    #expect(fixture.system.windows.map(\.frame) == final.map(\.frame))
    // A later sample is no longer held by the bottom window.
    #expect(fixture.tick(divider: 450).isApplied)
    #expect(fixture.tick(divider: 450).isApplied)
    #expect(fixture.frame(fixture.right).minX == 450)
}

@Test(.macOSTestApplication) @MainActor func cancelRestoresALateWriteFromARejectedFirstSample() throws {
    var fixture = try ColumnFixture()
    fixture.system.timedOutIntermediateWindowIDs = [fixture.bottom]
    fixture.system.failedFrameWriteNumbers[fixture.top] = [1]
    #expect(!fixture.tick(divider: 460).isApplied)
    fixture.system.landLateIntermediateWrites()
    #expect(fixture.frame(fixture.bottom).size.width == 460)
    #expect(fixture.coordinator.cancel(transaction: fixture.transaction).isApplied)
    #expect(fixture.frame(fixture.bottom).size.width == 500)
}

@Test func slowProcessSkipsItsRemainingWindowsAfterOneTimeout() {
    let ids = ["first", "second", "third"].map { WindowID(rawValue: $0) }
    var attempted: [WindowID] = []
    var skipped: [WindowID] = []
    AccessibilityWindowSystem.writeProcessSample(ids, id: { $0 }, write: { id in
        attempted.append(id)
        return .init(windowID: id, errors: [.cannotComplete], actual: nil, elapsed: 0.1)
    }, record: { id, result in
        if result.errors.contains(.cannotComplete) { skipped.append(id) }
    })
    #expect(attempted == [ids[0]])
    #expect(skipped == ids)
}

