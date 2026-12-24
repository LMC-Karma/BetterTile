@testable import BetterTileMacOS
import AppKit
import BetterTileCore
import BetterTileTestSupport
import CoreVideo
import Synchronization
import Testing

/// Records every shot and draws pictures of the right size.
private final class SceneSource: WindowPictureSource {
    let shots = Mutex<[WindowPictureShot]>([])
    let failures = Mutex<[WindowPictureShot.Moment: WindowPictureFailure]>([:])
    /// The shade of the windows' content. The same shade means the same layout.
    let shade = Mutex<UInt8>(10)
    /// Runs before each picture, with the number of shots so far.
    let onCapture = Mutex<(@Sendable (Int) -> Void)?>(nil)
    let waitsForCancellation: Bool
    let wrongSize: Bool

    init(waitsForCancellation: Bool = false, wrongSize: Bool = false, failure: WindowPictureFailure? = nil) {
        self.waitsForCancellation = waitsForCancellation
        self.wrongSize = wrongSize
        if let failure { failures.withLock { $0[.before] = failure } }
    }

    func capture(_ shot: WindowPictureShot, pixelSize: WindowPictureBudget.PixelSize) async throws(WindowPictureFailure)
        -> (buffer: CVPixelBuffer, frames: [CGWindowID: BTRect]) {
        let count = shots.withLock {
            $0.append(shot)
            return $0.count
        }
        onCapture.withLock { $0 }?(count)
        // The engine's timeout must cancel the capture.
        if waitsForCancellation {
            let clock = ManualClock()
            try? await clock.sleep(until: clock.now + .seconds(1))
            throw .timedOut
        }
        if let failure = failures.withLock({ $0[shot.moment] }) { throw failure }
        let buffer = pictureBuffer(wrongSize ? .init(width: 4, height: 4) : pixelSize)
        fill(buffer, grey: shade.withLock { $0 })
        return (buffer, shot.subjects.mapValues(\.frame))
    }

    var count: Int { shots.withLock(\.count) }
    func count(_ moment: WindowPictureShot.Moment) -> Int { shots.withLock { $0.filter { $0.moment == moment }.count } }
    func last(_ moment: WindowPictureShot.Moment) -> WindowPictureShot? { shots.withLock { $0.last { $0.moment == moment } } }
}

/// Real windows that move only when the engine runs the caller's commit.
@MainActor
private final class FakeWindows {
    var frames: [WindowID: BTRect]
    var moveCount = 0

    init(_ frames: [WindowID: BTRect]) { self.frames = frames }

    func move(to targets: [WindowID: BTRect]) -> () -> Void {
        { [self] in
            moveCount += 1
            frames.merge(targets) { _, new in new }
        }
    }

    var read: SpringMotionEngine.ReadFrames { { [self] ids in frames.filter { ids.contains($0.key) } } }
}

