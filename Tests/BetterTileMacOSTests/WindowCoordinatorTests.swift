import Foundation
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@Test(.macOSTestApplication) @MainActor func coordinatorAppliesActionAndRestoreThroughFakeSystem() throws {
    let system = FakeWindowSystem()
    let original = system.windows[0].frame
    let coordinator = WindowCoordinator(system: system)
    #expect(coordinator.performAction(.leftHalf))
    #expect(system.windows[0].frame.size.width == 500)
    #expect(coordinator.performAction(.restore))
    #expect(system.windows[0].frame == original)
}

@Test(.macOSTestApplication) @MainActor func placementTransactionsUseTargetedWindowSnapshots() {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let placement = Placement(
        windowID: system.windows[0].id,
        frame: BTRect(x: 0, y: 0, width: 500, height: 800)
    )

    #expect(coordinator.applyPlacements([placement]).isApplied)
    #expect(system.targetedSnapshotRequests >= 2)
}

@Test(.macOSTestApplication) @MainActor func tinyFixedSizeWindowMovesInAMultiWindowCommit() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[1].frame = BTRect(x: 800, y: 600, width: 90, height: 70)
    system.windows[1].constraints.isResizable = false
    let coordinator = WindowCoordinator(system: system)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 600, y: 300, width: 90, height: 70)),
    ]

    #expect(coordinator.applyPlacements(placements).isApplied)
    #expect(system.windows.map(\.frame) == placements.map(\.frame))
    #expect(Set(system.frameWriteCounts.keys) == Set(placements.map(\.windowID)))
}

@Test(.macOSTestApplication, arguments: [
    BTSize(width: 150, height: 70),
    BTSize(width: 90, height: 100),
    BTSize(width: 80, height: 70),
    BTSize(width: 90, height: 60),
]) @MainActor func tinyFixedSizeWindowResizeRejectsTheWholeCommit(targetSize: BTSize) {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[1].frame = BTRect(x: 800, y: 600, width: 90, height: 70)
    system.windows[1].constraints.isResizable = false
    let original = system.windows.map(\.frame)
    let fixedWindowID = system.windows[1].id
    let coordinator = WindowCoordinator(system: system)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: fixedWindowID, frame: BTRect(origin: BTPoint(x: 600, y: 300), size: targetSize)),
    ]

    #expect(coordinator.applyPlacements(placements) == .failed(
        reason: WindowSystemError.unsupportedWindow(fixedWindowID).localizedDescription
    ))
    #expect(system.windows.map(\.frame) == original)
    #expect(system.frameWriteCounts.isEmpty)
    #expect(system.frameWriteBatches.isEmpty)
}

@Test(.macOSTestApplication, arguments: [BTSize(width: 90, height: 400), BTSize(width: 600, height: 70)], [false, true])
@MainActor func tinyResizableWindowMinimumRejectsTheWholeCommit(targetSize: BTSize, keepsSize: Bool) {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    if keepsSize {
        system.windows[1].frame = BTRect(origin: system.windows[1].frame.origin, size: targetSize)
    }
    let original = system.windows.map(\.frame)
    let coordinator = WindowCoordinator(system: system)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(origin: BTPoint(x: 400, y: 200), size: targetSize)),
    ]

    #expect(coordinator.applyPlacements(placements) == .failed(
        reason: WindowSystemError.operationFailed("A window reached its minimum size.").localizedDescription
    ))
    #expect(system.windows.map(\.frame) == original)
    #expect(system.frameWriteCounts.isEmpty)
    #expect(system.frameWriteBatches.isEmpty)
}

/// A seed is another window's minimum, so it does not stop a write: the
/// write shows this window's own. A learned or reported minimum still does.
@Test(.macOSTestApplication, arguments: [MinimumSizeSource.seed, .learned, .hint])
@MainActor func onlyAnUnprovenSeedLetsAWriteGoBelowTheMinimum(source: MinimumSizeSource) {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[1].constraints.minimumSize = BTSize(width: 600, height: 400)
    system.windows[1].constraints.minimumSizeSource = source
    let coordinator = WindowCoordinator(system: system)
    let placement = Placement(windowID: system.windows[1].id, frame: BTRect(x: 400, y: 200, width: 300, height: 300))

    let outcome = coordinator.applyPlacements([placement])
    if source == .seed {
        #expect(outcome == .applied)
    } else {
        #expect(outcome == .failed(
            reason: WindowSystemError.operationFailed("A window reached its minimum size.").localizedDescription))
    }
}

/// Review: a seed that raises only the width of a reported minimum still
/// leaves the reported height. A write below that height is refused.
@Test(.macOSTestApplication) @MainActor func aSeedKeepsTheWindowsOwnMinimumOnTheOtherAxis() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    system.windows[1].constraints.minimumSize = BTSize(width: 600, height: 400)
    system.windows[1].constraints.minimumSizeSource = .seed
    system.windows[1].constraints.unseededMinimumSize = BTSize(width: 200, height: 400)
    system.windows[1].constraints.unseededMinimumSizeSource = .hint
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[1].id

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: BTRect(x: 400, y: 200, width: 300, height: 300))])
        == .failed(reason: WindowSystemError.operationFailed("A window reached its minimum size.").localizedDescription))
    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: BTRect(x: 400, y: 200, width: 300, height: 400))])
        == .applied)
}

@Test(.macOSTestApplication) @MainActor func coordinatorCanPlanAnActionWithoutMovingTheWindow() throws {
    let system = FakeWindowSystem()
    let original = system.windows[0].frame
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftThird).readyPlan)

    #expect(plan.resolvedAction == .leftThird)
    #expect(plan.windowID == system.windows[0].id)
    #expect(plan.targetFrame == BTRect(x: 0, y: 0, width: 1_000.0 / 3.0, height: 800))
    #expect(system.windows[0].frame == original)
    #expect(coordinator.perform(plan).isApplied)
    #expect(system.windows[0].frame == plan.targetFrame)
}

@Test(.macOSTestApplication) @MainActor func plannedHalfActionsPreserveShortcutCycling() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let first = try #require(coordinator.plan(.leftHalf).readyPlan)
    #expect(first.resolvedAction == .leftHalf)
    #expect(coordinator.perform(first).isApplied)

    let second = try #require(coordinator.plan(.leftHalf).readyPlan)
    #expect(second.resolvedAction == .leftThird)
    #expect(coordinator.perform(second).isApplied)
    #expect(system.windows[0].frame == second.targetFrame)
}

@Test(.macOSTestApplication) @MainActor func exactPlansTargetTheCapturedWindowWithoutCycling() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let capturedID = system.windows[0].id
    system.focusedWindowID = system.windows[1].id
    let coordinator = WindowCoordinator(system: system)

    let first = try #require(coordinator.planExact(.leftHalf, for: capturedID).readyPlan)
    let second = try #require(coordinator.planExact(.leftHalf, for: capturedID).readyPlan)
    #expect(first.windowID == capturedID)
    #expect(first.resolvedAction == .leftHalf)
    #expect(second.resolvedAction == .leftHalf)

    let firstKeyboardPlan = try #require(coordinator.plan(.leftHalf).readyPlan)
    #expect(firstKeyboardPlan.windowID == system.windows[1].id)
    #expect(firstKeyboardPlan.resolvedAction == .leftHalf)
}

@Test(.macOSTestApplication) @MainActor func exactPreviewDoesNotRecordHistoryOrMoveTheWindow() throws {
    let system = FakeWindowSystem()
    let original = system.windows[0].frame
    let id = system.windows[0].id
    let coordinator = WindowCoordinator(system: system)

    _ = try #require(coordinator.planExact(.leftHalf, for: id).readyPlan)
    #expect(system.windows[0].frame == original)
    #expect(coordinator.planExact(.restore, for: id).readyPlan == nil)
}

@Test(.macOSTestApplication) @MainActor func exactPlanBecomesUnavailableWhenCapturedWindowDisappears() {
    let system = FakeWindowSystem()
    let id = system.windows[0].id
    let coordinator = WindowCoordinator(system: system)
    system.windows.removeAll()

    guard case .unavailable = coordinator.planExact(.leftHalf, for: id) else {
        Issue.record("a missing captured window must be unavailable")
        return
    }
}

@Test(.macOSTestApplication) @MainActor func aFailedFocusedWindowReadPlansAsFailedWithItsReason() {
    let system = FakeWindowSystem()
    system.focusedWindowReadFails = true
    let coordinator = WindowCoordinator(system: system)

    guard case let .failed(reason) = coordinator.plan(.leftHalf) else {
        Issue.record("expected a failed plan, not ready or unavailable")
        return
    }
    #expect(reason == WindowSystemError.operationFailed("Simulated focused-window failure").localizedDescription)
}

@Test(.macOSTestApplication) @MainActor func aMissingFocusedWindowPlansAsUnavailableNotFailed() {
    let system = FakeWindowSystem()
    system.windows.removeAll()
    let coordinator = WindowCoordinator(system: system)

    guard case .unavailable = coordinator.plan(.leftHalf) else {
        Issue.record("no focused window is nothing to plan, not a failure")
        return
    }
}

@Test(.macOSTestApplication) @MainActor func displayTransferWraps() {
    let system = FakeWindowSystem()
    system.availableDisplays.append(DisplaySnapshot(
        id: DisplayID(rawValue: "second"),
        frame: BTRect(x: 1000, y: 0, width: 2000, height: 1200),
        visibleFrame: BTRect(x: 1000, y: 0, width: 2000, height: 1200)
    ))
    let coordinator = WindowCoordinator(system: system)
    #expect(coordinator.performAction(.nextDisplay))
    #expect(system.windows[0].frame.minX >= 1000)
}

@Test(.macOSTestApplication) @MainActor func ghostPreviewDoesNotMutateFramesUntilCommit() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let original = system.windows.map(\.frame)
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 500, y: 0, width: 500, height: 800)),
    ]
    #expect(coordinator.preview(transaction: &transaction, placements: placements) == .accepted)
    #expect(system.windows.map(\.frame) == original)
    #expect(coordinator.commit(transaction: &transaction).isApplied)
    #expect(system.windows.map(\.frame) == placements.map(\.frame))
}

@Test(.macOSTestApplication) @MainActor func liveTransactionCanBeCancelledToItsBaseline() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let original = system.windows.map(\.frame)
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 650, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 650, y: 0, width: 350, height: 800)),
    ]
    #expect(coordinator.applyLive(transaction: &transaction, placements: placements).isApplied)
    #expect(system.windows.map(\.frame) == placements.map(\.frame))
    #expect(coordinator.cancel(transaction: transaction).isApplied)
    #expect(system.windows.map(\.frame) == original)
}

@Test(.macOSTestApplication) @MainActor func failedLiveCancellationRequiresRepair() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 650, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 650, y: 0, width: 350, height: 800)),
    ]
    #expect(coordinator.applyLive(transaction: &transaction, placements: placements).isApplied)
    system.failingWindowID = system.windows[0].id

    #expect(coordinator.cancel(transaction: transaction)
        == .degraded(reason: "The divider change failed and the previous layout could not be fully restored."))
}

@Test(.macOSTestApplication) @MainActor func cancellationRecoversADegradedFirstLiveWrite() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let original = system.windows.map(\.frame)
    let firstID = system.windows[0].id
    let secondID = system.windows[1].id
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [firstID, secondID]).startedTransaction)
    system.failedFrameWriteNumbers[secondID] = [1]
    system.failedFrameWriteNumbers[firstID] = [2]

    #expect(coordinator.applyLive(
        transaction: &transaction,
        placements: [
            Placement(windowID: firstID, frame: BTRect(x: 0, y: 0, width: 650, height: 800)),
            Placement(windowID: secondID, frame: BTRect(x: 650, y: 0, width: 350, height: 800)),
        ]
    ) == .degraded(reason: "A window update failed and the previous layout could not be fully restored."))
    #expect(transaction.hasDegradedApply)
    #expect(!transaction.hasLiveChanges)

    system.failedFrameWriteNumbers.removeAll()
    #expect(coordinator.cancel(transaction: transaction).isApplied)
    #expect(system.windows.map(\.frame) == original)
}

