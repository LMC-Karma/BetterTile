import AppKit
import BetterTileCore
@testable import BetterTileMacOS
import Testing
@testable import BetterTileApp

/// Records which action each motion belongs to. It writes at once, like
/// Instant, so the model behaves exactly as without motion.
@MainActor
final class MotionLog: WindowMotion {
    private(set) var requests: [WindowMotionRequest] = []
    private(set) var failedKinds: [WindowMotionKind] = []

    var beforePictures: (() -> Void)?
    private(set) var ends = 0
    func finish() { ends += 1 }
    private(set) var corrections = 0
    var rejectFirstCorrection = false
    func correct(_ correction: WindowMotionCorrection, commit: () throws -> Void) throws {
        corrections += 1
        if rejectFirstCorrection, corrections == 1 { throw MotionInterrupted() }
        try commit()
    }

    var kinds: [WindowMotionKind] { requests.map(\.kind) }
    var movedWindowIDs: Set<WindowID> { Set(requests.flatMap { $0.moves.map(\.windowID) }) }

    func perform(_ request: WindowMotionRequest, commit: () throws -> Void) rethrows {
        beforePictures?()
        requests.append(request)
        do { try commit() } catch {
            failedKinds.append(request.kind)
            throw error
        }
    }

    func reset() { requests = []; failedKinds = [] }
}

@MainActor
func motionModel(peers: Int = 0, system: FakeAppWindowSystem = .init())
    -> (FakeAppWindowSystem, BetterTileModel, MotionLog) {
    _ = NSApplication.shared
    for index in 0..<peers {
        system.windows.append(WindowSnapshot(
            id: WindowID(rawValue: "peer-\(index)"), processIdentifier: 43 + Int32(index),
            frame: BTRect(x: 100 + Double(index) * 40, y: 60, width: 300, height: 300),
            displayID: system.mainDisplay.id))
    }
    let model = makeModel(system: system)
    let log = MotionLog()
    model.windowMotionForTesting = log
    return (system, model, log)
}

@Test(.appTestApplication, arguments: ["destroyed", "minimized", "hide", "resized"]) @MainActor
func unavailableWindowsRetireTheirMotionPictures(_ event: String) throws {
    let (system, model, log) = motionModel()
    defer { model.shutdown() }
    let center = NotificationCenter()
    model.installWorkspaceTriggers(center: NotificationCenter(), workspaceCenter: center)
    let before = log.ends
    if event == "hide" {
        center.post(name: NSWorkspace.didHideApplicationNotification, object: nil)
    } else {
        let kind = try #require(WindowSystemEvent.Kind(rawValue: event))
        let window = system.windows[0]
        system.eventHandler?(.init(kind: kind, windowID: window.id, processIdentifier: window.processIdentifier))
    }
    #expect(log.ends == before + (event == "resized" ? 0 : 1))
}

@Test(.appTestApplication) @MainActor func aConfirmedDragEndsWindowMotionOnceBeforeRelease() {
    let (system, model, log) = motionModel()
    defer { model.shutdown() }
    let drag = model.dragSnapForTesting
    drag.setUsesSharedGestureEvents(true)
    drag.primaryButtonIsPressed = { true }
    defer { drag.primaryButtonIsPressed = { false }; drag.cancel() }
    let frame = system.windows[0].frame
    let origin = BTPoint(x: frame.midX, y: frame.minY + 12)
    func send(_ kind: GlobalGestureEventKind, offset: Double) {
        drag.handleSharedGestureEvent(.init(kind: kind, position: .init(x: origin.x + offset, y: origin.y),
                                            button: 0, modifiers: [], timestamp: 1))
    }
    let initial = log.ends
    send(.leftMouseDown, offset: 0)
    #expect(log.ends == initial)
    system.windows[0].frame.origin.x += 12
    send(.leftMouseDragged, offset: 12)
    #expect(drag.isGestureActive)
    #expect(log.ends == initial + 1)
    send(.leftMouseDragged, offset: 18)
    #expect(log.ends == initial + 1)
}

@MainActor
private func wheelTarget(_ system: FakeAppWindowSystem) -> LayoutWheelTarget {
    LayoutWheelTarget(windowID: system.windows[0].id, displayID: system.windows[0].displayID,
                      visibleFrame: system.mainDisplay.visibleFrame)
}

// MARK: - Each action moves through the seam with its own name

