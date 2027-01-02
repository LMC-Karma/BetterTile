import AppKit
@preconcurrency import ApplicationServices
import BetterTileCore
import os
import Synchronization

/// A denied attribute can look exactly like a missing window to the snapshot
/// reader. Keep that distinction until the whole candidate has been read.
/// No decision or target survives the synchronous lookup.
@MainActor
final class FocusAccess {
    // A read can be part of both a background snapshot and a focus lookup.
    // Each remembers its own starting value. No app or window is retained.
    private(set) var refusals: UInt64 = 0

    @discardableResult
    func record(_ result: AXError) -> AXError {
        if result == .apiDisabled { refusals &+= 1 }
        return result
    }

    /// A successful multi-attribute read can carry an error for one key.
    func recordBatch(_ values: [Any]) {
        for raw in values {
            let value = raw as CFTypeRef
            guard CFGetTypeID(value) == AXValueGetTypeID() else { continue }
            let attribute = value as! AXValue
            var error = AXError.success
            if AXValueGetType(attribute) == .axError,
               AXValueGetValue(attribute, .axError, &error), error == .apiDisabled {
                record(error)
                return
            }
        }
    }

    /// Maps the reads of a title-bar button to its state. Only an absent
    /// attribute means absent; any other failed read is unreadable, so the
    /// window is judged again later.
    func buttonState(reference: AXError, enabled: (error: AXError, value: Bool?)?) -> PopupWindowClassifier.ButtonState {
        switch record(reference) {
        case .success: break
        case .attributeUnsupported, .noValue: return .missing
        default: return .unreadable
        }
        guard let enabled else { return .missing }
        switch record(enabled.error) {
        case .success: return enabled.value == false ? .disabled : .enabled
        // A button without an enabled state can be pressed.
        case .attributeUnsupported, .noValue: return .enabled
        default: return .unreadable
        }
    }

    /// Only an absent modal attribute means false. A failed read cannot
    /// decide whether a window should float for the rest of its lifetime.
    func modalState(_ error: AXError, value: Bool?) -> Bool? {
        switch record(error) {
        case .success: return value
        case .attributeUnsupported, .noValue: return false
        default: return nil
        }
    }

    func popupVerdict(since start: UInt64, read: () -> PopupWindowClassifier.Attributes?) -> PopupWindowClassifier.Verdict {
        guard let attributes = read(), refusals == start else { return .undetermined }
        return PopupWindowClassifier.classify(attributes)
    }

    /// Only a missing window can justify trying another source of focus.
    func candidateWindow<Element>(
        attribute: (String) -> Element?, windows: () -> [Element],
        needsConfirmation: (WindowID) -> Bool, read: (Element) -> WindowSnapshot?
    ) -> WindowSnapshot? {
        let start = refusals
        func snapshot(_ window: Element) -> WindowSnapshot? {
            guard refusals == start else { return nil }
            let value = read(window)
            return refusals == start ? value : nil
        }

        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = attribute(name), let result = snapshot(window) { return result }
            guard refusals == start else { return nil }
        }
        for window in windows() {
            if let result = snapshot(window) {
                // Keep the second independent sample when it can change a size bound.
                return needsConfirmation(result.id) ? snapshot(window) : result
            }
            guard refusals == start else { return nil }
        }
        return nil
    }

    func firstWindow<T>(
        in candidates: [pid_t],
        name: (pid_t) -> String?,
        read: (pid_t) throws -> T?
    ) throws -> T? {
        let start = refusals
        for pid in candidates {
            // A later error must not mask a denial during the same read.
            let result = Result { try read(pid) }
            guard refusals == start else { throw Self.refusal(for: name(pid)) }
            if let window = try result.get() { return window }
        }
        return nil
    }

    nonisolated static let refusalPrefix = "BetterTile can’t control "

    static func refusal(for name: String?) -> WindowSystemError {
        let label = name?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        let app = label.isEmpty ? "this app" : String(label.prefix(48))
        return .operationFailed(refusalPrefix + app + ". Review its access in System Settings → Privacy & Security.")
    }
}

@MainActor
public final class AccessibilityWindowSystem: TargetedWindowSystem, WindowEventSource, CreatedWindowReading, LaunchedApplicationReading, GestureFrameSampling {
    private static let signposter = OSSignposter(
        subsystem: "com.lmckarma.BetterTile",
        category: "Accessibility"
    )

    private var elements: [WindowID: AXUIElement] = [:]
    private var pickerAction: WindowIdentityRecord?
    private struct Visit {
        let application: ApplicationLaunchInstance
        let number: CGWindowID
        let space: NativeSpaceID
        let revision: UInt64
    }
    private var pickerVisits: [WindowID: Visit] = [:]
    /// Exact numbered membership without a complete supplemental AX read.
    /// This can require a visit when saving. It never supplies a picker row.
    public private(set) var unresolvedPickerSpaces: [WindowID: NativeSpaceID] = [:]
    /// No destination is known for these ordinary offscreen windows. A
    /// full setup cannot assign them or prove that a desktop is empty.
    public private(set) var unlocatedPickerBundles = Set<String>()
    /// Current-picker evidence only. It never supplies application windows.
    public private(set) var omittedPickerProcesses = Set<pid_t>()
    private var unreachableWindows = UnreachableWindows()
    /// Windows that their applications closed but keep. They still have a
    /// desktop, so only this set tells them from the open windows there.
    public var closedWindowIDs: Set<WindowID> {
        Set(unreachableWindows.closed.keys.compactMap {
            identities.registeredWindow(application: $0.application, number: $0.number)
                ?? identities.reservedVisit(application: $0.application, number: $0.number)
        })
    }
    /// The caller knows that the desktops have settled since the last complete
    /// read. Read each new window again, because that read took some time.
    public func confirmClosedWindows() {
        let windows = unreachableWindows.unconfirmed
        guard !windows.isEmpty, let server = targetedWindowServerIndex(ids: Set(windows.map(\.number))),
              let desktop = nativeDesktopProvider.observation(displays: displays(), exactWindowIDs: [:]) else { return }
        unreachableWindows.confirmClosed { key, space in
            desktop.currentSpaceByDisplay.values.contains(space)
                && server.isOffscreenWindow(key.number, processIdentifier: key.application.processIdentifier)
                && nativeDesktopProvider.desktops(of: key.number, in: desktop) == [space]
        }
    }
    public func applicationBundle(of window: WindowID) -> String? { metadata.applicationKeys[window] }
    /// Windows that looked closed when their desktop showed last. A save looks at that desktop again.
    public var suspectedClosedWindowIDs: Set<WindowID> {
        Set(unreachableWindows.suspects.keys.compactMap { identities.registeredWindow(application: $0.application, number: $0.number) })
    }
    /// The numbers of these windows and of windows on no desktop, from the last picker read.
    public var unreachableWindowNumbers: Set<CGWindowID> { unreachableWindows.numbers }
    /// Supplement only the picker observation. A visit cannot contribute a
    /// window or a membership to a layout, placement or recovery snapshot.
    public var pickerVisitSpaces: [WindowID: NativeSpaceID] { pickerVisits.mapValues(\.space) }
    private var metadata = WindowMetadata()
    private var continuousWriteDepth = 0
    /// Applications whose intermediate write timed out in the current
    /// continuous gesture, with the uptime until which their windows sit out.
    private var continuousSlowApplications: [pid_t: ResizeBackoff] = [:]
    private var requiresLivePosition = Set<WindowID>()

    struct ResizeBackoff {
        var until: TimeInterval = 0
        var delay: TimeInterval = 0

        mutating func pause(at now: TimeInterval) {
            delay = min(2, max(AccessibilityWindowSystem.slowApplicationPauseSeconds, delay * 2))
            until = now + delay
        }
    }
    private var identities = WindowIdentityRegistry()
    private let privateAPIsDisabled: Bool
    private let exactWindowIDResolver: ExactWindowIDResolver
    private let nativeDesktopProvider: NativeDesktopObservationProvider
    private let stageManagerGroupResolver: StageManagerGroupResolver
    private var snapshotCache = WindowSnapshotCache()
    /// Elements that creation callbacks delivered, until `readCreatedWindow` decides them.
    private(set) var creationElements: [UInt64: (processIdentifier: pid_t, element: AXUIElement)] = [:]
    private var nextCreationToken: UInt64 = 0
    private var snapshotGeneration: UInt64 = 0
    private var nativeObservationGeneration: UInt64?
    private var lastNativeDesktopObservation: NativeDesktopObservation?
    private struct LaunchRecord {
        var launchToken: UInt64?
        var instance: ApplicationLaunchInstance
        /// Kept because a process that quit can no longer report it.
        var bundleIdentifier: String? = nil
        /// See `hasShownWorkspaceWindow(processIdentifier:launchDate:)`. A new launch gets a new record.
        var hasShownWorkspaceWindow = false
        // Launch Services supplies no date for some command-line launches.
        // Keep AppKit's process identity for these launches only.
        var undatedApplication: NSRunningApplication?

        func matches(_ app: NSRunningApplication, token: UInt64?) -> Bool {
            guard instance.processIdentifier == app.processIdentifier, !app.isTerminated else { return false }
            return PickerLaunch.matches(launchToken, token) {
                guard let undatedApplication, !undatedApplication.isTerminated else { return false }
                return undatedApplication.isEqual(app)
            }
        }
    }
    private var launchRecords: [pid_t: LaunchRecord] = [:]
    private var nextLaunchGeneration: UInt64 = 0
    private var loggedBatchFallback = false
    private var observers: [pid_t: AXObserver] = [:]
    var observationLifetime = WindowObservationLifetime()
    private var observationCallbackContext: AccessibilityCallbackContext?
    private struct Registration: Hashable {
        var windowID: WindowID?
        var accessibilityHash: CFHashCode?
        var notification: String
    }
    private var registrations: [pid_t: Set<Registration>] = [:]
    private var eventHandler: (@MainActor (WindowSystemEvent) -> Void)?
    private var unreadableApplicationHolds: [pid_t: TimeInterval] = [:]
    private var unreadWindowClosure = UnreadWindowClosureEvidence()

    /// Uptime deadlines from the last sweep. Checking process liveness makes
    /// recovery stop without another Accessibility call after an app quits.
    public var unresponsiveApplicationRecoveryDeadlines: [Int32: TimeInterval] {
        let running = unreadableApplicationHolds.filter { pid, _ in
            runningApplicationLookup(pid).map { !$0.isTerminated } == true
        }
        return running.reduce(into: [:]) { deadlines, entry in
            let (pid, deadline) = entry
            let latest = Self.unresponsiveApplications.withLock { $0.inventoryBackoffDeadline(pid) }
            deadlines[pid] = max(deadline, latest ?? deadline)
        }
    }

    /// Known windows of the applications that the last sweep did not read,
    /// because they were held or kept. Their absence from that sweep proves
    /// nothing, so the model exempts them from absence removal. Confirmed
    /// destruction and minimization still remove them, and so does closure
    /// that two full WindowServer lists prove (`UnreadWindowClosureEvidence`).
    public var unreadableApplicationWindowIDs: Set<WindowID> {
        guard !unreadableApplicationHolds.isEmpty else { return [] }
        return Set(identities.records.values.compactMap { record in
            unreadableApplicationHolds[record.application.processIdentifier] == nil ? nil : record.windowID
        })
    }
    private var minimumSizeLearner = WindowMinimumSizeLearner()
    private let dockSpaceReader = DockSpaceReader()
    private var recentApplicationPIDs: [pid_t] = []
    private let focusAccess = FocusAccess()
    private var activationObserver: NSObjectProtocol?
    private var displayReconfigurationHandler: (@MainActor (CGDisplayChangeSummaryFlags) -> Void)?
    private var isMonitoringDisplayReconfiguration = false
    private var displayCallbackContext: AccessibilityCallbackContext?

    /// The process-wide default, set once on the system-wide element. Reads are
    /// the bulk of the traffic and a stalled application should be skipped
    /// rather than block the main actor, so this stays short.
    ///
    /// This has to be set process-wide rather than per element: the API sets a
    /// timeout "only for that object, not for other accessibility objects that
    /// are equal to it", and every sweep hands back fresh element instances for
    /// windows already known, so per-element overrides do not survive.
    private static let defaultMessagingTimeout: Float = 0.35
    /// Raised on a window element for the duration of a frame write only, then
    /// released back to the process default. A spuriously timed-out write is
    /// worse than a slow one.
    private nonisolated static let frameWriteMessagingTimeout: Float = 1.5
    /// Intermediate calls use this timeout. Release keeps the full timeout.
    nonisolated static let intermediateWriteMessagingTimeout: Float = 0.1
    /// After an intermediate write times out, that application's windows
    /// sit out samples for this long at first. Repeated stalls double the delay.
    nonisolated static let slowApplicationPauseSeconds: TimeInterval = 0.5
    /// Shared by the main actor and the per-application write threads.
    nonisolated static let unresponsiveApplications = Mutex(UnresponsiveApplicationGate())
    private nonisolated static let acceptedWriteErrors: [AXError] = [.success, .attributeUnsupported]
    static let unresponsiveApplicationMessage = "The application is not responding, so its window cannot move right now."
    private nonisolated static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface"
    private nonisolated static let log = Logger(
        subsystem: "com.lmckarma.BetterTile",
        category: "Accessibility"
    )

    /// How frame writes treat `AXEnhancedUserInterface`. Owned by the app layer
    /// and refreshed from configuration.
    public var enhancedUserInterfacePolicy: EnhancedUserInterfacePolicy = .disableAndRestore
    /// Keeps the Dock's strip out of the work area even while the Dock hides.
    /// Owned by the app layer and refreshed from configuration.
    public var leavesSpaceForDock = false
    private var enhancedInterface = EnhancedInterfaceLedger<AXUIElement>()

