import AppKit
import BetterTileCore
import BetterTileMacOS
import Testing
@testable import BetterTileApp

// A Focus mode peer that does not come back must stay known. Restore names
// its application, and Repair tries it again instead of reporting success.
// These tests run on the manual clock; their time limits only catch a hang.

/// How the stuck peer fails: macOS refuses the request at once, or the
/// application accepts it and never shows the window.
enum FocusPeerFailure: CaseIterable, Sendable { case refused, neverReturns }

/// The stuck peer's application name holds words that pick a pill title by
/// keyword from a free-form failure reason. The pills must not use them.
private let stuckName = "Accessibility Permission Tabbed"
private let stuckMinimized = "The \(stuckName) window stayed minimized."
private let repairPartial = "Layout partly applied"

@Test(.appTestApplication, .timeLimit(.minutes(5)),
      arguments: FocusPeerFailure.allCases, [false, true]) @MainActor
func aFocusPeerThatDoesNotReturnIsNamedAndRepairTriesItAgain(
    failure: FocusPeerFailure, repairsWhileWaiting: Bool
) async throws {
    let (system, model, stuck) = try await focusModeWithTwoPeers()
    defer { model.shutdown() }
    stuckPeerFails(failure, stuck: stuck, system: system)

    model.perform(.restore)
    if failure == .refused {
        // The refusal is known at once, so Restore names the application.
        #expect(model.lastActionFeedback == .failure(title: "Use Repair Layout", detail: stuckMinimized),
                "\(feedbackText(model))")
    }
    if !repairsWhileWaiting {
        await settleFocusRestore(model, system: system)
        // The wait ended without the peer. A refusal was reported once, by
        // name. A peer that is only slow gets no pill beyond "Layout
        // restored": its application can still show the window.
        let expected: ResultPillFeedback = failure == .refused
            ? .failure(title: "Use Repair Layout", detail: stuckMinimized)
            : .success("Layout restored")
        #expect(model.lastActionFeedback == expected, "\(feedbackText(model))")
    }
    let requestsBeforeRepair = system.restoreRequests.filter { $0 == stuck }.count

    // Repair tries the peer again. It still fails, so Repair reports a
    // partial result that names the application, not "Layout applied".
    model.tileCurrentDisplay()
    // Repair reports after its own wait for the peer, which can start only
    // after Restore's wait ends.
    #expect(await system.waitFor(timeout: .seconds(6)) { model.lastActionFeedback?.message == repairPartial },
            "\(feedbackText(model))")
    await settleFocusRestore(model, system: system)
    #expect(system.restoreRequests.filter { $0 == stuck }.count == requestsBeforeRepair + 1)
    #expect(system.windows.first { $0.id == stuck }?.isMinimized == true)
    expectRepairPartial(model)
    // The windows that did return still fill the display without overlap.
    let visible = system.windows.filter { !$0.isMinimized }
    #expect(visible.count == 2)
    #expect(fillsDisplay(visible, system: system), "\(visible.map(\.frame))")

    // When the peer can return, Repair brings it back and tiles it.
    system.failedRestoreWindowIDs = []
    system.slowRestoreIDs = []
    model.tileCurrentDisplay()
    #expect(await system.waitFor(timeout: .seconds(6)) { model.lastActionFeedback?.kind == .success },
            "\(feedbackText(model))")
    await settleFocusRestore(model, system: system)
    #expect(system.windows.allSatisfy { !$0.isMinimized })
    #expect(fillsDisplay(system.windows, system: system), "\(system.windows.map(\.frame))")
    #expect(model.lastActionFeedback?.kind == .success, "\(feedbackText(model))")

    // The peer is no longer outstanding: the next Repair does not touch it.
    let requests = system.restoreRequests.count
    model.tileCurrentDisplay()
    await settleFocusRestore(model, system: system)
    #expect(system.restoreRequests.count == requests)
    #expect(model.lastActionFeedback?.kind == .success, "\(feedbackText(model))")
}

