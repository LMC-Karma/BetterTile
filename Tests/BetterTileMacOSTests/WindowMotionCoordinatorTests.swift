import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

/// Records each motion and the frames the real windows had when it began and
/// after its commit. It keeps windows "in flight" until `land()`, like a
/// Spring motion does, so a second request can retarget them.
@MainActor
final class RecordingWindowMotion: WindowMotion {
    struct Record: Equatable {
        var request: WindowMotionRequest
        var committed: Bool
        var framesBefore: [WindowID: BTRect]
        var framesAfter: [WindowID: BTRect]
        /// Windows of this request that an earlier motion still moved.
        var retargeted: Set<WindowID>
    }

    var beforeCommit: (() -> Void)?
    private let frames: () -> [WindowID: BTRect]
    private(set) var records: [Record] = []
    private(set) var inFlight: Set<WindowID> = []

    init(frames: @escaping () -> [WindowID: BTRect]) {
        self.frames = frames
    }

    convenience init(system: FakeWindowSystem) {
        self.init { Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) }) }
    }

    func perform(_ request: WindowMotionRequest, commit: () throws -> Void) rethrows {
        let before = frames()
        let ids = Set(request.moves.map(\.windowID))
        let retargeted = ids.intersection(inFlight)
        do {
            beforeCommit?()
            try commit()
        } catch {
            records.append(Record(request: request, committed: false, framesBefore: before,
                                  framesAfter: frames(), retargeted: retargeted))
            // A failed placement ends its motion at once.
            inFlight.subtract(ids)
            throw error
        }
        records.append(Record(request: request, committed: true, framesBefore: before,
                              framesAfter: frames(), retargeted: retargeted))
        inFlight.formUnion(ids)
    }

    func land() { inFlight = [] }
    func finish() { land() }
}

@MainActor
private func makeSystem(windows: Int = 1) -> FakeWindowSystem {
    let system = FakeWindowSystem()
    if windows > 1 { system.addSecondWindow() }
    return system
}

@MainActor
private func frames(_ system: FakeWindowSystem) -> [WindowID: BTRect] {
    Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })
}

/// Synthetic WindowServer bindings and desktop membership for a placement.
@MainActor
final class MotionEvidenceSystem: FakeWindowSystem, WindowMotionEvidenceReading {
    var proof: WindowMotionEvidence?
    private(set) var reads = 0
    var loseProofOnWrite = false
    /// Opt-in Accessibility adapter semantics. Evidence holds only when each
    /// given snapshot's display shows the window's one desktop, and a write
    /// that changes a window's display moves it to that display's desktop.
    var followsDisplays = false
    /// Runs after each successful write and its desktop update, with the
    /// window's write count.
    var afterWrite: ((_ windowID: WindowID, _ count: Int) -> Void)?
    /// The position of this window's first write lands, then its size fails.
    var landsThenFails: WindowID?

    override func setFrame(_ frame: BTRect, knownCurrentFrame: BTRect?, for windowID: WindowID) throws {
        let display = windows.first { $0.id == windowID }?.displayID
        try super.setFrame(frame, knownCurrentFrame: knownCurrentFrame, for: windowID)
        if loseProofOnWrite { proof = nil }
        guard followsDisplays else { return }
        if let moved = windows.first(where: { $0.id == windowID }), moved.displayID != display,
           let desktop = proof?.current[moved.displayID] {
            proof?.membership[windowID] = [desktop]
        }
        afterWrite?(windowID, frameWriteCounts[windowID, default: 0])
        if windowID == landsThenFails, frameWriteCounts[windowID] == 1 {
            throw WindowSystemError.operationFailed("Simulated size failure")
        }
    }

    func prepareEvidence() {
        addSecondWindow()
        let desktop = NativeSpaceID(rawValue: 31)
        let sources = Dictionary(uniqueKeysWithValues: windows.enumerated().map { index, window in
            (window.id, WindowMotionSource(number: UInt32(5 + index), owner: window.processIdentifier, revision: 1))
        })
        proof = WindowMotionEvidence(
            sources: sources, current: [windows[0].displayID: desktop],
            membership: Dictionary(uniqueKeysWithValues: sources.keys.map { ($0, [desktop]) })
        )
    }

    func motionEvidence(for windows: [WindowID: WindowSnapshot]) -> WindowMotionEvidence? {
        reads += 1
        guard followsDisplays else {
            #expect(Set(windows.keys) == Set(self.windows.map(\.id)))
            return proof
        }
        // As in AccessibilityWindowSystem, each snapshot's display
        // names the desktop that must contain its window.
        guard let proof, windows.allSatisfy({ id, window in
            guard proof.sources[id] != nil, let desktop = proof.current[window.displayID] else { return false }
            return proof.membership[id] == [desktop]
        }) else { return nil }
        return WindowMotionEvidence(sources: proof.sources.filter { windows[$0.key] != nil }, current: proof.current,
                                    membership: proof.membership.filter { windows[$0.key] != nil })
    }

