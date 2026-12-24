import AppKit
import BetterTileCore
import os

public enum DividerHandleOcclusion {
    public static func isCovered(_ handleFrame: BTRect, by windowFrames: [BTRect]) -> Bool {
        windowFrames.contains { ($0.intersection(handleFrame)?.area ?? 0) > 0 }
    }

    public static func obscuringFrames(
        in windows: [WindowSnapshot],
        excluding managedWindowIDs: Set<WindowID>
    ) -> [BTRect] {
        windows
            .filter { $0.isEligible && !managedWindowIDs.contains($0.id) }
            .map(\.frame)
    }
}

public enum DividerHandleArm: String, CaseIterable, Hashable, Sendable {
    case up, down, left, right
}

public enum DividerHandleGeometry {
    public static let restingStraightLength = 56.0
    public static let activeStraightMultiplier = 3.0
    public static let restingJunctionArmLength = 12.0
    public static let activeJunctionArmLength = 36.0
    public static let junctionAcquisitionSize = 32.0

    static func renderedThickness(_ thickness: Double, useLiquidGlass: Bool) -> Double {
        useLiquidGlass ? thickness + 4 : thickness
    }

    /// Junction input keeps its earlier grab area. Across the configurable
    /// 2–12 point widths it is never narrower than the drawn lens.
    static func junctionHitThickness(_ thickness: Double, useLiquidGlass: Bool) -> Double {
        useLiquidGlass ? min(min(16, max(12, thickness + 4)) + 6, max(18, 3 * thickness) - 2) : thickness
    }

    public static func straightLength(span: ClosedRange<Double>, active: Bool) -> Double {
        let usable = max(8, span.upperBound - span.lowerBound)
        let resting = min(restingStraightLength, usable)
        return min(active ? resting * activeStraightMultiplier : resting, usable)
    }

    public static func junctionAcquisitionFrame(center: BTPoint) -> BTRect {
        BTRect(
            x: center.x - junctionAcquisitionSize / 2,
            y: center.y - junctionAcquisitionSize / 2,
            width: junctionAcquisitionSize,
            height: junctionAcquisitionSize
        )
    }

    public static func junctionArmLengths(
        center: BTPoint,
        boundaries: [BoundaryDescriptor],
        active: Bool,
        thickness: Double,
        armRoom: [DividerHandleArm: Double] = [:]
    ) -> [DividerHandleArm: Double] {
        let requested = active ? activeJunctionArmLength : restingJunctionArmLength
        let half = max(1, thickness / 2)
        return junctionTrackRoom(center: center, boundaries: boundaries).reduce(into: [:]) { result, entry in
            result[entry.key] = min(requested, max(0, min(entry.value, armRoom[entry.key] ?? .infinity) - half))
        }
    }

    static func junctionTrackRoom(
        center: BTPoint, boundaries: [BoundaryDescriptor]
    ) -> [DividerHandleArm: Double] {
        var available: [DividerHandleArm: Double] = [:]
        for boundary in boundaries {
            switch boundary.axis {
            case .vertical:
                if boundary.spanStart < center.y {
                    available[.up] = max(available[.up] ?? 0, center.y - boundary.spanStart)
                }
                if boundary.spanEnd > center.y {
                    available[.down] = max(available[.down] ?? 0, boundary.spanEnd - center.y)
                }
            case .horizontal:
                if boundary.spanStart < center.x {
                    available[.left] = max(available[.left] ?? 0, center.x - boundary.spanStart)
                }
                if boundary.spanEnd > center.x {
                    available[.right] = max(available[.right] ?? 0, boundary.spanEnd - center.x)
                }
            }
        }
        return available
    }

