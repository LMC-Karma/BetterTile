import AppKit
import BetterTileCore
import os

/// Reads one window's frame for a sample of a continuous gesture.
@MainActor
protocol GestureFrameSampling {
    /// The window's current frame, from one request to its application. Nil
    /// when that application is no longer frontmost or did not answer; the
    /// caller then reads the focused window in full.
    func gestureSampleFrame(of windowID: WindowID) -> BTRect?
}

/// Observes a user-driven resize gesture and keeps every window on the shared boundary connected.
@MainActor
public final class LinkedResizeController {
    public var configuration: BetterTileConfiguration {
        didSet {
            if !configuration.linkedResizeEnabled {
                eventTapHandoff.clear()
                endGesture()
            }
            syncMonitoring()
        }
    }
    public var rollbackFailureHandler: ((DisplayID, String?) -> Void)?
    /// The native source kept its new size and its peers went back to their original frames.
    public var restoredPeersHandler: ((DisplayID) -> Void)?
    public var resizeEndedHandler: (() -> Void)?
    public var layoutChangedHandler: ((DisplayID, [WindowID: BTRect]) -> Void)?
    /// Runs when a drag first resizes a window, not on every click. The
    /// gesture then re-reads its windows' minimums.
    public var gestureWillBeginHandler: (() -> Void)?
    /// Runs with `gestureWillBeginHandler`. The owner treats the display as
    /// the target of a new explicit action.
    public var resizeWillBeginHandler: ((DisplayID) -> Void)?
    public var isResizing: Bool { hasStartedResizing }
    private var hasStartedResizing = false { didSet { gestureActivityHandler?() } }
    /// `isResizing` can have changed.
    public var gestureActivityHandler: (() -> Void)?
    public var isEnabledForDisplay: ((DisplayID) -> Bool)?