@Test(.macOSTestApplication) @MainActor func partialTransactionFailureRollsBackAppliedWindows() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let original = system.windows.map(\.frame)
    let failingID = system.windows[1].id
    system.failingWindowID = failingID
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: failingID, frame: BTRect(x: 500, y: 0, width: 500, height: 800)),
    ]
    #expect(!coordinator.commit(transaction: &transaction, placements: placements).isApplied)
    #expect(system.windows.map(\.frame) == original)
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func partiallyFailedFrameWriteRestoresTheFailingWindow(rollbackFails: Bool) throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let original = system.windows.map(\.frame)
    let firstID = system.windows[0].id
    let secondID = system.windows[1].id
    let target = BTRect(x: 500, y: 0, width: 500, height: 800)
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [firstID, secondID]).startedTransaction)
    system.partiallyFailedFrameWriteNumbers[secondID] = [1]
    if rollbackFails { system.failedFrameWriteNumbers[secondID] = [2] }

    let outcome = coordinator.applyLive(transaction: &transaction, placements: [
        Placement(windowID: firstID, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: secondID, frame: target),
    ])

    #expect(system.windows[0].frame == original[0])
    #expect(system.frameWriteCounts[secondID] == 2)
    let partialFrame = BTRect(
        x: original[1].minX, y: original[1].minY,
        width: target.size.width, height: target.size.height
    )
    #expect(system.recordedKnownCurrentFrames[secondID]?.last == partialFrame)
    if rollbackFails {
        guard case .degraded = outcome else {
            Issue.record("A partially changed window that cannot be restored must report degraded.")
            return
        }
        #expect(transaction.hasDegradedApply)
        #expect(system.windows[1].frame == partialFrame)
        system.failedFrameWriteNumbers.removeAll()
        #expect(coordinator.cancel(transaction: transaction).isApplied)
    } else {
        guard case .failed = outcome else {
            Issue.record("Restoring every changed frame must report a clean failure.")
            return
        }
        #expect(!transaction.hasDegradedApply)
    }
    #expect(system.windows.map(\.frame) == original)
}

@Test(.macOSTestApplication) @MainActor func authoritativeSettlementRetriesOnlyAcceptedButUnappliedFrames() async throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 700)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 500, y: 0, width: 500, height: 700)),
    ]
    system.ignoredFrameWriteCounts[system.windows[1].id] = 1

    #expect(coordinator.applyPlacements(placements).isApplied)
    #expect((await coordinator.settleAuthoritativePlacements(placements, retryDelay: .zero)).isApplied)
    #expect(system.windows.map(\.frame) == placements.map(\.frame))
    #expect(system.frameWriteCounts[system.windows[0].id] == 1)
    #expect(system.frameWriteCounts[system.windows[1].id] == 2)
}

@Test(.macOSTestApplication, arguments: [664.0, 662.5]) @MainActor
func authoritativeSettlementChecksFractionalBottomEdgeRounding(actualHeight: Double) async throws {
    let system = FakeWindowSystem()
    system.availableDisplays = [DisplaySnapshot(
        id: DisplayID(rawValue: "main"),
        frame: BTRect(x: 0, y: 0, width: 2560, height: 1440),
        visibleFrame: BTRect(x: 0, y: 30, width: 2560, height: 1332),
        isMain: true
    )]
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let requested = BTRect(x: 1707.3333333333333, y: 696.5, width: 852.6666666666667, height: 665.5)
    let actual = BTRect(x: 1707, y: 697, width: 853, height: actualHeight)
    // Direct AX writes reproduced a stable 1.5 pt height shortfall at the
    // work-area bottom. Return that measured frame on every write, including retries.
    system.writeReadbackHandler = { [unowned system] _, _, _, _ in system.windows[0].frame = actual }
    let placements = [Placement(windowID: id, frame: requested)]

    #expect(coordinator.applyPlacements(placements).isApplied)
    let outcome = await coordinator.settleAuthoritativePlacements(placements, retryDelay: .zero)
    if actualHeight == 664 {
        #expect(outcome.isApplied)
        #expect(system.frameWriteCounts[id] == 1)
    } else {
        #expect(outcome == .failed(reason: "One or more windows did not settle at the requested frame."))
        #expect(system.frameWriteCounts[id] == 3)
    }
    #expect(system.windows[0].frame == actual)
}

@Test(.macOSTestApplication, arguments: [2.0, -2.0, 2.01, -2.01, 3.0, -3.0], [0, 1, 2, 3]) @MainActor
func authoritativeSettlementBoundsEachFrameComponent(difference: Double, component: Int) async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let requested = BTRect(x: 100, y: 50, width: 500, height: 600)
    var components = [requested.minX, requested.minY, requested.size.width, requested.size.height]
    components[component] += difference
    let actual = BTRect(x: components[0], y: components[1], width: components[2], height: components[3])
    system.writeReadbackHandler = { [unowned system] _, _, _, _ in system.windows[0].frame = actual }
    let placements = [Placement(windowID: id, frame: requested)]

    #expect(coordinator.applyPlacements(placements).isApplied)
    let outcome = await coordinator.settleAuthoritativePlacements(placements, retryDelay: .zero)
    if abs(difference) <= 2 {
        #expect(outcome.isApplied)
        #expect(system.frameWriteCounts[id] == 1)
    } else {
        #expect(outcome == .failed(reason: "One or more windows did not settle at the requested frame."))
        #expect(system.frameWriteCounts[id] == 3)
    }
}

@Test(.macOSTestApplication) @MainActor func authoritativeSettlementStopsAfterItsRetryLimit() async throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 700)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 500, y: 0, width: 500, height: 700)),
    ]
    system.ignoredFrameWriteCounts[system.windows[1].id] = 3

    #expect(coordinator.applyPlacements(placements).isApplied)
    let outcome = await coordinator.settleAuthoritativePlacements(placements, retryDelay: .zero)
    #expect(outcome == .failed(reason: "One or more windows did not settle at the requested frame."))
    #expect(system.frameWriteCounts[system.windows[1].id] == 3)
}

@Test(.macOSTestApplication) @MainActor func aDegradedRetryDuringSettlementSurfacesTheMixedStateReason() async throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let firstID = system.windows[0].id
    let secondID = system.windows[1].id
    let placements = [
        Placement(windowID: firstID, frame: BTRect(x: 0, y: 0, width: 500, height: 700)),
        Placement(windowID: secondID, frame: BTRect(x: 500, y: 0, width: 500, height: 700)),
    ]
    // Both first writes are accepted but ignored, so the settlement retry
    // re-applies both windows; the retry then degrades: the second window's
    // write fails and the first window's rollback write fails too.
    system.ignoredFrameWriteCounts[firstID] = 1
    system.ignoredFrameWriteCounts[secondID] = 1
    system.failedFrameWriteNumbers[secondID] = [2]
    system.failedFrameWriteNumbers[firstID] = [3]

    #expect(coordinator.applyPlacements(placements).isApplied)
    let outcome = await coordinator.settleAuthoritativePlacements(placements, retryDelay: .zero)
    #expect(outcome == .degraded(reason: "A window update failed and the previous layout could not be fully restored."))
}

@Test(.macOSTestApplication) @MainActor func aFullySuccessfulApplyClearsTheTransactionDegradedLatch() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let firstID = system.windows[0].id
    let secondID = system.windows[1].id
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [firstID, secondID]).startedTransaction)
    let placements = [
        Placement(windowID: firstID, frame: BTRect(x: 0, y: 0, width: 600, height: 800)),
        Placement(windowID: secondID, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
    ]
    system.failingWindowID = secondID
    system.failedFrameWriteNumbers[firstID] = [2]

    guard case .degraded = coordinator.commit(transaction: &transaction, placements: placements) else {
        Issue.record("expected the first commit to degrade")
        return
    }
    #expect(transaction.hasDegradedApply)

    system.failingWindowID = nil
    system.failedFrameWriteNumbers.removeAll()
    #expect(coordinator.commit(transaction: &transaction, placements: placements).isApplied)
    #expect(!transaction.hasDegradedApply)

    // Degrade-then-recover behaves like never-degraded: with no live changes
    // and no outstanding degrade, cancel leaves the committed frames alone.
    #expect(coordinator.cancel(transaction: transaction).isApplied)
    #expect(system.windows.map(\.frame) == placements.map(\.frame))
}

@Test(.macOSTestApplication) @MainActor func focusDropRollsBackAnAlreadyPlacedSourceAndMinimizedWindowsAfterPartialFailure() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let third = WindowSnapshot(
        id: WindowID(rawValue: "third"), processIdentifier: 44,
        frame: BTRect(x: 0, y: 0, width: 200, height: 200), displayID: DisplayID(rawValue: "main")
    )
    system.windows.append(third)
    system.failingMinimizeWindowID = third.id
    let coordinator = WindowCoordinator(system: system)
    let source = system.windows[0]
    let target = BTRect(x: 0, y: 0, width: 1000, height: 800)
    // macOS can place the source before BetterTile receives the event.
    system.windows[0].frame = target

    #expect(!coordinator.applyFocusDrop(
        placement: Placement(windowID: source.id, frame: target),
        minimizing: [system.windows[1].id, third.id],
        sourceBaselineFrame: source.frame
    ).isApplied)
    #expect(system.windows.first(where: { $0.id == source.id })?.frame == source.frame)
    #expect(system.windows.first(where: { $0.id == system.windows[1].id })?.isMinimized == false)
    #expect(system.windows.first(where: { $0.id == third.id })?.isMinimized == false)
}

@Test(.macOSTestApplication) @MainActor func focusDropPeerRestoreUnminimizesEveryPeer() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let thirdID = WindowID(rawValue: "third")
    system.windows.append(WindowSnapshot(
        id: thirdID,
        processIdentifier: 44,
        frame: BTRect(x: 600, y: 200, width: 200, height: 400),
        displayID: DisplayID(rawValue: "main")
    ))
    system.windows[1].isMinimized = true
    system.windows[2].isMinimized = true
    let coordinator = WindowCoordinator(system: system)

    #expect(coordinator.restoreFocusDropPeers([system.windows[1].id, thirdID]).isEmpty)
    #expect(system.windows[1].isMinimized == false)
    #expect(system.windows[2].isMinimized == false)
}

@Test(.macOSTestApplication) @MainActor func focusDropPeerRestoreContinuesPastAFailingPeer() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let thirdID = WindowID(rawValue: "third")
    system.windows.append(WindowSnapshot(
        id: thirdID,
        processIdentifier: 44,
        frame: BTRect(x: 600, y: 200, width: 200, height: 400),
        displayID: DisplayID(rawValue: "main")
    ))
    let failingID = system.windows[1].id
    system.windows[1].isMinimized = true
    system.windows[2].isMinimized = true
    system.failingMinimizeWindowID = failingID
    let coordinator = WindowCoordinator(system: system)

    // Each refused peer is reported with its own reason, so the caller can name it.
    #expect(coordinator.restoreFocusDropPeers([failingID, thirdID])
        == [failingID: WindowSystemError.operationFailed("Simulated minimize failure").localizedDescription])
    // Best-effort by design: the peer that restored stays restored.
    #expect(system.windows[2].isMinimized == false)
    #expect(system.windows[1].isMinimized == true)
}

@Test(.macOSTestApplication) @MainActor func transactionHistoryIncludesOnlyWindowsWhoseFramesChanged() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let unchanged = WindowSnapshot(
        id: WindowID(rawValue: "unchanged"),
        processIdentifier: 44,
        frame: BTRect(x: 0, y: 0, width: 1000, height: 120),
        displayID: DisplayID(rawValue: "main")
    )
    system.windows.append(unchanged)
    let coordinator = WindowCoordinator(system: system)
    let first = system.windows[0]
    let second = system.windows[1]
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let placements = [
        Placement(windowID: first.id, frame: second.frame),
        Placement(windowID: second.id, frame: first.frame),
        Placement(windowID: unchanged.id, frame: unchanged.frame),
    ]

    #expect(coordinator.commit(transaction: &transaction, placements: placements).isApplied)
    system.focusedWindowID = unchanged.id
    #expect(!coordinator.performAction(.restore))
    system.focusedWindowID = first.id
    #expect(coordinator.performAction(.restore))
    #expect(system.windows.first(where: { $0.id == first.id })?.frame == first.frame)
}