@Test(.appTestApplication) @MainActor func adaptiveKeyboardSnapMovesEveryChangedPaneWithKeyboardMotion() async throws {
    let (system, model, log) = motionModel(peers: 1)
    defer { model.shutdown() }
    let halo = RecordingHaloPresenter()
    model.focusHaloPresenterFactory = { halo }
    model.setActiveMode(.bento)
    try #require(await waitFor { model.settlementTasks.isEmpty })
    log.reset()
    system.focusedID = system.windows[0].id
    let before = system.windows.map(\.frame)
    system.windowNumberMap = [system.windows[0].id: 71, system.windows[1].id: 72]
    model.showFocusHalo(on: system.windows[0].id, reason: .windowSwitcher)
    try #require(!halo.shown.isEmpty)
    let previous = halo.cancelCount
    // The picture takes the halo over. A gap would look like a flicker.
    log.beforePictures = { #expect(halo.cancelCount == previous) }

    // The focused window takes the other half, so its peer moves too.
    model.perform(before[0].minX > system.mainDisplay.visibleFrame.minX ? .leftHalf : .rightHalf)

    #expect(system.windows.map(\.frame) != before)
    #expect(!log.kinds.isEmpty)
    #expect(log.kinds.allSatisfy { $0 == .keyboardSnap })
    #expect(log.movedWindowIDs == Set(system.windows.indices.filter { system.windows[$0].frame != before[$0] }
        .map { system.windows[$0].id }))
}

@MainActor private final class InstantRepairSystem: FakeAppWindowSystem, WindowMotionEvidenceReading {
    private(set) var reads = 0
    func motionEvidence(for windows: [WindowID: WindowSnapshot]) -> WindowMotionEvidence? {
        reads += 1
        return nil
    }
}

@Test(.appTestApplication) @MainActor
func repairCanCorrectAnInstantPlacementWhenNoPictureBindingWasAvailable() {
    let system = InstantRepairSystem()
    let (_, model, motion) = motionModel(peers: 1, system: system)
    defer { model.shutdown() }
    let left = system.windows[0].id
    system.windows[0].frame = BTRect(x: 20, y: 40, width: 620, height: 700)
    system.windows[1].frame = BTRect(x: 650, y: 40, width: 330, height: 700)
    system.measuresOnWrite = true
    system.enforcedMinimumWidths[left] = 560

    model.repairCurrentLayout()

    #expect(system.reads == 1)
    #expect(motion.requests.isEmpty && motion.corrections == 0)
    #expect(system.frameWriteCounts[left] == 2)
    #expect(model.lastActionFeedback?.kind == .success)
    #expect(BentoLayoutVerifier.overlappingWindowIDs(
        Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })).isEmpty)
}

@Test(.appTestApplication, arguments: [false, true]) @MainActor
func repairCannotRetryARejectedCorrectionAfterLosingTheBinding(reject: Bool) throws {
    let (system, model, motion) = motionModel(peers: 1)
    defer { model.shutdown() }
    let left = system.windows[0].id
    system.windows[0].frame = BTRect(x: 20, y: 40, width: 620, height: 700)
    system.windows[1].frame = BTRect(x: 650, y: 40, width: 330, height: 700)
    system.measuresOnWrite = true
    // The 620 point window accepts a shrink to 560, then refuses the rest.
    system.enforcedMinimumWidths[left] = 560
    motion.rejectFirstCorrection = reject

    model.repairCurrentLayout()

    try #require(motion.kinds == [.repairLayout])
    #expect(motion.corrections == 1)
    #expect(system.frameWriteCounts[left] == (reject ? 1 : 2))
    #expect((model.lastActionFeedback?.kind == .success) == !reject)
    if reject {
        #expect(model.settlementTasks.isEmpty)
        #expect(system.frameWriteCounts.values.allSatisfy { $0 == 1 })
    }
}

@Test(.appTestApplication) @MainActor
func aDropCanCorrectAMeasuredMinimumAfterTheSourceCentreCrossesDisplays() async throws {
    let (system, model, motion) = motionModel(peers: 2)
    defer { model.shutdown() }
    system.measuresOnWrite = true
    model.setActiveMode(.bento)
    let visible = system.mainDisplay.visibleFrame
    try #require(await waitFor {
        model.settlementTasks.isEmpty
            && system.windows.contains { $0.frame.size.height > visible.size.height * 0.75 }
            && system.windows.filter { $0.frame.size.height < visible.size.height * 0.6 }.count == 2
    })
    let other = DisplayID(rawValue: "other")
    let bounds = BTRect(x: 1000, y: 0, width: 1000, height: 800)
    system.availableDisplays.append(.init(id: other, frame: bounds, visibleFrame: bounds))
    let tall = try #require(system.windows.first { $0.frame.size.height > visible.size.height * 0.75 })
    let short = try #require(system.windows.first { $0.frame.size.height < visible.size.height * 0.6 })
    let main = system.mainDisplay.id
    try #require(model.beginBentoDrag(displayID: main, sourceID: tall.id))
    let index = try #require(system.windows.firstIndex { $0.id == tall.id })
    system.windows[index].frame.origin.x = 1050 - tall.frame.size.width / 2
    system.windows[index].displayID = other
    let minimum = short.frame.size.height + 60
    system.enforcedMinimumHeights[tall.id] = minimum
    motion.reset()

    model.finishBentoDrag(displayID: main, sourceID: tall.id, outcome: .swap(targetWindowID: short.id))

    try #require(system.windows[index].displayID == main)
    try #require(system.windows[index].constraints.minimumSize.height == minimum)
    #expect(motion.kinds == [.dragSnap])
    #expect(model.statusMessage == nil, "\(model.statusMessage ?? "")")
    #expect(BentoLayoutVerifier.overlappingWindowIDs(
        Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })).isEmpty)
    let updated = try #require(model.dividerResize.bentoStateProvider?(main))
    let resolved = Dictionary(uniqueKeysWithValues: updated.placements(in: visible).map { ($0.windowID, $0.frame) })
    #expect(resolved[tall.id]?.size.height == minimum)
    #expect(resolved[short.id]?.size.height == tall.frame.size.height)
}

