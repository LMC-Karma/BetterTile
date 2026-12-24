import AppKit
import BetterTileCore
@testable import BetterTileMacOS
import Testing
@testable import BetterTileApp

@Test(.appTestApplication) @MainActor func switchingTabBarPresentationRefitsOnceAndShowCommandDoesNotWriteFrames() async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let store = ConfigurationStore(fileURL: URL(filePath: "/tmp/BetterTileStripTests-\(UUID().uuidString)/configuration.json"))
    let model = makeOffscreenModel(store: store, system: system, startRuntime: false, presentsTabbedChrome: true)
    model.primaryButtonIsPressed = { false }
    defer { model.shutdown() }
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 1 && system.windows[0].frame.minY == 34 })
    try await waitForWindowEventsToDrain(model, system)
    await system.join(model.tabbedFocusTask)
    for presentation in [TabbedStripPresentation.compact, .autoHide, .alwaysVisible] {
        let writes = system.frameWriteCounts[system.windows[0].id, default: 0]
        model.updateConfiguration { $0.tabbedStripPresentation = presentation }
        try #require(await system.waitFor { model.activeTabbedState?.presentation == presentation && system.windows[0].frame.minY == presentation.reservedInset })
        try await waitForWindowEventsToDrain(model, system)
        await system.join(model.tabbedFocusTask)
        #expect(system.frameWriteCounts[system.windows[0].id, default: 0] == writes + 1)
        let state = model.activeTabbedState
        let settledWrites = system.frameWriteCounts
        model.perform(.showTabBar)
        #expect(model.statusMessage == nil)
        model.updateConfiguration { $0.tabbedStripPresentation = presentation }
        try await waitForWindowEventsToDrain(model, system)
        await system.join(model.tabbedFocusTask)
        #expect(model.activeTabbedState == state)
        #expect(system.frameWriteCounts == settledWrites)
    }
}

@Test(.appTestApplication) @MainActor func impossiblePresentationReserveKeepsThePreviousLayoutWithoutFrameWrites() async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    system.windows[0].constraints.minimumSize.height = 790
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.configuration.tabbedStripPresentation = .autoHide
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 1 && system.windows[0].frame.minY == 6 })
    try await waitForWindowEventsToDrain(model, system)
    await system.join(model.tabbedFocusTask)
    let state = model.activeTabbedState
    let frames = system.windows.map(\.frame)
    let writes = system.frameWriteCounts
    model.updateConfiguration { $0.tabbedStripPresentation = .alwaysVisible }
    #expect(model.statusMessage != nil)
    try await waitForWindowEventsToDrain(model, system)
    await system.join(model.tabbedFocusTask)
    #expect(model.activeTabbedState == state)
    #expect(system.windows.map(\.frame) == frames)
    #expect(system.frameWriteCounts == writes)
}

@Test(.appTestApplication) @MainActor func tabbedUndoUsesCurrentPresentationAfterSettingChange() async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.configuration.defaultTabbedPreset = .single
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.panes.count == 1 && !model.hasPendingTabbedPlacement })
    let originalPane = try #require(model.activeTabbedState?.panes.first?.id)
    model.performTabbed(.preset(.columns))
    try #require(await system.waitFor { model.activeTabbedState?.panes.count == 2 && !model.hasPendingTabbedPlacement })
    model.updateConfiguration { $0.tabbedStripPresentation = .autoHide }
    try #require(await system.waitFor { model.activeTabbedState?.presentation == .autoHide && !model.hasPendingTabbedPlacement })
    model.performTabbed(.undo)
    try #require(await system.waitFor { model.activeTabbedState?.panes.count == 1 && !model.hasPendingTabbedPlacement })
    let restored = try #require(model.activeTabbedState)
    #expect(restored.panes.first?.id == originalPane)
    #expect(model.configuration.tabbedStripPresentation == .autoHide)
    #expect(restored.presentation == .autoHide)
    #expect(system.windows[0].frame.minY == TabbedStripPresentation.autoHide.reservedInset)
    #expect(system.windows[0].frame.size.height == system.mainDisplay.visibleFrame.size.height - TabbedStripPresentation.autoHide.reservedInset)
}