    public init() {
        let privateAPIsDisabled = UserDefaults.standard.bool(forKey: "disablePrivateAPIs")
        self.privateAPIsDisabled = privateAPIsDisabled
        exactWindowIDResolver = ExactWindowIDResolver(disabled: privateAPIsDisabled)
        nativeDesktopProvider = NativeDesktopObservationProvider(disabled: privateAPIsDisabled)
        stageManagerGroupResolver = StageManagerGroupResolver(disabled: privateAPIsDisabled)
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.defaultMessagingTimeout)
        if let application = NSWorkspace.shared.frontmostApplication {
            recordActivation(of: application)
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication
            else { return }
            Task { @MainActor in self?.recordActivation(of: application) }
        }
    }

    isolated deinit {
        stopWindowObservation()
        stopDisplayReconfigurationMonitoring()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    public func startDisplayReconfigurationMonitoring(
        onChange: @escaping @MainActor (CGDisplayChangeSummaryFlags) -> Void
    ) {
        displayReconfigurationHandler = onChange
        guard !isMonitoringDisplayReconfiguration else { return }
        let context = AccessibilityCallbackContext(system: self)
        let result = CGDisplayRegisterReconfigurationCallback(
            betterTileDisplayReconfigurationCallback,
            Unmanaged.passUnretained(context).toOpaque()
        )
        guard result == .success else {
            Self.log.notice("display callback unavailable; retaining AppKit screen notifications")
            return
        }
        displayCallbackContext = context
        isMonitoringDisplayReconfiguration = true
    }

    public func stopDisplayReconfigurationMonitoring() {
        guard isMonitoringDisplayReconfiguration, let context = displayCallbackContext else {
            displayReconfigurationHandler = nil
            return
        }
        CGDisplayRemoveReconfigurationCallback(
            betterTileDisplayReconfigurationCallback,
            Unmanaged.passUnretained(context).toOpaque()
        )
        context.system = nil
        displayCallbackContext = nil
        isMonitoringDisplayReconfiguration = false
        displayReconfigurationHandler = nil
    }

    fileprivate func displayConfigurationChanged(_ flags: CGDisplayChangeSummaryFlags) {
        displayReconfigurationHandler?(flags)
    }

    public func setWindowEventHandler(_ handler: (@MainActor (WindowSystemEvent) -> Void)?) {
        eventHandler = handler
    }

    public func startWindowObservation() {
        guard AXIsProcessTrusted() else { return }
        synchronizeObservers()
    }

    public func refreshApplicationObservers(repairingAccess: Bool = false) {
        guard AXIsProcessTrusted() else { return }
        synchronizeObservers(repairingAccess: repairingAccess)
        retryPendingEnhancedUserInterfaceRestores()
    }

    public func stopWindowObservation() {
        observationCallbackContext?.system = nil
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeAll()
        observationLifetime.removeAll()
        registrations.removeAll()
        creationElements.removeAll()
        observationCallbackContext = nil
    }

    public func requestAccessibilityPermission(prompt: Bool) -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public var accessibilityScope: AccessibilityScope {
        if #available(macOS 27.3, *) {
            guard let all = Self.mayControl(bundle: nil) else { return .unknown }
            return all ? .allApplications : .selectedApplications
        }
        return .allApplications
    }

    /// Xcode 26.6 does not declare these constants. A build using the older
    /// SDK still stops on an actual denial, even after a positive trust check.
    /// Only the scope check asks about all apps. Never prompt here.
    private static func mayControl(bundle: String?) -> Bool? {
        #if compiler(>=6.4.4)
        if #available(macOS 27.3, *) {
            let target = bundle as CFString? ?? kAXTrustedCheckTargetAllApplications
            return AXIsProcessTrustedWithOptions([
                kAXTrustedCheckOptionTargetBundleIdentifier as String: target
            ] as CFDictionary)
        }
        #endif
        return nil
    }

    public func resetCachedWindows() {
        unreadableApplicationHolds.removeAll()
        unreadWindowClosure.reset()
        metadata.removeAll()
        elements.removeAll()
        identities.removeAll()
        pickerVisits.removeAll()
        unresolvedPickerSpaces.removeAll()
        unlocatedPickerBundles.removeAll()
        omittedPickerProcesses.removeAll()
        unreachableWindows.removeAll()
        unreadOnScreenWindowIDs.removeAll()
        unreadVisibleApplicationBundles.removeAll()
        unreadApplicationsOnlyOnScreen.removeAll()
        snapshotCache.invalidate()
        snapshotGeneration &+= 1
        nativeObservationGeneration = nil
        lastNativeDesktopObservation = nil
        launchRecords.removeAll()
        minimumSizeLearner = WindowMinimumSizeLearner()
        stopWindowObservation()
    }

    @discardableResult
    public func observeApplicationEnforcedMinimum(
        windowID: WindowID,
        requested: BTRect,
        baseline: BTRect,
        actual: BTRect
    ) -> Bool {
        let learned = minimumSizeLearner.observe(
            windowID: windowID,
            application: metadata.applicationKeys[windowID],
            requested: requested,
            baseline: baseline,
            actual: actual,
            now: ProcessInfo.processInfo.systemUptime
        )
        // As on every other learning path, a new measurement starts a new
        // snapshot generation.
        if learned { snapshotGeneration &+= 1 }
        return learned
    }

    /// Measures the minimum size of windows that just appeared, before their
    /// first placement. Few applications report their minimum, but most
    /// clamp a size write synchronously: asking for a tiny size and reading
    /// the size back gives the exact minimum in about 10 ms. The original
    /// size is restored at once. A window that kept its size gives no
    /// measurement: it can be at its minimum already, or its application can
    /// apply sizes late. Only for new windows, which are animating in and
    /// about to move, and for a hidden tab about to be shown; never for
    /// settled, visible windows. Each window is probed at most once.
    public func probeMinimumSizes(for ids: Set<WindowID>, validating isCurrent: () -> Bool) -> MinimumSizeProbeOutcome {
        var outcome = MinimumSizeProbeOutcome()
        guard AXIsProcessTrusted() else { outcome.wasInterrupted = true; return outcome }
        var measured = false
        // A window with its own measurement is not probed again. A window
        // that has only its application's seed is: the seed came from another
        // window, which can have a larger minimum. Until the probe measures
        // the window, it plans with the seed. Its own measurement then
        // replaces the seed for it and becomes the application's new seed.
        for id in minimumSizeLearner.windowsNeedingMeasurement(ids).sorted() {
            guard let element = elements[id] ?? refreshElement(for: id),
                  isSettable(kAXSizeAttribute, on: element),
                  (try? requireResponsive(element)) != nil,
                  let position: CGPoint = axValue(kAXPositionAttribute, from: element, type: .cgPoint),
                  let original: CGSize = axValue(kAXSizeAttribute, from: element, type: .cgSize) else { continue }
            var tiny = CGSize(width: 1, height: 1)
            var restore = original
            guard let tinyValue = AXValueCreate(.cgSize, &tiny),
                  let restoreValue = AXValueCreate(.cgSize, &restore) else { continue }
            // As for a frame write: with enhanced accessibility on, an
            // application can reinterpret the size writes.
            let enhancedUserInterface = suspendEnhancedUserInterfaceIfNeeded(for: element)
            defer { if !enhancedInterface.isBatching { enhancedInterface.settle(enhancedUserInterface, using: liveEnhancedInterfaceAccess) } }
            AXUIElementSetMessagingTimeout(element, Self.frameWriteMessagingTimeout)
            defer { AXUIElementSetMessagingTimeout(element, 0) }
            minimumSizeLearner.discardClampCandidate(for: id)
            guard isCurrent() else { outcome.wasInterrupted = true; break }
            outcome.startedWindowIDs.insert(id)
            let wroteMeasurement = Self.setFrameAttribute(element, kAXSizeAttribute, tinyValue) == .success
            if wroteMeasurement { minimumSizeLearner.recordProbe(of: id) }
            let clamped: CGSize? = wroteMeasurement ? axValue(kAXSizeAttribute, from: element, type: .cgSize) : nil
            // Confirm the original size; try once more before reporting it.
            let sizeRestored = (0..<2).contains { _ in
                // Not gated: putting the user's window back outweighs a timeout.
                _ = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, restoreValue)
                guard let size: CGSize = axValue(kAXSizeAttribute, from: element, type: .cgSize) else { return false }
                return abs(size.width - original.width) <= 1 && abs(size.height - original.height) <= 1
            }
            // Some applications move a window to keep it on screen when it
            // shrinks; put its position back too, even when the size stayed off.
            let positionRestored = Self.restorePosition(element, to: position)
            if !sizeRestored || !positionRestored { outcome.unrestoredWindowIDs.insert(id) }
            guard let clamped else { continue }
            // Only an axis that shrank and stopped is a minimum. A kept size
            // stays unmeasured; the restore above leaves nothing to confirm.
            if minimumSizeLearner.observeProbe(
                windowID: id, application: metadata.applicationKeys[id],
                original: BTSize(width: original.width, height: original.height),
                clamped: BTSize(width: clamped.width, height: clamped.height)
            ) {
                measured = true
            }
            // The window had no measurement before this probe.
            let application = metadata.applicationKeys[id] ?? "unknown"
            if let size = minimumSizeLearner.learnedSizes[id] {
                Self.log.debug("""
                    probe measured a \(application, privacy: .private) window: \
                    minimum \(size.width, format: .fixed(precision: 0)) x \(size.height, format: .fixed(precision: 0))
                    """)
            } else {
                Self.log.debug("probe measured nothing for a \(application, privacy: .private) window")
            }
        }
        if measured { snapshotGeneration &+= 1 }
        if !outcome.wasInterrupted, !isCurrent() { outcome.wasInterrupted = true }
        return outcome
    }

    public func focusedWindow() throws -> WindowSnapshot? {
        let interval = Self.signposter.beginInterval("focusedWindow")
        defer { Self.signposter.endInterval("focusedWindow", interval) }
        try ensurePermission()
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        #if DEBUG
        let tracePID = frontmostPID ?? getpid()
        ArrivalTrace.shared.record("focus_read_started", pid: tracePID)
        defer { ArrivalTrace.shared.record("focus_read_finished", pid: tracePID) }
        #endif
        let candidates = ([frontmostPID].compactMap { $0 } + recentApplicationPIDs)
            .reduce(into: [pid_t]()) { result, pid in
                if !result.contains(pid) { result.append(pid) }
            }

        let availableDisplays = snapshotDisplays()
        let focused: WindowSnapshot? = try focusAccess.firstWindow(in: candidates, name: {
            self.runningApplicationLookup($0)?.localizedName
        }) { pid in
            guard pid != getpid(), let application = runningApplicationLookup(pid),
                  !application.isTerminated else { return nil }
            guard Self.shouldManageApplication(
                processIdentifier: application.processIdentifier,
                ownProcessIdentifier: getpid(),
                activationPolicy: application.activationPolicy,
                isHidden: application.isHidden,
                includeHidden: false
            )
            else { return nil }

            // Only a managed app can be the target. Without a bundle
            // identifier the actual read decides, as on older SDKs.
            if let bundle = application.bundleIdentifier, Self.mayControl(bundle: bundle) == false {
                throw FocusAccess.refusal(for: application.localizedName)
            }
            let appElement = makeApplicationElement(pid: pid)
            let applicationInstance = applicationInstance(for: application)
            if let snapshot = focusAccess.candidateWindow(attribute: { attribute -> AXUIElement? in
                self.value(attribute, from: appElement)
            }, windows: {
                self.value(kAXWindowsAttribute, from: appElement) ?? []
            }, needsConfirmation: {
                self.minimumSizeLearner.needsSizeConfirmation(for: $0)
            }, read: {
                self.snapshot(
                    $0,
                    application: applicationInstance,
                    bundleIdentifier: application.bundleIdentifier,
                    displays: availableDisplays
                ).flatMap(self.classifyByNativeMembership)
            }) {
                return snapshot
            }
            // A front application that stopped answering still has the
            // user's focus. Falling back to a recent application would act
            // on a window the user is not looking at.
            if pid == frontmostPID, Self.isUnresponsive(pid) {
                throw WindowSystemError.operationFailed(Self.unresponsiveApplicationMessage)
            }
            return nil
        }
        if let focused {
            retainRecent(focused.id)
            if let element = elements[focused.id] {
                registerWindowNotifications(element, snapshot: focused)
            }
        }
        return focused
    }

    /// Windows that the last complete sweep did not return, although its
    /// window-server list showed them on screen: Accessibility omitted a
    /// window that the user can still see. It reuses the sweep's own list.
    /// Empty when the list or the exact window identities are not available.
    public private(set) var unreadOnScreenWindowIDs: Set<WindowID> = []
    public private(set) var unreadVisibleApplicationBundles = [String]()
    /// A subset of the unread apps, verified by the same full picker sweep.
    public private(set) var unreadApplicationsOnlyOnScreen = Set<String>()

    /// Windows seen by an earlier sweep, kept in memory only. Saved Layouts uses them to say that an
    /// app's window is on another desktop, and the Workspaces page for its icons. Nothing here is persisted
    /// or used to move a window.
    public func knownWindows() -> [WindowSnapshot] {
        metadata.knownSnapshots.values.filter { identities.records[$0.id] != nil }
    }

    /// A window can be announced without an ID. Confirm its owner's
    /// launch before treating that missing window as hidden.
    public func isKnownApplicationHidden(_ processIdentifier: Int32) -> Bool {
        guard let token = launchRecords[processIdentifier]?.launchToken,
              let application = runningApplicationLookup(processIdentifier),
              !application.isTerminated, application.isHidden else { return false }
        return application.launchDate?.timeIntervalSinceReferenceDate.bitPattern == token
    }

    /// Hidden applications are skipped by AX inventory, but their known
    /// windows still exist. This uses public application state without AX reads.
    public var hiddenApplicationWindowIDs: Set<WindowID> {
        guard !identities.records.isEmpty, !launchRecords.isEmpty else { return [] }
        let applications = Set(NSWorkspace.shared.runningApplications.compactMap { application -> ApplicationLaunchInstance? in
            Self.hiddenApplicationLaunch(
                isHidden: { application.isHidden },
                launchToken: { application.launchDate?.timeIntervalSinceReferenceDate.bitPattern },
                recordedLaunch: launchRecords[application.processIdentifier].map { ($0.launchToken, $0.instance) }
            )
        })
        guard !applications.isEmpty else { return [] }
        return identities.windowIDs(belongingTo: applications)
    }

    /// Ask AppKit for a launch date only when a hidden application has a
    /// recorded date to compare. A PID alone cannot identify a launch.
    nonisolated static func hiddenApplicationLaunch(
        isHidden: () -> Bool,
        launchToken: () -> UInt64?,
        recordedLaunch: (launchToken: UInt64?, instance: ApplicationLaunchInstance)?
    ) -> ApplicationLaunchInstance? {
        guard let recordedLaunch, let expected = recordedLaunch.launchToken,
              isHidden(), launchToken() == expected else { return nil }
        return recordedLaunch.instance
    }

    /// Whether a complete inventory already saw a regular window of exactly this launch. The window can be closed now.
    /// An app that did not show one can still be preparing it. False also means unknown, and true authorizes nothing.
    public func hasShownWorkspaceWindow(processIdentifier: Int32, launchDate: Date) -> Bool {
        currentLaunch(processIdentifier, launchDate)?.hasShownWorkspaceWindow == true
    }

    /// A window can still be listed after two observations on its desktop
    /// confirmed that it closed. Only the same launch can own that window.
    public func keepsClosedWorkspaceWindow(processIdentifier: Int32, launchDate: Date) -> Bool {
        guard !unreachableWindows.closed.isEmpty, let record = currentLaunch(processIdentifier, launchDate) else { return false }
        return unreachableWindows.hasClosedWindow(of: record.instance)
    }

    private func currentLaunch(_ pid: Int32, _ date: Date) -> LaunchRecord? {
        guard let record = launchRecords[pid], record.launchToken == date.timeIntervalSinceReferenceDate.bitPattern,
              let app = runningApplicationLookup(pid),
              record.matches(app, token: app.launchDate?.timeIntervalSinceReferenceDate.bitPattern) else { return nil }
        return record
    }

    /// - Parameters:
    ///   - windows: What the inventory returned: on screen, on a desktop that shows, and with the windows of several desktops floating.
    ///   - candidates: The regular windows that it read, each with the launch that answered.
    func noteShownWorkspaceWindows(_ windows: [WindowSnapshot], candidates: [WindowID: ApplicationLaunchInstance]) {
        guard !candidates.isEmpty else { return }
        for window in windows where !window.isFloating {
            guard let launch = candidates[window.id], launchRecords[launch.processIdentifier]?.instance == launch else { continue }
            launchRecords[launch.processIdentifier]?.hasShownWorkspaceWindow = true
        }
    }

    /// A splash window or a dialog can come before the first window. A question without an answer is no sign of a regular one.
    static func isRegularWorkspaceWindow(_ window: WindowSnapshot, verdict: PopupWindowClassifier.Verdict?, answersState: Bool) -> Bool {
        answersState && verdict == .window && window.isEligible && !window.isFloating
            && window.constraints.isResizable && window.constraints.settabilitySource == .reported
    }

    public func visibleWindows() throws -> [WindowSnapshot] {
        var recoveryPIDs: Set<Int32>?
        return try visibleWindows(recoveryPIDs: &recoveryPIDs)
    }

    /// The two Restore commit checks also need ordinary visible windows
    /// that the application left out. Keep remote discovery out of these reads.
    public func restoreVisibleWindows() throws -> [WindowSnapshot] {
        var recoveryPIDs: Set<Int32>?
        return try visibleWindows(recoveryPIDs: &recoveryPIDs, verifyOccupants: true)
    }

    /// Consumes a PID only when its expired hold permits an inventory read.
    public func visibleWindows(recoveringApplicationPIDs: inout Set<Int32>) throws -> [WindowSnapshot] {
        var recoveryPIDs: Set<Int32>? = recoveringApplicationPIDs
        defer { recoveringApplicationPIDs = recoveryPIDs ?? [] }
        return try visibleWindows(recoveryPIDs: &recoveryPIDs)
    }

    /// Include only windows read in this sweep. Older metadata cannot authorize a focus.
    public func pickerWindows(includeRemote: Bool = true, app: String? = nil) throws -> [WindowSnapshot] {
        pickerVisits.removeAll(keepingCapacity: true)
        unresolvedPickerSpaces.removeAll(keepingCapacity: true)
        var pids: Set<Int32>?
        var observed: [WindowSnapshot] = []
        var candidates = [WindowServerRecord]()
        omittedPickerProcesses.removeAll(keepingCapacity: true)
        let local = try visibleWindows(recoveryPIDs: &pids, includeRemote: includeRemote, previewApp: app,
                                       pickerCandidates: { candidates = $0 }, observed: { observed.append($0) })
        // Retain fresh AX evidence for Restore. Its desktop is read separately
        // because a minimize notification removes it from the layout map.
        guard let desktop = nativeDesktopObservation() else { return local }
        let seen = Set(local.map(\.id))
        let additional = observed.filter { window in
            guard !seen.contains(window.id) else { return false }
            if pickerVisits[window.id] != nil { return includeRemote }
            if window.isMinimized { return app == nil || app == window.bundleIdentifier }
            guard let spaces = desktop.windowMembership[window.id],
                  spaces.count == 1, let space = spaces.first else {
                if includeRemote, window.isEligible, !window.isFloating {
                    unlocatedPickerBundles.insert(window.bundleIdentifier ?? "")
                }
                return false
            }
            return window.isFullScreen || (includeRemote && !desktop.currentSpaceByDisplay.values.contains(space))
        }
        // Match the local sweep’s stable order for windows without focus history.
        let windows = local + additional.sorted { $0.id < $1.id }
        if includeRemote {
            omittedPickerProcesses = WindowServerIndex.omittedPickerProcesses(candidates, windows: windows) {
                pickerVisits[$0]?.number ?? identities.exactWindowID(for: $0)
            }
        }
        return windows
    }

    private func visibleWindows(recoveryPIDs: inout Set<Int32>?, includeRemote: Bool = false,
                                previewApp: String? = nil, verifyOccupants: Bool = false,
                                pickerCandidates: ([WindowServerRecord]) -> Void = { _ in },
                                observed: ((WindowSnapshot) -> Void)? = nil) throws -> [WindowSnapshot] {
        let interval = Self.signposter.beginInterval("completeSweep")
        defer { Self.signposter.endInterval("completeSweep", interval) }
        try ensurePermission()
        unlocatedPickerBundles.removeAll(keepingCapacity: true)
        unreadApplicationsOnlyOnScreen.removeAll(keepingCapacity: true)
        unreachableWindows.beginSweep()
        // Even an app-scoped refresh can authorize process activation.
        let checkVisible = verifyOccupants || includeRemote
        let windowServer = windowServerIndex(collectVisits: includeRemote && exactWindowIDResolver.isAvailable,
                                             checkVisible: checkVisible)
        // Enumerated once per sweep. Resolving the containing display per
        // window used to re-read every NSScreen for every window.
        let availableDisplays = snapshotDisplays()
        var snapshots: [WindowSnapshot] = []
        var refreshedElements: [WindowID: AXUIElement] = [:]
        var observedApplications: [ApplicationLaunchInstance: Set<CFHashCode>] = [:]
        var incompleteLaunches = Set<ApplicationLaunchInstance>()
        let visitPIDs = Set(windowServer?.visitCandidates.map(\.processIdentifier) ?? [])
        var pickerApplications: [ApplicationLaunchInstance: NSRunningApplication] = [:]
        var pickerReferences: [ApplicationLaunchInstance: [CGWindowID: AXUIElement]] = [:]
        // Applications that reported a window without its exact number.
        var unnumberedLaunches = Set<ApplicationLaunchInstance>()
        let heldBefore = unreadableApplicationHolds
        unreadableApplicationHolds.removeAll()
        let prepared = ApplicationInventorySweep.prepare(
            running: NSWorkspace.shared.runningApplications,
            processIdentifier: \.processIdentifier,
            isManaged: { application in
                Self.shouldManageApplication(
                    processIdentifier: application.processIdentifier,
                    ownProcessIdentifier: getpid(),
                    activationPolicy: application.activationPolicy,
                    isHidden: application.isHidden,
                    includeHidden: false
                )
            },
            previousHolds: heldBefore,
            retainRunning: { pids in Self.unresponsiveApplications.withLock { $0.retainProcessIdentifiers(pids) } },
            admitChangedLaunch: { application in
                // Admit every launch, first-seen ones too, before any read.
                let previous = launchRecords[application.processIdentifier]?.instance
                let admitted = applicationInstance(for: application)
                // A failed first AXWindows read has no cached identities.
                // Retain the managed launch even if the sweep skips it.
                if includeRemote, visitPIDs.contains(application.processIdentifier),
                   previewApp == nil || application.bundleIdentifier == previewApp {
                    pickerApplications[admitted] = application
                }
                return previous != nil && admitted != previous
            }
        )
        let applications = prepared.applications
        let previousHolds = prepared.previousHolds
        var lateOnScreen: [(candidate: LateOnScreenRecheck.Candidate, element: AXUIElement)] = []
        // Only for a launch that did not show a regular window before.
        var firstRegularWindows: [WindowID: ApplicationLaunchInstance] = [:]
        unreadableApplicationHolds = ApplicationInventorySweep.run(
            applications,
            processIdentifier: \.processIdentifier,
            previousHolds: previousHolds,
            recoveryPIDs: &recoveryPIDs,
            now: { ProcessInfo.processInfo.systemUptime },
            gate: { Self.unresponsiveApplications.withLock { $0 } }
        ) { application in
            let pid = application.processIdentifier
            let applicationInstance = applicationInstance(for: application)
            let appElement = makeApplicationElement(pid: application.processIdentifier)
            #if DEBUG
            ArrivalTrace.shared.record("readiness_attempt", pid: pid, reason: "ax_windows_inventory")
            #endif
            let remote = pickerApplications[applicationInstance] != nil
            guard let read = applicationWindows(appElement, includeRemote: remote) else {
                #if DEBUG
                ArrivalTrace.shared.record("readiness_outcome", pid: pid, outcome: "inventory_unreadable", reason: "ax_windows_inventory")
                #endif
                return
            }
            let windows = read.windows
            #if DEBUG
            ArrivalTrace.shared.record("readiness_outcome", pid: pid,
                outcome: windows.isEmpty ? "no_windows" : "windows_present", reason: "ax_windows_inventory")
            #endif
            // Only AXWindows can supply closure evidence or enter the ordinary sweep.
            if remote, !application.isHidden, !application.isTerminated, !Self.isUnresponsive(pid) {
                // An empty map means AXWindows succeeded with no supplemental
                // references. A missing map means the launch was unreadable.
                pickerReferences[applicationInstance] = read.references(
                    for: pid, owner: Self.processIdentifier(of:), number: exactWindowIDResolver.windowID(for:)
                )
            }
            let listed = Set(windows.map { CFHash($0) })
            observedApplications[applicationInstance] = listed
            // A window without a number could be the known one that looks missing.
            if pickerReferences[applicationInstance] != nil || identities.records.values.contains(where: {
                $0.application == applicationInstance && $0.accessibilityHashes.isDisjoint(with: listed)
            }), windows.contains(where: { exactWindowIDResolver.windowID(for: $0) == nil }) {
                unnumberedLaunches.insert(applicationInstance)
            }
            for window in windows {
                var answersState = true
                guard let snapshot = snapshot(
                    window,
                    application: applicationInstance,
                    bundleIdentifier: application.bundleIdentifier,
                    displays: availableDisplays,
                    unreadable: {
                        // AXWindows can succeed before one of its windows is
                        // ready. No registry entry exists for that first read.
                        guard !incompleteLaunches.contains(applicationInstance) else { return }
                        let number = exactWindowIDResolver.windowID(for: window)
                        if windowServer?.needsVisibleRead(number, processIdentifier: pid) != false {
                            incompleteLaunches.insert(applicationInstance)
                        }
                    },
                    unansweredState: { answersState = false }
                ) else { continue }
                if let observed {
                    observed(snapshot)
                    // Keep the AX element for an exact, targeted recheck on
                    // Restore. It never enters the visible-window cache.
                    if snapshot.isMinimized, !snapshot.isFullScreen {
                        refreshedElements[snapshot.id] = window
                    }
                }
                // Without the WindowServer list nothing proves that a window is on screen.
                if windowServer != nil, launchRecords[pid]?.hasShownWorkspaceWindow == false,
                   Self.isRegularWorkspaceWindow(snapshot, verdict: metadata.popupVerdicts[snapshot.id], answersState: answersState) {
                    firstRegularWindows[snapshot.id] = applicationInstance
                }
                let isFirstSeen = metadata.knownSnapshots[snapshot.id] == nil
                metadata.knownSnapshots[snapshot.id] = snapshot
                if let windowServer,
                   !windowServer.contains(
                       snapshot,
                       exactWindowID: identities.exactWindowID(for: snapshot.id)
                   ) {
                    // Only an exact identity can be re-checked; without one, the next sweep decides.
                    if isFirstSeen, let exactID = identities.exactWindowID(for: snapshot.id) {
                        lateOnScreen.append((LateOnScreenRecheck.Candidate(snapshot: snapshot, exactWindowID: exactID), window))
                    }
                    #if DEBUG
                    if ArrivalTrace.shared.isEnabled {
                        let exactID = identities.exactWindowID(for: snapshot.id)
                        ArrivalTrace.shared.disposition("inventory_omitted", windowID: snapshot.id, reason: exactID.map {
                            windowServer.containsIdentity($0, processIdentifier: snapshot.processIdentifier)
                                ? "window_server_not_on_screen" : "window_server_no_record"
                        } ?? "window_server_no_matching_frame")
                    }
                    #endif
                    continue
                }
                snapshots.append(snapshot)
                refreshedElements[snapshot.id] = window
                if metadata.managedWindowIDs.contains(snapshot.id) || metadata.recentWindowIDs.contains(snapshot.id) {
                    registerWindowNotifications(window, snapshot: snapshot)
                }
            }
        }
        let admittedLate = LateOnScreenRecheck.admitted(lateOnScreen.map(\.candidate)) { targetedWindowServerIndex(ids: $0) }
        for entry in lateOnScreen where admittedLate.contains(entry.candidate.snapshot.id) {
            #if DEBUG
            ArrivalTrace.shared.disposition("inventory_recheck_admitted", windowID: entry.candidate.snapshot.id,
                reason: "window_server_on_screen_after_read")
            #endif
            snapshots.append(entry.candidate.snapshot)
            refreshedElements[entry.candidate.snapshot.id] = entry.element
        }
        let retainedIDs = metadata.managedWindowIDs.union(metadata.recentWindowIDs).union(metadata.minimizedWindowIDs)
        elements = elements.filter { retainedIDs.contains($0.key) }
        elements.merge(refreshedElements) { _, latest in latest }
        removeCachedState(for: identities.removeClosedWindowsAfterSweep(
            observedApplications: observedApplications,
            windowServer: windowServer,
            accessibilityStatus: { windowID in
                guard let element = elements[windowID] else { return nil }
                var role: CFTypeRef?
                return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            }
        ), notifyClosure: true)
        // An unread application gives no Accessibility evidence. The full
        // WindowServer list still proves that one of its windows closed.
        let closedWhileUnread = unreadWindowClosure.confirmClosed(
            identities.records.values.compactMap { record in
                unreadableApplicationHolds[record.application.processIdentifier] == nil ? nil
                    : UnreadWindowClosureEvidence.Candidate(windowID: record.windowID,
                        processIdentifier: record.application.processIdentifier,
                        exactWindowID: record.exactWindowID)
            },
            windowServer: windowServer
        )
        removeCachedState(for: closedWhileUnread.sorted().compactMap { identities.remove($0) }, notifyClosure: true)
        metadata.knownSnapshots = metadata.knownSnapshots.filter { identities.records[$0.key] != nil }
        let sorted = snapshots.sorted { $0.id < $1.id }
        snapshotGeneration &+= 1
        nativeObservationGeneration = nil
        let desktop = nativeDesktopObservation()
        let classified = desktop?.windowsOnCurrentSpaces(sorted) ?? sorted
        if let desktop, let windowServer {
            unreachableWindows.see(identities.records.values.compactMap { record in
                guard let number = record.exactWindowID, !incompleteLaunches.contains(record.application),
                      !unnumberedLaunches.contains(record.application),
                      let listed = observedApplications[record.application] else { return nil }
                return .init(key: .init(application: record.application, number: number),
                             isListed: !listed.isDisjoint(with: record.accessibilityHashes)
                                || metadata.minimizedWindowIDs.contains(record.windowID),
                             isOffScreen: windowServer.isOffscreenWindow(number, processIdentifier: record.application.processIdentifier),
                             spaces: desktop.windowMembership[record.windowID] ?? [])
            }, showing: Set(desktop.currentSpaceByDisplay.values))
            unreachableWindows.forget { identities.registeredWindow(application: $0.application, number: $0.number) == nil }
        }
        if includeRemote, let observed, let desktop, let windowServer {
            // AXWindows can omit every window on an inactive desktop. Only the
            // picker needs these reads. Reuse this sweep's launch and display
            // evidence, and never add an omitted window to the layout cache.
            unreachableWindows.update(
                rows: windowServer.visitCandidates, showing: Set(desktop.currentSpaceByDisplay.values),
                covers: { previewApp == nil || pickerApplications[$0] != nil },
                launch: { row in
                    guard let launch = launchRecords[row.processIdentifier]?.instance,
                          let app = pickerApplications[launch], !app.isHidden, !app.isTerminated else { return nil }
                    return launch
                }, lists: { key in
                    guard let id = identities.registeredWindow(application: key.application, number: key.number),
                          let record = identities.records[id] else { return false }
                    return metadata.minimizedWindowIDs.contains(id)
                        || observedApplications[key.application]?.isDisjoint(with: record.accessibilityHashes) == false
                }, answers: { launch in
                    pickerReferences[launch] != nil && !unnumberedLaunches.contains(launch) && !incompleteLaunches.contains(launch)
                }, desktops: { key in
                    // This sweep has already read the desktops of the known windows.
                    identities.registeredWindow(application: key.application, number: key.number)
                        .flatMap { desktop.windowMembership[$0] } ?? nativeDesktopProvider.desktops(of: key.number, in: desktop)
                }
            )
            let candidates = windowServer.visitCandidates.filter { !unreachableWindows.numbers.contains($0.windowID) }
            pickerCandidates(candidates)
            let omitted = identities.records.values.filter { record in
                if let number = record.exactWindowID, unreachableWindows.numbers.contains(number) { return false }
                if let previewApp, launchRecords[record.application.processIdentifier]?.bundleIdentifier != previewApp {
                    return false
                }
                return record.pickerReference != nil && record.needsPickerRead(
                    observed: observedApplications[record.application], desktop: desktop, server: windowServer)
            }
            // A focus read can bind an exact window before AXWindows ever
            // lists it. There is no layout snapshot to re-read in that case.
            // Keep its card visit-only and use the same bounded read as for
            // an unbound first sighting.
            var focusOnly: [CGWindowID: WindowIdentityRecord] = [:]
            for record in omitted {
                if metadata.knownSnapshots[record.windowID] == nil, let number = record.exactWindowID {
                    focusOnly[number] = record
                } else if let window = readPickerWindow(record, displays: availableDisplays) {
                    observed(window)
                }
            }
            discoverPickerWindows(candidates, applications: pickerApplications,
                                  references: pickerReferences, focusOnly: focusOnly, desktop: desktop, observed: observed)
        }
        snapshotCache.recordFullSweep(classified)
        noteShownWorkspaceWindows(classified, candidates: firstRegularWindows)
        let returnedIDs = Set(classified.map(\.id))
        #if DEBUG
        if ArrivalTrace.shared.isEnabled {
            for snapshot in sorted where !returnedIDs.contains(snapshot.id) {
                ArrivalTrace.shared.disposition("inventory_omitted", windowID: snapshot.id, reason: "not_on_current_space")
            }
        }
        #endif
        // Even a successful AXWindows list can omit a window before its
        // first observation. Repeat this comparison at Restore commit.
        let unreported = checkVisible
            ? windowServer?.unreportedVisibleApplications(classified, number: identities.exactWindowID(for:)) ?? []
            : []
        if let index = windowServer, !index.ambiguousProcesses.isEmpty {
            for app in applications where index.ambiguousProcesses.contains(app.processIdentifier) {
                unlocatedPickerBundles.insert(app.bundleIdentifier ?? "")
            }
        }
        unreadVisibleApplicationBundles = applications.compactMap { application in
            let pid = application.processIdentifier
            guard windowServer?.hasOnScreenWindow(of: pid) != false,
                  let launch = launchRecords[pid]?.instance,
                  observedApplications[launch] == nil || incompleteLaunches.contains(launch) || unreported.contains(pid),
                  !application.isHidden, !application.isTerminated else { return nil }
            return application.bundleIdentifier ?? ""
        }
        // Preserve the public picker if the server read failed. Save and
        // Restore cannot treat an unverified list as a complete desktop.
        if checkVisible && windowServer == nil { unreadVisibleApplicationBundles.append("") }
        if includeRemote, previewApp == nil, let windowServer, !unreadVisibleApplicationBundles.isEmpty {
            let unread = Set(unreadVisibleApplicationBundles)
            var bundles = [pid_t: String]()
            for app in applications {
                if let bundle = app.bundleIdentifier, unread.contains(bundle) { bundles[app.processIdentifier] = bundle }
            }
            unreadApplicationsOnlyOnScreen = windowServer.onlyOnScreen(in: bundles)
        }
        unreadOnScreenWindowIDs = windowServer.map { index in
            Set(identities.records.values.compactMap { record in
                guard !returnedIDs.contains(record.windowID),
                      let exactID = record.exactWindowID,
                      index.isOnScreen(exactID, processIdentifier: record.application.processIdentifier)
                else { return nil }
                return record.windowID
            })
        } ?? []
        return classified
    }

    /// The caller checks the running launch and its installed bundle before this read.
    /// AXWindows can omit other desktops, so WindowServer must also report no window.
    public static func confirmsWindowlessProcess(_ pid: pid_t, verifiedBundleIdentifier: String? = nil,
                                                unreachable: Set<CGWindowID> = []) -> Bool {
        guard pid > 0, AXIsProcessTrusted(), !isUnresponsive(pid) else { return false }
        let app = AXUIElementCreateApplication(pid)
        // The extra Finder checks share the original read timeout.
        let deadline = ProcessInfo.processInfo.systemUptime + TimeInterval(defaultMessagingTimeout)
        func read(_ element: AXUIElement, _ call: () -> AXError) -> Bool {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, !Task.isCancelled,
                  AXUIElementSetMessagingTimeout(element, Float(remaining)) == .success else { return false }
            defer { AXUIElementSetMessagingTimeout(element, 0) }
            return gatedCall(element, call) == .success
        }
        return confirmsWindowlessProcess(pid, verifiedBundleIdentifier: verifiedBundleIdentifier, unreachable: unreachable, count: {
            var count = -1
            guard read(app, {
                AXUIElementGetAttributeValueCount(app, kAXWindowsAttribute as CFString, &count)
            }) else { return nil }
            return count
        }, windows: { () -> [AXUIElement]? in
            // Ask for one extra entry to catch a window arriving after the count.
            var raw: CFArray?
            guard read(app, { AXUIElementCopyAttributeValues(app, kAXWindowsAttribute as CFString, 0, 2, &raw) }),
                  let entries = raw as? [AnyObject],
                  entries.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
            return entries.map { unsafeDowncast($0, to: AXUIElement.self) }
        }, owner: processIdentifier(of:), role: { element in
            var raw: CFTypeRef?
            guard read(element, { AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &raw) }) else { return nil }
            return raw as? String
        }, records: {
            CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [NSDictionary]
        })
    }

    static func confirmsWindowlessProcess<Window>(
        _ pid: pid_t, verifiedBundleIdentifier: String?, unreachable: Set<CGWindowID> = [],
        count: () -> Int?, windows: () -> [Window]?, owner: (Window) -> pid_t, role: (Window) -> String?,
        records: () -> [NSDictionary]?
    ) -> Bool {
        guard let initial = count() else { return false }
        if initial != 0 {
            // Finder reports the desktop itself as one scroll area. A changed
            // list or an unanswered question cannot establish that it is alone.
            guard verifiedBundleIdentifier == "com.apple.finder", initial == 1,
                  let entries = windows(), entries.count == 1, let desktop = entries.first,
                  owner(desktop) == pid, role(desktop) == kAXScrollAreaRole, count() == initial else { return false }
        }
        return hasNoOrdinaryWindows(pid, in: records(), unreachable: unreachable)
    }

    /// Every application also has layer-zero strips for its menu bar. Only a
    /// row with the size of a window counts, and a row without one can be any.
    static func hasNoOrdinaryWindows(_ pid: pid_t, in records: [NSDictionary]?, unreachable: Set<CGWindowID> = []) -> Bool {
        guard let records, !records.isEmpty else { return false }
        return records.allSatisfy { record in
            guard let owner = record[kCGWindowOwnerPID] as? NSNumber else { return false }
            if owner.int32Value != pid { return true }
            guard let layer = record[kCGWindowLayer] as? NSNumber else { return false }
            if layer.intValue != 0 { return true }
            if let number = record[kCGWindowNumber] as? NSNumber, unreachable.contains(number.uint32Value) { return true }
            guard let bounds = record[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            return !WindowServerRecord.hasWindowSize(BTRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height))
        }
    }

    private func applicationWindows(_ app: AXUIElement, includeRemote: Bool) -> PickerWindowDiscovery<AXUIElement>? {
        PickerWindowDiscovery.read(includeRemote: includeRemote, batch: { names in
            var values: CFArray?
            let result = Self.gatedCall(app) {
                AXUIElementCopyMultipleAttributeValues(app, names as CFArray, [], &values)
            }
            return (result, values as? [Any])
        }, decode: { value in
            guard CFGetTypeID(value as CFTypeRef) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(value as AnyObject, to: AXUIElement.self)
        }, fallback: {
            value(kAXWindowsAttribute, from: app)
        })
    }

    /// AXWindows can be empty until the first visit to an app's desktop.
    /// Require a successful read of that same launch and a fresh, unambiguous
    /// desktop. Do not substitute WindowServer data for a failed AX recheck.
    private func discoverPickerWindows(_ candidates: [WindowServerRecord],
                                       applications: [ApplicationLaunchInstance: NSRunningApplication],
                                       references: [ApplicationLaunchInstance: [CGWindowID: AXUIElement]],
                                       focusOnly: [CGWindowID: WindowIdentityRecord],
                                       desktop: NativeDesktopObservation,
                                       observed: (WindowSnapshot) -> Void) {
        guard !candidates.isEmpty else { return }
        var pending: [(WindowID, WindowServerRecord, ApplicationLaunchInstance, String)] = []
        for row in candidates {
            guard let launch = launchRecords[row.processIdentifier], let bundle = launch.bundleIdentifier, !bundle.isEmpty,
                  let app = applications[launch.instance], !app.isTerminated, !app.isHidden,
                  launch.matches(app, token: app.launchDate?.timeIntervalSinceReferenceDate.bitPattern)
            else { continue }
            let id: WindowID
            if let record = focusOnly[row.windowID] {
                guard record.application == launch.instance, !metadata.minimizedWindowIDs.contains(record.windowID)
                else { continue }
                id = record.windowID
            } else if let registered = identities.registeredWindow(application: launch.instance, number: row.windowID) {
                // A previously bound number cannot be reserved as a fresh
                // visit. Its first lookup can still have lost membership.
                if !metadata.minimizedWindowIDs.contains(registered), metadata.knownSnapshots[registered]?.isMinimized != true {
                    _ = row.destination(in: desktop, spaces: desktop.windowMembership[registered]) {
                        unlocatedPickerBundles.insert(bundle)
                    }
                }
                continue
            } else {
                guard let reserved = identities.reserveVisit(application: launch.instance, number: row.windowID) else { continue }
                id = reserved
            }
            pending.append((id, row, launch.instance, bundle))
        }
        guard !pending.isEmpty else { return }
        let screens = displays()
        let numbers = Dictionary(uniqueKeysWithValues: pending.map { ($0.0, $0.1.windowID) })
        let memberships = pickerMembership(numbers, displays: screens, in: desktop)
        // All supplemental reads share one budget. A slow app cannot cost an
        // extra default messaging timeout for each of its omitted windows.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
        for (id, row, launch, bundle) in pending {
            guard let owner = row.destination(in: desktop, spaces: memberships[id], unlocated: {
                unlocatedPickerBundles.insert(bundle)
            }),
                  let screen = screens.first(where: { $0.id == owner.displayID }),
                  let running = applications[launch], running.bundleIdentifier == bundle,
                  let window = PickerWindowDiscovery.visit(
                      id: id, row: row, bundle: bundle, screen: screen, reference: focusOnly[row.windowID]?.pickerReference ?? references[launch]?[row.windowID],
                      applicationRead: references[launch] != nil && !Self.isUnresponsive(row.processIdentifier),
                      available: { !running.isHidden && !running.isTerminated },
                      attributes: { visitAttributes($0, number: row.windowID, deadline: deadline) },
                      incomplete: { unresolvedPickerSpaces[id] = owner.spaceID }
                  ) else { continue }
            pickerVisits[id] = Visit(application: launch, number: row.windowID,
                                     space: owner.spaceID, revision: identities.bindingRevision)
            observed(window)
        }
    }

    private func visitAttributes(_ element: AXUIElement, number: CGWindowID,
                                 deadline: TimeInterval) -> SnapshotAttributes? {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0, !Task.isCancelled,
              AXUIElementSetMessagingTimeout(element, Float(remaining)) == .success else { return nil }
        defer { AXUIElementSetMessagingTimeout(element, 0) }
        // Read the presentation fields only. Never probe size limits or
        // retry individual attributes for a first-visit card.
        var values: CFArray?
        let names = Array(Self.snapshotAttributeNames.prefix(7))
        guard Self.gatedCall(element, {
            AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
        }) == .success, let fields = values as? [Any],
              exactWindowIDResolver.windowID(for: element) == number else { return nil }
        return Self.parsedVisitAttributes(fields)
    }

    nonisolated static func parsedVisitAttributes(_ fields: [Any]) -> SnapshotAttributes? {
        // The ordinary snapshot defaults an unknown minimized state to false.
        // A first visit has no prior state and needs a positive answer.
        guard fields.count == 7, fields[3] as? Bool == false else { return nil }
        return parsedBatchedSnapshotAttributes(fields + [NSNull(), NSNull()])
    }

    /// Recheck one process just before activation. A first-visit number
    /// can be absent from the regular layout cache. Query the reviewed
    /// numbers together without promoting them or doing another AX sweep.
    public func desktopForActivation(of pid: Int32, onScreen: Set<WindowID>,
                                     offScreen: Set<WindowID>) -> NativeDesktopObservation? {
        guard let launch = launchRecords[pid], let app = runningApplicationLookup(pid),
              launch.matches(app, token: app.launchDate?.timeIntervalSinceReferenceDate.bitPattern),
              !app.isHidden else { return nil }
        var numbers: [WindowID: CGWindowID] = [:]
        for id in onScreen.union(offScreen) {
            if let record = identities.records[id], record.application == launch.instance,
               let number = record.exactWindowID {
                numbers[id] = number
            } else if let visit = pickerVisit(id), visit.application == launch.instance {
                numbers[id] = visit.number
            } else { return nil }
        }
        guard Set(numbers.values).count == numbers.count,
              let desktop = nativeDesktopProvider.observation(displays: displays(), exactWindowIDs: numbers),
              let index = windowServerIndex(collectVisits: true, checkVisible: true),
              index.confirmsActivation(of: pid, onScreen: Set(onScreen.compactMap { numbers[$0] }),
                                       offScreen: Set(offScreen.compactMap { numbers[$0] }),
                                       unreachable: unreachableWindows.numbers),
              !app.isTerminated, !app.isHidden else { return nil }
        return desktop
    }

    /// AX minimize events intentionally retire layout membership. Keep the
    /// new observation local to this picker or this explicit Restore request.
    public func desktopForRestoring(_ ids: Set<WindowID>, in desktop: NativeDesktopObservation) -> NativeDesktopObservation {
        let numbers = Dictionary(uniqueKeysWithValues: ids.compactMap { id -> (WindowID, CGWindowID)? in
            guard metadata.minimizedWindowIDs.contains(id), desktop.windowMembership[id] == nil,
                  let number = identities.exactWindowID(for: id) else { return nil }
            return (id, number)
        })
        guard !numbers.isEmpty else { return desktop }
        var result = desktop
        for (id, spaces) in pickerMembership(numbers, displays: displays(), in: desktop) where numbers[id] != nil {
            result.windowMembership[id] = spaces
        }
        return result
    }

    private func pickerMembership(_ numbers: [WindowID: CGWindowID], displays: [DisplaySnapshot],
                                  in desktop: NativeDesktopObservation) -> [WindowID: Set<NativeSpaceID>] {
        guard let live = nativeDesktopProvider.observation(displays: displays, exactWindowIDs: numbers),
              live.currentSpaceByDisplay == desktop.currentSpaceByDisplay,
              live.knownSpacesByDisplay == desktop.knownSpacesByDisplay,
              live.fullscreenSpaceIDs == desktop.fullscreenSpaceIDs, live.desktopOrder == desktop.desktopOrder
        else { return [:] }
        return live.windowMembership
    }

    private func pickerVisit(_ id: WindowID) -> Visit? {
        guard let visit = pickerVisits[id],
              identities.matchesVisit(id, application: visit.application, number: visit.number, asOf: visit.revision)
        else { return nil }
        return visit
    }

    public func updateManagedWindowIDs(_ ids: Set<WindowID>) {
        let releasedIDs = metadata.managedWindowIDs
            .subtracting(ids)
            .subtracting(metadata.recentWindowIDs)
            .subtracting(metadata.minimizedWindowIDs)
        for id in releasedIDs {
            if let element = elements[id] {
                unregisterWindowNotifications(element, windowID: id)
            }
        }
        metadata.managedWindowIDs = ids
        for id in ids {
            guard let element = elements[id],
                  let snapshot = try? windowSnapshot(id: id)
            else { continue }
            registerWindowNotifications(element, snapshot: snapshot)
        }
        elements = elements.filter {
            ids.contains($0.key)
                || metadata.recentWindowIDs.contains($0.key)
                || metadata.minimizedWindowIDs.contains($0.key)
        }
    }

    public func windowSnapshots(ids: Set<WindowID>) throws -> [WindowSnapshot] {
        try ids.sorted().compactMap { try windowSnapshot(id: $0) }
    }

    public func cachedVisibleWindows(
        refreshing ids: Set<WindowID>
    ) throws -> [WindowSnapshot]? {
        let interval = Self.signposter.beginInterval("targetedRefresh")
        defer { Self.signposter.endInterval("targetedRefresh", interval) }
        guard !ids.isEmpty, snapshotCache.snapshots != nil else { return nil }
        let exactIDs = Dictionary(uniqueKeysWithValues: ids.compactMap { windowID in
            identities.exactWindowID(for: windowID).map { (windowID, $0) }
        })
        guard exactIDs.count == ids.count,
              let windowServer = targetedWindowServerIndex(ids: Set(exactIDs.values))
        else {
            snapshotCache.invalidate()
            return nil
        }
        let refreshed = try windowSnapshots(ids: ids)
        guard Set(refreshed.map(\.id)) == ids,
              refreshed.allSatisfy({ snapshot in
                  windowServer.contains(
                      snapshot,
                      exactWindowID: exactIDs[snapshot.id]
                  )
              })
        else {
            snapshotCache.invalidate()
            return nil
        }
        return snapshotCache.merge(refreshed, expectedWindowIDs: ids)
    }

    /// Reads the one window a creation callback delivered: its attributes,
    /// WindowServer record, and Space membership. No application is enumerated.
    public func readCreatedWindow(token: UInt64) -> CreatedWindowRead {
        guard let entry = creationElements[token], (try? ensurePermission()) != nil else { return .unavailable }
        let element = entry.element
        let pid = entry.processIdentifier
        let application = targetedReadApplication(forPID: pid)
        guard var window = snapshot(
            element,
            application: application.instance,
            bundleIdentifier: application.bundleIdentifier,
            displays: snapshotDisplays()
        ) else {
            var role: CFTypeRef?
            let status = Self.gatedCall(element) {
                AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            }
            if status == .invalidUIElement { creationElements.removeValue(forKey: token) }
            return status == .invalidUIElement ? .unavailable : .notReady
        }
        // A floating verdict this early is provisional: keep the element and let the next read judge again.
        if window.isFloating {
            metadata.popupVerdicts[window.id] = nil
            return .window(window)
        }
        do {
            guard let exactWindowID = identities.exactWindowID(for: window.id),
                  let records = targetedWindowServerRecords(ids: [exactWindowID])
            else { return .unavailable }
            if let record = records.first(where: { $0.windowID == exactWindowID }),
               record.processIdentifier == pid, record.layer != 0 {
                // Above the normal layer, like a utility panel: the complete inventory omits it too.
                window.isFloating = true
            } else if !WindowServerIndex(records: records).contains(window, exactWindowID: exactWindowID) {
                // Not on screen yet, or on another Space: wait for the deadline's complete inventory.
                return .notReady
            }
        }
        guard !window.isFloating else { return .window(window) }
        creationElements.removeValue(forKey: token)
        guard let observation = refreshNativeDesktopObservation() else { return .window(window) }
        return observation.windowsOnCurrentSpaces([window]).first.map(CreatedWindowRead.window) ?? .unavailable
    }

    /// Reads one launched application's windows: its Accessibility window list,
    /// one targeted WindowServer read for their exact identities, and Space
    /// membership from the existing native observation. A window without an
    /// exact identity is never placed from this read: an ordinary one asks for
    /// a complete inventory instead. It sends no Accessibility message to any
    /// other application. It also retries the application's observer and its
    /// window-creation registration when either failed at launch, so that a
    /// later window can announce itself.
    public func readLaunchedApplication(processIdentifier pid: Int32) -> LaunchedApplicationRead {
        guard (try? ensurePermission()) != nil,
              let running = runningApplicationLookup(pid), !running.isTerminated,
              Self.shouldManageApplication(processIdentifier: pid, ownProcessIdentifier: getpid(),
                  activationPolicy: running.activationPolicy, isHidden: running.isHidden, includeHidden: false),
              !Self.isUnresponsive(pid)
        else { return .unavailable }
        let application = targetedReadApplication(forPID: pid)
        ensureApplicationObservation(pid)
        let appElement = makeApplicationElement(pid: pid)
        guard let elements: [AXUIElement] = value(kAXWindowsAttribute, from: appElement) else {
            return Self.isUnresponsive(pid) ? .unavailable : .notReady
        }
        let availableDisplays = snapshotDisplays()
        let snapshots = elements.compactMap {
            snapshot($0, application: application.instance, bundleIdentifier: application.bundleIdentifier,
                     displays: availableDisplays)
        }
        let exactIDs = Dictionary(uniqueKeysWithValues: snapshots.compactMap { snapshot in
            identities.exactWindowID(for: snapshot.id).map { (snapshot.id, $0) }
        })
        let visibility = LaunchedWindowVisibility.classify(snapshots, processIdentifier: pid, exactIDs: exactIDs) {
            targetedWindowServerRecords(ids: $0)
        }
        for id in visibility.provisionalFloatingIDs { metadata.popupVerdicts[id] = nil }
        let shown = visibility.shown
        // Without an exact identity, the complete inventory's frame filter decides.
        let unresolved: LaunchedApplicationRead = visibility.hasUnidentifiedWindow ? .needsCompleteInventory : .notReady
        guard shown.contains(where: { $0.isEligible && !$0.isFloating }) else { return unresolved }
        let classified = refreshNativeDesktopObservation()?.windowsOnCurrentSpaces(shown) ?? shown
        return classified.isEmpty ? unresolved : .windows(classified)
    }

    /// Installs a missing observer, or registers a missing application-level
    /// notification again. A registration can fail while an application is
    /// still starting or before the user allows access to it.
    private func ensureApplicationObservation(_ pid: pid_t) {
        guard let observer = observers[pid] else {
            if launchRecords[pid] != nil { installObserver(for: pid) }
            return
        }
        let application = makeApplicationElement(pid: pid)
        let registered = Set(registrations[pid, default: []].filter { $0.windowID == nil }.map(\.notification))
        for notification in ApplicationObservationRepair.missing(registered: registered) {
            register(notification, element: application, observer: observer, pid: pid)
        }
    }

    public func cachedVisibleWindows(adding windows: [WindowSnapshot]) -> [WindowSnapshot]? {
        // A peer that closed, hid, or left the Space without an event must not join the layout.
        let peers = snapshotCache.snapshots?.filter { $0.isEligible && !$0.isFloating } ?? []
        let exactIDs = Dictionary(uniqueKeysWithValues: peers.compactMap { peer in
            identities.exactWindowID(for: peer.id).map { (peer.id, $0) }
        })
        guard CachedPeerVisibility.allOnScreen(peers: peers, exactWindowIDs: exactIDs, windowServer: { targetedWindowServerIndex(ids: $0) }) else {
            snapshotCache.invalidate()
            return nil
        }
        return snapshotCache.merge(windows, expectedWindowIDs: Set(windows.map(\.id)))
    }

    public var pickerBindingRevision: UInt64 { identities.bindingRevision }

    public func restoreBindingIsCurrent(_ id: WindowID, asOf revision: UInt64, visit: Bool) -> Bool {
        identities.restoreBindingIsCurrent(id, asOf: revision, visit: visit)
    }

    /// Pin the reference for one synchronous, coordinator-owned request. In
    /// particular a remote window must never enter the layout element cache.
    public func withPickerWindow(_ id: WindowID, asOf revision: UInt64, remote: Bool,
                                 _ perform: (WindowSnapshot) -> Bool) -> Bool {
        guard pickerAction == nil, (try? ensurePermission()) != nil,
              let record = identities.pickerRecord(for: id, asOf: revision) else { return false }
        let target = remote ? readPickerWindow(record, displays: snapshotDisplays()) : try? windowSnapshots(ids: [id]).first
        guard let target, target.id == id, identities.pickerRecord(for: id, asOf: revision) != nil else { return false }
        pickerAction = record
        defer { pickerAction = nil }
        return perform(target)
    }

    /// The foreground check can itself refresh a window identity. Check the
    /// pinned number again at the mutation boundary and never look for a substitute.
    private func actionElement(for id: WindowID) throws -> AXUIElement {
        if let action = pickerAction {
            guard action.windowID == id, let element = action.pickerReference,
                  identities.pickerRecord(for: id, asOf: action.bindingRevision) != nil,
                  Self.processIdentifier(of: element) == action.application.processIdentifier,
                  action.matchesPickerReference(launch: action.application, hash: CFHash(element),
                                                number: exactWindowIDResolver.windowID(for: element))
            else { throw WindowSystemError.windowNotFound(id) }
            return element
        }
        guard let element = elements[id] ?? refreshElement(for: id) else { throw WindowSystemError.windowNotFound(id) }
        return element
    }

    private func focusElement(for id: WindowID) -> AXUIElement? {
        if pickerAction?.windowID == id { return try? actionElement(for: id) }
        return elements[id]
    }

    private func readPickerWindow(_ record: WindowIdentityRecord, displays: [SnapshotDisplay]) -> WindowSnapshot? {
        let id = record.windowID
        let pid = record.application.processIdentifier
        guard !Self.isUnresponsive(pid), let app = runningApplicationLookup(pid),
              app.processIdentifier == pid, !app.isTerminated,
              launchRecords[pid]?.matches(app, token: app.launchDate?.timeIntervalSinceReferenceDate.bitPattern) == true,
              Self.shouldManageApplication(processIdentifier: pid, ownProcessIdentifier: getpid(),
                  activationPolicy: app.activationPolicy, isHidden: app.isHidden, includeHidden: false),
              let bundle = app.bundleIdentifier, let known = metadata.knownSnapshots[id],
              known.processIdentifier == pid, known.bundleIdentifier == bundle else { return nil }
        let launch = applicationInstance(for: app)
        guard record.application == launch, let element = record.pickerReference,
              Self.processIdentifier(of: element) == pid,
              record.matchesPickerReference(launch: launch, hash: CFHash(element),
                                            number: exactWindowIDResolver.windowID(for: element)),
              let attributes = snapshotAttributes(element), let frame = attributes.windowFrame,
              let display = Self.display(containing: frame.center, in: displays),
              !app.isTerminated, !app.isHidden else { return nil }
        // No layout snapshot, constraint probing, learned size updates or cache writes.
        return attributes.pickerSnapshot(from: known, frame: frame, displayID: display.id,
                                         minimized: metadata.minimizedWindowIDs.contains(id))
    }

    func windowSnapshot(id: WindowID) throws -> WindowSnapshot? {
        try ensurePermission()
        guard let element = elements[id] ?? refreshElement(for: id) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        let application = targetedReadApplication(forPID: pid)
        return snapshot(
            element,
            application: application.instance,
            bundleIdentifier: application.bundleIdentifier,
            displays: snapshotDisplays()
        ).flatMap(classifyByNativeMembership)
    }

    /// Finds the running application of a process for every per-PID question this
    /// adapter asks. `RunningApplicationLookup` by default; tests replace it.
    var runningApplicationLookup: (pid_t) -> NSRunningApplication? = {
        RunningApplicationLookup.application(processIdentifier: $0)
    }

    /// Answers a per-PID bundle identifier lookup when no launch record names the
    /// launch. `RunningApplicationLookup` by default; tests replace it.
    var targetedReadBundleLookup: (pid_t) -> String? = {
        RunningApplicationLookup.application(processIdentifier: $0)?.bundleIdentifier
    }

    /// The launch and application name of one targeted read: `windowSnapshot(id:)`
    /// and `readCreatedWindow(token:)` both use it. It names the application as the
    /// complete inventory recorded it for this launch. A fresh per-PID LaunchServices
    /// lookup can briefly answer without a bundle identifier while the application
    /// runs, and a process cannot change its bundle.
    func targetedReadApplication(forPID pid: pid_t) -> (instance: ApplicationLaunchInstance, bundleIdentifier: String?) {
        let application = applicationInstance(forPID: pid)
        let record = launchRecords[pid]
        let bundleIdentifier = Self.targetedReadBundleIdentifier(
            recordInstance: record?.instance, recordBundleIdentifier: record?.bundleIdentifier,
            windowInstance: application
        ) { targetedReadBundleLookup(pid) }
        return (application, bundleIdentifier)
    }

    #if BETTERTILE_TEST_HOOKS
    /// Seeds the launch record that a complete inventory would write for `pid`.
    @discardableResult
    func recordLaunchForTesting(pid: pid_t, bundleIdentifier: String?, launchToken: UInt64? = nil) -> ApplicationLaunchInstance {
        nextLaunchGeneration &+= 1
        let instance = ApplicationLaunchInstance(processIdentifier: pid, generation: nextLaunchGeneration)
        launchRecords[pid] = LaunchRecord(launchToken: launchToken, instance: instance, bundleIdentifier: bundleIdentifier)
        return instance
    }

    /// Admits `application`'s launch as a complete inventory does.
    func admitLaunchForTesting(_ application: NSRunningApplication) -> ApplicationLaunchInstance {
        applicationInstance(for: application)
    }

    /// Seeds the hold that a sweep places on an application it could not read.
    func holdUnreadableApplicationForTesting(pid: pid_t, until deadline: TimeInterval) {
        unreadableApplicationHolds[pid] = deadline
    }
    #endif

    nonisolated static func targetedReadBundleIdentifier(
        recordInstance: ApplicationLaunchInstance?,
        recordBundleIdentifier: String?,
        windowInstance: ApplicationLaunchInstance,
        lookUp: () -> String?
    ) -> String? {
        if recordInstance == windowInstance, let recordBundleIdentifier { return recordBundleIdentifier }
        return lookUp()
    }

    func windowSnapshot(exactWindowID: CGWindowID) throws -> WindowSnapshot? {
        if let windowID = identities.windowID(forExactWindowID: exactWindowID),
           let snapshot = try windowSnapshot(id: windowID) {
            return snapshot
        }
        _ = try visibleWindows()
        guard let windowID = identities.windowID(forExactWindowID: exactWindowID) else { return nil }
        return try windowSnapshot(id: windowID)
    }

    func stageManagerWindowID(at point: BTPoint) -> CGWindowID? {
        guard let observation = stageManagerGroupResolver.observation(at: point) else { return nil }
        guard let records = targetedWindowServerRecords(ids: Set(observation.windowIDs)) else {
            stageManagerGroupResolver.logValidationFallbackOnce()
            return nil
        }
        let runningApplications = NSWorkspace.shared.runningApplications
        let knownOwnerPIDs = Set(runningApplications.map(\.processIdentifier))
        let rejectedOwnerPIDs = Set(runningApplications.compactMap { application in
            application.bundleIdentifier == "com.apple.WindowManager"
                ? application.processIdentifier
                : nil
        }).union([getpid(), observation.windowManagerPID])
        let selected = StageManagerGroupResolver.frontmostValidWindowID(
            groupWindowIDs: observation.windowIDs,
            targetedRecords: records,
            frontToBackWindowIDs: frontToBackWindowIDs(in: Set(observation.windowIDs)),
            rejectedOwnerPIDs: rejectedOwnerPIDs,
            knownOwnerPIDs: knownOwnerPIDs
        )
        if selected == nil { stageManagerGroupResolver.logValidationFallbackOnce() }
        return selected
    }

    func recordStageManagerWindowExposureFailure() {
        stageManagerGroupResolver.logExposureFallbackOnce()
    }

    /// Read from Core Graphics, which describes the displays as they are now.
    /// After a reconfiguration callback `NSScreen` can still describe the
    /// previous arrangement.
    public func displayArrangement() -> DisplayArrangement {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return DisplayArrangement(displays())
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return DisplayArrangement(displays())
        }
        return DisplayArrangement(displays: Set(ids.prefix(Int(count)).map { id in
            let bounds = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id)
            return DisplayArrangement.Display(
                id: DisplayID(rawValue: String(id)),
                frame: BTRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height),
                pixelWidth: mode?.pixelWidth ?? CGDisplayPixelsWide(id),
                pixelHeight: mode?.pixelHeight ?? CGDisplayPixelsHigh(id))
        }))
    }

    typealias SnapshotDisplay = (id: DisplayID, frame: BTRect)

    nonisolated static func precedes(_ lhs: SnapshotDisplay, _ rhs: SnapshotDisplay) -> Bool {
        let a = lhs.frame, b = rhs.frame
        return a.minX == b.minX ? a.minY < b.minY : a.minX < b.minX
    }

    @MainActor
    struct MeasuredScreen {
        let bounds: SnapshotDisplay
        let screen: NSScreen
        let number: NSNumber?

        func workArea(mainFrame: CGRect, dock: DockFootprint?) -> BTRect {
            Self.workArea(in: bounds, visibleFrame: screen.visibleFrame, mainFrame: mainFrame, dock: dock)
        }

        static func workArea(
            in bounds: SnapshotDisplay, visibleFrame: CGRect, mainFrame: CGRect, dock: DockFootprint?
        ) -> BTRect {
            let visible = CoordinateConverter.toTopLeft(visibleFrame, mainScreenFrame: mainFrame)
            guard let dock, dock.displayID == bounds.id else { return visible }
            return dock.workArea(fullFrame: bounds.frame, appKitVisibleFrame: visible)
        }

        func snapshot(mainFrame: CGRect, dock: DockFootprint?) -> DisplaySnapshot {
            let visibleFrame = workArea(mainFrame: mainFrame, dock: dock)
            let identifier = number.flatMap { number -> String? in
                guard let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
                return CFUUIDCreateString(nil, uuid) as String
            }
            return DisplaySnapshot(
                id: bounds.id,
                frame: bounds.frame,
                visibleFrame: visibleFrame,
                scaleFactor: screen.backingScaleFactor,
                isMain: screen == NSScreen.main,
                persistentIdentifier: identifier
            )
        }
    }

    /// Keep the Dock measurement in AppKit order, with the primary screen
    /// first. Every lookup uses the same ordering for shared edges.
    private func measureScreens() -> (screens: [MeasuredScreen], mainFrame: CGRect, dock: DockFootprint?) {
        let screens = NSScreen.screens
        guard let mainFrame = screens.first?.frame else { return ([], .zero, nil) }
        var measured = screens.map { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let id = DisplayID(rawValue: number?.stringValue ?? String(screen.hash))
            let frame = CoordinateConverter.toTopLeft(screen.frame, mainScreenFrame: mainFrame)
            return MeasuredScreen(bounds: (id, frame), screen: screen, number: number)
        }
        let dock = dockSpaceReader.footprint(
            displays: measured.map(\.bounds),
            whileHidden: leavesSpaceForDock
        )
        measured.sort { Self.precedes($0.bounds, $1.bounds) }
        return (measured, mainFrame, dock)
    }

    /// AX snapshots only use the screen ID and full frame for ownership
    /// and minimum-size validation. Read them afresh on each snapshot pass.
    private func snapshotDisplays() -> [SnapshotDisplay] {
        measureScreens().screens.map(\.bounds)
    }

    public func displays() -> [DisplaySnapshot] {
        let (screens, mainFrame, dock) = measureScreens()
        return screens.map { $0.snapshot(mainFrame: mainFrame, dock: dock) }
    }

    public func connectedDisplayIDs() -> Set<DisplayID> {
        Set(measureScreens().screens.lazy.map { $0.bounds.id })
    }

    public func display(id: DisplayID) -> DisplaySnapshot? {
        let (screens, mainFrame, dock) = measureScreens()
        return screens.first { $0.bounds.id == id }?.snapshot(mainFrame: mainFrame, dock: dock)
    }

    public func workArea(for displayID: DisplayID) -> BTRect? {
        let (screens, mainFrame, dock) = measureScreens()
        return screens.first { $0.bounds.id == displayID }?.workArea(mainFrame: mainFrame, dock: dock)
    }

    /// The work area of the display that holds most of `frame`.
    private func workArea(holding frame: BTRect) -> BTSize? {
        let (screens, mainFrame, dock) = measureScreens()
        let screen = screens.max {
            ($0.bounds.frame.intersection(frame)?.area ?? 0) < ($1.bounds.frame.intersection(frame)?.area ?? 0)
        }
        return screen?.workArea(mainFrame: mainFrame, dock: dock).size
    }

    /// Mission Control needs only the display topology, never a window sweep.
    public func navigationTopology(displays: [DisplaySnapshot]) -> NativeDesktopObservation? {
        nativeDesktopProvider.observation(displays: displays, exactWindowIDs: [:])
    }

    /// Empty when every desktop matches the screen. Nil when macOS did not
    /// answer or the desktop changed between reads. Never reads window names.
    public func desktopMotion(checking departures: DesktopDepartureCheck?) -> [DisplayID: NativeDesktopMotion]? {
        guard let desktop = nativeDesktopProvider.observation(displays: displays(), exactWindowIDs: [:]),
              let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [NSDictionary] else { departures?.reset(); return nil }
        let overlays = OverlayPanel.openNumbers
        let records = Self.windowServerRecords(from: info, defaultOnscreen: true)
        let motion = desktop.motion(ofWindowsOnScreen: records.compactMap { record in
            guard record.layer == 0, !overlays.contains(record.windowID) else { return nil }
            return nativeDesktopProvider.desktops(of: record.windowID, in: desktop).flatMap { $0.isEmpty ? nil : $0 }
        })
        guard motion.values.contains(.unclear) else { departures?.reset(); return motion }
        guard let live = refreshNativeDesktopObservation(),
              live.currentSpaceByDisplay == desktop.currentSpaceByDisplay else { departures?.reset(); return nil }
        // A player above normal level is still on screen. A window minimized before launch has
        // no minimize event, but its Accessibility snapshot says why it is absent.
        let onScreen = Set(records.map(\.windowID)), closed = closedWindowIDs
        func missing(_ id: WindowID) -> Bool {
            guard !closed.contains(id), metadata.knownSnapshots[id]?.isMinimized != true,
                  let number = identities.exactWindowID(for: id) else { return false }
            return !onScreen.contains(number)
        }
        let ignored = departures?.recheck(motion, on: live, missing: missing, omitted: omittedByOwners) ?? []
        return live.checkingForDepartures(motion) { !ignored.contains($0) && missing($0) }
    }

    /// Read just the window references of the missing windows' owners. An unreadable
    /// launch or an unknown reference never counts as evidence that a window closed.
    private func omittedByOwners(_ missing: Set<WindowID>) -> Bool {
        let numbers = Set(missing.compactMap { identities.exactWindowID(for: $0) })
        guard numbers.count == missing.count, let server = targetedWindowServerIndex(ids: numbers) else { return false }
        return identities.omits(missing, in: server) { owner in
            let pid = owner.processIdentifier
            guard !Self.isUnresponsive(pid), unreadableApplicationHolds[pid] == nil,
                  let app = runningApplicationLookup(pid), !app.isHidden,
                  let launch = launchRecords[pid], launch.instance == owner,
                  launch.matches(app, token: app.launchDate?.timeIntervalSinceReferenceDate.bitPattern),
                  let windows: [AXUIElement] = value(kAXWindowsAttribute, from: makeApplicationElement(pid: pid)),
                  !app.isTerminated, windows.allSatisfy({ Self.processIdentifier(of: $0) == pid }) else { return nil }
            return Set(windows.map { CFHash($0) })
        }
    }

    /// Returns nil whenever the native topology is unavailable or rejected.
    /// Callers must keep their public-API inference path for that result.
    public func nativeDesktopObservation() -> NativeDesktopObservation? {
        if nativeObservationGeneration == snapshotGeneration {
            return lastNativeDesktopObservation
        }
        return refreshNativeDesktopObservation()
    }

    /// Space notifications change topology without changing the snapshot
    /// cache. Force a fresh read before selecting the exact runtime session.
    public func refreshNativeDesktopObservation() -> NativeDesktopObservation? {
        // Retained identities include windows temporarily omitted by AX and
        // windows on inactive Spaces. Their membership corroborates presence.
        let hiddenPIDs = Set(NSWorkspace.shared.runningApplications.filter(\.isHidden).map(\.processIdentifier))
        let exactWindowIDs = Dictionary(uniqueKeysWithValues: identities.records.values.compactMap { record -> (WindowID, CGWindowID)? in
            guard !hiddenPIDs.contains(record.application.processIdentifier),
                  !metadata.minimizedWindowIDs.contains(record.windowID),
                  let exactID = record.exactWindowID
            else { return nil }
            return (record.windowID, exactID)
        })
        let observation = nativeDesktopProvider.observation(
            displays: displays(),
            exactWindowIDs: exactWindowIDs
        )
        lastNativeDesktopObservation = observation
        nativeObservationGeneration = snapshotGeneration
        return observation
    }

    public func setFrame(_ frame: BTRect, knownCurrentFrame: BTRect?, for windowID: WindowID) throws {
        try writeFrame(frame, knownCurrentFrame: knownCurrentFrame, for: windowID)
    }

    /// One window's intermediate sample takes the same path as a batch, so
    /// the two cannot diverge.
    public func setIntermediateFrame(_ frame: BTRect, knownCurrentFrame: BTRect?, for windowID: WindowID) throws {
        try setIntermediateFrames(
            [Placement(windowID: windowID, frame: frame)],
            knownCurrentFrames: knownCurrentFrame.map { [windowID: $0] } ?? [:]
        )
    }

    private func writeFrame(
        _ frame: BTRect,
        knownCurrentFrame: BTRect?,
        for windowID: WindowID
    ) throws {
        try ensurePermission()
        guard let element = elements[windowID] ?? refreshElement(for: windowID) else {
            throw WindowSystemError.windowNotFound(windowID)
        }
        try requireResponsive(element)
        // A continuous gesture checks once whether the window can move.
        let movable: Bool
        if continuousWriteDepth > 0, let cached = metadata.continuousSettable[windowID] {
            movable = cached
        } else {
            movable = try movability(of: element)
            if continuousWriteDepth > 0 { metadata.continuousSettable[windowID] = movable }
        }
        guard movable else {
            throw WindowSystemError.unsupportedWindow(windowID)
        }

        var position = CGPoint(x: frame.minX, y: frame.minY)
        var size = CGSize(width: frame.size.width, height: frame.size.height)
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size)
        else { throw WindowSystemError.operationFailed("Could not encode the target frame.") }

        // AppKit and Chromium reinterpret geometry writes while enhanced
        // accessibility is active, so the window lands somewhere other than the
        // requested frame. Disable it for the duration of the write. The
        // attribute is only ever touched when the application had it enabled.
        let enhancedUserInterface = suspendEnhancedUserInterfaceIfNeeded(for: element)
        defer { if !enhancedInterface.isBatching { enhancedInterface.settle(enhancedUserInterface, using: liveEnhancedInterfaceAccess) } }

        // A frame write deserves more patience than a bulk read. Passing 0
        // returns this element to the process-wide default afterwards.
        AXUIElementSetMessagingTimeout(element, Self.frameWriteMessagingTimeout)
        defer { AXUIElementSetMessagingTimeout(element, 0) }

        // Several applications clamp position against their current size, so the
        // sequence is size, position, size. When the size is not changing the
        // leading write asks for the value the window already has, so it is
        // skipped; the trailing write still corrects any clamping.
        var plan = FrameWritePlanner.plan(target: frame, knownCurrentFrame: knownCurrentFrame)
        // A measurement belongs to one write; an older one is not evidence.
        metadata.lastWriteReadback.removeValue(forKey: windowID)
        metadata.liveRequestedSizes.removeValue(forKey: windowID)
        minimumSizeLearner.discardClampCandidate(for: windowID)
        // A fixed-size window, such as Calculator, rejects any size write.
        if try !sizeIsSettable(windowID, on: element) { plan.writesInitialSize = false; plan.writesFinalSize = false }
        var errors: [AXError] = []
        // A refused call fails the write, so the sequence stops there: a hung
        // application makes every further call wait out its timeout.
        func proceeds() -> Bool { errors.allSatisfy { Self.acceptedWriteErrors.contains($0) } }
        if plan.writesInitialSize {
            errors.append(Self.setFrameAttribute(element, kAXSizeAttribute, sizeValue))
        }
        if plan.writesPosition, proceeds() {
            errors.append(Self.setFrameAttribute(element, kAXPositionAttribute, positionValue))
        }
        if plan.writesFinalSize, proceeds() {
            errors.append(Self.setFrameAttribute(element, kAXSizeAttribute, sizeValue))
        }

        guard proceeds() else {
            elements.removeValue(forKey: windowID)
            throw WindowSystemError.operationFailed(
                "macOS rejected the window frame update (\(errors.map { String($0.rawValue) }.joined(separator: ", ")))."
            )
        }
        // Most applications clamp a size synchronously. Reading it straight
        // back measures a shrink that stopped early, before anything is shown
        // as settled. A kept size waits for a later observation.
        let learnedMinimum = minimumSizeLearner.learnedSizes[windowID]
        if plan.writesInitialSize || plan.writesFinalSize,
           let actual = Self.frameAfterWrite(element) {
            #if DEBUG
            ArrivalTrace.shared.readback(windowID: windowID, frame: actual)
            #endif
            metadata.lastWriteReadback[windowID] = actual
            let now = ProcessInfo.processInfo.systemUptime
            if minimumSizeLearner.observeWriteReadback(
                windowID: windowID, application: metadata.applicationKeys[windowID],
                requested: frame, previous: knownCurrentFrame, actual: actual, now: now
            ) {
                snapshotGeneration &+= 1
            } else if WriteReadbackPolicy.needsClampConfirmation(
                requested: frame, previous: knownCurrentFrame, actual: actual, learnedMinimum: learnedMinimum
            ), Self.confirmsSynchronousWrites(element, at: CGPoint(x: actual.minX, y: actual.minY)) {
                // The window kept its size at the same origin, which an
                // ignored write would also do. A 1 pt position nudge that the
                // application follows proves it processes writes, but not
                // that the size is final: the kept size is only a candidate
                // until a later snapshot still shows it.
                minimumSizeLearner.recordClampCandidate(
                    windowID: windowID, requested: frame.size, actual: actual.size,
                    workArea: workArea(holding: frame), now: now
                )
            }
        }
    }

    /// Moves the window 1 pt and back. True when the application followed the
    /// move synchronously and returned. The nudge is not visible. Nonisolated,
    /// so a single-window write and a batched committed write share it.
    private nonisolated static func confirmsSynchronousWrites(_ element: AXUIElement, at position: CGPoint) -> Bool {
        var nudged = CGPoint(x: position.x + 1, y: position.y)
        guard let nudgedValue = AXValueCreate(.cgPoint, &nudged),
              Self.setFrameAttribute(element, kAXPositionAttribute, nudgedValue) == .success
        else { return false }
        let observed = readPosition(element)
        let returned = restorePosition(element, to: position)
        return WriteReadbackPolicy.nudgeConfirmsSynchronousWrites(
            nudged: BTPoint(x: nudged.x, y: nudged.y),
            observed: observed.map { BTPoint(x: $0.x, y: $0.y) },
            returned: returned
        )
    }

    private nonisolated static func readPosition(_ element: AXUIElement) -> CGPoint? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &raw) == .success,
              let raw else { return nil }
        return decodedAXValue(raw, type: .cgPoint)
    }

    /// Writes a window's position back and reads it, trying once more. True
    /// when the window is at `position`, already or after the write.
    private nonisolated static func restorePosition(_ element: AXUIElement, to position: CGPoint) -> Bool {
        func isBack() -> Bool {
            guard let now = readPosition(element) else { return false }
            return abs(now.x - position.x) <= 0.5 && abs(now.y - position.y) <= 0.5
        }
        if isBack() { return true }
        var target = position
        guard let value = AXValueCreate(.cgPoint, &target) else { return false }
        return (0..<2).contains { _ in
            // Not gated: putting the user's window back outweighs a timeout.
            _ = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
            return isBack()
        }
    }

    public func beginContinuousWrites() {
        if continuousWriteDepth == 0, !enhancedInterface.isBatching { enhancedInterface.openBatch() }
        continuousWriteDepth += 1
    }

    /// Whether a window's size can be written. A continuous gesture asks the
    /// application once, not on every tick. An application that does not
    /// answer fails the write without a verdict, so a gesture does not keep
    /// the window as fixed-size after the application recovers.
    private func sizeIsSettable(_ windowID: WindowID, on element: AXUIElement) throws -> Bool {
        if continuousWriteDepth > 0, let cached = metadata.continuousSizeSettable[windowID] { return cached }
        guard let settable = settable(kAXSizeAttribute, on: element) else {
            throw WindowSystemError.operationFailed(Self.unresponsiveApplicationMessage)
        }
        if continuousWriteDepth > 0 { metadata.continuousSizeSettable[windowID] = settable }
        return settable
    }

    private nonisolated static let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute]

    private nonisolated static func frameAfterWrite(_ element: AXUIElement) -> BTRect? {
        frameAfterWrite(batch: { values in
            gatedCall(element) {
                AXUIElementCopyMultipleAttributeValues(element, frameAttributes as CFArray, [.stopOnError], &values)
            }
        }, read: { name in
            var value: CFTypeRef?
            return gatedCall(element, {
                AXUIElementCopyAttributeValue(element, name as CFString, &value)
            }) == .success ? value : nil
        })
    }

    /// Read both coordinates in one request. An unsupported or malformed
    /// batch needs a fresh pair, never half of an old frame. Do not wait
    /// on a busy application twice or treat a missing answer as a refusal.
    nonisolated static func frameAfterWrite(
        batch: (inout CFArray?) -> AXError,
        read: (String) -> CFTypeRef?
    ) -> BTRect? {
        var values: CFArray?
        let status = batch(&values)
        if status == .success, let pair = values as? [Any], pair.count == 2,
           let point: CGPoint = decodedAXValue(pair[0], type: .cgPoint),
           let size: CGSize = decodedAXValue(pair[1], type: .cgSize) {
            return BTRect(x: point.x, y: point.y, width: size.width, height: size.height)
        }
        guard status != .cannotComplete, status != .invalidUIElement, status != .apiDisabled,
              let position = read(kAXPositionAttribute),
              let point: CGPoint = decodedAXValue(position, type: .cgPoint),
              let extent = read(kAXSizeAttribute),
              let size: CGSize = decodedAXValue(extent, type: .cgSize)
        else { return nil }
        return BTRect(x: point.x, y: point.y, width: size.width, height: size.height)
    }

    /// Reads one live tick back. The readback of a gesture often trails its
    /// requests by a few ticks, so a size that only shrank toward an earlier
    /// request is no clamp: a shrink is measured from the smaller of the
    /// previous readback and the previous tick's request. Records this tick's
    /// request for the next one.
    nonisolated static func observeLiveReadback(
        _ learner: inout WindowMinimumSizeLearner,
        requestedSizes: inout [WindowID: BTSize],
        windowID: WindowID,
        application: String?,
        requested: BTRect,
        previous: BTRect?,
        actual: BTRect,
        now: Double
    ) -> Bool {
        let previousRequest = requestedSizes.updateValue(requested.size, forKey: windowID)
        return learner.observeWriteReadback(
            windowID: windowID, application: application, requested: requested,
            previous: previous, previousRequest: previousRequest, actual: actual, now: now
        )
    }

    public func endContinuousWrites() {
        guard continuousWriteDepth > 0 else { return }
        continuousWriteDepth -= 1
        guard continuousWriteDepth == 0 else { return }
        metadata.liveRequestedSizes.removeAll()
        metadata.continuousSettable.removeAll()
        metadata.continuousSizeSettable.removeAll()
        continuousSlowApplications.removeAll()
        requiresLivePosition.removeAll()
        enhancedInterface.closeBatch(using: liveEnhancedInterfaceAccess)
    }

    public func measuredFrameAfterWrite(for windowID: WindowID) -> BTRect? { metadata.lastWriteReadback[windowID] }

    /// Position and size in one request, without a snapshot. Only while the
    /// window's application is frontmost, so a caller that tracks the focused
    /// window notices when focus moves to another application.
    func gestureSampleFrame(of windowID: WindowID) -> BTRect? {
        guard let element = elements[windowID],
              let pid = identities.records[windowID]?.application.processIdentifier,
              pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
        else { return nil }
        return Self.frameAfterWrite(element)
    }

    public func isApplicationUnresponsive(for windowID: WindowID) -> Bool {
        // The identity record outlives the cached element, which a failed
        // write drops.
        guard let pid = identities.records[windowID]?.application.processIdentifier else { return false }
        return Self.isUnresponsive(pid)
    }


    /// One application's share of a concurrent intermediate write.
    private struct IntermediateJob: @unchecked Sendable {
        let windowID: WindowID
        let element: AXUIElement
        let frame: BTRect
        let previous: BTRect?
        let plan: FrameWritePlan
    }

    struct IntermediateResult: @unchecked Sendable {
        let windowID: WindowID
        let errors: [AXError]
        let actual: BTRect?
        /// Seconds the application took to answer the writes.
        var elapsed: TimeInterval = 0

        var waitedOutTimeout: Bool {
            errors.contains(.cannotComplete) && AccessibilityWindowSystem.timedOut(
                elapsed: elapsed, timeout: AccessibilityWindowSystem.intermediateWriteMessagingTimeout
            )
        }
    }

    /// Jobs here belong to one process. After a timeout, report the
    /// remaining windows as skipped without making another call.
    nonisolated static func writeProcessSample<Job>(
        _ jobs: [Job], id: (Job) -> WindowID, write: (Job) -> IntermediateResult,
        record: (Job, IntermediateResult) -> Void
    ) {
        var stopped = false
        for job in jobs {
            let result = stopped
                ? IntermediateResult(windowID: id(job), errors: [.cannotComplete], actual: nil)
                : write(job)
            stopped = stopped || result.waitedOutTimeout
            record(job, result)
        }
    }

    /// Writes each application's windows on its own thread. Accessibility
    /// calls block until the target application handles them, and some
    /// applications lay out synchronously for over 10 ms; writing them
    /// one after another overran the display frame.
    ///
    /// An application held as unresponsive, one that did not answer a check,
    /// and one whose write in this gesture timed out recently sit this sample
    /// out. The other applications are still written. A write that times out
    /// skips its window too, instead of failing the sample.
    @discardableResult
    public func setIntermediateFrames(_ writes: [Placement], knownCurrentFrames: [WindowID: BTRect]) throws -> Set<WindowID> {
        try ensurePermission()
        var groups: [pid_t: [IntermediateJob]] = [:]
        var skipped = Set<WindowID>()
        let now = ProcessInfo.processInfo.systemUptime
        // BetterTile's own checks and the cached answers. An application
        // that has to answer a check also shows up here.
        let preflight = ResizeSignpost.signposter.beginInterval("ResizePreflight")
        // Every window is checked before any is written. A window that is
        // gone or cannot move fails the sample with every window in place.
        do { for write in writes {
            guard let element = elements[write.windowID] ?? refreshElement(for: write.windowID) else {
                throw WindowSystemError.windowNotFound(write.windowID)
            }
            let pid = Self.processIdentifier(of: element)
            guard !Self.isUnresponsive(pid), (continuousSlowApplications[pid]?.until ?? -.infinity) <= now else {
                skipped.insert(write.windowID)
                continue
            }
            let movable: Bool
            if let cached = metadata.continuousSettable[write.windowID] { movable = cached } else {
                // `movability` throws only when the application did not answer.
                guard let answer = try? movability(of: element) else { skipped.insert(write.windowID); continue }
                movable = answer
                if continuousWriteDepth > 0 { metadata.continuousSettable[write.windowID] = movable }
            }
            guard movable else { throw WindowSystemError.unsupportedWindow(write.windowID) }
            // `sizeIsSettable` also throws only without an answer.
            guard let sizeSettable = try? sizeIsSettable(write.windowID, on: element) else {
                skipped.insert(write.windowID)
                continue
            }
            _ = suspendEnhancedUserInterfaceIfNeeded(for: element)
            let previous = knownCurrentFrames[write.windowID]
            var plan = FrameWritePlanner.plan(target: write.frame, knownCurrentFrame: previous, correctsClamping: false)
            if !sizeSettable { plan.writesInitialSize = false }
            if requiresLivePosition.contains(write.windowID) { plan.writesPosition = true }
            groups[pid, default: []].append(IntermediateJob(windowID: write.windowID, element: element,
                                                            frame: write.frame, previous: previous, plan: plan))
        } } catch {
            ResizeSignpost.signposter.endInterval("ResizePreflight", preflight)
            throw FrameWritesNotStarted(error)
        }
        ResizeSignpost.signposter.endInterval("ResizePreflight", preflight, "\(skipped.count) skipped")
        let jobs = Array(groups.values)
        let lock = NSLock()
        nonisolated(unsafe) var results: [(job: IntermediateJob, result: IntermediateResult)] = []
        // The time the main thread waits for the slowest application.
        let interval = ResizeSignpost.signposter.beginInterval("ResizeWrites")
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            Self.writeProcessSample(jobs[index], id: { $0.windowID }, write: Self.performIntermediateWrite) { job, result in
                lock.lock(); results.append((job, result)); lock.unlock()
            }
        }
        ResizeSignpost.signposter.endInterval("ResizeWrites", interval, "\(jobs.count) apps, \(writes.count) windows")
        let accepted: [AXError] = [.success, .attributeUnsupported]
        var failure: WindowID?
        let answeredAt = ProcessInfo.processInfo.systemUptime
        var answered = Set<pid_t>()
        var stalled = Set<pid_t>()
        for (job, result) in results {
            metadata.lastWriteReadback.removeValue(forKey: result.windowID)
            minimumSizeLearner.discardClampCandidate(for: result.windowID)
            if result.errors.contains(.cannotComplete) {
                // The application did not answer in time. Its window's frame
                // is unknown, and the write may still land.
                skipped.insert(result.windowID)
                if continuousWriteDepth > 0, result.waitedOutTimeout {
                    stalled.insert(Self.processIdentifier(of: job.element))
                }
                continue
            }
            if !continuousSlowApplications.isEmpty {
                answered.insert(Self.processIdentifier(of: job.element))
            }
            if continuousWriteDepth > 0, !job.plan.writesPosition, job.plan.writesInitialSize,
               FrameWritePlanner.plan(target: job.frame, knownCurrentFrame: result.actual, correctsClamping: false).writesPosition {
                requiresLivePosition.insert(job.windowID)
            }
            if !result.errors.allSatisfy({ accepted.contains($0) }) {
                elements.removeValue(forKey: result.windowID)
                failure = failure ?? result.windowID
                continue
            }
            guard let actual = result.actual else {
                metadata.liveRequestedSizes[result.windowID] = job.frame.size
                continue
            }
            metadata.lastWriteReadback[result.windowID] = actual
            if Self.observeLiveReadback(
                &minimumSizeLearner, requestedSizes: &metadata.liveRequestedSizes,
                windowID: result.windowID, application: metadata.applicationKeys[result.windowID],
                requested: job.frame, previous: job.previous, actual: actual, now: answeredAt
            ) { snapshotGeneration &+= 1 }
        }
        Self.updateBackoff(&continuousSlowApplications, answered: answered, stalled: stalled, now: answeredAt)
        if failure != nil {
            let error = WindowSystemError.operationFailed("macOS rejected the window frame update.")
            throw skipped.isEmpty ? error : IntermediateFrameWritesFailed(error, skipped: skipped)
        }
        return skipped
    }

    /// One successful window cannot clear another window's timeout.
    nonisolated static func updateBackoff(
        _ pauses: inout [pid_t: ResizeBackoff], answered: Set<pid_t>, stalled: Set<pid_t>, now: TimeInterval
    ) {
        for pid in answered where !stalled.contains(pid) { pauses.removeValue(forKey: pid) }
        for pid in stalled { pauses[pid, default: ResizeBackoff()].pause(at: now) }
    }

    /// True when a call that did not complete waited out most of its
    /// timeout, rather than a busy application answering at once.
    nonisolated static func timedOut(elapsed: TimeInterval, timeout: Float) -> Bool {
        elapsed >= Double(timeout) * 0.8
    }

    /// One window's share of a concurrent committed write.
    private struct CommittedJob: @unchecked Sendable {
        let windowID: WindowID
        let element: AXUIElement
        let frame: BTRect
        let previous: BTRect?
        let plan: FrameWritePlan
        /// The minimum learned before this write. A clamp it explains needs
        /// no position nudge.
        let learnedMinimum: BTSize?
    }

    private struct CommittedResult: @unchecked Sendable {
        let windowID: WindowID
        let errors: [AXError]
        let actual: BTRect?
        /// The window kept a larger size at the requested origin, followed a
        /// 1 pt position nudge, and returned, so the kept size is a pending
        /// clamp.
        let confirmedClamp: Bool
    }

    /// Splits a batch into a shrinking pass and a growing pass, each in the
    /// batch's order. A window with an unknown frame grows, as in
    /// `WindowCoordinator`'s order.
    nonisolated static func shrinkingFirstPasses(
        _ writes: [Placement], knownCurrentFrames: [WindowID: BTRect]
    ) -> [[Placement]] {
        func shrinks(_ write: Placement) -> Bool {
            guard let old = knownCurrentFrames[write.windowID] else { return false }
            return write.frame.size.width < old.size.width - 0.5 || write.frame.size.height < old.size.height - 0.5
        }
        return [writes.filter(shrinks), writes.filter { !shrinks($0) }].filter { !$0.isEmpty }
    }

    /// Writes final frames for each application on its own thread, so a
    /// layout lands at once instead of one application after another. Every
    /// window is checked before any write. Shrinking windows are written
    /// first, in every application at once, then growing windows, so a
    /// growing window never covers a neighbour from another application that
    /// has not yet made room. Within one application the writes keep their
    /// order.
    public func preflightFrameWrites(_ windowIDs: Set<WindowID>) throws {
        try ensurePermission()
        for id in windowIDs.sorted() {
            guard let element = elements[id] ?? refreshElement(for: id) else {
                throw WindowSystemError.windowNotFound(id)
            }
            try requireResponsive(element)
            guard try movability(of: element) else { throw WindowSystemError.unsupportedWindow(id) }
        }
    }

    public func setFrames(_ writes: [Placement], knownCurrentFrames: [WindowID: BTRect]) -> FrameBatchResult {
        guard writes.count > 1 else {
            var attempted: [WindowID] = []
            for write in writes {
                attempted.append(write.windowID)
                do { try setFrame(write.frame, knownCurrentFrame: knownCurrentFrames[write.windowID], for: write.windowID) }
                catch { return FrameBatchResult(attempted: attempted, failure: (write.windowID, error)) }
            }
            return FrameBatchResult(attempted: attempted, failure: nil)
        }
        var prepared: [WindowID: (pid: pid_t, job: CommittedJob)] = [:]
        var preparing = writes[0].windowID
        do {
            try ensurePermission()
            for write in writes {
                preparing = write.windowID
                guard let element = elements[write.windowID] ?? refreshElement(for: write.windowID) else {
                    throw WindowSystemError.windowNotFound(write.windowID)
                }
                try requireResponsive(element)
                // An application that stops answering here is reported as not
                // responding, not as a window that cannot move.
                guard try movability(of: element) else {
                    throw WindowSystemError.unsupportedWindow(write.windowID)
                }
                _ = suspendEnhancedUserInterfaceIfNeeded(for: element)
                var pid: pid_t = 0
                AXUIElementGetPid(element, &pid)
                let previous = knownCurrentFrames[write.windowID]
                var plan = FrameWritePlanner.plan(target: write.frame, knownCurrentFrame: previous, correctsClamping: true)
                if try !sizeIsSettable(write.windowID, on: element) { plan.writesInitialSize = false; plan.writesFinalSize = false }
                prepared[write.windowID] = (pid, CommittedJob(
                    windowID: write.windowID, element: element, frame: write.frame, previous: previous,
                    plan: plan, learnedMinimum: minimumSizeLearner.learnedSizes[write.windowID]
                ))
            }
        } catch {
            // Nothing was written yet.
            return FrameBatchResult(attempted: [], failure: (preparing, error))
        }
        let lock = NSLock()
        nonisolated(unsafe) var results: [WindowID: CommittedResult] = [:]
        let accepted: [AXError] = [.success, .attributeUnsupported]
        for pass in Self.shrinkingFirstPasses(writes, knownCurrentFrames: knownCurrentFrames) {
            // A failed shrink leaves no room for the growing windows; stop
            // before the next pass, and the caller rolls back.
            guard results.values.allSatisfy({ $0.errors.allSatisfy { accepted.contains($0) } }) else { break }
            var groups: [pid_t: [CommittedJob]] = [:]
            var pidOrder: [pid_t] = []
            for write in pass {
                guard let entry = prepared[write.windowID] else { continue }
                if groups[entry.pid] == nil { pidOrder.append(entry.pid) }
                groups[entry.pid, default: []].append(entry.job)
            }
            let jobs = pidOrder.compactMap { groups[$0] }
            DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
                for job in jobs[index] {
                    let result = Self.performCommittedWrite(job)
                    lock.lock(); results[job.windowID] = result; lock.unlock()
                }
            }
        }
        var failure: (windowID: WindowID, error: Error)?
        let now = ProcessInfo.processInfo.systemUptime
        for write in writes {
            metadata.lastWriteReadback.removeValue(forKey: write.windowID)
            metadata.liveRequestedSizes.removeValue(forKey: write.windowID)
            minimumSizeLearner.discardClampCandidate(for: write.windowID)
            guard let result = results[write.windowID] else { continue }
            guard result.errors.allSatisfy({ accepted.contains($0) }) else {
                elements.removeValue(forKey: write.windowID)
                if failure == nil {
                    failure = (write.windowID, WindowSystemError.operationFailed(
                        "macOS rejected the window frame update (\(result.errors.map { String($0.rawValue) }.joined(separator: ", ")))."
                    ))
                }
                continue
            }
            guard let actual = result.actual else { continue }
            #if DEBUG
            ArrivalTrace.shared.readback(windowID: write.windowID, frame: actual)
            #endif
            metadata.lastWriteReadback[write.windowID] = actual
            if minimumSizeLearner.observeWriteReadback(
                windowID: write.windowID, application: metadata.applicationKeys[write.windowID],
                requested: write.frame, previous: knownCurrentFrames[write.windowID], actual: actual, now: now
            ) {
                snapshotGeneration &+= 1
            } else if result.confirmedClamp {
                minimumSizeLearner.recordClampCandidate(
                    windowID: write.windowID, requested: write.frame.size, actual: actual.size,
                    workArea: workArea(holding: write.frame), now: now
                )
            }
        }
        return FrameBatchResult(attempted: writes.map(\.windowID).filter { results[$0] != nil }, failure: failure)
    }

    /// Size, position, size, then a readback; the same sequence as
    /// `writeFrame`, including the nudge that confirms a same-origin clamp.
    private nonisolated static func performCommittedWrite(_ job: CommittedJob) -> CommittedResult {
        var position = CGPoint(x: job.frame.minX, y: job.frame.minY)
        var size = CGSize(width: job.frame.size.width, height: job.frame.size.height)
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size) else {
            return CommittedResult(windowID: job.windowID, errors: [.failure], actual: nil, confirmedClamp: false)
        }
        AXUIElementSetMessagingTimeout(job.element, frameWriteMessagingTimeout)
        defer { AXUIElementSetMessagingTimeout(job.element, 0) }
        var errors: [AXError] = []
        // As in `writeFrame`, a refusal ends the sequence and skips the
        // readback: the write has failed, and the caller ignores the frame.
        func proceeds() -> Bool { errors.allSatisfy { acceptedWriteErrors.contains($0) } }
        if job.plan.writesInitialSize {
            errors.append(Self.setFrameAttribute(job.element, kAXSizeAttribute, sizeValue))
        }
        if job.plan.writesPosition, proceeds() {
            errors.append(Self.setFrameAttribute(job.element, kAXPositionAttribute, positionValue))
        }
        if job.plan.writesFinalSize, proceeds() {
            errors.append(Self.setFrameAttribute(job.element, kAXSizeAttribute, sizeValue))
        }
        guard proceeds(), job.plan.writesInitialSize || job.plan.writesFinalSize else {
            return CommittedResult(windowID: job.windowID, errors: errors, actual: nil, confirmedClamp: false)
        }
        guard let actual = frameAfterWrite(job.element) else {
            return CommittedResult(windowID: job.windowID, errors: errors, actual: nil, confirmedClamp: false)
        }
        let confirmed = WriteReadbackPolicy.needsClampConfirmation(
            requested: job.frame, previous: job.previous, actual: actual, learnedMinimum: job.learnedMinimum
        ) && confirmsSynchronousWrites(job.element, at: CGPoint(x: actual.minX, y: actual.minY))
        return CommittedResult(windowID: job.windowID, errors: errors, actual: actual, confirmedClamp: confirmed)
    }

    private nonisolated static func performIntermediateWrite(_ job: IntermediateJob) -> IntermediateResult {
        var position = CGPoint(x: job.frame.minX, y: job.frame.minY)
        var size = CGSize(width: job.frame.size.width, height: job.frame.size.height)
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size) else {
            return IntermediateResult(windowID: job.windowID, errors: [.failure], actual: nil)
        }
        AXUIElementSetMessagingTimeout(job.element, intermediateWriteMessagingTimeout)
        defer { AXUIElementSetMessagingTimeout(job.element, 0) }
        var errors: [AXError] = []
        func proceeds() -> Bool { errors.allSatisfy { acceptedWriteErrors.contains($0) } }
        let start = ProcessInfo.processInfo.systemUptime
        if job.plan.writesInitialSize {
            errors.append(Self.setFrameAttribute(job.element, kAXSizeAttribute, sizeValue))
        }
        if job.plan.writesPosition, proceeds() {
            errors.append(Self.setFrameAttribute(job.element, kAXPositionAttribute, positionValue))
        }
        guard proceeds() else {
            return IntermediateResult(windowID: job.windowID, errors: errors, actual: nil,
                                      elapsed: ProcessInfo.processInfo.systemUptime - start)
        }
        // Applications answer on their own threads, so each interval has its own ID.
        let signposter = ResizeSignpost.signposter
        let interval = signposter.beginInterval("ResizeReadback", id: signposter.makeSignpostID())
        let readStart = ProcessInfo.processInfo.systemUptime
        let actual = frameAfterWrite(job.element)
        signposter.endInterval("ResizeReadback", interval)
        if actual == nil {
            let elapsed = ProcessInfo.processInfo.systemUptime - readStart
            if timedOut(elapsed: elapsed, timeout: intermediateWriteMessagingTimeout) {
                return IntermediateResult(windowID: job.windowID, errors: [.cannotComplete], actual: nil, elapsed: elapsed)
            }
        }
        return IntermediateResult(windowID: job.windowID, errors: errors, actual: actual)
    }

    public func withSteppedSizes(_ updates: () throws -> Void) rethrows {
        let outer = minimumSizeLearner.acceptsSteppedSizes
        minimumSizeLearner.acceptsSteppedSizes = true
        defer { minimumSizeLearner.acceptsSteppedSizes = outer }
        try updates()
    }

    public func withFrameWriteBatch(_ updates: () throws -> Void) rethrows {
        if enhancedInterface.isBatching { try updates(); return }
        retryPendingEnhancedUserInterfaceRestores()
        enhancedInterface.openBatch()
        defer { enhancedInterface.closeBatch(using: liveEnhancedInterfaceAccess) }
        try updates()
    }

    /// Switches every application still waiting back on, without the gate, because no later
    /// write will retry it. Only for quitting: an application that is still hung costs one
    /// frame-write timeout. A switch back on that fails keeps waiting.
    public func restoreEnhancedUserInterfaceBeforeQuit() {
        guard !enhancedInterface.waiting.isEmpty, AXIsProcessTrusted() else { return }
        enhancedInterface.switchBackOnBeforeQuit(running: Self.runningProcessIdentifiers, using: liveEnhancedInterfaceAccess)
    }

    /// Switches back on the applications that answer again. One that is still held keeps
    /// waiting; one that quit needs nothing.
    private func retryPendingEnhancedUserInterfaceRestores() {
        enhancedInterface.retryWaiting(running: Self.runningProcessIdentifiers, using: liveEnhancedInterfaceAccess)
    }

    private static func runningProcessIdentifiers() -> Set<pid_t> {
        Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
    }

    private var liveEnhancedInterfaceAccess: LiveEnhancedInterfaceAccess {
        LiveEnhancedInterfaceAccess(makeApplication: makeApplicationElement(pid:))
    }

    /// The live Accessibility calls behind `enhancedInterface`.
    private struct LiveEnhancedInterfaceAccess: EnhancedInterfaceAccess {
        let makeApplication: (pid_t) -> AXUIElement

        func application(for pid: pid_t) -> AXUIElement { makeApplication(pid) }

        func isEnhanced(_ application: AXUIElement) -> Bool {
            var rawValue: CFTypeRef?
            let error = AccessibilityWindowSystem.gatedCall(application) {
                AXUIElementCopyAttributeValue(
                    application, AccessibilityWindowSystem.enhancedUserInterfaceAttribute as CFString, &rawValue
                )
            }
            return error == .success ? rawValue as? Bool ?? false : false
        }

        func write(_ isEnabled: Bool, to application: AXUIElement, gated: Bool) -> AXError {
            guard gated else { return AccessibilityWindowSystem.writeEnhancedUserInterface(isEnabled, to: application) }
            return AccessibilityWindowSystem.gatedCall(application) {
                AccessibilityWindowSystem.writeEnhancedUserInterface(isEnabled, to: application)
            }
        }

        func report(_ failure: EnhancedInterfaceFailure, _ error: AXError) {
            switch failure {
            case .switchOff:
                // Only logged: the frame write still goes ahead, and the application is owed no
                // switch back on because its attribute did not change.
                AccessibilityWindowSystem.log.warning(
                    "Could not disable AXEnhancedUserInterface (\(error.rawValue, privacy: .public)); frame may land imprecisely."
                )
            case .switchOn:
                AccessibilityWindowSystem.log.warning(
                    "Could not restore AXEnhancedUserInterface (\(error.rawValue, privacy: .public))."
                )
            }
        }
    }

    /// Both enhanced-accessibility writes run on the application element, which
    /// otherwise carries the short read timeout. Passing 0 afterwards releases
    /// it back to the process default.
    private nonisolated static func writeEnhancedUserInterface(
        _ isEnabled: Bool,
        to applicationElement: AXUIElement
    ) -> AXError {
        AXUIElementSetMessagingTimeout(applicationElement, frameWriteMessagingTimeout)
        defer { AXUIElementSetMessagingTimeout(applicationElement, 0) }
        // The disable is not gated: it runs only after a gated read found the
        // attribute on. The restore is gated and waits in the ledger's
        // `waiting` list; the last try, when BetterTile quits, is not gated.
        return AXUIElementSetAttributeValue(
            applicationElement,
            enhancedUserInterfaceAttribute as CFString,
            isEnabled ? kCFBooleanTrue : kCFBooleanFalse
        )
    }

    private func suspendEnhancedUserInterfaceIfNeeded(
        for window: AXUIElement
    ) -> EnhancedInterfaceLedger<AXUIElement>.Hold {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return .untouched(0) }
        return enhancedInterface.suspend(pid: pid, policy: enhancedUserInterfacePolicy, using: liveEnhancedInterfaceAccess)
    }

    public func setMinimized(_ minimized: Bool, for windowID: WindowID) throws {
        try ensurePermission()
        let element = try actionElement(for: windowID)
        guard isSettable(kAXMinimizedAttribute, on: element) else {
            throw WindowSystemError.unsupportedWindow(windowID)
        }
        let result = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, minimized as CFBoolean)
        guard result == .success else {
            throw WindowSystemError.operationFailed("macOS rejected the minimize update (\(result.rawValue)).")
        }
    }

    /// Every application element is created here. The process-wide default set
    /// in `init` already bounds these; repeating it keeps the bound explicit if
    /// the process default is ever changed.
    private func makeApplicationElement(pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, Self.defaultMessagingTimeout)
        return element
    }

    private func ensurePermission() throws {
        guard AXIsProcessTrusted() else { throw WindowSystemError.accessibilityPermissionRequired }
    }

    private func recordActivation(of application: NSRunningApplication) {
        guard recordActivation(
            processIdentifier: application.processIdentifier,
            activationPolicy: application.activationPolicy,
            isHidden: application.isHidden
        ) else { return }
        _ = applicationInstance(for: application)
    }

    /// Returns false for an application that BetterTile does not manage.
    @discardableResult
    func recordActivation(
        processIdentifier pid: pid_t,
        activationPolicy: NSApplication.ActivationPolicy,
        isHidden: Bool
    ) -> Bool {
        guard Self.shouldManageApplication(
            processIdentifier: pid,
            ownProcessIdentifier: getpid(),
            activationPolicy: activationPolicy,
            isHidden: isHidden,
            includeHidden: true
        ) else { return false }
        // An application that became active runs again: read it at once instead of after its backoff.
        Self.unresponsiveApplications.withLock { $0.release(pid) }
        recentApplicationPIDs.removeAll { $0 == pid }
        recentApplicationPIDs.insert(pid, at: 0)
        if recentApplicationPIDs.count > 12 {
            recentApplicationPIDs.removeLast(recentApplicationPIDs.count - 12)
        }
        return true
    }

    private func synchronizeObservers(repairingAccess: Bool = false) {
        let interval = Self.signposter.beginInterval("synchronizeObservers")
        defer { Self.signposter.endInterval("synchronizeObservers", interval) }
        let runningApplications = NSWorkspace.shared.runningApplications
        let runningPIDs = Set(runningApplications.map(\.processIdentifier))
        Self.unresponsiveApplications.withLock { $0.retainProcessIdentifiers(runningPIDs) }
        // A failed observer installation must not prevent termination cleanup.
        // Hidden or policy-filtered running applications are not terminated.
        let knownPIDs = Set(launchRecords.keys).union(identities.records.values.map { $0.application.processIdentifier })
        var quitApplications: Set<String> = []
        for pid in knownPIDs.subtracting(runningPIDs) {
            let closed = identities.remove(processIdentifier: pid)
            quitApplications.formUnion(bundleIdentifiers(of: pid, windows: closed))
            removeCachedState(for: closed, notifyClosure: true)
            launchRecords.removeValue(forKey: pid)
        }
        forgetMinimumSizeSeeds(of: quitApplications)
        let applications = runningApplications.filter {
            Self.shouldManageApplication(
                processIdentifier: $0.processIdentifier,
                ownProcessIdentifier: getpid(),
                activationPolicy: $0.activationPolicy,
                isHidden: $0.isHidden,
                includeHidden: true
            )
        }
        let activePIDs = Set(applications.map { application -> pid_t in
            _ = applicationInstance(for: application)
            return application.processIdentifier
        })
        for pid in observers.keys where !activePIDs.contains(pid) {
            removeObserver(for: pid)
            removeCachedState(for: identities.remove(processIdentifier: pid))
            launchRecords.removeValue(forKey: pid)
        }
        for application in applications {
            let pid = application.processIdentifier
            guard repairingAccess || observers[pid] == nil else { continue }
            if let bundle = application.bundleIdentifier, Self.mayControl(bundle: bundle) == false {
                if observers[pid] != nil { removeObserver(for: pid) }
                continue
            }
            ensureApplicationObservation(pid)
        }
    }

    private func unregisterWindowNotifications(
        _ window: AXUIElement,
        windowID: WindowID
    ) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success,
              let observer = observers[pid],
              let existing = registrations[pid]
        else { return }
        // A window of a hung application drops out of a sweep, and each
        // removal would wait out the timeout. A removal that did not complete
        // stays recorded, since the notification may still be registered.
        let removed = existing.filter { registration in
            registration.windowID == windowID && Self.gatedCall(window) {
                AXObserverRemoveNotification(observer, window, registration.notification as CFString)
            } != .cannotComplete
        }
        registrations[pid] = existing.subtracting(removed)
    }

    private func removeObserver(for pid: pid_t) {
        if let observer = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observationLifetime.remove(processIdentifier: pid)
        registrations.removeValue(forKey: pid)
    }

    private func installObserver(for pid: pid_t) {
        var observer: AXObserver?
        let error = AXObserverCreate(pid, betterTileAXObserverCallback, &observer)
        guard error == .success, let observer else {
            #if DEBUG
            if ArrivalTrace.shared.isEnabled { ArrivalTrace.shared.record("ax_observer_registered", pid: pid, outcome: "failed", reason: "AXObserverCreate=\(error.rawValue)") }
            #endif
            return
        }
        guard let applicationInstance = launchRecords[pid]?.instance else { return }
        observers[pid] = observer
        observationLifetime.install(applicationInstance)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        let application = makeApplicationElement(pid: pid)
        for notification in ApplicationObservationRepair.applicationNotifications {
            register(notification, element: application, observer: observer, pid: pid)
        }
    }

    private func registerWindowNotifications(
        _ window: AXUIElement,
        snapshot: WindowSnapshot
    ) {
        let pid = snapshot.processIdentifier
        guard let observer = observers[pid] else { return }
        for notification in [
            kAXMovedNotification,
            kAXResizedNotification,
            kAXUIElementDestroyedNotification,
            kAXWindowMiniaturizedNotification,
            kAXWindowDeminiaturizedNotification,
        ] {
            register(
                notification,
                element: window,
                observer: observer,
                pid: pid,
                windowID: snapshot.id
            )
        }
    }

    private func register(
        _ notification: String,
        element: AXUIElement,
        observer: AXObserver,
        pid: pid_t,
        windowID: WindowID? = nil
    ) {
        let registration = Registration(
            windowID: windowID,
            accessibilityHash: windowID == nil ? nil : CFHash(element),
            notification: notification
        )
        guard registrations[pid, default: []].insert(registration).inserted else { return }
        let context = observationCallbackContext ?? AccessibilityCallbackContext(system: self)
        observationCallbackContext = context
        let pointer = Unmanaged.passUnretained(context).toOpaque()
        let result = AXObserverAddNotification(observer, element, notification as CFString, pointer)
        #if DEBUG
        if notification == kAXWindowCreatedNotification, ArrivalTrace.shared.isEnabled {
            ArrivalTrace.shared.record("ax_observer_registered", pid: pid,
                outcome: result == .success || result == .notificationAlreadyRegistered ? "registered" : "failed",
                reason: "AXObserverAddNotification=\(result.rawValue)")
        }
        #endif
        if result != .success, result != .notificationAlreadyRegistered {
            registrations[pid]?.remove(registration)
        }
    }

    fileprivate func receiveWindowEvent(_ event: WindowSystemEvent) {
        if event.kind == .minimized, let windowID = event.windowID {
            metadata.minimizedWindowIDs.insert(windowID)
            retainRecent(windowID)
        } else if event.kind == .restored, let windowID = event.windowID {
            metadata.minimizedWindowIDs.remove(windowID)
            retainRecent(windowID)
        }
        if event.kind == .destroyed, let windowID = event.windowID {
            if let element = elements[windowID] {
                unregisterWindowNotifications(element, windowID: windowID)
            }
            elements.removeValue(forKey: windowID)
            identities.remove(windowID)
            if let existing = registrations[event.processIdentifier] {
                registrations[event.processIdentifier] = Set(
                    existing.filter { $0.windowID != windowID }
                )
            }
            minimumSizeLearner.remove(windowID)
            metadata.remove(windowID)
        }
        // A creation with an element is merged by readCreatedWindow, or invalidates there.
        if event.kind != .moved, event.kind != .resized, event.kind != .focused,
           event.creationToken == nil {
            snapshotCache.invalidate()
        }
        eventHandler?(event)
    }

    fileprivate func captureAXEvent(
        observer: AXObserver,
        kind: WindowSystemEvent.Kind,
        processIdentifier: pid_t,
        accessibilityHash: CFHashCode,
        element: AXUIElement
    ) -> CapturedWindowObservation? {
        guard let installedObserver = observers[processIdentifier], observer === installedObserver,
              let application = launchRecords[processIdentifier]?.instance else { return nil }
        var captured = observationLifetime.capture(kind: kind, application: application,
            accessibilityHash: accessibilityHash, identities: identities)
        if kind == .created {
            captured?.event.creationToken = creationToken(for: element, processIdentifier: processIdentifier)
        }
        return captured
    }

    /// A repeated callback for the same element reuses its token.
    func creationToken(for element: AXUIElement, processIdentifier: pid_t) -> UInt64 {
        if let known = creationElements.first(where: {
            $0.value.processIdentifier == processIdentifier && CFEqual($0.value.element, element)
        }) { return known.key }
        nextCreationToken &+= 1
        creationElements[nextCreationToken] = (processIdentifier, element)
        // A callback the model never reads must not accumulate elements.
        if creationElements.count > 32 {
            for token in creationElements.keys.sorted().prefix(creationElements.count - 16) {
                creationElements.removeValue(forKey: token)
            }
        }
        return nextCreationToken
    }

    func receiveAXEvent(_ captured: CapturedWindowObservation) {
        guard let event = observationLifetime.event(for: captured, identities: identities) else {
            #if DEBUG
            if captured.event.kind == .created { ArrivalTrace.shared.record("arrival_dropped", pid: captured.event.processIdentifier,
                windowID: captured.event.windowID, reason: "stale_observer_or_window_identity") }
            #endif
            return
        }
        // The application posted this notification, so it runs again. A window
        // that it announces does not wait for the end of a backoff. Without a
        // registered notification, activation, a completed call or the end of
        // the backoff is the fallback.
        Self.unresponsiveApplications.withLock { $0.release(event.processIdentifier) }
        receiveWindowEvent(event)
    }

    struct SnapshotAttributes: Equatable {
        var role: String
        var position: CGPoint
        var size: CGSize
        var minimized: Bool
        var fullScreen: Bool
        var title: String
        var subrole: String?
        var minimumSizes: [BTSize]
        /// False when the application left open whether the window is minimized or full screen.
        var answersState = true

        var windowFrame: BTRect? {
            guard role == kAXWindowRole, size.width > 20, size.height > 20 else { return nil }
            return BTRect(x: position.x, y: position.y, width: size.width, height: size.height)
        }

        func pickerSnapshot(from known: WindowSnapshot, frame: BTRect, displayID: DisplayID,
                            minimized knownMinimized: Bool) -> WindowSnapshot {
            var window = known
            window.title = title
            window.frame = frame
            window.displayID = displayID
            window.isMinimized = minimized || knownMinimized
            window.isFullScreen = fullScreen
            window.isHidden = false
            window.isFloating = known.isFloating || WindowFloatingClassifier.isFloating(subrole: subrole)
            return window
        }
    }

    private nonisolated static let snapshotAttributeNames = [
        kAXRoleAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXMinimizedAttribute,
        "AXFullScreen",
        kAXTitleAttribute,
        kAXSubroleAttribute,
        "AXMinSize",
        "AXMinimumSize",
    ]

    static func snapshotGeometry(
        _ attributes: SnapshotAttributes?, displays: [SnapshotDisplay], unreadable: () -> Void
    ) -> (SnapshotAttributes, BTRect, SnapshotDisplay)? {
        guard let attributes, attributes.position.x.isFinite, attributes.position.y.isFinite,
              attributes.size.width.isFinite, attributes.size.height.isFinite else {
            unreadable()
            return nil
        }
        // Tiny surfaces and known non-window roles are intentional exclusions.
        guard let frame = attributes.windowFrame else { return nil }
        guard let display = display(containing: frame.center, in: displays) else {
            unreadable()
            return nil
        }
        return (attributes, frame, display)
    }

    private func snapshot(
        _ element: AXUIElement,
        application: ApplicationLaunchInstance,
        bundleIdentifier: String?,
        displays availableDisplays: [SnapshotDisplay],
        unreadable: () -> Void = {},
        unansweredState: () -> Void = {}
    ) -> WindowSnapshot? {
        #if DEBUG
        var traceID: WindowID?
        var traceOutcome = "attributes_unreadable_or_not_window_sized"
        if ArrivalTrace.shared.isEnabled {
            ArrivalTrace.shared.record("readiness_attempt", pid: application.processIdentifier,
                reason: "ax_snapshot", axHash: CFHash(element))
        }
        defer {
            if ArrivalTrace.shared.isEnabled {
                ArrivalTrace.shared.record("readiness_outcome", pid: application.processIdentifier, windowID: traceID,
                    outcome: traceOutcome, reason: "ax_snapshot", axHash: CFHash(element))
            }
        }
        #endif
        let start = focusAccess.refusals
        guard let (attributes, frame, display) = Self.snapshotGeometry(
            snapshotAttributes(element), displays: availableDisplays, unreadable: unreadable
        ) else { return nil }
        if !attributes.answersState { unansweredState() }
        let number = exactWindowIDResolver.windowID(for: element)
        let id = identities.resolve(
            application: application,
            accessibilityHash: CFHash(element),
            exactWindowID: number,
            pickerReference: element
        )
        // A later visit to another desktop must find it open again.
        if let number, unreachableWindows.needsLook(number, of: application),
           windowServerPresence(for: [id])?[id]?.isOnScreen == true {
            unreachableWindows.reopened(number, of: application)
        }
        #if DEBUG
        if ArrivalTrace.shared.isEnabled {
            traceID = id
            traceOutcome = "readable"
            ArrivalTrace.shared.readable(pid: application.processIdentifier, windowID: id, frame: frame, axHash: CFHash(element))
        }
        #endif
        elements[id] = element
        // An application that does not answer in time says nothing about
        // the window. Counting that as "cannot move" would drop the window
        // from its layout or treat it as fixed-size; keep its last verdict
        // instead, and read again on the next snapshot.
        let previous = metadata.settabilityVerdicts[id]
        let movability = Self.settabilityVerdict(answer: settable(kAXPositionAttribute, on: element),
                                                 previous: previous?.movable)
        let resizability = Self.settabilityVerdict(answer: settable(kAXSizeAttribute, on: element),
                                                   previous: previous?.resizable)
        metadata.settabilityVerdicts[id] = (movability.source == .reported ? movability.value : previous?.movable,
                                   resizability.source == .reported ? resizability.value : previous?.resizable)
        if movability.source != .reported || resizability.source != .reported {
            Self.log.debug("""
            settability of window \(id.rawValue, privacy: .public) unknown: \
            movable \(movability.value) (\(movability.source.rawValue, privacy: .public)), \
            resizable \(resizability.value) (\(resizability.source.rawValue, privacy: .public))
            """)
        }
        let movable = movability.value
        let resizable = resizability.value
        let defaultMinimum = WindowConstraints().minimumSize
        let minimumSize = MinimumSizeHintValidator.merged(
            defaultSize: defaultMinimum,
            hints: attributes.minimumSizes,
            displaySize: display.frame.size
        )
        if let bundleIdentifier {
            metadata.applicationKeys[id] = bundleIdentifier
            // A process registered while macOS could not name it learns its
            // bundle identifier from its windows, so its seed is still
            // dropped when it quits after its last window closed.
            let pid = application.processIdentifier
            if let record = launchRecords[pid], Self.recordLearnsBundleIdentifier(
                recordInstance: record.instance, recordBundleIdentifier: record.bundleIdentifier, windowInstance: application
            ) {
                launchRecords[pid]?.bundleIdentifier = bundleIdentifier
            }
        }
        // A pending clamp that this later read still shows is the minimum.
        if minimumSizeLearner.confirmClampCandidate(
            windowID: id, application: bundleIdentifier, size: frame.size,
            now: ProcessInfo.processInfo.systemUptime
        ) { snapshotGeneration &+= 1 }
        minimumSizeLearner.observeAcceptedSize(windowID: id, application: bundleIdentifier, size: frame.size)
        let constraints = minimumSizeLearner.merging(
            WindowConstraints(
                minimumSize: minimumSize,
                isMovable: movable,
                isResizable: resizable,
                minimumSizeSource: minimumSize == defaultMinimum ? .default : .hint,
                // The less certain of the two answers.
                settabilitySource: [movability.source, resizability.source].contains(.assumed) ? .assumed
                    : [movability.source, resizability.source].contains(.previous) ? .previous : .reported
            ),
            for: id,
            application: bundleIdentifier
        )
        return WindowSnapshot(
            id: id,
            processIdentifier: application.processIdentifier,
            bundleIdentifier: bundleIdentifier,
            title: attributes.title,
            frame: frame,
            displayID: display.id,
            constraints: constraints,
            isMinimized: attributes.minimized || metadata.minimizedWindowIDs.contains(id),
            isFullScreen: attributes.fullScreen,
            isHidden: false,
            isFloating: WindowFloatingClassifier.isFloating(subrole: attributes.subrole)
                || popupVerdict(for: id, element: element, attributes: attributes, bundleIdentifier: bundleIdentifier,
                                since: start) == .popup
        )
    }

    /// Classifies a window once, when it is first decidable: popups such as
    /// file pickers and settings dialogs float instead of joining a layout.
    /// A window's buttons change while a sheet is attached, so a decided
    /// verdict is kept for the window's lifetime.
    private func popupVerdict(
        for id: WindowID, element: AXUIElement, attributes: SnapshotAttributes, bundleIdentifier: String?, since start: UInt64
    ) -> PopupWindowClassifier.Verdict {
        if let cached = metadata.popupVerdicts[id] { return cached }
        let verdict = focusAccess.popupVerdict(since: start) {
            var raw: CFTypeRef?
            let error = Self.gatedCall(element) { AXUIElementCopyAttributeValue(element, "AXModal" as CFString, &raw) }
            guard let modal = focusAccess.modalState(error, value: raw as? Bool) else { return nil }
            return PopupWindowClassifier.Attributes(
                subrole: attributes.subrole,
                fullScreenButton: buttonState(kAXFullScreenButtonAttribute, of: element),
                closeButton: buttonState(kAXCloseButtonAttribute, of: element),
                minimizeButton: buttonState(kAXMinimizeButtonAttribute, of: element),
                isModal: modal,
                isMinimized: attributes.minimized || attributes.fullScreen,
                bundleIdentifier: bundleIdentifier
            )
        }
        if verdict != .undetermined { metadata.popupVerdicts[id] = verdict }
        return verdict
    }

    private func buttonState(_ attribute: String, of element: AXUIElement) -> PopupWindowClassifier.ButtonState {
        var raw: CFTypeRef?
        let reference = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
        guard reference == .success else { return focusAccess.buttonState(reference: reference, enabled: nil) }
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .missing }
        var enabled: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(unsafeDowncast(raw, to: AXUIElement.self), kAXEnabledAttribute as CFString, &enabled)
        return focusAccess.buttonState(reference: reference, enabled: (error, enabled as? Bool))
    }

    private func snapshotAttributes(_ element: AXUIElement) -> SnapshotAttributes? {
        let start = focusAccess.refusals
        let batch = batchedSnapshotAttributes(element)
        // An unsupported batch may be read one field at a time. A refusal
        // invalidates even a partial answer and rules out further reads.
        guard focusAccess.refusals == start else { return nil }
        if let batch { return batch }
        guard let role: String = value(kAXRoleAttribute, from: element),
              let position: CGPoint = axValue(
                  kAXPositionAttribute,
                  from: element,
                  type: .cgPoint
              ),
              let size: CGSize = axValue(kAXSizeAttribute, from: element, type: .cgSize)
        else { return nil }
        let minimized: Bool? = value(kAXMinimizedAttribute, from: element), fullScreen: Bool? = value("AXFullScreen", from: element)
        return SnapshotAttributes(
            role: role,
            position: position,
            size: size,
            minimized: minimized ?? false,
            fullScreen: fullScreen ?? false,
            title: value(kAXTitleAttribute, from: element) ?? "",
            subrole: value(kAXSubroleAttribute, from: element),
            minimumSizes: privateAPIsDisabled ? [] : ["AXMinSize", "AXMinimumSize"].compactMap {
                (axValue($0, from: element, type: .cgSize) as CGSize?).map {
                    BTSize(width: $0.width, height: $0.height)
                }
            },
            answersState: minimized != nil && fullScreen != nil
        )
    }

    private func batchedSnapshotAttributes(_ element: AXUIElement) -> SnapshotAttributes? {
        var copiedValues: CFArray?
        let names = privateAPIsDisabled
            ? Array(Self.snapshotAttributeNames.prefix(7))
            : Self.snapshotAttributeNames
        let error = focusAccess.record(Self.gatedCall(element) {
            AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &copiedValues)
        })
        guard error == .success,
              let values = copiedValues as? [Any],
              values.count == names.count
        else {
            logBatchFallbackOnce(reason: "batch request unavailable")
            return nil
        }
        focusAccess.recordBatch(values)
        let parsed = Self.parsedBatchedSnapshotAttributes(
            values + Array(repeating: NSNull(), count: Self.snapshotAttributeNames.count - values.count)
        )
        if parsed == nil { logBatchFallbackOnce(reason: "required batch value malformed") }
        return parsed
    }

    private func logBatchFallbackOnce(reason: String) {
        guard !loggedBatchFallback else { return }
        loggedBatchFallback = true
        Self.log.notice("AX snapshot batching fallback: \(reason, privacy: .public)")
    }

    nonisolated static func parsedBatchedSnapshotAttributes(
        _ values: [Any]
    ) -> SnapshotAttributes? {
        guard values.count == snapshotAttributeNames.count,
              let role = values[0] as? String,
              let position: CGPoint = decodedAXValue(values[1], type: .cgPoint),
              let size: CGSize = decodedAXValue(values[2], type: .cgSize)
        else { return nil }
        let minimumSizes = values[7...8].compactMap { raw -> BTSize? in
            guard let size: CGSize = decodedAXValue(raw, type: .cgSize) else { return nil }
            return BTSize(width: size.width, height: size.height)
        }
        let minimized = values[3] as? Bool, fullScreen = values[4] as? Bool
        return SnapshotAttributes(
            role: role,
            position: position,
            size: size,
            minimized: minimized ?? false,
            fullScreen: fullScreen ?? false,
            title: values[5] as? String ?? "",
            subrole: values[6] as? String,
            minimumSizes: minimumSizes,
            answersState: minimized != nil && fullScreen != nil
        )
    }

    nonisolated static func display(containing point: BTPoint, in available: [SnapshotDisplay]) -> SnapshotDisplay? {
        return available.first(where: { $0.frame.contains(point) })
            ?? available.max(by: { ($0.frame.intersection(BTRect(x: point.x, y: point.y, width: 1, height: 1))?.area ?? 0) < ($1.frame.intersection(BTRect(x: point.x, y: point.y, width: 1, height: 1))?.area ?? 0) })
    }

    private func refreshElement(for windowID: WindowID) -> AXUIElement? {
        _ = try? visibleWindows()
        return elements[windowID]
    }

    /// Points of the title bar that move this window and press nothing.
    func titleBarHandles(of id: WindowID) -> [BTPoint] {
        guard let element = elements[id] ?? refreshElement(for: id), let window = titleBarFrame(of: element) else { return [] }
        let buttons = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute].compactMap { attribute -> BTRect? in
            guard let raw: CFTypeRef = value(attribute, from: element), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return titleBarFrame(of: unsafeDowncast(raw, to: AXUIElement.self))
        }
        return WindowCarry.handles(window: window, buttons: buttons)
    }

    private func titleBarFrame(of element: AXUIElement) -> BTRect? {
        guard let position: CGPoint = axValue(kAXPositionAttribute, from: element, type: .cgPoint),
              let size: CGSize = axValue(kAXSizeAttribute, from: element, type: .cgSize), size.width > 0, size.height > 0 else { return nil }
        return BTRect(x: position.x, y: position.y, width: size.width, height: size.height)
    }

    public func window(at point: BTPoint) throws -> WindowSnapshot? {
        let interval = Self.signposter.beginInterval("dragResolution")
        defer { Self.signposter.endInterval("dragResolution", interval) }
        try ensurePermission()
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            AXUIElementCreateSystemWide(),
            Float(point.x),
            Float(point.y),
            &hitElement
        ) == .success,
        let hitElement,
        let window = containingWindow(for: hitElement)
        else { return nil }

        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success,
              let runningApplication = runningApplicationLookup(pid),
              Self.shouldManageApplication(
                  processIdentifier: pid,
                  ownProcessIdentifier: getpid(),
                  activationPolicy: runningApplication.activationPolicy,
                  isHidden: runningApplication.isHidden,
                  includeHidden: false
              ),
              let snapshot = snapshot(
                  window,
                  application: applicationInstance(for: runningApplication),
                  bundleIdentifier: runningApplication.bundleIdentifier,
                  displays: snapshotDisplays()
              )
        else { return nil }

        if let exactWindowID = identities.exactWindowID(for: snapshot.id) {
            guard let windowServer = targetedWindowServerIndex(ids: [exactWindowID]),
                  windowServer.contains(snapshot, exactWindowID: exactWindowID)
            else { return nil }
        }
        return classifyByNativeMembership(snapshot)
    }

    private func classifyByNativeMembership(_ window: WindowSnapshot) -> WindowSnapshot? {
        guard let lastNativeDesktopObservation else { return window }
        return lastNativeDesktopObservation.windowsOnCurrentSpaces([window]).first
    }

    private func containingWindow(for element: AXUIElement) -> AXUIElement? {
        var current = element
        for _ in 0..<8 {
            if let role: String = value(kAXRoleAttribute, from: current), role == kAXWindowRole {
                return current
            }
            if let window: AXUIElement = value(kAXWindowAttribute, from: current) {
                return window
            }
            guard let parent: AXUIElement = value(kAXParentAttribute, from: current) else {
                return nil
            }
            current = parent
        }
        return nil
    }

    private func retainRecent(_ windowID: WindowID) {
        metadata.recentWindowIDs.removeAll { $0 == windowID }
        metadata.recentWindowIDs.insert(windowID, at: 0)
        if metadata.recentWindowIDs.count > 12 {
            let evicted = Array(metadata.recentWindowIDs.dropFirst(12))
            metadata.recentWindowIDs.removeLast(metadata.recentWindowIDs.count - 12)
            for id in evicted where !metadata.managedWindowIDs.contains(id) {
                if let element = elements[id] {
                    unregisterWindowNotifications(element, windowID: id)
                }
            }
        }
    }

    private func applicationInstance(
        for application: NSRunningApplication
    ) -> ApplicationLaunchInstance {
        let pid = application.processIdentifier
        let launchToken = application.launchDate?.timeIntervalSinceReferenceDate.bitPattern
        let previous = launchRecords[pid]
        if let previous, previous.matches(application, token: launchToken) {
            return previous.instance
        }
        // A changed launch at a known process identifier means the previous
        // process quit, and its windows close with it. Its unresponsive gate
        // and hold belong to that process. A first-seen app keeps a gate or
        // hold that was set before its launch record existed.
        if previous != nil {
            Self.unresponsiveApplications.withLock { $0.remove(processIdentifier: pid) }
            unreadableApplicationHolds.removeValue(forKey: pid)
            removeObserver(for: pid)
        }
        let closed = identities.remove(processIdentifier: pid)
        let quitApplications = previous == nil ? [] : bundleIdentifiers(of: pid, windows: closed)
        nextLaunchGeneration &+= 1
        let instance = ApplicationLaunchInstance(
            processIdentifier: pid,
            generation: nextLaunchGeneration
        )
        launchRecords[pid] = LaunchRecord(
            launchToken: launchToken, instance: instance, bundleIdentifier: application.bundleIdentifier,
            undatedApplication: launchToken == nil ? application : nil
        )
        removeCachedState(for: closed, notifyClosure: true)
        if !quitApplications.isEmpty {
            forgetMinimumSizeSeeds(of: quitApplications)
        }
        return instance
    }

    /// The bundle identifiers a process had, read before its windows are
    /// removed from the cache.
    private func bundleIdentifiers(of pid: pid_t, windows: [WindowIdentityRecord]) -> Set<String> {
        Self.quitApplicationBundles(
            closedWindowIDs: windows.map(\.windowID),
            applicationKeys: metadata.applicationKeys,
            launchBundleIdentifier: launchRecords[pid]?.bundleIdentifier
        )
    }

    /// The applications a quit process belonged to, from the windows it had
    /// and from its launch record. The caller reads both before they leave
    /// the cache.
    nonisolated static func quitApplicationBundles(
        closedWindowIDs: [WindowID],
        applicationKeys: [WindowID: String],
        launchBundleIdentifier: String?
    ) -> Set<String> {
        var result = Set(closedWindowIDs.compactMap { applicationKeys[$0] })
        if let launchBundleIdentifier { result.insert(launchBundleIdentifier) }
        return result
    }

    /// Drops the minimum-size seeds of applications that quit, so a relaunch,
    /// perhaps of an updated version, starts without an old value. Only a real
    /// termination calls this; a hidden application or one that BetterTile no
    /// longer observes keeps its seed. Another running process of the same
    /// application loses the seed too: running processes cannot tell a second
    /// instance from a relaunch, and each new window is measured anyway.
    private func forgetMinimumSizeSeeds(of quitApplications: Set<String>) {
        for bundleIdentifier in Self.forgetSeeds(of: quitApplications, in: &minimumSizeLearner) {
            Self.log.debug("forgot minimum-size seed of \(bundleIdentifier, privacy: .private) after it quit")
        }
    }

    /// A launch record takes its bundle identifier from a window only when it
    /// has none and the window belongs to the same launch. A record left from
    /// an earlier process at a reused identifier is never relabelled.
    nonisolated static func recordLearnsBundleIdentifier(
        recordInstance: ApplicationLaunchInstance,
        recordBundleIdentifier: String?,
        windowInstance: ApplicationLaunchInstance
    ) -> Bool {
        recordBundleIdentifier == nil && recordInstance == windowInstance
    }

    /// Drops the seeds of `quitApplications` and returns those it dropped.
    /// Measurements of individual windows stay.
    nonisolated static func forgetSeeds(
        of quitApplications: Set<String>,
        in learner: inout WindowMinimumSizeLearner
    ) -> [String] {
        let dropped = quitApplications.sorted().filter { learner.applicationSizes[$0] != nil }
        for bundleIdentifier in dropped { learner.forgetApplication(bundleIdentifier) }
        return dropped
    }

    private func applicationInstance(forPID pid: pid_t) -> ApplicationLaunchInstance {
        if let application = runningApplicationLookup(pid) {
            return applicationInstance(for: application)
        }
        if let record = launchRecords[pid] { return record.instance }
        nextLaunchGeneration &+= 1
        let instance = ApplicationLaunchInstance(
            processIdentifier: pid,
            generation: nextLaunchGeneration
        )
        launchRecords[pid] = LaunchRecord(launchToken: nil, instance: instance)
        return instance
    }

    private func removeCachedState(for records: [WindowIdentityRecord], notifyClosure: Bool = false) {
        guard !records.isEmpty else { return }
        if notifyClosure {
            for record in records.sorted(by: { $0.windowID < $1.windowID }) {
                receiveWindowEvent(WindowSystemEvent(
                    kind: .destroyed, windowID: record.windowID,
                    processIdentifier: record.application.processIdentifier
                ))
            }
        } else {
            let windowIDs = Set(records.map(\.windowID))
            for windowID in windowIDs {
                elements.removeValue(forKey: windowID)
                minimumSizeLearner.remove(windowID)
                metadata.remove(windowID)
            }
            snapshotCache.invalidate()
        }
    }

    private func windowServerIndex(collectVisits: Bool, checkVisible: Bool) -> WindowServerIndex? {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [NSDictionary] else { return nil }
        let records = Self.windowServerRecords(from: info, defaultOnscreen: false, readVisibleAlpha: checkVisible)
        return WindowServerIndex(records: records, collectVisits: collectVisits, sourceCount: info.count)
    }

    private func targetedWindowServerIndex(ids: Set<CGWindowID>) -> WindowServerIndex? {
        targetedWindowServerRecords(ids: ids).map { WindowServerIndex(records: $0) }
    }

    private func targetedWindowServerRecords(ids: Set<CGWindowID>) -> [WindowServerRecord]? {
        guard !ids.isEmpty,
              let info = CGWindowListCreateDescriptionFromArray(
                  makeWindowServerIDArray(ids)
              ) as? [NSDictionary]
        else { return nil }
        return Self.windowServerRecords(from: info, defaultOnscreen: false)
    }

    private func frontToBackWindowIDs(in candidates: Set<CGWindowID>) -> [CGWindowID] {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [NSDictionary] else { return [] }
        return info.compactMap { item in
            guard let number = item[kCGWindowNumber] as? NSNumber,
                  candidates.contains(number.uint32Value)
            else { return nil }
            return number.uint32Value
        }
    }

    // Read the Core Graphics dictionaries directly. Bridging the full
    // list to Swift dictionaries copies even the fields we never use.
    nonisolated static func windowServerRecords(
        from info: [NSDictionary],
        defaultOnscreen: Bool,
        readVisibleAlpha: Bool = false
    ) -> [WindowServerRecord] {
        info.compactMap { item in
            guard let windowNumber = item[kCGWindowNumber] as? NSNumber,
                  let layer = item[kCGWindowLayer] as? NSNumber,
                  let owner = item[kCGWindowOwnerPID] as? NSNumber,
                  let bounds = item[kCGWindowBounds] as? NSDictionary,
                  let x = number(bounds["X" as NSString]), let y = number(bounds["Y" as NSString]),
                  let width = number(bounds["Width" as NSString]),
                  let height = number(bounds["Height" as NSString])
            else { return nil }
            let onScreen = item[kCGWindowIsOnscreen] as? Bool ?? defaultOnscreen
            return WindowServerRecord(
                windowID: windowNumber.uint32Value,
                processIdentifier: pid_t(owner.int32Value),
                layer: layer.intValue,
                frame: BTRect(x: x, y: y, width: width, height: height),
                isOnscreen: onScreen,
                alpha: (!onScreen || readVisibleAlpha) && layer.intValue == 0
                    ? (item[kCGWindowAlpha] as? NSNumber)?.doubleValue : nil
            )
        }
    }

    private func value<T>(_ attribute: String, from element: AXUIElement) -> T? {
        var rawValue: CFTypeRef?
        guard focusAccess.record(Self.gatedCall(element) {
            AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue)
        }) == .success else { return nil }
        return rawValue as? T
    }

    private func axValue<T>(_ attribute: String, from element: AXUIElement, type: AXValueType) -> T? {
        guard let value: AXValue = value(attribute, from: element), AXValueGetType(value) == type else { return nil }
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AXValueGetValue(value, type, pointer) else { return nil }
        return pointer.pointee
    }

    private nonisolated static func decodedAXValue<T>(
        _ raw: Any,
        type: AXValueType
    ) -> T? {
        let rawValue = raw as CFTypeRef
        guard CFGetTypeID(rawValue) == AXValueGetTypeID() else { return nil }
        let value = rawValue as! AXValue
        guard AXValueGetType(value) == type else { return nil }
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AXValueGetValue(value, type, pointer) else { return nil }
        return pointer.pointee
    }

    private func isSettable(_ attribute: String, on element: AXUIElement) -> Bool {
        settable(attribute, on: element) ?? false
    }

    /// Whether an attribute can be set, or nil when the application did not
    /// answer in time, refused access or is held as unresponsive.
    private func settable(_ attribute: String, on element: AXUIElement) -> Bool? {
        var settable = DarwinBoolean(false)
        switch focusAccess.record(Self.gatedCall(element) {
            AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        }) {
        case .success: return settable.boolValue
        case .cannotComplete, .apiDisabled: return nil
        default: return false
        }
    }

    /// Whether a frame write can move or resize the window. An application
    /// that did not answer fails this write without a verdict, so a gesture
    /// does not keep a window it could not ask about as unmovable.
    private func movability(of element: AXUIElement) throws -> Bool {
        let position = settable(kAXPositionAttribute, on: element)
        let size = position == true ? true : settable(kAXSizeAttribute, on: element)
        guard let movable = Self.movability(position: position, size: size) else {
            throw WindowSystemError.operationFailed(Self.unresponsiveApplicationMessage)
        }
        return movable
    }

    /// A settable attribute's verdict for a snapshot. An answer is used as
    /// is. Without one, because the application is busy or held as
    /// unresponsive, the window keeps its previous answer, or counts as
    /// settable when it never answered: a window that cannot be asked is
    /// not proven fixed, and a later snapshot asks again.
    nonisolated static func settabilityVerdict(answer: Bool?, previous: Bool?) -> (value: Bool, source: SettabilitySource) {
        if let answer { return (answer, .reported) }
        if let previous { return (previous, .previous) }
        return (true, .assumed)
    }

    /// True when either attribute can be set, false only when both answered
    /// that they cannot, nil when the answer is not known.
    nonisolated static func movability(position: Bool?, size: Bool?) -> Bool? {
        if position == true || size == true { return true }
        if position == false, size == false { return false }
        return nil
    }

    /// An Accessibility call to one application. While the application is
    /// held as unresponsive it fails at once, as a timed-out call would, so a
    /// hung application costs one timeout instead of one per call. A sweep
    /// already treats a failed read as an unreadable application and keeps
    /// its windows. Calls without an application are not gated.
    private nonisolated static func gatedCall(_ element: AXUIElement, _ call: () -> AXError) -> AXError {
        let pid = processIdentifier(of: element)
        guard pid > 0 else { return call() }
        if isUnresponsive(pid) { return .cannotComplete }
        let start = ProcessInfo.processInfo.systemUptime
        let error = call()
        recordCall(pid, error: error, since: start)
        return error
    }

    private nonisolated static func setFrameAttribute(
        _ element: AXUIElement, _ attribute: String, _ value: CFTypeRef
    ) -> AXError {
        gatedCall(element) { AXUIElementSetAttributeValue(element, attribute as CFString, value) }
    }

    private nonisolated static func processIdentifier(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : 0
    }

    private nonisolated static func isUnresponsive(_ pid: pid_t) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return unresponsiveApplications.withLock { $0.isHeld(pid, now: now) }
    }

    private nonisolated static func recordCall(_ pid: pid_t, error: AXError, since start: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        unresponsiveApplications.withLock {
            $0.record(pid, cannotComplete: error == .cannotComplete, elapsed: now - start, now: now)
        }
    }

    /// Fails a frame write before it makes any call that would wait out a
    /// timeout on an application held as unresponsive.
    private func requireResponsive(_ element: AXUIElement) throws {
        if Self.isUnresponsive(Self.processIdentifier(of: element)) {
            throw WindowSystemError.operationFailed(Self.unresponsiveApplicationMessage)
        }
    }

    private nonisolated static func number(_ value: Any?) -> CGFloat? {
        (value as? NSNumber).map(CGFloat.init(truncating:))
    }

    public nonisolated static func shouldManageApplication(
        processIdentifier: pid_t,
        ownProcessIdentifier: pid_t,
        activationPolicy: NSApplication.ActivationPolicy,
        isHidden: Bool,
        includeHidden: Bool
    ) -> Bool {
        processIdentifier != ownProcessIdentifier
            && activationPolicy == .regular
            && (includeHidden || !isHidden)
    }
}