/// A quit application's minimized window may never send a destroyed
/// notification. Its termination ends the record, so Repair stops asking.
@Test(.appTestApplication, .timeLimit(.minutes(5))) @MainActor
func aFocusPeerOfAQuitApplicationIsNoLongerReported() async throws {
    let (system, model, stuck) = try await focusModeWithTwoPeers()
    defer { model.shutdown() }
    stuckPeerFails(.refused, stuck: stuck, system: system)
    model.perform(.restore)
    await settleFocusRestore(model, system: system)

    // No destroyed notification arrives. A stale read can still return the
    // window as minimized after its process quit.
    model.handleApplicationTermination(processIdentifier: 44)
    await settleFocusRestore(model, system: system)
    let requests = system.restoreRequests.count
    model.tileCurrentDisplay()
    await settleFocusRestore(model, system: system)
    #expect(system.restoreRequests.count == requests)
    #expect(model.lastActionFeedback?.message != repairPartial, "\(feedbackText(model))")
}

/// An application can take longer than the 1.5 s wait to show its window.
/// Restore shows only "Layout restored" for it. When the window arrives, it
/// joins the layout, and a later Repair neither restores nor reports it.
@Test(.appTestApplication, .timeLimit(.minutes(5))) @MainActor
func aSlowPeerThatReturnsAfterTheDeadlineJoinsWithoutAReport() async throws {
    let (system, model, stuck) = try await focusModeWithTwoPeers()
    defer { model.shutdown() }
    stuckPeerFails(.neverReturns, stuck: stuck, system: system)
    model.perform(.restore)
    await settleFocusRestore(model, system: system)
    #expect(model.lastActionFeedback == .success("Layout restored"), "\(feedbackText(model))")

    system.slowRestoreIDs = []
    try system.setMinimized(false, for: stuck)
    await settleFocusRestore(model, system: system)
    #expect(fillsDisplay(system.windows, system: system), "\(system.windows.map(\.frame))")
    let requests = system.restoreRequests.count
    model.tileCurrentDisplay()
    await settleFocusRestore(model, system: system)
    #expect(system.restoreRequests.count == requests)
    #expect(model.lastActionFeedback?.kind == .success, "\(feedbackText(model))")
}

/// A stopped or hung application cannot answer Accessibility reads or
/// writes, so its minimized peer is unreadable. WindowServer still shows it
/// off screen. Restore names the application from the process recorded at
/// Focus entry, and Repair warns instead of reporting "Layout applied".
@Test(.appTestApplication, .timeLimit(.minutes(5)), arguments: FocusPeerFailure.allCases) @MainActor
func aFocusPeerWhoseApplicationDoesNotAnswerIsNamedAndReported(failure: FocusPeerFailure) async throws {
    let (system, model, stuck) = try await focusModeWithTwoPeers()
    defer { model.shutdown() }
    model.applicationNameForProcess = { $0.processIdentifier == 44 ? "Stopped Fixture" : nil }
    let notResponding = "Stopped Fixture is not responding, so its window did not come back. "
        + "Use Repair Layout when it responds."
    // Under the "Use Repair Layout" title the detail does not repeat it.
    let refusedNotResponding = "Stopped Fixture is not responding, so its window did not come back. "
        + "Try again when it responds."
    // The application stops: every read of its window fails from now on,
    // and its calls wait out their timeouts, which holds it as unresponsive.
    system.unreadableAfterWrites[stuck] = 0
    system.unresponsiveWindowIDs = [stuck]
    stuckPeerFails(failure, stuck: stuck, system: system)

    model.perform(.restore)
    if failure == .refused {
        #expect(model.lastActionFeedback == .failure(title: "Use Repair Layout", detail: refusedNotResponding),
                "\(feedbackText(model))")
    }
    await settleFocusRestore(model, system: system)
    // Not responding is a definite failure, so the deadline reports it too,
    // with the same pill as a refusal.
    #expect(model.lastActionFeedback == .failure(title: "Use Repair Layout", detail: refusedNotResponding),
            "\(feedbackText(model))")

    let reads = system.windowSnapshotRequests.count
    model.tileCurrentDisplay()
    #expect(await system.waitFor(timeout: .seconds(6)) { model.lastActionFeedback?.message == repairPartial },
            "\(feedbackText(model))")
    // A held application is not asked again: each read would wait out a timeout.
    #expect(!system.windowSnapshotRequests.dropFirst(reads).contains { $0.contains(stuck) })
    await settleFocusRestore(model, system: system)
    #expect(model.lastActionFeedback == .layoutResult(title: repairPartial, detail: notResponding,
                                                      kind: .warning, actions: []), "\(feedbackText(model))")
    #expect(system.windows.first { $0.id == stuck }?.isMinimized == true)

    // The application answers again: Repair brings the peer back.
    system.unreadableAfterWrites = [:]
    system.unresponsiveWindowIDs = []
    system.failedRestoreWindowIDs = []
    system.slowRestoreIDs = []
    model.tileCurrentDisplay()
    #expect(await system.waitFor(timeout: .seconds(6)) { model.lastActionFeedback?.kind == .success },
            "\(feedbackText(model))")
    await settleFocusRestore(model, system: system)
    #expect(system.windows.allSatisfy { !$0.isMinimized })
    #expect(fillsDisplay(system.windows, system: system), "\(system.windows.map(\.frame))")
}