    public static func junctionFrame(
        center: BTPoint,
        armLengths: [DividerHandleArm: Double],
        thickness: Double
    ) -> BTRect {
        let half = max(1, thickness / 2)
        let acquisition = junctionAcquisitionFrame(center: center)
        let minX = min(acquisition.minX, center.x - (armLengths[.left] ?? 0) - half)
        let maxX = max(acquisition.maxX, center.x + (armLengths[.right] ?? 0) + half)
        let minY = min(acquisition.minY, center.y - (armLengths[.up] ?? 0) - half)
        let maxY = max(acquisition.maxY, center.y + (armLengths[.down] ?? 0) + half)
        return BTRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

enum DividerInteractionResolver {
    static func resolve(
        at point: BTPoint,
        in boundaries: [BoundaryDescriptor],
        hitWidth: Double,
        adjacencyTolerance: Double,
        paneGap: Double = 0
    ) -> DividerInteraction? {
        let eligible = boundaries.filter { !$0.isLocked && $0.spanEnd - $0.spanStart >= 24 }
        let radius = DividerHandleGeometry.junctionAcquisitionSize / 2
        var junctions: [(
            center: BTPoint,
            boundaries: [BoundaryDescriptor],
            verticalBranchID: UUID,
            horizontalBranchID: UUID,
            key: String
        )] = []
        let verticals = eligible.filter { $0.axis == .vertical && $0.branchID != nil }
        let horizontals = eligible.filter { $0.axis == .horizontal && $0.branchID != nil }
        let gapReach = max(0, paneGap) / 2 + 0.001
        func reaches(_ boundary: BoundaryDescriptor, _ coordinate: Double) -> Bool {
            boundary.spanStart - gapReach <= coordinate && coordinate <= boundary.spanEnd + gapReach
        }
        func participants(_ boundary: BoundaryDescriptor) -> Set<WindowID> {
            boundary.beforeWindowIDs.union(boundary.afterWindowIDs)
        }

        for vertical in verticals {
            for horizontal in horizontals
                where vertical.displayID == horizontal.displayID
                    && vertical.branchID != horizontal.branchID
                    && reaches(horizontal, vertical.coordinate)
                    && reaches(vertical, horizontal.coordinate) {
                let exactIntersection = horizontal.spanStart <= vertical.coordinate
                    && vertical.coordinate <= horizontal.spanEnd
                    && vertical.spanStart <= horizontal.coordinate
                    && horizontal.coordinate <= vertical.spanEnd
                // Bridge only the configured half-gap, and only between Bento
                // branches sharing participants. Proximity alone is not topology.
                guard exactIntersection || !participants(vertical).isDisjoint(with: participants(horizontal)) else { continue }
                let center = BTPoint(x: vertical.coordinate, y: horizontal.coordinate)
                guard abs(point.x - center.x) <= radius, abs(point.y - center.y) <= radius else { continue }
                let junctionWindows = participants(vertical).union(participants(horizontal))
                let meeting = eligible.filter { boundary in
                    guard boundary.displayID == vertical.displayID, boundary.branchID != nil else { return false }
                    let crossing = boundary.axis == .vertical ? center.y : center.x
                    let needsGapBridge = crossing < boundary.spanStart || crossing > boundary.spanEnd
                    guard !needsGapBridge || !participants(boundary).isDisjoint(with: junctionWindows) else { return false }
                    switch boundary.axis {
                    case .vertical:
                        return abs(boundary.coordinate - center.x) <= adjacencyTolerance
                            && reaches(boundary, center.y)
                    case .horizontal:
                        return abs(boundary.coordinate - center.y) <= adjacencyTolerance
                            && reaches(boundary, center.x)
                    }
                }
                // A wide gap may split one branch into several observed
                // segments. Acquire and resize that branch exactly once.
                let unique = Dictionary(grouping: meeting, by: \.branchID).compactMap { _, segments in
                    guard var merged = segments.sorted(by: { $0.id < $1.id }).first else { return nil as BoundaryDescriptor? }
                    merged.spanStart = segments.map(\.spanStart).min()!
                    merged.spanEnd = segments.map(\.spanEnd).max()!
                    return merged
                }
                    .sorted { $0.id < $1.id }
                guard let referenceVertical = unique.first(where: { $0.axis == .vertical }),
                      let referenceHorizontal = unique.first(where: { $0.axis == .horizontal }),
                      let verticalBranchID = referenceVertical.branchID,
                      let horizontalBranchID = referenceHorizontal.branchID
                else { continue }
                junctions.append((
                    center,
                    unique,
                    verticalBranchID,
                    horizontalBranchID,
                    unique.map(\.id).joined(separator: "|")
                ))
            }
        }

        if let junction = junctions.min(by: { lhs, rhs in
            let leftDistance = hypot(lhs.center.x - point.x, lhs.center.y - point.y)
            let rightDistance = hypot(rhs.center.x - point.x, rhs.center.y - point.y)
            if leftDistance != rightDistance { return leftDistance < rightDistance }
            if lhs.center.x != rhs.center.x { return lhs.center.x < rhs.center.x }
            if lhs.center.y != rhs.center.y { return lhs.center.y < rhs.center.y }
            return lhs.key < rhs.key
        }) {
            return DividerInteraction(
                boundaries: junction.boundaries,
                kind: .junction(
                    verticalBranchID: junction.verticalBranchID,
                    horizontalBranchID: junction.horizontalBranchID
                )
            )
        }

        let candidates = eligible.filter { $0.hitFrame(width: hitWidth).contains(point) }
        guard let nearest = candidates.min(by: { lhs, rhs in
            let leftDistance = boundaryDistance(lhs, point: point)
            let rightDistance = boundaryDistance(rhs, point: point)
            return leftDistance == rightDistance ? lhs.id < rhs.id : leftDistance < rightDistance
        }) else { return nil }
        return DividerInteraction(
            boundaries: [nearest],
            kind: nearest.axis == .vertical ? .vertical : .horizontal
        )
    }

    private static func boundaryDistance(_ boundary: BoundaryDescriptor, point: BTPoint) -> Double {
        boundary.axis == .vertical ? abs(boundary.coordinate - point.x) : abs(boundary.coordinate - point.y)
    }
}

/// One gesture gets a fresh budget. Two slow ticks drop it to 60 Hz.
///
/// Live Resize stays at 60 Hz for the rest of the gesture, to avoid
/// repeatedly probing a busy application. Linked resizing can climb back:
/// at 60 Hz it keeps measuring each tick against the higher rate's budget,
/// and returns to that rate after a run of ticks with clear headroom. The
/// return threshold sits well below the drop threshold, and every further
/// drop in the gesture doubles the run it needs, so a borderline
/// application does not switch rates back and forth.
struct LiveResizeCadence {
    /// A two-tick average above this share of the frame budget drops the rate.
    static let dropLoad = 0.70
    /// The rate returns only while the rolling load stays at or below this
    /// share of the higher rate's budget.
    static let recoveryLoad = 0.45
    /// Calm ticks needed after the first drop: half a second at 60 Hz.
    static let recoveryTicks = 30
    static let maximumRecoveryTicks = 240

    private(set) var preferred: Int
    /// The rate the gesture started at and may return to.
    let ceiling: Int
    let recovers: Bool
    private var previousLoad: Double?
    private var previousLag = false
    private(set) var drops = 0
    private var calmTicks = 0
    /// Exponential average of the load against the ceiling's budget.
    private var rollingLoad = 0.0

    init(displayMaximum: Int, recovers: Bool = false) {
        preferred = displayMaximum > 0 ? min(displayMaximum, 120) : 60
        ceiling = preferred
        self.recovers = recovers
    }

    /// True while a tick at the lower rate can still count toward a return.
    var watchesForRecovery: Bool { recovers && preferred < ceiling }

    /// The calm ticks the next return needs.
    var ticksNeededToRecover: Int {
        min(Self.maximumRecoveryTicks, Self.recoveryTicks << min(max(0, drops - 1), 8))
    }

    mutating func observe(seconds: TimeInterval, interval: TimeInterval = 0, readbackLag: Bool? = nil) {
        if preferred <= 60 {
            observeRecovery(seconds: seconds, readbackLag: readbackLag)
            return
        }
        // The system can deliver a lower rate than requested.
        let budget = max(1 / Double(preferred), interval)
        // Leave time for input and drawing even if every other tick is cheap.
        let load = seconds / budget
        let busy = previousLoad.map { ($0 + load) / 2 >= Self.dropLoad } ?? false
        if busy || (previousLag && readbackLag == true) || seconds >= 1.0 / 60 {
            preferred = 60
            drops += 1
            calmTicks = 0
            rollingLoad = 0
            previousLoad = nil
            previousLag = false
            return
        }
        previousLoad = load
        // No write means no new evidence about the application's lag.
        if let readbackLag { previousLag = readbackLag }
    }

    private mutating func observeRecovery(seconds: TimeInterval, readbackLag: Bool?) {
        guard watchesForRecovery else { return }
        let load = seconds * Double(ceiling)
        // One tick that would not fit, or a window that trails its
        // request, starts the run again.
        guard load < Self.dropLoad, readbackLag != true else {
            calmTicks = 0
            rollingLoad = 0
            return
        }
        let needed = ticksNeededToRecover
        // A window of about `needed` ticks; the first tick seeds it.
        rollingLoad = calmTicks == 0 ? load : rollingLoad + (load - rollingLoad) * 2 / Double(needed + 1)
        calmTicks += 1
        guard calmTicks >= needed, rollingLoad <= Self.recoveryLoad else { return }
        preferred = ceiling
        calmTicks = 0
        rollingLoad = 0
    }
}

/// Measures resize gestures. One interval spans the work of one consumed
/// sample, so the time between two intervals is the frame gap. An interval
/// that no tool records costs one enabled check.
enum ResizeSignpost {
    static let signposter = OSSignposter(subsystem: "com.lmckarma.BetterTile", category: "Motion")
}

@MainActor
final class ResizeDisplayLink: NSObject {
    private let automatic: Bool
    private var link: CADisplayLink?
    private var tickHandler: (() -> Void)?
    private weak var sampledScreen: NSScreen?
    private(set) var cadence: LiveResizeCadence?
    private var displayMaximum = 60
    private let now: () -> TimeInterval
    private let maximumRate: (NSScreen?) -> Int
    enum Resize {
        case divider, linked

        var tickSignpost: StaticString {
            switch self {
            case .divider: "LiveResizeTick"
            case .linked: "LinkedResizeTick"
            }
        }
    }
    private var resize: Resize?

    init(automatic: Bool = true, maximumRate: @escaping (NSScreen?) -> Int = { $0?.maximumFramesPerSecond ?? 60 },
         now: @escaping () -> TimeInterval = CACurrentMediaTime) {
        self.maximumRate = maximumRate
        self.now = now
        self.automatic = automatic
    }

    @discardableResult
    func start(
        on view: NSView? = nil,
        screen: NSScreen? = nil,
        resize: Resize? = nil,
        tick: @escaping () -> Void
    ) -> Bool {
        stop()
        tickHandler = tick
        self.resize = resize
        if let resize {
            displayMaximum = maximumRate(view?.window?.screen ?? screen)
            // A linked gesture starts on any mouse drag. Only an actual
            // shared-edge resize earns the higher rate.
            cadence = LiveResizeCadence(displayMaximum: resize == .linked ? min(60, displayMaximum) : displayMaximum)
        }
        guard automatic else { return true }
        let displayLink = view?.displayLink(target: self, selector: #selector(handleTick(_:)))
            ?? screen?.displayLink(target: self, selector: #selector(handleTick(_:)))
        guard let displayLink else { stop(); return false }
        link = displayLink
        updateRate()
        displayLink.add(to: .main, forMode: .common)
        displayLink.add(to: .main, forMode: .eventTracking)
        return true
    }

    func confirmLinkedResize() {
        guard cadence != nil else { return }
        cadence = LiveResizeCadence(displayMaximum: displayMaximum, recovers: true)
        updateRate()
    }

    private func updateRate() {
        guard let link, let cadence else { return }
        let rate = Float(cadence.preferred)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(20, rate), maximum: rate, preferred: rate)
    }

    /// Measure only consumed samples. Idle callbacks and release do not affect pacing.
    func consumeSample(lagging: @autoclosure () -> Bool?, _ work: () -> Void) {
        // The work can end the gesture, so the interval keeps its own name.
        let signpost = resize.map { ($0.tickSignpost, ResizeSignpost.signposter.beginInterval($0.tickSignpost)) }
        let requested = cadence?.preferred ?? 0
        defer {
            if let (name, state) = signpost {
                ResizeSignpost.signposter.endInterval(name, state, "\(requested) Hz")
            }
        }
        guard let rate = cadence?.preferred, rate > 60 || cadence?.watchesForRecovery == true else { return work() }
        let current = link
        let interval = current.map { $0.targetTimestamp - $0.timestamp } ?? 0
        let start = now()
        work()
        guard current === link else { return }
        cadence?.observe(seconds: now() - start, interval: interval, readbackLag: lagging())
        if cadence?.preferred != rate { updateRate() }
    }

    @discardableResult
    func requestFrame(screen: NSScreen?, tick: @escaping () -> Void) -> Bool {
        if !automatic {
            tickHandler = tick
            return true
        }
        if let link, sampledScreen === screen {
            tickHandler = tick
            link.isPaused = false
            return true
        }
        let ready = start(screen: screen, tick: tick)
        sampledScreen = screen
        return ready
    }

    func pause() {
        link?.isPaused = true
        tickHandler = nil
    }

    func fire() {
        tickHandler?()
    }

    func stop() {
        link?.invalidate()
        cadence = nil
        resize = nil
        link = nil
        sampledScreen = nil
        tickHandler = nil
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        tickHandler?()
    }
}

/// Presents one hover-targeted resize handle instead of placing invisible
/// panels over every boundary. Bento gestures update split weights through the
/// tree-aware engine; linked/manual compatibility continues using adjacency.
@MainActor
public final class DividerOverlayController {
    public var configuration: BetterTileConfiguration {
        didSet {
            if dragOverlay.isVisible {
                updateOverlayPresentation { refreshConfiguration(from: oldValue) }
            } else {
                refreshConfiguration(from: oldValue)
            }
        }
    }
    public var stackProvider: ((Set<WindowID>) -> [SeamStackEntry]?)?
    public var ownProcess: Int32 = getpid()
    /// Transforms presentation coordinates without changing layout or input geometry.
    public var panelFrameTransform: (NSRect) -> NSRect = { $0 } {
        didSet { dragOverlay.panelFrameTransform = panelFrameTransform }
    }
    var coverageTime: () -> Double = { CACurrentMediaTime() }
    var mouseLocation: () -> CGPoint = { NSEvent.mouseLocation }

    private func refreshConfiguration(from oldValue: BetterTileConfiguration) {
        rebuildHoverBounds()
        handlePanel?.overlayAppearance = configuration.overlayAppearance
        dragOverlay.overlayAppearance = configuration.overlayAppearance
        let previousWidth = DividerHandleGeometry.renderedThickness(
            oldValue.dividerThickness, useLiquidGlass: oldValue.overlayAppearance.useLiquidGlass
        )
        if isDragging, previousWidth != renderedDividerThickness,
           let interaction = activeInteraction,
           let point = latestDragPoint.map({ topLeftPoint($0) }) ?? startPoint {
            presentHandle(for: interaction, near: point, active: true)
        } else {
            updateHover(at: NSEvent.mouseLocation)
        }
    }

    public var layoutChangedHandler: ((DisplayID, [WindowID: BTRect]) -> Void)?
    /// Tabbed panels are layout chrome, not floating windows that hide a grip.
    public var nonOccludingWindowNumbersProvider: (() -> Set<Int>)?
    /// BetterTile's own windows that can hide a grip. Only the active application's windows can.
    /// Tests replace it, because one test process shares `NSApp.windows` across concurrent tests.
    public var ownWindowsProvider: () -> [NSWindow] = { NSApp.isActive ? NSApp.windows : [] }
    public var bentoStateProvider: ((DisplayID) -> BentoLayoutState?)?
    public var bentoStateChangedHandler: ((DisplayID, BentoLayoutState, [WindowID: BTRect], [WindowID: BTRect]) -> Void)?
    /// Runs with the tree of each accepted Bento drag sample, and with the
    /// starting tree when the drag ends without a commit. Tabbed moves its
    /// tab strips with it.
    public var bentoStateLiveHandler: ((DisplayID, BentoLayoutState, BTRect) -> Void)?
    public var rollbackFailureHandler: ((DisplayID, String?) -> Void)?
    public var gestureEndedHandler: (() -> Void)?
    /// Runs once when a gesture starts, before it reads its windows.
    public var gestureWillBeginHandler: (() -> Void)?
    public private(set) var isDragging = false { didSet { gestureActivityHandler?() } }
    /// `isDragging` can have changed.
    public var gestureActivityHandler: (() -> Void)?
    var dragLimit: DragLimit { handlePanel?.limit ?? DragLimit() }
    var limitedGhostWindowIDs: Set<WindowID> { dragOverlay.limitedWindowIDs }
    var visibleHandleView: DividerHandleView? { handlePanel?.contentView as? DividerHandleView }
    private var renderedDividerThickness: Double {
        DividerHandleGeometry.renderedThickness(
            configuration.dividerThickness, useLiquidGlass: configuration.overlayAppearance.useLiquidGlass
        )
    }

    private let coordinator: WindowCoordinator
    private let displayTicks: ResizeDisplayLink
    private let hoverTicks: ResizeDisplayLink
    private lazy var hoverSamples = DisplayRefreshSample<CGPoint>(ticks: hoverTicks) { [weak self] in
        self?.updateHover(at: $0)
    }
    private var boundaries: [BoundaryDescriptor] = []
    private(set) var hoverBounds: BTRect?
    // A broad strip for each axis keeps the event path constant-time. The
    // display tick resolves the exact segments, gaps and junctions as before.
    private struct HoverBands {
        var left = Double.infinity
        var right = -Double.infinity
        var bottom = Double.infinity
        var top = -Double.infinity

        func contains(_ point: CGPoint) -> Bool {
            (point.x >= left && point.x <= right) || (point.y >= bottom && point.y <= top)
        }
    }
    private var hoverBands = HoverBands()
    /// The boundaries the handle can grab, for hover and tests.
    public var currentBoundaries: [BoundaryDescriptor] { boundaries }
    private var obscuringFrames: [BTRect] = []
    private var managedWindowIDs: [DisplayID: Set<WindowID>] = [:]
    private var coverCache: (interaction: DividerInteraction, candidates: [BTRect]?, time: Double)?
    private var gestureCandidates: [BTRect]?
    private struct HandleCoverage {
        var exposedSpan: ClosedRange<Double>?
        var armRoom: [DividerHandleArm: Double] = [:]
    }
    private var hoveredInteraction: DividerInteraction?
    private var activeInteraction: DividerInteraction?
    private var baselineInteraction: DividerInteraction?
    private(set) var isRetracting = false
    private var handlePanel: DividerHandlePanel?
    let dragOverlay: DividerDragOverlay
    private let timerClock: BetterTileClock
    private var isUpdatingOverlayPresentation = false
    private(set) var overlayPresentationCount = 0
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private let addGlobalKeyMonitor: (@escaping @MainActor (UInt16) -> Void) -> Any?
    private let addLocalKeyMonitor: (@escaping @MainActor (UInt16) -> Bool) -> Any?
    private let removeKeyMonitor: (Any) -> Void
    private var ownWindowObservationTask: Task<Void, Never>?
    private var activationObservationTask: Task<Void, Never>?

    private var transaction: WindowFrameTransaction?
    private var baselineWindows: [WindowSnapshot] = []
    private var displayBounds: BTRect?
    private var startPoint: BTPoint?
    private var baselineBentoState: BentoLayoutState?
    private var proposedBentoState: BentoLayoutState?
    private var latestPlacements: [Placement] = []
    private var reportedLiveBentoState = false
    private var latestDragPoint: CGPoint?
    private var hasPendingDisplayUpdate = false
    private var holdsContinuousWrites = false
    /// One axis of a window that stayed larger than requested on a live tick.
    /// `proven` means the axis shrank toward its request and stopped short of
    /// it; otherwise it kept its size, which a late write also shows.
    private struct HeldAxis {
        var length: Double
        var proven: Bool
        var ticks: Int
        var since: Double
    }
    /// The axes each window currently holds while asked to shrink. One tick
    /// is not proof: an application can apply a write late.
    private var heldAxes: [WindowID: (width: HeldAxis?, height: HeldAxis?)] = [:]
    /// Each window's size before its latest live write: its baseline, then
    /// the size read back after each write.
    private var precedingSizes: [WindowID: BTSize] = [:]
    /// Checks a native linked release again once a late size would have
    /// arrived.
    private(set) var releaseVerificationTask: Task<Void, Never>?
    /// Seconds on a monotonic clock, for refusal evidence. Tests replace it.
    var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    /// How long a shrink that stopped short of its request must hold, across
    /// two ticks, before a live gesture treats it as a refusal. At 120 Hz a
    /// 60 Hz application can report one lagging length on two ticks in a
    /// row; 50 ms spans three of its frames.
    static let provenRefusalFloor = 0.05

    public convenience init(coordinator: WindowCoordinator, configuration: BetterTileConfiguration, clock: BetterTileClock = .live) {
        self.init(coordinator: coordinator, configuration: configuration, displayTicks: ResizeDisplayLink(), timerClock: clock)
    }

    init(
        coordinator: WindowCoordinator,
        configuration: BetterTileConfiguration,
        displayTicks: ResizeDisplayLink,
        hoverTicks: ResizeDisplayLink = ResizeDisplayLink(),
        timerClock: BetterTileClock = .live,
        addGlobalKeyMonitor: @escaping (@escaping @MainActor (UInt16) -> Void) -> Any? = { handler in
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                let keyCode = event.keyCode
                MainActor.assumeIsolated { handler(keyCode) }
            }
        },
        addLocalKeyMonitor: @escaping (@escaping @MainActor (UInt16) -> Bool) -> Any? = { handler in
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let keyCode = event.keyCode
                let consumed = MainActor.assumeIsolated { handler(keyCode) }
                return consumed ? nil : event
            }
        },
        removeKeyMonitor: @escaping (Any) -> Void = { NSEvent.removeMonitor($0) },
        workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
        activationObservationReady: @escaping @MainActor () -> Void = {}
    ) {
        self.coordinator = coordinator
        self.timerClock = timerClock
        dragOverlay = DividerDragOverlay(clock: timerClock)
        self.configuration = configuration
        self.displayTicks = displayTicks
        self.hoverTicks = hoverTicks
        self.addGlobalKeyMonitor = addGlobalKeyMonitor
        self.addLocalKeyMonitor = addLocalKeyMonitor
        self.removeKeyMonitor = removeKeyMonitor
        observeOwnWindows()
        activationObservationTask = Task { @MainActor [weak self] in
            let notifications = workspaceNotifications.notifications(
                named: NSWorkspace.didActivateApplicationNotification
            )
            // Creating the sequence registers its observer before the readiness signal.
            activationObservationReady()
            for await _ in notifications {
                guard let self, !Task.isCancelled else { return }
                self.coverCache = nil
                if self.handlePanel?.isVisible == true, !self.isDragging {
                    self.updateHover(at: self.mouseLocation())
                }
            }
        }
    }

    deinit {
        ownWindowObservationTask?.cancel()
        activationObservationTask?.cancel()
        releaseVerificationTask?.cancel()
    }

    private func observeOwnWindows() {
        ownWindowObservationTask = Task { @MainActor [weak self] in
            for await notification in NotificationCenter.default.notifications(
                named: NSWindow.didBecomeKeyNotification
            ) {
                guard let self, !Task.isCancelled else { return }
                guard let window = notification.object as? NSWindow,
                      window !== self.handlePanel,
                      !window.ignoresMouseEvents
                else { continue }
                self.updateHover(at: NSEvent.mouseLocation)
            }
        }
    }

    public func refresh(
        boundaries: [BoundaryDescriptor], obscuringFrames: [BTRect] = [],
        managedWindowIDs: [DisplayID: Set<WindowID>] = [:]
    ) {
        // Commit callbacks can refresh while the final gesture is still active.
        // Retain those edges for hover after shrink, without moving the grip.
        self.boundaries = boundaries.filter { !$0.isLocked && $0.spanEnd - $0.spanStart >= 24 }
        rebuildHoverBounds()
        self.obscuringFrames = obscuringFrames
        self.managedWindowIDs = managedWindowIDs
        coverCache = nil
        if isDragging {
            // A participant can close while the pointer is still, so a
            // window-list refresh must end the gesture without another sample.
            if !activeParticipantsArePresent() { cancelActiveGesture() }
            return
        }
        syncHoverMonitoring()
        updateHover(at: NSEvent.mouseLocation)
    }

    /// Stops an interrupted display gesture without restoring old coordinates.
    /// The model owns later recovery after validating the desktop again. It
    /// receives the baseline and the frames this gesture last wrote.
    public func interruptForDisplayChange() -> (displayID: DisplayID, frames: [WindowID: BTRect],
                                                applied: [WindowID: BTRect])? {
        let recovery = activeInteraction.flatMap { interaction in
            transaction.map { (displayID: interaction.displayID, frames: $0.baselineFrames, applied: $0.lastAppliedFrames) }
        }
        transaction = nil
        hideAndCancel()
        return recovery
    }

    public func hideAndCancel() {
        releaseVerificationTask?.cancel()
        releaseVerificationTask = nil
        cancelActiveGesture()
        isRetracting = false
        handlePanel?.setActive(false, animated: false)
        boundaries = []
        hoverBounds = nil
        obscuringFrames = []
        managedWindowIDs = [:]
        coverCache = nil
        syncHoverMonitoring()
        hoveredInteraction = nil
        handlePanel?.orderOut(nil)
    }

    private func rebuildHoverBounds() {
        guard !boundaries.isEmpty else { hoverBounds = nil; return }
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        var bands = HoverBands()
        for boundary in boundaries {
            let vertical = boundary.axis == .vertical
            if vertical {
                bands.left = min(bands.left, boundary.coordinate)
                bands.right = max(bands.right, boundary.coordinate)
            } else {
                bands.bottom = min(bands.bottom, boundary.coordinate)
                bands.top = max(bands.top, boundary.coordinate)
            }
            minX = min(minX, vertical ? boundary.coordinate : boundary.spanStart)
            maxX = max(maxX, vertical ? boundary.coordinate : boundary.spanEnd)
            minY = min(minY, vertical ? boundary.spanStart : boundary.coordinate)
            maxY = max(maxY, vertical ? boundary.spanEnd : boundary.coordinate)
        }
        // Include junction acquisition corners, gap bridges and tolerance.
        let padding = max(DividerHandleGeometry.junctionAcquisitionSize / 2, configuration.dividerThickness * 1.5)
            + max(0, configuration.adjacencyTolerance) + max(0, configuration.bentoInnerGap)
        hoverBounds = BTRect(x: minX-padding, y: minY-padding,
                             width: maxX-minX+2*padding, height: maxY-minY+2*padding)

        // The bands live only as long as the current display geometry. Convert
        // horizontal dividers to AppKit coordinates once, allowing for rounding.
        let reach = padding + 1
        bands.left -= reach
        bands.right += reach
        if bands.bottom <= bands.top {
            if let main = NSScreen.screens.first?.frame {
                (bands.bottom, bands.top) = (main.maxY - bands.top - reach, main.maxY - bands.bottom + reach)
            } else {
                // Without a screen origin the tick must do the full check.
                bands.bottom = -.infinity
                bands.top = .infinity
            }
        }
        hoverBands = bands
    }

    func queueHover(at point: CGPoint) {
        guard !boundaries.isEmpty, !isDragging else { return }
        // An exit must supersede a queued enter and dismiss any existing handle.
        if !hoverBands.contains(point), hoveredInteraction == nil, !isRetracting, !hoverSamples.isPending {
            return
        }
        hoverSamples.submit(point)
    }

    var isHoverPending: Bool { hoverSamples.isPending }

    func flushHover() { hoverSamples.flush() }

    func updateHover(at appKitPoint: CGPoint) {
        guard !isDragging else { return }
        // The handle retracts for a moment after a release. A pointer that
        // returns to a divider meanwhile takes it back at once; otherwise a
        // quick second drag reaches the application's own window edge.
        if isRetracting {
            let point = topLeftPoint(appKitPoint)
            guard hoverBounds?.contains(point) == true, DividerInteractionResolver.resolve(
                at: point, in: boundaries, hitWidth: max(18, configuration.dividerThickness * 3),
                adjacencyTolerance: configuration.adjacencyTolerance, paneGap: configuration.bentoInnerGap
            ) != nil else { return }
            isRetracting = false
        }
        guard !boundaries.isEmpty else {
            hoveredInteraction = nil
            handlePanel?.orderOut(nil)
            return
        }
        let point = topLeftPoint(appKitPoint)
        let hitWidth = max(18, configuration.dividerThickness * 3)
        guard hoverBounds?.contains(point) == true, let interaction = DividerInteractionResolver.resolve(
            at: point,
            in: boundaries,
            hitWidth: hitWidth,
            adjacencyTolerance: configuration.adjacencyTolerance,
            paneGap: configuration.bentoInnerGap
        ) else {
            hoveredInteraction = nil
            handlePanel?.orderOut(nil)
            return
        }

        hoveredInteraction = interaction
        presentHandle(for: interaction, near: point, active: false)
    }

    private func candidates(for interaction: DividerInteraction, forceRead: Bool = false) -> [BTRect]? {
        let now = coverageTime()
        if !forceRead, let coverCache, coverCache.interaction == interaction, now - coverCache.time < 0.15 {
            return coverCache.candidates
        }
        let managed = managedWindowIDs[interaction.displayID] ?? interaction.affectedWindowIDs
        let candidates = stackProvider?(managed).map {
            DividerSeamCoverage.frontCandidates(
                stack: $0, ownProcess: ownProcess, managed: managed,
                seamParticipants: interaction.affectedWindowIDs,
                handleLayer: DividerHandlePanel.windowLevel.rawValue
            )
        }
        coverCache = (interaction, candidates, now)
        return candidates
    }

    private func coverage(
        for interaction: DividerInteraction, near point: BTPoint, active: Bool, candidates: [BTRect]?
    ) -> HandleCoverage? {
        guard let candidates else { return HandleCoverage() }
        let hitWidth = max(18, configuration.dividerThickness * 3)
        if let center = junctionCenter(for: interaction) {
            guard let room = DividerSeamCoverage.armRoom(
                center: center, acquisition: DividerHandleGeometry.junctionAcquisitionFrame(center: center),
                hitWidth: hitWidth, candidates: candidates
            ) else {
                // Keep the input window through mouse-up even if a cover reaches the centre.
                return active ? HandleCoverage(armRoom: [.up: 0, .down: 0, .left: 0, .right: 0]) : nil
            }
            var available: [DividerHandleArm: Double] = [.up: room.up, .down: room.down, .left: room.left, .right: room.right]
            // Junction input occupies the complete rectangular panel. A cover
            // beside both arms can still reach its corner, so bound that frame
            // before deriving either the resting or stretched shape.
            let frame = handleFrame(for: interaction, near: point, active: true, armRoom: available)
            for cover in candidates where (cover.intersection(frame)?.area ?? 0) > 0 {
                if cover.maxY <= center.y { available[.up] = min(available[.up]!, center.y - cover.maxY) }
                if cover.minY >= center.y { available[.down] = min(available[.down]!, cover.minY - center.y) }
                if cover.maxX <= center.x { available[.left] = min(available[.left]!, center.x - cover.maxX) }
                if cover.minX >= center.x { available[.right] = min(available[.right]!, cover.minX - center.x) }
            }
            return HandleCoverage(armRoom: available)
        }
        guard let boundary = interaction.boundaries.first else { return nil }
        let span = (boundary.spanStart + 8)...(boundary.spanEnd - 8)
        let band = DividerSeamCoverage.band(axis: boundary.axis, coordinate: boundary.coordinate, span: span, hitWidth: hitWidth)
        let segments = DividerSeamCoverage.exposedSegments(span: span, axis: boundary.axis, band: band, candidates: candidates)
        let position = boundary.axis == .vertical ? point.y : point.x
        if let segment = DividerSeamCoverage.segment(containing: position, in: segments) {
            return HandleCoverage(exposedSpan: segment)
        }
        guard active else { return nil }
        // A drag retains its input target. Use the nearest remaining segment;
        // if none remains, retain a 24-point knob at the clamped pointer.
        let nearest = segments.min { lhs, rhs in
            abs(position - min(max(position, lhs.lowerBound), lhs.upperBound))
                < abs(position - min(max(position, rhs.lowerBound), rhs.upperBound))
        }
        let clamped = min(max(position, span.lowerBound), span.upperBound)
        return HandleCoverage(exposedSpan: nearest ?? clamped...clamped)
    }

    private func presentHandle(for interaction: DividerInteraction, near point: BTPoint, active: Bool) {
        guard let mainFrame = NSScreen.screens.first?.frame else { return }
        let candidates = active ? gestureCandidates : candidates(for: interaction)
        guard let coverage = coverage(for: interaction, near: point, active: active, candidates: candidates) else {
            hoveredInteraction = nil
            handlePanel?.orderOut(nil)
            return
        }
        let topLeftFrame = handleFrame(
            for: interaction, near: point, active: active,
            exposedSpan: coverage.exposedSpan, armRoom: coverage.armRoom
        )
        let appKitFrame = panelFrameTransform(CoordinateConverter.toAppKit(topLeftFrame, mainScreenFrame: mainFrame))
        guard active || !isCovered(topLeftFrame: topLeftFrame, appKitFrame: appKitFrame, useFallback: candidates == nil) else {
            hoveredInteraction = nil
            handlePanel?.orderOut(nil)
            return
        }
        let panel: DividerHandlePanel
        let mode = handleMode(
            for: interaction,
            topLeftFrame: topLeftFrame,
            mainScreenFrame: mainFrame, exposedSpan: coverage.exposedSpan, armRoom: coverage.armRoom
        )
        let trackRoom = handleTrackRoom(
            for: interaction, topLeftFrame: topLeftFrame,
            exposedSpan: coverage.exposedSpan, armRoom: coverage.armRoom
        )
        if let existing = handlePanel {
            panel = existing
            panel.configure(mode: mode, thickness: configuration.dividerThickness, trackRoom: trackRoom)
            if panel.overlayAppearance != configuration.overlayAppearance {
                panel.overlayAppearance = configuration.overlayAppearance
            }
            // The accepted divider coordinate moves immediately. Only the
            // decoration inside this frame animates its length.
            // During a gesture only the drawing moves; after release, even
            // while previews wait for the windows to land, the real handle
            // follows the hover so a click lands on it.
            if isDragging, dragOverlay.isVisible {
                panel.setDrawingFrame(appKitFrame)
            } else {
                panel.setFrame(appKitFrame, display: false)
            }
        } else {
            panel = DividerHandlePanel(frame: appKitFrame, mode: mode, thickness: configuration.dividerThickness)
            panel.configure(mode: mode, thickness: configuration.dividerThickness, trackRoom: trackRoom)
            if panel.overlayAppearance != configuration.overlayAppearance {
                panel.overlayAppearance = configuration.overlayAppearance
            }
            panel.onBegin = { [weak self] in self?.beginHoveredGesture() }
            panel.onDrag = { [weak self] point in self?.drag(to: point) }
            panel.onEnd = { [weak self] in self?.end(at: NSEvent.mouseLocation) }
            panel.onExit = { [weak self] in
                guard let self, !self.isDragging else { return }
                self.queueHover(at: self.mouseLocation())
            }
            handlePanel = panel
        }
        panel.setActive(
            active,
            animated: panel.isActive != active
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        if !panel.isVisible || !active { panel.orderFrontRegardless() }
        panel.ignoresMouseEvents = false
    }

    func beginHoveredGesture() {
        flushHover()
        guard let interaction = hoveredInteraction else { return }
        beginGesture(interaction: interaction, at: currentMousePoint())
    }

    func beginGesture(interaction: DividerInteraction, at point: BTPoint) {
        gestureWillBeginHandler?()
        releaseVerificationTask?.cancel()
        releaseVerificationTask = nil
        guard let mainFrame = NSScreen.screens.first?.frame,
              let workArea = coordinator.system.workArea(for: interaction.displayID),
              let windows = try? coordinator.system.visibleWindows()
        else {
            handlePanel?.setActive(false, animated: false)
            return
        }
        let candidates = candidates(for: interaction, forceRead: true)
        guard let coverage = coverage(for: interaction, near: point, active: false, candidates: candidates) else {
            hoveredInteraction = nil
            handlePanel?.setActive(false, animated: false)
            handlePanel?.orderOut(nil)
            return
        }
        let topLeftFrame = handleFrame(
            for: interaction, near: point, active: false,
            exposedSpan: coverage.exposedSpan, armRoom: coverage.armRoom
        )
        let appKitFrame = CoordinateConverter.toAppKit(topLeftFrame, mainScreenFrame: mainFrame)
        guard !isCovered(topLeftFrame: topLeftFrame, appKitFrame: appKitFrame, useFallback: candidates == nil) else {
            hoveredInteraction = nil
            handlePanel?.setActive(false, animated: false)
            handlePanel?.orderOut(nil)
            return
        }

        let state = bentoStateProvider?(interaction.displayID)
        let affected: Set<WindowID>
        if interaction.isBento, let rootIDs = state?.root?.windowIDs {
            let branchIDs = Set(interaction.boundaries.compactMap(\.branchID))
            affected = Set(rootIDs.filter { id in
                interaction.boundaries.contains { boundary in
                    guard let branchID = boundary.branchID,
                          branchIDs.contains(branchID)
                    else { return false }
                    return boundary.beforeWindowIDs.contains(id) || boundary.afterWindowIDs.contains(id)
                }
            })
        } else {
            affected = interaction.affectedWindowIDs
        }
        guard !affected.isEmpty,
              case var .started(newTransaction) = coordinator.beginTransaction(windowIDs: affected)
        else {
            handlePanel?.setActive(false, animated: false)
            return
        }

        gestureCandidates = candidates
        activeInteraction = interaction
        baselineInteraction = interaction
        isDragging = true
        installEscapeMonitor()
        baselineWindows = Self.holdingFixedSizes(windows)
        displayBounds = workArea
        startPoint = point
        baselineBentoState = state
        proposedBentoState = state
        latestPlacements = newTransaction.proposedPlacements
        guard case .accepted = coordinator.preview(
            transaction: &newTransaction,
            placements: latestPlacements
        ) else {
            clearGesture()
            return
        }
        transaction = newTransaction
        if configuration.resizeFeedbackMode == .live, !holdsContinuousWrites {
            // Live ticks share one write session: per-application setup runs
            // once per gesture instead of once per display frame.
            coordinator.system.beginContinuousWrites()
            holdsContinuousWrites = true
        }
        if let startPoint { presentHandle(for: interaction, near: startPoint, active: true) }
        displayTicks.start(
            on: handlePanel?.contentView,
            resize: configuration.resizeFeedbackMode == .live ? .divider : nil
        ) { [weak self] in
            self?.displayTick()
        }
        // Both modes draw the active handle in the click-through overlay and
        // keep the input panel still. Moving the panel that owns the drag on
        // every tick made Chromium browsers block their own window writes for
        // 80-150 ms while they were the active application.
        beginOverlayPresentation()
        updateOverlayPresentation {
            dragOverlay.update(previews: configuration.resizeFeedbackMode == .ghost ? latestPlacements : [])
        }
    }

    private func beginOverlayPresentation() {
        finishLanding(fade: false)
        // The previous release may still be fading; its end must not hide
        // this gesture.
        if dragOverlay.isFading { dragOverlay.end() }
        guard !dragOverlay.isVisible, let handlePanel, let displayBounds, let view = visibleHandleView else { return }
        dragOverlay.begin(displayFrame: displayBounds, below: handlePanel,
                          appearance: configuration.overlayAppearance, windows: baselineWindows)
        handlePanel.setDrawingFrame(handlePanel.frame)
        handlePanel.setLensHidden(true)
        view.drawingSink = { [weak self] _ in
            guard let self, !self.isUpdatingOverlayPresentation else { return }
            self.updateOverlayPresentation {}
        }
    }

    /// A pointer tick, stretch step, or settings update publishes one complete
    /// drawing sample to the overlay. Sinks during the batch wait for its final limit and frame.
    private func updateOverlayPresentation(_ updates: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isUpdatingOverlayPresentation = true
        updates()
        if let drawing = visibleHandleView?.drawingState { dragOverlay.update(knob: drawing) }
        isUpdatingOverlayPresentation = false
        overlayPresentationCount += 1
        CATransaction.commit()
    }

    /// A fixed-size window's pane cannot become smaller than the window, so
    /// the divider stops before the window would cover its neighbour.
    static func holdingFixedSizes(_ windows: [WindowSnapshot]) -> [WindowSnapshot] {
        windows.map { window in
            guard !window.constraints.isResizable else { return window }
            var held = window
            held.constraints.minimumSize = BTSize(
                width: max(window.constraints.minimumSize.width, window.frame.size.width),
                height: max(window.constraints.minimumSize.height, window.frame.size.height))
            return held
        }
    }

    /// A fixed-size window, such as a Calculator tab, keeps its size,
    /// centred in its new pane; asking it to fill the pane would fail the
    /// whole commit.
    static func keepingFixedSizes(_ placements: [Placement], windows: [WindowSnapshot]) -> [Placement] {
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return placements.map { placement in
            guard let window = byID[placement.windowID], !window.constraints.isResizable else { return placement }
            let size = window.frame.size
            let pane = placement.frame
            return Placement(windowID: placement.windowID, frame: BTRect(
                x: pane.minX + max(0, ((pane.size.width - size.width) / 2).rounded(.down)),
                y: pane.minY + max(0, ((pane.size.height - size.height) / 2).rounded(.down)),
                width: size.width, height: size.height))
        }
    }

    private(set) var landingTask: Task<Void, Never>?

    private func holdPreviewsUntilWindowsLand(_ placements: [Placement]) {
        let targets = Dictionary(placements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { _, last in last })
        let baseline = Dictionary(baselineWindows.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        // Most applications apply the commit before it returns.
        guard !windowsHaveLanded(targets, baseline: baseline) else {
            endOverlayPresentation()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        handlePanel?.restoreDrawingFrame()
        dragOverlay.releaseKnob()
        CATransaction.commit()
        let deadline = timerClock.now.advanced(by: .milliseconds(250))
        let timerClock = timerClock
        landingTask?.cancel()
        landingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await timerClock.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled else { return }
                if self.windowsHaveLanded(targets, baseline: baseline) || timerClock.now >= deadline {
                    self.finishLanding(fade: true)
                    return
                }
            }
        }
    }

    /// Prefers WindowServer frames: an application such as a Chromium
    /// browser reports its new Accessibility frame before it draws there.
    /// An application that resizes in steps lands near its target. A frame
    /// still at the window's baseline has not landed, even when it is that
    /// near: the window has not drawn the commit yet.
    /// A window that cannot be read has not landed; the hold's deadline
    /// still ends the wait.
    func windowsHaveLanded(_ targets: [WindowID: BTRect], baseline: [WindowID: BTRect]) -> Bool {
        let ids = Set(targets.keys)
        let frames: [WindowID: BTRect]
        if let shown = (coordinator.system as? any WindowStackReading)?.windowServerFrames(for: ids) {
            frames = shown
        } else if let targeted = coordinator.system as? any TargetedWindowSystem {
            guard let snapshots = try? targeted.windowSnapshots(ids: ids) else { return false }
            frames = Dictionary(snapshots.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        } else {
            // Without a way to read frames there is nothing to wait for.
            return true
        }
        return targets.allSatisfy { id, target in
            guard let frame = frames[id] else { return false }
            if frame.approximatelyEquals(target, tolerance: 2) { return true }
            if let old = baseline[id], frame.approximatelyEquals(old, tolerance: 2) { return false }
            return SteppedSizeAcceptance.evaluate(requested: target, actual: frame) != .rejected
        }
    }

    /// Ends a landing hold: fades the previews, or removes them at once when
    /// a new gesture needs the overlay.
    private func finishLanding(fade: Bool) {
        guard let task = landingTask else { return }
        task.cancel()
        landingTask = nil
        if fade { dragOverlay.fadeOut() } else { dragOverlay.end() }
    }

    private func endOverlayPresentation() {
        // Ending the presentation ends any landing hold, so its poll never
        // outlives the overlay, for example after hideAndCancel.
        landingTask?.cancel()
        landingTask = nil
        guard dragOverlay.isVisible else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        handlePanel?.restoreDrawingFrame()
        dragOverlay.end()
        CATransaction.commit()
    }

    func drag(to appKitPoint: CGPoint) {
        latestDragPoint = appKitPoint
        hasPendingDisplayUpdate = true
    }

    func displayTick() {
        // A tick also completes a growing window that trailed the last sample.
        guard hasPendingDisplayUpdate || (configuration.resizeFeedbackMode == .live && transaction?.hasTrailingWrites == true),
              let latestDragPoint else { return }
        hasPendingDisplayUpdate = false
        let previousWrites = transaction?.liveWriteCount ?? 0
        displayTicks.consumeSample(lagging: transaction?.liveWriteCount == previousWrites
                                   ? nil : transaction?.hasLaggingReadback) {
            applyDrag(to: latestDragPoint, validateParticipants: false)
        }
    }

    private func applyDrag(to appKitPoint: CGPoint, validateParticipants: Bool, minimumCorrections: Int = 0) {
        guard let interaction = baselineInteraction, let startPoint, let displayBounds, var transaction else { return }
        // Resize Preview writes no window before release, and a window-list
        // refresh already cancels a gesture whose window closed. So only the
        // release reads every participant, not each display frame.
        guard configuration.resizeFeedbackMode == .live || !validateParticipants || activeParticipantsArePresent() else {
            cancelActiveGesture()
            return
        }
        let point = topLeftPoint(appKitPoint)
        var placements: [Placement]
        let proposedInteraction: DividerInteraction
        var proposedState = proposedBentoState
        var limit = DragLimit()

        if interaction.isBento, let baselineBentoState {
            let coordinates = interaction.branchCoordinates(from: startPoint, to: point)
            let constraints = Dictionary(uniqueKeysWithValues: baselineWindows.map { ($0.id, $0.constraints) })
            guard let result = BentoResizeEngine().resize(
                state: baselineBentoState,
                branchCoordinates: coordinates,
                in: displayBounds,
                constraints: constraints
            ) else { return }
            let affected = Set(transaction.baselineFrames.keys)
            placements = result.placements.filter { affected.contains($0.windowID) }
            let updatedBoundaries = result.state.boundaries(
                in: displayBounds,
                displayID: interaction.displayID
            )
            let byBranch = Dictionary(uniqueKeysWithValues: updatedBoundaries.compactMap { boundary in
                boundary.branchID.map { ($0, boundary) }
            })
            let participating = interaction.boundaries.compactMap { boundary in
                boundary.branchID.flatMap { byBranch[$0] }
            }
            guard participating.count == interaction.boundaries.count else {
                cancelActiveGesture()
                return
            }
            proposedInteraction = DividerInteraction(
                boundaries: participating.sorted { $0.id < $1.id },
                kind: interaction.kind
            )
            proposedState = result.state
            for boundary in participating {
                guard let branchID = boundary.branchID, let requested = coordinates[branchID],
                      abs(requested - boundary.coordinate) > 0.5 else { continue }
                if boundary.axis == .vertical { limit.width = true } else { limit.height = true }
                limit.blockedTowardPositive = requested > boundary.coordinate
            }
        } else {
            guard let boundary = interaction.boundaries.first else { return }
            let delta = boundary.axis == .vertical ? point.x - startPoint.x : point.y - startPoint.y
            guard let result = LinkedResizeEngine(tolerance: configuration.adjacencyTolerance).resize(
                boundary: boundary, delta: delta, windows: baselineWindows, bounds: displayBounds
            ) else { return }
            placements = result.placements
            if abs(result.appliedDelta - delta) > 0.5 {
                if boundary.axis == .vertical { limit.width = true } else { limit.height = true }
                limit.blockedTowardPositive = delta > result.appliedDelta
            }
            var moved = boundary
            moved.coordinate += result.appliedDelta
            proposedInteraction = DividerInteraction(boundaries: [moved], kind: interaction.kind)
        }
        placements = Self.keepingFixedSizes(placements, windows: baselineWindows)

        switch configuration.resizeFeedbackMode {
        case .ghost:
            guard case .accepted = coordinator.preview(
                transaction: &transaction,
                placements: placements
            ) else {
                self.transaction = transaction
                return
            }
            latestPlacements = placements
            proposedBentoState = proposedState
            self.transaction = transaction
            activeInteraction = proposedInteraction
            reportLiveBentoState(interaction)
            beginOverlayPresentation()
            updateOverlayPresentation {
                presentHandle(for: proposedInteraction, near: point, active: true)
                handlePanel?.setLimit(limit)
                dragOverlay.update(
                    previews: placements,
                    limitedWindowIDs: ResizeLimits.windowsAtMinimum(
                        placements, windows: baselineWindows, widthLimited: limit.width, heightLimited: limit.height
                    )
                )
            }
        case .live:
            let sentBefore = transaction.lastAppliedFrames
            switch coordinator.applyLive(
                transaction: &transaction,
                placements: placements,
                validateParticipants: validateParticipants
            ) {
            case .applied:
                latestPlacements = placements
                proposedBentoState = proposedState
                activeInteraction = proposedInteraction
                self.transaction = transaction
                reportLiveBentoState(interaction)
                // Only a window written on this tick gives new refusal
                // evidence; a release writes every window.
                let written = validateParticipants ? Set(placements.map(\.windowID))
                    : Set(transaction.lastAppliedFrames.filter { sentBefore[$0.key] != $0.value }.keys)
                let refused = recordRefusedMinimums(placements, written: written)
                if refused.width || refused.height {
                    if validateParticipants {
                        // Correcting one axis can establish the other axis's
                        // minimum. Allow two new-constraint solves at release;
                        // further changes restore the gesture checkpoint.
                        guard minimumCorrections < 2 else {
                            cancelActiveGesture()
                            return
                        }
                        applyDrag(to: appKitPoint, validateParticipants: true, minimumCorrections: minimumCorrections + 1)
                        return
                    }
                    // The application held its size: the next sample uses that
                    // minimum and the handle turns orange.
                    limit.width = limit.width || refused.width
                    limit.height = limit.height || refused.height
                    limit.blockedTowardPositive = refused.width ? point.x > startPoint.x : point.y > startPoint.y
                }
                if validateParticipants, minimumCorrections > 0 {
                    // A final correction may first cross another limit before
                    // two samples can establish it. Do not commit that overlap.
                    guard let targeted = coordinator.system as? any TargetedWindowSystem,
                          let actual = try? targeted.windowSnapshots(ids: Set(placements.map(\.windowID))),
                          placements.allSatisfy({ placement in
                              actual.contains { $0.id == placement.windowID && $0.frame.approximatelyEquals(placement.frame, tolerance: 2) }
                          }) else {
                        cancelActiveGesture()
                        return
                    }
                }
                updateOverlayPresentation {
                    presentHandle(for: proposedInteraction, near: point, active: true)
                    handlePanel?.setLimit(limit)
                }
            case .failed:
                if minimumCorrections > 0 {
                    cancelActiveGesture()
                    return
                }
                // A transient rejection keeps the gesture alive; the next drag
                // sample proposes fresh placements.
                self.transaction = transaction
                if !activeParticipantsArePresent() { cancelActiveGesture() }
                return
            case .degraded:
                reportRollbackFailure(displayID: interaction.displayID, outcome: coordinator.cancel(transaction: transaction))
                clearGesture()
                return
            }
        }
    }

    func end(at releasePoint: CGPoint? = nil) {
        let wasDragging = isDragging
        // Release bypasses display coalescing and applies the exact pointer.
        if let point = releasePoint ?? latestDragPoint, wasDragging {
            latestDragPoint = point
            hasPendingDisplayUpdate = false
            applyDrag(to: point, validateParticipants: true)
        }
        guard let interaction = activeInteraction, var transaction else {
            // The release sample can cancel the gesture, for example when a
            // participant closed. That cancel already cleared the gesture and
            // started the handle's retraction; a second clear would end it.
            if isDragging || !wasDragging { clearGesture() }
            return
        }
        let succeeded: Bool
        switch configuration.resizeFeedbackMode {
        case .ghost:
            // History records the release once, after any correction, so a
            // failed release leaves Restore unchanged.
            var outcome = coordinator.commit(transaction: &transaction, placements: latestPlacements, recordHistory: false)
            // The preview cannot show a minimum an application never
            // reported. The commit reads each window back, so a refused size
            // is measured at once; the layout is solved again with it.
            var corrections = 0
            // Each commit is measured against the frames before it: the
            // baseline, then the previous commit's readback.
            var preceding = transaction.baselineFrames.mapValues(\.size)
            while outcome.isApplied, corrections < 2, learnCommittedMinimums(preceding: &preceding),
                  let point = latestDragPoint {
                corrections += 1
                self.transaction = transaction
                applyDrag(to: point, validateParticipants: true)
                // The correction was cancelled, for example because a window
                // could not be read. The first commit is undone below.
                guard let corrected = self.transaction else {
                    outcome = .failed(reason: "The layout changed while the release was corrected.")
                    break
                }
                transaction = corrected
                outcome = coordinator.commit(transaction: &transaction, placements: latestPlacements, recordHistory: false)
            }
            succeeded = outcome.isApplied
            if succeeded {
                let recorded = coordinator.recordHistory(of: transaction)
                if !interaction.isBento {
                    scheduleReleaseVerification(baseline: transaction.baselineFrames, history: recorded)
                }
            }
            // A failed correction can follow a commit that already moved the
            // windows; return them all to the baseline.
            if case .degraded = outcome {
                reportRollbackFailure(displayID: interaction.displayID, outcome: coordinator.cancel(transaction: transaction))
            } else if !succeeded, corrections > 0 {
                reportRollbackFailure(displayID: interaction.displayID, outcome: coordinator.restoreBaseline(of: transaction))
            }
        case .live:
            var appliedFinalPlacement = true
            if transaction.needsLiveRestore
                || Dictionary(uniqueKeysWithValues: latestPlacements.map { ($0.windowID, $0.frame) }) != transaction.lastAppliedFrames {
                appliedFinalPlacement = coordinator.applyLive(transaction: &transaction, placements: latestPlacements).isApplied
            }
            if appliedFinalPlacement {
                let recorded = coordinator.finishLive(transaction: transaction)
                succeeded = transaction.hasLiveChanges
                // A release shortly after the first held tick cannot prove a
                // refusal yet; the delayed check covers it.
                if succeeded, !interaction.isBento {
                    scheduleReleaseVerification(baseline: transaction.baselineFrames, history: recorded)
                }
            } else {
                reportRollbackFailure(displayID: interaction.displayID, outcome: coordinator.cancel(transaction: transaction))
                succeeded = false
            }
        }
        if succeeded {
            let frames = Dictionary(uniqueKeysWithValues: latestPlacements.map { ($0.windowID, $0.frame) })
            if interaction.isBento, let proposedBentoState {
                bentoStateChangedHandler?(interaction.displayID, proposedBentoState, frames, transaction.baselineFrames)
            }
            layoutChangedHandler?(interaction.displayID, frames)
        }
        // A correction cancelled inside applyDrag already cleared the gesture
        // and started the handle's retraction; a second clear would end the
        // quick re-grab window early.
        if activeInteraction != nil { clearGesture(committed: succeeded) }
    }

    private func reportLiveBentoState(_ interaction: DividerInteraction) {
        guard interaction.isBento, let proposedBentoState, let displayBounds else { return }
        reportedLiveBentoState = true
        bentoStateLiveHandler?(interaction.displayID, proposedBentoState, displayBounds)
    }

    /// Learns a held size for this gesture only, by the shared evidence rule:
    /// each readback is compared with the size before its write. An axis
    /// that shrank toward its request and stopped short of it is a refusal
    /// once a later tick still holds it, at least `provenRefusalFloor` later.
    /// An axis that kept its size can be a size the application applies
    /// later, so it is a refusal only after it held for
    /// `WindowMinimumSizeLearner.clampConfirmationDelay`.
    private func recordRefusedMinimums(_ placements: [Placement], written: Set<WindowID>) -> (width: Bool, height: Bool) {
        let baseline = Dictionary(baselineWindows.map { ($0.id, $0.frame.size) }, uniquingKeysWith: { first, _ in first })
        let shrinking = placements.filter { placement in
            guard let start = baseline[placement.windowID] else { return false }
            return placement.frame.size.width < start.width - 2 || placement.frame.size.height < start.height - 2
        }
        let shrinkingIDs = Set(shrinking.map(\.windowID))
        // Every written window gets a new preceding size. Without a readback
        // it falls back to its baseline, as at the start of the gesture.
        for id in written.subtracting(shrinkingIDs) {
            precedingSizes[id] = coordinator.system.measuredFrameAfterWrite(for: id)?.size
        }
        heldAxes = heldAxes.filter { shrinkingIDs.contains($0.key) }
        guard !shrinking.isEmpty else {
            heldAxes = [:]
            return (false, false)
        }
        // An application clamps a size while it handles the write, so the
        // frame read back right after the write is the refusal evidence. A
        // later read can still show a frame the application has not finished
        // moving, which a slow drag would mistake for a held minimum.
        var actualSizes: [WindowID: BTSize] = [:]
        let sampled = shrinkingIDs.intersection(written)
        for id in sampled {
            if let size = coordinator.system.measuredFrameAfterWrite(for: id)?.size { actualSizes[id] = size }
        }
        let unread = sampled.subtracting(actualSizes.keys)
        if !unread.isEmpty {
            guard let targeted = coordinator.system as? any TargetedWindowSystem,
                  let actual = try? targeted.windowSnapshots(ids: unread)
            else {
                heldAxes = [:]
                for id in unread { precedingSizes[id] = nil }
                return (false, false)
            }
            for snapshot in actual where actualSizes[snapshot.id] == nil { actualSizes[snapshot.id] = snapshot.frame.size }
        }
        let now = clock()
        func held(_ previous: HeldAxis?, requested: Double, before: Double, actual: Double, proven: Double?) -> HeldAxis? {
            guard actual > requested + 2 else { return nil }
            if let proven { return HeldAxis(length: proven, proven: true, ticks: 1, since: now) }
            // A window that grew shows no refusal of this write.
            guard abs(actual - before) <= 2 else { return nil }
            if var previous, abs(previous.length - actual) <= 1 {
                previous.ticks += 1
                return previous
            }
            return HeldAxis(length: actual, proven: false, ticks: 1, since: now)
        }
        func refusal(_ axis: HeldAxis?) -> Double? {
            guard let axis else { return nil }
            let age = now - axis.since
            let confirmed = (axis.proven && axis.ticks >= 2 && age >= Self.provenRefusalFloor)
                || age >= WindowMinimumSizeLearner.clampConfirmationDelay
            return confirmed ? axis.length : nil
        }
        var refused = (width: false, height: false)
        // A window not written on this tick keeps its evidence: its readback
        // is the evidence already counted.
        for placement in shrinking where written.contains(placement.windowID) {
            let id = placement.windowID
            guard let size = actualSizes[id] else {
                heldAxes[id] = nil
                precedingSizes[id] = nil
                continue
            }
            let before = precedingSizes[id] ?? baseline[id] ?? size
            precedingSizes[id] = size
            let proven = WindowMinimumSizeLearner.provenMinimum(
                requested: placement.frame.size, previous: before, actual: size
            )
            // A junction can keep shrinking one axis while the other grows.
            // Refusal evidence belongs to each axis, not the complete size.
            let width = held(heldAxes[id]?.width, requested: placement.frame.size.width,
                             before: before.width, actual: size.width, proven: proven.width)
            let height = held(heldAxes[id]?.height, requested: placement.frame.size.height,
                              before: before.height, actual: size.height, proven: proven.height)
            heldAxes[id] = width == nil && height == nil ? nil : (width, height)
            guard let index = baselineWindows.firstIndex(where: { $0.id == id }) else { continue }
            var minimum = baselineWindows[index].constraints.minimumSize
            if let length = refusal(width), length > minimum.width {
                minimum.width = length
                refused.width = true
            }
            if let length = refusal(height), length > minimum.height {
                minimum.height = length
                refused.height = true
            }
            baselineWindows[index].constraints.minimumSize = minimum
        }
        return refused
    }

    /// Records each size a committed window refused as its minimum for this
    /// gesture. Returns true when a minimum changed. Only an axis that shrank
    /// from `preceding` toward its request and stopped short of it is a
    /// refusal. A window that kept its size, or grew, can still apply this
    /// write, or an earlier one, later; it gives no evidence and no
    /// correction. Updates `preceding` to the frames read back.
    private func learnCommittedMinimums(preceding: inout [WindowID: BTSize]) -> Bool {
        var learned = false
        for placement in latestPlacements {
            guard let actual = coordinator.system.measuredFrameAfterWrite(for: placement.windowID)?.size else { continue }
            defer { preceding[placement.windowID] = actual }
            guard let before = preceding[placement.windowID],
                  let index = baselineWindows.firstIndex(where: { $0.id == placement.windowID }) else { continue }
            let proven = WindowMinimumSizeLearner.provenMinimum(
                requested: placement.frame.size, previous: before, actual: actual
            )
            var minimum = baselineWindows[index].constraints.minimumSize
            if let width = proven.width, width > minimum.width + 0.5 {
                minimum.width = width
                learned = true
            }
            if let height = proven.height, height > minimum.height + 0.5 {
                minimum.height = height
                learned = true
            }
            baselineWindows[index].constraints.minimumSize = minimum
        }
        return learned
    }

    /// A native linked release has no settlement. A window that kept or grew
    /// its size on the release write can still apply its size late, so it
    /// is read again once `WindowMinimumSizeLearner.clampConfirmationDelay`
    /// has passed. A length still held then, in the frame read back at
    /// release, is a refusal: the release is solved again once with it, or
    /// returns to the baseline when no contained layout fits. A window whose
    /// frame matches neither its readback nor its placement, for example
    /// after the user moved or resized it, ends the check. The correction adds no Undo
    /// entry, and the rollback removes the release's entry, `history`.
    private func scheduleReleaseVerification(baseline: [WindowID: BTRect], history: [WindowID: BTRect]) {
        guard let boundary = baselineInteraction?.boundaries.first, let startPoint, let displayBounds,
              let dragPoint = latestDragPoint else { return }
        let committed = Dictionary(latestPlacements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first })
        var released: [WindowID: BTRect] = [:]
        for id in committed.keys {
            if let frame = coordinator.system.measuredFrameAfterWrite(for: id) { released[id] = frame }
        }
        let unread = Set(committed.keys).subtracting(released.keys)
        if !unread.isEmpty, let targeted = coordinator.system as? any TargetedWindowSystem,
           let read = try? targeted.windowSnapshots(ids: unread) {
            for snapshot in read { released[snapshot.id] = snapshot.frame }
        }
        func larger(_ frame: BTRect, than placement: BTRect) -> Bool {
            frame.size.width > placement.size.width + 2 || frame.size.height > placement.size.height + 2
        }
        guard released.contains(where: { id, frame in committed[id].map { larger(frame, than: $0) } ?? false }) else { return }
        let point = topLeftPoint(dragPoint)
        let delta = boundary.axis == .vertical ? point.x - startPoint.x : point.y - startPoint.y
        let windows = baselineWindows
        let generations = Dictionary(uniqueKeysWithValues: committed.keys.map { ($0, coordinator.mutationGeneration(for: $0)) })
        let tolerance = configuration.adjacencyTolerance
        releaseVerificationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(WindowMinimumSizeLearner.clampConfirmationDelay))
            guard let self, !Task.isCancelled, !self.isDragging,
                  generations.allSatisfy({ self.coordinator.mutationGeneration(for: $0.key) == $0.value }),
                  let targeted = self.coordinator.system as? any TargetedWindowSystem,
                  let actual = try? targeted.windowSnapshots(ids: Set(committed.keys)),
                  actual.count == committed.count,
                  // Any other frame is a change since the release, for
                  // example a move or resize by the user.
                  actual.allSatisfy({ window in
                      released[window.id]?.approximatelyEquals(window.frame, tolerance: 2) == true
                          || committed[window.id]?.approximatelyEquals(window.frame, tolerance: 2) == true
                  })
            else { return }
            var corrected = windows
            var refused = false
            for window in actual {
                guard let frame = committed[window.id], let before = released[window.id]?.size,
                      let index = corrected.firstIndex(where: { $0.id == window.id }) else { continue }
                var minimum = corrected[index].constraints.minimumSize
                let size = window.frame.size
                if size.width > frame.size.width + 2, abs(size.width - before.width) <= 2 {
                    minimum.width = max(minimum.width, size.width)
                    refused = true
                }
                if size.height > frame.size.height + 2, abs(size.height - before.height) <= 2 {
                    minimum.height = max(minimum.height, size.height)
                    refused = true
                }
                corrected[index].constraints.minimumSize = minimum
            }
            guard refused else { return }
            if let result = LinkedResizeEngine(tolerance: tolerance).resize(
                boundary: boundary, delta: delta, windows: corrected, bounds: displayBounds
            ) {
                let placements = Self.keepingFixedSizes(result.placements, windows: corrected)
                if Self.isContained(placements, in: displayBounds), Self.respectsMinimums(placements, of: corrected),
                   self.coordinator.applyPlacements(placements, recordHistory: false).isApplied {
                    self.layoutChangedHandler?(boundary.displayID, Dictionary(
                        placements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first }))
                    return
                }
            }
            let restored = self.coordinator.applyPlacements(
                baseline.map { Placement(windowID: $0.key, frame: $0.value) }, recordHistory: false
            )
            if restored.isApplied { self.coordinator.discardHistory(history) }
            self.reportRollbackFailure(displayID: boundary.displayID, outcome: restored)
            self.layoutChangedHandler?(boundary.displayID, baseline)
        }
    }

    /// True when every placement lies inside `bounds` and no two overlap.
    static func isContained(_ placements: [Placement], in bounds: BTRect) -> Bool {
        let inside = placements.allSatisfy { placement in
            placement.frame.minX >= bounds.minX - 0.5 && placement.frame.minY >= bounds.minY - 0.5
                && placement.frame.maxX <= bounds.maxX + 0.5 && placement.frame.maxY <= bounds.maxY + 0.5
        }
        let frames = Dictionary(placements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first })
        return inside && BentoLayoutVerifier.overlappingWindowIDs(frames).isEmpty
    }

    /// True when no resizable window is placed below its minimum size. A
    /// boundary clamped against an impossible minimum yields such a frame.
    static func respectsMinimums(_ placements: [Placement], of windows: [WindowSnapshot]) -> Bool {
        placements.allSatisfy { placement in
            guard let window = windows.first(where: { $0.id == placement.windowID }),
                  window.constraints.isResizable else { return true }
            return placement.frame.size.width >= window.constraints.minimumSize.width - 0.5
                && placement.frame.size.height >= window.constraints.minimumSize.height - 0.5
        }
    }

    func cancelActiveGesture() {
        if let transaction {
            let outcome = coordinator.cancel(transaction: transaction)
            if let displayID = activeInteraction?.displayID {
                reportRollbackFailure(displayID: displayID, outcome: outcome)
            }
        }
        clearGesture()
    }

    private func reportRollbackFailure(displayID: DisplayID, outcome: WindowMutationOutcome) {
        guard case let .degraded(reason) = outcome else { return }
        rollbackFailureHandler?(displayID, reason)
    }

    private func clearGesture(committed: Bool = false) {
        let wasDragging = isDragging
        if reportedLiveBentoState, !committed, let baselineBentoState, let displayBounds,
           let displayID = baselineInteraction?.displayID {
            bentoStateLiveHandler?(displayID, baselineBentoState, displayBounds)
        }
        reportedLiveBentoState = false
        // A committed Ghost Preview keeps its previews over the windows until
        // they land, so a slow application never shows the old frame after
        // the preview is gone.
        if committed, configuration.resizeFeedbackMode == .ghost, dragOverlay.isVisible, !latestPlacements.isEmpty {
            holdPreviewsUntilWindowsLand(latestPlacements)
        } else {
            endOverlayPresentation()
        }
        activeInteraction = nil
        gestureCandidates = nil
        coverCache = nil
        baselineInteraction = nil
        isDragging = false
        transaction = nil
        if holdsContinuousWrites {
            holdsContinuousWrites = false
            coordinator.system.endContinuousWrites()
        }
        baselineWindows = []
        displayBounds = nil
        startPoint = nil
        baselineBentoState = nil
        proposedBentoState = nil
        latestPlacements = []
        latestDragPoint = nil
        hasPendingDisplayUpdate = false
        heldAxes = [:]
        precedingSizes = [:]
        handlePanel?.setLimit(DragLimit())
        displayTicks.stop()
        removeEscapeMonitor()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        isRetracting = wasDragging && !reduceMotion && handlePanel != nil
        handlePanel?.ignoresMouseEvents = true
        handlePanel?.setActive(
            false,
            animated: wasDragging && !reduceMotion
        ) { [weak self] in
            self?.isRetracting = false
            self?.updateHover(at: NSEvent.mouseLocation)
        }
        if handlePanel == nil { updateHover(at: NSEvent.mouseLocation) }
        if wasDragging { gestureEndedHandler?() }
    }

    private func syncHoverMonitoring() {
        if boundaries.isEmpty {
            hoverSamples.cancel()
            if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
            if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
            globalMouseMonitor = nil
            localMouseMonitor = nil
            return
        }
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) {
                [weak self] event in
                MainActor.assumeIsolated {
                    self?.queueHover(at: NSEvent.mouseLocation)
                    if event.type == .leftMouseDown { self?.flushHover() }
                }
            }
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) {
                [weak self] event in
                MainActor.assumeIsolated {
                    self?.queueHover(at: NSEvent.mouseLocation)
                    if event.type == .leftMouseDown { self?.flushHover() }
                }
                return event
            }
        }
    }

    private func installEscapeMonitor() {
        guard globalKeyMonitor == nil, localKeyMonitor == nil else { return }
        globalKeyMonitor = addGlobalKeyMonitor { [weak self] keyCode in
            guard keyCode == 53 else { return }
            self?.cancelActiveGesture()
        }
        localKeyMonitor = addLocalKeyMonitor { [weak self] keyCode in
            guard keyCode == 53 else { return false }
            self?.cancelActiveGesture()
            return true
        }
    }

    private func removeEscapeMonitor() {
        if let globalKeyMonitor { removeKeyMonitor(globalKeyMonitor) }
        if let localKeyMonitor { removeKeyMonitor(localKeyMonitor) }
        globalKeyMonitor = nil
        localKeyMonitor = nil
    }

    func handleFrame(
        for interaction: DividerInteraction,
        near point: BTPoint,
        active: Bool,
        exposedSpan: ClosedRange<Double>? = nil,
        armRoom: [DividerHandleArm: Double] = [:]
    ) -> BTRect {
        let hitWidth = max(18, configuration.dividerThickness * 3)
        if let center = junctionCenter(for: interaction) {
            let hitThickness = DividerHandleGeometry.junctionHitThickness(
                configuration.dividerThickness, useLiquidGlass: configuration.overlayAppearance.useLiquidGlass
            )
            let arms = DividerHandleGeometry.junctionArmLengths(
                center: center,
                boundaries: interaction.boundaries,
                active: active,
                thickness: hitThickness, armRoom: armRoom
            )
            return DividerHandleGeometry.junctionFrame(
                center: center,
                armLengths: arms,
                thickness: hitThickness
            )
        }
        guard let boundary = interaction.boundaries.first else { return .init(x: point.x, y: point.y, width: 1, height: 1) }
        let usableStart = exposedSpan?.lowerBound ?? boundary.spanStart + 8
        let usableEnd = exposedSpan?.upperBound ?? boundary.spanEnd - 8
        let length = max(exposedSpan != nil && active ? 24 : 0, DividerHandleGeometry.straightLength(
            span: usableStart...usableEnd, active: active
        ))
        if usableEnd - usableStart < length {
            let center = min(max(boundary.axis == .vertical ? point.y : point.x, usableStart), usableEnd)
            return boundary.axis == .vertical
                ? BTRect(x: boundary.coordinate - hitWidth / 2, y: center - length / 2, width: hitWidth, height: length)
                : BTRect(x: center - length / 2, y: boundary.coordinate - hitWidth / 2, width: length, height: hitWidth)
        }
        if boundary.axis == .vertical {
            let center = min(max(point.y, usableStart + length / 2), usableEnd - length / 2)
            return BTRect(x: boundary.coordinate - hitWidth / 2, y: center - length / 2, width: hitWidth, height: length)
        }
        let center = min(max(point.x, usableStart + length / 2), usableEnd - length / 2)
        return BTRect(x: center - length / 2, y: boundary.coordinate - hitWidth / 2, width: length, height: hitWidth)
    }

    func handleTrackRoom(
        for interaction: DividerInteraction, topLeftFrame: BTRect,
        exposedSpan: ClosedRange<Double>? = nil, armRoom: [DividerHandleArm: Double] = [:]
    ) -> [DividerHandleArm: Double] {
        if let center = junctionCenter(for: interaction) {
            let room = DividerHandleGeometry.junctionTrackRoom(center: center, boundaries: interaction.boundaries)
            return Dictionary(uniqueKeysWithValues: DividerHandleArm.allCases.map { ($0, min(room[$0] ?? 0, armRoom[$0] ?? .infinity)) })
        }
        guard let boundary = interaction.boundaries.first else { return [:] }
        if boundary.axis == .vertical {
            return [.up: max(0, topLeftFrame.midY - (exposedSpan?.lowerBound ?? boundary.spanStart + 8)),
                    .down: max(0, (exposedSpan?.upperBound ?? boundary.spanEnd - 8) - topLeftFrame.midY)]
        }
        return [.left: max(0, topLeftFrame.midX - (exposedSpan?.lowerBound ?? boundary.spanStart + 8)),
                .right: max(0, (exposedSpan?.upperBound ?? boundary.spanEnd - 8) - topLeftFrame.midX)]
    }

    func handleMode(
        for interaction: DividerInteraction,
        topLeftFrame: BTRect,
        mainScreenFrame: CGRect,
        exposedSpan: ClosedRange<Double>? = nil, armRoom: [DividerHandleArm: Double] = [:]
    ) -> DividerHandleMode {
        switch interaction.kind {
        case .vertical:
            let boundary = interaction.boundaries[0]
            let span = exposedSpan ?? (boundary.spanStart + 8) ... (boundary.spanEnd - 8)
            return .vertical(
                restingLength: DividerHandleGeometry.straightLength(span: span, active: false),
                activeLength: max(exposedSpan != nil ? 24 : 0, DividerHandleGeometry.straightLength(span: span, active: true))
            )
        case .horizontal:
            let boundary = interaction.boundaries[0]
            let span = exposedSpan ?? (boundary.spanStart + 8) ... (boundary.spanEnd - 8)
            return .horizontal(
                restingLength: DividerHandleGeometry.straightLength(span: span, active: false),
                activeLength: max(exposedSpan != nil ? 24 : 0, DividerHandleGeometry.straightLength(span: span, active: true))
            )
        case .junction:
            guard let center = junctionCenter(for: interaction) else {
                return .junction(center: .zero, resting: [:], active: [:])
            }
            let appKitCenter = CGPoint(
                x: center.x,
                y: mainScreenFrame.maxY - center.y
            )
            let appKitFrame = CoordinateConverter.toAppKit(
                topLeftFrame,
                mainScreenFrame: mainScreenFrame
            )
            return .junction(
                center: CGPoint(
                    x: appKitCenter.x - appKitFrame.minX,
                    y: appKitCenter.y - appKitFrame.minY
                ),
                resting: DividerHandleGeometry.junctionArmLengths(
                    center: center,
                    boundaries: interaction.boundaries,
                    active: false,
                    thickness: renderedDividerThickness, armRoom: armRoom
                ),
                active: DividerHandleGeometry.junctionArmLengths(
                    center: center,
                    boundaries: interaction.boundaries,
                    active: true,
                    thickness: renderedDividerThickness, armRoom: armRoom
                )
            )
        }
    }

    private func junctionCenter(for interaction: DividerInteraction) -> BTPoint? {
        guard case let .junction(verticalBranchID, horizontalBranchID) = interaction.kind,
              let vertical = interaction.boundaries.first(where: { $0.branchID == verticalBranchID }),
              let horizontal = interaction.boundaries.first(where: { $0.branchID == horizontalBranchID })
        else { return nil }
        return BTPoint(x: vertical.coordinate, y: horizontal.coordinate)
    }

    private func activeParticipantsArePresent() -> Bool {
        guard let transaction else { return false }
        // A held application cannot be read, but its window has not closed.
        let held = Set(transaction.baselineFrames.keys.filter { coordinator.system.isApplicationUnresponsive(for: $0) })
        let expected = Set(transaction.baselineFrames.keys).subtracting(held)
        guard !expected.isEmpty else { return true }
        do {
            let windows: [WindowSnapshot]
            if let targeted = coordinator.system as? any TargetedWindowSystem {
                windows = try targeted.windowSnapshots(ids: expected)
            } else {
                windows = try coordinator.system.visibleWindows().filter { expected.contains($0.id) }
            }
            return Set(windows.filter(\.isEligible).map(\.id)) == expected
        } catch {
            return false
        }
    }

    private func currentMousePoint() -> BTPoint { topLeftPoint(mouseLocation()) }

    private func topLeftPoint(_ point: CGPoint) -> BTPoint {
        guard let mainFrame = NSScreen.screens.first?.frame else { return BTPoint(x: point.x, y: point.y) }
        return CoordinateConverter.pointToTopLeft(point, mainScreenFrame: mainFrame)
    }

    private func isCovered(topLeftFrame: BTRect, appKitFrame: CGRect, useFallback: Bool) -> Bool {
        if useFallback && DividerHandleOcclusion.isCovered(topLeftFrame, by: obscuringFrames) {
            return true
        }
        return Self.ownWindowCoversHandle(
            appKitFrame, windows: ownWindowsProvider(),
            excluding: (nonOccludingWindowNumbersProvider?() ?? [])
                .union(handlePanel.map { [$0.windowNumber] } ?? [])
        )
    }

    static func ownWindowCoversHandle(
        _ handleFrame: CGRect, windows: [NSWindow], excluding windowNumbers: Set<Int>
    ) -> Bool {
        windows.contains { window in
            !windowNumbers.contains(window.windowNumber)
                && window.isVisible && !window.ignoresMouseEvents && window.frame.intersects(handleFrame)
        }
    }
}

