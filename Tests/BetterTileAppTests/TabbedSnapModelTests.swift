import AppKit
import BetterTileCore
import BetterTileMacOS
import Testing
@testable import BetterTileApp

@MainActor
private func snapFixture(preset: TabbedPreset = .columns) async throws -> (FakeAppWindowSystem, BetterTileModel) {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    for (index, name) in ["hidden", "right"].enumerated() {
        var window = system.windows[0]
        window.id = WindowID(rawValue: name)
        window.processIdentifier += Int32(index + 1)
        window.bundleIdentifier = "com.example.Peer-\(index)"
        system.windows.append(window)
    }
    let model = makeModel(system: system)
    model.configuration.defaultTabbedPreset = preset
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 3 })
    if preset == .columns {
        let right = try #require(model.activeTabbedState?.panes[1].id)
        model.performTabbed(.move(system.windows[2].id, pane: right, index: nil))
        try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == system.windows[2].id })
    }
    model.performTabbed(.select(system.windows[0].id))
    try #require(await system.waitFor { model.activeTabbedState?.activeWindowID == system.windows[0].id })
    return (system, model)
}

@Test(.appTestApplication) @MainActor func tabbedSnapWheelCapturesAMemberAndKeepsThatWindowAfterFocusChanges() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState)
    let target = try #require(model.captureLayoutWheelTarget())
    #expect(target.desktopSessionID != nil)
    #expect(target.layoutMode == .tabbed)
    system.focusedID = system.windows[2].id
    let writes = system.frameWriteCounts
    let preview = model.previewLayoutWheel(.windowAction(.rightHalf), for: target)
    guard case let .ready(placements) = preview else { Issue.record("Expected Tabbed preview"); return }
    #expect(placements.count == 2) // Selected tabs only, not duplicate hidden ghosts.
    #expect(system.frameWriteCounts == writes)
    #expect(model.activeTabbedState == before)
    model.performLayoutWheel(.windowAction(.rightHalf), for: target)
    let bounds = system.mainDisplay.visibleFrame
    try #require(await system.waitFor {
        model.activeTabbedState?.logicalFrames(in: bounds)[before.panes[0].id]
            == WindowAction.rightHalf.partition?.frame(in: bounds)
    })
    for placement in placements {
        #expect(system.windows.first { $0.id == placement.windowID }?.frame == placement.frame)
    }
    let after = try #require(model.activeTabbedState)
    #expect(after.panes.first { $0.id == before.panes[0].id }?.tabs == [try #require(target.windowID), system.windows[1].id])
    #expect(after.panes.first { $0.id == before.panes[1].id }?.tabs == [system.windows[2].id])
    #expect(after.activeWindowID == target.windowID)
}

@Test(.appTestApplication, arguments: [WindowAction.maximize, .restore, .center, .centerResize, .almostMaximize,
                  .nextDisplay, .previousDisplay, .moveLeft, .growWidth])
@MainActor func tabbedSnapUnsupportedMemberActionsNeverMoveRawFrames(action: WindowAction) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState)
    let target = try #require(model.captureLayoutWheelTarget())
    let frames = system.windows.map(\.frame), writes = system.frameWriteCounts
    model.perform(action)
    #expect(model.statusMessage != nil)
    if action == .maximize { #expect(model.statusMessage?.contains("Single Pane") == true) }
    if action == .restore { #expect(model.statusMessage?.contains("Tabbed Undo") == true) }
    let feedbackMessage = switch action {
    case .maximize: "Choose Single Pane"
    case .restore: "Use Tabbed Undo"
    default: "Float this window first"
    }
    #expect(model.lastActionFeedback?.message == feedbackMessage)
    guard case .unavailable = model.previewLayoutWheel(.windowAction(action), for: target) else {
        Issue.record("An unsupported member action was previewed"); return
    }
    model.performLayoutWheel(.windowAction(action), for: target)
    #expect(model.lastActionFeedback?.message == feedbackMessage)
    #expect(model.activeTabbedState == before)
    #expect(system.windows.map(\.frame) == frames)
    #expect(system.frameWriteCounts == writes)
}

@Test(.appTestApplication, arguments: ["keyboard", "wheel"], [WindowAction.center, .maximize])
@MainActor func tabbedSnapUserFloatsKeepFreeWindowActions(entry: String, action: WindowAction) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let id = system.windows[0].id
    model.performTabbed(.float(id))
    try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(id) == true })
    let before = try #require(model.activeTabbedState)
    system.focusedID = id
    let expected = try #require(StandardActionEngine().targetFrame(for: action, window: system.windows[0], display: system.mainDisplay))
    if entry == "keyboard" { model.perform(action) }
    else { model.performLayoutWheel(.windowAction(action), for: try #require(model.captureLayoutWheelTarget())) }
    #expect(system.windows[0].frame == expected)
    #expect(model.activeTabbedState == before)
}

@Test(.appTestApplication, arguments: [false, true], [false, true])
@MainActor func tabbedSnapRefusesReportedAndLearnedMinimaWithoutChangingExactTarget(learned: Bool, height: Bool) async throws {
    let (system, model) = try await snapFixture(preset: .single)
    defer { model.shutdown() }
    let id = system.windows[0].id
    let before = try #require(model.activeTabbedState), frames = system.windows.map(\.frame)
    if learned {
        if height { system.enforcedMinimumHeights[id] = 450 }
        else { system.enforcedMinimumWidths[id] = 600 }
    } else {
        if height { system.windows[0].constraints.minimumSize.height = 450 }
        else { system.windows[0].constraints.minimumSize.width = 600 }
    }
    model.perform(height ? .topHalf : .rightHalf)
    try #require(await system.waitFor { model.statusMessage != nil })
    #expect(model.activeTabbedState == before)
    #expect(system.windows.map(\.frame) == frames)
    if learned {
        #expect(height ? system.windows[0].constraints.minimumSize.height >= 450
                       : system.windows[0].constraints.minimumSize.width >= 600)
    }
    model.performTabbed(.undo)
    #expect(model.activeTabbedState == before) // No failed step was recorded.
}

