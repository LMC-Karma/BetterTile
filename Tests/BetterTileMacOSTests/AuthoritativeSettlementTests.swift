import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

/// Two windows can have the same requested frame after Grow. Only one changed size.
@Test(.macOSTestApplication, arguments: ["settled", "overlap", "one read"]) @MainActor
func authoritativeSettlementReportsOnlyTheWindowThatKeptItsSize(_ condition: String) async {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let first = system.windows[0].id, second = system.windows[1].id
    let coordinator = WindowCoordinator(system: system)
    let requested = BTRect(x: 0, y: 0, width: 600, height: 800)
    let accepted = BTRect(x: 0, y: 0, width: 596, height: 800)
    let placements = [first, second].map { Placement(windowID: $0, frame: requested) }
    system.writeReadbackHandler = { [unowned system] id, frame, _, _ in
        guard let index = system.windows.firstIndex(where: { $0.id == id }) else { return }
        system.windows[index].frame = id == first ? accepted : frame
    }
    #expect(coordinator.applyPlacements(placements).isApplied)
    var samples = [[WindowID: BTRect]]()
    var confirmed: [WindowID: [BTRect]] = [:]
    let outcome = await coordinator.settleAuthoritativePlacements(placements,
        maximumRetries: condition == "one read" ? 0 : 2, retryDelay: .zero,
        floatingWindowIDs: condition == "overlap" ? [] : [first, second],
        accepts: { _, _ in true }, onSettledFrame: { confirmed[$0, default: []].append($1) },
        onAcceptedSizes: { samples.append($0) })
    // Only the second window is ready at the first check. The first needs two matching reads.
    #expect(confirmed[first] == (condition == "one read" ? nil : [accepted]))
    #expect(confirmed[second] == (condition == "one read" ? [requested] : [requested, requested]))
    #expect(outcome.isApplied == (condition == "settled"))
    #expect(samples == (condition == "settled" ? [[first: accepted]] : []))
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func authoritativeSettlementChecksFloatingFramesWithoutRejectingTheirOverlap(landed: Bool) async {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let tiled = system.windows[0].id
    let floating = system.windows[1].id
    let coordinator = WindowCoordinator(system: system)
    let placements = [
        Placement(windowID: tiled, frame: BTRect(x: 0, y: 0, width: 600, height: 800)),
        Placement(windowID: floating, frame: BTRect(x: 200, y: 200, width: 600, height: 400))
    ]
    #expect(coordinator.applyPlacements(placements).isApplied)
    if !landed { system.windows[1].frame.origin.x += 5 }
    let writes = system.frameWriteCounts
    let outcome = await coordinator.settleAuthoritativePlacements(placements,
        maximumRetries: 0, retryDelay: .zero, floatingWindowIDs: [floating])
    #expect(outcome.isApplied == landed)
    #expect(system.frameWriteCounts == writes)
}

@Test(.macOSTestApplication, arguments: [1.5, 2.0]) @MainActor
func authoritativeSettlementRejectsCompoundOverlap(offset: Double) async throws {
    let system = FakeWindowSystem()
    system.addSecondWindow()
    let left = system.windows[0].id
    let right = system.windows[1].id
    let coordinator = WindowCoordinator(system: system)
    let placements = [
        Placement(windowID: left, frame: BTRect(x: 0, y: 0, width: 499.5, height: 800)),
        Placement(windowID: right, frame: BTRect(x: 500.5, y: 0, width: 499.5, height: 800))
    ]
    system.writeReadbackHandler = { [unowned system] id, requested, _, _ in
        let index = system.windows.firstIndex { $0.id == id }!
        var actual = requested
        actual.origin.x += id == left ? offset : -offset
        if id == left { actual.size.width += offset }
        system.windows[index].frame = actual
    }
    #expect(coordinator.applyPlacements(placements).isApplied)
    let frames = Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })
    let overlap = try #require(frames[left]?.intersection(frames[right]!)).size.width
    #expect(abs(overlap - (3 * offset - 1)) < 0.001)
    #expect(BentoLayoutVerifier.overlappingWindowIDs(frames) == [left, right])
    let outcome = await coordinator.settleAuthoritativePlacements(placements, retryDelay: .zero)
    #expect(outcome == .failed(reason: "One or more windows did not settle at the requested frame."))
    #expect(system.frameWriteCounts[left] == 1)
    #expect(system.frameWriteCounts[right] == 1)
}

