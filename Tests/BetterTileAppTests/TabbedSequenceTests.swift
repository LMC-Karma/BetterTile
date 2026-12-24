import AppKit
import BetterTileCore
import BetterTileMacOS
import Testing
@testable import BetterTileApp

@MainActor private func sequenceFixture(sharedApplication: Bool = false) async throws -> (FakeAppWindowSystem, BetterTileModel) {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    for index in 1...3 {
        var window = system.windows[0]
        window.id = WindowID(rawValue: "sequence-\(index)")
        if !sharedApplication { window.processIdentifier += Int32(index) }
        system.windows.append(window)
    }
    let model = makeModel(system: system)
    model.configuration.defaultTabbedPreset = .columns
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 4 })
    let right = try #require(model.activeTabbedState?.panes[1].id)
    for window in system.windows.suffix(2) {
        model.performTabbed(.move(window.id, pane: right, index: nil))
        try #require(await system.waitFor { model.activeTabbedState?.pane(containing: window.id)?.id == right })
    }
    model.performTabbed(.select(system.windows[0].id))
    try #require(await system.waitFor { model.activeTabbedState?.activeWindowID == system.windows[0].id })
    await system.join(model.tabbedFocusTask)
    return (system, model)
}

@Test(.appTestApplication) @MainActor func rapidTabbedMoveBackRetainsBothStructuralUndoSteps() async throws {
    let (system, model) = try await sequenceFixture()
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState)
    let a = system.windows[0].id, b = system.windows[1].id, c = system.windows[2].id
    let left = before.panes[0].id, right = before.panes[1].id
    model.performTabbed(.select(b))
    model.performTabbed(.move(a, pane: right, index: nil))
    model.performTabbed(.select(c))
    model.performTabbed(.select(a))
    model.performTabbed(.move(a, pane: left, index: 0))
    model.performTabbed(.select(b))
    model.performTabbed(.select(a))
    // C is a distinct final selection, so the initial A selection or the
    // intermediate move back cannot satisfy this completion barrier.
    model.performTabbed(.select(c))
    try #require(await system.waitFor(timeout: .seconds(2)) {
        model.activeTabbedState?.activeWindowID == c && model.activeTabbedState?.paneID(containing: a) == left
    })
    model.performTabbed(.undo)
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.pane(containing: a)?.id == right })
    model.performTabbed(.undo)
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.panes.map(\.tabs) == before.panes.map(\.tabs) })
}

@Test(.appTestApplication) @MainActor func queuedPaneActivationRetainsADeferredTopologyRefresh() async throws {
    let (system, model) = try await sequenceFixture()
    defer { model.shutdown() }
    let b = system.windows[1].id
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.select(b))
    model.performTabbed(.activate(right))
    var opened = system.windows[0]
    opened.id = WindowID(rawValue: "opened-during-selection")
    system.windows.append(opened)
    model.setActiveMode(.tabbed) // Refresh the current mode while placement is busy.
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.windowIDs.contains(opened.id) == true })
    #expect(model.activeTabbedState?.activePaneID == right)
    #expect(model.activeTabbedState?.pane(containing: opened.id)?.id == right)
}

@Test(.appTestApplication, arguments: [false, true]) @MainActor
func failedNativeCenterDropRestoresMembershipAndDoesNotRecordUndo(inactiveSource: Bool) async throws {
    let (system, model) = try await sequenceFixture()
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState)
    let a = system.windows[0].id, b = system.windows[1].id, d = system.windows[3].id
    let source = inactiveSource ? b : a
    let frames = system.windows.map(\.frame)
    system.ignoredFrameWriteWindowIDs.insert(source)
    try #require(model.completeBentoDrag(displayID: system.mainDisplay.id, sourceID: source, outcome: .swap(targetWindowID: d)))
    try #require(await system.waitFor(timeout: .seconds(2)) { model.statusMessage != nil })
    #expect(model.activeTabbedState == before)
    #expect(system.windows.map(\.frame) == frames)
    system.ignoredFrameWriteWindowIDs.remove(source)
    // The latest successful structural action was moving D into the right
    // pane. Undo must consume it rather than the failed native drop.
    model.performTabbed(.undo)
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.pane(containing: d)?.id == before.panes[0].id })
    model.performTabbed(.select(b))
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.activeWindowID == b })
}