@MainActor
@Suite(.macOSTestApplication, .serialized, .timeLimit(.minutes(1))) struct SpringMotionEngineTests {
    private struct CommitFailed: Error {}

    private let first = WindowID(rawValue: "first")
    private let second = WindowID(rawValue: "second")
    private let display = SpringMotionDisplay(id: 1, frame: BTRect(x: 0, y: 0, width: 800, height: 500),
                                              scale: 2, maximumFramesPerSecond: 120)
    private let left = BTRect(x: 0, y: 25, width: 400, height: 475)
    private let right = BTRect(x: 400, y: 25, width: 400, height: 475)
    private let quarter = BTRect(x: 0, y: 25, width: 400, height: 237.5)
    private let top = BTRect(x: 0, y: 25, width: 800, height: 237.5)
    private let full = BTRect(x: 0, y: 25, width: 800, height: 475)
    private let floating = BTRect(x: 100, y: 90, width: 300, height: 200)
    private let frame = 1.0 / 120

    private func engine(source: SceneSource = .init(), real: FakeWindows? = nil, granted: @escaping @Sendable () -> Bool = { true },
                        reduceMotion: Bool = false, waiting: Duration = .seconds(5), clock: ManualClock? = nil,
                        radius: Double = 16, runsClock: Bool = false, lowPower: Bool = false) -> SpringMotionEngine {
        var environment = SpringMotionEngine.Environment(
            reduceMotion: { reduceMotion }, lowPowerMode: { lowPower },
            displays: { [display] }, mainScreenFrame: { CGRect(x: 0, y: 0, width: 800, height: 500) },
            cornerRadius: radius, runsClock: runsClock, presentsPanels: false, waitingCaptureTimeout: waiting
        )
        environment.layoutPause = .zero
        if let clock { environment.now = { clock.now } }
        let engine = SpringMotionEngine(pictures: WindowPictures(isScreenRecordingGranted: granted, source: source),
                                        environment: environment)
        engine.readFrames = real?.read
        engine.allowsScene = { true }
        return engine
    }

    private func request(_ moves: [(WindowID, BTRect, BTRect)]) -> WindowMotionRequest {
        var request = WindowMotionRequest(kind: .keyboardSnap, moves: moves.map { .init(windowID: $0.0, from: $0.1, to: $0.2) })
        for move in moves { request.sources[move.0] = .init(number: move.0 == first ? 1 : 2, owner: 123, revision: 3) }
        let desktop = NativeSpaceID(rawValue: 42)
        request.evidence = .init(sources: request.sources, current: [DisplayID(rawValue: "main"): desktop],
                                 membership: request.sources.mapValues { _ in [desktop] })
        return request
    }

    /// Runs one placement of windows that move for real.
    private func snap(_ engine: SpringMotionEngine, _ real: FakeWindows, _ moves: [(WindowID, BTRect, BTRect)]) {
        engine.perform(request(moves), commit: real.move(to: Dictionary(uniqueKeysWithValues: moves.map { ($0.0, $0.2) })))
    }

    private func runToEnd(_ engine: SpringMotionEngine, limit: Int = 400) {
        for _ in 0..<limit where engine.isAnimating { engine.tick(elapsed: frame) }
        #expect(!engine.isAnimating)
    }

    // MARK: Layers

    private func root(_ engine: SpringMotionEngine) throws -> CALayer {
        try #require(engine.panelsForTesting.first?.contentView?.layer)
    }

    /// The first window's shell, then the other shells.
    private func shells(_ root: CALayer) -> [CALayer] {
        (root.sublayers ?? []).filter { $0.zPosition > 0 }.sorted { $0.zPosition > $1.zPosition }
    }

    private func shell(_ engine: SpringMotionEngine) throws -> CALayer { try #require(shells(root(engine)).first) }

    private func pictures(_ shell: CALayer) throws -> [CALayer] {
        try #require(shell.sublayers?.first { $0.masksToBounds }?.sublayers)
    }

    /// Every value a property takes in the flight, or its one value.
    private func track(_ layer: CALayer, _ key: String) -> [Any] {
        (layer.animation(forKey: key) as? CAKeyframeAnimation)?.values ?? layer.value(forKey: key).map { [$0] } ?? []
    }

    private func sizes(_ layer: CALayer, count: Int) -> [CGSize] {
        let sizes = track(layer, "bounds").compactMap { ($0 as? NSValue)?.rectValue.size }
        return sizes.count == 1 ? Array(repeating: sizes[0], count: count) : sizes
    }

    private func positions(_ layer: CALayer, count: Int) -> [CGPoint] {
        let points = track(layer, "position").compactMap { ($0 as? NSValue)?.pointValue }
        return points.count == 1 ? Array(repeating: points[0], count: count) : points
    }

    private func frames(_ shell: CALayer, count: Int) -> [CGRect] {
        zip(positions(shell, count: count), sizes(shell, count: count)).map { CGRect(origin: $0, size: $1) }
    }

    // MARK: Placement

    @Test(arguments: ["reduce motion", "no grant", "no reader", "not allowed", "missing proof", "changed proof", "not current",
                      "same number", "off display", "no change",
                      "failed", "wrong size", "revoked during capture", "disallowed during capture"])
    func aPlacementWithoutAMotionStillRunsExactlyOnce(_ event: String) {
        let real = FakeWindows([first: floating, second: right])
        let source = SceneSource(wrongSize: event == "wrong size", failure: event == "failed" ? .captureFailed : nil)
        let granted: @Sendable () -> Bool = {
            event != "no grant" && (event != "revoked during capture" || source.count == 0)
        }
        let engine = engine(source: source, real: event == "no reader" ? nil : real, granted: granted,
                            reduceMotion: event == "reduce motion")
        engine.allowsScene = { event != "not allowed" && (event != "disallowed during capture" || source.count == 0) }
        var target = left
        if event == "off display" { target.origin.x = -10 }
        if event == "no change" { target = floating }
        var moves = [(first, floating, target)]
        if event == "same number" { moves.append((second, right, floating)) }
        var request = request(moves)
        if event == "missing proof" { request.evidence = nil }
        if event == "changed proof" { request.evidence?.sources[first]?.revision += 1 }
        if event == "not current" { request.evidence?.current = [:] }
        if event == "same number" {
            request.sources[second]?.number = 1
            request.evidence?.sources[second]?.number = 1
        }
        engine.perform(request, commit: real.move(to: [first: target]))
        let captured = ["failed", "wrong size", "revoked during capture", "disallowed during capture"].contains(event)
        #expect(source.count == (captured ? 1 : 0))
        #expect(real.moveCount == 1 && real.frames[first] == target)
        #expect(!engine.isAnimating && engine.panelsForTesting.isEmpty)
    }

    @Test func aFailedCommitEndsTheMotionAndIsRethrown() throws {
        let engine = engine(real: FakeWindows([first: floating]))
        var layers: [CALayer] = []
        #expect(throws: CommitFailed.self) {
            try engine.perform(request([(first, floating, left)])) {
                layers = try root(engine).sublayers ?? []
                throw CommitFailed()
            }
        }
        #expect(!layers.isEmpty && layers.allSatisfy { $0.superlayer == nil && $0.contents == nil })
        #expect(!engine.isAnimating && engine.panelsForTesting.isEmpty)
    }

    @Test func aPlacementCommitsInstantlyWhenThePictureIsLate() {
        let real = FakeWindows([first: floating])
        let engine = engine(source: .init(waitsForCancellation: true), real: real, waiting: .milliseconds(20))
        let clock = ContinuousClock() // real-time: measure how long the synchronous capture blocks the caller
        #expect(clock.measure { snap(engine, real, [(first, floating, left)]) } < .seconds(1))
        #expect(real.moveCount == 1)
        #expect(!engine.isAnimating && engine.panelsForTesting.isEmpty)
    }

    @Test(arguments: [false, true])
    func repeatedPlacementsBackOffAfterATimedOutPicture(lateSuccess: Bool) {
        let real = FakeWindows([first: floating])
        let clock = ManualClock()
        let source = SceneSource(failure: lateSuccess ? nil : .timedOut)
        source.onCapture.withLock { $0 = { _ in if lateSuccess { clock.advance(by: .seconds(6)) } } }
        let engine = engine(source: source, real: real, clock: clock)
        for _ in 0..<4 { snap(engine, real, [(first, floating, left)]) }
        #expect(real.moveCount == 4 && !engine.isAnimating)
        #expect(source.count == 1)
        clock.advance(by: .milliseconds(500))
        snap(engine, real, [(first, left, right)])
        #expect(real.moveCount == 5 && source.count == 2)
    }

    // MARK: Pictures

    /// The owner's complaint: a snap stretched the picture of the window.
    @Test(arguments: ["quarter to half", "quarter to top half", "half to maximize", "maximize to quarter", "move"])
    func aPictureIsNeverScaled(_ change: String) throws {
        let (from, to) = switch change {
        case "quarter to half": (quarter, left)
        case "quarter to top half": (quarter, top)
        case "half to maximize": (left, full)
        case "maximize to quarter": (full, quarter)
        default: (left, right)
        }
        let real = FakeWindows([first: from])
        let engine = engine(real: real)
        defer { engine.finish() }
        snap(engine, real, [(first, from, to)])
        let shell = try shell(engine)
        let picture = try #require(pictures(shell).first)
        let region = try #require(engine.overlayForTesting?.region)
        #expect(picture.contentsRect == SpringMotionOverlay.contentsRect(SpringMotionCover.unitRect(of: from, in: region)))
        #expect(picture.contentsScale == 2)
        #expect(picture.position == .zero && picture.anchorPoint == .zero && shell.anchorPoint == .zero)
        // Only one device pixel in each direction can grow.
        #expect(abs(picture.contentsCenter.width * from.size.width * 2 - 1) < 0.001)
        #expect(abs(picture.contentsCenter.height * from.size.height * 2 - 1) < 0.001)
        #expect(picture.contentsCenter.minX > 0.5 && picture.contentsCenter.minY > 0.5)
        let count = max(track(shell, "position").count, track(shell, "bounds").count)
        #expect(count > 20)
        for (shellSize, pictureSize) in zip(sizes(shell, count: count), sizes(picture, count: count)) {
            let expected = CGSize(width: max(from.size.width, shellSize.width), height: max(from.size.height, shellSize.height))
            #expect(pictureSize == expected)
        }
    }

    /// The still hides the destination. The rest of the source is live.
    @Test func theStillCoversTheDestinationAndNotTheDepartingWindow() throws {
        let from = BTRect(x: 105, y: 86, width: 100, height: 150), to = BTRect(x: 305, y: 123, width: 200, height: 185)
        let source = SceneSource(), real = FakeWindows([first: from])
        let engine = engine(source: source, real: real)
        var request = request([(first, from, to)])
        // A stationary peer takes part in the validation but never moves.
        request.evidence?.sources[second] = .init(number: 2, owner: 234, revision: 1)
        request.evidence?.membership[second] = [NativeSpaceID(rawValue: 42)]
        engine.perform(request, commit: real.move(to: [first: to]))
        let shot = try #require(source.last(.before))
        let region = try #require(SpringMotionCover.region(for: [from, to], on: display.frame))
        #expect(shot.region == region && shot.display == 1 && shot.displayFrame == display.frame && shot.scale == 2)
        #expect(shot.subjects == [1: .init(process: 123, frame: from)] && shot.overlay == nil)
        let root = try root(engine)
        let still = (root.sublayers ?? []).filter { $0.zPosition < 0 }
        let moving = try #require(shells(root).first)
        let shared = try #require(pictures(moving).first?.contents as? IOSurface)
        #expect(!still.isEmpty && still.allSatisfy { $0.contents as? IOSurface === shared && $0.animationKeys() == nil })
        #expect(!still.contains { $0.frame.intersects(SpringMotionOverlay.local(from, in: region)) })
        let destination = SpringMotionOverlay.local(to, in: region)
        #expect(still.reduce(0) { $0 + $1.frame.intersection(destination).area } == destination.area)
        engine.finish()
        #expect(moving.superlayer == nil && still.allSatisfy { $0.contents == nil && $0.superlayer == nil })
        #expect(engine.panelsForTesting.isEmpty)
    }

    // MARK: New content

    @Test func newContentCoversTheOldPictureAtItsNaturalSize() async throws {
        let source = SceneSource(), real = FakeWindows([first: quarter])
        let engine = engine(source: source, real: real)
        engine.perform(request([(first, quarter, left)])) {
            real.move(to: [first: left])()
            source.shade.withLock { $0 = 200 }
        }
        #expect(source.count(.after) == 0, "The placement never waits for the new content")
        await engine.waitForPicturesForTesting()
        let shot = try #require(source.last(.after))
        #expect(source.count(.after) == 1)
        #expect(shot.region == left && shot.subjects == [1: .init(process: 123, frame: left)])
        let shell = try shell(engine)
        let layers = try pictures(shell)
        try #require(layers.count == 2)
        // The old picture stays opaque below, so the blend never dips.
        #expect(layers[0].opacity == 1 && layers[0].animation(forKey: "opacity") == nil)
        #expect(layers[1].opacity == 1)
        let fade = try #require(layers[1].animation(forKey: "opacity") as? CABasicAnimation)
        #expect(fade.fromValue as? Int == 0 && fade.duration == SpringMotionOverlay.revealTime)
        #expect(layers[1].contentsRect == CGRect(x: 0, y: 0, width: 1, height: 1) && layers[1].position == .zero)
        #expect(sizes(layers[1], count: 1).allSatisfy { $0 == CGSize(width: 400, height: 475) })
        runToEnd(engine)
        #expect(layers.allSatisfy { $0.contents == nil && $0.superlayer == nil })
        #expect(source.count == 2 && real.moveCount == 1)
    }

    @Test(arguments: [WindowPictureFailure.contentMissing, .overBudget, .noScreenRecordingAccess])
    func aFailedSecondPictureLeavesTheFirst(_ failure: WindowPictureFailure) async throws {
        let source = SceneSource(), real = FakeWindows([first: quarter])
        source.failures.withLock { $0[.after] = failure }
        let engine = engine(source: source, real: real)
        snap(engine, real, [(first, quarter, left)])
        await engine.waitForPicturesForTesting()
        #expect(source.count(.after) == (failure == .contentMissing ? SpringMotionEngine.newContentAttempts : 1))
        // A revoked grant removes the pictures at once.
        #expect(engine.isAnimating == (failure != .noScreenRecordingAccess))
        if engine.isAnimating { #expect(try pictures(shell(engine)).count == 1) }
        runToEnd(engine)
        #expect(real.moveCount == 1)
    }

    // MARK: Windows that cross

    // MARK: New targets

    @Test func aNewTargetInTheSameAreaTurnsThePicturesWithoutWaiting() async throws {
        let source = SceneSource(), real = FakeWindows([first: left])
        let engine = engine(source: source, real: real)
        snap(engine, real, [(first, left, full)])
        let panel = engine.panelsForTesting.first
        for _ in 0..<6 { engine.tick(elapsed: frame) }
        let drawn = try #require(engine.framesForTesting.first?.frame)
        snap(engine, real, [(first, full, top)])
        #expect(source.count(.before) == 1 && real.moveCount == 2)
        #expect(engine.panelsForTesting.first === panel)
        #expect(engine.framesForTesting.first?.frame == drawn)
        let shell = try shell(engine)
        #expect(frames(shell, count: 1).first.map { Double($0.width) } == (drawn.size.width * 2).rounded() / 2)
        source.shade.withLock { $0 = 200 }
        await engine.waitForPicturesForTesting()
        #expect(source.last(.after)?.subjects == [1: .init(process: 123, frame: top)])
        runToEnd(engine)
        #expect(real.frames[first] == top)
    }

    @Test func aPlacementForOtherWindowsEndsTheRunningMotion() {
        let real = FakeWindows([first: floating, second: right])
        let engine = engine(real: real)
        snap(engine, real, [(first, floating, left)])
        engine.tick(elapsed: frame)
        snap(engine, real, [(second, right, floating)])
        #expect(real.moveCount == 2)
        #expect(engine.framesForTesting.map(\.id) == [second])
        runToEnd(engine)
    }

    // MARK: Corrections

    @MainActor private final class Access: ScreenCaptureAccessReading {
        var isGranted = true
    }

    @Test(arguments: ["timeout", "revoked", "lost", "peer", "space", "retry",
                      "dispatch", "after first", "missing", "verified", "verified timeout", "verified revoked",
                      "unproven"])
    func aCorrectionKeepsTheFirstPlacementProofWithoutAPicture(_ change: String) throws {
        let system = MotionEvidenceSystem()
        system.prepareEvidence()
        let unproven = change == "unproven"
        if unproven { system.proof = nil }
        let original = system.proof
        let mover = system.windows[0], peer = system.windows[1]
        system.enforcedMinimumWidths[mover.id] = 600
        let timeout = change == "timeout" || change == "verified timeout"
        let source = SceneSource(failure: timeout ? .timedOut : nil)
        let screen = SpringMotionDisplay(id: 1, frame: BTRect(x: 0, y: 0, width: 2560, height: 1440), scale: 1, maximumFramesPerSecond: 60)
        let engine = SpringMotionEngine(
            pictures: WindowPictures(isScreenRecordingGranted: { true }, source: source),
            environment: .init(reduceMotion: { false }, lowPowerMode: { false }, displays: { [screen] },
                               mainScreenFrame: { CGRect(x: 0, y: 0, width: 2560, height: 1440) },
                               runsClock: false, presentsPanels: false, waitingCaptureTimeout: .seconds(5))
        )
        engine.readFrames = FakeWindows([mover.id: mover.frame, peer.id: peer.frame]).read
        engine.allowsScene = { true }
        defer { engine.finish() }
        let access = Access()
        let coordinator = WindowCoordinator(system: system)
        coordinator.motion = WindowMotionRouter(mode: { .spring }, access: access, reducesMotion: { false },
                                                 identityChecksEnabled: { true }, spring: engine)
        func plan(_ width: Double) -> [Placement] {
            [.init(windowID: mover.id, frame: .init(x: 0, y: 25, width: width, height: 700)),
             .init(windowID: peer.id, frame: peer.frame)]
        }
        let sequence = WindowCoordinator.PlacementSequence()
        let applied = coordinator.withWindowMotion(.repairLayout, sequence: sequence) {
            coordinator.applyPlacements(plan(450))
        }
        try #require(applied.isApplied)
        try #require(system.windows[0].frame.size.width == 600)
        try #require(engine.isAnimating == (!timeout && !unproven))
        let counts = system.frameWriteCounts
        try #require(counts[mover.id] == 1)
        if ["revoked", "verified revoked", "lost", "peer", "space"].contains(change) {
            access.isGranted = false
        }
        switch change {
        case "lost": system.proof = nil
        case "peer": system.proof?.sources[peer.id]?.revision += 1
        case "space": system.proof?.membership[mover.id] = []
        case "after first": system.loseProofOnWrite = true
        case "missing": system.windows.removeLast()
        case "dispatch", "verified", "verified timeout", "verified revoked": break
        default: system.proof?.sources[mover.id]?.revision += 1
        }
        let preflights = system.preparedFrameWriteIDs.count
        func correct() -> WindowMutationOutcome {
            coordinator.withWindowMotion(nil, sequence: sequence) {
                coordinator.applyPlacements(plan(620), recordHistory: false, validating: {
                    if change == "dispatch", system.preparedFrameWriteIDs.count > preflights {
                        // Reading current ownership discovers a changed binding.
                        system.proof = nil
                    }
                    return true
                })
            }
        }
        let safe = unproven || change.hasPrefix("verified")
        let outcome = correct()
        #expect(outcome.isApplied == safe)
        #expect(sequence.interrupted == !safe)
        if change == "retry" || change == "missing" {
            if change == "missing" { system.windows.append(peer) }
            system.proof = original
            #expect(!correct().isApplied, "Repair cannot replan after losing the first binding")
        }
        if safe {
            #expect(system.windows[0].frame.size.width == 620)
        } else if change == "after first" {
            guard case .degraded = outcome else {
                Issue.record("Losing proof mid-correction must leave the partial layout for Repair Layout.")
                return
            }
            let writes: Int = system.frameWriteCounts.values.reduce(0, +)
            let writesBefore: Int = counts.values.reduce(0, +)
            #expect(writes == writesBefore + 1)
            #expect(!engine.isAnimating)
        } else {
            #expect(system.frameWriteCounts == counts)
            #expect(!engine.isAnimating)
        }
        #expect(source.count(.before) == (unproven ? 0 : 1))
    }

    @Test(arguments: ["clamp", "changedBinding", "lostProof", "newPeer", "out of bounds", "revoked", "failed"])
    func measuredCorrectionsNeverWaitForAnotherPicture(_ event: String) throws {
        let real = FakeWindows([first: quarter])
        let source = SceneSource()
        let engine = engine(source: source, real: real)
        defer { engine.finish() }
        let request = request([(first, quarter, left)])
        let refused = BTRect(x: 0, y: 25, width: 420, height: 475)
        let corrected = BTRect(x: 0, y: 25, width: event == "out of bounds" ? 700 : 430, height: 475)
        engine.perform(request, commit: real.move(to: [first: refused]))
        let panel = engine.panelsForTesting.first
        var evidence = request.evidence
        if event == "changedBinding" { evidence?.sources[first]?.revision += 1 }
        if event == "lostProof" { evidence = nil }
        if event == "revoked" { engine.allowsScene = { false } }
        var moves = [WindowMotionMove(windowID: first, from: refused, to: corrected)]
        if event == "newPeer" { moves.append(.init(windowID: second, from: floating, to: right)) }
        let stale = event == "changedBinding" || event == "lostProof"
        do {
            try engine.correct(WindowMotionCorrection(moves: moves, evidence: evidence)) {
                if event == "failed" { throw CommitFailed() }
                real.move(to: [first: corrected])()
            }
            #expect(!stale && event != "failed")
        } catch is MotionInterrupted {
            #expect(stale)
        } catch is CommitFailed {
            #expect(event == "failed")
        }
        #expect(source.count(.before) == 1)
        #expect(real.moveCount == (stale || event == "failed" ? 1 : 2))
        #expect(engine.isAnimating == (event == "clamp"))
        if event == "clamp" {
            #expect(engine.panelsForTesting.first === panel)
            let shell = try shell(engine)
            #expect(Double(shell.bounds.width) == corrected.size.width)
            runToEnd(engine)
            #expect(real.frames[first] == corrected)
        }
        #expect(engine.panelsForTesting.isEmpty)
    }

    // MARK: Landing

    @Test func theOverlayWaitsForAWindowThatHasNotLanded() {
        let real = FakeWindows([first: floating])
        let engine = engine(real: real)
        engine.perform(request([(first, floating, left)])) {}
        var width = 300.0
        for _ in 0..<60 {
            // The real window still changes, so it has not stopped short.
            width += 1
            real.frames[first]?.size.width = width
            engine.tick(elapsed: frame)
        }
        #expect(engine.isAnimating)
        real.frames[first] = left
        engine.tick(elapsed: frame)
        #expect(!engine.isAnimating && engine.panelsForTesting.isEmpty)
    }

    @Test(arguments: ["landed", "retargeted", "interrupted", "closed", "refused", "instant"])
    func landingWorkIsVisualAndOnlyForTheOriginalSuccessfulFlight(_ event: String) {
        let real = FakeWindows([first: floating])
        let engine = engine(real: real)
        snap(engine, real, [(first, floating, left)])
        var shown = false
        let deferred = engine.highlight(first, number: 1, owner: 123) { confirmsFocus in
            shown = true
            #expect(confirmsFocus)
            #expect(!engine.isAnimating && engine.panelsForTesting.isEmpty)
        }
        #expect(deferred == .moving)
        #expect(engine.highlight(second, number: 1, owner: 123) { _ in Issue.record("Unrelated window") } == .stationary)
        #expect(!shown)
        switch event {
        case "interrupted": engine.finish()
        case "closed": real.frames[first] = nil
        case "refused": real.frames[first] = floating
        case "retargeted": snap(engine, real, [(first, left, quarter)])
        case "instant":
            WindowMotionRouter(mode: { .instant }, spring: engine).perform(request([(first, floating, left)])) {}
            #expect(!engine.isAnimating)
        default: break
        }
        runToEnd(engine)
        #expect(shown == (event == "landed" || event == "retargeted"))
        #expect(!engine.isAnimating && engine.panelsForTesting.isEmpty)
        #expect(real.moveCount == (event == "retargeted" ? 2 : 1))
    }

    private static func local(_ rect: BTRect, in region: BTRect) -> CGRect {
        CGRect(x: rect.minX - region.minX, y: rect.minY - region.minY, width: rect.size.width, height: rect.size.height)
    }

    /// The clock, the soft hand-over and the release of every picture.
    @Test func aRealFlightLandsAndFreesEverything() async throws {
        let real = FakeWindows([first: floating])
        let engine = engine(real: real, runsClock: true)
        snap(engine, real, [(first, floating, left)])
        let panel = try #require(engine.panelsForTesting.first)
        let picture = try #require(pictures(shell(engine)).first)
        let clock = ContinuousClock() // real-time: the engine's own clock drives this flight
        let start = clock.now
        while panel.contentView != nil, clock.now < start + .seconds(5) {
            if !engine.isAnimating { #expect(real.moveCount == 1) }
            try await clock.sleep(for: .milliseconds(5)) // real-time: poll for the end of the flight
        }
        #expect(clock.now - start > .milliseconds(200))
        #expect(!engine.isAnimating && panel.contentView == nil && picture.contents == nil)
    }

}

private extension CGRect {
    var area: Double { isNull ? 0 : width * height }
}