    /// The source shares a desktop with one peer. The destination has
    /// another peer. The third display is empty.
    func prepareDisplayEvidence() {
        followsDisplays = true
        addSecondWindow()
        let main = availableDisplays[0].id
        let other = DisplayID(rawValue: "other"), spare = DisplayID(rawValue: "spare")
        for (id, x) in [(other, 1000.0), (spare, 2000.0)] {
            let bounds = BTRect(x: x, y: 0, width: 1000, height: 800)
            availableDisplays.append(.init(id: id, frame: bounds, visibleFrame: bounds))
        }
        windows[0].frame = .init(x: 0, y: 0, width: 500, height: 800)
        windows[1].frame = .init(x: 500, y: 0, width: 500, height: 800)
        windows.append(WindowSnapshot(
            id: WindowID(rawValue: "third"), processIdentifier: 44, bundleIdentifier: "com.example.Third",
            frame: BTRect(x: 1000, y: 0, width: 1000, height: 800), displayID: other
        ))
        let current = [main: NativeSpaceID(rawValue: 31), other: NativeSpaceID(rawValue: 33),
                       spare: NativeSpaceID(rawValue: 35)]
        proof = WindowMotionEvidence(
            sources: Dictionary(uniqueKeysWithValues: windows.enumerated().map { index, window in
                (window.id, WindowMotionSource(number: UInt32(5 + index), owner: window.processIdentifier, revision: 1))
            }),
            current: current,
            membership: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, [current[$0.displayID]!]) })
        )
    }
}

@Test(.macOSTestApplication, arguments: ["verified", "preflight", "unavailable", "binding", "number", "peer", "membership", "current"])
@MainActor func motionChecksTheWholePlacementButOnlySendsMovingWindowIDsForCapture(change: String) {
    let system = MotionEvidenceSystem()
    system.prepareEvidence()
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let mover = system.windows[0], peer = system.windows[1]
    let placements = [
        Placement(windowID: mover.id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: peer.id, frame: peer.frame)
    ]
    if change == "preflight" { system.proof = nil }
    motion.beforeCommit = {
        let other = NativeSpaceID(rawValue: 36)
        switch change {
        case "unavailable": system.proof = nil
        case "binding": system.proof?.sources[mover.id]?.revision += 1
        case "number": system.proof?.sources[mover.id]?.number += 10
        case "peer": system.proof?.sources[peer.id]?.revision += 1
        case "membership": system.proof?.membership[peer.id] = [other]
        case "current": system.proof?.current[mover.displayID] = other
        default: break
        }
    }
    let outcome = coordinator.withWindowMotion(.savedLayoutApply) {
        coordinator.applyPlacements(placements)
    }
    let instant = change == "preflight"
    let succeeds = instant || change == "verified"
    #expect(outcome.isApplied == succeeds)
    #expect(system.frameWriteCounts.isEmpty == !succeeds)
    #expect(system.reads == (instant ? 1 : 2))
    #expect(motion.records.count == (instant ? 0 : 1))
    if let request = motion.records.first?.request {
        #expect(Set(request.sources.keys) == [mover.id])
    }
}

private extension TransactionStartOutcome {
    var motionTestTransaction: WindowFrameTransaction? {
        if case let .started(transaction) = self { return transaction }
        return nil
    }
}

@Test(.macOSTestApplication, arguments: ["mover", "peer", "owner", "unavailable", "desktop", "cancelled"])
@MainActor func motionRejectsChangedParticipantsBeforeItsFirstWrite(change: String) throws {
    let system = makeSystem(windows: 2)
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: system.windows[1].id, frame: system.windows[1].frame)
    ]
    var ownsPlacement = true
    motion.beforeCommit = {
        switch change {
        case "mover": system.windows[0].frame.origin.x += 24
        case "peer": system.windows[1].frame.origin.y += 20
        case "owner": system.windows[0].processIdentifier += 1
        case "unavailable": system.windows[1].isMinimized = true
        case "desktop": system.windows[0].displayID = DisplayID(rawValue: "elsewhere")
        default: ownsPlacement = false
        }
    }
    let outcome = coordinator.withWindowMotion(.savedLayoutApply) {
        coordinator.applyPlacements(placements, validating: { ownsPlacement })
    }
    #expect(!outcome.isApplied)
    #expect(motion.records.count == 1)
    #expect(system.frameWriteCounts.isEmpty)
    #expect(motion.records.first?.committed == false)
}