@Test(.appTestApplication, arguments: ["ignored", "raise"])
@MainActor func tabbedSnapFailureRestoresMembershipFramesAndDoesNotAddUndo(failure: String) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let id = system.windows[0].id
    let before = try #require(model.activeTabbedState), frames = system.windows.map(\.frame)
    if failure == "ignored" { system.ignoredFrameWriteWindowIDs.insert(id) }
    else { system.failingNextRaiseWindowID = id }
    model.perform(.rightHalf)
    try #require(await system.waitFor { model.statusMessage != nil })
    #expect(model.activeTabbedState == before)
    #expect(system.windows.map(\.frame) == frames)
    system.ignoredFrameWriteWindowIDs = []
    model.performTabbed(.undo)
    #expect(await system.waitFor { model.activeTabbedState?.panes[1].tabs.isEmpty == true })
}

/// Single Pane needs an empty pane for the remainder. Four Panes reflows its
/// other panes into the remainder without adding one.
@Test(.appTestApplication, arguments: [TabbedPreset.single, .grid])
@MainActor func tabbedSnapMovesThePaneAndUndoesOnce(preset: TabbedPreset) async throws {
    let (system, model) = try await snapFixture(preset: preset)
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState), id = system.windows[0].id
    let source = try #require(before.pane(containing: id))
    let bounds = system.mainDisplay.visibleFrame
    model.perform(.rightHalf)
    try #require(await system.waitFor {
        model.activeTabbedState?.logicalFrames(in: bounds)[source.id] == WindowAction.rightHalf.partition?.frame(in: bounds)
    })
    let after = try #require(model.activeTabbedState)
    #expect(after.panes.count == before.panes.count + (preset == .single ? 1 : 0))
    #expect(Set(before.panes.map(\.id)).isSubset(of: Set(after.panes.map(\.id))))
    #expect(after.panes.first { $0.id == source.id }?.tabs == source.tabs)
    model.performTabbed(.undo)
    #expect(await system.waitFor { model.activeTabbedState == before })
}

@Test(.appTestApplication, arguments: [false, true])
@MainActor func tabbedSnapFloatUndoRestoresItsActualPreActionFrame(native: Bool) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let id = system.windows[0].id
    model.performTabbed(.float(id))
    try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(id) == true })
    let before = try #require(model.activeTabbedState)
    let frame = BTRect(x: 75, y: 110, width: 620, height: 470)
    system.windows[0].frame = frame
    system.focusedID = id
    if native {
        system.windows[0].frame.origin.x += 40
        try #require(model.completeBentoDrag(displayID: system.mainDisplay.id, sourceID: id,
            outcome: .snap(action: .rightHalf, frame: BTRect(x: 0, y: 0, width: 900, height: 700)), sourceFrame: frame))
    } else { model.perform(.rightHalf) }
    try #require(await system.waitFor { model.activeTabbedState?.paneID(containing: id) != nil })
    model.performTabbed(.undo)
    try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(id) == true })
    #expect(model.activeTabbedState == before)
    #expect(system.windows[0].frame == frame)
}