/// The window system retains this context while native callbacks are installed.
/// Queued delivery keeps a weak reference, never an unowned raw address.
@MainActor
private final class AccessibilityCallbackContext {
    weak var system: AccessibilityWindowSystem?
    init(system: AccessibilityWindowSystem) { self.system = system }
}

private func betterTileDisplayReconfigurationCallback(
    display: CGDirectDisplayID,
    flags: CGDisplayChangeSummaryFlags,
    userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo else { return }
    let context = Unmanaged<AccessibilityCallbackContext>.fromOpaque(userInfo).takeUnretainedValue()
    Task { @MainActor [weak context] in
        context?.system?.displayConfigurationChanged(flags)
    }
}

private func betterTileAXObserverCallback(
    observer: AXObserver,
    element: AXUIElement,
    notification: CFString,
    refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    let name = notification as String
    let kind: WindowSystemEvent.Kind
    switch name {
    case kAXMovedNotification: kind = .moved
    case kAXResizedNotification: kind = .resized
    case kAXWindowCreatedNotification: kind = .created
    case kAXUIElementDestroyedNotification: kind = .destroyed
    case kAXWindowMiniaturizedNotification: kind = .minimized
    case kAXWindowDeminiaturizedNotification: kind = .restored
    case kAXFocusedWindowChangedNotification: kind = .focused
    default: return
    }
    let accessibilityHash = CFHash(element)
    let context = Unmanaged<AccessibilityCallbackContext>.fromOpaque(refcon).takeUnretainedValue()
    // AX sources are installed on CFRunLoopGetMain(); capture ownership before
    // the asynchronous hop, then defer delivery to avoid mutation reentrancy.
    MainActor.assumeIsolated {
        #if DEBUG
        if kind == .created, ArrivalTrace.shared.isEnabled { ArrivalTrace.shared.record("window_created_notification", pid: pid, axHash: accessibilityHash) }
        #endif
        guard let captured = context.system?.captureAXEvent(observer: observer,
            kind: kind, processIdentifier: pid, accessibilityHash: accessibilityHash, element: element) else {
            #if DEBUG
            if kind == .created { ArrivalTrace.shared.record("arrival_dropped", pid: pid, reason: "observer_not_current") }
            #endif
            return
        }
        Task { @MainActor [weak context] in context?.system?.receiveAXEvent(captured) }
    }
}

