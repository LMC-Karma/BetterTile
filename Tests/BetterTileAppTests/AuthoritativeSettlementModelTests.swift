import BetterTileCore
import Testing
@testable import BetterTileApp

@Test(.appTestApplication, arguments: ["mode", "workArea", "desktop"]) @MainActor
func authoritativeRepairRetryStopsWhenItsOwnerChanges(change: String) async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    system.windows.append(WindowSnapshot(id: WindowID(rawValue: "peer"), processIdentifier: 43,
        frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: system.mainDisplay.id))
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.tileCurrentDisplay()
    try await finishAuthoritativeSettlement(model, system)
    system.frameReadbackTransform = { _, requested in
        var actual = requested
        actual.size.height -= 3
        return actual
    }
    model.tileCurrentDisplay()
    let sampling = try #require(model.settlementTasks[system.mainDisplay.id])
    await system.joinSettlement(sampling, on: model)
    let retry = try #require(model.settlementTasks[system.mainDisplay.id])
    let writes = system.frameWriteCounts
    switch change {
    case "mode": model.setActiveMode(.manual)
    case "workArea": system.availableDisplays[0].visibleFrame.size.height -= 50
    default:
        let space = NativeSpaceID(rawValue: 99)
        system.desktopObservation = NativeDesktopObservation(
            currentSpaceByDisplay: [system.mainDisplay.id: space],
            knownSpacesByDisplay: [system.mainDisplay.id: [space]])
    }
    await system.joinSettlement(retry, on: model)
    #expect(system.frameWriteCounts == writes)
}

@MainActor private func finishAuthoritativeSettlement(
    _ model: BetterTileModel, _ system: FakeAppWindowSystem
) async throws {
    for _ in 0..<3 {
        guard let task = model.settlementTasks[system.mainDisplay.id] else { break }
        await system.joinSettlement(task, on: model)
    }
    try #require(model.settlementTasks[system.mainDisplay.id] == nil)
}

@Test(.appTestApplication) @MainActor
func authoritativeRepairWithFractionalBottomReadbackDoesNotDrift() async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let displayID = system.mainDisplay.id
    let bounds = BTRect(x: 0, y: 30, width: 2560, height: 1332)
    system.availableDisplays = [DisplaySnapshot(
        id: displayID, frame: BTRect(x: 0, y: 0, width: 2560, height: 1440),
        visibleFrame: bounds, isMain: true
    )]
    let ids = (0..<5).map { WindowID(rawValue: "fixture-\($0)") }
    func rows(_ a: Int, _ b: Int) -> BentoNode {
        .partition(BentoPartition(axis: .horizontal, children: [.leaf(ids[a]), .leaf(ids[b])]))
    }
    let tree = BentoLayoutState(
        root: .partition(BentoPartition(axis: .vertical, children: [.leaf(ids[0]), rows(1, 2), rows(3, 4)])),
        metrics: BentoLayoutMetrics(paneGap: 1)
    )
    let initial = tree.paneFrames(in: bounds)
    system.windows = ids.enumerated().map { index, id in
        WindowSnapshot(id: id, processIdentifier: Int32(42 + index), frame: initial[id]!, displayID: displayID)
    }
    system.focusedID = ids[0]
    system.frameReadbackTransform = { _, requested in
        var actual = requested
        actual.origin.x = requested.minX.rounded()
        actual.origin.y = requested.minY.rounded()
        actual.size.width = requested.size.width.rounded()
        actual.size.height = requested.size.height.rounded()
        if requested.size.height == 1332 { actual.size.height = 1331 }
        if requested.minY == 697 && requested.size.height == 665 { actual.size.height = 663.5 }
        return actual
    }
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.configuration.bentoInnerGap = 1
    var firstActual: [BTRect]?
    var firstRequested: [WindowID: BTRect]?
    for _ in 0..<10 {
        model.tileCurrentDisplay()
        try await finishAuthoritativeSettlement(model, system)
        #expect(model.statusMessage == nil)
        let actual = system.windows.map(\.frame)
        #expect(actual.contains { $0.minY == 697 && $0.size.height == 663.5 })
        let requested = system.requestedFrames.mapValues { $0.last! }
        if let firstActual { #expect(actual == firstActual) } else { firstActual = actual }
        if let firstRequested { #expect(requested == firstRequested) } else { firstRequested = requested }
    }
    #expect(firstRequested?.values.contains { $0.minY == 697 && $0.size.height == 665 } == true)
}