@Test(.macOSTestApplication) @MainActor
func motionRejectsAnOutdatedSnapSourceAndClearsThePreviousPicture() {
    let system = makeSystem()
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    guard case let .ready(first) = coordinator.plan(.leftHalf) else { Issue.record("no first plan"); return }
    #expect(coordinator.withWindowMotion(.keyboardSnap) { coordinator.perform(first) }.isApplied)
    #expect(motion.inFlight == [first.windowID])
    guard case let .ready(second) = coordinator.plan(.rightHalf) else { Issue.record("no next plan"); return }
    let count = system.frameWriteCounts
    // An app applied a newer frame before the next picture was requested.
    system.windows[0].frame.origin.x += 24
    let result = coordinator.withWindowMotion(.keyboardSnap) { coordinator.perform(second) }
    #expect(!result.isApplied)
    #expect(system.frameWriteCounts == count)
    #expect(motion.records.count == 1)
    #expect(motion.inFlight.isEmpty)
}

// MARK: - The scope

@Test(.macOSTestApplication, arguments: WindowMotionKind.allCases) @MainActor
func aScopedPlacementMovesOnceThroughTheMotionWithItsAction(kind: WindowMotionKind) throws {
    let system = makeSystem(windows: 2)
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let original = frames(system)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 500, y: 0, width: 500, height: 800)),
    ]

    let outcome = coordinator.withWindowMotion(kind) { coordinator.applyPlacements(placements) }

    #expect(outcome == .applied)
    #expect(motion.records.count == 1)
    let record = try #require(motion.records.first)
    #expect(record.request.kind == kind)
    #expect(record.committed)
    #expect(Set(record.request.moves) == Set(placements.map {
        WindowMotionMove(windowID: $0.windowID, from: original[$0.windowID]!, to: $0.frame)
    }))
    // The motion begins before the write and the write is done when commit returns.
    #expect(record.framesBefore == original)
    #expect(record.framesAfter == Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) }))
    // Each window is written once, as without motion.
    #expect(system.frameWriteCounts.values.allSatisfy { $0 == 1 })
}

@Test(.macOSTestApplication) @MainActor
func anUnchangedSequenceLeavesThePreviousMotionAlone() throws {
    let system = MotionEvidenceSystem()
    system.prepareEvidence()
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let moved = system.windows[0].id, peer = system.windows[1]
    let placements = [
        Placement(windowID: moved, frame: .init(x: 0, y: 0, width: 500, height: 800)),
        Placement(windowID: peer.id, frame: peer.frame),
    ]
    func apply() -> WindowMutationOutcome {
        coordinator.withWindowMotion(.adaptiveChange, sequence: .init()) {
            coordinator.applyPlacements(placements)
        }
    }
    try #require(apply().isApplied)
    try #require(motion.inFlight == [moved])
    let reads = system.reads
    #expect(apply().isApplied)
    #expect(motion.inFlight == [moved])
    #expect(motion.records.count == 1)
    #expect(system.reads == reads)
}

@Test(.macOSTestApplication, arguments: ["expected", "instant", "number", "owner", "revision", "membership",
                                         "desktop", "unavailable", "peer", "other display", "stale source"])