@Test(.macOSTestApplication) @MainActor func coordinatorFiltersOnlyItsOwnExpectedFrameEvent() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let target = BTRect(x: 0, y: 0, width: 500, height: 800)
    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: target)]).isApplied)
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
    #expect(!coordinator.matchesExpectedMutation(
        windowID: id,
        actualFrame: BTRect(x: 0, y: 0, width: 650, height: 800)
    ))
    // A user resize a few points smaller is not this placement's event.
    #expect(!coordinator.matchesExpectedMutation(
        windowID: id,
        actualFrame: BTRect(x: 0, y: 0, width: 490, height: 800)
    ))
}

@Test(.macOSTestApplication) @MainActor func coordinatorOwnsDelayedEventsFromOverlappingGenerations() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let first = BTRect(x: 0, y: 0, width: 500, height: 800)
    let second = BTRect(x: 500, y: 0, width: 500, height: 800)

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: first)]).isApplied)
    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: second)]).isApplied)

    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: first))
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: second))
}

@Test(.macOSTestApplication) @MainActor func anObservedGenerationStillOwnsDelayedDuplicatesAfterANewerWrite() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let first = BTRect(x: 0, y: 0, width: 500, height: 800)
    let second = BTRect(x: 500, y: 0, width: 500, height: 800)

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: first)]).isApplied)
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: first))
    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: second)]).isApplied)

    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: first))
}

@Test(.macOSTestApplication) @MainActor func coordinatorOwnsACallbackBeyondTheOldHalfSecondDeadline() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let target = BTRect(x: 0, y: 0, width: 500, height: 800)

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: target)]).isApplied)
    try await Task.sleep(for: .milliseconds(550))
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
}

@Test(.macOSTestApplication) @MainActor func coordinatorOwnsEveryCallbackFromAFrameWrite() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let target = BTRect(x: 0, y: 0, width: 500, height: 800)

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: target)]).isApplied)
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
    coordinator.finishExpectedMutations(upTo: [id: coordinator.mutationGeneration(for: id)])
    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
}

@Test(.macOSTestApplication) @MainActor func rapidWritesDoNotDropAnOwnedGeneration() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let targets = (0..<9).map { index in
        BTRect(x: Double(index * 10), y: 0, width: 500, height: 700)
    }

    for target in targets {
        #expect(coordinator.applyPlacements([Placement(windowID: id, frame: target)]).isApplied)
    }

    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: targets[0]))
}

@Test(.macOSTestApplication) @MainActor func finishingAnOlderGenerationPreservesNewerOwnership() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let first = BTRect(x: 0, y: 0, width: 500, height: 800)
    let second = BTRect(x: 500, y: 0, width: 500, height: 800)

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: first)]).isApplied)
    let firstGeneration = coordinator.mutationGeneration(for: id)
    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: second)]).isApplied)
    coordinator.finishExpectedMutations(upTo: [id: firstGeneration])

    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: first))
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: second))
}

@Test(.macOSTestApplication) @MainActor func terminalObservationFinishesOnlyGenerationsThroughTheObservedFrame() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let first = BTRect(x: 0, y: 0, width: 500, height: 800)
    let second = BTRect(x: 500, y: 0, width: 500, height: 800)

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: first)]).isApplied)
    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: second)]).isApplied)
    coordinator.finishExpectedMutations(observing: [
        WindowSnapshot(id: id, processIdentifier: 1, frame: first, displayID: system.displays()[0].id),
    ])

    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: first))
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: second))
}

@Test(.macOSTestApplication) @MainActor func terminalObservationBoundsAnUnsettledBurst() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let targets = (0..<20).map { index in
        BTRect(x: Double(index * 10), y: 0, width: 500, height: 700)
    }

    for target in targets {
        #expect(coordinator.applyPlacements([Placement(windowID: id, frame: target)]).isApplied)
    }
    coordinator.finishExpectedMutations(observing: try system.visibleWindows())

    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: targets[0]))
    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: targets[19]))
}

@Test(.macOSTestApplication) @MainActor func repeatedTerminalMismatchBoundsAnIgnoredWrite() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let target = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.ignoredFrameWriteCounts[id] = 1

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: target)]).isApplied)
    let unchanged = try system.visibleWindows()
    coordinator.verifyExpectedMutations(observing: unchanged, failureLimit: 3)
    coordinator.verifyExpectedMutations(observing: unchanged, failureLimit: 3)
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
    coordinator.verifyExpectedMutations(observing: unchanged, failureLimit: 3)

    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
}

@Test(.macOSTestApplication) @MainActor func olderFailedVerificationDoesNotRetireANewerGeneration() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let first = BTRect(x: 0, y: 0, width: 500, height: 800)
    let second = BTRect(x: 500, y: 0, width: 500, height: 800)
    system.ignoredFrameWriteCounts[id] = 2

    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: first)]).isApplied)
    let unchanged = try system.visibleWindows()
    coordinator.verifyExpectedMutations(observing: unchanged, failureLimit: 3)
    coordinator.verifyExpectedMutations(observing: unchanged, failureLimit: 3)
    #expect(coordinator.applyPlacements([Placement(windowID: id, frame: second)]).isApplied)
    coordinator.verifyExpectedMutations(observing: unchanged, failureLimit: 3)

    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: first))
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: second))
}

@Test(.macOSTestApplication) @MainActor func failedFrameWriteDoesNotClaimAFutureEvent() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let target = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.failingWindowID = id

    #expect(!coordinator.applyPlacements([Placement(windowID: id, frame: target)]).isApplied)
    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
}

@Test(.macOSTestApplication) @MainActor func rollbackOwnsBothForwardAndRestoringEvents() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let first = system.windows[0]
    let failing = system.windows[1]
    let forwardFrame = BTRect(x: 0, y: 0, width: 500, height: 800)
    let failingFrame = BTRect(x: 500, y: 0, width: 500, height: 800)
    system.failingWindowID = failing.id

    #expect(!coordinator.applyPlacements([
        Placement(windowID: first.id, frame: forwardFrame),
        Placement(windowID: failing.id, frame: failingFrame),
    ]).isApplied)

    #expect(coordinator.matchesExpectedMutation(windowID: first.id, actualFrame: forwardFrame))
    #expect(coordinator.matchesExpectedMutation(windowID: first.id, actualFrame: first.frame))
    #expect(!coordinator.matchesExpectedMutation(windowID: failing.id, actualFrame: failingFrame))
}

// MARK: - Accessibility write hints

@Test(.macOSTestApplication) @MainActor func actionsTellTheSystemWhereTheWindowCurrentlyIs() throws {
    let system = FakeWindowSystem()
    let original = system.windows[0].frame
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id

    #expect(coordinator.performAction(.leftHalf))
    #expect(system.recordedKnownCurrentFrames[id] == [original])
}

@Test(.macOSTestApplication) @MainActor func aMoveActionLetsTheSystemSkipTheLeadingSizeWrite() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let before = system.windows[0].frame

    #expect(coordinator.performAction(.moveRight))
    let hint = try #require(system.recordedKnownCurrentFrames[id]?.first ?? nil)
    // A move keeps the size, so the planner drops one of the three AX writes.
    let plan = FrameWritePlanner.plan(target: system.windows[0].frame, knownCurrentFrame: hint)
    #expect(hint == before)
    #expect(plan.writeCount == 2)
}

@Test(.macOSTestApplication) @MainActor func transactionsPassTheBaselineAsTheCurrentFrame() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let baselines = Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let placements = system.windows.map {
        Placement(windowID: $0.id, frame: BTRect(x: 0, y: 0, width: 500, height: 800))
    }

    #expect(coordinator.commit(transaction: &transaction, placements: placements).isApplied)
    for (id, baseline) in baselines {
        #expect(system.recordedKnownCurrentFrames[id]?.first == baseline)
    }
}

@Test(.macOSTestApplication) @MainActor func liveTransactionsPassTheLastAppliedFrameNotTheBaseline() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [id]).startedTransaction)

    let first = BTRect(x: 0, y: 0, width: 400, height: 800)
    let second = BTRect(x: 0, y: 0, width: 450, height: 800)
    #expect(coordinator.applyLive(transaction: &transaction, placements: [Placement(windowID: id, frame: first)]).isApplied)
    #expect(coordinator.applyLive(transaction: &transaction, placements: [Placement(windowID: id, frame: second)]).isApplied)

    let hints = try #require(system.recordedKnownCurrentFrames[id])
    #expect(hints.count == 2)
    #expect(hints[1] == first)
}

@Test(.macOSTestApplication) @MainActor func rollbackTellsTheSystemTheWindowIsAtTheFrameItJustWrote() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let firstID = system.windows[0].id
    system.failingWindowID = system.windows[1].id

    let placements = system.windows.map {
        Placement(windowID: $0.id, frame: BTRect(x: 0, y: 0, width: 500, height: 800))
    }
    #expect(!coordinator.applyPlacements(placements).isApplied)

    // Two writes for the first window: the forward apply, then the rollback,
    // which knows the window is sitting at the frame the forward apply wrote.
    let hints = try #require(system.recordedKnownCurrentFrames[firstID])
    #expect(hints.count == 2)
    #expect(hints[1] == placements[0].frame)
}

@Test(.macOSTestApplication) @MainActor func rollbackFailureMarksTheApplyAsDegraded() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let firstID = system.windows[0].id
    system.failingWindowID = system.windows[1].id
    system.failedFrameWriteNumbers[firstID] = [2]

    let placements = system.windows.map {
        Placement(windowID: $0.id, frame: BTRect(x: 0, y: 0, width: 500, height: 800))
    }

    #expect(coordinator.applyPlacements(placements)
        == .degraded(reason: "A window update failed and the previous layout could not be fully restored."))
}

@Test(.macOSTestApplication) @MainActor func aDegradedApplyDoesNotPoisonALaterTransaction() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let firstID = system.windows[0].id
    system.failingWindowID = system.windows[1].id
    system.failedFrameWriteNumbers[firstID] = [2]
    let failedPlacements = system.windows.map {
        Placement(windowID: $0.id, frame: BTRect(x: 0, y: 0, width: 500, height: 800))
    }
    guard case .degraded = coordinator.applyPlacements(failedPlacements) else {
        Issue.record("expected a degraded apply")
        return
    }

    system.failingWindowID = nil
    system.failedFrameWriteNumbers.removeAll()
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [firstID]).startedTransaction)
    #expect(!transaction.hasDegradedApply)
    #expect(coordinator.applyLive(
        transaction: &transaction,
        placements: [Placement(windowID: firstID, frame: BTRect(x: 0, y: 0, width: 450, height: 800))]
    ).isApplied)
    // Cancelling the fresh transaction restores its own baseline and nothing
    // else: the earlier degraded apply does not leak into this gesture.
    #expect(coordinator.cancel(transaction: transaction).isApplied)
}

@Test(.macOSTestApplication) @MainActor func focusDropRollbackFailureMarksTheApplyAsDegraded() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let thirdID = WindowID(rawValue: "third")
    system.windows.append(WindowSnapshot(
        id: thirdID,
        processIdentifier: 44,
        frame: BTRect(x: 600, y: 200, width: 200, height: 400),
        displayID: DisplayID(rawValue: "main")
    ))
    let coordinator = WindowCoordinator(system: system)
    let source = system.windows[0]
    let firstMinimizedID = system.windows[1].id
    system.failingMinimizeWindowID = thirdID
    system.failedMinimizeWriteNumbers[firstMinimizedID] = [2]

    #expect(coordinator.applyFocusDrop(
        placement: Placement(
            windowID: source.id,
            frame: BTRect(x: 0, y: 0, width: 500, height: 800)
        ),
        minimizing: [firstMinimizedID, thirdID],
        sourceBaselineFrame: source.frame
    ) == .degraded(reason: "The focus drop failed and the previous layout could not be fully restored."))
}

@Test(.macOSTestApplication) @MainActor func anUnappliedFocusDropDoesNotReportADegradedRollback() {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let source = system.windows[0]
    system.failedFrameWriteNumbers[source.id] = [1, 2]

    guard case .failed = coordinator.applyFocusDrop(
        placement: Placement(
            windowID: source.id,
            frame: BTRect(x: 0, y: 0, width: 500, height: 800)
        ),
        minimizing: [],
        sourceBaselineFrame: source.frame
    ) else {
        Issue.record("expected a cleanly failed focus drop, not a degraded one")
        return
    }
    #expect(system.windows[0].frame == source.frame)
    #expect(system.frameWriteCounts[source.id] == 1)
}