public enum OnscreenWindowMatcher {
    /// Rejects scaled Stage Manager thumbnails while tolerating decoration, shadow, and reporting differences.
    public static func matches(accessibilityFrame: BTRect, windowServerFrame: BTRect) -> Bool {
        guard accessibilityFrame.area > 0, windowServerFrame.area > 0 else { return false }
        let areaRatio = windowServerFrame.area / accessibilityFrame.area
        guard (0.45...2.2).contains(areaRatio) else { return false }
        let overlap = accessibilityFrame.intersection(windowServerFrame)?.area ?? 0
        return overlap / min(accessibilityFrame.area, windowServerFrame.area) >= 0.5
    }
}

extension WindowIdentityRecord {
    /// A conflicting or failed AX lookup can leave the old number in the
    /// registry. Only the element behind this placement can confirm it.
    func motionSource(launch: ApplicationLaunchInstance, owner: Int32?, hash: CFHashCode,
                      number: CGWindowID?) -> WindowMotionSource? {
        guard let number, owner == application.processIdentifier,
              matchesPickerReference(launch: launch, hash: hash, number: number) else { return nil }
        return WindowMotionSource(number: number, owner: application.processIdentifier, revision: bindingRevision)
    }
}

extension AccessibilityWindowSystem: WindowMotionEvidenceReading {
    func motionEvidence(for windows: [WindowID: WindowSnapshot]) -> WindowMotionEvidence? {
        guard !UserDefaults.standard.bool(forKey: "disablePrivateAPIs") else { return nil }
        var sources: [WindowID: WindowMotionSource] = [:]
        for (id, window) in windows {
            let pid = window.processIdentifier
            guard let record = identities.records[id], let element = elements[id],
                  let launch = launchRecords[pid], let app = runningApplicationLookup(pid),
                  !app.isTerminated, !app.isHidden,
                  launch.matches(app, token: app.launchDate?.timeIntervalSinceReferenceDate.bitPattern),
                  let source = record.motionSource(launch: launch.instance, owner: Self.processIdentifier(of: element),
                                                   hash: CFHash(element), number: exactWindowIDResolver.windowID(for: element))
            else {
                MotionTrace.mark("MotionBindingMissing")
                return nil
            }
            sources[id] = source
        }
        let numbers = sources.mapValues(\.number)
        guard Set(numbers.values).count == windows.count,
              let desktop = nativeDesktopProvider.observation(displays: displays(), exactWindowIDs: numbers),
              windows.allSatisfy({ id, window in
                  guard let space = desktop.currentSpace(on: window.displayID) else { return false }
                  return desktop.windowMembership[id] == [space] && !desktop.fullscreenSpaceIDs.contains(space)
              }) else {
            MotionTrace.mark("MotionDesktopUnverified")
            return nil
        }
        return WindowMotionEvidence(sources: sources, current: desktop.currentSpaceByDisplay,
                                    membership: desktop.windowMembership.filter { windows[$0.key] != nil })
    }
}