struct DividerInteraction: Equatable {
    var boundaries: [BoundaryDescriptor]
    var kind: DividerInteractionKind
    var displayID: DisplayID { boundaries[0].displayID }
    var affectedWindowIDs: Set<WindowID> {
        boundaries.reduce(into: Set<WindowID>()) { result, boundary in
            result.formUnion(boundary.beforeWindowIDs)
            result.formUnion(boundary.afterWindowIDs)
        }
    }
    var isBento: Bool { !boundaries.isEmpty && boundaries.allSatisfy { $0.branchID != nil } }

    func branchCoordinates(from start: BTPoint, to point: BTPoint) -> [UUID: Double] {
        boundaries.reduce(into: [:]) { coordinates, boundary in
            guard let id = boundary.branchID else { return }
            let delta = boundary.axis == .vertical ? point.x - start.x : point.y - start.y
            coordinates[id] = boundary.coordinate + delta
        }
    }
}

enum DividerInteractionKind: Equatable {
    case vertical
    case horizontal
    case junction(verticalBranchID: UUID, horizontalBranchID: UUID)
}

/// Which axes of a divider drag reached a window's minimum size, and on
/// which side, in top-left coordinates.
struct DragLimit: Equatable {
    var width = false
    var height = false
    var blockedTowardPositive = false
    var isLimited: Bool { width || height }
}