@Test(.macOSTestApplication) @MainActor func theConvenienceOverloadStillPerformsAFullWrite() throws {
    let system = FakeWindowSystem()
    let id = system.windows[0].id
    try system.setFrame(BTRect(x: 10, y: 10, width: 300, height: 300), for: id)
    #expect(system.recordedKnownCurrentFrames[id] == [nil])
}

// MARK: - Truthful outcomes

/// An application that applies a geometry change on its own run loop - which
/// Chromium-based applications do - must not be reported as a failure. Read
/// straight back, "ignored the write" and "has not applied it yet" are the same
/// observation, so the action succeeds and verification waits.
@Test(.macOSTestApplication) @MainActor func aLateSettlingApplicationReachesItsTarget() async throws {
    let system = FakeWindowSystem()
    system.readsBeforeSettling = 2
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftHalf).readyPlan)

    #expect(coordinator.perform(plan).isApplied, "a late-settling window still counts as applied")
    let generation = coordinator.mutationGeneration(for: plan.windowID)
    #expect(await coordinator.verifyPlacement(plan, since: generation, delay: .milliseconds(1)) == .landed)
    #expect(!coordinator.matchesExpectedMutation(windowID: plan.windowID, actualFrame: plan.targetFrame))
}

/// A window that never moves is still sitting at the action's source frame, and
/// nothing else has touched it. That is the only case a delayed check may
/// report.
@Test(.macOSTestApplication) @MainActor func anIgnoredWriteLeavesTheWindowAtItsSourceAndFails() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftHalf).readyPlan)
    system.ignoredFrameWriteCounts[plan.windowID] = 1

    #expect(coordinator.perform(plan).isApplied, "the write itself was accepted")
    #expect(system.windows[0].frame == plan.sourceFrame)
    let generation = coordinator.mutationGeneration(for: plan.windowID)
    #expect(await coordinator.verifyPlacement(plan, since: generation, delay: .milliseconds(1)) == .failed)
    #expect(!coordinator.matchesExpectedMutation(windowID: plan.windowID, actualFrame: plan.targetFrame))
}

/// Dragging the window somewhere else while verification is pending. The mouse
/// never touches the coordinator, so the generation is unchanged and only the
/// frame check can tell that the action has been superseded.
@Test(.macOSTestApplication) @MainActor func aWindowMovedByHandDuringVerificationReportsNothing() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftHalf).readyPlan)
    system.ignoredFrameWriteCounts[plan.windowID] = 1
    #expect(coordinator.perform(plan).isApplied)

    let generation = coordinator.mutationGeneration(for: plan.windowID)
    system.windows[0].frame = BTRect(x: 640, y: 320, width: 500, height: 400)
    #expect(coordinator.mutationGeneration(for: plan.windowID) == generation,
            "a drag does not go through the coordinator")

    #expect(await coordinator.verifyPlacement(plan, since: generation, delay: .milliseconds(1)) == .superseded)
}

@Test(.macOSTestApplication) @MainActor func aWindowResizedByHandDuringVerificationReportsNothing() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftHalf).readyPlan)
    system.ignoredFrameWriteCounts[plan.windowID] = 1
    #expect(coordinator.perform(plan).isApplied)

    let generation = coordinator.mutationGeneration(for: plan.windowID)
    system.windows[0].frame.size = BTSize(
        width: plan.sourceFrame.size.width + 100,
        height: plan.sourceFrame.size.height + 100
    )
    #expect(coordinator.mutationGeneration(for: plan.windowID) == generation,
            "a hand resize does not go through the coordinator")

    #expect(await coordinator.verifyPlacement(plan, since: generation, delay: .milliseconds(1)) == .superseded)
}

/// A second BetterTile mutation moves the generation on, so the earlier action
/// must not report even if the window happens to be back near where it started.
@Test(.macOSTestApplication) @MainActor func anotherBetterTileMutationSupersedesTheCheck() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftHalf).readyPlan)
    system.ignoredFrameWriteCounts[plan.windowID] = 1
    #expect(coordinator.perform(plan).isApplied)

    let generation = coordinator.mutationGeneration(for: plan.windowID)
    system.ignoredFrameWriteCounts[plan.windowID] = 1
    _ = coordinator.applyPlacements(
        [Placement(windowID: plan.windowID, frame: plan.sourceFrame)],
        recordHistory: false
    )
    #expect(coordinator.mutationGeneration(for: plan.windowID) != generation)
    #expect(await coordinator.verifyPlacement(plan, since: generation, delay: .milliseconds(1)) == .superseded)
    #expect(coordinator.matchesExpectedMutation(windowID: plan.windowID, actualFrame: plan.targetFrame))
}

/// A read-back that cannot be completed must not turn an applied action into a
/// reported failure.
@Test(.macOSTestApplication) @MainActor func anUnreadableWindowIsInconclusive() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftHalf).readyPlan)
    #expect(coordinator.perform(plan).isApplied)
    let generation = coordinator.mutationGeneration(for: plan.windowID)
    system.windows.removeAll()
    #expect(await coordinator.verifyPlacement(plan, since: generation, delay: .milliseconds(1)) == .inconclusive)
}

@Test(.macOSTestApplication) @MainActor func cancellingVerificationRetainsItsMutationOwnership() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftHalf).readyPlan)
    #expect(coordinator.perform(plan).isApplied)
    let generation = coordinator.mutationGeneration(for: plan.windowID)
    let verification = Task {
        await coordinator.verifyPlacement(plan, since: generation, delay: .seconds(1))
    }

    verification.cancel()
    #expect(await verification.value == .superseded)
    #expect(coordinator.matchesExpectedMutation(windowID: plan.windowID, actualFrame: plan.targetFrame))
}

@Test(.macOSTestApplication) @MainActor func failedSettlementReadEndsOnlyItsOwnedGenerations() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let target = BTRect(x: 0, y: 0, width: 500, height: 800)
    let placements = [Placement(windowID: id, frame: target)]
    #expect(coordinator.applyPlacements(placements).isApplied)
    system.targetedSnapshotsFail = true

    #expect(!(await coordinator.settleAuthoritativePlacements(placements, retryDelay: .zero)).isApplied)
    #expect(!coordinator.matchesExpectedMutation(windowID: id, actualFrame: target))
}

/// A Bento operation resolves a shortcut to a pane, which is deliberately not
/// the standard action frame. The window did move, so nothing is reported.
@Test(.macOSTestApplication) @MainActor func aBentoPlacementAwayFromTheStandardFrameReportsNothing() async throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.plan(.leftHalf).readyPlan)

    // Bento puts the window in a pane of its own choosing rather than at the
    // half the shortcut nominally names.
    let generation = coordinator.mutationGeneration(for: plan.windowID)
    let pane = BTRect(x: 500, y: 0, width: 500, height: 800)
    #expect(pane != plan.targetFrame)
    #expect(coordinator.applyPlacements([Placement(windowID: plan.windowID, frame: pane)]).isApplied)
    #expect(system.windows[0].frame == pane)

    #expect(await coordinator.verifyPlacement(plan, since: generation, delay: .milliseconds(1)) == .superseded)
}

@Test(.macOSTestApplication) @MainActor func anActionIsStillASuccessWhenTheWindowKeepsItsOwnSize() throws {
    let system = FakeWindowSystem()
    system.clampWidth = 400
    let coordinator = WindowCoordinator(system: system)

    #expect(coordinator.performAction(.leftHalf))
    #expect(system.windows[0].frame.size.width == 400)
    #expect(system.windows[0].frame.minX == 0, "the position is still honoured")
}

@Test(.macOSTestApplication) @MainActor func placementsOutsideTheDisplayAreRejected() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let offScreen = Placement(
        windowID: system.windows[0].id,
        frame: BTRect(x: 4000, y: 0, width: 500, height: 500)
    )

    #expect(coordinator.applyPlacements([offScreen])
        == .failed(reason: "A window would have been placed off screen."))
}

// MARK: - Outcome test conveniences

private extension WindowPlanOutcome {
    var readyPlan: WindowActionPlan? {
        if case let .ready(plan) = self { return plan }
        return nil
    }
}

private extension WindowPlacementPlanOutcome {
    var readyPlan: WindowPlacementPlan? {
        if case let .ready(plan) = self { return plan }
        return nil
    }
}

private extension TransactionStartOutcome {
    var startedTransaction: WindowFrameTransaction? {
        if case let .started(transaction) = self { return transaction }
        return nil
    }
}

@MainActor
private extension WindowCoordinator {
    /// Mirrors the removed `perform(_ action:)` convenience for tests that
    /// exercise plan-and-perform as one step.
    func performAction(_ action: WindowAction) -> Bool {
        guard case let .ready(plan) = plan(action) else { return false }
        return perform(plan).isApplied
    }
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func multiWindowFrameWritesShareOneBatchIncludingRollback(fail: Bool) {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let first = system.windows[0].id, second = system.windows[1].id
    if fail { system.failingWindowID = second }
    let result = WindowCoordinator(system: system).applyPlacements(system.windows.map {
        Placement(windowID: $0.id, frame: $0.frame.offsetBy(dx: -20, dy: 0))
    })
    #expect(result.isApplied == !fail)
    #expect(system.frameWriteBatches == [fail ? [first, second, first] : [first, second]])
}

@Test(.macOSTestApplication) @MainActor func validatedLiveApplyResendsFramesThatIntermediateTicksSkip() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let ids = system.windows.map(\.id)
    let coordinator = WindowCoordinator(system: system)
    guard case var .started(transaction) = coordinator.beginTransaction(windowIDs: Set(ids)) else {
        Issue.record("Expected a transaction"); return
    }
    let target = system.windows.map { Placement(windowID: $0.id, frame: $0.frame.offsetBy(dx: -20, dy: 0)) }
    system.ignoredFrameWriteCounts[ids[1]] = 1
    #expect(coordinator.applyLive(transaction: &transaction, placements: target, validateParticipants: false).isApplied)
    #expect(system.windows[1].frame != target[1].frame)

    let writes = system.frameWriteCounts
    #expect(coordinator.applyLive(transaction: &transaction, placements: target, validateParticipants: false).isApplied)
    #expect(system.frameWriteCounts == writes)

    #expect(coordinator.applyLive(transaction: &transaction, placements: target, validateParticipants: true).isApplied)
    #expect(system.windows.map(\.frame) == target.map(\.frame))
}