extension AccessibilityWindowSystem: TabbedWindowSystem {
    public func windowNumbers(for windows: [WindowSnapshot]) -> [WindowID: Int] {
        let exactIDs = Dictionary(uniqueKeysWithValues: windows.compactMap { window in
            identities.exactWindowID(for: window.id).map { (window.id, $0) }
        })
        guard let index = targetedWindowServerIndex(ids: Set(exactIDs.values)) else { return [:] }
        return windows.reduce(into: [:]) { result, window in
            guard window.isEligible, let number = exactIDs[window.id], number != 0,
                  index.contains(window, exactWindowID: number) else { return }
            result[window.id] = Int(number)
        }
    }

    public func stackingOrder(for windows: [WindowSnapshot], excluding windowNumbers: Set<Int>) -> [TabbedStackEntry]? {
        var managed: [CGWindowID: WindowSnapshot] = [:]
        for window in windows {
            if let number = identities.exactWindowID(for: window.id), number != 0 { managed[number] = window }
        }
        guard !managed.isEmpty,
              let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [NSDictionary] else { return nil }
        let overlays = OverlayPanel.openNumbers
        return Self.windowServerRecords(from: info, defaultOnscreen: true).compactMap { record in
            // A focus border or the dimming covers no window.
            guard record.layer == 0, record.isOnscreen, !windowNumbers.contains(Int(record.windowID)),
                  !overlays.contains(record.windowID) else { return nil }
            // An identity whose process no longer matches is not addressable.
            let window = managed[record.windowID].flatMap { $0.processIdentifier == record.processIdentifier ? $0 : nil }
            return TabbedStackEntry(windowID: window?.id, frame: record.frame)
        }
    }

