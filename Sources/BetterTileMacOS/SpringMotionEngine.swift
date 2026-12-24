import AppKit
import BetterTileCore
import os
import QuartzCore

/// Moves windows with a spring drawn from their pictures.
///
/// One still supplies the background and the window crops. The engine shows
/// them on an overlay at the current frames and moves each real window once
/// through the caller's closure. Core Animation flies the pictures to their
/// targets. A window that changes size keeps its picture at natural scale
/// while the engine takes a still of the new content behind the overlay and
/// fades it in. The overlay lifts when each window has landed, or at a
/// timeout. That frees the panel, layers and pictures. Between motions the
/// engine holds no pixels.
///
/// Without Screen Recording, with Reduce Motion, or when the first picture
/// fails, it runs the move at once.
@MainActor
public final class SpringMotionEngine: WindowMotion {
    /// Returns the real frames of the given windows. A closed window is absent.
    public typealias ReadFrames = @MainActor ([WindowID]) -> [WindowID: BTRect]

    public struct Environment {
        public var reduceMotion: @MainActor () -> Bool
        public var lowPowerMode: @MainActor () -> Bool
        public var displays: @MainActor () -> [SpringMotionDisplay]
        public var mainScreenFrame: @MainActor () -> CGRect
        /// The corner radius of the picture, shadow and focus edge.
        public var cornerRadius: Double
        /// False in tests: time comes from `tick(elapsed:)` instead of the clock.
        public var runsClock: Bool
        /// False in tests: the panels are built but never put on screen.
        public var presentsPanels: Bool
        /// The longest wait for the first picture, which blocks the main
        /// thread until the real windows move. The first capture after a rest
        /// takes up to 120 ms, about twice as long as the next ones.
        public var waitingCaptureTimeout: Duration
        var now: @MainActor () -> ContinuousClock.Instant = { .now }
        /// The wait between two pictures of a window that has not drawn yet.
        var layoutPause = Duration.milliseconds(16)
        public var timing: SpringMotionSession.Timing

        public init(
            reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
            lowPowerMode: @escaping @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
            displays: @escaping @MainActor () -> [SpringMotionDisplay] = { SpringMotionDisplay.current() },
            mainScreenFrame: @escaping @MainActor () -> CGRect = { NSScreen.screens.first?.frame ?? .zero },
            cornerRadius: Double = WindowCorners.radius,
            runsClock: Bool = true,
            presentsPanels: Bool = true,
            waitingCaptureTimeout: Duration = .milliseconds(150),
            timing: SpringMotionSession.Timing = .init()
        ) {
            self.reduceMotion = reduceMotion
            self.lowPowerMode = lowPowerMode
            self.displays = displays
            self.mainScreenFrame = mainScreenFrame
            self.cornerRadius = cornerRadius
            self.runsClock = runsClock
            self.presentsPanels = presentsPanels
            self.waitingCaptureTimeout = waitingCaptureTimeout
            self.timing = timing
        }
    }

    /// One motion, from its first picture until it lands.
    private final class Flight {
        var session: SpringMotionSession
        let sources: [WindowID: WindowMotionSource]
        let evidence: WindowMotionEvidence
        let displays: [SpringMotionDisplay]
        let overlay: SpringMotionOverlay
        /// The newest picture that shows each window's content.
        var contents: [WindowID: WindowPicture]
        var landing: (id: WindowID, play: @MainActor (_ confirmsFocus: Bool) -> Void)?
        /// When the session's time was last brought up to date.
        var updated: ContinuousClock.Instant
        var clock: Task<Void, Never>?
        var newContent: Task<Void, Never>?
        var background: Task<Void, Never>?

        init(session: SpringMotionSession, sources: [WindowID: WindowMotionSource], evidence: WindowMotionEvidence,
             displays: [SpringMotionDisplay], overlay: SpringMotionOverlay, picture: WindowPicture,
             updated: ContinuousClock.Instant) {
            self.session = session
            self.sources = sources
            self.evidence = evidence
            self.displays = displays
            self.overlay = overlay
            self.updated = updated
            contents = sources.mapValues { _ in picture }
        }

        func stop() {
            for task in [clock, newContent, background] { task?.cancel() }
        }
    }