/// A peer the user moved to another Space, or that opened in its own
/// full-screen Space, cannot be read and is off screen, like a hung peer.
/// Its application still answers, so it is not reported, and Repair leaves
/// it alone.
@Test(.appTestApplication, .timeLimit(.minutes(5)), arguments: [false, true]) @MainActor
func aFocusPeerOnAnotherSpaceIsNotReported(fullScreen: Bool) async throws {
    let (system, model, stuck) = try await focusModeWithTwoPeers(observesDesktops: true)
    defer { model.shutdown() }
    stuckPeerFails(.neverReturns, stuck: stuck, system: system)
    model.perform(.restore)
    // The window returns on another Space. Like the adapter, the fake then
    // hides it from Accessibility reads, and WindowServer shows it off screen.
    let other = NativeSpaceID(rawValue: fullScreen ? 3 : 2)
    system.simulatesNativeClassification = true
    system.desktopObservation?.knownSpacesByDisplay[system.mainDisplay.id]?.insert(other)
    if fullScreen { system.desktopObservation?.fullscreenSpaceIDs.insert(other) }
    system.desktopObservation?.windowMembership[stuck] = [other]
    let index = try #require(system.windows.firstIndex { $0.id == stuck })
    system.windows[index].isMinimized = false
    await settleFocusRestore(model, system: system)
    #expect(model.lastActionFeedback == .success("Layout restored"), "\(feedbackText(model))")

    let requests = system.restoreRequests.filter { $0 == stuck }.count
    model.tileCurrentDisplay()
    await settleFocusRestore(model, system: system)
    #expect(model.lastActionFeedback?.kind == .success, "\(feedbackText(model))")
    #expect(system.restoreRequests.filter { $0 == stuck }.count == requests)
}

@MainActor private func expectRepairPartial(_ model: BetterTileModel, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(model.lastActionFeedback == .layoutResult(title: repairPartial,
        detail: stuckMinimized + " Restore it from the Dock.", kind: .warning, actions: []),
        "\(feedbackText(model))", sourceLocation: sourceLocation)
}

@MainActor private func stuckPeerFails(_ failure: FocusPeerFailure, stuck: WindowID, system: FakeAppWindowSystem) {
    switch failure {
    case .refused: system.failedRestoreWindowIDs = [stuck]
    case .neverReturns: system.slowRestoreIDs = [stuck]
    }
}

@MainActor private func feedbackText(_ model: BetterTileModel) -> String {
    guard let feedback = model.lastActionFeedback else { return "" }
    return [feedback.message, feedback.detail].compactMap { $0 }.joined(separator: " ")
}

@MainActor private func fillsDisplay(_ windows: [WindowSnapshot], system: FakeAppWindowSystem) -> Bool {
    let display = system.mainDisplay.visibleFrame
    let area = windows.map { $0.frame.size.width * $0.frame.size.height }.reduce(0, +)
    let frames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
    return area >= display.size.width * display.size.height * 0.98
        && BentoLayoutVerifier.overlappingWindowIDs(frames).isEmpty
}