@Test(.macOSTestApplication) @MainActor func liveGestureTicksUseIntermediateWritesAndReleaseUsesFullWrites() throws {
    let system = FakeWindowSystem()
    let id = system.windows[0].id
    let coordinator = WindowCoordinator(system: system)
    guard case var .started(transaction) = coordinator.beginTransaction(windowIDs: [id]) else {
        Issue.record("Transaction did not start")
        return
    }
    var frame = system.windows[0].frame
    frame.size.width -= 40
    #expect(coordinator.applyLive(transaction: &transaction, placements: [Placement(windowID: id, frame: frame)], validateParticipants: false).isApplied)
    #expect(transaction.hasLaggingReadback == nil)
    #expect(system.intermediateFrameWriteCounts[id] == 1)
    frame.size.width -= 40
    #expect(coordinator.applyLive(transaction: &transaction, placements: [Placement(windowID: id, frame: frame)], validateParticipants: true).isApplied)
    #expect(system.intermediateFrameWriteCounts[id] == 1)
    #expect(system.frameWriteCounts[id] == 2)
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func restorePreviewPreservesHistoryUntilSuccessfulExecution(rollbackFails: Bool) throws {
    let system = FakeWindowSystem()
    let original = system.windows[0].frame
    let id = system.windows[0].id
    let coordinator = WindowCoordinator(system: system)
    #expect(coordinator.performAction(.leftHalf))
    let first = try #require(coordinator.planExact(.restore, for: id).readyPlan)
    let repeated = try #require(coordinator.planExact(.restore, for: id).readyPlan)
    #expect(first.targetFrame == original)
    #expect(repeated.targetFrame == original)
    if rollbackFails {
        system.partiallyFailedFrameWriteNumbers[id] = [2]
        system.failedFrameWriteNumbers[id] = [3]
    } else {
        system.failingWindowID = id
    }
    let failed = coordinator.perform(repeated)
    #expect(!failed.isApplied)
    if rollbackFails {
        guard case .degraded = failed else { Issue.record("Expected failed restore rollback"); return }
    }
    system.failingWindowID = nil
    system.failedFrameWriteNumbers.removeAll()
    let retry = try #require(coordinator.planExact(.restore, for: id).readyPlan)
    #expect(coordinator.perform(retry).isApplied)
    #expect(system.windows[0].frame == original)
    #expect(coordinator.planExact(.restore, for: id).readyPlan == nil)
}

@Test(.macOSTestApplication, arguments: [false, true], [false, true]) @MainActor
func singleWindowPartialFailureRestoresBaselineAndPreservesHistory(actionPlan: Bool, rollbackFails: Bool) throws {
    let system = FakeWindowSystem()
    let original = system.windows[0].frame
    let id = system.windows[0].id
    let coordinator = WindowCoordinator(system: system)
    let plan = try #require(coordinator.planExact(.leftHalf, for: id).readyPlan)
    system.partiallyFailedFrameWriteNumbers[id] = [1]
    if rollbackFails { system.failedFrameWriteNumbers[id] = [2] }
    let result = actionPlan ? coordinator.perform(plan) : coordinator.perform(WindowPlacementPlan(plan))
    if rollbackFails {
        guard case .degraded = result else { Issue.record("Failed rollback must report degraded"); return }
        #expect(system.windows[0].frame != original)
    } else {
        guard case .failed = result else { Issue.record("Restored partial failure must report failed"); return }
        #expect(system.windows[0].frame == original)
    }
    #expect(coordinator.planExact(.restore, for: id).readyPlan == nil)
}

@Test(.macOSTestApplication) @MainActor func degradedIntermediateRetryResendsEveryParticipantBeforeClearingFailure() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let ids = system.windows.map(\.id)
    let baseline = system.windows.map { Placement(windowID: $0.id, frame: $0.frame) }
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(ids)).startedTransaction)
    let target = baseline.map { Placement(windowID: $0.windowID, frame: $0.frame.offsetBy(dx: -20, dy: 0)) }
    system.failingWindowID = ids[1]
    system.failedFrameWriteNumbers[ids[0]] = [2]
    guard case .degraded = coordinator.applyLive(transaction: &transaction, placements: target, validateParticipants: false) else {
        Issue.record("Expected degraded first apply"); return
    }
    system.failingWindowID = nil
    system.failedFrameWriteNumbers.removeAll()
    #expect(coordinator.applyLive(transaction: &transaction, placements: baseline, validateParticipants: false).isApplied)
    #expect(system.windows.map(\.frame) == baseline.map(\.frame))
    #expect(!transaction.hasDegradedApply)
}

@Test(.macOSTestApplication) @MainActor func staleRestorePlanCannotConsumeNewerHistory() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    #expect(coordinator.performAction(.leftHalf))
    let stale = try #require(coordinator.planExact(.restore, for: id).readyPlan)
    let beforeSecondAction = system.windows[0].frame
    #expect(coordinator.performAction(.rightHalf))
    let writes = system.frameWriteCounts
    #expect(!coordinator.perform(stale).isApplied)
    #expect(system.frameWriteCounts == writes)
    let current = try #require(coordinator.planExact(.restore, for: id).readyPlan)
    #expect(current.targetFrame == beforeSecondAction)
    #expect(coordinator.perform(current).isApplied)
}

/// The probe is BetterTile's own write. A window that stays where it was,
/// for example one that floats, must not read as moved by someone else.
@Test(.macOSTestApplication) @MainActor func minimumSizeProbeOwnsTheEventsItCauses() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let restored = system.windows[0], unrestored = system.windows[1]
    #expect(!coordinator.matchesExpectedMutation(windowID: restored.id, actualFrame: restored.frame))
    system.unrestoredProbeWindowIDs = [unrestored.id]
    _ = coordinator.probeMinimumSizes(for: [restored.id, unrestored.id])
    #expect(coordinator.matchesExpectedMutation(windowID: restored.id, actualFrame: restored.frame))
    // A window left at another size did not return to that frame.
    #expect(!coordinator.matchesExpectedMutation(windowID: unrestored.id, actualFrame: unrestored.frame))
}

/// The minimum-size probe changes a window's size, so it runs through the
/// coordinator and reports a window it could not return to its size.
@Test(.macOSTestApplication) @MainActor func minimumSizeProbeReportsAWindowLeftAtTheWrongSize() {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    #expect(coordinator.probeMinimumSizes(for: []) == .applied)
    #expect(system.probedWindowIDs.isEmpty)
    #expect(coordinator.probeMinimumSizes(for: [id]) == .applied)
    system.unrestoredProbeWindowIDs = [id]
    guard case .degraded = coordinator.probeMinimumSizes(for: [id]) else {
        Issue.record("A window left at the probe size must degrade the outcome")
        return
    }
    #expect(system.probedWindowIDs == [[id], [id]])
}

/// Two side-by-side windows whose shared edge moves right: "focused" grows,
/// "second" shrinks. IDs sort the growing window first, as in many layouts.
@MainActor private func sharedEdgeFixture() -> (FakeWindowSystem, WindowCoordinator) {
    let system = FakeWindowSystem()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.addSecondWindow()
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    return (system, WindowCoordinator(system: system))
}

@Test(.macOSTestApplication) @MainActor func multiWindowWritesShrinkBeforeTheyGrow() throws {
    let (system, coordinator) = sharedEdgeFixture()
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    _ = coordinator.applyLive(transaction: &transaction, placements: [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 600, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
    ])
    #expect(system.frameWriteBatches.last == [system.windows[1].id, system.windows[0].id])
}

/// At a 2x2 junction only the window that would grow into a refusing
/// neighbour waits. The other growing window keeps following the divider.
@Test(.macOSTestApplication) @MainActor func aRefusingWindowHoldsOnlyTheWindowThatWouldOverlapIt() throws {
    let system = FakeWindowSystem()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 400)
    for (name, frame) in [("topRight", BTRect(x: 500, y: 0, width: 500, height: 400)),
                          ("bottomLeft", BTRect(x: 0, y: 400, width: 500, height: 400)),
                          ("bottomRight", BTRect(x: 500, y: 400, width: 500, height: 400))] {
        system.windows.append(WindowSnapshot(id: WindowID(rawValue: name), processIdentifier: Int32(50 + system.windows.count),
            bundleIdentifier: "com.example.\(name)", frame: frame, displayID: DisplayID(rawValue: "main")))
    }
    let topLeft = system.windows[0].id, bottomLeft = WindowID(rawValue: "bottomLeft"), bottomRight = WindowID(rawValue: "bottomRight")
    system.enforcedMinimumWidths[bottomRight] = 450
    let coordinator = WindowCoordinator(system: system)
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let sample = [
        Placement(windowID: topLeft, frame: BTRect(x: 0, y: 0, width: 600, height: 400)),
        Placement(windowID: WindowID(rawValue: "topRight"), frame: BTRect(x: 600, y: 0, width: 400, height: 400)),
        Placement(windowID: bottomLeft, frame: BTRect(x: 0, y: 400, width: 600, height: 400)),
        Placement(windowID: bottomRight, frame: BTRect(x: 600, y: 400, width: 400, height: 400)),
    ]
    // The first tick shrinks the right column; the second completes growth.
    for _ in 0..<2 {
        #expect(coordinator.applyLive(transaction: &transaction, placements: sample, validateParticipants: false).isApplied)
    }
    let frame = { (id: WindowID) in system.windows.first { $0.id == id }!.frame }
    #expect(frame(topLeft).size.width == 600, "\(system.windows.map(\.frame))")
    #expect(frame(bottomLeft).maxX <= frame(bottomRight).minX + 0.5, "\(system.windows.map(\.frame))")
}

/// A live divider tick asks a window to shrink below a minimum it never
/// reported. The window that would grow into it waits for that tick, so the
/// two never overlap while the divider learns the minimum.
@Test(.macOSTestApplication) @MainActor func liveTickHoldsTheGrowingWindowWhenItsNeighbourRefuses() throws {
    let (system, coordinator) = sharedEdgeFixture()
    system.enforcedMinimumWidths[system.windows[1].id] = 450
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let outcome = coordinator.applyLive(transaction: &transaction, placements: [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 600, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
    ], validateParticipants: false)
    #expect(outcome.isApplied)
    let grown = system.windows[0].frame, refused = system.windows[1].frame
    #expect(grown.maxX <= refused.minX + 0.5, "grew to \(grown) over \(refused)")
    // A later tick within the minimum still applies normally.
    _ = coordinator.applyLive(transaction: &transaction, placements: [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 540, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 540, y: 0, width: 460, height: 800)),
    ], validateParticipants: false)
    #expect(system.windows[0].frame.size.width == 540)
}

/// A held window waits for its neighbour. A tick without a new sample that
/// writes nothing cannot release it, so it does not ask for another tick;
/// a still pointer then stops the display ticks.
@Test(.macOSTestApplication) @MainActor func aHeldWindowDoesNotKeepIdleTicksAlive() throws {
    let (system, coordinator) = sharedEdgeFixture()
    system.enforcedMinimumWidths[system.windows[1].id] = 450
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    let sample = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 600, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
    ]
    #expect(coordinator.applyLive(transaction: &transaction, placements: sample, validateParticipants: false).isApplied)
    // The growing window trails the shrinking neighbour's first write.
    try #require(transaction.hasTrailingWrites)
    let writes = system.frameWriteCounts
    // The neighbour refused, so the next tick holds the growing window.
    #expect(coordinator.applyLive(transaction: &transaction, placements: sample, validateParticipants: false).isApplied)
    #expect(system.frameWriteCounts == writes)
    #expect(!transaction.hasTrailingWrites)
    #expect(system.windows[0].frame.maxX <= system.windows[1].frame.minX + 0.5)
}

/// A held window still asks for another tick when the neighbour was
/// written: that write can give up the space, and the next tick, without a
/// new sample, then completes the growing window.
@Test(.macOSTestApplication) @MainActor func aHeldWindowCompletesAfterItsNeighbourGivesWay() throws {
    let (system, coordinator) = sharedEdgeFixture()
    let left = system.windows[0].id, right = system.windows[1].id
    system.enforcedMinimumWidths[right] = 450
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    func sample(_ edge: Double) -> [Placement] {
        [Placement(windowID: left, frame: BTRect(x: 0, y: 0, width: edge, height: 800)),
         Placement(windowID: right, frame: BTRect(x: edge, y: 0, width: 1000 - edge, height: 800))]
    }
    _ = coordinator.applyLive(transaction: &transaction, placements: sample(600), validateParticipants: false)
    // The application now accepts the smaller size.
    system.enforcedMinimumWidths[right] = nil
    #expect(coordinator.applyLive(transaction: &transaction, placements: sample(620), validateParticipants: false).isApplied)
    #expect(system.windows[1].frame.minX == 620)
    #expect(system.windows[0].frame.maxX <= 500.5)
    #expect(transaction.hasTrailingWrites)
    #expect(coordinator.applyLive(transaction: &transaction, placements: sample(620), validateParticipants: false).isApplied)
    #expect(system.windows[0].frame.maxX == 620)
    #expect(!transaction.hasTrailingWrites)
}

/// A live tick writes every application before it reports a failure, so
/// a rejected tick can leave other windows at the new sample. Rollback
/// shrinks those windows back before it regrows their neighbours.
@Test(.macOSTestApplication) @MainActor func rejectedLiveTickShrinksBackBeforeItRegrows() throws {
    let (system, coordinator) = sharedEdgeFixture()
    let left = system.windows[0].id, right = system.windows[1].id
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [left, right]).startedTransaction)
    func tick(_ edge: Double) -> WindowMutationOutcome {
        coordinator.applyLive(transaction: &transaction, placements: [
            Placement(windowID: left, frame: BTRect(x: 0, y: 0, width: edge, height: 800)),
            Placement(windowID: right, frame: BTRect(x: edge, y: 0, width: 1000 - edge, height: 800)),
        ], validateParticipants: false)
    }
    #expect(tick(480).isApplied)
    // The shrinking left window's write fails after its size lands; the
    // growing right window has already taken the previous sample.
    system.partiallyFailedFrameWriteNumbers[left] = [2]
    #expect(!tick(460).isApplied)
    let batch = try #require(system.frameWriteBatches.last)
    // Writes go in window order; the rollback starts with the right window,
    // which shrinks back, before the left window regrows.
    #expect(batch == [left, right, right, left])
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 480, height: 800))
    #expect(system.windows[1].frame == BTRect(x: 500, y: 0, width: 500, height: 800))
}