    static let signposter = OSSignposter(subsystem: "com.lmckarma.BetterTile", category: "Motion")
    /// Landing reads go through Accessibility, so they run at most this often.
    static let landingReadInterval = Duration.nanoseconds(16_666_667)
    /// An application that has not drawn its new layout by the last attempt
    /// keeps the old picture until the motion lifts.
    static let newContentAttempts = 5

    private let pictures: WindowPictures
    private let environment: Environment
    private var nextCapture: ContinuousClock.Instant?
    private var flight: Flight?
    /// The panel of the last motion. It fades to the real windows, or stays
    /// until the next panel can be seen.
    private var lifting: SpringMotionOverlay?

    /// Needed by `perform`; without it every placement moves instantly.
    public var readFrames: ReadFrames?
    /// The application must authorize the picture for this Mac.
    var allowsScene: @MainActor () -> Bool = { false }
    /// The steady focus border and the dimming that a picture has to match.
    public weak var focusEffects: (any GlideFocusEffects)?
    /// The color of the halo on a moving picture.
    public var haloColor = FocusEffectColor.blue
    /// The halo on the real window. The first picture takes it over.
    public weak var halo: FocusHaloController?

    public convenience init() { self.init(pictures: WindowPictures()) }

    init(pictures: WindowPictures, environment: Environment = Environment()) {
        self.pictures = pictures
        self.environment = environment
    }

    public var isAnimating: Bool { flight != nil }