enum DividerHandleMode: Equatable {
    case vertical(restingLength: Double, activeLength: Double)
    case horizontal(restingLength: Double, activeLength: Double)
    case junction(
        center: CGPoint,
        resting: [DividerHandleArm: Double],
        active: [DividerHandleArm: Double]
    )
}

@MainActor
final class DividerHandlePanel: OverlayPanel {
    /// Seam coverage ignores windows above this level; they draw over the handle.
    static let windowLevel = NSWindow.Level.floating
    var onBegin: (() -> Void)? { didSet { handleView.onBegin = onBegin } }
    var onDrag: ((CGPoint) -> Void)? { didSet { handleView.onDrag = onDrag } }
    var onEnd: (() -> Void)? { didSet { handleView.onEnd = onEnd } }
    var onExit: (() -> Void)? { didSet { handleView.onExit = onExit } }
    var overlayAppearance = OverlayAppearance() {
        didSet { if oldValue != overlayAppearance { handleView.overlayAppearance = overlayAppearance } }
    }
    private let handleView: DividerHandleView
    let decorationWindow: NSPanel
    private var decorationMargins: CGPoint
    private(set) var isActive = false
    private(set) var frameSetCallCount = 0
    private(set) var orderCallCount = 0

    init(frame: CGRect, mode: DividerHandleMode, thickness: Double) {
        handleView = DividerHandleView(frame: CGRect(origin: .zero, size: frame.size), mode: mode, thickness: thickness)
        decorationMargins = mode.decorationMargins
        // The glass reaches past the handle, so it can enter the menu bar.
        decorationWindow = OverlayPanel(frame: frame.insetBy(dx: -decorationMargins.x, dy: -decorationMargins.y),
                                        defer: false)
        super.init(frame: frame, defer: false)
        level = Self.windowLevel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle]
        contentView = handleView
        decorationWindow.level = level
        decorationWindow.ignoresMouseEvents = true
        decorationWindow.isOpaque = false
        decorationWindow.backgroundColor = .clear
        decorationWindow.hasShadow = false
        decorationWindow.collectionBehavior = collectionBehavior
        let decoration = DividerLensDecorationView(frame: CGRect(origin: .zero, size: decorationWindow.frame.size),
                                                   lensLayers: handleView.lensLayers)
        decorationWindow.contentView = decoration
        handleView.decorationView = decoration
        addChildWindow(decorationWindow, ordered: .below)
        handleView.layoutSubtreeIfNeeded()
    }

    func configure(mode: DividerHandleMode, thickness: Double, trackRoom: [DividerHandleArm: Double] = [:]) {
        guard !handleView.matches(mode: mode, thickness: thickness, trackRoom: trackRoom) else { return }
        decorationMargins = mode.decorationMargins
        handleView.configure(mode: mode, thickness: thickness, trackRoom: trackRoom)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        frameSetCallCount += 1
        if frame != frameRect { super.setFrame(frameRect, display: false) }
        let decorationFrame = frameRect.insetBy(dx: -decorationMargins.x, dy: -decorationMargins.y)
        if decorationWindow.frame != decorationFrame { decorationWindow.setFrame(decorationFrame, display: false) }
        handleView.layoutSubtreeIfNeeded()
    }

    override func orderOut(_ sender: Any?) {
        decorationWindow.orderOut(sender)
        super.orderOut(sender)
    }

    override func orderFrontRegardless() {
        orderCallCount += 1
        super.orderFrontRegardless()
        if handleView.drawsLens { decorationWindow.order(.below, relativeTo: windowNumber) }
    }

    func setDrawingFrame(_ frame: CGRect) {
        handleView.drawingFrame = frame
        handleView.layoutSubtreeIfNeeded()
    }

    func setLensHidden(_ hidden: Bool) {
        handleView.drawsLens = !hidden
        if hidden { decorationWindow.orderOut(nil) }
        else if isVisible { decorationWindow.order(.below, relativeTo: windowNumber) }
    }

    func restoreDrawingFrame() {
        let finalFrame = handleView.drawingFrame
        handleView.drawingSink = nil
        handleView.drawingFrame = nil
        if let finalFrame { setFrame(finalFrame, display: false) }
        setLensHidden(false)
    }

    func setLimit(_ limit: DragLimit) { handleView.setLimit(limit) }
    var limit: DragLimit { handleView.limit }

    func setActive(
        _ active: Bool,
        animated: Bool,
        completion: (() -> Void)? = nil
    ) {
        isActive = active
        handleView.setActive(active, animated: animated, completion: completion)
    }
}