@Test(.appTestApplication) @MainActor func tabbedSnapQueuedIntentKeepsCapturedSourceAndReplans() async throws {
    let (system, model) = try await snapFixture(preset: .single)
    defer { model.shutdown() }
    let id = system.windows[0].id, target = try #require(model.captureLayoutWheelTarget())
    system.frameApplicationDelays[id] = .milliseconds(60)
    model.perform(.rightHalf)
    model.performLayoutWheel(.windowAction(.leftThird), for: target)
    system.focusedID = system.windows[1].id
    let expected = WindowAction.leftThird.partition!.frame(in: system.mainDisplay.visibleFrame)
    #expect(await system.waitFor {
        guard let state = model.activeTabbedState, let pane = state.paneID(containing: id) else { return false }
        return state.logicalFrames(in: system.mainDisplay.visibleFrame)[pane]?.approximatelyEquals(expected, tolerance: 0.001) == true
    })
    #expect(model.activeTabbedState?.activeWindowID == id)
}

@Test(.appTestApplication, arguments: ["work-area", "session", "mode", "closed", "shutdown"])
@MainActor func tabbedSnapStaleWheelTargetsNeverWrite(change: String) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    var target = try #require(model.captureLayoutWheelTarget())
    switch change {
    case "work-area": system.availableDisplays[0].visibleFrame.size.height -= 50
    case "session": target.desktopSessionID = DesktopSessionID()
    case "mode": model.setActiveMode(.manual)
    case "closed": system.windows.removeFirst()
    default: model.shutdown()
    }
    let writes = system.frameWriteCounts, frames = system.windows.map(\.frame)
    guard case .unavailable = model.previewLayoutWheel(.windowAction(.rightHalf), for: target) else {
        Issue.record("Expected stale target rejection"); return
    }
    model.performLayoutWheel(.windowAction(.rightHalf), for: target)
    #expect(system.frameWriteCounts == writes)
    #expect(system.windows.map(\.frame) == frames)
}

@Test(.appTestApplication, arguments: ["success", "minimum", "unsupported", "raise"])
@MainActor func tabbedSnapNativeUsesVerifiedFramesAndOriginalMembership(outcome: String) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState), frames = system.windows.map(\.frame), id = system.windows[0].id
    system.windows[0].frame.origin.x += 77 // macOS already moved the window before begin.
    if outcome == "minimum" { system.windows[0].constraints.minimumSize.width = 600 }
    if outcome == "raise" { system.failingNextRaiseWindowID = id }
    let action: WindowAction = outcome == "unsupported" ? .maximize : .rightHalf
    try #require(model.completeBentoDrag(displayID: system.mainDisplay.id, sourceID: id,
        outcome: .snap(action: action, frame: BTRect(x: 0, y: 0, width: 900, height: 700))))
    if outcome == "success" {
        try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == id })
        model.performTabbed(.undo)
        try #require(await system.waitFor { model.activeTabbedState == before })
    } else { try #require(await system.waitFor { model.statusMessage != nil }) }
    #expect(model.activeTabbedState == before)
    #expect(system.windows.map(\.frame) == frames)
}

@Test(.appTestApplication) @MainActor func tabbedSnapNativeObservationFailureStillRestoresItsCheckpoint() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState), frames = system.windows.map(\.frame), id = system.windows[0].id
    system.windows[0].frame.origin.x += 80
    system.failedVisibleWindowSweeps = [system.completeSweepCount + 2] // Begin succeeds; release observation fails.
    try #require(model.completeBentoDrag(displayID: system.mainDisplay.id, sourceID: id,
        outcome: .snap(action: .rightHalf, frame: BTRect(x: 0, y: 0, width: 900, height: 700))))
    try #require(await system.waitFor { model.statusMessage != nil })
    #expect(model.activeTabbedState == before)
    #expect(system.windows.map(\.frame) == frames)
}

@Test(.appTestApplication) @MainActor func tabbedSnapNativeDepartureNeverRestoresOnTheNewSpace() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let display = system.mainDisplay.id, id = system.windows[0].id
    let first = NativeSpaceID(rawValue: 1), second = NativeSpaceID(rawValue: 2)
    system.desktopObservation = NativeDesktopObservation(currentSpaceByDisplay: [display: first],
        knownSpacesByDisplay: [display: [first, second]],
        windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, Set([first])) }))
    // The begin snapshot belongs to the current runtime session. The task must
    // validate the fresh observation before its first frame write.
    system.windows[0].frame.origin.x += 50
    try #require(model.completeBentoDrag(displayID: display, sourceID: id,
        outcome: .snap(action: .rightHalf, frame: system.mainDisplay.visibleFrame)))
    system.desktopObservation?.currentSpaceByDisplay[display] = second
    let writes = system.frameWriteCounts, frames = system.windows.map(\.frame)
    await system.advance(by: .milliseconds(250))
    #expect(system.frameWriteCounts == writes)
    #expect(system.windows.map(\.frame) == frames)
}