    private let coordinator: WindowCoordinator
    private let displayTicks: ResizeDisplayLink
    private var mouseDownMonitor: Any?
    private var dragMonitor: Any?
    private var mouseUpMonitor: Any?
    private var gestureEventSource = GestureEventSourceGate()
    private var eventTapHandoff = GestureEventSourceHandoff()
    private var baselineWindows: [WindowSnapshot] = []
    private var mouseDownWindows: [WindowSnapshot]?
    private var sourceID: WindowID?
    private var transaction: WindowFrameTransaction?
    private var isLeftButtonDown = false
    private var isStarted = false
    private var lifecycleGeneration: UInt64 = 0
    private var mouseDownMonitorGeneration: UInt64 = 0
    private var gestureMonitorGeneration: UInt64 = 0
    var addGlobalMonitor: (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Any? = {
        NSEvent.addGlobalMonitorForEvents(matching: $0, handler: $1)
    }
    var removeEventMonitor: (Any) -> Void = { NSEvent.removeMonitor($0) }
    private var hasPendingDisplayUpdate = false
    /// True from the first resize of a gesture until the gesture ends. The
    /// neighbours' applications are prepared for frame writes once for the
    /// gesture, not on every display tick.
    private var holdsContinuousWrites = false
    public var primaryButtonIsPressed: () -> Bool = { NSEvent.pressedMouseButtons & 1 == 1 }

    public init(coordinator: WindowCoordinator, configuration: BetterTileConfiguration) {
        self.coordinator = coordinator
        self.configuration = configuration
        displayTicks = ResizeDisplayLink()
    }

    init(
        coordinator: WindowCoordinator,
        configuration: BetterTileConfiguration,
        displayTicks: ResizeDisplayLink
    ) {
        self.coordinator = coordinator
        self.configuration = configuration
        self.displayTicks = displayTicks
    }

    public func start() {
        isStarted = true
        syncMonitoring()
    }

    /// Stops the current gesture without writing any frame. A display change
    /// can already have moved its windows, so neither its queued display tick,
    /// nor the rest of the drag, nor its release may write. A deferred start is
    /// invalidated too. Only a transaction that left its windows in an unknown
    /// arrangement returns its baseline, for the owner to validate later.
    public func interruptForDisplayChange() -> (displayID: DisplayID, frames: [WindowID: BTRect],
                                                applied: [WindowID: BTRect])? {
        lifecycleGeneration &+= 1
        var recovery: (displayID: DisplayID, frames: [WindowID: BTRect], applied: [WindowID: BTRect])?
        if let transaction {
            if transaction.needsLiveRestore, let displayID = baselineWindows.first?.displayID {
                recovery = (displayID, transaction.baselineFrames, transaction.lastAppliedFrames)
            }
            coordinator.finishLive(transaction: transaction, recordHistory: false)
        }
        self.transaction = nil
        endContinuousWrites()
        hasStartedResizing = false
        isLeftButtonDown = false
        baselineWindows = []
        sourceID = nil
        hasPendingDisplayUpdate = false
        displayTicks.stop()
        removeGestureMonitors()
        // A press already delivered to the fallback monitor waits in a queued
        // task. A new monitor generation rejects it; a new press still arrives.
        if mouseDownMonitor != nil {
            removeMouseDownMonitor()
            syncMonitoring()
        }
        applyPendingEventTapHandoff()
        return recovery
    }

    public func stop() {
        lifecycleGeneration &+= 1
        isStarted = false
        eventTapHandoff.clear()
        removeMouseDownMonitor()
        removeGestureMonitors()
        endGesture()
    }

    /// Switching to the event tap waits for an active gesture to finish. The
    /// tap knows nothing about a gesture that began on the NSEvent monitors, so
    /// removing those monitors mid-gesture would strand it.
    public func setUsesSharedGestureEvents(_ enabled: Bool) {
        let wasUsingEventTap = gestureEventSource.usesEventTap
        guard eventTapHandoff.request(
            usesEventTap: enabled,
            currentlyUsesEventTap: wasUsingEventTap,
            isGestureActive: isGestureActive
        ) else { return }
        gestureEventSource.setUsesEventTap(enabled)
        if wasUsingEventTap, !enabled, isLeftButtonDown, sourceID == nil {
            beginGesture()
        }
        syncMonitoring()
    }

    private var isGestureActive: Bool {
        isLeftButtonDown || sourceID != nil
    }

    private func applyPendingEventTapHandoff() {
        guard eventTapHandoff.resolve() else { return }
        gestureEventSource.setUsesEventTap(true)
        syncMonitoring()
    }

    public func handleSharedGestureEvent(_ event: GlobalGestureEvent) {
        receive(event, from: .eventTap)
    }

    func allowsLinkedResize(for window: WindowSnapshot) -> Bool {
        configuration.linkedResizeEnabled
            && window.isEligible
            && !window.isFloating
            && configuration.applicationRules
                .rule(for: window.bundleIdentifier)
                .allowsDirectPlacement
            && isEnabledForDisplay?(window.displayID) == true
    }

    private func syncMonitoring() {
        if isStarted, configuration.linkedResizeEnabled {
            if gestureEventSource.usesEventTap {
                removeMouseDownMonitor()
                removeGestureMonitors()
            } else {
                installMouseDownMonitor()
                if sourceID != nil { installGestureMonitors() }
            }
        } else {
            removeMouseDownMonitor()
            removeGestureMonitors()
        }
    }

    private func installMouseDownMonitor() {
        let generation = mouseDownMonitorGeneration
        guard !gestureEventSource.usesEventTap, mouseDownMonitor == nil else { return }
        mouseDownMonitor = addGlobalMonitor(.leftMouseDown) { [weak self] event in
            Task { @MainActor in
                guard let self, self.isStarted, self.mouseDownMonitorGeneration == generation else { return }
                self.receive(event, kind: .leftMouseDown)
            }
        }
    }

    private func installGestureMonitors() {
        let generation = gestureMonitorGeneration
        guard !gestureEventSource.usesEventTap, dragMonitor == nil else { return }
        dragMonitor = addGlobalMonitor(.leftMouseDragged) { [weak self] event in
            Task { @MainActor in
                guard let self, self.isStarted, self.gestureMonitorGeneration == generation else { return }
                self.receive(event, kind: .leftMouseDragged)
            }
        }
        mouseUpMonitor = addGlobalMonitor(.leftMouseUp) { [weak self] event in
            Task { @MainActor in
                guard let self, self.isStarted, self.gestureMonitorGeneration == generation else { return }
                self.receive(event, kind: .leftMouseUp)
            }
        }
    }

    private func removeMouseDownMonitor() {
        mouseDownMonitorGeneration &+= 1
        if let mouseDownMonitor { removeEventMonitor(mouseDownMonitor) }
        mouseDownMonitor = nil
    }

    private func removeGestureMonitors() {
        gestureMonitorGeneration &+= 1
        for monitor in [dragMonitor, mouseUpMonitor].compactMap({ $0 }) {
            removeEventMonitor(monitor)
        }
        dragMonitor = nil
        mouseUpMonitor = nil
    }

    private func receive(_ event: NSEvent, kind: GlobalGestureEventKind) {
        guard gestureEventSource.accepts(.nsEvent),
              let gestureEvent = GlobalGestureEvent(event, kind: kind)
        else { return }
        receive(gestureEvent, from: .nsEvent)
    }

    func receive(_ event: GlobalGestureEvent, from source: GestureEventSource) {
        guard gestureEventSource.accepts(source), event.button == 0 else { return }
        GestureEventLatency.record(event, from: source, consumer: "linkedResize")
        switch event.kind {
        case .leftMouseDown:
            ResizeSignpost.signposter.emitEvent("LinkedPress")
            // Another press can beat the idle tick after a lost release.
            // Never apply the old baseline to the new gesture's target.
            if isGestureActive { endGesture(supersededByPress: true) }
            isLeftButtonDown = true
            // Focus may settle after the press, but the native app can resize
            // before admission runs. Keep the original shared edges now.
            let read = ResizeSignpost.signposter.beginInterval("LinkedPressRead")
            mouseDownWindows = captureMouseDownWindows(at: event.position)
            ResizeSignpost.signposter.endInterval("LinkedPressRead", read)
            let generation = lifecycleGeneration
            Task { @MainActor [weak self] in
                await Task.yield()
                guard self?.lifecycleGeneration == generation, self?.isLeftButtonDown == true, self?.sourceID == nil else { return }
                self?.beginGesture()
            }
        case .leftMouseDragged:
            if sourceID == nil, isLeftButtonDown { beginGesture() }
            hasPendingDisplayUpdate = sourceID != nil
        case .leftMouseUp:
            ResizeSignpost.signposter.emitEvent("LinkedRelease")
            finishRelease()
        }
    }

    private func finishRelease() {
        isLeftButtonDown = false
        // A display tick has usually consumed the last sample already.
        // Release still validates and applies the final source frame.
        if sourceID != nil {
            hasPendingDisplayUpdate = false
            if !continueGesture(validateParticipants: true) {
                ResizeSignpost.signposter.emitEvent("LinkedReleaseResend")
                resendFinalPlacements()
            }
        }
        endGesture()
    }

    private func captureMouseDownWindows(at point: BTPoint) -> [WindowSnapshot]? {
        guard configuration.linkedResizeEnabled,
              let display = PointerDisplay.display(at: point, in: coordinator.system.displays()),
              isEnabledForDisplay?(display.id) == true
        else { return nil }
        // Hit testing reads only the pressed target. Do not sweep all windows
        // for a desktop click or a target that admission would reject.
        if let hitTesting = coordinator.system as? any WindowHitTesting {
            guard let target = try? hitTesting.window(at: point),
                  allowsLinkedResize(for: target)
            else { return nil }
            // The native resize can advance during the inventory. Retain
            // the earliest frame, but only for the same live participant.
            guard var windows = try? coordinator.system.visibleWindows() else { return nil }
            if let index = windows.firstIndex(where: { $0.id == target.id && $0.displayID == target.displayID }) {
                windows[index].frame = target.frame
            }
            return windows
        }
        return try? coordinator.system.visibleWindows()
    }

    private func beginGesture() {
        let signpost = ResizeSignpost.signposter.beginInterval("LinkedGestureBegin")
        defer { ResizeSignpost.signposter.endInterval("LinkedGestureBegin", signpost) }
        guard configuration.linkedResizeEnabled else {
            endGesture()
            return
        }
        do {
            guard let focused = try coordinator.system.focusedWindow(),
                  allowsLinkedResize(for: focused)
            else {
                endGesture()
                return
            }
            let windows: [WindowSnapshot]
            if let mouseDownWindows, mouseDownWindows.contains(where: {
                $0.id == focused.id && $0.displayID == focused.displayID
            }) {
                windows = mouseDownWindows
            } else {
                windows = try coordinator.system.visibleWindows()
            }
            self.mouseDownWindows = nil
            baselineWindows = windows.filter {
                $0.displayID == focused.displayID && allowsLinkedResize(for: $0)
            }
            guard baselineWindows.contains(where: { $0.id == focused.id }) else {
                endGesture()
                return
            }
            sourceID = focused.id
            installGestureMonitors()
            displayTicks.start(screen: screen(for: focused.displayID), resize: .linked) { [weak self] in
                self?.displayTick()
            }
        } catch {
            endGesture()
        }
    }

    func displayTick() {
        guard hasPendingDisplayUpdate else {
            // A missed mouse-up must not keep window events deferred.
            if hasStartedResizing, !primaryButtonIsPressed() { finishRelease() }
            return
        }
        hasPendingDisplayUpdate = false
        let previousWrites = transaction?.liveWriteCount ?? 0
        displayTicks.consumeSample(lagging: transaction?.liveWriteCount == previousWrites
                                   ? nil : transaction?.hasLaggingReadback) {
            _ = continueGesture(validateParticipants: false)
        }
    }

    /// Resends the last requested neighbor frames when release brings no new
    /// source change. An application may have ignored the earlier request.
    private func resendFinalPlacements() {
        guard var transaction, transaction.hasLiveChanges else { return }
        _ = coordinator.applyLive(
            transaction: &transaction,
            placements: transaction.proposedPlacements,
            validateParticipants: true
        )
        self.transaction = transaction
        if transaction.hasDegradedApply { endGesture() }
    }

    @discardableResult
    private func continueGesture(validateParticipants: Bool) -> Bool {
        guard configuration.linkedResizeEnabled, let sourceID,
              let baseline = baselineWindows.first(where: { $0.id == sourceID }),
              isEnabledForDisplay?(baseline.displayID) == true,
              let current = sourceFrame(sourceID, confirmingFocus: validateParticipants),
              let change = dominantResizeChange(from: baseline.frame, to: current), abs(change.delta) >= 1,
              let workArea = coordinator.system.workArea(for: baseline.displayID),
              let result = LinkedResizeEngine(tolerance: configuration.adjacencyTolerance).resize(
                windowID: sourceID,
                edge: change.edge,
                delta: change.delta,
                windows: baselineWindows,
                bounds: workArea
              )
        else { return false }

        if !hasStartedResizing {
            // The first real edge movement starts a resize. Tell the owner
            // once, then read the windows' current minimums and solve again.
            let signpost = ResizeSignpost.signposter.beginInterval("LinkedResizeStart", "\(change.delta) pt")
            defer { ResizeSignpost.signposter.endInterval("LinkedResizeStart", signpost) }
            hasStartedResizing = true
            if !holdsContinuousWrites {
                holdsContinuousWrites = true
                coordinator.system.beginContinuousWrites()
            }
            gestureWillBeginHandler?()
            resizeWillBeginHandler?(baseline.displayID)
            if let targeted = coordinator.system as? any TargetedWindowSystem,
               let fresh = try? targeted.windowSnapshots(ids: Set(baselineWindows.map(\.id))) {
                let constraints = Dictionary(fresh.map { ($0.id, $0.constraints) }, uniquingKeysWith: { first, _ in first })
                for index in baselineWindows.indices {
                    if let value = constraints[baselineWindows[index].id] { baselineWindows[index].constraints = value }
                }
            }
            return continueGesture(validateParticipants: validateParticipants)
        }
        let peerPlacements = result.placements.filter { $0.windowID != sourceID }
        guard !peerPlacements.isEmpty else { return false }
        var transaction: WindowFrameTransaction
        if let active = self.transaction {
            transaction = active
        } else {
            guard case let .started(started) = coordinator.beginTransaction(
                windowIDs: Set(peerPlacements.map(\.windowID))
            ) else { return false }
            transaction = started
        }
        guard coordinator.applyLive(
            transaction: &transaction,
            placements: peerPlacements,
            validateParticipants: validateParticipants
        ).isApplied else {
            self.transaction = transaction
            if transaction.hasDegradedApply { endGesture() }
            return false
        }
        if (self.transaction?.liveWriteCount ?? 0) == 0, transaction.liveWriteCount > 0 {
            ResizeSignpost.signposter.emitEvent("LinkedFirstWrite")
            displayTicks.confirmLinkedResize()
        }
        self.transaction = transaction
        let frames = Dictionary(uniqueKeysWithValues: result.placements.map { ($0.windowID, $0.frame) })
        for index in baselineWindows.indices {
            if let frame = frames[baselineWindows[index].id] { baselineWindows[index].frame = frame }
        }
        layoutChangedHandler?(baseline.displayID, frames)
        return true
    }

    private func endGesture(supersededByPress: Bool = false) {
        let wasResizing = hasStartedResizing
        hasStartedResizing = false
        var rollbackFailure: (DisplayID, String?)?
        var restoredDisplay: DisplayID?
        if let transaction {
            if !supersededByPress, transaction.needsLiveRestore {
                let outcome = coordinator.cancel(transaction: transaction)
                if let displayID = baselineWindows.first?.displayID {
                    // The drag belongs to the app. Restoring only its peers
                    // can leave an overlap even when every write succeeds.
                    if outcome.isApplied { restoredDisplay = displayID }
                    else if case let .degraded(reason) = outcome { rollbackFailure = (displayID, reason) }
                    else if case let .failed(reason) = outcome { rollbackFailure = (displayID, reason) }
                }
            } else {
                // BetterTile resized these neighbors, so Restore can return
                // them, as after a divider drag. The user resized the source;
                // it is not a participant.
                coordinator.finishLive(transaction: transaction, recordHistory: !transaction.needsLiveRestore)
            }
        }
        // After the rollback above, so it shares the gesture's write session.
        endContinuousWrites()
        isLeftButtonDown = false
        baselineWindows = []
        mouseDownWindows = nil
        sourceID = nil
        transaction = nil
        hasPendingDisplayUpdate = false
        displayTicks.stop()
        removeGestureMonitors()
        applyPendingEventTapHandoff()
        if wasResizing { resizeEndedHandler?() }
        if let restoredDisplay { restoredPeersHandler?(restoredDisplay) }
        if let (displayID, reason) = rollbackFailure { rollbackFailureHandler?(displayID, reason) }
    }

    private func endContinuousWrites() {
        guard holdsContinuousWrites else { return }
        holdsContinuousWrites = false
        coordinator.system.endContinuousWrites()
    }

    /// The source window's frame for one sample. A display tick reads only its
    /// position and size. The press and the release read the focused window
    /// in full, and so does a tick that cannot take the short read.
    private func sourceFrame(_ sourceID: WindowID, confirmingFocus: Bool) -> BTRect? {
        if !confirmingFocus,
           let frame = (coordinator.system as? any GestureFrameSampling)?.gestureSampleFrame(of: sourceID) {
            return frame
        }
        guard let current = try? coordinator.system.focusedWindow(), current.id == sourceID else {
            ResizeSignpost.signposter.emitEvent("LinkedFocusMiss")
            return nil
        }
        if confirmingFocus {
            ResizeSignpost.signposter.emitEvent("LinkedReleaseSource", "\(current.frame.size.width) x \(current.frame.size.height)")
        }
        return current.frame
    }

    private func screen(for displayID: DisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return DisplayID(rawValue: number?.stringValue ?? String(screen.hash)) == displayID
        } ?? NSScreen.main
    }

    private func dominantResizeChange(from before: BTRect, to after: BTRect) -> (edge: WindowEdge, delta: Double)? {
        let widthChange = after.size.width - before.size.width
        let heightChange = after.size.height - before.size.height
        guard abs(widthChange) >= 1 || abs(heightChange) >= 1 else { return nil }
        let candidates: [(WindowEdge, Double)] = [
            (.left, after.minX - before.minX),
            (.right, after.maxX - before.maxX),
            (.top, after.minY - before.minY),
            (.bottom, after.maxY - before.maxY),
        ]
        return candidates.max(by: { abs($0.1) < abs($1.1) })
    }
}