@Test(.appTestApplication) @MainActor
func repairDoesNotDropAParticipantToFitNewlyMeasuredMinimums() throws {
    let (system, model, log) = motionModel(peers: 1)
    defer { model.shutdown() }
    system.measuresOnWrite = true
    for i in system.windows.indices {
        system.windows[i].frame = BTRect(x: Double(i * 300), y: 50, width: 700, height: 650)
        system.windows[i].constraints.minimumSize = .init(width: 200, height: 470)
        system.enforcedMinimumWidths[system.windows[i].id] = 570
    }

    model.repairCurrentLayout()

    let ids = Set(system.windows.map(\.id))
    try #require(system.windows.allSatisfy { $0.constraints.minimumSize.width == 570 })
    let layout = try #require(model.dividerResize.bentoStateProvider?(system.mainDisplay.id))
    #expect(Set(layout.root?.windowIDs ?? []) == ids)
    #expect(layout.floatingWindowIDs.isDisjoint(with: ids))
    #expect(system.frameWriteCounts == Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) }))
    #expect(log.kinds == [.repairLayout] && log.corrections == 0)
    #expect(model.lastActionFeedback?.kind != .success)
    #expect(model.statusMessage?.contains("minimum sizes") == true)
}

@Test(.appTestApplication) @MainActor func repairLayoutReplansAnOverlapWithoutAnotherMotion() {
    let (system, model, log) = motionModel(peers: 1)
    defer { model.shutdown() }
    // Two separated windows. The left one ignores its first resize and
    // overlaps the right one when that window moves into its pane.
    system.windows[0].frame = BTRect(x: 20, y: 40, width: 600, height: 700)
    system.windows[1].frame = BTRect(x: 650, y: 40, width: 330, height: 700)
    let left = system.windows[0].id
    let first = system.frameWriteCounts[left, default: 0] + 1
    system.onFrameWrite = { [weak system] id, _ in
        guard let system, id == left else { return }
        if system.frameWriteCounts[left] == first {
            system.ignoredFrameWriteWindowIDs.insert(left)
        } else {
            system.ignoredFrameWriteWindowIDs.remove(left)
        }
    }

    let endings = log.ends
    model.repairCurrentLayout()

    #expect(log.corrections == 1)
    #expect(log.ends == endings, "A measured correction must not erase the motion before its first frame")
    #expect(system.frameWriteCounts[left] == first + 1)
    #expect(log.kinds == [.repairLayout])
    #expect(BentoLayoutVerifier.overlappingWindowIDs(
        Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })).isEmpty)
    #expect(model.lastActionFeedback?.kind == .success)
}

// MARK: - Failure, cancellation and paths without motion

@Test(.appTestApplication) @MainActor func anAdaptiveSwapDropMovesWithDragMotionAndARestoredDragDoesNot() async throws {
    let (system, model, log) = motionModel(peers: 1)
    defer { model.shutdown() }
    model.setActiveMode(.bento)
    try #require(await waitFor { model.settlementTasks.isEmpty })
    let display = system.mainDisplay.id
    let source = system.windows[0].id, target = system.windows[1].id

    // A drag released without a drop target returns the window without motion.
    log.reset()
    try #require(model.beginBentoDrag(displayID: display, sourceID: source))
    model.finishBentoDrag(displayID: display, sourceID: source, outcome: .restore)
    #expect(log.requests.isEmpty)

    let before = Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })
    try #require(model.beginBentoDrag(displayID: display, sourceID: source))
    model.finishBentoDrag(displayID: display, sourceID: source, outcome: .swap(targetWindowID: target))

    #expect(log.kinds == [.dragSnap])
    #expect(log.movedWindowIDs == [source, target])
    #expect(system.windows.first { $0.id == source }?.frame == before[target])
    #expect(system.windows.first { $0.id == target }?.frame == before[source])
}