@Test(.appTestApplication, arguments: ["floating-frame", "stacking"])
@MainActor func tabbedSnapRejectedGestureSuspendsWhenCheckpointRecoveryFails(failure: String) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let id = system.windows[0].id
    if failure == "floating-frame" {
        model.performTabbed(.float(id))
        try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(id) == true })
        system.windows[0].frame = BTRect(x: 70, y: 110, width: 620, height: 470)
    }
    let before = try #require(model.activeTabbedState), frame = system.windows[0].frame
    system.windows[0].frame.origin.x += 40
    system.windows[0].constraints.minimumSize.width = 600
    if failure == "floating-frame" {
        system.failedFrameWriteNumbers[id] = [system.frameWriteCounts[id, default: 0] + 1]
    } else { system.failingNextRaiseWindowID = before.selectedWindowIDs.first }
    let dropped = system.windows[0].frame, sourceWrites = system.frameWriteCounts[id]
    try #require(model.completeBentoDrag(displayID: system.mainDisplay.id, sourceID: id,
        outcome: .snap(action: .rightHalf, frame: system.mainDisplay.visibleFrame), sourceFrame: frame))
    if failure == "floating-frame" {
        // The overlay showed invalid feedback. A floating window has no slot
        // to return to, so it stays where it was dropped and nothing is
        // written; the pill gives the reason.
        #expect(model.statusMessage != nil)
        #expect(system.windows[0].frame == dropped)
        #expect(system.frameWriteCounts[id] == sourceWrites)
        #expect(model.activeTabbedState == before, "\(model.statusMessage ?? "nil") \(String(describing: model.lastActionFeedback))")
        return
    }
    try #require(await system.waitFor { model.statusMessage?.contains("restore") == true })
    #expect(model.activeTabbedState == before)
    let writes = system.frameWriteCounts
    system.eventHandler?(WindowSystemEvent(kind: .resized, windowID: id, processIdentifier: system.windows[0].processIdentifier))
    await system.advance(by: .milliseconds(250))
    #expect(system.frameWriteCounts == writes) // Degraded recovery stopped ambient writes.
}

@Test(.appTestApplication) @MainActor func tabbedSnapSpaceChangeDuringReleaseDoesNotAdoptTheNewSpaceForRollback() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let display = system.mainDisplay.id, id = system.windows[0].id
    let first = NativeSpaceID(rawValue: 1), second = NativeSpaceID(rawValue: 2)
    system.desktopObservation = NativeDesktopObservation(currentSpaceByDisplay: [display: first],
        knownSpacesByDisplay: [display: [first, second]],
        windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, Set([first])) }))
    let releaseSweep = system.completeSweepCount + 2
    system.onVisibleWindowSweep = { [weak system] count in
        if count == releaseSweep { system?.desktopObservation?.currentSpaceByDisplay[display] = second }
    }
    system.windows[0].frame.origin.x += 50
    let writes = system.frameWriteCounts, frames = system.windows.map(\.frame)
    try #require(model.completeBentoDrag(displayID: display, sourceID: id,
        outcome: .snap(action: .rightHalf, frame: system.mainDisplay.visibleFrame)))
    await system.advance(by: .milliseconds(250))
    #expect(system.frameWriteCounts == writes)
    #expect(system.windows.map(\.frame) == frames)
}

@Test(.appTestApplication) @MainActor func tabbedSnapKeyboardCyclesWhileWheelPreviewsRemainExact() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    // A loaded runner can take longer than the 2-second cycle between presses.
    model.shortcutCycleInterval = 60
    let id = system.windows[0].id
    for action in [WindowAction.leftHalf, .leftThird, .leftTwoThirds] {
        model.perform(.leftHalf)
        let expected = action.partition!.frame(in: system.mainDisplay.visibleFrame)
        try #require(await system.waitFor {
            guard let state = model.activeTabbedState, let pane = state.paneID(containing: id) else { return false }
            return state.logicalFrames(in: system.mainDisplay.visibleFrame)[pane]?.approximatelyEquals(expected, tolerance: 0.001) == true
        })
        let target = try #require(model.captureLayoutWheelTarget())
        let one = model.previewLayoutWheel(.windowAction(.rightHalf), for: target)
        #expect(model.previewLayoutWheel(.windowAction(.rightHalf), for: target) == one)
    }
}

@Test(.appTestApplication, arguments: ["sticky", "excluded", "ignored"])
@MainActor func tabbedSnapDoesNotEnrollSystemFloatsOrExcludedApps(rule: String) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let id = system.windows[0].id
    model.performTabbed(.float(id))
    try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(id) == true })
    let before = try #require(model.activeTabbedState), frame = system.windows[0].frame
    system.focusedID = id
    if rule == "sticky" { system.windows[0].isFloating = true }
    else { model.configuration.applicationRules.set(rule == "excluded" ? .excludeFromBento : .ignoreEverywhere,
                                                     for: system.windows[0].bundleIdentifier!) }
    model.perform(.rightHalf)
    #expect(model.activeTabbedState == before)
    #expect(system.windows[0].frame == (rule == "ignored" ? frame : BTRect(x: 500, y: 0, width: 500, height: 800)))
}