@MainActor func aDropCorrectionRequiresTheOriginalWindowOnTheApprovedDisplay(change: String) throws {
    let system = MotionEvidenceSystem()
    system.prepareEvidence()
    let source = system.windows[0].id, peer = system.windows[1].id
    let main = system.availableDisplays[0].id, other = DisplayID(rawValue: "other")
    let bounds = BTRect(x: 1000, y: 0, width: 1000, height: 800)
    system.availableDisplays.append(.init(id: other, frame: bounds, visibleFrame: bounds))
    system.windows[0].frame = .init(x: 500, y: 0, width: 500, height: 800)
    system.windows[1].frame = .init(x: 0, y: 0, width: 550, height: 800)
    system.enforcedMinimumWidths[peer] = 550
    let motion = RecordingWindowMotion(system: system)
    let coordinator = WindowCoordinator(system: system)
    coordinator.motion = motion
    guard case var .started(transaction) = coordinator.beginTransaction(windowIDs: [source, peer]) else {
        Issue.record("Could not start a drop"); return
    }
    // The drag ends over the main display while the centre is still on the other one.
    system.windows[0].frame.origin.x = 800
    system.windows[0].displayID = other
    let start = NativeSpaceID(rawValue: 33), end = NativeSpaceID(rawValue: 31)
    system.proof?.current[other] = start
    system.proof?.membership[source] = [start]
    if change == "instant" { system.proof = nil }
    let sequence = WindowCoordinator.PlacementSequence()
    func plan(_ width: Double) -> [Placement] {
        [.init(windowID: source, frame: .init(x: width, y: 0, width: 1000 - width, height: 800)),
         .init(windowID: peer, frame: .init(x: 0, y: 0, width: width, height: 800))]
    }
    let drop = coordinator.withWindowMotion(.dragSnap, sequence: sequence) {
        coordinator.commit(transaction: &transaction, placements: plan(500),
                           destination: .init(displayID: main, sourceWindowID: source))
    }
    try #require(drop.isApplied)
    try #require(system.windows[0].displayID == main && system.windows[1].frame.size.width == 550)
    let writes = system.frameWriteCounts
    system.proof?.membership[source] = [end]
    switch change {
    case "number": system.proof?.sources[source]?.number += 1
    case "owner": system.proof?.sources[source]?.owner += 1
    case "revision": system.proof?.sources[source]?.revision += 1
    case "membership": system.proof?.membership[source] = [end, start]
    case "desktop": system.proof?.current[main] = start; system.proof?.membership[source] = [start]
    case "unavailable": system.proof = nil
    case "peer": system.proof?.sources[peer]?.revision += 1
    case "other display": system.windows[1].displayID = other
    case "stale source": system.windows[0].displayID = other; system.proof?.membership[source] = [start]
    default: break
    }

    let corrected = coordinator.withWindowMotion(nil, sequence: sequence) {
        coordinator.applyPlacements(plan(550), recordHistory: false)
    }
    let allowed = change == "expected" || change == "instant"
    #expect(corrected.isApplied == allowed)
    #expect(sequence.interrupted == !allowed)
    #expect(motion.records.count == (change == "instant" ? 0 : 1))
    if allowed {
        #expect(system.windows[0].frame == plan(550)[0].frame)
        #expect(system.windows[1].frame == plan(550)[1].frame)
    } else {
        #expect(system.frameWriteCounts == writes)
    }
}

/// A correction that stops before its write has changed nothing. An Instant
/// action keeps its first placement. An action with proof ends.
@Test(.macOSTestApplication, arguments: ["unreadable window", "changed layout"], [false, true]) @MainActor
func aStoppedCorrectionEndsOnlyAnActionWithProof(change: String, withProof: Bool) throws {
    let system = MotionEvidenceSystem()
    system.prepareEvidence()
    if !withProof { system.proof = nil }
    let first = system.windows[0].id, second = system.windows[1].id
    let coordinator = WindowCoordinator(system: system)
    if withProof { coordinator.motion = RecordingWindowMotion(system: system) }
    let sequence = WindowCoordinator.PlacementSequence()
    func plan(_ width: Double) -> [Placement] {
        [.init(windowID: first, frame: .init(x: 0, y: 0, width: width, height: 800)),
         .init(windowID: second, frame: .init(x: width, y: 0, width: 1000 - width, height: 800))]
    }
    try #require(coordinator.withWindowMotion(.adaptiveChange, sequence: sequence) {
        coordinator.applyPlacements(plan(400))
    }.isApplied)
    let writes = system.frameWriteCounts
    if change == "unreadable window" { system.targetedSnapshotsFail = true }

    let corrected = coordinator.withWindowMotion(nil, sequence: sequence) {
        coordinator.applyPlacements(plan(450), recordHistory: false) { change != "changed layout" }
    }

    guard case .failed = corrected else { Issue.record("Expected no correction, got \(corrected)"); return }
    #expect(sequence.interrupted == withProof)
    #expect(system.frameWriteCounts == writes)
    #expect(system.windows.map(\.frame) == plan(400).map(\.frame))
}

// MARK: - Same results as Instant

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func aMotionLeavesFramesHistoryAndWritesExactlyAsInstant(withMotion: Bool) throws {
    func run(_ animate: Bool) -> (frames: [BTRect], writes: [WindowID: Int], restored: [BTRect], known: [WindowID: [BTRect?]]) {
        let system = makeSystem(windows: 2)
        let coordinator = WindowCoordinator(system: system)
        coordinator.motion = RecordingWindowMotion(system: system)
        let placements = [
            Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 400, height: 800)),
            Placement(windowID: system.windows[1].id, frame: BTRect(x: 400, y: 0, width: 600, height: 800)),
        ]
        let apply = { coordinator.applyPlacements(placements) }
        #expect((animate ? coordinator.withWindowMotion(.keyboardSnap, apply) : apply()).isApplied)
        let placed = system.windows.map(\.frame)
        let writes = system.frameWriteCounts
        let known = system.recordedKnownCurrentFrames
        system.focusedWindowID = system.windows[0].id
        if case let .ready(plan) = coordinator.plan(.restore) { _ = coordinator.perform(plan) }
        return (placed, writes, system.windows.map(\.frame), known)
    }
    let instant = run(false)
    let animated = run(withMotion)
    #expect(animated.frames == instant.frames)
    #expect(animated.writes == instant.writes)
    #expect(animated.known == instant.known)
    // Undo history is recorded the same way: Restore returns the first window.
    #expect(animated.restored == instant.restored)
}