/// A corrective commit after a first commit compares each window with the
/// frame it was given, not the frame from before the gesture. The window
/// that must shrink back is written before its neighbour grows.
@Test(.macOSTestApplication) @MainActor func aCorrectiveCommitShrinksFromTheCommittedFrames() throws {
    let (system, coordinator) = sharedEdgeFixture()
    let left = system.windows[0].id, right = system.windows[1].id
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [left, right]).startedTransaction)
    #expect(coordinator.commit(transaction: &transaction, placements: [
        Placement(windowID: left, frame: BTRect(x: 0, y: 0, width: 700, height: 800)),
        Placement(windowID: right, frame: BTRect(x: 700, y: 0, width: 300, height: 800)),
    ], recordHistory: false).isApplied)
    // Still wider than before the gesture, but narrower than committed.
    #expect(coordinator.commit(transaction: &transaction, placements: [
        Placement(windowID: left, frame: BTRect(x: 0, y: 0, width: 600, height: 800)),
        Placement(windowID: right, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
    ], recordHistory: false).isApplied)
    #expect(system.frameWriteBatches.last == [left, right])
}

/// A slow drag moves less than the write tolerance per tick. Each tick must
/// compare with the frame the window reported, not with the last request,
/// or the adapter would skip every size write and only move the window.
@Test(.macOSTestApplication) @MainActor func slowLiveTicksCompareWithTheMeasuredFrame() throws {
    let (system, coordinator) = sharedEdgeFixture()
    system.roundsSizesAndReportsReadback = true
    let shrinking = system.windows[1].id
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    for step in 1...4 {
        let edge = 500 + 0.3 * Double(step)
        _ = coordinator.applyLive(transaction: &transaction, placements: [
            Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: edge, height: 800)),
            Placement(windowID: shrinking, frame: BTRect(x: edge, y: 0, width: 1000 - edge, height: 800)),
        ], validateParticipants: false)
    }
    let hints = try #require(system.recordedKnownCurrentFrames[shrinking])
    // After the first write, every hint is a size the window reported.
    #expect(hints.dropFirst().allSatisfy { hint in
        guard let hint else { return false }
        return hint.size.width == hint.size.width.rounded()
    })
}

/// Over a steady drag, the growing window takes each sample one tick after
/// its shrinking neighbour, so the two never overlap.
@Test(.macOSTestApplication) @MainActor func liveTicksLetTheGrowingWindowTrailByOneSample() throws {
    let (system, coordinator) = sharedEdgeFixture()
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    var edges: [Double] = []
    for step in 1...5 {
        let edge = 500 + 10 * Double(step)
        edges.append(edge)
        _ = coordinator.applyLive(transaction: &transaction, placements: [
            Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: edge, height: 800)),
            Placement(windowID: system.windows[1].id, frame: BTRect(x: edge, y: 0, width: 1000 - edge, height: 800)),
        ], validateParticipants: false)
        let grown = system.windows[0].frame, shrunk = system.windows[1].frame
        #expect(shrunk.minX == edge)
        #expect(grown.maxX <= shrunk.minX)
        #expect(grown.maxX == (step == 1 ? 500 : edges[step - 2]))
    }
    #expect(transaction.hasTrailingWrites)
    // A tick without a new sample completes the growing window.
    _ = coordinator.applyLive(transaction: &transaction, placements: transaction.proposedPlacements, validateParticipants: false)
    #expect(system.windows[0].frame.maxX == 550)
    #expect(!transaction.hasTrailingWrites)
}

/// A rejected tick that only completes a trailing window clears the
/// trailing mark, so a still pointer does not retry it every display tick.
@Test(.macOSTestApplication) @MainActor func aRejectedTrailingTickDoesNotKeepRetrying() throws {
    let (system, coordinator) = sharedEdgeFixture()
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(system.windows.map(\.id))).startedTransaction)
    _ = coordinator.applyLive(transaction: &transaction, placements: [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 520, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 520, y: 0, width: 480, height: 800)),
    ], validateParticipants: false)
    try #require(transaction.hasTrailingWrites)
    system.failingWindowID = system.windows[0].id
    let outcome = coordinator.applyLive(transaction: &transaction, placements: transaction.proposedPlacements,
                                        validateParticipants: false)
    #expect(!outcome.isApplied)
    #expect(!transaction.hasTrailingWrites)
}

/// At a junction a window can shrink in width and grow in height in one
/// tick. Its height trails one tick, like any growing window, so it never
/// grows into the window below before that window has moved.
@Test(.macOSTestApplication) @MainActor func liveJunctionTickTrailsTheGrowingAxisOfAMixedWindow() throws {
    let system = FakeWindowSystem()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 400)
    system.addSecondWindow()
    system.windows[1].frame = BTRect(x: 0, y: 400, width: 500, height: 400)
    let coordinator = WindowCoordinator(system: system)
    let top = system.windows[0].id, bottom = system.windows[1].id
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [top, bottom]).startedTransaction)
    let tick = [
        Placement(windowID: top, frame: BTRect(x: 0, y: 0, width: 450, height: 450)),
        Placement(windowID: bottom, frame: BTRect(x: 0, y: 450, width: 500, height: 350)),
    ]
    #expect(coordinator.applyLive(transaction: &transaction, placements: tick, validateParticipants: false).isApplied)
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 450, height: 400))
    #expect(system.windows[1].frame == BTRect(x: 0, y: 450, width: 500, height: 350))
    // The next tick sends the rest of the change.
    #expect(coordinator.applyLive(transaction: &transaction, placements: tick, validateParticipants: false).isApplied)
    #expect(system.windows[0].frame == BTRect(x: 0, y: 0, width: 450, height: 450))
}

/// A concurrent batch can fail in more than one application. Rollback reads
/// every attempted window, so each restoring write starts from that
/// window's real frame, not from the frame it was asked to take.
@Test(.macOSTestApplication) @MainActor func batchRollbackStartsFromEveryWindowsRealFrame() throws {
    let system = FakeWindowSystem()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.addSecondWindow()
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    system.attemptsWholeBatch = true
    let first = system.windows[0], second = system.windows[1]
    // Both applications take the new size and refuse the new position.
    for id in [first.id, second.id] {
        system.partiallyFailedFrameWriteNumbers[id] = [system.frameWriteCounts[id, default: 0] + 1]
    }
    let coordinator = WindowCoordinator(system: system)
    let outcome = coordinator.applyPlacements([
        Placement(windowID: first.id, frame: BTRect(x: 100, y: 0, width: 400, height: 800)),
        Placement(windowID: second.id, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
    ])
    #expect(!outcome.isApplied)
    #expect(system.windows.first { $0.id == first.id }?.frame == first.frame)
    #expect(system.windows.first { $0.id == second.id }?.frame == second.frame)
    for window in [first, second] {
        let hint = system.recordedKnownCurrentFrames[window.id]?.last ?? nil
        #expect(hint == BTRect(x: window.frame.minX, y: 0, width: 400, height: 800), "\(window.id): \(String(describing: hint))")
    }
}

/// A batch that fails while it is prepared writes nothing. Its rollback must
/// not return a window from the live drag to the frame from before the drag.
@Test(.macOSTestApplication) @MainActor func batchThatFailsBeforeWritingMovesNoWindow() throws {
    let system = FakeWindowSystem()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.addSecondWindow()
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    let first = system.windows[0].id, second = system.windows[1].id
    let coordinator = WindowCoordinator(system: system)
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [first, second]).startedTransaction)
    let placements = [
        Placement(windowID: first, frame: BTRect(x: 0, y: 0, width: 400, height: 800)),
        Placement(windowID: second, frame: BTRect(x: 400, y: 0, width: 600, height: 800)),
    ]
    for _ in 1...2 { _ = coordinator.applyLive(transaction: &transaction, placements: placements, validateParticipants: false) }
    let dragged = system.windows.map(\.frame)
    let writes = system.frameWriteCounts
    system.unpreparedBatchWindowID = second
    #expect(!coordinator.commit(transaction: &transaction, placements: placements).isApplied)
    #expect(system.frameWriteCounts == writes)
    #expect(system.windows.map(\.frame) == dragged)
}

/// A committed layout writes every application at once, but in two passes:
/// windows that shrink, then windows that grow. A growing window never
/// covers a neighbour from another application that has not made room.
@Test(.macOSTestApplication) func committedBatchesShrinkInOnePassBeforeTheyGrow() {
    let a = WindowID(rawValue: "a"), b = WindowID(rawValue: "b"), c = WindowID(rawValue: "c")
    let known = [
        a: BTRect(x: 0, y: 0, width: 500, height: 800),
        b: BTRect(x: 500, y: 0, width: 500, height: 800),
    ]
    let writes = [
        Placement(windowID: a, frame: BTRect(x: 0, y: 0, width: 600, height: 800)),
        Placement(windowID: b, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
        Placement(windowID: c, frame: BTRect(x: 0, y: 0, width: 100, height: 100)),
    ]
    let passes = AccessibilityWindowSystem.shrinkingFirstPasses(writes, knownCurrentFrames: known)
    #expect(passes.map { $0.map(\.windowID) } == [[b], [a, c]])
    #expect(AccessibilityWindowSystem.shrinkingFirstPasses(Array(writes.prefix(1)), knownCurrentFrames: known)
        .map { $0.map(\.windowID) } == [[a]])
}

/// Several applications can fail in one concurrent batch. No window keeps
/// an expectation for a frame it never reached, so a later real move to that
/// frame is not mistaken for BetterTile's own write.
@Test(.macOSTestApplication) @MainActor func aFailedBatchExpectsNoFrameAWindowNeverReached() throws {
    let system = FakeWindowSystem()
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.addSecondWindow()
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 800)
    system.attemptsWholeBatch = true
    let first = system.windows[0].id, second = system.windows[1].id
    for id in [first, second] {
        system.partiallyFailedFrameWriteNumbers[id] = [system.frameWriteCounts[id, default: 0] + 1]
    }
    let coordinator = WindowCoordinator(system: system)
    let requested = [
        Placement(windowID: first, frame: BTRect(x: 100, y: 0, width: 400, height: 800)),
        Placement(windowID: second, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
    ]
    #expect(!coordinator.applyPlacements(requested).isApplied)
    for placement in requested {
        #expect(!coordinator.matchesExpectedMutation(windowID: placement.windowID, actualFrame: placement.frame))
    }
}

/// A committed batch writes shrinking windows first. When a shrink fails,
/// the growing windows are not written over the window that kept its room.
@Test(.macOSTestApplication) @MainActor func aFailedShrinkStopsTheGrowingPass() throws {
    let (system, coordinator) = sharedEdgeFixture()
    system.attemptsWholeBatch = true
    let left = system.windows[0].id, right = system.windows[1].id
    system.failingWindowID = right
    let leftFrame = system.windows[0].frame
    #expect(!coordinator.applyPlacements([
        Placement(windowID: left, frame: BTRect(x: 0, y: 0, width: 600, height: 800)),
        Placement(windowID: right, frame: BTRect(x: 600, y: 0, width: 400, height: 800)),
    ]).isApplied)
    #expect(system.frameWriteCounts[left, default: 0] == 0)
    #expect(system.windows[0].frame == leftFrame)
}