@Test(.appTestApplication, arguments: [LayoutMode.manual, .bento, .tabbed], [false, true]) @MainActor
func spaceStabilizationDelaysOnlyTabbedWindowActions(mode: LayoutMode, wheel: Bool) async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.configuration.bentoInnerGap = 0
    model.configuration.defaultTabbedPreset = .columns
    model.setActiveMode(mode)
    if mode == .tabbed {
        try #require(await system.waitFor { model.activeTabbedState?.windowIDs == [system.windows[0].id] })
    }
    let captured = try #require(model.captureLayoutWheelTarget())
    func act(_ action: WindowAction) {
        if wheel { model.performLayoutWheel(.windowAction(action), for: captured) }
        else { model.perform(action) }
    }
    let target = WindowAction.rightHalf.partition!.frame(in: system.mainDisplay.visibleFrame)
    model.beginActiveSpaceStabilization()
    try #require(model.isStabilizingSpace)
    let frames = system.windows.map(\.frame), writes = system.frameWriteCounts
    act(.rightHalf)

    if mode == .tabbed {
        #expect(system.windows.map(\.frame) == frames)
        #expect(system.frameWriteCounts == writes)
        #expect(model.lastActionFeedback?.kind == .failure)
        #expect(model.lastActionFeedback?.message == "Desktop changed")
        #expect(model.statusMessage?.contains("Space switch") == true)
        #expect(model.captureLayoutWheelTarget() == nil)

        try #require(await system.waitFor { !model.isStabilizingSpace })
        #expect(model.captureLayoutWheelTarget() != nil)
        let resumedWrites = system.frameWriteCounts
        act(.rightHalf)
        #expect(await system.waitFor {
            guard let state = model.activeTabbedState,
                  let pane = state.paneID(containing: system.windows[0].id) else { return false }
            return state.logicalFrames(in: system.mainDisplay.visibleFrame)[pane] == target
                && state.groups.contentFrames(in: system.mainDisplay.visibleFrame)?[pane] == system.windows[0].frame
        })
        #expect(system.frameWriteCounts != resumedWrites)
    } else {
        // Other modes keep acting on the focused window during a Space switch.
        #expect(system.windows[0].frame == target)
        #expect(system.frameWriteCounts != writes)
        #expect(model.lastActionFeedback?.kind == .success)
        #expect(model.captureLayoutWheelTarget() != nil)
        try #require(await system.waitFor { !model.isStabilizingSpace })
        #expect(system.windows[0].frame == target)
    }
    #expect(model.statusMessage == nil)

    model.shutdown()
    model.statusMessage = "shutdown checkpoint"
    let shutdownFeedback = model.lastActionFeedback, shutdownWrites = system.frameWriteCounts
    model.perform(.leftHalf)
    #expect(model.statusMessage == "shutdown checkpoint")
    #expect(model.lastActionFeedback == shutdownFeedback)
    #expect(system.frameWriteCounts == shutdownWrites)
}

@Test(.appTestApplication) @MainActor func tabbedSnapHeldGestureSupersedesPendingPlacementAndQueuedWork() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let before = try #require(model.activeTabbedState), id = system.windows[0].id, display = system.mainDisplay.id
    let target = try #require(model.captureLayoutWheelTarget())
    system.frameApplicationDelays[id] = .milliseconds(60)
    let writesBefore = system.frameWriteCounts[id, default: 0]
    model.performTabbed(.preset(.rows))
    try #require(await system.waitFor { system.frameWriteCounts[id, default: 0] > writesBefore })
    model.performLayoutWheel(.windowAction(.leftThird), for: target)
    try #require(model.beginBentoDrag(displayID: display, sourceID: id))
    let writesAtCapture = system.frameWriteCounts
    await system.advance(by: .milliseconds(180)) // The old apply ends while the native gesture is still held.
    #expect(system.frameWriteCounts == writesAtCapture)
    #expect(model.activeTabbedState?.floatingWindowIDs.contains(id) == true)
    model.finishBentoDrag(displayID: display, sourceID: id,
        outcome: .snap(action: .rightHalf, frame: system.mainDisplay.visibleFrame))
    try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == id })
    #expect(model.activeTabbedState?.panes.count == 2)
    model.performTabbed(.undo)
    #expect(await system.waitFor { model.activeTabbedState == before })
}