    public var frontmostProcessIdentifier: Int32? { frontmostApplication?.processIdentifier }
    public var frontmostApplication: (processIdentifier: Int32, bundleIdentifier: String?)? {
        NSWorkspace.shared.frontmostApplication.map { ($0.processIdentifier, $0.bundleIdentifier) }
    }

    public func applicationFocus(of window: WindowSnapshot) -> ApplicationFocusMatch {
        guard (try? ensurePermission()) != nil, let element = focusElement(for: window.id) else { return .unknown }
        let application = makeApplicationElement(pid: window.processIdentifier)
        var raw: CFTypeRef?
        let result = Self.gatedCall(application) {
            AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &raw)
        }
        let focused = raw.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeDowncast($0, to: AXUIElement.self) : nil }
        return Self.applicationFocus(readResult: result,
                                     focusedRole: focused.flatMap { value(kAXRoleAttribute, from: $0) },
                                     focusedSubrole: focused.flatMap { value(kAXSubroleAttribute, from: $0) },
                                     matchesWindow: focused.map { CFEqual($0, element) } ?? false)
    }

    public func isTransientPopup(_ window: WindowSnapshot) -> Bool {
        guard (try? ensurePermission()) != nil, let element = focusElement(for: window.id) else { return false }
        return WindowFloatingClassifier.isTransientPopup(subrole: value(kAXSubroleAttribute, from: element))
    }

    /// Only a successful read that names the window confirms focus. Finder
    /// reports its desktop, a scroll area, as the focused window; that and
    /// an empty read leave no window focus to protect.
    nonisolated static func applicationFocus(
        readResult: AXError, focusedRole: String?, focusedSubrole: String?, matchesWindow: Bool
    ) -> ApplicationFocusMatch {
        if readResult == .noValue { return .noWindow }
        guard readResult == .success else { return .unknown }
        if focusedRole == kAXScrollAreaRole { return .noWindow }
        guard focusedRole == kAXWindowRole else { return .unknown }
        if matchesWindow { return .confirmed }
        return .otherWindow(isTransientPopup: WindowFloatingClassifier.isTransientPopup(subrole: focusedSubrole))
    }

    public func raiseWindow(_ id: WindowID, activate: Bool) throws {
        try ensurePermission()
        let element = try actionElement(for: id)
        if activate {
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success,
                  let app = runningApplicationLookup(pid) else {
                throw WindowSystemError.operationFailed("The application could not be activated.")
            }
            // Activation makes the application's main window key. Make the
            // target main first; otherwise the app's previous main window,
            // which can be a selected tab in another pane, takes focus.
            _ = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            let application = makeApplicationElement(pid: pid)
            let focusResult = AXUIElementSetAttributeValue(application, kAXFocusedWindowAttribute as CFString, element)
            if focusResult != .success && focusResult != .attributeUnsupported {
                throw WindowSystemError.operationFailed("The application rejected window focus.")
            }
            // Some windows, such as Calculator's, do not offer the raise
            // action (reported as an unsupported action or attribute);
            // activation still brings them forward.
            let raised = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            guard [.success, .actionUnsupported, .attributeUnsupported].contains(raised) else {
                throw WindowSystemError.operationFailed("The application rejected window ordering.")
            }
            // Activating through Accessibility returns in about 8 ms and shows
            // the window 20-40 ms sooner than NSRunningApplication.activate,
            // which blocks for about 50 ms. Fall back when an app refuses it.
            if AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue) != .success {
                guard app.activate(options: []) else {
                    throw WindowSystemError.operationFailed("The application could not be activated.")
                }
            }
            return
        }
        let raised = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        guard [.success, .actionUnsupported, .attributeUnsupported].contains(raised) else {
            throw WindowSystemError.operationFailed("The application rejected window ordering.")
        }
    }

    public func requestCloseWindow(_ id: WindowID) throws {
        try ensurePermission()
        let element = try actionElement(for: id)
        try requireResponsive(element)
        var button: CFTypeRef?
        guard Self.gatedCall(element, {
            AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button)
        }) == .success, let button, CFGetTypeID(button) == AXUIElementGetTypeID() else {
            try requireResponsive(element)
            throw WindowSystemError.operationFailed("The window has no close button.")
        }
        let close = unsafeDowncast(button, to: AXUIElement.self)
        let pid = Self.processIdentifier(of: element)
        guard pid > 0, Self.processIdentifier(of: close) == pid else { throw WindowSystemError.windowNotFound(id) }
        var enabled: CFTypeRef?
        let result = Self.gatedCall(close) {
            AXUIElementCopyAttributeValue(close, kAXEnabledAttribute as CFString, &enabled)
        }
        try requireResponsive(close)
        try Self.requestClose(enabled: (result, enabled as? Bool)) {
            let changed = AXUIElementSetMessagingTimeout(close, 0.05) == .success
            defer { if changed { AXUIElementSetMessagingTimeout(close, 0) } }
            return AXUIElementPerformAction(close, kAXPressAction as CFString)
        }
    }

    /// A document may run a modal Save dialog inside the press handler.
    /// A missing reply to that press says nothing about responsiveness.
    /// Never retry the press or infer that the window has disappeared.
    static func requestClose(enabled: (error: AXError, value: Bool?), press: () -> AXError) throws {
        guard enabled.error == .attributeUnsupported || (enabled.error == .success && enabled.value == true) else {
            throw WindowSystemError.operationFailed("This window's close button is unavailable.")
        }
        switch press() {
        case .success, .cannotComplete: return
        default: throw WindowSystemError.operationFailed("This window could not be closed. Use its application's close command.")
        }
    }
}