// MARK: - Failure and rollback

@Test(.macOSTestApplication, arguments: ["stable", "instant", "missing", "binding", "membership", "peer",
                                         "during rollback"], [false, true])
@MainActor func anOriginalRollbackRetainsTheFirstBinding(change: String, withSequence: Bool) throws {
    let system = MotionEvidenceSystem()
    system.prepareEvidence()
    let first = system.windows[0].id, second = system.windows[1].id
    let original = frames(system)
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let sequence = withSequence ? WindowCoordinator.PlacementSequence() : nil
    if change == "during rollback" { system.partiallyFailedFrameWriteNumbers[second] = [1] }
    else { system.failingWindowID = second }
    if change == "instant" { system.proof = nil }
    system.writeReadbackHandler = { [weak system] written, _, _, _ in
        if written == second, change == "during rollback" { system?.proof = nil }
        guard written == first else { return }
        switch change {
        case "missing": system?.proof = nil
        case "binding": system?.proof?.sources[first]?.revision += 1
        case "membership": system?.proof?.membership[first] = [.init(rawValue: 32)]
        case "peer": system?.proof?.sources[second]?.number += 1
        default: break
        }
    }
    let placements = [
        Placement(windowID: first, frame: BTRect(x: 0, y: 0, width: 400, height: 800)),
        Placement(windowID: second, frame: BTRect(x: 400, y: 0, width: 600, height: 800)),
    ]
    let outcome = coordinator.withWindowMotion(.adaptiveChange, sequence: sequence) {
        coordinator.applyPlacements(placements)
    }
    #expect(motion.inFlight.isEmpty)
    #expect(motion.records.count == (change == "instant" ? 0 : 1))
    if change == "stable" || change == "instant" {
        #expect(system.frameWriteBatches == [[first, second, first]])
        #expect(frames(system) == original)
        #expect(sequence?.interrupted != true)
        guard case .failed = outcome else { Issue.record("Expected a clean rollback"); return }
    } else {
        let expected = change == "during rollback" ? [first, second, second] : [first, second]
        #expect(system.frameWriteBatches == [expected])
        #expect(frames(system)[second] == original[second])
        #expect(frames(system)[first] == placements[0].frame)
        if let sequence { #expect(sequence.interrupted) }
        guard case .degraded = outcome else { Issue.record("Expected to leave the unverified window alone"); return }
    }
}

/// A permitted transfer writes the source onto another display and desktop.
/// A later write fails. Each rollback write must accept the source on its
/// approved display, then on its original one, and still refuse any other
/// change. Exercise a keyboard transfer, a Saved Layout with an explicit
/// display destination and a drop across a display edge.
@Test(.macOSTestApplication, arguments: ["keyboard transfer", "saved layout", "drop"],
      ["stable", "binding", "lost proof", "owner", "peer bundle", "source display", "peer display",
       "unrelated desktop", "desktop switch", "destination switch", "stale return", "rebound peer"])
@MainActor func aRollbackAfterAnApprovedDisplayChangeRestoresEveryFrameOrFailsClosed(path: String, change: String) throws {
    let system = MotionEvidenceSystem()
    system.prepareDisplayEvidence()
    let source = system.windows[0].id, sourcePeer = system.windows[1].id, destinationPeer = system.windows[2].id
    let main = system.availableDisplays[0].id, other = system.availableDisplays[1].id
    let spare = system.availableDisplays[2].id
    let original = frames(system), originalMembership = try #require(system.proof?.membership)
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    // The destination peer makes room, the source crosses, then the
    // source peer tries to close the gap and fails.
    let placements = [
        Placement(windowID: destinationPeer, frame: .init(x: 1000, y: 0, width: 500, height: 800)),
        Placement(windowID: source, frame: .init(x: 1500, y: 0, width: 500, height: 800)),
        Placement(windowID: sourcePeer, frame: .init(x: 0, y: 0, width: 1000, height: 800)),
    ]
    system.failingWindowID = sourcePeer
    system.afterWrite = { [weak system] id, count in
        guard let system else { return }
        if id == source, count == 2, change == "rebound peer" {
            system.proof?.sources[destinationPeer]?.revision += 1
        }
        if id == source, count == 2, change == "stale return" {
            // The rollback write lands on main, but macOS keeps the window
            // on the other display's desktop.
            system.proof?.membership[source] = [NativeSpaceID(rawValue: 33)]
        }
        guard id == source, count == 1 else { return }
        #expect(system.windows[0].displayID == other && system.proof?.membership[source] == [NativeSpaceID(rawValue: 33)])
        switch change {
        case "binding": system.proof?.sources[source]?.revision += 1
        case "lost proof": system.proof = nil
        case "owner": system.windows[0].processIdentifier += 1
        case "peer bundle": system.windows[2].bundleIdentifier = "com.example.Replacement"
        case "destination switch":
            system.proof?.current[other] = NativeSpaceID(rawValue: 36)
            system.proof?.membership[source] = [NativeSpaceID(rawValue: 36)]
            system.proof?.membership[destinationPeer] = [NativeSpaceID(rawValue: 36)]
        case "source display":
            system.windows[0].displayID = spare
            system.proof?.membership[source] = [NativeSpaceID(rawValue: 35)]
        case "peer display":
            system.windows[2].displayID = main
            system.proof?.membership[destinationPeer] = [NativeSpaceID(rawValue: 31)]
        case "unrelated desktop": system.proof?.membership[source] = [NativeSpaceID(rawValue: 36)]
        case "desktop switch": system.proof?.current[main] = NativeSpaceID(rawValue: 36)
        default: break
        }
    }

    let outcome: WindowMutationOutcome
    switch path {
    case "keyboard transfer":
        // As BetterTileModel.performBentoDisplayTransfer commits it.
        guard case var .started(transaction) = coordinator.beginTransaction(windowIDs: Set(original.keys)) else {
            Issue.record("Could not start the transfer"); return
        }
        outcome = coordinator.withWindowMotion(.keyboardSnap) {
            coordinator.commit(transaction: &transaction, placements: placements, recordHistory: false,
                               destination: DropDestination(displayID: other, sourceWindowID: source),
                               isDisplayTransfer: true, revalidateBeforeEachWrite: true, validating: { true })
        }
    case "saved layout":
        // As the Saved Layout apply writes a Bento or Manual desktop.
        outcome = coordinator.withWindowMotion(.savedLayoutApply) {
            coordinator.applyPlacements(placements, recordHistory: false, displayDestinations: [source: other],
                                        rollbackValidating: { true }, revalidateBeforeEachWrite: true,
                                        validating: { true })
        }
    default:
        // The drag leaves the source's centre on main at release over other.
        guard case var .started(transaction) = coordinator.beginTransaction(windowIDs: Set(original.keys)) else {
            Issue.record("Could not start a drop"); return
        }
        system.windows[0].frame.origin.x = 700
        outcome = coordinator.withWindowMotion(.dragSnap, sequence: WindowCoordinator.PlacementSequence()) {
            coordinator.commit(transaction: &transaction, placements: placements, recordHistory: true,
                               destination: DropDestination(displayID: other, sourceWindowID: source))
        }
    }

    #expect(motion.records.count == 1)
    #expect(motion.records.first?.committed == false)
    #expect(motion.inFlight.isEmpty)
    let forward = [destinationPeer, source, sourcePeer]
    switch change {
    case "stable":
        // Check the source on its approved display and the destination
        // peer after the source returned to main.
        guard case .failed = outcome else { Issue.record("Expected a clean rollback, got \(outcome)"); return }
        #expect(system.frameWriteBatches == [forward + [source, destinationPeer]])
        #expect(frames(system) == original)
        #expect(motion.records.first?.framesAfter == original)
        #expect(system.windows.map(\.displayID) == [main, main, other])
        #expect(system.proof?.membership == originalMembership)
    case "stale return", "rebound peer":
        guard case .degraded = outcome else { Issue.record("Expected to stop after the first rollback, got \(outcome)"); return }
        #expect(system.frameWriteBatches == [forward + [source]])
        #expect(frames(system)[source] == original[source])
        #expect(frames(system)[sourcePeer] == original[sourcePeer])
        #expect(frames(system)[destinationPeer] == placements[0].frame)
    default:
        guard case .degraded = outcome else { Issue.record("Expected to leave the changed windows alone, got \(outcome)"); return }
        #expect(system.frameWriteBatches == [forward])
        #expect(frames(system)[source] == placements[1].frame)
        #expect(frames(system)[sourcePeer] == original[sourcePeer])
        #expect(frames(system)[destinationPeer] == placements[0].frame)
    }
}

/// One window crosses to the other display before its size write fails.
@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func aFailedMoveToAnotherDisplayReturnsItsWindow(withProof: Bool) throws {
    let system = MotionEvidenceSystem()
    system.prepareDisplayEvidence()
    if !withProof { system.proof = nil }
    let source = system.windows[0], other = system.availableDisplays[1].id
    let original = frames(system), membership = system.proof?.membership
    let coordinator = WindowCoordinator(system: system)
    if withProof { coordinator.motion = RecordingWindowMotion(system: system) }
    system.landsThenFails = source.id
    system.afterWrite = { [weak system] _, count in
        #expect(system?.windows[0].displayID == (count == 1 ? other : source.displayID))
    }

    let outcome = coordinator.withWindowMotion(.keyboardSnap) {
        coordinator.perform(WindowPlacementPlan(
            windowID: source.id, displayID: source.displayID, sourceFrame: source.frame,
            targetFrame: .init(x: 1000, y: 0, width: 500, height: 800)
        ))
    }

    guard case .failed = outcome else { Issue.record("Expected a clean rollback, got \(outcome)"); return }
    #expect(system.frameWriteCounts[source.id] == 2)
    #expect(frames(system) == original)
    #expect(system.proof?.membership == membership)
}

// MARK: - Paths that never move with motion

@Test(.macOSTestApplication) @MainActor
func liveResizeCancelAndBaselineRestoreNeverMoveWithMotion() throws {
    let system = makeSystem(windows: 2)
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let original = system.windows.map(\.frame)
    let placements = [
        Placement(windowID: system.windows[0].id, frame: BTRect(x: 0, y: 0, width: 650, height: 800)),
        Placement(windowID: system.windows[1].id, frame: BTRect(x: 650, y: 0, width: 350, height: 800)),
    ]

    coordinator.withWindowMotion(.adaptiveChange) {
        let ids = Set(system.windows.map(\.id))
        guard var live = coordinator.beginTransaction(windowIDs: ids).motionTestTransaction else {
            Issue.record("no transaction"); return
        }
        #expect(coordinator.applyLive(transaction: &live, placements: placements).isApplied)
        // Escape during a live gesture restores the baseline instantly.
        #expect(coordinator.cancel(transaction: live).isApplied)
        #expect(system.windows.map(\.frame) == original)
        guard var committed = coordinator.beginTransaction(windowIDs: ids).motionTestTransaction else {
            Issue.record("no transaction"); return
        }
        #expect(coordinator.commit(transaction: &committed, placements: placements).isApplied)
        #expect(coordinator.restoreBaseline(of: committed).isApplied)
    }

    // Only the forward commit moved with motion.
    #expect(motion.records.count == 1)
    #expect(system.windows.map(\.frame) == original)
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func instantFocusAndTabbedRecoveryRetireEarlierPictures(tabbed: Bool) async throws {
    let system = makeSystem(windows: 2)
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let window = system.windows[0]
    let left = BTRect(x: 0, y: 0, width: 500, height: 800)
    let result = coordinator.withWindowMotion(.keyboardSnap) {
        coordinator.applyPlacements([Placement(windowID: window.id, frame: left)])
    }
    try #require(result.isApplied && motion.inFlight == [window.id])
    var destinations: [Placement] = []
    coordinator.willPlaceWindows = { destinations += $0 }
    let outcome: WindowMutationOutcome
    if tabbed {
        outcome = await coordinator.restoreTabbedFrames([window.id: window.frame], required: [window.id],
            on: window.displayID, isCurrent: { true })
    } else {
        let frame = system.availableDisplays[0].visibleFrame
        outcome = coordinator.applyFocusDrop(placement: Placement(windowID: window.id, frame: frame),
            minimizing: [system.windows[1].id], sourceBaselineFrame: left)
    }
    #expect(outcome.isApplied)
    #expect(destinations.map(\.windowID) == [window.id])
    #expect(destinations.first?.frame == system.windows[0].frame)
    #expect(motion.inFlight.isEmpty)
    #expect(motion.records.count == 1)
}

/// Focus mode moves its window with motion. Its peers minimize inside the same
/// commit, so a refused minimize rolls everything back and ends the motion.
@Test(.macOSTestApplication, arguments: ["applied", "minimize fails", "window moves first", "proof lost"]) @MainActor
func aFocusDropMovesItsWindowWithMotionAndKeepsItsTransaction(change: String) throws {
    let system = MotionEvidenceSystem()
    system.prepareDisplayEvidence()
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let window = system.windows[0], peer = system.windows[1]
    let full = system.availableDisplays[0].visibleFrame
    if change == "minimize fails" || change == "proof lost" { system.failingMinimizeWindowID = peer.id }
    if change == "proof lost" { system.afterWrite = { [unowned system] _, count in if count == 1 { system.proof = nil } } }
    if change == "window moves first" { motion.beforeCommit = { system.windows[0].frame.origin.x += 61 } }
    var interruptions = 0
    let outcome = coordinator.withWindowMotion(.keyboardSnap) {
        coordinator.applyFocusDrop(placement: Placement(windowID: window.id, frame: full), minimizing: [peer.id],
                                   sourceBaselineFrame: window.frame, interruptedBeforeWrite: { interruptions += 1 })
    }
    let record = try #require(motion.records.first)
    #expect(motion.records.count == 1)
    #expect(record.request.moves == [WindowMotionMove(windowID: window.id, from: window.frame, to: full)])
    #expect(record.committed == (change == "applied"))
    #expect(motion.inFlight == (change == "applied" ? [window.id] : []))
    #expect(system.windows[1].isMinimized == (change == "applied"))
    #expect(interruptions == (change == "window moves first" ? 1 : 0))
    switch change {
    case "applied":
        #expect(outcome.isApplied)
        #expect(system.windows[0].frame == full)
    case "minimize fails":
        #expect(outcome == .failed(reason: "Simulated minimize failure"))
        #expect(system.windows[0].frame == window.frame)
    case "proof lost":
        // The window's binding is unknown, so no rollback write is safe.
        guard case .degraded = outcome else { Issue.record("\(outcome)"); return }
        #expect(system.frameWriteCounts[window.id] == 1)
    default:
        #expect(!outcome.isApplied)
        #expect(system.frameWriteCounts.isEmpty)
    }
}

/// A drop starts its motion where the pointer released the window. Its
/// Restore step stays the frame from before the drag.
@Test(.macOSTestApplication) @MainActor func aDroppedPlacementMovesFromItsLiveFrameAndRestoresToItsOldOne() throws {
    let system = makeSystem()
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let window = system.windows[0], target = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows[0].frame.origin.x += 140
    let released = system.windows[0].frame
    let plan = WindowPlacementPlan(windowID: window.id, displayID: window.displayID,
                                   sourceFrame: window.frame, targetFrame: target)
    #expect(coordinator.withWindowMotion(.dragSnap) { coordinator.perform(plan, isDrop: true) }.isApplied)
    #expect(motion.records.first?.request.moves.first?.from == released)
    guard case let .ready(restore) = coordinator.plan(.restore, for: window.id) else { Issue.record("No Restore"); return }
    #expect(restore.targetFrame == window.frame)
}

@Test(.macOSTestApplication) @MainActor
func aHiddenTabWriteEndsThePreviousMotionWhenTheSelectedTabAlreadyFits() async throws {
    let system = makeSystem(windows: 2)
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let shown = system.windows[0], hidden = system.windows[1]
    let left = BTRect(x: 0, y: 0, width: 500, height: 800)
    _ = coordinator.withWindowMotion(.keyboardSnap) {
        coordinator.applyPlacements([Placement(windowID: hidden.id, frame: left)])
    }
    try #require(motion.inFlight == [hidden.id])
    var destinations: [Placement] = []
    coordinator.willPlaceWindows = { destinations += $0 }
    let result = await coordinator.applyTabbed(
        placements: [Placement(windowID: shown.id, frame: shown.frame),
                     Placement(windowID: hidden.id, frame: shown.frame)],
        required: [shown.id], selected: [shown.id], previousSelected: [shown.id],
        focus: nil, isCurrent: { true }
    )
    #expect(result.isApplied)
    #expect(system.windows[1].frame == shown.frame)
    #expect(destinations == [Placement(windowID: hidden.id, frame: shown.frame)])
    #expect(motion.inFlight.isEmpty)
    #expect(motion.records.count == 1)
}

// MARK: - Retargeting

// MARK: - Drag snap

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func aDragSnapReleaseMovesWithDragMotionAndACancelledDragDoesNot(cancels: Bool) {
    let system = FakeWindowSystem()
    let coordinator = WindowCoordinator(system: system)
    let motion = RecordingWindowMotion(system: system)
    coordinator.motion = motion
    let controller = DragSnapController(coordinator: coordinator, configuration: BetterTileConfiguration())
    controller.setUsesSharedGestureEvents(true)
    func send(_ kind: GlobalGestureEventKind, x: Double, y: Double, at timestamp: UInt64) {
        controller.handleSharedGestureEvent(GlobalGestureEvent(
            kind: kind, position: BTPoint(x: x, y: y), button: 0, modifiers: [], timestamp: timestamp))
    }

    send(.leftMouseDown, x: 300, y: 220, at: 1)
    system.windows[0].frame.origin.x += 3
    let dropped = system.windows[0].frame
    send(.leftMouseDragged, x: 1, y: 400, at: 2)
    // Escape during the drag cancels it before any placement.
    if cancels { controller.cancel() }
    send(.leftMouseUp, x: 1, y: 400, at: 3)

    if cancels {
        #expect(motion.records.isEmpty)
        #expect(system.windows[0].frame == dropped)
    } else {
        let snapped = BTRect(x: 0, y: 0, width: 500, height: 800)
        #expect(system.windows[0].frame == snapped)
        #expect(motion.records.map(\.request) == [WindowMotionRequest(kind: .dragSnap, moves: [
            WindowMotionMove(windowID: system.windows[0].id, from: dropped, to: snapped),
        ])])
    }
}