/// The dragged window's center can cross to the neighbouring display while
/// the pointer shows a Tabbed drop. The drop still lands on the Tabbed
/// display, and no participant check degrades it.
@Test(.appTestApplication, arguments: ["snap", "center"]) @MainActor
func tabbedDropAfterTheSourceCenterCrossedIsNotDegraded(entry: String) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let source = system.windows[0].id, right = system.windows[2].id
    let main = system.mainDisplay.id
    let destination = try #require(model.activeTabbedState?.panes[1].id)
    let second = DisplayID(rawValue: "second")
    system.availableDisplays.append(DisplaySnapshot(id: second,
        frame: BTRect(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: BTRect(x: 1000, y: 0, width: 1000, height: 800)))
    let frame = try #require(StandardActionEngine().targetFrame(for: .rightHalf,
        window: system.windows[0], display: system.mainDisplay))
    try #require(model.beginBentoDrag(displayID: main, sourceID: source))
    // macOS moved the window with the pointer: its center is now on the
    // second display, while the pointer is still on the Tabbed display.
    let index = try #require(system.windows.firstIndex { $0.id == source })
    system.windows[index].frame.origin.x = 1050 - system.windows[index].frame.size.width / 2
    system.windows[index].displayID = second
    model.finishBentoDrag(displayID: main, sourceID: source,
        outcome: entry == "snap" ? .snap(action: .rightHalf, frame: frame) : .swap(targetWindowID: right))
    #expect(await system.waitFor(timeout: .seconds(2)) {
        model.activeTabbedState?.panes.first { $0.id == destination }?.selected == source
    })
    #expect(model.statusMessage == nil, "\(model.statusMessage ?? "")")
    let placed = try #require(system.windows.first { $0.id == source })
    #expect(placed.displayID == main)
    #expect(PlacementBounds.isContained(placed.frame, in: system.mainDisplay.visibleFrame))
}

/// A Tabbed center drop is fitted when the overlay shows it. Release commits
/// those panes. A tab the pane cannot show is invalid feedback that names the
/// window, and release returns it to its slot.
@Test(.appTestApplication, arguments: [true, false]) @MainActor
func tabbedCenterDropIsFittedByItsPreview(fits: Bool) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let source = system.windows[0].id, right = system.windows[2].id
    let main = system.mainDisplay.id, bounds = system.mainDisplay.visibleFrame
    let before = try #require(model.activeTabbedState), frames = system.windows.map(\.frame)
    let destination = before.panes[1].id
    // Wider than half the display, the source makes the panes adapt. When
    // it does not fit, it still fits its own slot, but the tab it leaves
    // selected there cannot shrink to make room for it beside that pane.
    let sourceMinimumWidth = fits ? 600.0 : 450.0
    system.windows[0].constraints.minimumSize.width = sourceMinimumWidth
    if !fits { system.windows[1].constraints.minimumSize.width = bounds.size.width - sourceMinimumWidth }
    try #require(model.beginBentoDrag(displayID: main, sourceID: source))
    let preview = model.previewBentoDrag(displayID: main, sourceID: source, outcome: .swap(targetWindowID: right))
    guard fits else {
        guard case let .invalid(reason)? = preview else {
            Issue.record("A window the pane cannot show is not a drop"); return
        }
        #expect(reason.hasSuffix(" is too wide for this pane"), "\(reason)")
        model.finishBentoDrag(displayID: main, sourceID: source, end: .failed(reason: reason))
        #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState == before })
        #expect(system.windows.map(\.frame) == frames)
        return
    }
    guard case let .ready(plan)? = preview, let fitted = plan.tabbedState else {
        Issue.record("Expected a fitted center drop"); return
    }
    let fittedFrames = fitted.logicalFrames(in: bounds)
    #expect((fittedFrames[destination]?.size.width ?? 0) >= sourceMinimumWidth)
    model.finishBentoDrag(displayID: main, sourceID: source, end: .commit(plan))
    #expect(await system.waitFor(timeout: .seconds(2)) {
        model.activeTabbedState?.panes.first { $0.id == destination }?.selected == source
    })
    #expect(model.activeTabbedState?.logicalFrames(in: bounds) == fittedFrames)
}