/// Drive the policy clock past two serial 1.5 s peer waits, Restore's and
/// then Repair's, and on until no event pass or settlement is left.
@MainActor private func settleFocusRestore(_ model: BetterTileModel, system: FakeAppWindowSystem) async {
    await system.advance(by: .milliseconds(3500))
    for _ in 0..<12 {
        await system.advance(by: .milliseconds(350))
        await system.joinWindowEvent(on: model)
        for task in Array(model.settlementTasks.values) { await system.joinSettlement(task, on: model) }
        guard model.windowEventTask == nil && model.settlementTasks.isEmpty else { continue }
        await system.advance(by: .milliseconds(50))
        if model.windowEventTask == nil && model.settlementTasks.isEmpty { return }
    }
    #expect(model.windowEventTask == nil && model.settlementTasks.isEmpty)
}

/// Three tiled windows on an Adaptive desktop, with the first in Focus mode
/// and its two peers minimized. Returns the peer the test makes fail.
/// - Parameter observesDesktops: Gives the desktop a Space, as Saved Layouts need.
@MainActor private func focusModeWithTwoPeers(
    observesDesktops: Bool = false, modelsAdapterGate: Bool = false
) async throws -> (FakeAppWindowSystem, BetterTileModel, WindowID) {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    for (index, name) in ["Kept", "Stuck"].enumerated() {
        system.windows.append(WindowSnapshot(id: WindowID(rawValue: name.lowercased()),
            processIdentifier: Int32(43 + index), bundleIdentifier: name == "Stuck" ? stuckName : "com.example.\(name)",
            frame: BTRect(x: 0, y: 0, width: 200, height: 300), displayID: system.mainDisplay.id))
    }
    if modelsAdapterGate {
        // Sweeps run the adapter's own inventory gate. Every application
        // answers until a test gives one a timeout.
        system.adapterInventoryTimeouts = [:]
        system.adapterGateReportsUnresponsive = true
    }
    if observesDesktops {
        let space = NativeSpaceID(rawValue: 1)
        system.desktopObservation = NativeDesktopObservation(
            currentSpaceByDisplay: [system.mainDisplay.id: space],
            knownSpacesByDisplay: [system.mainDisplay.id: [space]],
            windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, [space]) }))
    }
    system.emitsMinimizationEvents = true
    let model = makeModel(system: system)
    // Fake process numbers can belong to real processes on this Mac. Name
    // applications from their bundle unless a test names a process.
    model.applicationNameForProcess = { _ in nil }
    model.configuration.bentoInnerGap = 0
    model.setActiveMode(.bento)
    try #require(await system.waitFor { system.frameWriteCounts.count == system.windows.count })
    await settleFocusRestore(model, system: system)
    try #require(fillsDisplay(system.windows, system: system))
    system.focusedID = system.windows[0].id
    model.perform(.maximize)
    try #require(system.windows.dropFirst().allSatisfy { $0.isMinimized })
    await settleFocusRestore(model, system: system)
    return (system, model, WindowID(rawValue: "stuck"))
}

/// WindowServer state as the Accessibility adapter reads it: a window it
/// knows is on screen unless it is minimized, hidden or off screen. It asks
/// no application, so it answers for an unreadable window too.
extension FakeAppWindowSystem: WindowStackReading {
    func onScreenStack(labeling ids: Set<WindowID>) -> [SeamStackEntry]? { nil }

    func windowServerPresence(for ids: Set<WindowID>) -> [WindowID: WindowServerPresence]? {
        Dictionary(uniqueKeysWithValues: windows.filter { ids.contains($0.id) }.map { window in
            (window.id, WindowServerPresence(
                isOnScreen: !window.isMinimized && !window.isHidden && !offscreenWindowIDs.contains(window.id)
                    // WindowServer lists a window on another Space as off screen.
                    && desktopObservation.map { !$0.windowsOnCurrentSpaces([window]).isEmpty } != false,
                processIdentifier: window.processIdentifier))
        })
    }
}