    public func connect(to system: AccessibilityWindowSystem, allowsScene: @escaping @MainActor () -> Bool) {
        self.allowsScene = allowsScene
        readFrames = { [weak system] ids in
            guard let system, let current = try? system.windowSnapshots(ids: Set(ids)) else { return [:] }
            return Dictionary(current.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// Looks up the displays ahead of the next motion. It reads no pixels
    /// and keeps nothing about any window.
    public func prepare() {
        guard allowsScene(), !isAnimating, !environment.reduceMotion() else { return }
        let pictures = pictures
        Task { await pictures.prepare() }
    }

    // MARK: - Placements

    /// Animates one placement around its single real write.
    ///
    /// `commit` writes every real frame. It runs exactly once, on the main
    /// actor, before this returns, and nothing runs the run loop before it.
    /// The engine waits for the first picture (at most
    /// `waitingCaptureTimeout`), puts it on screen, then commits. When the
    /// windows are already in flight inside the same area, it commits at once
    /// and the pictures turn toward the new frames. When `commit` throws, the
    /// motion ends at once and the error is rethrown.
    public func perform(_ request: WindowMotionRequest, commit: () throws -> Void) rethrows {
        let start = environment.now()
        if let nextCapture, start < nextCapture {
            MotionTrace.mark("CaptureCooldown")
            finishKeepingHalo()
            return try commit()
        }
        nextCapture = nil
        let moves = request.moves.filter { !$0.from.approximatelyEquals($0.to, tolerance: 0.5) }
        let ids = moves.map(\.windowID)
        let sources = request.sources.filter { ids.contains($0.key) }
        let displays = environment.displays()
        guard !moves.isEmpty, Set(ids).count == ids.count, !environment.reduceMotion(), readFrames != nil,
              sources.count == ids.count, !sources.values.contains(where: { $0.number == 0 }),
              Set(sources.values.map(\.number)).count == ids.count,
              let screen = SpringMotionDisplay.display(for: moves[0].from, in: displays),
              moves.allSatisfy({
                  SpringMotionCover.contains(screen.frame, $0.from) && SpringMotionCover.contains(screen.frame, $0.to)
              }) else {
            MotionTrace.mark("IneligibleMotionDisplayOrBinding")
            finishKeepingHalo()
            return try commit()
        }
        // Evidence also covers unchanged neighbours. Only the moving windows
        // supply crops, and all must be on one current desktop.
        guard allowsScene(), let evidence = request.evidence,
              let space = evidence.membership[ids[0]]?.first, evidence.current.values.contains(space),
              ids.allSatisfy({ sources[$0] == evidence.sources[$0] && evidence.membership[$0] == [space] }) else {
            finishKeepingHalo()
            return try commit()
        }

        if let flight, turn(flight, toward: moves, sources: sources, evidence: evidence, displays: displays) {
            do {
                try commit()
            } catch {
                finish()
                throw error
            }
            if self.flight === flight { showNewContent(of: flight) }
            return
        }
        // Another area needs another picture. The old motion keeps flying
        // meanwhile. The new one continues from its places and speeds. An
        // older panel that still covers for the current one stays too.
        if flight == nil {
            lifting.map(free)
            lifting = nil
        }
        guard let region = SpringMotionCover.region(for: moves.flatMap { [$0.from, $0.to] }, on: screen.frame),
              let picture = firstPicture(of: moves, sources: sources, region: region, screen: screen, since: start),
              allowsScene(), !environment.reduceMotion(), environment.displays() == displays else {
            finishKeepingHalo()
            return try commit()
        }

        let flight = open(picture, moves: moves, sources: sources, evidence: evidence, displays: displays, screen: screen)
        MotionTrace.mark("PicturePresented")
        let paths = moves.map { (from: $0.from, to: $0.to) }
        if SpringMotionCover.exposesNeighbour(paths) { showBackground(of: flight) }
        // A place that no window goes to shows the real window until the
        // write. Wait for the write only then.
        let waits = SpringMotionCover.uncoversDesktop(paths)
        if !waits { fly(flight) }
        CATransaction.flush()
        do {
            try commit()
        } catch {
            finish()
            throw error
        }
        guard self.flight === flight else { return }
        if waits {
            fly(flight)
            CATransaction.flush()
        }
        showNewContent(of: flight)
    }

    /// A measured correction turns the pictures. It never waits for one.
    public func correct(_ correction: WindowMotionCorrection, commit: () throws -> Void) throws {
        guard let flight else { return try commit() }
        // The first write can legitimately change the measured frame. It
        // cannot change the exact binding or Space of any participant.
        guard correction.evidence == flight.evidence else {
            finish()
            throw MotionInterrupted()
        }
        let covered = Set(flight.session.windowIDs)
        let relevant = correction.moves.filter { covered.contains($0.windowID) }
        guard allowsScene(), !environment.reduceMotion(), pictures.isAvailable,
              environment.displays() == flight.displays,
              Set(relevant.map(\.windowID)) == covered,
              correction.moves.allSatisfy({ covered.contains($0.windowID) || $0.from.approximatelyEquals($0.to, tolerance: 0.5) }),
              retarget(flight, to: relevant) else {
            finishKeepingHalo()
            return try commit()
        }
        CATransaction.flush()
        do {
            try commit()
        } catch {
            finish()
            throw error
        }
        if self.flight === flight { showNewContent(of: flight) }
    }

    /// Sends the windows of the running motion to new frames. A new capture
    /// checks its own grant. An existing picture must also respect a revoked one.
    private func turn(_ flight: Flight, toward moves: [WindowMotionMove], sources: [WindowID: WindowMotionSource],
                      evidence: WindowMotionEvidence, displays: [SpringMotionDisplay]) -> Bool {
        guard pictures.isAvailable, flight.displays == displays, flight.sources == sources, flight.evidence == evidence,
              moves.allSatisfy({ flight.session.targets[$0.windowID]?.approximatelyEquals($0.from, tolerance: 1) == true }),
              retarget(flight, to: moves) else { return false }
        MotionTrace.mark("RetargetPicture")
        // The halo stays on the picture. The next action can restart its fade.
        CATransaction.flush()
        return true
    }

    /// The overlay hides every place inside its area, so any target there works.
    private func retarget(_ flight: Flight, to moves: [WindowMotionMove]) -> Bool {
        catchUp(flight)
        guard moves.allSatisfy({ SpringMotionCover.contains(flight.overlay.region, $0.to) }),
              flight.session.retarget(Dictionary(moves.map { ($0.windowID, $0.to) }, uniquingKeysWith: { _, last in last }))
        else { return false }
        fly(flight)
        return true
    }

    // MARK: - First picture

    private func firstPicture(of moves: [WindowMotionMove], sources: [WindowID: WindowMotionSource], region: BTRect,
                              screen: SpringMotionDisplay, since start: ContinuousClock.Instant) -> WindowPicture? {
        let remaining = environment.waitingCaptureTimeout - start.duration(to: environment.now())
        guard remaining > .zero else {
            MotionTrace.mark("PreparationExpired")
            return nil
        }
        MotionTrace.mark("PreparePictures")
        let shot = WindowPictureShot(
            display: screen.id, displayFrame: screen.frame, region: region, scale: screen.scale,
            subjects: Self.subjects(moves.map { ($0.windowID, $0.from) }, sources: sources), overlay: flight?.overlay.number
        )
        let span = Self.signposter.beginInterval("PrepareWindowPictures")
        let result = pictures.captureWaiting(shot, timeout: remaining)
        Self.signposter.endInterval("PrepareWindowPictures", span)
        let end = environment.now()
        switch result {
        case .success: MotionTrace.mark("PictureReady")
        case .failure(.noScreenRecordingAccess): MotionTrace.mark("PermissionRevoked")
        case .failure(.overBudget): MotionTrace.mark("PictureTooLarge")
        case .failure(.contentMissing): MotionTrace.mark("PictureContentMissing")
        case .failure(.captureFailed): MotionTrace.mark("PictureCaptureFailed")
        case .failure(.timedOut): MotionTrace.mark("PictureCaptureTimedOut")
        case .failure(.captureBusy): MotionTrace.mark("CaptureBusy")
        }
        // A capture can succeed after the placement budget expires. Back off
        // in either case. Only the worker releases its capture slot.
        let timedOut = if case .failure(.timedOut) = result { true } else { false }
        guard !timedOut, start.duration(to: end) <= environment.waitingCaptureTimeout else {
            MotionTrace.mark("PreparationExpired")
            nextCapture = end.advanced(by: .milliseconds(500))
            return nil
        }
        return try? result.get()
    }

    private static func subjects(_ frames: [(id: WindowID, frame: BTRect)], sources: [WindowID: WindowMotionSource])
        -> [CGWindowID: WindowPictureShot.Subject] {
        Dictionary(frames.compactMap { window in
            sources[window.id].map { ($0.number, .init(process: $0.owner, frame: window.frame)) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Puts the pictures on screen at their current places.
    private func open(_ picture: WindowPicture, moves: [WindowMotionMove], sources: [WindowID: WindowMotionSource],
                      evidence: WindowMotionEvidence, displays: [SpringMotionDisplay], screen: SpringMotionDisplay) -> Flight {
        let previous = flight
        if let previous { catchUp(previous) }
        let windows = moves.compactMap { move in
            sources[move.windowID].map { source in
                SpringMotionOverlay.Window(
                    id: move.windowID, number: source.number,
                    radius: environment.cornerRadius
                )
            }
        }
        let rate = environment.lowPowerMode() ? min(60, screen.maximumFramesPerSecond) : screen.maximumFramesPerSecond
        let overlay = SpringMotionOverlay(picture: picture, windows: windows, targets: Dictionary(moves.map { ($0.windowID, $0.to) }, uniquingKeysWith: { first, _ in first }),
                                          display: screen, framesPerSecond: rate, mainScreenFrame: environment.mainScreenFrame(),
                                          dimming: focusEffects.map { $0.leavingDimming(on: screen.id)?.strength ?? $0.dimming(on: screen.id) } ?? 0, focused: focusEffects?.focusedWindowID,
                                          outline: focusEffects?.focusedOutline)
        let bordered = focusEffects.flatMap { effects in
            effects.focusedWindowID.flatMap { id in
                sources[id] == nil ? nil : effects.border(for: id).map { (id: id, look: $0) }
            }
        }
        if let bordered, let focusEffects {
            overlay.carry(bordered.look, on: bordered.id) { [weak focusEffects] in focusEffects?.borderInset(at: $0) ?? 0 }
        }
        if let leaving = focusEffects?.leavingDimming(on: screen.id) {
            // Fade in step with the desktop around it.
            overlay.fadeDimming(from: leaving.strength, for: leaving.seconds)
        }
        focusEffects?.pictureFocusMoved = { [weak overlay] in overlay?.focusMoved(to: $0) }
        focusEffects?.pictureOrderChanged = { [weak overlay, weak focusEffects] in
            guard let overlay, let focusEffects, overlay.isDimmed else { return true }
            guard focusEffects.dimmingLeft(overlay.panel.windowNumber, on: overlay.display.id) else { return false }
            overlay.dropDimming(for: focusEffects.dimmingFade)
            return true
        }
        focusEffects?.dimmingOpened = { [weak overlay, weak focusEffects] in
            guard let overlay, let focusEffects,
                  !focusEffects.dimmingLeft(overlay.panel.windowNumber, on: overlay.display.id) else { return }
            overlay.darken(to: focusEffects.dimming(on: overlay.display.id), focused: focusEffects.focusedWindowID,
                           outline: focusEffects.focusedOutline)
        }
        var springs = Dictionary(moves.compactMap { move in
            previous?.session.spring(of: move.windowID).map { (move.windowID, $0) }
        }, uniquingKeysWith: { first, _ in first })
        if !springs.isEmpty {
            let lead = SpringMotionPath(continuing: springs, steps: SpringMotionOverlay.appearSteps(at: rate))
            overlay.take(over: lead)
            for id in springs.keys { springs[id]?.advance(lead.duration) }
        }
        let session = SpringMotionSession(windows: moves.map {
            .init(id: $0.windowID, from: $0.from, to: $0.to, flying: springs[$0.windowID])
        }, timing: environment.timing)
        let next = Flight(session: session, sources: sources, evidence: evidence, displays: displays,
                          overlay: overlay, picture: picture, updated: environment.now())
        overlay.place(Dictionary(session.frames.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first }))
        // A halo that plays goes on in the picture. Otherwise it would be gone
        // until the placement ends.
        let still = halo?.playing.flatMap { sources[$0.id] == nil ? nil : $0 }
        let playing = previous?.overlay.halo ?? still.map { (id: $0.id, strength: $0.strength) }
        next.landing = previous?.landing.flatMap { sources[$0.id] == nil ? nil : $0 }
        if environment.presentsPanels {
            // Above the older panel, and above the windows if one is in front of it.
            overlay.show(above: Set(sources.values.map(\.number) + [previous?.overlay.number, still.flatMap { CGWindowID(exactly: $0.panel) }].compactMap { $0 })
                .union(focusEffects?.frontNumbers ?? []))
        }
        if let playing { overlay.highlight(playing.id, color: haloColor, continuing: playing.strength) }
        if still != nil { halo?.pictureCovers(after: overlay.appears - CACurrentMediaTime()) }
        if let previous { handOver(previous, to: overlay) }
        flight = next
        if let id = focusEffects?.focusedWindowID, sources[id] != nil {
            // Also after a drop. The drag hid the border, and it must not
            // return where the window was dropped.
            focusEffects?.glideBegan(with: id, at: overlay.appears)
        } else {
            // An earlier picture can have the border.
            focusEffects?.glideEnded()
            focusEffects?.keepBorder(above: overlay.panel.windowNumber, unlessOn: Set(sources.keys))
        }
        return next
    }

    // MARK: - Flight

    private func fly(_ flight: Flight) {
        let wait = flight.overlay.fly(flight.session.path, to: flight.session.targets)
        flight.updated = environment.now().advanced(by: .seconds(wait))
        MotionTrace.mark("FlightStarted")
        flight.clock?.cancel()
        guard environment.runsClock else { return }
        // Core Animation draws the flight. This only waits for its end, and
        // then asks for the real frames.
        flight.clock = Task { [weak self, weak flight] in
            while let self, let flight, self.flight === flight {
                let left = flight.session.remainingFlight
                try? await Task.sleep(for: left > 0 ? .seconds(left) : Self.landingReadInterval)
                guard !Task.isCancelled, self.flight === flight else { return }
                self.step(flight, by: self.time(since: flight))
            }
        }
    }

    private func time(since flight: Flight) -> Double {
        let now = environment.now()
        // The flight has not started yet.
        guard now > flight.updated else { return 0 }
        defer { flight.updated = now }
        return flight.updated.duration(to: now) / .seconds(1)
    }

    /// Brings the session to the frame that is on screen now.
    private func catchUp(_ flight: Flight) {
        guard environment.runsClock else { return }
        _ = flight.session.advance(by: time(since: flight))
    }

    /// Moves the motion forward by hand, for tests.
    func tick(elapsed: Double) {
        guard let flight else { return }
        step(flight, by: elapsed)
    }

    private func step(_ flight: Flight, by elapsed: Double) {
        guard flight.session.advance(by: elapsed) else {
            if flight.session.isFinished { land(flight) }
            return
        }
        let actual = readFrames?(flight.session.windowIDs) ?? [:]
        // Reading can run other work that ends the motion.
        guard self.flight === flight else { return }
        flight.session.observe(actual)
        guard flight.session.isFinished else { return }
        let play = flight.landing.flatMap { landing in
            flight.session.targets[landing.id].flatMap { target in
                actual[landing.id]?.approximatelyEquals(target, tolerance: environment.timing.landingTolerance) == true
                    ? landing.play : nil
            }
        }
        // One transaction starts the still halo and the fade of the picture
        // above it. Both show the same edge, so its strength stays the same.
        CATransaction.begin()
        land(flight)
        play?(true)
        CATransaction.commit()
    }

    /// Hands over to the real windows.
    private func land(_ flight: Flight) {
        guard environment.runsClock else { return finish() }
        flight.stop()
        self.flight = nil
        mark(flight, landed: true)
        // The focused window's own border returns under the picture's one.
        // Changes in two windows can reach the screen one frame apart, so the
        // picture keeps its border and fades out with it.
        focusEffects?.glideEnded()
        flight.overlay.lift()
        close(flight.overlay, after: SpringMotionOverlay.liftTime)
    }

    /// The panel of another flight takes over from this one. macOS shows that
    /// panel a few refreshes later. Without this one below it, the real
    /// window would show until then. Core Animation hides this one as the
    /// other one turns, even while the main thread is busy.
    private func handOver(_ flight: Flight, to next: SpringMotionOverlay) {
        guard environment.runsClock else { return finish() }
        flight.stop()
        self.flight = nil
        mark(flight, landed: false)
        close(flight.overlay, after: flight.overlay.vanish(as: next))
    }

    private func close(_ overlay: SpringMotionOverlay, after seconds: Double) {
        lifting.map(free)
        lifting = overlay
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self else { return overlay.close() }
            // Another motion or `finish()` can have closed it already.
            guard self.lifting === overlay else { return }
            self.free(overlay)
            self.lifting = nil
        }
    }

    private func free(_ overlay: SpringMotionOverlay) {
        let number = overlay.panel.windowNumber
        overlay.close()
        focusEffects?.pictureClosed(number)
    }

    /// The motion ends early, but its window stays. Without this, the halo
    /// would be gone until the next one, for example during the write.
    private func finishKeepingHalo() {
        let play = flight?.landing?.play
        CATransaction.begin()
        finish()
        play?(false)
        CATransaction.commit()
    }

    public func finish(losing window: WindowID?) {
        if let window, let landing = flight?.landing, landing.id != window { finishKeepingHalo() } else { finish() }
    }

    /// Ends the motion now and frees its panel, layers and pictures.
    public func finish() {
        lifting.map(free)
        lifting = nil
        guard let flight else { return }
        self.flight = nil
        flight.stop()
        focusEffects?.glideEnded()
        free(flight.overlay)
        mark(flight, landed: flight.session.isFinished)
    }

    private func mark(_ flight: Flight, landed: Bool) {
        MotionTrace.mark(landed ? "FlightEnded" : "FlightInterrupted")
    }

    // MARK: - Later pictures

    private func shot(_ moment: WindowPictureShot.Moment, of flight: Flight, frames: [(id: WindowID, frame: BTRect)])
        -> WindowPictureShot? {
        let display = flight.overlay.display
        // The background reaches the whole area. New content needs only the
        // places where the windows are.
        guard let region = moment == .behind ? flight.overlay.region
                : SpringMotionCover.region(for: frames.map(\.frame), on: display.frame, margin: 0) else { return nil }
        return WindowPictureShot(moment: moment, display: display.id, displayFrame: display.frame, region: region,
                                 scale: display.scale, subjects: Self.subjects(frames, sources: flight.sources),
                                 overlay: flight.overlay.number)
    }

    /// Fades in the new content of each window that changed size, once its
    /// application has drawn it. It never delays the motion.
    private func showNewContent(of flight: Flight) {
        flight.newContent?.cancel()
        let pictures = pictures
        let pause = environment.layoutPause
        flight.newContent = Task { [weak self, weak flight] in
            for attempt in 0..<Self.newContentAttempts {
                if attempt > 0 { try? await Task.sleep(for: pause) }
                guard !Task.isCancelled, let shot = self?.newContentShot(of: flight) else { return }
                let result = await pictures.capture(shot)
                guard !Task.isCancelled, let self, let flight, self.flight === flight else { return }
                switch result {
                case let .success(picture): self.show(picture, in: flight)
                case .failure(.noScreenRecordingAccess): return self.finish()
                case .failure(.overBudget): return
                case .failure: continue
                }
            }
        }
    }

    /// The windows whose newest picture does not have their target size.
    private func newContentShot(of flight: Flight?) -> WindowPictureShot? {
        guard let flight, self.flight === flight, allowsScene() else { return nil }
        let frames = flight.session.targets.filter { id, target in
            guard let number = flight.sources[id]?.number, let picture = flight.contents[id] else { return false }
            let slack = picture.shot.moment == .after ? 32.0 : 0.5
            guard let old = picture.crops[number]?.frame.size else { return false }
            return abs(old.width - target.size.width) > slack || abs(old.height - target.size.height) > slack
        }
        return frames.isEmpty ? nil : shot(.after, of: flight, frames: frames.map { ($0.key, $0.value) })
    }

    private func show(_ picture: WindowPicture, in flight: Flight) {
        let drawn = flight.sources.filter { id, source in
            picture.crops[source.number] != nil
                && flight.contents[id].map { !picture.shows(source.number, like: $0) } == true
        }
        guard !drawn.isEmpty else { return }
        MotionTrace.mark("NewContentShown")
        flight.overlay.reveal(picture, for: Set(drawn.keys))
        for id in drawn.keys { flight.contents[id] = picture }
    }

    /// Two windows can trade places. The first still shows one of them where
    /// the other goes, so replace it with a still of what is behind both.
    private func showBackground(of flight: Flight) {
        guard let shot = shot(.behind, of: flight, frames: flight.session.frames) else { return }
        let pictures = pictures
        let pause = environment.layoutPause
        flight.background = Task { [weak self, weak flight] in
            // A pill that opens during the capture spoils it, so ask again.
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: pause) }
                guard !Task.isCancelled else { return }
                let result = await pictures.capture(shot)
                guard !Task.isCancelled, let self, let flight, self.flight === flight else { return }
                switch result {
                case let .success(picture): return flight.overlay.revealBackground(picture)
                case .failure(.noScreenRecordingAccess): return self.finish()
                case .failure(.overBudget): return
                case .failure: continue
                }
            }
        }
    }

    // MARK: - Focus halo

    public enum FocusHaloPlacement: Equatable {
        case stationary, moving, stale
    }

    /// Real writes never wait for this visual effect. Check the binding
    /// against the picture before attaching an edge for its first frame.
    /// - Parameter play: Shows the halo on the real window. Its argument is
    ///   false when the motion ended early. A write can follow then, so it
    ///   must not wait for a read of the focus.
    public func highlight(_ id: WindowID, number: Int, owner: Int32,
                          afterLanding play: @escaping @MainActor (_ confirmsFocus: Bool) -> Void) -> FocusHaloPlacement {
        guard let flight, let source = flight.sources[id] else { return .stationary }
        guard source.number == CGWindowID(exactly: number), source.owner == owner else { return .stale }
        flight.overlay.highlight(id, color: haloColor)
        // As in FocusHaloController.show.
        CATransaction.flush()
        flight.landing = (id, play)
        return .moving
    }

    public func cancelFocusHalo() {
        flight?.landing = nil
        flight?.overlay.removeHighlight()
    }

#if BETTERTILE_TEST_HOOKS
    var panelsForTesting: [NSPanel] { flight.map { [$0.overlay.panel] } ?? [] }
    var overlayForTesting: SpringMotionOverlay? { flight?.overlay }
    var framesForTesting: [(id: WindowID, frame: BTRect)] { flight?.session.frames ?? [] }
    /// Waits for the pictures that the motion takes after its first one.
    func waitForPicturesForTesting() async {
        await flight?.background?.value
        await flight?.newContent?.value
    }
#endif
}