/// A Tabbed drop whose layout changed during the drag writes nothing of its
/// plan. The dragged window takes its frame in the current arrangement.
@Test(.appTestApplication) @MainActor func aStaleTabbedPlanPutsTheDraggedWindowInTheCurrentLayout() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let source = system.windows[0].id, main = system.mainDisplay.id, bounds = system.mainDisplay.visibleFrame
    let frame = try #require(StandardActionEngine().targetFrame(for: .rightHalf,
        window: system.windows[0], display: system.mainDisplay))
    try #require(model.beginBentoDrag(displayID: main, sourceID: source))
    guard case let .ready(plan)? = model.previewBentoDrag(displayID: main, sourceID: source,
                                                          outcome: .snap(action: .rightHalf, frame: frame)) else {
        Issue.record("Expected a snap plan"); return
    }
    let before = try #require(model.activeTabbedState)
    let destination = before.panes[1].id
    // The Dock grows during the drag: the work area the plan was made for is gone.
    system.availableDisplays[0].visibleFrame.size.height -= 50
    let shrunk = system.availableDisplays[0].visibleFrame
    system.windows[0].frame.origin.x += 140
    model.finishBentoDrag(displayID: main, sourceID: source, end: .commit(plan))
    #expect(model.statusMessage?.hasPrefix("The layout changed during the drag.") == true, "\(model.statusMessage ?? "nil")")
    #expect(await system.waitFor(timeout: .seconds(3)) {
        guard let state = model.activeTabbedState,
              let placed = try? state.placements(in: shrunk, windows: system.windows)
                .first(where: { $0.windowID == source })?.frame else { return false }
        return system.windows[0].frame.approximatelyEquals(placed, tolerance: 1)
    }, "\(system.windows[0].frame)")
    // The plan's arrangement never applied: the source stays in its own pane.
    #expect(model.activeTabbedState?.panes.first { $0.id == destination }?.tabs.contains(source) == false)
    _ = bounds
}

// MARK: - Dropping a window into a pane as a tab

/// Floats `id` and waits for its float placement to settle.
@MainActor private func float(_ id: WindowID, in model: BetterTileModel, on system: FakeAppWindowSystem) async throws {
    model.performTabbed(.float(id))
    try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(id) == true })
    await system.advance(by: .milliseconds(200))
}

/// A floating window dropped on a pane's center becomes its selected tab.
/// Undo floats it again where it was before the drag.
@Test(.appTestApplication) @MainActor func aFloatingWindowDroppedOnAPaneCenterBecomesItsSelectedTab() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let source = system.windows[0].id, right = system.windows[2].id, main = system.mainDisplay.id
    try await float(source, in: model, on: system)
    let floated = try #require(model.activeTabbedState)
    let floatFrame = system.windows[0].frame
    let destination = floated.panes[1].id
    try #require(model.beginBentoDrag(displayID: main, sourceID: source, sourceFrame: floatFrame))
    system.windows[0].frame.origin.x += 140
    model.finishBentoDrag(displayID: main, sourceID: source, outcome: .swap(targetWindowID: right))
    #expect(await system.waitFor(timeout: .seconds(2)) {
        model.activeTabbedState?.panes.first { $0.id == destination }?.selected == source
    })
    #expect(model.activeTabbedState?.floatingWindowIDs.contains(source) == false)
    #expect(model.statusMessage == nil, "\(model.statusMessage ?? "")")
    model.performTabbed(.undo)
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState == floated })
    #expect(await system.waitFor(timeout: .seconds(2)) { system.windows[0].frame.approximatelyEquals(floatFrame, tolerance: 1) },
            "\(system.windows[0].frame)")
}

/// A floating window the pane cannot show does not join it as a hidden tab.
/// The overlay shows invalid feedback that names the window and the axis,
/// and release leaves it floating where it was dropped, with no write.
@Test(.appTestApplication, arguments: [true, false]) @MainActor
func aFloatingWindowTooLargeForThePaneIsInvalid(tooWide: Bool) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let source = system.windows[0].id, main = system.mainDisplay.id
    let bounds = system.mainDisplay.visibleFrame
    try await float(source, in: model, on: system)
    let floated = try #require(model.activeTabbedState)
    let destination = floated.panes[1].id
    if tooWide {
        system.windows[0].constraints.minimumSize.width = bounds.size.width + 100
    } else {
        system.windows[0].constraints.minimumSize.height = bounds.size.height + 100
    }
    try #require(model.beginBentoDrag(displayID: main, sourceID: source, sourceFrame: system.windows[0].frame))
    guard case let .invalid(reason)? = model.previewBentoDrag(displayID: main, sourceID: source,
                                                              outcome: .tab(paneID: destination, index: nil)) else {
        Issue.record("A window the pane cannot show is not a drop"); return
    }
    #expect(reason.hasSuffix(tooWide ? " is too wide for this pane" : " is too tall for this pane"), "\(reason)")
    system.windows[0].frame.origin.x += 140
    let dropped = system.windows[0].frame
    let writes = system.frameWriteCounts[source, default: 0]
    model.finishBentoDrag(displayID: main, sourceID: source, end: .failed(reason: reason))
    #expect(await system.waitFor(timeout: .seconds(2)) { model.statusMessage == reason })
    await system.advance(by: .milliseconds(200))
    #expect(model.activeTabbedState == floated)
    #expect(system.windows[0].frame == dropped)
    #expect(system.frameWriteCounts[source, default: 0] == writes)
}