/// A live tick that fails before writing anything, such as while an
/// application is held as unresponsive, rolls nothing back. It is a
/// transient failure: the gesture continues and the next tick writes every
/// window.
@Test(.macOSTestApplication) @MainActor func aLiveTickThatWritesNothingFailsWithoutARollback() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let ids = system.windows.map(\.id)
    let baseline = system.windows.map { Placement(windowID: $0.id, frame: $0.frame) }
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(ids)).startedTransaction)
    let target = baseline.map { Placement(windowID: $0.windowID, frame: $0.frame.offsetBy(dx: -20, dy: 0)) }
    // A rollback write to the held application would fail too.
    system.unpreparedIntermediateWindowID = ids[1]
    system.failingWindowID = ids[1]
    let writes = system.frameWriteCounts
    guard case .failed = coordinator.applyLive(transaction: &transaction, placements: target, validateParticipants: false) else {
        Issue.record("Expected a transient failure, not a degraded rollback"); return
    }
    #expect(system.frameWriteCounts == writes)
    #expect(!transaction.hasDegradedApply)
    #expect(system.windows.map(\.frame) == baseline.map(\.frame))

    system.unpreparedIntermediateWindowID = nil
    system.failingWindowID = nil
    #expect(coordinator.applyLive(transaction: &transaction, placements: target, validateParticipants: false).isApplied)
    #expect(system.windows.map(\.frame) == target.map(\.frame))
}

/// An application that first stops answering during a live tick's write
/// cannot take its rollback either. The tick fails without counting that
/// as a failed rollback: the next tick or the release rewrites the window.
@Test(.macOSTestApplication) @MainActor func aWindowHeldMidTickIsSkippedByTheRollback() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let ids = system.windows.map(\.id)
    let baseline = system.windows.map { Placement(windowID: $0.id, frame: $0.frame) }
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(ids)).startedTransaction)
    let target = baseline.map { Placement(windowID: $0.windowID, frame: $0.frame.offsetBy(dx: -20, dy: 0)) }
    // The second window's write and its rollback both fail, and the
    // application is held by then.
    system.failingWindowID = ids[1]
    system.heldWindowIDs = [ids[1]]
    guard case .failed = coordinator.applyLive(transaction: &transaction, placements: target, validateParticipants: false) else {
        Issue.record("Expected a transient failure, not a degraded rollback"); return
    }
    #expect(!transaction.hasDegradedApply)
    // The window that took the sample was put back.
    #expect(system.windows[0].frame == baseline[0].frame)

    system.failingWindowID = nil
    system.heldWindowIDs = []
    #expect(coordinator.applyLive(transaction: &transaction, placements: target, validateParticipants: false).isApplied)
    #expect(system.windows.map(\.frame) == target.map(\.frame))
}


/// A drag drop is checked on the display the overlay showed it on. The
/// dragged window's snapshot can name the neighbouring display, because its
/// center crossed the shared edge during the gesture.
@Test(.macOSTestApplication) @MainActor func dragDropsValidateReachabilityOnTheDropDisplay() {
    let system = FakeWindowSystem()
    let first = system.availableDisplays[0].id
    let second = DisplayID(rawValue: "second")
    system.availableDisplays.append(DisplaySnapshot(
        id: second,
        frame: BTRect(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: BTRect(x: 1000, y: 0, width: 1000, height: 800)
    ))
    system.windows[0].frame.origin.x = 750
    system.windows[0].displayID = second
    let id = system.windows[0].id
    let coordinator = WindowCoordinator(system: system)
    let rightHalf = Placement(windowID: id, frame: BTRect(x: 500, y: 0, width: 500, height: 800))

    // Without a drop destination the window's own display still decides.
    #expect(coordinator.applyPlacements([rightHalf]) == .failed(reason: "A window would have been placed off screen."))
    #expect(system.frameWriteCounts.isEmpty)

    let destination = DropDestination(displayID: first, sourceWindowID: id)
    #expect(coordinator.applyPlacements([rightHalf], destination: destination).isApplied)
    #expect(system.windows[0].frame == rightHalf.frame)

    // A frame mostly off the drop's display is still rejected.
    let mostlyOff = Placement(windowID: id, frame: BTRect(x: 700, y: 0, width: 800, height: 800))
    system.windows[0].displayID = second
    #expect(coordinator.applyPlacements([mostlyOff], destination: destination)
        == .failed(reason: "A window would have been placed off screen."))
    #expect(system.windows[0].frame == rightHalf.frame)

    // The focus-drop path uses the same destination.
    #expect(coordinator.applyFocusDrop(placement: Placement(windowID: id, frame: system.availableDisplays[0].visibleFrame),
                                       minimizing: [], sourceBaselineFrame: rightHalf.frame,
                                       destination: destination).isApplied)
}

/// The dragged window is checked against the minimum the overlay planned
/// with, so a larger minimum read at release cannot veto the shown frame. A
/// frame below the overlay's own minimum is still rejected.
@Test(.macOSTestApplication, arguments: [700.0, 750.0]) @MainActor
func dropMinimumSizeCheckUsesTheOverlaysMinimum(overlayMinimum: Double) {
    let system = FakeWindowSystem()
    system.windows[0].constraints.minimumSize = BTSize(width: 760, height: 80)
    let id = system.windows[0].id
    let coordinator = WindowCoordinator(system: system)
    let shown = Placement(windowID: id, frame: BTRect(x: 300, y: 0, width: 700, height: 800))
    let destination = DropDestination(displayID: system.availableDisplays[0].id, sourceWindowID: id,
                                      minimumSizes: [id: BTSize(width: overlayMinimum, height: 80)])
    let outcome = coordinator.applyPlacements([shown], destination: destination)
    #expect(outcome == (overlayMinimum <= 700 ? .applied : .failed(reason: "A window reached its minimum size.")))
    // Without the overlay's minimum, the current one decides.
    if overlayMinimum <= 700 {
        system.windows[0].frame = BTRect(x: 0, y: 0, width: 800, height: 800)
        #expect(coordinator.applyPlacements([shown], destination: DropDestination(
            displayID: system.availableDisplays[0].id, sourceWindowID: id))
            == .failed(reason: "A window reached its minimum size."))
    }
}

/// Only the dragged window is checked on the drop's display. A peer that an
/// application moved to another display during the drag keeps its own
/// display, so the drop is rejected instead of pulling the peer back.
@Test(.macOSTestApplication) @MainActor func dropDestinationAppliesOnlyToTheDraggedWindow() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let first = system.availableDisplays[0].id
    let second = DisplayID(rawValue: "second")
    system.availableDisplays.append(DisplaySnapshot(
        id: second,
        frame: BTRect(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: BTRect(x: 1000, y: 0, width: 1000, height: 800)
    ))
    let source = system.windows[0].id, peer = system.windows[1].id
    system.windows[0].frame.origin.x = 750
    system.windows[0].displayID = second
    system.windows[1].frame = BTRect(x: 1200, y: 200, width: 200, height: 400)
    system.windows[1].displayID = second
    let coordinator = WindowCoordinator(system: system)
    let placements = [
        Placement(windowID: source, frame: BTRect(x: 500, y: 0, width: 500, height: 800)),
        Placement(windowID: peer, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
    ]
    let destination = DropDestination(displayID: first, sourceWindowID: source)
    #expect(coordinator.applyPlacements(placements, destination: destination)
        == .failed(reason: "A window would have been placed off screen."))
    #expect(system.frameWriteCounts.isEmpty)
    // With the peer back on the drop's display, the same drop applies.
    system.windows[1].frame = BTRect(x: 800, y: 200, width: 200, height: 400)
    system.windows[1].displayID = first
    #expect(coordinator.applyPlacements(placements, destination: destination).isApplied)
}

/// A window moved to a display with another backing scale can report its old
/// size at the new origin straight after the write. That readback is no
/// minimum, and a later read at the requested size drops it.
@Test(.macOSTestApplication) @MainActor func aMoveToAnotherDisplayThatReportsTheOldSizeIsNotLearned() async throws {
    let system = FakeWindowSystem()
    let id = system.windows[0].id
    system.availableDisplays.append(DisplaySnapshot(
        id: DisplayID(rawValue: "second"),
        frame: BTRect(x: 1000, y: 0, width: 1600, height: 1000),
        visibleFrame: BTRect(x: 1000, y: 0, width: 1600, height: 1000),
        isMain: false
    ))
    system.sizeApplicationDelays[id] = .milliseconds(30)
    var learner = WindowMinimumSizeLearner()
    var readback: BTRect?
    system.writeReadbackHandler = { windowID, requested, previous, actual in
        readback = actual
        learner.observeWriteReadback(windowID: windowID, application: "com.example.Editor",
                                     requested: requested, previous: previous, actual: actual,
                                     now: ProcessInfo.processInfo.systemUptime)
    }
    let target = BTRect(x: 1200, y: 100, width: 500, height: 300)
    try system.setFrame(target, knownCurrentFrame: system.windows[0].frame, for: id)
    #expect(readback == BTRect(x: 1200, y: 100, width: 600, height: 400))
    #expect(system.windows[0].displayID == DisplayID(rawValue: "second"))
    #expect(learner.learnedSizes.isEmpty)
    try await Task.sleep(for: .milliseconds(60))
    let later = try system.windowSnapshots(ids: [id]).first?.frame
    #expect(later == target)
    learner.confirmClampCandidate(windowID: id, application: "com.example.Editor",
                                  size: target.size, now: ProcessInfo.processInfo.systemUptime + 1)
    #expect(learner.learnedSizes.isEmpty)
    #expect(learner.applicationSizes.isEmpty)
}

@Test(.macOSTestApplication) @MainActor func confirmedClosureRetiresOnlyItsWindowStateAndPreservesSurvivorRestore() {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let survivor = system.windows[0]
    let closing = system.windows[1]
    #expect(coordinator.applyPlacements([
        Placement(windowID: survivor.id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: closing.id, frame: BTRect(x: 500, y: 0, width: 500, height: 800)),
    ]).isApplied)
    coordinator.removeClosedWindow(closing.id)
    #expect(coordinator.retainedState(for: closing.id) == .init(
        historyFrames: 0, hasGeneration: false, expectedMutations: 0, hasBaseline: false, hasShortcutCycle: false))
    system.windows.removeAll { $0.id == closing.id }
    #expect(coordinator.performAction(.restore))
    #expect(system.windows[0].frame == survivor.frame)
}

@Test(.macOSTestApplication, arguments: [0, 1]) @MainActor
func cancellationRestoresSurvivorWithoutRevivingClosedParticipant(closingIndex: Int) throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let coordinator = WindowCoordinator(system: system)
    let baseline = system.windows
    let closing = baseline[closingIndex]
    let survivor = baseline[1 - closingIndex]
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(baseline.map(\.id))).startedTransaction)
    #expect(coordinator.applyLive(transaction: &transaction, placements: [
        Placement(windowID: baseline[0].id, frame: BTRect(x: 0, y: 0, width: 650, height: 800)),
        Placement(windowID: baseline[1].id, frame: BTRect(x: 650, y: 0, width: 350, height: 800)),
    ]).isApplied)
    coordinator.removeClosedWindow(closing.id)
    system.windows.removeAll { $0.id == closing.id }
    let closedWrites = system.frameWriteCounts[closing.id]
    #expect(coordinator.cancel(transaction: transaction).isApplied)
    #expect(system.windows[0].frame == survivor.frame)
    #expect(system.frameWriteCounts[closing.id] == closedWrites)
    coordinator.finishLive(transaction: transaction)
    coordinator.recordHistory(transaction.baselineFrames)
    #expect(coordinator.retainedState(for: closing.id) == .init(
        historyFrames: 0, hasGeneration: false, expectedMutations: 0, hasBaseline: false, hasShortcutCycle: false))
}

/// Production registry IDs are unique. Reusing a fake ID also must not let an
/// old positive settlement token finish a later write's ownership.
@Test(.macOSTestApplication) @MainActor func retiredWindowTokensCannotFinishAReusedFakeIdentity() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    #expect(coordinator.performAction(.leftHalf))
    let oldGeneration = coordinator.mutationGeneration(for: id)
    coordinator.removeClosedWindow(id)
    #expect(coordinator.performAction(.rightHalf))
    let newGeneration = coordinator.mutationGeneration(for: id)
    #expect(newGeneration > oldGeneration)
    coordinator.finishExpectedMutations(upTo: [id: oldGeneration])
    #expect(coordinator.matchesExpectedMutation(windowID: id, actualFrame: system.windows[0].frame))
    #expect(coordinator.retainedState(for: id).hasShortcutCycle)
}