@Test(.appTestApplication) @MainActor func nativeCenterDropSupersedesAnInFlightStripMoveThenRemainsUsable() async throws {
    let (system, model) = try await sequenceFixture()
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState)
    let a = system.windows[0].id, b = system.windows[1].id
    let c = system.windows[2].id, d = system.windows[3].id
    let right = before.panes[1].id
    system.frameApplicationDelays[a] = .milliseconds(60)
    let writes = system.frameWriteCounts[a, default: 0]
    model.performTabbed(.move(a, pane: right, index: nil))
    try #require(await system.waitFor { system.frameWriteCounts[a, default: 0] > writes })
    // The old placement has written frames and yielded to settlement. Native
    // capture supersedes it, then release immediately waits for its apply slot.
    try #require(model.beginBentoDrag(displayID: system.mainDisplay.id, sourceID: a))
    model.finishBentoDrag(displayID: system.mainDisplay.id, sourceID: a, outcome: .swap(targetWindowID: d))
    model.performTabbed(.select(c))
    try #require(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.pane(containing: a)?.id == right && model.activeTabbedState?.activeWindowID == c })
    model.performTabbed(.undo)
    try #require(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState == before })
    model.performTabbed(.select(b))
    try #require(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.activeWindowID == b })
    // The superseded strip placement did not create a second Undo entry.
    model.performTabbed(.undo)
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.pane(containing: d)?.id == before.panes[0].id })
}

@Test(.appTestApplication) @MainActor func slowFocusSelectionBurstKeepsTheLatestChoiceInEachPane() async throws {
    let (system, model) = try await sequenceFixture()
    defer { model.shutdown() }
    let a = system.windows[0].id, b = system.windows[1].id
    let c = system.windows[2].id, d = system.windows[3].id
    system.acceptsFocusRequests = false
    let requests = system.focusRequests.count
    model.performTabbed(.select(b))
    for _ in 0..<10 {
        model.performTabbed(.select(a))
        model.performTabbed(.select(b))
        model.performTabbed(.select(c))
        model.performTabbed(.select(d))
    }
    model.performTabbed(.select(c))
    model.performTabbed(.select(a))
    // Two bounded focus waits take at least 1.1 seconds. Leave room for the
    // other main-actor tests without replacing completion checks with a sleep.
    try #require(await system.waitFor(timeout: .seconds(5)) {
        model.activeTabbedState?.activeWindowID == a && model.activeTabbedState?.panes[1].selected == c
    })
    // One active request, then the last right and left choices. Intermediate
    // clicks must not each wait for focus that the app does not deliver.
    #expect(Array(system.focusRequests.dropFirst(requests)) == [b, c, a])
}

@Test(.appTestApplication, arguments: [false, true]) @MainActor
func queuedMoveToARemovedPaneDoesNotStealFocus(split: Bool) async throws {
    let (system, model) = try await sequenceFixture()
    defer { model.shutdown() }
    let a = system.windows[0].id, b = system.windows[1].id, c = system.windows[2].id
    let right = try #require(model.activeTabbedState?.panes[1].id)
    let requests = system.focusRequests.count
    model.performTabbed(.select(b))
    model.performTabbed(.preset(.single))
    model.performTabbed(split ? .split(a, pane: right, edge: .bottom) : .move(a, pane: right, index: nil))
    model.performTabbed(.select(c))
    try #require(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.panes.count == 1 && model.activeTabbedState?.activeWindowID == c })
    #expect(!system.focusRequests.dropFirst(requests).contains(a))
    #expect(model.activeTabbedState?.windowIDs.count == 4)
}

@Test(.appTestApplication) @MainActor func queuedClosedWindowDoesNotBlockTheNextSelection() async throws {
    let (system, model) = try await sequenceFixture()
    defer { model.shutdown() }
    let a = system.windows[0].id, b = system.windows[1].id, c = system.windows[2].id
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.select(b))
    model.performTabbed(.move(a, pane: right, index: nil))
    model.performTabbed(.select(c))
    system.windows.removeAll { $0.id == a }
    system.eventHandler?(WindowSystemEvent(kind: .destroyed, windowID: a, processIdentifier: 42))
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.activeWindowID == c })
    #expect(model.activeTabbedState?.windowIDs.contains(a) == false)
    #expect(model.activeTabbedState?.windowIDs.count == 3)
}

