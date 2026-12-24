import AppKit
import BetterTileCore
@testable import BetterTileMacOS
import Testing
@testable import BetterTileApp

/// A window with a title, which the pill uses as its name.
@MainActor private func namedWindow(
    _ name: String, pid: Int32, bundleIdentifier: String? = nil, in system: FakeAppWindowSystem
) -> WindowID {
    let id = WindowID(rawValue: name)
    system.windows.append(WindowSnapshot(
        id: id, processIdentifier: pid, bundleIdentifier: bundleIdentifier, title: name,
        frame: BTRect(x: 200, y: 200, width: 600, height: 400), displayID: system.mainDisplay.id
    ))
    return id
}

/// Two columns: `focused` selected over hidden `Large` on the left, `Peer`
/// on the right, with the left pane narrowed by the user to about 300 pt.
@MainActor private func narrowLeftPaneWithAHiddenTab(
    _ system: FakeAppWindowSystem, restores: Bool, bundleIdentifier: String? = nil
) async throws -> (BetterTileModel, large: WindowID, peer: WindowID) {
    _ = NSApplication.shared
    let large = namedWindow("Large", pid: 900_001, bundleIdentifier: bundleIdentifier, in: system)
    let peer = namedWindow("Peer", pid: 900_002, bundleIdentifier: bundleIdentifier, in: system)
    let model = makeModel(system: system)
    model.configuration.tabbedRestoresPaneSizes = restores
    model.configuration.defaultTabbedPreset = .columns
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 3 })
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.move(peer, pane: right, index: nil))
    try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == peer })
    let small = system.windows[0].id
    model.performTabbed(.select(small))
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].selected == small })
    let visible = system.mainDisplay.visibleFrame
    let divider = try #require(model.activeTabbedState?.dividers(in: visible).first?.branchID)
    model.performTabbed(.adjustDivider(divider, by: -0.2))
    try #require(await system.waitFor {
        (model.activeTabbedState?.frames(in: visible)[model.activeTabbedState!.panes[0].id]?.size.width ?? 1000) < 320
    })
    await system.advance(by: .milliseconds(300))
    return (model, large, peer)
}

@MainActor private func leftPaneWidth(_ model: BetterTileModel, _ system: FakeAppWindowSystem) -> Double {
    guard let state = model.activeTabbedState else { return 0 }
    return state.frames(in: system.mainDisplay.visibleFrame)[state.panes[0].id]?.size.width ?? 0
}

@Test(.appTestApplication, arguments: [true, false]) @MainActor
func aLargerHiddenTabGrowsItsPaneAndTheSmallerTabRestoresIt(restores: Bool) async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let (model, large, _) = try await narrowLeftPaneWithAHiddenTab(system, restores: restores)
    defer { model.shutdown() }
    let small = system.windows[0].id
    let narrow = leftPaneWidth(model, system)
    system.windows[1].constraints.minimumSize.width = 600

    model.performTabbed(.select(large))
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].selected == large })
    #expect(leftPaneWidth(model, system) >= 600)
    #expect((system.windows.first { $0.id == large }?.frame.size.width ?? 0) >= 600)
    #expect(model.statusMessage == nil)
    await system.advance(by: .milliseconds(300))

    model.performTabbed(.select(small))
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].selected == small })
    await system.advance(by: .milliseconds(300))
    if restores {
        #expect(abs(leftPaneWidth(model, system) - narrow) < 1)
        #expect(abs((system.windows.first { $0.id == small }?.frame.size.width ?? 0) - narrow) < 1)
    } else {
        #expect(leftPaneWidth(model, system) >= 600)
    }

    // Growing again starts from the size the user set, not a drifted one.
    model.performTabbed(.select(large))
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].selected == large })
    #expect(leftPaneWidth(model, system) >= 600)
    #expect(leftPaneWidth(model, system) < 700)
}

@Test(.appTestApplication) @MainActor func aUserResizeWhileTheLargerTabShowsBecomesThePaneSize() async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let (model, large, _) = try await narrowLeftPaneWithAHiddenTab(system, restores: true)
    defer { model.shutdown() }
    let small = system.windows[0].id
    system.windows[1].constraints.minimumSize.width = 600
    model.performTabbed(.select(large))
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].selected == large })
    await system.advance(by: .milliseconds(300))
    let visible = system.mainDisplay.visibleFrame
    let divider = try #require(model.activeTabbedState?.dividers(in: visible).first?.branchID)
    model.performTabbed(.adjustDivider(divider, by: 0.1))
    try #require(await system.waitFor { leftPaneWidth(model, system) > 650 })
    let chosen = leftPaneWidth(model, system)
    await system.advance(by: .milliseconds(300))

    model.performTabbed(.select(small))
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].selected == small })
    await system.advance(by: .milliseconds(300))
    #expect(abs(leftPaneWidth(model, system) - chosen) < 1)
}