@MainActor
final class DividerHandleView: NSView {
    var onBegin: (() -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onEnd: (() -> Void)?
    var onExit: (() -> Void)?

    private var mode: DividerHandleMode
    private var thickness: CGFloat
    let lensLayers: DividerLensLayers
    private let solidLayer = CAShapeLayer()
    private let frostView = DividerFrostView()
    weak var decorationView: DividerLensDecorationView?
    private(set) var trackRoom: [DividerHandleArm: Double] = [:]
    private(set) var knobRects: [CGRect] = []
    private(set) var knobOutline: CGPath?
    private(set) var trackRects: [CGRect] = []
    private(set) var lensTint = NSColor.controlAccentColor
    var drawingFrame: CGRect? { didSet { updateAppearance() } }
    private(set) var drawingState: DividerHandleDrawing?
    var drawingSink: ((DividerHandleDrawing) -> Void)?
    var drawsLens = true {
        didSet {
            guard oldValue != drawsLens else { return }
            if drawsLens { lastAppearance = nil; updateAppearance() }
            else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                lensLayers.handleLayer.isHidden = true
                lensLayers.decorationLayer.isHidden = true
                frostView.isHidden = true
                solidLayer.isHidden = true
                CATransaction.commit()
            }
        }
    }
    var showsSolid: Bool { !solidLayer.isHidden }
    var showsFrost: Bool { !frostView.isHidden }
    var frostBlendingMode: NSVisualEffectView.BlendingMode { frostView.blendingMode }
    var frostColor: NSColor? { frostView.fillColor }
    var overlayAppearance = OverlayAppearance() {
        didSet { if oldValue != overlayAppearance { updateAppearance() } }
    }
    var displayOptions: () -> (reduceTransparency: Bool, increaseContrast: Bool) = {
        (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
         NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    } { didSet { updateAppearance() } }
    var showsGlass: Bool { !lensLayers.handleLayer.isHidden }
    var renderedThickness: CGFloat {
        CGFloat(DividerHandleGeometry.renderedThickness(Double(thickness), useLiquidGlass: overlayAppearance.useLiquidGlass))
    }
    private var active = false
    /// A neighbor is at its minimum size: the handle turns orange and the
    /// cursor shows only the direction the divider can still move.
    private(set) var limit = DragLimit()
    private(set) var stretchProgress = 0.0
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var animationTask: Task<Void, Never>?
    private var tracking: NSTrackingArea?
    private var geometry: DividerLensGeometry?
    private(set) var outlineBuildCount = 0
    private(set) var appearanceUpdateCount = 0
    private struct AppearanceState: Equatable {
        var size: CGSize
        var mode: DividerHandleMode
        var thickness: CGFloat
        var progress: Double
        var trackRoom: [DividerHandleArm: Double]
        var appearance: OverlayAppearance
        var dark: Bool
        var surface: DividerHandleSurface
        var contrast: Bool
        var limit: DragLimit
        var tint: NSColor
        var scale: CGFloat
    }
    private var lastAppearance: AppearanceState?

    init(frame: CGRect, mode: DividerHandleMode, thickness: Double,
         lensLayers: DividerLensLayers = DividerLensLayers()) {
        self.mode = mode
        self.thickness = CGFloat(thickness)
        self.lensLayers = lensLayers
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(lensLayers.handleLayer)
        layer?.addSublayer(solidLayer)
        frostView.isHidden = true
        frostView.frame = bounds
        frostView.autoresizingMask = [.width, .height]
        addSubview(frostView)
        updateAppearance()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateAppearance),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateAppearance), name: NSColor.systemColorsDidChangeNotification, object: nil
        )
    }

    required init?(coder: NSCoder) { nil }

    func matches(mode: DividerHandleMode, thickness: Double, trackRoom: [DividerHandleArm: Double]) -> Bool {
        self.mode == mode && self.thickness == thickness && self.trackRoom == trackRoom
    }

    func configure(mode: DividerHandleMode, thickness: Double, trackRoom: [DividerHandleArm: Double] = [:]) {
        guard !matches(mode: mode, thickness: thickness, trackRoom: trackRoom) else { return }
        self.mode = mode
        self.thickness = CGFloat(thickness)
        self.trackRoom = trackRoom
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func layout() {
        super.layout()
        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    func setLimit(_ limit: DragLimit) {
        guard self.limit != limit else { return }
        self.limit = limit
        updateAppearance()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    /// macOS 15 divider cursors. At a limit, only the open direction shows.
    var cursor: NSCursor {
        switch mode {
        case .vertical:
            guard limit.width else { return .columnResize }
            return .columnResize(directions: limit.blockedTowardPositive ? .left : .right)
        case .horizontal:
            guard limit.height else { return .rowResize }
            // Top-left coordinates: positive movement is downward.
            return .rowResize(directions: limit.blockedTowardPositive ? .up : .down)
        case let .junction(_, resting, active):
            // A T-junction is the end of one divider: point the corner cursor
            // at that end. A plus junction uses the top-left diagonal.
            let arms = Set(resting.merging(active) { max($0, $1) }.filter { $0.value > 0 }.keys)
            let atBottom = arms.contains(.up) && !arms.contains(.down)
            let atRight = arms.contains(.left) && !arms.contains(.right)
            let position: NSCursor.FrameResizePosition = switch (atBottom, atRight) {
            case (true, true): .bottomRight
            case (true, false): .bottomLeft
            case (false, true): .topRight
            case (false, false): .topLeft
            }
            return .frameResize(position: position, directions: limit.isLimited ? .inward : .all)
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard !active else { return }
        onExit?()
    }

    override func mouseDown(with event: NSEvent) {
        onBegin?()
    }

    override func mouseDragged(with event: NSEvent) { onDrag?(NSEvent.mouseLocation) }

    override func mouseUp(with event: NSEvent) {
        onEnd?()
    }

    func setActive(
        _ active: Bool,
        animated: Bool,
        completion: (() -> Void)? = nil
    ) {
        guard self.active != active else {
            completion?()
            return
        }
        animationTask?.cancel()
        self.active = active
        let target = active ? 1.0 : 0.0
        guard animated, !reduceMotion(), stretchProgress != target else {
            stretchProgress = target
            needsDisplay = true
            needsLayout = true
            updateAppearance()
            completion?()
            return
        }
        let start = stretchProgress
        let began = CACurrentMediaTime()
        animationTask = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(8))
                guard let self, !Task.isCancelled else { return }
                // Elapsed time keeps a delayed main-actor frame from slowing
                // the whole transition. Geometry updates never restart it.
                let fraction = min(1, (CACurrentMediaTime() - began) / 0.18)
                let eased = 1 - pow(1 - fraction, 3)
                self.stretchProgress = start + (target - start) * eased
                self.needsDisplay = true
                self.needsLayout = true
                self.updateAppearance()
                if fraction == 1 { break }
            }
            self?.animationTask = nil
            completion?()
        }
    }

    @objc private func updateAppearance() {
        let drawingBounds = CGRect(origin: .zero, size: drawingFrame?.size ?? bounds.size)
        guard drawingBounds.width > 0, drawingBounds.height > 0 else { return }
        let options = displayOptions()
        let surface = DividerHandleSurface(liquidGlass: overlayAppearance.useLiquidGlass && lensLayers.isAvailable,
                                           reduceTransparency: options.reduceTransparency,
                                           increaseContrast: options.increaseContrast)
        var tint = NSColor.controlAccentColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tint = (limit.isLimited ? NSColor.systemOrange : NSColor.controlAccentColor).usingColorSpace(.deviceRGB)
                ?? (limit.isLimited ? .systemOrange : .controlAccentColor)
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var resolvedGrip = NSColor.secondaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolvedGrip = gripColor.usingColorSpace(.deviceRGB) ?? gripColor
        }
        drawingState = DividerHandleDrawing(frame: drawingFrame ?? window?.frame ?? frame, mode: mode,
                                            thickness: thickness, progress: stretchProgress, trackRoom: trackRoom,
                                            limit: limit, tint: tint, dark: dark, frost: overlayAppearance.strength,
                                            surface: surface, gripColor: resolvedGrip, increaseContrast: options.increaseContrast,
                                            scale: window?.backingScaleFactor ?? 1, useLiquidGlass: overlayAppearance.useLiquidGlass)
        defer { if let drawingState { drawingSink?(drawingState) } }
        let state = AppearanceState(size: drawingBounds.size, mode: mode, thickness: thickness, progress: stretchProgress,
                                    trackRoom: trackRoom, appearance: overlayAppearance, dark: dark, surface: surface,
                                    contrast: options.increaseContrast, limit: limit, tint: tint,
                                    scale: window?.backingScaleFactor ?? 1)
        guard state != lastAppearance else { return }
        let nextGeometry = DividerLensGeometry(
            bounds: drawingBounds, mode: mode, thickness: thickness, progress: stretchProgress,
            trackRoom: trackRoom, useLiquidGlass: overlayAppearance.useLiquidGlass, cached: geometry
        )
        // Available room changes as the seam moves, but often neither end of
        // the fading track reaches that boundary. Keep the existing layers in
        // that case as well as for a repeated input sample.
        var previous = lastAppearance
        previous?.trackRoom = state.trackRoom
        let unchanged = previous == state && geometry?.capsules == nextGeometry.capsules
            && geometry?.trackRects == nextGeometry.trackRects
        lastAppearance = state
        guard !unchanged else { return }
        appearanceUpdateCount += 1
        if geometry?.capsules != nextGeometry.capsules { outlineBuildCount += 1 }
        geometry = nextGeometry
        knobRects = nextGeometry.capsules
        knobOutline = nextGeometry.outline
        trackRects = nextGeometry.trackRects
        lensTint = tint
        guard drawsLens else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lensLayers.handleLayer.isHidden = surface != .glass
        lensLayers.decorationLayer.isHidden = surface != .glass
        frostView.isHidden = surface != .frost
        solidLayer.isHidden = surface != .opaque
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch surface {
            case .glass:
                lensLayers.apply(geometry: nextGeometry, margins: mode.decorationMargins, tint: lensTint, dark: dark,
                                 strength: overlayAppearance.strength, limited: limit.isLimited, p: stretchProgress)
            case .frost:
                frostView.update(outline: nextGeometry.outline, color: resolvedGrip, progress: stretchProgress,
                                 scale: window?.backingScaleFactor ?? 1)
            case .opaque:
                let path = CGMutablePath()
                for rect in nextGeometry.capsules { path.addPath(capsulePath(rect)) }
                solidLayer.path = path
                solidLayer.fillColor = gripColor.withAlphaComponent(1).cgColor
                solidLayer.strokeColor = lensTint.withAlphaComponent(options.increaseContrast ? 1 : 0.45).cgColor
                solidLayer.lineWidth = options.increaseContrast ? 1.5 : 0.7
            }
        }
        updateContentsScale()
        CATransaction.commit()
    }

    private var gripColor: NSColor {
        if limit.isLimited { return .systemOrange }
        return NSColor.secondaryLabelColor.blended(
            withFraction: stretchProgress, of: NSColor.controlAccentColor.withAlphaComponent(0.88)
        ) ?? .controlAccentColor
    }

    private func updateContentsScale() {
        let scale = window?.backingScaleFactor ?? 1
        lensLayers.setContentsScale(scale)
        solidLayer.contentsScale = scale
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
        needsDisplay = true
    }
}