@Test(.macOSTestApplication) @MainActor func retiredWindowDoesNotReceiveAnAuthoritativeSettlementRetry() async {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let target = BTRect(x: 0, y: 0, width: 500, height: 800)
    let placements = [Placement(windowID: id, frame: target)]
    system.ignoredFrameWriteCounts[id] = 1
    #expect(coordinator.applyPlacements(placements).isApplied)
    var started = false
    let settlement = Task { @MainActor in
        started = true
        return await coordinator.settleAuthoritativePlacements(placements, retryDelay: .milliseconds(20))
    }
    while !started { await Task.yield() }
    coordinator.removeClosedWindow(id)
    // A stale readable snapshot is deliberately left behind by this fake.
    #expect(!(await settlement.value).isApplied)
    #expect(system.frameWriteCounts[id] == 1)
    #expect(!coordinator.retainedState(for: id).hasGeneration)
}

@Test(.macOSTestApplication) @MainActor func repeatedConfirmedClosuresRetainOnlySurvivingWindowOwnership() {
    let system = FakeWindowSystem()
    let survivor = system.windows[0]
    let coordinator = WindowCoordinator(system: system)
    #expect(coordinator.performAction(.leftHalf))
    let survivorState = coordinator.retainedState(for: survivor.id)
    var retiredIDs: [WindowID] = []
    for sequence in 0..<256 {
        var closing = survivor
        closing.id = WindowID(rawValue: "closing-\(sequence)")
        system.windows.append(closing)
        #expect(coordinator.applyPlacements([Placement(windowID: closing.id,
            frame: BTRect(x: 500, y: 0, width: 500, height: 800))]).isApplied)
        coordinator.removeClosedWindow(closing.id)
        system.windows.removeAll { $0.id == closing.id }
        retiredIDs.append(closing.id)
    }
    for id in retiredIDs {
        #expect(coordinator.retainedState(for: id) == .init(
            historyFrames: 0, hasGeneration: false, expectedMutations: 0, hasBaseline: false, hasShortcutCycle: false))
    }
    #expect(coordinator.retainedWindowKeyCounts.generations == 1)
    #expect(coordinator.retainedWindowKeyCounts.expectations == 1)
    #expect(coordinator.retainedWindowKeyCounts.baselines == 0)
    // The latest batch baseline can change, but survivor history and ownership stay.
    #expect(coordinator.retainedState(for: survivor.id).historyFrames == survivorState.historyFrames)
    #expect(coordinator.retainedState(for: survivor.id).hasGeneration)
    #expect(coordinator.performAction(.restore))
    #expect(system.windows[0].frame == survivor.frame)
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func unavailableSurvivorStillReceivesCancellationAndRetainsRestore(rejectRestore: Bool) throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let baseline = system.windows[0]
    #expect(coordinator.performAction(.leftHalf))
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [baseline.id]).startedTransaction)
    #expect(coordinator.applyLive(transaction: &transaction, placements: [Placement(windowID: baseline.id,
        frame: BTRect(x: 0, y: 0, width: 650, height: 800))]).isApplied)
    system.unreadableWindowIDs = [baseline.id]
    if rejectRestore { system.failingWindowID = baseline.id }
    let writes = system.frameWriteCounts[baseline.id, default: 0]
    let outcome = coordinator.cancel(transaction: transaction)
    if rejectRestore { guard case .degraded = outcome else { Issue.record("Rejected survivor restoration must degrade"); return } }
    else { #expect(outcome.isApplied) }
    #expect(system.frameWriteCounts[baseline.id, default: 0] > writes)
    #expect(coordinator.retainedState(for: baseline.id).historyFrames == 1)
    #expect(coordinator.retainedState(for: baseline.id).hasGeneration)
    system.unreadableWindowIDs = []
    system.failingWindowID = nil
    #expect(coordinator.performAction(.restore))
    #expect(system.windows[0].frame == baseline.frame)
}

@Test(.macOSTestApplication) @MainActor func cancellationOfEntirelyRetiredTransactionWritesNothing() throws {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    var transaction = try #require(coordinator.beginTransaction(windowIDs: [id]).startedTransaction)
    #expect(coordinator.applyLive(transaction: &transaction, placements: [Placement(windowID: id,
        frame: BTRect(x: 0, y: 0, width: 650, height: 800))]).isApplied)
    coordinator.removeClosedWindow(id)
    system.windows = []
    let writes = system.frameWriteCounts
    #expect(coordinator.cancel(transaction: transaction).isApplied)
    #expect(system.frameWriteCounts == writes)
}

@Test(.macOSTestApplication) @MainActor func cancellationDoesNotWriteUntouchedParticipants() throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let baseline = system.windows
    let coordinator = WindowCoordinator(system: system)
    var transaction = try #require(coordinator.beginTransaction(windowIDs: Set(baseline.map(\.id))).startedTransaction)
    #expect(coordinator.applyLive(transaction: &transaction, placements: [
        Placement(windowID: baseline[0].id, frame: BTRect(x: 0, y: 0, width: 400, height: 400)),
        Placement(windowID: baseline[1].id, frame: baseline[1].frame),
    ], validateParticipants: false).isApplied)
    #expect(coordinator.mutationGeneration(for: baseline[1].id) == 0)
    #expect(coordinator.cancel(transaction: transaction).isApplied)
    #expect(system.windows.map(\.frame) == baseline.map(\.frame))
    #expect(system.frameWriteCounts[baseline[1].id] == nil)
    #expect(coordinator.mutationGeneration(for: baseline[1].id) == 0)
}

@Test(.macOSTestApplication) @MainActor func retirementBeforeScheduledSettlementStartsCannotRetry() async {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let id = system.windows[0].id
    let placements = [Placement(windowID: id, frame: BTRect(x: 0, y: 0, width: 500, height: 800))]
    system.ignoredFrameWriteCounts[id] = 1
    #expect(coordinator.applyPlacements(placements).isApplied)
    let ownership = [id: coordinator.mutationGeneration(for: id)]
    let settlement = Task { @MainActor in
        await coordinator.settleAuthoritativePlacements(placements, since: ownership, retryDelay: .zero)
    }
    coordinator.removeClosedWindow(id)
    #expect(!(await settlement.value).isApplied)
    #expect(system.frameWriteCounts[id] == 1)
    #expect(!coordinator.retainedState(for: id).hasGeneration)
}

/// Saved Layouts names the window that kept a larger size. The coordinator's rollback restores the frame,
/// so it must record the refused size before it rolls back.
@Test(.macOSTestApplication) @MainActor func aFailedBatchRecordsTheSizeAWindowKeptBeforeTheRollback() {
    let system = FakeWindowSystem()
    let first = system.windows[0]
    var second = first
    second.id = WindowID(rawValue: "second")
    second.frame = BTRect(x: 500, y: 0, width: 500, height: 900)
    system.windows.append(second)
    system.enforcedMinimumHeights[second.id] = 900
    system.failedFrameWriteNumbers[first.id] = [1]
    let coordinator = WindowCoordinator(system: system)
    let outcome = coordinator.applyPlacements([
        Placement(windowID: second.id, frame: BTRect(x: 500, y: 0, width: 500, height: 484)),
        Placement(windowID: first.id, frame: BTRect(x: 0, y: 0, width: 500, height: 484)),
    ], recordHistory: false)
    #expect(!outcome.isApplied)
    #expect(coordinator.refusedSizes[second.id]?.height == 900)
    #expect(coordinator.refusedSizes[first.id] == nil)
    // The next batch starts clean, so refusals never outlive the batch that made them.
    system.failedFrameWriteNumbers = [:]
    system.windows[1].frame = BTRect(x: 500, y: 0, width: 500, height: 900)
    #expect(coordinator.applyPlacements([Placement(windowID: first.id, frame: BTRect(x: 0, y: 0, width: 500, height: 484))],
                                        recordHistory: false).isApplied)
    #expect(coordinator.refusedSizes.isEmpty)
    coordinator.resetRefusedSizes()
    #expect(coordinator.refusedSizes.isEmpty)
}

@Suite(.macOSTestApplication, .serialized) @MainActor
struct ReservedWorkAreaActionTests {
    private let origin = BTPoint(x: -12_000, y: -12_000)

    private func system() -> FakeWindowSystem {
        let system = FakeWindowSystem()
        let frame = rect(0, 0, 1_000, 800)
        system.availableDisplays = [DisplaySnapshot(id: DisplayID(rawValue: "main"),
            frame: frame, visibleFrame: rect(60, 24, 940, 726), isMain: true)]
        system.windows[0].frame = rect(200, 200, 600, 400)
        return system
    }

    private func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> BTRect {
        BTRect(x: origin.x + x, y: origin.y + y, width: width, height: height)
    }

    @Test(arguments: [WindowAction.leftThird, .centerThird, .rightThird, .maximize, .almostMaximize])
    func exactActionUsesReservedWorkArea(action: WindowAction) throws {
        let system = system()
        system.availableDisplays[0].visibleFrame = rect(0, 24, 940, 776)
        let coordinator = WindowCoordinator(system: system)
        let plan = try #require(coordinator.planExact(action, for: system.windows[0].id).readyPlan)
        let expected: BTRect = switch action {
        case .leftThird: rect(0, 24, 940.0 / 3, 776)
        case .centerThird: rect(940.0 / 3, 24, 940.0 / 3, 776)
        case .rightThird: rect(940.0 * 2 / 3, 24, 940.0 / 3, 776)
        case .maximize: rect(0, 24, 940, 776)
        default: rect(24, 48, 892, 728)
        }
        #expect(plan.targetFrame.approximatelyEquals(expected, tolerance: 0.001))
        #expect(coordinator.perform(plan).isApplied)
        #expect(system.windows[0].frame.approximatelyEquals(expected, tolerance: 0.001))
    }

    @Test(arguments: [WindowAction.nextDisplay, .previousDisplay])
    func displayTransferFollowsSpatialOrderNotEnumerationOrder(action: WindowAction) throws {
        let system = system()
        let west = DisplayID(rawValue: "west")
        let east = DisplayID(rawValue: "east")
        system.availableDisplays += [
            DisplaySnapshot(id: west, frame: rect(-1_000, 0, 1_000, 800), visibleFrame: rect(-1_000, 0, 1_000, 800)),
            DisplaySnapshot(id: east, frame: rect(1_000, 0, 1_000, 800), visibleFrame: rect(1_000, 0, 1_000, 800))]
        let coordinator = WindowCoordinator(system: system)
        // Enumeration is main, west, east; spatial order is west, main, east.
        // From main, enumeration order would pick west for Next Display and
        // east for Previous Display, the opposite of spatial order.
        let plan = try #require(coordinator.plan(action).readyPlan)
        let x = action == .nextDisplay ? 1_000.0 : -1_000.0
        #expect(plan.targetFrame.approximatelyEquals(rect(x + 148.936170212766, 193.939393939394, 638.297872340426, 440.771349862259), tolerance: 0.001))
        #expect(coordinator.perform(plan).isApplied)
        #expect(system.windows[0].displayID == (action == .nextDisplay ? east : west))
    }

    @Test func failedActionLeavesRestoreHistoryIntact() throws {
        let system = system()
        let original = system.windows[0].frame
        let id = system.windows[0].id
        let coordinator = WindowCoordinator(system: system)
        #expect(coordinator.performAction(.leftHalf))
        system.failedFrameWriteNumbers[id] = [2]
        #expect(!coordinator.performAction(.rightHalf))
        #expect(coordinator.performAction(.restore))
        #expect(system.windows[0].frame == original)
        #expect(coordinator.plan(.restore).readyPlan == nil)
    }

    @Test func transferThenRestoreReturnsToOriginalDisplayAndFrame() {
        let system = system()
        let original = system.windows[0].frame
        system.availableDisplays.append(DisplaySnapshot(id: DisplayID(rawValue: "east"),
            frame: rect(1_000, 0, 1_600, 1_000), visibleFrame: rect(1_000, 30, 1_600, 900)))
        let coordinator = WindowCoordinator(system: system)
        #expect(coordinator.performAction(.nextDisplay))
        #expect(coordinator.performAction(.restore))
        #expect(system.windows[0].frame == original)
        #expect(system.windows[0].displayID == system.availableDisplays[0].id)
    }
}