/// The pill names windows by title, so two windows of one application,
/// here Finder, are told apart rather than both called "Finder".
@Test(.appTestApplication, arguments: [nil, "com.apple.finder"]) @MainActor
func aTabThatCannotFitNamesTheWindowInItsWay(bundleIdentifier: String?) async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let (model, large, peer) = try await narrowLeftPaneWithAHiddenTab(system, restores: true,
                                                                      bundleIdentifier: bundleIdentifier)
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState)
    system.windows[1].constraints.minimumSize.width = 600
    system.windows[2].constraints.minimumSize.width = 500
    _ = peer
    model.performTabbed(.select(large))
    #expect(await system.waitFor { model.lastActionFeedback?.kind == .failure })
    #expect(model.lastActionFeedback?.message == "Large doesn’t fit here")
    #expect(model.lastActionFeedback?.detail == "It would overlap Peer.")
    #expect(model.activeTabbedState == before)
}

/// A probe that leaves the hidden tab at its probe size is undone at once,
/// even when the selection then does not fit and writes no frames.
@Test(.appTestApplication) @MainActor func aHiddenTabLeftAtItsProbeSizeIsPutBack() async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let (model, large, _) = try await narrowLeftPaneWithAHiddenTab(system, restores: true)
    defer { model.shutdown() }
    // The app keeps its window at least 1200 wide, behind the narrower pane.
    system.windows[1].constraints.minimumSize.width = 1200
    system.windows[1].frame.size.width = 1200
    let before = system.windows[1].frame
    system.measuresOnWrite = true
    system.unrestoredProbeWindowIDs = [large]
    model.performTabbed(.select(large))
    #expect(await system.waitFor { model.lastActionFeedback?.kind == .failure })
    #expect(system.windows.first { $0.id == large }?.frame == before)
}

/// A pane that grew for a larger tab returns to the size the user set when
/// that tab leaves it, not only when another tab of the pane is clicked.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func aPaneReturnsToItsSizeWhenTheLargerTabLeaves(floats: Bool) async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let (model, large, _) = try await narrowLeftPaneWithAHiddenTab(system, restores: true)
    defer { model.shutdown() }
    let small = system.windows[0].id
    let narrow = leftPaneWidth(model, system)
    system.windows[1].constraints.minimumSize.width = 600
    model.performTabbed(.select(large))
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].selected == large })
    try #require(leftPaneWidth(model, system) >= 600)
    await system.advance(by: .milliseconds(300))

    if floats {
        model.performTabbed(.float(large, reselecting: small))
        try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(large) == true })
    } else {
        let right = try #require(model.activeTabbedState?.panes[1].id)
        model.performTabbed(.move(large, pane: right, index: nil, reselecting: small))
        try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == large })
    }
    #expect(await system.waitFor { abs(leftPaneWidth(model, system) - narrow) < 1 })
    #expect(model.activeTabbedState?.panes[0].selected == small)
}

@Test(.appTestApplication) @MainActor func minimizingSmallTabFitsLargerReplacement() async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let (model, large, _) = try await narrowLeftPaneWithAHiddenTab(system, restores: true)
    defer { model.shutdown() }
    model.primaryButtonIsPressed = { false }
    let small = system.windows[0].id
    system.windows[1].constraints.minimumSize.width = 600
    system.windows[1].frame.size.width = 600
    await system.join(model.tabbedFocusTask)
    try await waitForWindowEventsToDrain(model, system)
    system.windows[0].isMinimized = true
    system.focusedID = large
    system.eventHandler?(WindowSystemEvent(kind: .minimized, windowID: small, processIdentifier: 42))
    try await waitForWindowEventsToDrain(model, system)
    try #require(await system.waitFor { !model.hasPendingTabbedPlacement })
    #expect(model.activeTabbedState?.panes[0].selected == large)
    #expect(leftPaneWidth(model, system) >= 600, "A promoted hidden tab must grow the pane to its minimum")
}