extension AccessibilityWindowSystem: WindowStackReading {
    public func windowServerFrames(for ids: Set<WindowID>) -> [WindowID: BTRect]? {
        var exact: [CGWindowID: WindowID] = [:]
        for id in ids {
            guard let number = identities.exactWindowID(for: id) else { return nil }
            exact[number] = id
        }
        guard let records = targetedWindowServerRecords(ids: Set(exact.keys)) else { return nil }
        var frames: [WindowID: BTRect] = [:]
        for record in records { if let id = exact[record.windowID] { frames[id] = record.frame } }
        return frames.count == ids.count ? frames : nil
    }

    public func windowServerPresence(for ids: Set<WindowID>) -> [WindowID: WindowServerPresence]? {
        var exact: [CGWindowID: WindowID] = [:]
        for id in ids {
            if let number = identities.exactWindowID(for: id) ?? pickerVisit(id)?.number { exact[number] = id }
        }
        guard !exact.isEmpty else { return [:] }
        guard let records = targetedWindowServerRecords(ids: Set(exact.keys)) else { return nil }
        var presence: [WindowID: WindowServerPresence] = [:]
        for record in records {
            guard let id = exact[record.windowID] else { continue }
            if pickerVisit(id) != nil && !record.isVisitCandidate { continue }
            // A reused window number of another process is not this window.
            guard let owner = identities.records[id]?.application ?? pickerVisit(id)?.application,
                  owner.processIdentifier == record.processIdentifier else { continue }
            presence[id] = WindowServerPresence(isOnScreen: record.isOnscreen, processIdentifier: record.processIdentifier)
        }
        return presence
    }