@Test(.appTestApplication) @MainActor func loneTabNativeRestoreDrainsSelectionAcceptedDuringTheGesture() async throws {
    let (system, model) = try await sequenceFixture()
    defer { model.shutdown() }
    let a = system.windows[0].id, b = system.windows[1].id, c = system.windows[2].id
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.move(b, pane: right, index: nil))
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].tabs == [a] })
    let before = try #require(model.activeTabbedState)
    try #require(model.beginBentoDrag(displayID: system.mainDisplay.id, sourceID: a))
    model.performTabbed(.select(c))
    model.finishBentoDrag(displayID: system.mainDisplay.id, sourceID: a, outcome: .restore)
    try #require(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.activeWindowID == c })
    #expect(model.activeTabbedState?.panes.map(\.tabs) == before.panes.map(\.tabs))
    model.performTabbed(.undo)
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.pane(containing: b)?.id == before.panes[0].id })
}

/// The sequence fixture with a third tab, `sequence-4`, joined to the left
/// pane: left [a, b, sequence-4] showing `a`, right [c, d].
@MainActor private func threeTabSequenceFixture() async throws -> (FakeAppWindowSystem, BetterTileModel) {
    let (system, model) = try await sequenceFixture()
    var opened = system.windows[0]
    opened.id = WindowID(rawValue: "sequence-4")
    opened.processIdentifier += 10
    system.windows.append(opened)
    model.setActiveMode(.tabbed) // Refresh the current mode so the window joins.
    try #require(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.windowIDs.contains(opened.id) == true })
    let a = system.windows[0].id
    model.performTabbed(.select(a))
    try #require(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.activeWindowID == a })
    await system.join(model.tabbedFocusTask)
    try #require(model.activeTabbedState?.panes[0].tabs == [a, system.windows[1].id, opened.id])
    return (system, model)
}

enum TabStripDrop: CaseIterable, Sendable { case otherPane, split, float }

/// A tab drag's press selected the background tab `b`, and its drop took
/// `b` out of the pane. The pane shows `a` again, not `sequence-4`, the tab
/// to the right of `b`. A queued drop waits behind the press's selection.
@Test(.appTestApplication, arguments: TabStripDrop.allCases, [false, true]) @MainActor
func aTabDraggedOutAfterItsPressSelectedItShowsThePreviousTabAgain(drop: TabStripDrop, queued: Bool) async throws {
    let (system, model) = try await threeTabSequenceFixture()
    defer { model.shutdown() }
    let a = system.windows[0].id, b = system.windows[1].id, e = system.windows[4].id
    let left = try #require(model.activeTabbedState?.panes[0].id)
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.select(b))
    if !queued {
        try #require(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState?.activeWindowID == b })
        await system.join(model.tabbedFocusTask)
    }
    let raises = system.raiseRequests.count
    switch drop {
    case .otherPane: model.performTabbed(.move(b, pane: right, index: nil, reselecting: a))
    case .split: model.performTabbed(.split(b, pane: right, edge: .bottom, reselecting: a))
    case .float: model.performTabbed(.float(b, reselecting: a))
    }
    try #require(await system.waitFor(timeout: .seconds(2)) {
        model.activeTabbedState?.paneID(containing: b) != left
            && model.activeTabbedState?.panes.first { $0.id == left }?.tabs == [a, e]
    })
    #expect(model.activeTabbedState?.panes.first { $0.id == left }?.selected == a)
    if drop == .float {
        #expect(model.activeTabbedState?.floatingWindowIDs.contains(b) == true)
    } else {
        #expect(model.activeTabbedState?.pane(containing: b)?.selected == b)
    }
    // The placement brings the selected tab back to the front of its pane.
    #expect(await system.waitFor(timeout: .seconds(2)) { system.raiseRequests.dropFirst(raises).contains { $0.0 == a } })
    let paneFrame = try #require(model.activeTabbedState?.frames(in: system.mainDisplay.visibleFrame)[left])
    #expect(system.windows.first { $0.id == a }?.frame == TabbedLayoutState.contentFrame(paneFrame))
}