/// A tab strip drop inserts the window at the strip's index, whether it
/// floated or was a tab of another pane.
@Test(.appTestApplication, arguments: [0, 1, 2], [false, true]) @MainActor
func aTabStripDropInsertsTheWindowAtItsIndex(index: Int, floating: Bool) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let source = system.windows[2].id, main = system.mainDisplay.id
    if floating { try await float(source, in: model, on: system) }
    let before = try #require(model.activeTabbedState)
    let destination = before.panes[0]
    #expect(destination.tabs.count == 2)
    try #require(model.beginBentoDrag(displayID: main, sourceID: source, sourceFrame: system.windows[2].frame))
    model.finishBentoDrag(displayID: main, sourceID: source, outcome: .tab(paneID: destination.id, index: index))
    var expected = destination.tabs
    expected.insert(source, at: index)
    #expect(await system.waitFor(timeout: .seconds(2)) {
        let pane = model.activeTabbedState?.panes.first { $0.id == destination.id }
        return pane?.tabs == expected && pane?.selected == source
    })
    #expect(model.activeTabbedState?.floatingWindowIDs.isEmpty == true)
    model.performTabbed(.undo)
    #expect(await system.waitFor(timeout: .seconds(2)) { model.activeTabbedState == before })
}

/// An empty pane is a drop target: the window becomes its tab.
@Test(.appTestApplication) @MainActor func aWindowDroppedOnAnEmptyPaneBecomesItsTab() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let right = system.windows[2].id, source = system.windows[0].id, main = system.mainDisplay.id
    try await float(right, in: model, on: system)
    let empty = try #require(model.activeTabbedState?.panes[1])
    #expect(empty.tabs.isEmpty)
    try await float(source, in: model, on: system)
    try #require(model.beginBentoDrag(displayID: main, sourceID: source, sourceFrame: system.windows[0].frame))
    model.finishBentoDrag(displayID: main, sourceID: source, outcome: .tab(paneID: empty.id, index: nil))
    #expect(await system.waitFor(timeout: .seconds(2)) {
        model.activeTabbedState?.panes.first { $0.id == empty.id }?.selected == source
    })
    #expect(model.activeTabbedState?.floatingWindowIDs == [right])
}

/// A floating window released where the overlay showed no committable drop,
/// nothing or invalid feedback, stays floating where the user dropped it. No
/// write returns it to where the drag started.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func aFloatingWindowReleasedWithoutADropStaysWhereItWasDropped(invalid: Bool) async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let source = system.windows[0].id, main = system.mainDisplay.id
    try await float(source, in: model, on: system)
    let floated = try #require(model.activeTabbedState)
    try #require(model.beginBentoDrag(displayID: main, sourceID: source, sourceFrame: system.windows[0].frame))
    system.windows[0].frame.origin.x += 140
    let dropped = system.windows[0].frame
    let writes = system.frameWriteCounts[source, default: 0]
    model.finishBentoDrag(displayID: main, sourceID: source, end: invalid ? .failed(reason: "No pane") : .restore)
    await system.advance(by: .milliseconds(200))
    #expect(model.activeTabbedState == floated)
    #expect(system.windows[0].frame == dropped)
    #expect(system.frameWriteCounts[source, default: 0] == writes)
}

/// A committed tab drop whose placement fails leaves a floating window where
/// it was dropped, not where the drag started, and reports the failure.
@Test(.appTestApplication) @MainActor func aFailedTabDropLeavesAFloatingWindowWhereItWasDropped() async throws {
    let (system, model) = try await snapFixture()
    defer { model.shutdown() }
    let source = system.windows[0].id, right = system.windows[2].id, main = system.mainDisplay.id
    try await float(right, in: model, on: system)
    let empty = try #require(model.activeTabbedState?.panes[1])
    try await float(source, in: model, on: system)
    let floated = try #require(model.activeTabbedState)
    let start = system.windows[0].frame
    try #require(model.beginBentoDrag(displayID: main, sourceID: source, sourceFrame: start))
    system.windows[0].frame.origin = BTPoint(x: start.minX + 140, y: start.minY + 60)
    let dropped = system.windows[0].frame
    guard case let .ready(plan)? = model.previewBentoDrag(displayID: main, sourceID: source,
                                                          outcome: .tab(paneID: empty.id, index: nil)) else {
        Issue.record("An empty pane is a drop"); return
    }
    system.failedFrameWriteNumbers[source] = [system.frameWriteCounts[source, default: 0] + 1]
    model.finishBentoDrag(displayID: main, sourceID: source, end: .commit(plan))
    #expect(await system.waitFor(timeout: .seconds(2)) { model.statusMessage != nil })
    await system.advance(by: .milliseconds(200))
    #expect(system.windows[0].frame == dropped, "\(system.windows[0].frame)")
    #expect(model.activeTabbedState == floated)
}