    public func onScreenStack(labeling ids: Set<WindowID>) -> [SeamStackEntry]? {
        guard let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [NSDictionary] else { return nil }
        return SeamStackRecord.parseStack(records, identities: identities, labeling: ids)
    }
}

extension AccessibilityWindowSystem: MinimumSizeProbing {}

extension AccessibilityWindowSystem: WindowHitTesting {}

extension AccessibilityWindowSystem: ApplicationActivating {
    /// BetterTile is an inactive accessory app when it restores focus. Since macOS 14,
    /// `NSRunningApplication.activate` from an inactive app is a cooperative request the
    /// system can decline, so the public Accessibility frontmost attribute comes first,
    /// as in `raiseWindow`. The workspace request remains the fallback.
    public func activateApplication(bundleIdentifier: String, processIdentifier: Int32?) -> ApplicationActivationResult {
        activateApplication(bundleIdentifier: bundleIdentifier, processIdentifier: processIdentifier, validating: { true })
    }

    public func activateApplication(bundleIdentifier: String, processIdentifier: Int32?,
                                    validating isCurrent: @MainActor () -> Bool) -> ApplicationActivationResult {
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).filter {
            !$0.isTerminated && $0.processIdentifier != getpid()
        }
        // A named process must still be a copy of this app. Without one, only a single copy qualifies.
        let application: NSRunningApplication?
        if let processIdentifier { application = copies.first { $0.processIdentifier == processIdentifier } }
        else { application = copies.count == 1 ? copies.first : nil }
        guard let application else { return .unavailable }
        if AXIsProcessTrusted() {
            let element = makeApplicationElement(pid: application.processIdentifier)
            guard !application.isTerminated, isCurrent() else { return .unavailable }
            if AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success {
                return .accessibility
            }
        }
        // The synchronous AX request can outlive the original selection.
        guard !application.isTerminated, isCurrent() else { return .unavailable }
        return application.activate(options: []) ? .workspaceRequest : .unavailable
    }
}


/// AX handles stay within this menu request; the worker only reads them. The
/// main-actor coordinator retains ownership of the final AXPress mutation.
private struct NewWindowMenuElement: @unchecked Sendable {
    let ax: AXUIElement
}

extension AccessibilityWindowSystem: ApplicationWindowRequesting {
    public func activateForWindowRequest(processIdentifier: Int32, bundleIdentifier: String) -> Bool {
        guard let application = runningApplicationLookup(processIdentifier),
              application.bundleIdentifier == bundleIdentifier, !application.isTerminated,
              application.activationPolicy == .regular else { return false }
        return application.activate()
    }

    public func requestNewWindow(processIdentifier: Int32, bundleIdentifier: String,
                                 validating isCurrent: @escaping @MainActor () -> Bool) async -> ApplicationWindowRequestResult {
        guard let application = runningApplicationLookup(processIdentifier),
              application.bundleIdentifier == bundleIdentifier, !application.isTerminated,
              application.activationPolicy == .regular else { return .failed("The application is no longer running.") }
        let name = application.localizedName
        let candidate = await NewWindowMenuReadBudget.inBackground { budget in
            Self.discoverNewWindow(processIdentifier: processIdentifier, applicationName: name, bundleIdentifier: bundleIdentifier, budget: budget)
        }
        guard !Task.isCancelled, isCurrent(), !application.isTerminated,
              application.bundleIdentifier == bundleIdentifier else { return .failed("The application or destination changed.") }
        guard let candidate else { return .unsupported }
        let title = candidate.command.title
        // Re-read off actor with a fresh budget. A discovery deadline expiring
        // after a command was found must not discard that command.
        let current = await NewWindowMenuReadBudget.inBackground { budget in
            Self.newWindowCommand(from: candidate.element, budget: budget)
        }
        guard current.title == title, current.isPressable,
              current.canRequestWindow(bundleIdentifier: bundleIdentifier,
                  language: Locale.current.language.languageCode?.identifier ?? "en") else { return .unsupported }
        guard !Task.isCancelled, isCurrent(), !application.isTerminated,
              application.bundleIdentifier == bundleIdentifier else { return .failed("The application or destination changed.") }
        let item = candidate.element.ax
        guard AXUIElementSetMessagingTimeout(item, 0.05) == .success else { return .unsupported }
        defer { AXUIElementSetMessagingTimeout(item, 0) }
        let result = Self.gatedCall(item) { AXUIElementPerformAction(item, kAXPressAction as CFString) }
        return result == .success ? .requested : .failed("The application couldn’t open a new window.")
    }

    private nonisolated static func menuValue<T>(_ attribute: String, from item: NewWindowMenuElement,
                                                  budget: NewWindowMenuReadBudget) -> T? {
        budget.read { timeout in
            guard AXUIElementSetMessagingTimeout(item.ax, timeout) == .success else { return nil }
            defer { AXUIElementSetMessagingTimeout(item.ax, 0) }
            var raw: CFTypeRef?
            guard gatedCall(item.ax, { AXUIElementCopyAttributeValue(item.ax, attribute as CFString, &raw) }) == .success
            else { return nil }
            return raw as? T
        }
    }

    private nonisolated static func menuChildren(_ item: NewWindowMenuElement,
        limit: Int, budget: NewWindowMenuReadBudget) -> [NewWindowMenuElement]? {
        // Bound the IPC payload too: do not fetch an arbitrarily large child array.
        budget.read { timeout in
            guard AXUIElementSetMessagingTimeout(item.ax, timeout) == .success else { return nil }
            defer { AXUIElementSetMessagingTimeout(item.ax, 0) }
            var raw: CFArray?
            guard gatedCall(item.ax, { AXUIElementCopyAttributeValues(item.ax, kAXChildrenAttribute as CFString,
                0, limit + 1, &raw) }) == .success,
                let children = raw as? [AXUIElement], children.count <= limit else { return nil }
            return children.map { NewWindowMenuElement(ax: $0) }
        }
    }

    private nonisolated static func discoverNewWindow(processIdentifier: Int32, applicationName: String?, bundleIdentifier: String,
        budget: NewWindowMenuReadBudget) -> (element: NewWindowMenuElement, command: NewWindowMenuCommand)? {
        let app = NewWindowMenuElement(ax: AXUIElementCreateApplication(processIdentifier))
        guard !isUnresponsive(processIdentifier),
              let bar: AXUIElement = menuValue(kAXMenuBarAttribute, from: app, budget: budget),
              let entries = menuChildren(.init(ax: bar), limit: 32, budget: budget) else { return nil }
        var applicationMenuIndex: Int?
        if let applicationName {
            for (index, entry) in entries.enumerated() {
                guard budget.remaining > 0 else { break }
                let title: String? = menuValue(kAXTitleAttribute, from: entry, budget: budget)
                if title == applicationName { applicationMenuIndex = index; break }
            }
        }
        let discovery = NewWindowMenuDiscovery<NewWindowMenuElement>(children: {
            menuChildren($0, limit: 128, budget: budget)
        }, command: { newWindowCommand(from: $0, budget: budget) }, applicationMenuIndex: applicationMenuIndex, bundleIdentifier: bundleIdentifier,
            language: Locale.current.language.languageCode?.identifier ?? "en")
        return discovery.find(in: entries, validating: { budget.remaining > 0 })
    }

    private nonisolated static func newWindowCommand(from item: NewWindowMenuElement,
        budget: NewWindowMenuReadBudget) -> NewWindowMenuCommand {
        let title: String? = menuValue(kAXTitleAttribute, from: item, budget: budget)
        let character: String? = menuValue(kAXMenuItemCmdCharAttribute, from: item, budget: budget)
        let modifiers: Int? = menuValue(kAXMenuItemCmdModifiersAttribute, from: item, budget: budget)
        guard NewWindowMenuCommand.isKnownWindowTitle(title, language: Locale.current.language.languageCode?.identifier ?? "en")
            || (["N", "n"].contains(character) && modifiers == 0) else {
            return .init(title: title, role: nil, enabled: nil, actions: [], commandCharacter: character, commandModifiers: modifiers)
        }
        let role: String? = menuValue(kAXRoleAttribute, from: item, budget: budget)
        let enabled: Bool? = menuValue(kAXEnabledAttribute, from: item, budget: budget)
        let actions: [String]? = role == "AXMenuItem" && enabled == true ? budget.read { timeout in
            guard AXUIElementSetMessagingTimeout(item.ax, timeout) == .success else { return nil }
            defer { AXUIElementSetMessagingTimeout(item.ax, 0) }
            var names: CFArray?
            guard gatedCall(item.ax, { AXUIElementCopyActionNames(item.ax, &names) }) == .success else { return nil }
            return names as? [String]
        } : nil
        return .init(title: title, role: role, enabled: enabled, actions: actions ?? [],
                     commandCharacter: character, commandModifiers: modifiers)
    }
}

extension AccessibilityWindowSystem {
    /// Only a requested Dock picture needs this hint. Keep AX outside drawing
    /// and off the main actor. Never guess the content inset of a custom toolbar.
    public func dockTitleBarHeight(for id: WindowID, frame: CGRect) async -> CGFloat {
        guard let window = elements[id] ?? identities.records[id]?.pickerReference, !Task.isCancelled else { return 0 }
        let content = NSWindow.contentRect(forFrameRect: frame, styleMask: .titled)
        let height = frame.height - content.height
        guard let button = await CloseButtonRead(window: window).bounds() else { return 0 }
        return Self.dockTitleBarHeight(frame: frame, close: button, standard: height)
    }

    nonisolated static func dockTitleBarHeight(frame: CGRect, close: CGRect, standard: CGFloat) -> CGFloat {
        guard (20...44).contains(standard), frame.height >= standard * 4, frame.width >= 112,
              frame.contains(close), (10...18).contains(close.width), (10...18).contains(close.height),
              (10...25).contains(close.midX - frame.minX),
              abs(close.midY - frame.minY - standard / 2) <= 1.5 else { return 0 }
        return standard
    }

    /// A hidden title bar can still have traffic lights in standard positions.
    /// Require both references without asking for the text of the title.
    nonisolated static func titledCloseButton(_ attributes: [AnyObject]) -> AXUIElement? {
        guard attributes.count == 2, attributes.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else {
            return nil
        }
        return unsafeDowncast(attributes[0], to: AXUIElement.self)
    }

    // AX references are immutable. The job holds the exact element for this
    // read only. It never changes its timeout or accesses the identity maps.
    private struct CloseButtonRead: @unchecked Sendable {
        let window: AXUIElement

        @concurrent func bounds() async -> CGRect? {
            var references: CFArray?
            guard !Task.isCancelled, gatedCall(window, {
                AXUIElementCopyMultipleAttributeValues(window, [kAXCloseButtonAttribute, kAXTitleUIElementAttribute] as CFArray,
                                                       [], &references)
            }) == .success, let attributes = references as? [AnyObject],
               let button = titledCloseButton(attributes) else { return nil }
            var values: CFArray?
            guard !Task.isCancelled, gatedCall(button, {
                AXUIElementCopyMultipleAttributeValues(button, [kAXPositionAttribute, kAXSizeAttribute] as CFArray,
                                                       [], &values)
            }) == .success, let parts = values as? [Any], parts.count == 2,
                  let origin: CGPoint = decodedAXValue(parts[0], type: .cgPoint),
                  let size: CGSize = decodedAXValue(parts[1], type: .cgSize) else { return nil }
            return CGRect(origin: origin, size: size)
        }
    }

    /// Resolve a number from the original picker observation. Never substitute
    /// a same-app window or rebind a stale card to a newer AX reference.
    public func thumbnailNumber(for id: WindowID, pid: Int32, asOf revision: UInt64) -> UInt32? {
        if let visit = pickerVisit(id), visit.revision <= revision, visit.application.processIdentifier == pid {
            return visit.number
        }
        guard !privateAPIsDisabled, pid != getpid(),
              let record = identities.pickerRecord(for: id, asOf: revision),
              record.application.processIdentifier == pid, !metadata.minimizedWindowIDs.contains(id)
        else { return nil }
        return record.exactWindowID
    }

    public func permitsThumbnail(_ id: WindowID, target: WindowThumbnailProvider.Target, asOf revision: UInt64) -> Bool {
        if let visit = pickerVisit(id), target.otherDesktop != visit.space { return false }
        let number = target.number
        guard thumbnailNumber(for: id, pid: target.pid, asOf: revision) == number,
              let records = CGWindowListCreateDescriptionFromArray(makeWindowServerIDArray([number])) as? [[CFString: Any]],
              records.count == 1, let info = records.first, Self.matchesThumbnail(info, target: target) else { return false }
        guard let desktop = target.otherDesktop else { return true }
        guard let app = runningApplicationLookup(target.pid), !app.isHidden, !app.isTerminated,
              app.bundleIdentifier == target.bundleID,
              launchRecords[target.pid]?.matches(app, token: app.launchDate?.timeIntervalSinceReferenceDate.bitPattern) == true
        else { return false }
        return nativeDesktopProvider.confirmsMembership(of: number, onlyOn: desktop)
    }

    nonisolated static func matchesThumbnail(_ info: [CFString: Any], target: WindowThumbnailProvider.Target) -> Bool {
        guard (info[kCGWindowNumber] as? NSNumber)?.uint32Value == target.number,
              (info[kCGWindowOwnerPID] as? NSNumber)?.int32Value == target.pid,
              (info[kCGWindowLayer] as? NSNumber)?.intValue == 0,
              let sharing = (info[kCGWindowSharingState] as? NSNumber)?.uint32Value,
              sharing != CGWindowSharingType.none.rawValue else { return false }
        // WindowServer omits the key for an offscreen window. The target also
        // needs a positive Space check and an exact ScreenCaptureKit match.
        let onScreen = (info[kCGWindowIsOnscreen] as? NSNumber)?.boolValue == true
        return onScreen == (target.otherDesktop == nil)
    }
}

/// Key and main can be absent from AXWindows on another desktop. Their
/// references last one sweep and can only refine an exact first-visit row.
struct PickerWindowDiscovery<Element: Equatable> {
    let windows: [Element]
    let omitted: [Element]

    static func read(includeRemote: Bool, batch: ([String]) -> (AXError, [Any]?), decode: (Any) -> Element?,
                     fallback: () -> [Element]?) -> Self? {
        func ordinary() -> Self? { fallback().map { Self(windows: $0, omitted: []) } }
        guard includeRemote else { return ordinary() }
        let names = [kAXWindowsAttribute, kAXFocusedWindowAttribute, kAXMainWindowAttribute]
        let (status, values) = batch(names)
        switch status {
        case .success: break
        case .attributeUnsupported, .notImplemented, .illegalArgument, .failure, .noValue: return ordinary()
        default: return nil
        }
        guard let values, values.count == names.count, let list = values[0] as? [Any] else { return ordinary() }
        let windows = list.compactMap(decode)
        guard windows.count == list.count else { return ordinary() }
        var omitted: [Element] = []
        for element in values.dropFirst().compactMap(decode) where !windows.contains(element) && !omitted.contains(element) {
            omitted.append(element)
        }
        return Self(windows: windows, omitted: omitted)
    }

    func references(for pid: pid_t, owner: (Element) -> pid_t,
                    number: (Element) -> CGWindowID?) -> [CGWindowID: Element] {
        var result: [CGWindowID: Element] = [:]
        for element in omitted where owner(element) == pid {
            guard let id = number(element), id != 0, result[id] == nil else { continue }
            result[id] = element
        }
        return result
    }

    static func visit(id: WindowID, row: WindowServerRecord, bundle: String, screen: DisplaySnapshot,
                      reference: Element?, applicationRead: Bool = true, available: () -> Bool,
                      attributes: (Element) -> AccessibilityWindowSystem.SnapshotAttributes?,
                      incomplete: () -> Void = {}) -> WindowSnapshot? {
        guard applicationRead, available() else { incomplete(); return nil }
        var window = WindowSnapshot(id: id, processIdentifier: row.processIdentifier, bundleIdentifier: bundle,
                                    frame: row.frame, displayID: screen.id)
        if let reference {
            // Never downgrade a failed or minimized AX match to a numbered card.
            guard let fields = attributes(reference), available() else { incomplete(); return nil }
            guard !fields.minimized, !fields.fullScreen,
                  !WindowFloatingClassifier.isTransientPopup(subrole: fields.subrole) else { return nil }
            guard let frame = fields.windowFrame, frame.minX.isFinite, frame.minY.isFinite,
                  frame.maxX.isFinite, frame.maxY.isFinite else { incomplete(); return nil }
            window = fields.pickerSnapshot(from: window, frame: frame, displayID: screen.id, minimized: false)
        }
        guard screen.frame.intersection(window.frame) != nil else { incomplete(); return nil }
        return window
    }
}

