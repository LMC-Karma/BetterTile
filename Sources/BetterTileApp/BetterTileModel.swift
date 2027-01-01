import AppKit
import BetterTileCore
import BetterTileMacOS
import Foundation
import Observation
import os

/// The macOS observations the app model coordinates. The Accessibility adapter
/// and the deterministic app-test adapter meet at this seam.
@MainActor
protocol BetterTileWindowSystem: TargetedWindowSystem, WindowEventSource, WindowHitTesting, ApplicationActivating, ApplicationWindowRequesting {
    var accessibilityScope: AccessibilityScope { get }
    var enhancedUserInterfacePolicy: EnhancedUserInterfacePolicy { get set }
    var leavesSpaceForDock: Bool { get set }
    var unresponsiveApplicationRecoveryDeadlines: [Int32: TimeInterval] { get }
    /// Known identities owned by currently hidden application launches.
    var hiddenApplicationWindowIDs: Set<WindowID> { get }
    func isKnownApplicationHidden(_ processIdentifier: Int32) -> Bool
    /// Known windows of the applications that the last complete sweep did not read.
    var unreadableApplicationWindowIDs: Set<WindowID> { get }
    var unreadVisibleApplicationBundles: [String] { get }
    var unreadApplicationsOnlyOnScreen: Set<String> { get }
    func visibleWindows(recoveringApplicationPIDs: inout Set<Int32>) throws -> [WindowSnapshot]
    func cachedVisibleWindows(refreshing ids: Set<WindowID>) throws -> [WindowSnapshot]?
    func pickerWindows(includeRemote: Bool, app: String?) throws -> [WindowSnapshot]
    func restoreVisibleWindows() throws -> [WindowSnapshot]
    var pickerVisitSpaces: [WindowID: NativeSpaceID] { get }
    var unresolvedPickerSpaces: [WindowID: NativeSpaceID] { get }
    var unlocatedPickerBundles: Set<String> { get }
    var omittedPickerProcesses: Set<Int32> { get }
    /// Windows that their applications closed but keep, on a desktop that has shown since.
    var closedWindowIDs: Set<WindowID> { get }
    var suspectedClosedWindowIDs: Set<WindowID> { get }
    func confirmClosedWindows()
    func applicationBundle(of window: WindowID) -> String?
    var unreachableWindowNumbers: Set<CGWindowID> { get }
    func hasShownWorkspaceWindow(processIdentifier: Int32, launchDate: Date) -> Bool
    func keepsClosedWorkspaceWindow(processIdentifier: Int32, launchDate: Date) -> Bool
    func desktopForActivation(of pid: Int32, onScreen: Set<WindowID>, offScreen: Set<WindowID>) -> NativeDesktopObservation?
    func desktopForRestoring(_ ids: Set<WindowID>, in desktop: NativeDesktopObservation) -> NativeDesktopObservation
    var pickerBindingRevision: UInt64 { get }
    func restoreBindingIsCurrent(_ id: WindowID, asOf revision: UInt64, visit: Bool) -> Bool
    func withPickerWindow(_ id: WindowID, asOf revision: UInt64, remote: Bool,
                          _ perform: (WindowSnapshot) -> Bool) -> Bool
    func navigationTopology(displays: [DisplaySnapshot]) -> NativeDesktopObservation?
    func nativeDesktopObservation() -> NativeDesktopObservation?
    func refreshNativeDesktopObservation() -> NativeDesktopObservation?
    func desktopMotion(checking departures: DesktopDepartureCheck?) -> [DisplayID: NativeDesktopMotion]?
    /// Windows that the last complete sweep did not return, although the
    /// window server showed them on screen. Positive evidence only: empty when
    /// unknown.
    var unreadOnScreenWindowIDs: Set<WindowID> { get }
    func observeApplicationEnforcedMinimum(
        windowID: WindowID,
        requested: BTRect,
        baseline: BTRect,
        actual: BTRect
    ) -> Bool
    func refreshApplicationObservers(repairingAccess: Bool)
    func resetCachedWindows()
    func startDisplayReconfigurationMonitoring(onChange: @escaping @MainActor (CGDisplayChangeSummaryFlags) -> Void)
    func stopDisplayReconfigurationMonitoring()
    /// The current display arrangement. The model reads it on the main actor
    /// after a reconfiguration callback, which can be late; Core Graphics is
    /// still current then, while `NSScreen` can lag behind.
    func displayArrangement() -> DisplayArrangement
    func updateManagedWindowIDs(_ ids: Set<WindowID>)
    /// Puts back settings that BetterTile changed and could not restore yet.
    func restoreEnhancedUserInterfaceBeforeQuit()
}

extension AccessibilityWindowSystem: BetterTileWindowSystem {}

extension BetterTileWindowSystem {
    func desktopMotion(checking departures: DesktopDepartureCheck?) -> [DisplayID: NativeDesktopMotion]? { [:] }
    var pickerVisitSpaces: [WindowID: NativeSpaceID] { [:] }
    var unresolvedPickerSpaces: [WindowID: NativeSpaceID] { [:] }
    var unlocatedPickerBundles: Set<String> { [] }
    var omittedPickerProcesses: Set<Int32> { [] }
    var closedWindowIDs: Set<WindowID> { [] }
    var suspectedClosedWindowIDs: Set<WindowID> { [] }
    func confirmClosedWindows() {}
    func applicationBundle(of window: WindowID) -> String? { nil }
    var unreachableWindowNumbers: Set<CGWindowID> { [] }
    func hasShownWorkspaceWindow(processIdentifier: Int32, launchDate: Date) -> Bool { false }
    func keepsClosedWorkspaceWindow(processIdentifier: Int32, launchDate: Date) -> Bool { false }
    func desktopForActivation(of pid: Int32, onScreen: Set<WindowID>, offScreen: Set<WindowID>) -> NativeDesktopObservation? {
        guard let live = refreshNativeDesktopObservation(),
              let hits = (self as? any WindowStackReading)?.windowServerPresence(for: onScreen.union(offScreen)),
              hits.count == onScreen.count + offScreen.count, hits.allSatisfy({ id, hit in
                  hit.processIdentifier == pid && (hit.isOnScreen ? onScreen : offScreen).contains(id)
              }) else { return nil }
        return live
    }
    func desktopForRestoring(_ ids: Set<WindowID>, in desktop: NativeDesktopObservation) -> NativeDesktopObservation { desktop }
    func pickerWindows(includeRemote: Bool, app: String?) throws -> [WindowSnapshot] { try visibleWindows() }
    func restoreVisibleWindows() throws -> [WindowSnapshot] { try visibleWindows() }
    func navigationTopology(displays: [DisplaySnapshot]) -> NativeDesktopObservation? { nativeDesktopObservation() }
}

/// An application that the workspace reported as launched.
struct LaunchedApplication: Equatable, Sendable {
    var processIdentifier: Int32
    /// True for an application whose windows BetterTile reads: a regular
    /// application that is not hidden, has not quit, and is not BetterTile. A
    /// menu-bar application, a background helper or an agent starts no discovery.
    var isManaged: Bool

    init(processIdentifier: Int32, isManaged: Bool) {
        self.processIdentifier = processIdentifier
        self.isManaged = isManaged
    }

    init(processIdentifier: Int32, activationPolicy: NSApplication.ActivationPolicy, isHidden: Bool,
         isTerminated: Bool, ownProcessIdentifier: Int32 = getpid()) {
        self.processIdentifier = processIdentifier
        isManaged = !isTerminated && AccessibilityWindowSystem.shouldManageApplication(
            processIdentifier: processIdentifier, ownProcessIdentifier: ownProcessIdentifier,
            activationPolicy: activationPolicy, isHidden: isHidden, includeHidden: false)
    }

    init(_ application: NSRunningApplication) {
        self.init(processIdentifier: application.processIdentifier, activationPolicy: application.activationPolicy,
                  isHidden: application.isHidden, isTerminated: application.isTerminated)
    }
}

extension BetterTileWindowSystem {
    var unresponsiveApplicationRecoveryDeadlines: [Int32: TimeInterval] { [:] }
    var hiddenApplicationWindowIDs: Set<WindowID> { [] }
    var unreadOnScreenWindowIDs: Set<WindowID> { [] }
    func displayArrangement() -> DisplayArrangement { DisplayArrangement(displays()) }
    var unreadableApplicationWindowIDs: Set<WindowID> { [] }
    var unreadVisibleApplicationBundles: [String] { [] }
    var unreadApplicationsOnlyOnScreen: Set<String> { [] }
    func restoreEnhancedUserInterfaceBeforeQuit() {}
}

@Observable
@MainActor
final class BetterTileModel {
    /// Traces the Bento decision path. Bento reacts to Accessibility events
    /// that carry no indication of who caused them, so when a layout ends up
    /// somewhere unexpected the only way to tell which branch made the choice
    /// is to have recorded it. Read with:
    ///   log stream --predicate 'subsystem == "com.lmckarma.BetterTile"'
    /// Window identifiers and frames only; never titles.
    static let bentoLog = Logger(subsystem: "com.lmckarma.BetterTile", category: "Bento")
    /// Traces how Tabbed places a window that arrives, returns, or floats,
    /// and its focus corrections and stacking repairs. Window identifiers
    /// and frames only; never titles. Read with:
    ///   log stream --level debug --predicate 'subsystem == "com.lmckarma.BetterTile" AND category == "Tabbed"'
    static let tabbedLog = Logger(subsystem: "com.lmckarma.BetterTile", category: "Tabbed")
    private static let signposter = OSSignposter(
        subsystem: "com.lmckarma.BetterTile",
        category: "Model"
    )

    var configuration: BetterTileConfiguration
    var hasAccessibilityPermission = false
    private(set) var accessibilityScope = AccessibilityScope.unknown
    private(set) var accessibilityCheckMessage: String?
    var hasScopedAccess: Bool { hasAccessibilityPermission && accessibilityScope != .allApplications }
    private(set) var isWaitingForAccessibilityPermission = false
    var statusMessage: String?
    let windowPreviews: WindowPreviewAccess
    let configurationLoadError: (any Error)?
    var configurationSaveBlockedReason: String? {
        guard let configurationLoadError else { return nil }
        return "Settings could not be loaded: \(configurationLoadError.localizedDescription) "
            + "Changes apply only for this session. Saving is blocked to preserve the configuration file. "
            + "Restore a valid configuration at \(store.fileURL.path), then quit and reopen BetterTile."
    }
    private(set) var lastActionFeedback: ResultPillFeedback? {
        didSet { if let lastActionFeedback { diagnosticsResults.record(lastActionFeedback) } }
    }
    /// The last few pill kinds and fixed titles, for Copy Diagnostics. Memory only.
    @ObservationIgnored private(set) var diagnosticsResults = DiagnosticsResultLog()
    private(set) var activeDisplayID: DisplayID?
    private(set) var layoutWheelMonitoringFailure: String?
    let savedLayoutTarget = SavedLayoutTarget()
    let appGroupsStore: AppGroupsStore
    private var appGroupsLoadTask: Task<Void, Never>?
    /// The switch of Saved Layouts. No value means on, as before the switch.
    static let savedLayoutsKey = "BetterTileSavedLayoutsEnabled"
    static let savedLayoutsOff = "Saved Layouts is off."
    static let layoutWheelOff = "Layout Wheel is off."
    private let featureDefaults: UserDefaults?
    /// The app watches the library. A test that supplies a watcher runs it too.
    private let watchesSavedLayouts: Bool
    let savedLayoutActions: SavedLayoutActions
    let commandSettings: CommandSettingsStore
    @ObservationIgnored private(set) lazy var commands = CommandCenter(model: self)
    // Offscreen models must not claim system shortcuts. Shortcut tests
    // provide their own monitor with a fake registration function.
    private let runsActionRegistration: Bool
    /// Tests replace this, so that no test hides or quits a real application.
    @ObservationIgnored var applicationControl: @MainActor (WindowApplicationAction, Int32, String) -> Bool = { action, pid, bundle in
        guard let app = RunningApplicationLookup.application(processIdentifier: pid),
              app.bundleIdentifier == bundle, !app.isTerminated else { return false }
        return switch action {
        case .hide: app.hide()
        case .quit: app.terminate()
        }
    }
    var savedLayoutScreenName: @MainActor (DisplayID) -> String? = DisplayFingerprintReader.currentName(for:)
    private(set) var savedLayoutActionTargetName: String?
    private var userActionDisplayID: DisplayID?
    /// The desktop that each display showed last. A full-screen app is no desktop.
    private var lastDesktops: [DisplayID: NativeSpaceID] = [:]
    private(set) var savedLayoutShortcutFailures: Set<String> = []
    /// Window actions whose shortcut macOS refused to register.
    private(set) var shortcutFailures: Set<WindowAction> = []
    /// Why the last Layout Wheel change was refused. Its Settings page shows it.
    private(set) var layoutWheelRefusal: String?
    private(set) var savedLayoutActionFile: String?
    /// The entries, and the display of the wheel that opened the chooser.
    var showSavedLayoutChooser: ([SavedLayoutActionEntry], DisplayID) -> Void = { _, _ in }

    /// Settings throttles read-only Apply plans after window-system events.
    private(set) var savedLayoutInventoryRevision = 0
    private(set) var savedLayoutApplier: SavedLayoutApplier?
    /// Fake-system callers can supply an input turn without starting the native runtime.
    var savedLayoutInputCheckpoint: @MainActor () async -> Bool = { true }
    private var savedLayoutFollowingDisplayID: DisplayID?
    /// The display bindings of Saved Layouts. Settings and the automatic Apply share this one store.
    let displayTriggerStore: DisplayTriggerStore
    private(set) var displayTriggerRuntime: DisplayTriggerRuntime?
    /// The Settings page that a Result pill button asks to show. Settings clears it.
    var requestedSettingsDestination: SettingsDestination?
    /// The row on that page to show. Settings clears it.
    var requestedSettingsRow: SettingsSearchKey?
    var openSettings: () -> Void = {}
    /// Shows or hides the BetterTile status items. The app delegate owns them.
    var setMenuBarItemsVisible: (MenuBarItemVisibility) -> Void = { _ in }

    private let system: any BetterTileWindowSystem
    #if DEBUG
    var arrivalTrace: ArrivalTrace {
        get { coordinator.arrivalTrace }
        set { coordinator.arrivalTrace = newValue }
    }

    private func tracePendingArrivals(_ phase: String, reason: String) {
        guard arrivalTrace.isEnabled else { return }
        for arrival in pendingWindowArrivals {
            arrivalTrace.record(phase, pid: arrival.processIdentifier, windowID: arrival.windowID, reason: reason)
        }
    }
    #endif

    private let coordinator: WindowCoordinator

    /// Chooses Spring or Instant for each placement. Set once in `init`.
    @ObservationIgnored private var windowMotionRouter: WindowMotionRouter?
    private var springMotion: SpringMotionEngine? { windowMotionRouter?.spring as? SpringMotionEngine }
    // An old "spring" setting or an imported file cannot approve the new
    // picture scope. This separate approval belongs to this app on this Mac.
    // Version 1 covered only the picture before a move. Version 2 also covers
    // the new content and what lies behind windows that trade places.
    private static let glideApprovalKey = "BetterTileGlideVisibleSceneV2"
    private let motionDefaults: UserDefaults?
    private var approvedGlide = false

    var effectiveWindowMotion: WindowMotionMode {
        approvedGlide ? configuration.windowMotion : .instant
    }

    /// Called by Use Glide after disclosure, or by choosing Instant.
    @discardableResult
    func setWindowMotion(_ mode: WindowMotionMode) -> Bool {
        if mode == .instant && approvedGlide { revokeGlide() }
        updateConfiguration { $0.windowMotion = mode }
        guard configuration.windowMotion == mode else { return false }
        if mode == .spring && !approvedGlide {
            if let motionDefaults {
                motionDefaults.set(true, forKey: Self.glideApprovalKey)
                guard Self.hasGlideApproval(in: motionDefaults) else { return false }
            }
            approvedGlide = true
            springMotion?.prepare()
        }
        return effectiveWindowMotion == mode
    }

    private static func hasGlideApproval(in defaults: UserDefaults?) -> Bool {
        guard let value = defaults?.object(forKey: glideApprovalKey) as? NSNumber else { return false }
        return CFGetTypeID(value) == CFBooleanGetTypeID() && value.boolValue
    }

    private func revokeGlide() {
        approvedGlide = false
        motionDefaults?.removeObject(forKey: Self.glideApprovalKey)
        springMotion?.finish()
    }

    /// How the next placement moves its windows. It reads the Screen Recording
    /// grant and Reduce Motion now, so a view reads it again on its own events.
    var windowMotionState: WindowMotionState {
        windowMotionRouter?.state ?? .instant(.springUnavailable)
    }
#if BETTERTILE_TEST_HOOKS
    var windowMotionForTesting: any WindowMotion {
        get { coordinator.motion }
        set { coordinator.motion = newValue }
    }
#endif
    private let store: ConfigurationStore
    private let shortcuts: GlobalShortcutMonitor
#if BETTERTILE_TEST_HOOKS
    var dragSnapForTesting: DragSnapController { dragSnap }
    var titleBarDoubleClickForTesting: TitleBarDoubleClickController { titleBarDoubleClick }
#endif
    private let dragSnap: DragSnapController
    private let titleBarDoubleClick: TitleBarDoubleClickController
    private let linkedResize: LinkedResizeController
    let layoutWheel: LayoutWheelController
    private let sharedGestureEvents: SharedGestureEventMonitor
    var appKitWindowGestureFilter = AppKitWindowGestureFilter()
    let dividerResize: DividerOverlayController
    private var resultPill: ResultPillController?
    /// Save and Restore Setup apply many layouts. Only their own result counts.
    var silencesStepResults = false
    var resultPillFactory: () -> ResultPillController = { ResultPillController() }
    var focusHaloPresenterFactory: () -> any FocusHaloPresenting = { FocusHaloController() }
    /// Plays the Focus halo. It is made on first use.
    @ObservationIgnored private(set) lazy var focusHalo: FocusHaloHookup = makeFocusHaloHookup()
    /// Tests replace the presenter that draws the steady focus effects.
    @ObservationIgnored
    var focusFramePresenterFactory: () -> any FocusFramePresenting = { FocusFrameController() }
    /// Keeps the focus border and the dimming on the focused window.
    @ObservationIgnored private(set) lazy var focusFrame: FocusFrameHookup = makeFocusFrameHookup()
    /// Automatic Apply shows one pill on each display, so two displays do not replace each other's.
    private var automaticResultPills: [DisplayID: ResultPillController] = [:]
    /// The displays whose automatic pill has an Apply button. The button needs
    /// the display bindings, so it goes when Saved Layouts goes off.
    private var pillsThatApply: Set<DisplayID> = []
    private var sessionStore = LayoutSessionStore() {
        didSet {
            if let applier = savedLayoutApplier, applier.tracksUndoSessions {
                applier.updateUndoSessions(savedLayoutSessions(), desktops: sessionStore.sessions.compactMapValues(\.nativeSpaceID))
            }
        }
    }
    private(set) var paneApplicationRequest: PaneApplicationRequest? { didSet { syncSharedGestureMonitoring() } }
    var paneApplicationLauncher: any PaneApplicationLaunching = WorkspacePaneApplicationLauncher()
    var paneApplicationTimeout: TimeInterval = 10
    var tabbedClock: BetterTileClock = .live
    var paneApplicationClock: BetterTileClock = .live
    /// Nil builds the production helper from the sources below.
    var paneApplicationRequestFocusFactory: (() -> ApplicationRequestFocus)?
    var applicationRequestFrontmost: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    /// Settings and Setup are absent from the managed window inventory.
    var ownWindowFrames: () -> [BTRect]? = { nil }
    @ObservationIgnored let settingsForeground: SettingsForeground

    func settingsSpace(on display: DisplayID) -> NativeSpaceID? {
        system.nativeDesktopObservation()?.currentSpace(on: display)
    }
    var menuPanelIsShown: () -> Bool = { false }
    private struct MenuPanelDeferredFocus {
        let windowID: WindowID
        let displayID: DisplayID
        let sessionID: DesktopSessionID
        let spaceID: NativeSpaceID?
        let usesNativeObservation: Bool
        let generation: Int
        let focusEpoch: Int
    }
    private var menuPanelDeferredFocus: MenuPanelDeferredFocus?
    private var menuForeground: (processIdentifier: Int32, bundleIdentifier: String?)? {
        didSet {
            if let pid = menuForeground?.processIdentifier,
               observedRuleWindows.contains(where: { $0.processIdentifier == pid }) {
                menuWindowVisibility = .listed
            } else {
                menuWindowVisibility = .unknown
            }
            menuRestoresAwaitingFrames.removeAll()
        }
    }
    private enum MenuWindowVisibility {
        case unknown, listed, minimized, applicationHidden

        var knownAbsent: Bool { self == .minimized || self == .applicationHidden }
    }
    private var menuWindowVisibility = MenuWindowVisibility.unknown
    private var menuRestoresAwaitingFrames: Set<WindowID> = []
    private var checkMenuVisibilityOnObservation = false
    private var menuProtectedProcess: Int32? {
        guard let menuForeground,
              !configuration.applicationRules.rule(for: menuForeground.bundleIdentifier).allowsBentoParticipation
        else { return nil }
        return menuForeground.processIdentifier
    }
    /// Counts panel presentations, commands, and other focus choices. A placement that started
    /// under an earlier count must not replay its focus.
    private var menuPanelFocusEpoch = 0
    /// The dismissal's focus rule. A placement that commits after the dismissal evaluates it when its wait ends.
    private var menuPanelDismissalAuthorization: () -> Bool = { true }
    var menuPanelClock: BetterTileClock = .live
    /// How long a placement that commits after the dismissal waits before it focuses. macOS reports a
    /// Space switch only when its animation ends, about half a second after the switch key.
    var menuPanelLateFocusDelay: Duration = .milliseconds(700)
    private(set) var menuPanelLateFocusTask: Task<Void, Never>?

    func menuPanelWillOpen() {
        // The menu activates BetterTile. Preserve the app that was in
        // front so opening it cannot release a deferred automatic raise.
        if let front = (system as? any TabbedWindowSystem)?.frontmostApplication,
           front.processIdentifier != getpid() {
            menuForeground = front
        }
        invalidateMenuPanelFocusReplay()
        menuPanelDismissalAuthorization = { true }
    }

    /// Focus returns when the user dismisses the panel, before its fade. A Space switch that starts
    /// during the fade is not reported until it ends, so a replay at the fade's end could focus a window
    /// on the desktop the user is leaving.
    func menuPanelDidDismiss(authorization: @escaping () -> Bool = { true }) {
        menuPanelDismissalAuthorization = authorization
        // One dismissal focuses once. A placement that commits after this focus must not focus again.
        if replayMenuPanelFocus(authorized: authorization()) { menuPanelDismissalAuthorization = { false } }
    }

    /// A command or a newer focus choice replaces the focus that the menu panel deferred.
    func invalidateMenuPanelFocusReplay() {
        menuPanelFocusEpoch += 1
        menuPanelDeferredFocus = nil
        menuPanelLateFocusTask?.cancel()
        menuPanelLateFocusTask = nil
    }

    /// A placement that commits after the dismissal waits for a Space switch to be reported. A Space
    /// change, another app's activation, a command or a reopened panel cancels the wait.
    private func scheduleLateMenuPanelFocus() {
        menuPanelLateFocusTask?.cancel()
        let clock = menuPanelClock
        let delay = menuPanelLateFocusDelay
        menuPanelLateFocusTask = Task { @MainActor [weak self] in
            try? await clock.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.menuPanelLateFocusTask = nil
            self.replayMenuPanelFocus(authorized: self.menuPanelDismissalAuthorization())
        }
    }

    @discardableResult
    private func replayMenuPanelFocus(authorized: Bool) -> Bool {
        let target = menuPanelDeferredFocus
        menuPanelDeferredFocus = nil
        guard authorized, let target, target.focusEpoch == menuPanelFocusEpoch,
              !isShutDown, !isStabilizingSpace, hasAccessibilityPermission,
              target.generation == spaceStabilizationGeneration,
              !nativeFullscreenDisplayIDs.contains(target.displayID),
              system.connectedDisplayIDs().contains(target.displayID),
              let session = sessionStore.session(for: target.displayID), session.id == target.sessionID,
              session.mode == .tabbed, !session.automaticWritesSuspended,
              session.tabbedState?.selectedWindowIDs.contains(target.windowID) == true else { return false }
        let observation = system.refreshNativeDesktopObservation()
        guard (observation != nil) == target.usesNativeObservation,
              observation?.allowsAutomaticLayout(on: target.displayID) != false,
              observation?.currentSpace(on: target.displayID) == target.spaceID else { return false }
        if let space = target.spaceID {
            guard session.nativeSpaceID == space,
                  observation?.windowMembership[target.windowID] == [space] else { return false }
        }
        guard let window = (try? system.windowSnapshots(ids: [target.windowID]))?.first,
              window.isEligible, !window.isFloating, window.displayID == target.displayID else { return false }
        return coordinator.focusTabbedWindow(target.windowID).isApplied
    }
    var applicationRequestKeyboard: any KeyboardEventCounting = SessionKeyDownCounter()
    var applicationRequestWindowAtPoint: ((BTPoint) -> WindowSnapshot?)?
    private let applicationRequestIntent = ApplicationRequestIntent()
    private var completedRequestFocus: [UUID: ApplicationRequestFocus] = [:]
    private var completedRequestFocusDeadline: [UUID: TimeInterval] = [:]
    private var completedRequestFocusExpiry: [UUID: Task<Void, Never>] = [:]
    var registeredApplicationRequestFocusCount: Int { applicationRequestIntent.registeredFocusCount }
    func makeApplicationRequestFocus() -> ApplicationRequestFocus {
        let focus = paneApplicationRequestFocusFactory?() ?? makeProductionRequestFocus()
        focus.shareIntent(applicationRequestIntent)
        return focus
    }
    func makeProductionRequestFocus() -> ApplicationRequestFocus {
        ApplicationRequestFocus(frontmost: applicationRequestFrontmost, keyboard: applicationRequestKeyboard,
                                activator: coordinator)
    }
    func requestApplicationActivated(_ bundleID: String?, processIdentifier: Int32? = nil) {
        if processIdentifier != ProcessInfo.processInfo.processIdentifier,
           bundleID == nil || bundleID != Bundle.main.bundleIdentifier {
            invalidateMenuPanelFocusReplay()
        }
        expireCompletedRequestFocus()
        applicationRequestIntent.activated(bundleID, processIdentifier: processIdentifier)
        guard let bundleID else { return }
        for (id, focus) in completedRequestFocus where focus.requested.contains(bundleID) {
            if focus.restoreUserFocusIfNeeded() { releaseCompletedRequestFocus(id) }
        }
    }
    private func observeCompletedRequestFocus(_ focus: ApplicationRequestFocus) {
        guard focus.needsObservation else { focus.finish(); return }
        let id = focus.id
        completedRequestFocus[id] = focus
        completedRequestFocusDeadline[id] = paneApplicationUptime() + 2
        syncSharedGestureMonitoring()
        ApplicationRequestIntent.log.debug("restore observation=start seconds=2")
        let clock = paneApplicationClock
        completedRequestFocusExpiry[id] = Task { @MainActor [weak self] in
            try? await clock.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.releaseCompletedRequestFocus(id)
        }
    }
    private func expireCompletedRequestFocus() {
        for (id, deadline) in completedRequestFocusDeadline where paneApplicationUptime() >= deadline {
            releaseCompletedRequestFocus(id)
        }
    }
    private func releaseCompletedRequestFocus(_ id: UUID) {
        guard let focus = completedRequestFocus.removeValue(forKey: id) else { return }
        completedRequestFocusDeadline[id] = nil
        completedRequestFocusExpiry.removeValue(forKey: id)?.cancel()
        ApplicationRequestIntent.log.debug("restore observation=end")
        focus.finish()
        syncSharedGestureMonitoring()
    }
    /// Delivers one AppKit fallback event as the drag-snap monitors do.
    func receiveFallbackRequestMouseEvent(_ event: GlobalGestureEvent) { dragSnap.forwardFallbackMouseEvent(event) }
    var observesApplicationRequestMouseDown: Bool { dragSnap.observesChooserMouseDown }
    var observesApplicationRequestMouseSequence: Bool { dragSnap.observesRequestMouseSequence }
    /// How long a pane waits for a click on a window that arrived before it gives up.
    var paneApplicationClickTimeout: TimeInterval = 60
    /// A pending click older than this lost its mouse-up and no longer delays the click timeout.
    var paneApplicationPendingClickLimit: TimeInterval = 5
    /// System uptime for pane application deadlines, click limits, and arrival guards. Tests replace it.
    var paneApplicationUptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// How long after the mouse-up of a click on an arrived window the model reads the focused window.
    var paneApplicationClickConfirmDelay: Duration = .milliseconds(250)
    private(set) var paneApplicationTask: Task<Void, Never>?
    private(set) var paneApplicationClickTask: Task<Void, Never>?
    var isPollingPaneApplicationRequest: Bool { paneApplicationTask != nil }
    private(set) var paneApplicationPickerTask: Task<Void, Never>?
    private(set) var paneApplicationLaunchTask: Task<Void, Never>?
    var paneApplicationPopover: PaneApplicationPopover? {
        didSet { syncSharedGestureMonitoring() }
    }
    private(set) var paneApplicationArrivalGuards: [PaneApplicationArrivalGuard] = []
    private var tabbedOverlays: [DisplayID: TabbedOverlayController] = [:]
    var tabbedOverlayFactory: () -> TabbedOverlayController = { TabbedOverlayController() }
    var paneApplicationPopoverFactory: (PaneApplicationRequest, OverlayAppearance) -> PaneApplicationPopover = {
        PaneApplicationPopover(request: $0, appearance: $1)
    }
    /// The first Tabbed display loads the apps for its picker. Other users never need the scan.
    var prepareApplicationPicker: () -> Void = { RecentApplications.shared.prepare() }
    private var spacePanelOverlays: [DesktopSessionID: TabbedOverlayController] = [:]
    private var spacePanelCorrections: Set<DesktopSessionID> = []

    private var allTabbedOverlays: [TabbedOverlayController] {
        let active = Array(tabbedOverlays.values)
        return active + spacePanelOverlays.values.filter { retained in !active.contains { $0 === retained } }
    }
    private var tabbedTasks: [DisplayID: Task<Void, Never>] = [:]
    private var tabbedTaskIDs: [DisplayID: UUID] = [:]
    /// The mode and layout to keep if entry cannot place its selected tabs.
    private var tabbedEntryBaselines: [DesktopSessionID: LayoutSession] = [:]
    /// An app can answer the last frame request of one try during the next.
    @ObservationIgnored private var savedLayoutRequests: [WindowID: BTRect] = [:]
    /// A pane that needed no write on one try can become a placement on the next.
    @ObservationIgnored private var fittedSavedLayoutPanes: [WindowID: BTRect] = [:]
    private var tabbedExiting: Set<DisplayID> = []
    private var tabbedQueuedIntents: [DisplayID: [PendingTabbedIntent]] = [:]
    private var tabbedUndo: [DesktopSessionID: [TabbedUndoStep]] = [:]
    private var tabbedNeedsRefresh: Set<DisplayID> = []
    /// New windows already adopted again after refusing their first pane.
    /// A second refusal is reported instead of adopting them forever.
    private var tabbedReadoptedArrivals: Set<WindowID> = []
    /// Automatic floats already checked again once after they floated.
    private var tabbedRetriedAutomaticFloats: Set<WindowID> = []
    /// The pane frames and selected tabs of each session's last committed
    /// Tabbed placement. A change means room may have appeared for an
    /// automatic float. Dropped when the session leaves Tabbed.
    private var tabbedCommittedLayouts: [DesktopSessionID: TabbedCommittedLayout] = [:]
    /// Windows seen settling up to one step off their pane, such as
    /// Terminal on whole character cells, with the lengths each settled at
    /// on each axis where it stepped. Their grids decide where pane dividers
    /// go and what each window is asked for, so it is never asked for a
    /// length it rounds away from.
    private(set) var tabbedSteppedWindows: [WindowID: [SplitAxis: [Double]]] = [:]
    /// How long after a placement settles an automatic float is checked
    /// again with a fresh snapshot. Settable for tests.
    var tabbedAutomaticFloatRetryDelay: Duration = .seconds(1)
    /// How long a check waits for a busy display before it asks again; it
    /// gives up after ten waits. Settable for tests.
    var tabbedAutomaticFloatRetryDeferral: Duration = .milliseconds(250)
    /// Checks that read the windows again, for tests.
    private(set) var tabbedAutomaticFloatChecksRun = 0
    /// Checks that gave up on a busy display, for tests.
    private(set) var tabbedAutomaticFloatChecksGivenUp = 0
    /// An apply arrived while another was running; re-apply the committed state after it.
    var tabbedNeedsReapply: Set<DisplayID> = []
    private let presentsTabbedChrome: Bool
    private(set) var tabbedFocusTask: Task<Void, Never>?
    /// Displays whose stacking repair left raises out to keep a popup's focus.
    private(set) var tabbedRepairDeferred: Set<DisplayID> = []
    private(set) var tabbedNeedsFocusRefresh = false
    private var tabbedFocusSuppressedUntil: BetterTileClock.Instant?
    private var lastBentoFocusMessage: String?
    private var tabbedCurtainRecheckTask: Task<Void, Never>?
    private var absenceConfirmationTask: Task<Void, Never>?
    private var arrivalSweepTask: Task<Void, Never>?
    /// Only explicit Restore supplies a complete layout for the desktops it visits.
    @ObservationIgnored var restoringDesktops = Set<SavedLayoutDesktop>()
    @ObservationIgnored private var needsSweepAfterRestore = false
    private(set) var desktopArrivalTask: Task<Void, Never>?
    private var awaitingFirstArrival: Set<DisplayID> = []
    private var missingArrivalCheck: BetterTileClock.Instant?
    private var finishingArrivalCheck = false
    private struct PendingDisplayTransfer {
        let source: DisplayID
        let deadline: BetterTileClock.Instant
        let retry: Task<Void, Never>
    }
    private var pendingDisplayTransfers: [WindowID: PendingDisplayTransfer] = [:]
    // Only replayed transfer frames lack fresh notification evidence.
    // Share the event buffer's deferred set until a new signal arrives.
    private var replayedTransferFrames: Set<WindowID> = []
    // A window may legitimately straddle displays. A stationary frame that
    // exhausted its ownership checks must not rearm on every topology pass.
    private var confirmedOverhangs: [WindowID: (pid: Int32, source: DisplayID, frame: BTRect)] = [:]
    private var checkedSuppressedArrival = false
    private var lastTabbedNativeResizePreview: BetterTileClock.Instant?
    /// The Bento tree from before Focus mode, per desktop session, so ending
    /// Focus mode returns exactly the previous layout.
    private struct BentoFocusSnapshot {
        var layout: BentoLayoutState
        // Keep direct closure evidence after ordinary sweeps consume it.
        var closedWindowIDs: Set<WindowID> = []
        /// Each pane's process, read while every pane answered. A peer whose
        /// application stops answering later can still be named.
        var processes: [WindowID: FocusPeerProcess] = [:]
    }
    private var bentoStateBeforeFocus: [DesktopSessionID: BentoFocusSnapshot] = [:]
    /// Apply brings windows meanwhile. Focus mode stays on for these desktops until one of them gives a window.
    var keptFocusModes = Set<SavedLayoutDesktop>()
    /// Apply opens this app for `displayID`. macOS can show the new window on another display first, and it leaves
    /// that one at once. It gets no pane there, because the other panes would not all go back to their places.
    struct ArrivingWindow {
        var app: String, known: Set<WindowID>, displayID: DisplayID
        func isOnItsWay(_ window: WindowSnapshot) -> Bool {
            window.displayID != displayID && !known.contains(window.id) && window.bundleIdentifier?.lowercased() == app
        }
    }
    var arrivingWindow: ArrivingWindow? {
        didSet {
            guard oldValue != nil else { return }
            // One that stays gets its pane now.
            pendingWindowEvents.recordTopologyChange()
            schedulePendingWindowEvents()
        }
    }
    /// The action that sized the Focus mode window, per desktop session. The
    /// same action again ends Focus mode; another one resizes the window.
    private var bentoFocusActions: [DesktopSessionID: WindowAction] = [:]
    /// Focus mode peers that BetterTile minimized and could not bring back,
    /// per desktop session. macOS refused the restore, or the window was
    /// still away when the peer wait ended. Repair tries them again and
    /// names them while they stay minimized. A peer leaves this set when it
    /// is seen again, is restored, or closes.
    private var unreturnedFocusPeers: [DesktopSessionID: Set<WindowID>] = [:]
    /// The process of each unreturned peer, read when it was recorded. A
    /// quit application's minimized window may never send a destroyed
    /// notification, so its termination ends the record instead.
    private var unreturnedFocusPeerProcesses: [WindowID: FocusPeerProcess] = [:]
    private var lastBentoFocusFeedback: ResultPillFeedback?
    /// The name a person sees for the application of a process. It works
    /// for a stopped or hung application, which cannot answer Accessibility
    /// reads. Tests replace this.
    @ObservationIgnored var applicationNameForProcess: @MainActor (FocusPeerProcess) -> String? = { process in
        guard let application = RunningApplicationLookup.application(processIdentifier: process.processIdentifier),
              // A reused process number names another application.
              !process.knowsBundleIdentifier || application.bundleIdentifier == process.bundleIdentifier
        else { return nil }
        return application.localizedName ?? application.bundleIdentifier.map { BetterTileModel.applicationName(for: $0) }
    }
    /// Finishes a layout command once Focus mode peers return, one per
    /// display. A newer layout action on the same display cancels it; an
    /// action on another display leaves it running.
    private struct FocusRestore {
        var task: Task<Void, Never>
        var session: LayoutSession
        var generation: Int
        var closedWindowIDs: Set<WindowID>
    }
    private var focusRestores: [DisplayID: FocusRestore] = [:]
    /// Outside Adaptive no layout waits for the peers, so only a save and an Apply look at such a restore.
    private var focusRestoreSessionIDs: Set<DesktopSessionID> {
        Set(focusRestores.values.lazy.map(\.session).filter { $0.mode == .bento }.map(\.id))
    }

    private var focusRestoreGeneration = 0
    /// Nil cancels the restore on every display. A cancelled wait has not
    /// placed its peers, so each peer still away stays known, and the
    /// next Repair tries it again.
    private func cancelPendingFocusRestore(on displayID: DisplayID?, remembersPeers: Bool = true) {
        let cancelled: [FocusRestore]
        if let displayID {
            cancelled = focusRestores.removeValue(forKey: displayID).map { [$0] } ?? []
        } else {
            cancelled = Array(focusRestores.values)
            focusRestores.removeAll()
        }
        for restore in cancelled {
            restore.task.cancel()
            guard remembersPeers, !isShutDown else { continue }
            let peers = restore.session.excludedFocusWindowIDs.subtracting(restore.closedWindowIDs)
            guard !peers.isEmpty else { continue }
            let snapshots = (try? system.windowSnapshots(ids: peers)) ?? []
            let away = peers.filter { id in !snapshots.contains { $0.id == id && $0.isEligible } }
            recordUnreturnedFocusPeers(away, sessionID: restore.session.id)
        }
    }
    /// The display a keyboard or menu action acts on.
    private func actionDisplayID(requiringUserAction: Bool = false, connectedIDs: Set<DisplayID>? = nil) -> DisplayID? {
        actionDisplayID(requiringUserAction: requiringUserAction, connectedIDs: connectedIDs, focused: try? system.focusedWindow())
    }

    /// Both answers from one read of the focused window.
    func displayInUse() -> CommandTarget.DisplayInUse {
        let focused = try? system.focusedWindow()
        return .init(mode: actionDisplayID(focused: focused), saving: actionDisplayID(requiringUserAction: true, focused: focused))
    }

    private func actionDisplayID(requiringUserAction: Bool = false, connectedIDs: Set<DisplayID>? = nil,
                                 focused: @autoclosure () -> WindowSnapshot?) -> DisplayID? {
        // The displays come first, then the focused window.
        let connected = connectedIDs ?? system.connectedDisplayIDs()
        if let remembered = userActionDisplayID, !connected.contains(remembered) { userActionDisplayID = nil }
        if let focused = focused(), connected.contains(focused.displayID),
           !requiringUserAction || (focused.isEligible && rule(for: focused).allowsDirectPlacement) {
            return focused.displayID
        }
        // Only one display leaves no doubt.
        if requiringUserAction { return userActionDisplayID.flatMap { connected.contains($0) ? $0 : nil } ?? (connected.count == 1 ? connected.first : nil) }
        return activeDisplayID
    }

    /// Only managed focus observations and explicit BetterTile actions grant session provenance.
    /// Initialization, topology refresh and reconciliation must never call this method.
    private func rememberUserActionDisplay(_ id: DisplayID, connectedIDs: Set<DisplayID>? = nil) {
        guard (connectedIDs ?? system.connectedDisplayIDs()).contains(id) else { return }
        userActionDisplayID = id
        activeDisplayID = id
    }
    /// Ending Focus mode is still bringing the covered windows back. Repair
    /// runs after that restore, so it never lays the desktop out without
    /// them. A newer action that cancels the restore also wins over Repair.
    private func repairsAfterFocusRestore(on displayID: DisplayID?, _ repair: @escaping @MainActor () -> Void) -> Bool {
        guard let displayID, let pending = focusRestores[displayID]?.task else { return false }
        Task { @MainActor [weak self] in
            await pending.value
            guard let self, !self.isShutDown, !pending.isCancelled else { return }
            repair()
        }
        return true
    }
    /// The tab the user last selected. Activating its application can make
    /// that application's previous main window key instead; for a short
    /// time such a focus change is corrected rather than treated as a
    /// selection.
    private struct IntendedTabFocus {
        let windowID: WindowID
        let until: BetterTileClock.Instant
        var pick: WorkspaceVisitCheck.TabSelection?
        var confirmed = false
        var correctionSent = false
    }
    private var tabbedIntendedFocus: IntendedTabFocus?
    static let unconfirmedPickerFocus = "Couldn’t confirm keyboard focus. Select the window before typing."
    private static let unconfirmedFocusTitle = "Couldn’t confirm keyboard focus"
    /// The window that the focus warning names, and the window that macOS
    /// reported then. The warning ends when focus moves away from that state.
    private var focusWarning: (window: WindowID, reported: WindowID?)?
    @ObservationIgnored private var focusWarningTask: Task<Void, Never>?
    /// Tabbed reads a window-edge resize only after the user lets go, so it
    /// never fights the drag. Tests replace this.
    var primaryButtonIsPressed: () -> Bool = { NSEvent.pressedMouseButtons & 1 == 1 }
    /// How long a repeated half shortcut keeps cycling sizes. Tests replace this.
    var shortcutCycleInterval: TimeInterval {
        get { coordinator.shortcutCycleInterval }
        set { coordinator.shortcutCycleInterval = newValue }
    }
    private var tabbedResizeReleaseTask: Task<Void, Never>?

    private var watchdogTimer: Timer?
    private struct ApplicationRecovery {
        var attempts = 0
        var notBefore: TimeInterval = 0
    }
    private var applicationRecoveries: [Int32: ApplicationRecovery] = [:]
    var applicationRecoveryUptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var applicationRecoveryClock: BetterTileClock = .live
    private(set) var applicationRecoveryTask: Task<Void, Never>?
    private(set) var applicationRecoveryDeadline: TimeInterval?
    // A readable returning window still needs a successful current reconciliation.
    private var applicationRecoveryPendingWindows: [WindowID: Int32] = [:]
    private var applicationRecoveryGeneration: Int?
    private var applicationRecoveryFallbackMatches: [DesktopSessionID: Bool] = [:]
    private var applicationRecoveryProbePIDs: Set<Int32>?
    private var applicationRecoveryFrameEventPIDs: [WindowID: Int32] = [:]
    private enum RecoveryFrameResult {
        case handled
        case mutation(BentoProposalCommitResult)
        case deferred

        var isHandled: Bool {
            switch self {
            case .handled, .mutation(.committed): true
            case .mutation(.rejected), .mutation(.stale), .mutation(.degraded), .deferred: false
            }
        }
    }
    private var permissionPollTask: Task<Void, Never>?
    private var notificationTokens: [NSObjectProtocol] = []
    private var notificationCenters: [NotificationCenter] = []
    private var lastVisibleSignature = ""
    private var lastDisplayWorkAreaSignature = ""
    private var pendingWindowEvents = WindowEventBuffer()
    /// Set when focus lands in a Bento layout. Later focus elsewhere does not
    /// clear it; only the event pass that runs the peer check does.
    private var pendingBentoFocusCheck = false
    /// Windows a destroyed event has accounted for. Direct evidence, so their
    /// panes are released without waiting for absence to be corroborated.
    private var confirmedGoneWindowIDs: Set<WindowID> = []
    /// Minimized panes are direct absences too, but retain a local reinsertion
    /// anchor when the membership transition commits.
    private var confirmedMinimizedWindowIDs: Set<WindowID> = []
    /// The application of each window that a sweep observed, kept while a
    /// layout still holds the window. A window of a held application is then
    /// recognised when the inventory skips it.
    private var observedProcessIdentifiers: [WindowID: Int32] = [:]
    /// Missing Adaptive panes that the last ambient reducer pass kept only
    /// because the window server showed them on screen on this desktop, by
    /// session. The reducer then keeps no absence tally for them, so the
    /// watchdog compares this with fresh evidence: a pane that loses its
    /// protection needs another reconciliation even if the visible windows
    /// did not change.
    private var onScreenProtectedPanes: [DesktopSessionID: Set<WindowID>] = [:]
    private var actionVerificationTask: Task<Void, Never>?
    private var pendingRestoredWindowDeadlines: [WindowID: Date] = [:]
    private struct PendingWindowArrival {
        let processIdentifier: Int32
        let windowID: WindowID?
        let observedIDs: Set<WindowID>
        let deadline: Date
        var hasMultipleUnknownCreations = false
        /// Names the element the creation callback delivered, until a targeted read decides it.
        var creationToken: UInt64?
    }
    private var pendingWindowArrivals: [PendingWindowArrival] = []
    /// Set while a window read from its own element is placed, so Tabbed starts its placement in the same turn.
    private var placesCreatedWindowsInThisTurn = false
    /// Keeps arrival elapsed time independent of main-actor scheduling in tests.
    var windowArrivalNow: () -> Date = { Date() }
    private(set) var windowEventTask: Task<Void, Never>?
    private var windowEventTaskIncludesTopology = false
    private var windowEventTaskIsImmediate = false
    private var windowEventRetryBackoff = WindowEventRetryBackoff()
    /// Scheduling seam for fake-system latency tests.
    var windowEventSleep: (Duration) async throws -> Void = { try await BetterTileClock.live.sleep(for: $0) }
    private(set) var settlementTasks: [DisplayID: Task<Void, Never>] = [:]
    private var settlementTaskGenerations: [DisplayID: UInt64] = [:]
    private var spaceStabilizationTask: Task<Void, Never>?
    var displayRefreshDebouncer = DisplayRefreshDebouncer()
    private var spaceStabilizationGeneration = 0
    private(set) var isStabilizingSpace = false
    /// A held drag carried a window from another desktop. The gesture end
    /// records one topology change, so the event pass after the gesture
    /// admits the window on the then-current desktop. It is set when the
    /// drag is suspended, not by a refresh, because a failed or incomplete
    /// stabilization observation can skip that refresh.
    private var heldCarriedWindowArrival = false
    /// Floating membership that a carried window has in a Tabbed session
    /// only for its drag. The value is the owner: the drag's transaction,
    /// then the placement task that its drop starts. When the owner ends
    /// without publishing the window's membership, the float is removed
    /// from that stored session, whether it is active or not.
    private var provisionalTabbedFloats: [ProvisionalTabbedFloat: UUID] = [:]
    private var nativeFullscreenDisplayIDs: Set<DisplayID> = []
    private var suppressSpaceFrameEventsUntil: BetterTileClock.Instant?
    private var activeBentoDrag: ActiveBentoDrag?
    private var bentoDragEventBuffer = WindowEventBuffer()
    private(set) var paneGapRelayoutTask: Task<Void, Never>?
    private var paneGapRelayoutPending = false
    private var paneGapBeforeRelayout: Double?
    /// Keep ordinary event sweeps on the last published gap until the coalesced pass.
    var paneGapForLayout: Double { paneGapBeforeRelayout ?? configuration.bentoInnerGap }
    var paneGapRelayoutSleep: (Duration) async throws -> Void = { try await BetterTileClock.live.sleep(for: $0) }
    private var configurationSaveTask: Task<Void, Never>?
    private var configurationNeedsSave = false
    private(set) var isShortcutCaptureActive = false
    @ObservationIgnored weak var workspaceRuntime: WorkspaceRuntime?
    @ObservationIgnored weak var pendingWorkspaceVisit: WorkspaceVisitCheck?
    @ObservationIgnored private weak var pendingDesktopArrival: WorkspaceVisitCheck?
    @ObservationIgnored var workspaceInterrupted: ((Bool) -> Void)?
    @ObservationIgnored var workspaceGeometryChanged: ((WindowID) -> Void)?
    @ObservationIgnored var workspaceResumed: (() -> Void)?
    @ObservationIgnored var workspaceShortcutChanged: (() -> Void)?
    @ObservationIgnored private var workspaceRevision: UInt64 = 0
    @ObservationIgnored private var windowRecency: [WindowID] = []
    private var isShutDown = false
    private var displayChangeHold = DisplayChangeHold()
    private var displayChangeHoldTask: Task<Void, Never>?
    private var displayChangeExpectedWindows: Set<WindowID>?
    /// Minimize evidence recorded while the session was active. Evidence from
    /// sleep or lock can be stale, so the wake readiness wait ignores it.
    private var displayChangeActiveMinimizedWindows: Set<WindowID> = []
    private var displayChangeDeferredMinimizedWindows: Set<WindowID> = []
    /// The arrangement when the last hold settled. A screen-parameter
    /// notification that leaves it unchanged starts no hold.
    private var settledDisplayArrangement: DisplayArrangement?
    /// The arrangement at the latest event that started or extended this hold.
    private var heldDisplayArrangement: DisplayArrangement?
    /// The arrangement when the first pending reconfiguration's begin was handled.
    private var reconfigurationStartArrangement: DisplayArrangement?
    /// True when an end callback of the pending reconfigurations reported that a
    /// display was added, removed, enabled, disabled, mirrored or unmirrored.
    private var reconfigurationReportedDisplayChange = false
    /// True when this hold has a cause other than reconfigurations that end
    /// without changing the arrangement, such as sleep, lock or a real change.
    private var displayHoldHasOtherCause = false
    private var displayChangeTimeOrigin: ContinuousClock.Instant?
    private var displayChangeUserOverrides: Set<DisplayID> = []
    var isHoldingDisplayChange: Bool { displayChangeHold.isHolding }

    let clock: BetterTileClock

    init(
        store: ConfigurationStore = .defaultStore(),
        system suppliedSystem: (any BetterTileWindowSystem)? = nil,
        startRuntime: Bool = true,
        presentsTabbedChrome: Bool? = nil,
        displayTriggerStore: DisplayTriggerStore? = nil,
        savedLayoutFiles: SavedLayoutFiles? = nil,
        appGroupsStore: AppGroupsStore? = nil,
        motionDefaults: UserDefaults? = nil,
        featureDefaults: UserDefaults? = nil,
        savedLayoutWatcher: (any SavedLayoutWatching)? = nil,
        shortcutMonitor: GlobalShortcutMonitor? = nil,
        gestureEvents: SharedGestureEventMonitor? = nil,
        clock: BetterTileClock = .live,
        uptime: (@MainActor () -> TimeInterval)? = nil,
        prepareWorkspaces: @MainActor (BetterTileModel) -> Void = { _ in },
        layoutWheelFactory: (BetterTileConfiguration) -> LayoutWheelController = { LayoutWheelController(configuration: $0) }
    ) {
        self.store = store
        windowPreviews = startRuntime && suppliedSystem == nil ? .live() : .init()
        self.clock = clock
        settingsForeground = SettingsForeground(clock: clock)
        applicationRecoveryUptime = { uptime?() ?? ProcessInfo.processInfo.systemUptime }
        applicationRecoveryClock = clock
        displayRefreshDebouncer = DisplayRefreshDebouncer(clock: clock)
        windowEventSleep = { try await clock.sleep(for: $0) }
        paneGapRelayoutSleep = { try await clock.sleep(for: $0) }
        let arrivalOrigin = clock.now
        let arrivalDate = Date()
        windowArrivalNow = {
            let elapsed = arrivalOrigin.duration(to: clock.now).components
            return arrivalDate.addingTimeInterval(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
        }
        if startRuntime { savedLayoutInputCheckpoint = { await SavedLayoutInputTurn(clock: clock).wait() } }
        runsActionRegistration = startRuntime || shortcutMonitor != nil
        watchesSavedLayouts = startRuntime || savedLayoutWatcher != nil
        let switches = featureDefaults ?? (startRuntime && suppliedSystem == nil ? .standard : nil)
        self.featureDefaults = switches
        savedLayoutActions = .init(files: savedLayoutFiles ?? (startRuntime ? .standard
            : .init(directory: store.fileURL.deletingLastPathComponent().appendingPathComponent("Saved Layouts"))),
            watcher: savedLayoutWatcher ?? SavedLayoutFileWatcher(),
            isEnabled: switches?.object(forKey: Self.savedLayoutsKey) == nil || switches?.bool(forKey: Self.savedLayoutsKey) == true)
        self.appGroupsStore = appGroupsStore ?? (startRuntime
            ? AppGroupsStore(directory: savedLayoutActions.files.directory.deletingLastPathComponent())
            : AppGroupsStore(directory: savedLayoutActions.files.directory.deletingLastPathComponent(), catalog: { [] }, defaultBrowserURL: { nil }))
        self.displayTriggerStore = displayTriggerStore ?? (startRuntime ? .standard()
            : DisplayTriggerStore(url: store.fileURL.deletingLastPathComponent().appendingPathComponent("Display Triggers.json")))
        self.presentsTabbedChrome = presentsTabbedChrome ?? startRuntime
        var loaded = BetterTileConfiguration()
        var loadState = (try? FileManager.default.attributesOfItem(atPath: store.fileURL.path)) == nil
            ? CommandSettingsStore.Configuration.missing : .loaded
        do {
            loaded = try store.load()
            configurationLoadError = nil
        } catch {
            configurationLoadError = error
            loadState = .unreadable
        }
        var mirrorNeedsSave = false
        commandSettings = CommandSettingsStore(
            url: store.fileURL.deletingLastPathComponent().appendingPathComponent("Command Settings.json"),
            configuration: &loaded, state: loadState, needsSave: &mirrorNeedsSave)
        let windowSystem: any BetterTileWindowSystem = suppliedSystem ?? AccessibilityWindowSystem()
        configuration = loaded
        let consent = motionDefaults ?? (startRuntime && suppliedSystem == nil ? .standard : nil)
        self.motionDefaults = consent
        approvedGlide = loaded.windowMotion == .spring && Self.hasGlideApproval(in: consent)
        windowSystem.enhancedUserInterfacePolicy = loaded.enhancedUserInterfacePolicy
        windowSystem.leavesSpaceForDock = loaded.leavesSpaceForDock
        system = windowSystem
        coordinator = WindowCoordinator(system: windowSystem, clock: clock)
        shortcuts = shortcutMonitor ?? GlobalShortcutMonitor { _ in }
        dragSnap = DragSnapController(coordinator: coordinator, configuration: loaded, clock: clock)
        titleBarDoubleClick = TitleBarDoubleClickController(
            coordinator: coordinator,
            isEnabled: loaded.doubleClickTitleBarToMaximize
        )
        titleBarDoubleClick.applicationRules = loaded.applicationRules
        linkedResize = LinkedResizeController(coordinator: coordinator, configuration: loaded)
        layoutWheel = layoutWheelFactory(loaded)
        sharedGestureEvents = gestureEvents ?? SharedGestureEventMonitor()
        dividerResize = DividerOverlayController(coordinator: coordinator, configuration: loaded)
        layoutWheel.suspend()

        shortcuts.isEnabled = runsActionRegistration && loaded.keyboardShortcutsEnabled
        shortcuts.setHandler { [weak self] action in
            // The wheel and this shortcut share held modifiers. Running the
            // shortcut means the user was never opening a wheel.
            self?.layoutWheel.cancel(reason: .shortcut)
            self?.perform(action)
        }
        if loaded.windowMotion == .instant && configurationLoadError == nil {
            consent?.removeObject(forKey: Self.glideApprovalKey)
        }
        let windowMotionRouter = WindowMotionRouter(mode: { [weak self] in self?.effectiveWindowMotion ?? .instant })
        if let accessibility = windowSystem as? AccessibilityWindowSystem {
            let spring = SpringMotionEngine()
            spring.connect(to: accessibility, allowsScene: { [weak self] in self?.effectiveWindowMotion == .spring })
            windowMotionRouter.spring = spring
        }
        self.windowMotionRouter = windowMotionRouter
        coordinator.motion = windowMotionRouter
        coordinator.willPlaceWindows = { [weak self] placements in
            self?.settingsForeground.willPlace(placements)
            self?.focusFrame.willPlaceWindows()
        }
        titleBarDoubleClick.isTabbedMember = { [weak self] id in self?.isTabbedMember(id) == true }
        titleBarDoubleClick.performAction = { [weak self] action, window in
            self?.perform(action, halo: .command, window: window)
        }
        dragSnap.isTabbedMember = { [weak self] id in self?.isTabbedMember(id) == true }
        dragSnap.tabbedDropZoneProvider = { [weak self] displayID, point, windowID in
            self?.tabbedOverlays[displayID]?.tabDropZone(at: point, dragging: windowID)
        }
        dragSnap.primaryButtonIsPressed = { [weak self] in self?.primaryButtonIsPressed() == true }
        linkedResize.primaryButtonIsPressed = dragSnap.primaryButtonIsPressed
        dragSnap.activeModeProvider = { [weak self] displayID in self?.activeMode(for: displayID) }
        dragSnap.bentoStateProvider = { [weak self] displayID in self?.sessionStore.session(for: displayID)?.bentoState }
        dragSnap.bentoDragBeganHandler = { [weak self] displayID, sourceID, sourceFrame in
            self?.cancelPendingFocusRestore(on: displayID)
            return self?.beginBentoDrag(displayID: displayID, sourceID: sourceID, sourceFrame: sourceFrame) ?? false
        }
        dragSnap.bentoPreviewHandler = { [weak self] displayID, sourceID, outcome in
            self?.previewBentoDrag(displayID: displayID, sourceID: sourceID, outcome: outcome)
        }
        dragSnap.bentoDragEndedHandler = { [weak self] displayID, sourceID, end in
            self?.finishBentoDrag(displayID: displayID, sourceID: sourceID, end: end)
        }
        dragSnap.gestureBeganHandler = { [weak self] in self?.stopWindowVisuals() }
        dragSnap.gestureEndedHandler = { [weak self] in
            guard let self else { return }
            // A layout drag start clears pending events; the held window
            // still needs its arrival pass.
            if self.heldCarriedWindowArrival {
                self.heldCarriedWindowArrival = false
                self.pendingWindowEvents.recordTopologyChange()
            }
            self.workspaceRuntime?.schedulePendingCapture()
            self.schedulePendingWindowEvents()
            self.focusHalo.gestureEnded()
            self.focusFrame.refresh()
        }
        dragSnap.carriedWindowSnappedHandler = { [weak self] displayID, _ in
            // The user placed a window carried from another desktop with a
            // snap area. An Adaptive desktop with no tree keeps that frame:
            // its single-window placement does not move the window again.
            guard let self, var session = self.sessionStore.session(for: displayID),
                  session.mode == .bento, session.bentoState.root == nil else { return }
            session.hasAppliedSingleWindowPlacement = true
            _ = self.sessionStore.commit(session, replacing: session.revision)
        }
        dragSnap.actionResultHandler = { [weak self] displayID, outcome in
            guard let self else { return }
            if outcome.isApplied { self.releaseDisplayChangeHoldForUserAction(on: displayID) }
            // A plain carried snap has no layout drag to retain degradation.
            // Stop its destination before the gesture's arrival pass can write.
            if case let .degraded(reason) = outcome, self.dragSnap.carriedWindowID != nil,
               let owner = self.sessionStore.session(for: displayID), owner.mode != .manual {
                self.suspendAutomaticBentoWrites(displayID: displayID, sessionID: owner.id, error: reason)
            } else {
                self.presentActionResult(succeeded: outcome.isApplied, error: outcome.failureReason, displayID: displayID)
            }
        }
        dividerResize.stackProvider = { [weak self] ids in
            (self?.system as? any WindowStackReading)?.onScreenStack(labeling: ids)
        }
        dividerResize.ownProcess = getpid()
        dividerResize.nonOccludingWindowNumbersProvider = { [weak self] in
            self?.allTabbedOverlays.reduce(into: Set<Int>()) { $0.formUnion($1.windowNumbers) } ?? []
        }
        dividerResize.bentoStateProvider = { [weak self] displayID in
            self?.sessionStore.session(for: displayID)?.bentoState
        }
        dividerResize.bentoStateChangedHandler = { [weak self] displayID, state, frames, baselineFrames in
            self?.releaseDisplayChangeHoldForUserAction(on: displayID)
            guard let self, var session = self.sessionStore.session(for: displayID) else { return }
            if session.mode == .tabbed {
                var proposal = session
                proposal.bentoState = state
                guard let tabbed = proposal.tabbedState,
                      let display = self.system.display(id: displayID),
                      let windows = try? self.observeVisibleWindows() else { return }
                self.applyTabbedState(tabbed, session: session, display: display,
                    windows: self.bentoEligible(windows.filter { $0.displayID == displayID && $0.isEligible && !$0.isFloating }),
                    focus: nil, rememberUndo: true,
                    rollbackFrames: baselineFrames.merging(session.lastObservedFrames) { _, verified in verified })
                return
            }
            session.resumeAutomaticWrites()
            session.bentoState = state
            session.forgetRememberedBentoLayouts()
            session.recordProposedFrames(frames)
            guard self.sessionStore.commit(session, replacing: session.revision) != nil else {
                self.pendingWindowEvents.recordFrameChanges(Set(frames.keys))
                self.schedulePendingWindowEvents()
                return
            }
            self.scheduleBentoSettlement(
                displayID: displayID,
                changedWindowIDs: Set(frames.keys),
                requestedFrames: frames,
                baselineFrames: baselineFrames
            )
        }
        dividerResize.bentoStateLiveHandler = { [weak self] displayID, state, bounds in
            self?.followTabbedDividerDrag(displayID: displayID, layout: state, bounds: bounds)
        }
        dividerResize.layoutChangedHandler = { [weak self] displayID, _ in
            self?.refreshDividerBoundaries()
        }
        dividerResize.rollbackFailureHandler = { [weak self] displayID, error in
            guard let self else { return }
            let message = error ?? "The divider change could not be rolled back."
            if self.activeMode(for: displayID) == .bento || self.activeMode(for: displayID) == .tabbed {
                self.suspendAutomaticBentoWrites(
                    displayID: displayID,
                    error: message
                )
            } else {
                self.statusMessage = message
                self.presentActionResult(succeeded: false, error: message, displayID: displayID)
            }
        }
        linkedResize.rollbackFailureHandler = dividerResize.rollbackFailureHandler
        linkedResize.restoredPeersHandler = { [weak self] displayID in
            guard let self, !self.isShutDown else { return }
            let message = "Linked Resize returned neighboring windows to their original positions. Check for gaps or overlaps."
            self.statusMessage = message
            self.presentActionResult(succeeded: false, error: message, displayID: displayID)
        }
        let gestureActivity: () -> Void = { [weak self] in self?.workspaceRuntime?.updateCommandPause() }
        dragSnap.gestureActivityHandler = gestureActivity
        linkedResize.gestureActivityHandler = gestureActivity
        dividerResize.gestureActivityHandler = gestureActivity
        dividerResize.gestureWillBeginHandler = { [weak self] in self?.prepareWindowGesture() }
        linkedResize.gestureWillBeginHandler = { [weak self] in
            self?.prepareWindowGesture()
            // The native edge owns the pointer. Hide stale hover targets
            // until release instead of enumerating all apps on every tick.
            self?.dividerResize.refresh(boundaries: [])
        }
        // A resize that starts during a hold is a new explicit action on its display.
        linkedResize.resizeWillBeginHandler = { [weak self] in self?.releaseDisplayChangeHoldForUserAction(on: $0) }
        dividerResize.gestureEndedHandler = { [weak self] in
            self?.focusFrame.refresh()
            self?.workspaceRuntime?.schedulePendingCapture()
            self?.schedulePendingWindowEvents()
        }
        linkedResize.isEnabledForDisplay = { [weak self] displayID in
            guard let self else { return false }
            return self.activeMode(for: displayID) == .manual && !self.dividerResize.isDragging
        }
        linkedResize.resizeEndedHandler = { [weak self] in
            guard let self, !self.isShutDown else { return }
            self.focusFrame.refresh()
            guard !self.isHoldingDisplayChange else { return }
            self.workspaceRuntime?.schedulePendingCapture()
            // A queued topology pass already refreshes the handles. Run
            // that single inventory on the next turn, after the final write.
            // Keep creation readiness, failed-read and recovery deadlines.
            if self.pendingWindowEvents.topologyChanged, self.windowEventTask == nil,
               self.pendingWindowArrivals.isEmpty, !self.defersWindowEventWork,
               self.savedLayoutApplier?.ownedDisplayID == nil,
               self.system.unresponsiveApplicationRecoveryDeadlines.isEmpty,
               self.windowEventRetryBackoff.delay == WindowEventRetryBackoff.initialDelay {
                self.schedulePendingWindowEvents(after: .zero)
            } else {
                self.refreshDividerBoundaries()
                self.schedulePendingWindowEvents()
            }
        }
        layoutWheel.captureHandler = { [weak self] pointer in self?.captureLayoutWheelTarget(pointer: pointer) }
        layoutWheel.previewHandler = { [weak self] command, target in
            guard let self else { return .unavailable(reason: "BetterTile is not available.") }
            return previewLayoutWheel(command, for: target)
        }
        // A swap that could not be stored would be gone at the next launch.
        layoutWheel.presets = { [weak self] in
            guard let self, commandSettingsProblem == nil else { return ([], UUID()) }
            return (commandSettings.settings.presets, commandSettings.settings.activePreset)
        }
        layoutWheel.onPresetChange = { [weak self] in self?.activateWheelPreset($0) }
        layoutWheel.commandName = { [weak self] in self?.commands.title($0) }
        layoutWheel.commitHandler = { [weak self] command, target in
            self?.performLayoutWheel(command, for: target)
        }
        layoutWheel.unavailableHandler = { [weak self] command, reason, target in
            // These commands place no window, so "Couldn’t apply layout" would be wrong.
            if case let .app(command) = command {
                self?.commands.refuse(command, reason, .wheel(target))
            } else {
                self?.presentLayoutWheelUnavailable(reason, displayID: target.displayID)
            }
        }
        layoutWheel.monitoringFailureHandler = { [weak self] failure in
            self?.layoutWheelMonitoringFailure = failure
        }
        layoutWheel.gestureBeganHandler = { [weak self] in self?.layoutWheelDidOpen() }
        layoutWheel.gestureEndedHandler = { [weak self] in
            guard let self, !self.isShortcutCaptureActive else { return }
            self.shortcuts.resume()
        }
        dragSnap.chooserMouseDownHandler = { [weak self] event in
            self?.receiveTabbedChooserMouseEvent(event)
            guard let self else { return }
            self.receivePaneApplicationMouseEvent(event, feed: "fallback")
            if self.appKitWindowGestureFilter.allows(event) { self.focusFrame.pointer(event) }
        }
        dragSnap.requestMouseSequenceHandler = { [weak self] event in
            self?.receivePaneApplicationMouseEvent(event, feed: "fallback")
        }
        sharedGestureEvents.eventHandler = { [weak self] event in
            guard let self else { return }
            self.receiveTabbedChooserMouseEvent(event)
            self.receivePaneApplicationMouseEvent(event, feed: "event-tap")
            guard self.appKitWindowGestureFilter.allows(event) else { return }
            self.focusFrame.pointer(event)
            // Capture the pressed edge before drag snapping reads focus and
            // inventories the desktop. Keep drag and release ordering intact.
            if event.kind == .leftMouseDown { self.linkedResize.handleSharedGestureEvent(event) }
            self.dragSnap.handleSharedGestureEvent(event)
            if event.kind != .leftMouseDown { self.linkedResize.handleSharedGestureEvent(event) }
        }
        sharedGestureEvents.fallbackHandler = { [weak self] in
            self?.setUsesSharedGestureEvents(false)
        }
        system.setWindowEventHandler { [weak self] event in self?.receiveWindowSystemEvent(event) }
        settledDisplayArrangement = system.displayArrangement()
        shortcuts.actionRegistrationChanged = { [weak self] in self?.shortcutFailures = $0 }
        shortcuts.update(bindings: loaded.shortcuts)
        configureSavedLayoutApply()
        savedLayoutActions.didChange = { [weak self] in self?.refreshSavedLayoutActions() }
        shortcuts.namedHandler = { [weak self] in self?.handleNamedShortcut($0) }
        shortcuts.namedRegistrationChanged = { [weak self] in self?.savedLayoutShortcutFailures = $0 }
        showSavedLayoutChooser = { [weak self] entries, display in
            SavedLayoutActionMenu.show(entries.map { entry in
                (entry.name, { [weak self] in self?.applySavedLayoutReportingRefusal(entry.file, display: display) })
            })
        }
        layoutWheel.savedLayoutNavigationHandler = { [weak self] command, target in
            self?.navigateSavedLayoutWheel(command, target: target)
        }
        refreshSavedLayoutActions()
        if watchesSavedLayouts { savedLayoutActions.start() }
        if startRuntime {
            dragSnap.start()
            titleBarDoubleClick.start()
            linkedResize.start()
            layoutWheel.start()
            refreshPermission(recoverWindows: false)
        } else {
            hasAccessibilityPermission = system.requestAccessibilityPermission(prompt: false)
            if hasAccessibilityPermission { accessibilityScope = system.accessibilityScope }
        }
        // Resolve saved positions before the first active session can apply
        // the app-wide mode. Shortcut and Dock observers start separately.
        prepareWorkspaces(self)
        workspaceRuntime?.resumeBindings()
        if mirrorNeedsSave { scheduleConfigurationSave() }
        if startRuntime {
            installWorkspaceTriggers()
            system.startDisplayReconfigurationMonitoring { [weak self] flags in
                self?.handleDisplayReconfiguration(flags)
            }
            refreshActiveWindows(force: true)

            Task { @MainActor [clock, weak self] in
                try? await clock.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self?.applyDockPolicy()
            }
        }
    }

    var activeLayoutMode: LayoutMode {
        guard let activeDisplayID else { return configuration.defaultLayoutMode }
        return activeMode(for: activeDisplayID) ?? configuration.defaultLayoutMode
    }

    var activeContextDescription: String {
        guard let activeDisplayID, let session = sessionStore.session(for: activeDisplayID) else {
            return "No eligible visible windows"
        }
        return "Active display · \(session.windowIDs.count) visible window\(session.windowIDs.count == 1 ? "" : "s")"
    }

    func activeMode(for displayID: DisplayID) -> LayoutMode? {
        sessionStore.session(for: displayID)?.mode
    }

    /// A workspace supplies the initial mode only. An existing session,
    /// including a Saved Layout or an explicit mode change, keeps its state.
    func startingMode(on display: DisplayID, observation: NativeDesktopObservation?) -> LayoutMode {
        guard let runtime = workspaceRuntime, let observation,
              let space = observation.currentSpace(on: display), space.rawValue > 0,
              observation.knownSpacesByDisplay[display]?.contains(space) == true,
              observation.allowsAutomaticLayout(on: display),
              let entry = runtime.bindings.entry(for: .init(displayID: display, spaceID: space))
        else { return configuration.defaultLayoutMode }
        return entry.defaultMode?.mode ?? configuration.defaultLayoutMode
    }

    /// Reuse the normal mode transition and its Tabbed exit/restore rules.
    /// Saving an override alone must leave an open arrangement intact.
    func useWorkspaceDefault(on desktop: SavedLayoutDesktop) -> Bool {
        let display = desktop.displayID
        guard workspaceAvailable, !isTabbedBusy(on: display),
              let (current, observation) = workspaceDesktop(on: display), current == desktop,
              workspaceRuntime?.bindings.entry(for: desktop) != nil else { return false }
        let mode = startingMode(on: display, observation: observation).availableMode
        if sessionStore.session(for: display)?.nativeSpaceID != desktop.spaceID {
            refreshActiveWindows(force: false)
        }
        let focused = try? system.focusedWindow()
        guard sessionStore.session(for: display)?.nativeSpaceID == desktop.spaceID,
              workspaceDesktop(on: display)?.0 == desktop else { return false }
        if activeMode(for: display) != mode {
            setMode(mode, on: display, focusedWindowID: focused?.displayID == display ? focused?.id : nil)
        }
        return true
    }

    /// Copy Diagnostics reads display geometry, modes and window counts here.
    /// The report keeps no window, app or display identity.
    func diagnosticsReport(environment: DiagnosticsReport.Environment) -> DiagnosticsReport {
        let displays = system.displays()
        var sessions: [DisplayID: LayoutSession] = [:]
        for display in displays { sessions[display.id] = sessionStore.session(for: display.id) }
        // Match the Settings row if an older Glide choice awaits approval.
        var reported = configuration
        reported.windowMotion = effectiveWindowMotion
        var environment = environment
        environment.accessibilityScope = accessibilityScope
        return DiagnosticsReport(environment: environment, displays: displays, sessions: sessions,
                                 configuration: reported, recentResults: diagnosticsResults)
    }

    func presentDiagnosticsCopyResult(copied: Bool) {
        presentActionResult(succeeded: copied,
                            feedback: copied ? .success(DiagnosticsReport.copiedMessage)
                                : .failure(title: DiagnosticsReport.copyFailedMessage, detail: nil),
                            displayID: nil)
    }

    func setActiveMode(_ mode: LayoutMode, on displayID: DisplayID) {
        let focused = try? system.focusedWindow()
        focusHalo.actionBegan(.command, windowID: focused?.id)
        setMode(mode, on: displayID, focusedWindowID: focused?.displayID == displayID ? focused?.id : nil)
    }

    func setActiveMode(_ mode: LayoutMode) {
        if let id = actionDisplayID() { releaseDisplayChangeHoldForUserAction(on: id) }
        cancelPaneApplicationRequest()
        cancelPendingFocusRestore(on: actionDisplayID())
        refreshActiveWindows(force: false)
        guard let displayID = activeDisplayID else {
            statusMessage = "No display is available."
            return
        }
        let focused = try? system.focusedWindow()
        focusHalo.actionBegan(.command, windowID: focused?.id)
        setMode(mode, on: displayID, focusedWindowID: focused?.displayID == displayID ? focused?.id : nil)
    }

    /// Opens a menu, status item or Saved Layout action for the Focus halo.
    /// The menu panel can still hold keyboard focus, so the halo waits until
    /// focus returns to the window named here. Under Off it reads nothing.
    private func beginHaloForCommand() {
        guard configuration.activeFocusHalo != .off else { return }
        let focused = try? system.focusedWindow()
        focusHalo.actionBegan(.command, windowID: focused?.id)
    }

    /// Applies the Setup Assistant's starting mode. The mode becomes the
    /// default, and each current desktop that still uses the old default
    /// switches to it. A desktop the user gave another mode keeps that mode.
    func applyStartingMode(_ mode: LayoutMode) {
        let mode = mode.availableMode
        let previous = configuration.defaultLayoutMode.availableMode
        guard mode != previous else { return }
        // Sessions must exist before they are compared with the old default.
        refreshActiveWindows(force: false)
        let displayIDs = system.displays().map(\.id).filter { display in
            if let space = sessionStore.session(for: display)?.nativeSpaceID,
               workspaceRuntime?.bindings.entry(for: .init(displayID: display, spaceID: space))?.defaultMode != nil {
                return false
            }
            return (activeMode(for: display)?.availableMode ?? previous) == previous
        }
        updateConfiguration { $0.defaultLayoutMode = mode }
        guard configuration.defaultLayoutMode == mode else { return }
        let focused = try? system.focusedWindow()
        for displayID in displayIDs {
            // Setup changes several desktops at once, so it reports none.
            setMode(mode, on: displayID,
                    focusedWindowID: focused?.displayID == displayID ? focused?.id : nil, reportsResult: false)
        }
    }

    /// Shared by the menu bar and the captured Layout Wheel desktop.
    private func setMode(_ mode: LayoutMode, on displayID: DisplayID, focusedWindowID: WindowID?,
                         reportsResult: Bool = true) {
        releaseDisplayChangeHoldForUserAction(on: displayID)
        rememberUserActionDisplay(displayID)
        cancelPaneApplicationRequest()
        cancelPendingFocusRestore(on: displayID)
        let mode = mode.availableMode
        deferredTabbedExits.removeValue(forKey: displayID)
        tabbedExitRequests[displayID] = UUID()
        sessionStore.ensure(displayID: displayID, defaultMode: configuration.defaultLayoutMode)
        sessionStore.endRestorationOpportunity(on: displayID)
        // Unreturned Focus mode peers belong to Adaptive. Another mode does
        // not tile them, so Repair there must not restore or report them.
        if mode != .bento, let sessionID = sessionStore.session(for: displayID)?.id {
            forgetUnreturnedFocusPeers(sessionID: sessionID)
        }
        if activeMode(for: displayID) == .tabbed, mode != .tabbed {
            leaveTabbed(displayID: displayID, destination: mode, focusedWindowID: focusedWindowID, reportsResult: reportsResult)
            return
        }
        if mode == .tabbed, let session = sessionStore.session(for: displayID), session.mode != .tabbed {
            tabbedEntryBaselines[session.id] = session
        }
        sessionStore.update(displayID) {
            if $0.mode != .tabbed, mode == .tabbed {
                $0.tabbedBaselineFrames = [:]
                $0.tabbedHasEntryBaseline = false
                $0.resumeAutomaticWrites()
                // Manual restores the last tab groups. Adaptive starts fresh
                // unless the user explicitly keeps its pane arrangement.
                if $0.mode == .bento {
                    if configuration.tabbedEntryPlacement == .keepAdaptivePanes,
                       $0.isBentoInitialized, $0.bentoState.root != nil {
                        $0.tabbedState = TabbedLayoutState(
                            adopting: $0.bentoState, automaticallyFloating: $0.automaticallyFloatingWindowIDs,
                            presentation: configuration.tabbedStripPresentation)
                    } else {
                        $0.tabbedState = nil
                    }
                }
            }
            $0.mode = mode
        }
        if mode == .bento {
            repairBento(displayID: displayID, focusedWindowID: focusedWindowID)
        } else if mode == .tabbed {
            refreshActiveWindows(force: true)
            // Tabbed arranges later and reports only a problem. Close the
            // action here, or its halo plays for the next unrelated result.
            focusHalo.actionFinished(succeeded: false)
        } else {
            refreshDividerBoundaries()
            if reportsResult { presentManualModeResult(on: displayID) }
        }
    }

    /// No window moves, so the pill is the only sign of the change.
    private func presentManualModeResult(on displayID: DisplayID) {
        statusMessage = nil
        presentActionResult(succeeded: true, successMessage: "\(LayoutMode.manual.title) mode on", displayID: displayID)
    }

    /// Runs a window action, whatever started it.
    /// - Parameters:
    ///   - halo: `.command` for the menu and a title-bar double click.
    ///   - window: The window that was clicked. Nil means the focused window.
    func perform(_ action: WindowAction, halo: FocusHaloReason = .keyboardShortcut, window: WindowSnapshot? = nil) {
        coordinator.withWindowMotion(.keyboardSnap) { performWindowAction(action, halo: halo, window: window) }
    }

    private func performWindowAction(_ action: WindowAction, halo: FocusHaloReason, window: WindowSnapshot?) {
        invalidateMenuPanelFocusReplay()
        focusHalo.actionBegan(halo)
        if action == .showTabBar { showTabBarReportingRefusal(on: nil); return }
        guard !isShutDown else { return }
        guard hasAccessibilityPermission || refreshPermission() else {
            statusMessage = "Accessibility permission is required. Open the Setup Assistant to grant access."
            presentActionResult(
                succeeded: false,
                error: "Accessibility permission is required.",
                displayID: window?.displayID ?? activeDisplayID
            )
            return
        }
        let focused: WindowSnapshot?
        do {
            focused = try window ?? system.focusedWindow()
        } catch {
            // A denied read must not become a tab command with an implicit target.
            statusMessage = error.localizedDescription
            presentActionResult(succeeded: false, error: statusMessage, displayID: window?.displayID ?? activeDisplayID)
            return
        }
        let originalDisplayID = window?.displayID ?? actionDisplayID(focused: focused)
        if let originalDisplayID { releaseDisplayChangeHoldForUserAction(on: originalDisplayID) }
        let restoringSession = originalDisplayID.flatMap { focusRestores[$0]?.session }
        cancelPendingFocusRestore(on: originalDisplayID)
        // The menu panel can still hold keyboard focus. Its halo waits until
        // focus returns to this window. A tab command picks its own window.
        if halo == .command, let focused, !action.isTabCommand {
            focusHalo.actionBegan(halo, windowID: focused.id)
        }
        let focusedRule = focused.map(rule(for:)) ?? .manageNormally
        if let focused, focused.isEligible, focusedRule.allowsDirectPlacement { rememberUserActionDisplay(focused.displayID) }
        if !focusedRule.allowsDirectPlacement {
            statusMessage = "BetterTile is set to ignore this app."
            presentActionResult(succeeded: false, error: statusMessage, displayID: originalDisplayID)
            return
        }
        if let focused, waitsForSpaceStabilization(focused) {
            statusMessage = Self.tabbedSpaceSwitchPending
            presentActionResult(succeeded: false, error: statusMessage, displayID: focused.displayID)
            return
        }
        if action.isTabCommand {
            if let displayID = focused?.displayID ?? originalDisplayID {
                performTabbedCommand(action, windowID: focused?.id, displayID: displayID)
            }
            return
        }
        if let focused, isTabbedMember(focused.id), !usesTabbedSnap(window: focused) {
            presentLayoutWheelUnavailable(Self.tabbedParticipationChanged, displayID: focused.displayID)
            return
        }
        if let focused, isTabbedMember(focused.id), !BentoDropPlanner.partitionActions.contains(action) {
            presentLayoutWheelUnavailable(tabbedSnapUnavailableReason(action), displayID: focused.displayID)
            return
        }
        if let focused, endBentoFocusForPartition(
            action, window: focused, restoringSession: restoringSession, cyclesShortcut: true
        ) {
            return
        }
        if let focused, let succeeded = performBentoFocusMode(action, window: focused) {
            presentActionResult(succeeded: succeeded, error: statusMessage,
                                successMessage: lastBentoFocusMessage,
                                feedback: succeeded ? nil : lastBentoFocusFeedback, displayID: focused.displayID)
            return
        }
        if action.isRestore, let focused, let outcome = planBentoPaneRestore(focused) {
            commitBentoPaneRestore(outcome)
            return
        }
        let actionPlan: WindowActionPlan
        switch focused.map({ coordinator.plan(action, for: $0.id) }) ?? .unavailable {
        case let .ready(plan):
            actionPlan = plan
        case .unavailable:
            statusMessage = "No eligible focused window."
            presentActionResult(
                succeeded: false,
                error: statusMessage,
                displayID: originalDisplayID
            )
            return
        case let .failed(reason):
            statusMessage = reason
            presentActionResult(
                succeeded: false,
                error: statusMessage,
                displayID: originalDisplayID
            )
            return
        }
        statusMessage = nil
        if let succeeded = performBentoDisplayTransfer(actionPlan) {
            presentActionResult(succeeded: succeeded && statusMessage == nil, error: statusMessage,
                                displayID: currentDisplayID(for: actionPlan.windowID) ?? originalDisplayID)
            return
        }
        if let focused, usesTabbedSnap(window: focused), BentoDropPlanner.partitionActions.contains(actionPlan.resolvedAction) {
            performTabbedSnap(actionPlan.resolvedAction, windowID: actionPlan.windowID, displayID: actionPlan.displayID)
            return
        }
        let succeeded: Bool
        if BentoDropPlanner.handlesShortcut(
            actionPlan.resolvedAction,
            in: sessionStore.session(for: actionPlan.displayID)?.mode ?? .manual,
            sourceRule: focusedRule
        ) {
            succeeded = performBentoAction(actionPlan)
        } else {
            let outcome = coordinator.perform(actionPlan)
            succeeded = outcome.isApplied
            if !succeeded { statusMessage = outcome.failureReason }
        }
        statusMessage = succeeded
            ? nil
            : statusMessage ?? "No eligible focused window."
        let resultingDisplayID = (try? system.focusedWindow())?.displayID ?? originalDisplayID
        presentActionResult(succeeded: succeeded, error: statusMessage, displayID: resultingDisplayID)
        if succeeded {
            verifyPlacementLanded(
                WindowPlacementPlan(actionPlan),
                displayID: resultingDisplayID
            )
        }
    }

    func previewLayoutWheel(
        _ command: LayoutWheelCommand,
        for target: LayoutWheelTarget
    ) -> LayoutWheelPreviewOutcome {
        if !savedLayoutsEnabled, command.needsSavedLayouts { return .unavailable(reason: Self.savedLayoutsOff) }
        switch command {
        case .savedLayouts, .moreSavedLayouts, .moreLayoutChoices: return .ready(placements: [])
        case let .savedLayout(file, _):
            guard savedLayoutActions.entries.contains(where: { $0.file == file }) else {
                return .unavailable(reason: "This Saved Layout could not be opened. Reload the library and try again.")
            }
            // Hover uses the cached library. Release checks the wheel's display and readiness again.
            return .ready(placements: [])
        case let .app(command):
            return commands.availability(command, .wheel(target)).reason.map { .unavailable(reason: $0) } ?? .ready(placements: [])
        default: break
        }
        switch planLayoutWheel(command, for: target) {
        case let .ready(.action(plan)):
            do {
                if let transfer = try planBentoDisplayTransfer(plan) {
                    return .ready(placements: transfer.destinationPlacements)
                }
            } catch {
                return .unavailable(reason: error.localizedDescription)
            }
            return .ready(placements: [Placement(windowID: plan.windowID, frame: plan.targetFrame)])
        case let .ready(.bento(proposal)):
            return .ready(placements: proposal.plan.placements)
        case let .ready(.tabbed(plan, _, _)):
            return .ready(placements: plan.placements)
        case .ready(.repairBento), .ready(.tabCommand), .ready(.desktop):
            return .ready(placements: [])
        case let .unavailable(reason, _):
            return .unavailable(reason: reason)
        }
    }

    /// Replans immediately before committing so a captured target can never
    /// silently become the currently focused window.
    func performLayoutWheel(
        _ command: LayoutWheelCommand,
        for target: LayoutWheelTarget
    ) {
        switch command {
        case let .savedLayout(file, _): applySavedLayoutReportingRefusal(file, display: target.displayID); return
        case let .app(command):
            rememberUserActionDisplay(target.displayID)
            commands.perform(command, .wheel(target))
            return
        case .savedLayouts, .moreSavedLayouts, .moreLayoutChoices: navigateSavedLayoutWheel(command, target: target); return
        default: rememberUserActionDisplay(target.displayID)
        }
        performLayoutWheel(command, for: target, cyclesShortcut: false)
    }

    private func performLayoutWheel(
        _ command: LayoutWheelCommand,
        for target: LayoutWheelTarget,
        cyclesShortcut: Bool
    ) {
        coordinator.withWindowMotion(.layoutWheel) {
            performLayoutWheelCommand(command, for: target, cyclesShortcut: cyclesShortcut)
        }
    }

    private func performLayoutWheelCommand(
        _ command: LayoutWheelCommand,
        for target: LayoutWheelTarget,
        cyclesShortcut: Bool
    ) {
        releaseDisplayChangeHoldForUserAction(on: target.displayID)
        invalidateMenuPanelFocusReplay()
        focusHalo.actionBegan(cyclesShortcut ? .keyboardShortcut : .layoutWheel, windowID: target.windowID)
        if command == .repairBento,
           repairsAfterFocusRestore(on: target.displayID, { [weak self] in
               self?.performLayoutWheel(command, for: target)
           }) { return }
        let restoringSession = focusRestores[target.displayID]?.session
        cancelPendingFocusRestore(on: target.displayID)
        var outcome = planLayoutWheel(command, for: target, cyclesShortcut: cyclesShortcut)
        if case .ready(.bento(_)) = outcome,
           case let .windowAction(action) = command,
           BentoDropPlanner.partitionActions.contains(action),
           (sessionStore.session(for: target.displayID)?.excludedFocusWindowIDs.isEmpty == false
                || restoringSession?.excludedFocusWindowIDs.isEmpty == false),
           let windowID = target.windowID,
           let window = (try? system.windowSnapshots(ids: [windowID]))?.first {
            if endBentoFocusForPartition(action, window: window, target: target, restoringSession: restoringSession) {
                return
            }
            outcome = planLayoutWheel(command, for: target, cyclesShortcut: cyclesShortcut)
        }
        switch outcome {
        case let .unavailable(reason, displayID):
            statusMessage = reason
            presentActionResult(succeeded: false, error: reason, displayID: displayID)
        case let .ready(.desktop(command)):
            switch command {
            case let .setMode(mode): setMode(mode, on: target.displayID, focusedWindowID: target.windowID)
            case let .chooseLayout(preset): handleTabbed(.preset(preset, grouping: .keepTabGroups), on: target.displayID)
            case .windowAction(.showTabBar): showTabBarReportingRefusal(on: target.displayID)
            default: break
            }
        case let .ready(.repairBento(displayID, focusedWindowID)):
            if activeMode(for: displayID) == .tabbed { handleTabbed(.repair, on: displayID) }
            else { repairBento(displayID: displayID, focusedWindowID: focusedWindowID) }
        case let .ready(.tabCommand(action, displayID)):
            performTabbedCommand(action, windowID: target.windowID, displayID: displayID)
        case let .ready(.tabbed(_, action, displayID)):
            guard let windowID = target.windowID else { return }
            performTabbedSnap(action, windowID: windowID, displayID: displayID, expectedSpaceID: target.nativeSpaceID)
        case let .ready(.action(plan)):
            if let window = (try? system.windowSnapshots(ids: [plan.windowID]))?.first,
               let succeeded = performBentoFocusMode(plan.resolvedAction, window: window) {
                presentActionResult(succeeded: succeeded, error: statusMessage,
                                    successMessage: lastBentoFocusMessage,
                                    feedback: succeeded ? nil : lastBentoFocusFeedback, displayID: window.displayID)
                return
            }
            if let succeeded = performBentoDisplayTransfer(plan) {
                presentActionResult(succeeded: succeeded && statusMessage == nil, error: statusMessage,
                                    displayID: currentDisplayID(for: plan.windowID) ?? plan.displayID)
                return
            }
            let outcome = coordinator.perform(plan)
            let displayID = currentDisplayID(for: plan.windowID) ?? plan.displayID
            finishLayoutWheelPlacement(outcome: outcome, displayID: displayID)
            if outcome.isApplied {
                verifyPlacementLanded(WindowPlacementPlan(plan), displayID: displayID)
            }
        case let .ready(.bento(proposal)):
            let succeeded = commitLayoutWheelBento(proposal)
            statusMessage = succeeded
                ? nil
                : statusMessage ?? "That Layout Wheel command could not be applied."
            presentActionResult(
                succeeded: succeeded,
                error: statusMessage,
                successMessage: command == .windowAction(.restore) ? "Layout restored" : nil,
                displayID: proposal.display.id
            )
        }
    }

    /// A shortcut and the Layout Wheel have no page that shows a refusal.
    private func showTabBarReportingRefusal(on displayID: DisplayID?) {
        showTabBar(on: displayID)
        guard let statusMessage else { return }
        presentActionResult(succeeded: false, feedback: .failure(title: "Couldn’t show the tab bar", detail: statusMessage),
                            displayID: displayID ?? actionDisplayID())
    }

    func layoutWheelDidOpen() {
        invalidateMenuPanelFocusReplay()
        shortcuts.suspend()
    }

    /// Capture once. The focused window is the target. An empty desktop under
    /// `pointer` comes first, so the user can always swap presets there. In any
    /// other place without a window to act on, the active preset decides.
    /// `pointer` is a top-left point from the wheel controller.
    func captureLayoutWheelTarget(pointer: BTPoint? = nil) -> LayoutWheelTarget? {
        guard !isShutDown, hasAccessibilityPermission else { return nil }
        do {
            let focused = try system.focusedWindow()
            var usable: LayoutWheelTarget?
            if let window = focused, window.isEligible, !tabbedExiting.contains(window.displayID),
               !waitsForSpaceStabilization(window), rule(for: window).allowsDirectPlacement,
               let display = system.display(id: window.displayID) {
                usable = layoutWheelTarget(windowID: window.id, display: display)
                guard let pointer, !display.frame.contains(pointer), !window.frame.contains(pointer) else { return usable }
            }
            guard !isStabilizingSpace else { return usable }
            let displays = system.displays()
            let pointed = pointer.flatMap { point in displays.first { $0.frame.contains(point) } }
            let desktop = pointer.flatMap { point in pointed.map { wheelDesktop($0.id, pointer: point, focused: focused) } } ?? .unknown
            let opens = switch desktop {
            case .empty: true
            case .withoutUsableWindow: wheelWorksWithoutWindow
            case .withUsableWindow, .unknown: usable == nil && wheelWorksWithoutWindow
            }
            guard opens, let display = pointed ?? displays.first(where: { $0.id == activeDisplayID }) ?? displays.first,
                  !tabbedExiting.contains(display.id) else { return usable }
            sessionStore.ensure(displayID: display.id, defaultMode: configuration.defaultLayoutMode)
            var target = layoutWheelTarget(windowID: nil, display: display)
            target.desktopIsEmpty = desktop == .empty
            return target
        } catch {
            statusMessage = error.localizedDescription
            presentActionResult(succeeded: false, error: statusMessage, displayID: activeDisplayID)
            return nil
        }
    }

    /// Whether the active preset has a command for a desktop without a
    /// window. Grouped always has the modes.
    private var wheelWorksWithoutWindow: Bool {
        let wheel = configuration.layoutWheel
        return wheel.style == .grouped || wheel.activeRings.flatMap { $0 == .inner ? wheel.innerSlots : wheel.outerSlots }.contains {
            switch $0 {
            case .setMode, .chooseLayout, .app: true
            default: false
            }
        }
    }

    private enum WheelDesktop { case empty, withoutUsableWindow, withUsableWindow, unknown }

    /// What the last look at the windows says about the desktop under the
    /// pointer. It reads no application, because the wheel waits for it.
    /// Without the desktops of macOS, or while an app does not answer, the
    /// windows that are known decide.
    private func wheelDesktop(_ display: DisplayID, pointer: BTPoint, focused: WindowSnapshot?) -> WheelDesktop {
        let observation = system.nativeDesktopObservation()
        let isComplete = observation != nil && system.unreadVisibleApplicationBundles.isEmpty
            && system.unresponsiveApplicationRecoveryDeadlines.isEmpty
        guard isComplete || !observedRuleWindows.isEmpty else { return .unknown }
        // One desktop can cover two displays, and a window can be on both.
        func isHere(_ window: WindowSnapshot) -> Bool {
            !window.isMinimized && !window.isHidden && (window.displayID == display || window.frame.contains(pointer))
        }
        let windows = (observation?.windowsOnCurrentSpaces(observedRuleWindows) ?? observedRuleWindows).filter(isHere)
        if windows.contains(where: { $0.isEligible && rule(for: $0).allowsDirectPlacement }) { return .withUsableWindow }
        // A full-screen desktop is never empty, and its window can be missing here.
        return windows.isEmpty && focused.map(isHere) != true && observation?.isFullscreenSpace(on: display) != true
            ? .empty : .withoutUsableWindow
    }

    private func layoutWheelTarget(windowID: WindowID?, display: DisplaySnapshot) -> LayoutWheelTarget {
        LayoutWheelTarget(windowID: windowID, displayID: display.id, visibleFrame: display.visibleFrame,
            desktopSessionID: sessionStore.session(for: display.id)?.id,
            nativeSpaceID: sessionStore.session(for: display.id)?.nativeSpaceID
                ?? system.refreshNativeDesktopObservation()?.currentSpace(on: display.id),
            layoutMode: sessionStore.session(for: display.id)?.mode ?? configuration.defaultLayoutMode)
    }

    private func planLayoutWheel(
        _ command: LayoutWheelCommand,
        for target: LayoutWheelTarget,
        cyclesShortcut: Bool = false
    ) -> LayoutWheelPlanOutcome {
        guard !isShutDown, !tabbedExiting.contains(target.displayID) else {
            return .unavailable(reason: "The captured desktop is no longer available.", displayID: target.displayID)
        }
        guard hasAccessibilityPermission || refreshPermission(recoverWindows: false) else {
            return .unavailable(
                reason: "Accessibility permission is required.",
                displayID: activeDisplayID
            )
        }

        var capturedWindow: WindowSnapshot?
        if let windowID = target.windowID {
            do {
                guard let window = try system.windowSnapshots(ids: [windowID]).first,
                      window.isEligible, window.displayID == target.displayID else {
                    return .unavailable(reason: "The captured window or display is no longer available.", displayID: target.displayID)
                }
                guard !waitsForSpaceStabilization(window) else {
                    return .unavailable(reason: Self.tabbedSpaceSwitchPending, displayID: target.displayID)
                }
                guard rule(for: window).allowsDirectPlacement else {
                    return .unavailable(reason: "BetterTile is set to ignore this app.", displayID: target.displayID)
                }
                capturedWindow = window
            } catch {
                return .unavailable(reason: error.localizedDescription, displayID: target.displayID)
            }
        }
        guard system.displays().contains(where: { $0.id == target.displayID && $0.visibleFrame == target.visibleFrame }),
              target.desktopSessionID == nil || sessionStore.session(for: target.displayID)?.id == target.desktopSessionID,
              target.layoutMode == nil || (sessionStore.session(for: target.displayID)?.mode ?? configuration.defaultLayoutMode) == target.layoutMode,
              target.nativeSpaceID == nil || (system.refreshNativeDesktopObservation()?.currentSpace(on: target.displayID)
                ?? sessionStore.session(for: target.displayID)?.nativeSpaceID) == target.nativeSpaceID,
              target.windowID != nil || !isStabilizingSpace
        else {
            return .unavailable(reason: "The captured desktop is no longer available.", displayID: target.displayID)
        }
        switch command {
        case .setMode where isStabilizingSpace, .chooseLayout where isStabilizingSpace:
            return .unavailable(reason: Self.tabbedSpaceSwitchPending, displayID: target.displayID)
        case .setMode: return .ready(.desktop(command))
        case .windowAction(.showTabBar):
            // It acts on the desktop's tab bar, not on the captured window.
            if let problem = showTabBarProblem(on: target.displayID) { return .unavailable(reason: problem, displayID: target.displayID) }
            return .ready(.desktop(command))
        case .chooseLayout:
            guard activeMode(for: target.displayID) == .tabbed else {
                return .unavailable(reason: "Choose Layout needs a Tabbed desktop.", displayID: target.displayID)
            }
            return .ready(.desktop(command))
        default: break
        }
        guard let window = capturedWindow, let windowID = target.windowID else {
            return .unavailable(reason: target.noWindowReason, displayID: target.displayID)
        }
        let sourceRule = rule(for: window)
        switch command {
        case .setMode, .chooseLayout, .savedLayouts, .savedLayout, .moreSavedLayouts, .moreLayoutChoices, .app:
            return .ready(.desktop(command))
        case let .windowAction(action):
            if action.isTabCommand {
                guard activeMode(for: window.displayID) == .tabbed else {
                    return .unavailable(reason: Self.tabCommandsUnavailable, displayID: window.displayID)
                }
                return .ready(.tabCommand(action, window.displayID))
            }
            if isTabbedMember(window.id) || (usesTabbedSnap(window: window) && BentoDropPlanner.partitionActions.contains(action)) {
                guard usesTabbedSnap(window: window) else {
                    return .unavailable(reason: Self.tabbedParticipationChanged, displayID: target.displayID)
                }
                guard BentoDropPlanner.partitionActions.contains(action) else {
                    return .unavailable(reason: tabbedSnapUnavailableReason(action), displayID: window.displayID)
                }
                guard let context = tabbedSnapContext(windowID: windowID, displayID: target.displayID),
                      let plan = TabbedSnapPlanner.plan(sourceWindowID: windowID, action: action, scope: .pane,
                          state: context.state, windows: context.windows, in: context.display.visibleFrame)
                else { return .unavailable(reason: Self.tabbedSnapFailure, displayID: target.displayID) }
                return .ready(.tabbed(plan, action, target.displayID))
            }
            if action.isRestore, let outcome = planBentoPaneRestore(window) { return outcome }
            let actionPlan: WindowActionPlan
            let planned = cyclesShortcut
                ? coordinator.plan(action, for: windowID)
                : coordinator.planExact(action, for: windowID)
            switch planned {
            case let .ready(plan): actionPlan = plan
            case .unavailable:
                return .unavailable(
                    reason: "The captured window is no longer available.",
                    displayID: window.displayID
                )
            case let .failed(reason):
                return .unavailable(reason: reason, displayID: window.displayID)
            }
            let usesBento = BentoDropPlanner.handlesShortcut(
                actionPlan.resolvedAction,
                in: activeMode(for: actionPlan.displayID) ?? .manual,
                sourceRule: sourceRule
            )
            guard usesBento else { return .ready(.action(actionPlan)) }
            guard let proposal = layoutWheelBentoProposal(
                intent: .snap(action: actionPlan.resolvedAction, frame: actionPlan.targetFrame),
                sourceWindowID: windowID,
                displayID: actionPlan.displayID
            ) else {
                return .unavailable(
                    reason: "That Layout Wheel command cannot satisfy the Adaptive windows' minimum sizes.",
                    displayID: actionPlan.displayID
                )
            }
            return .ready(.bento(proposal))

        case .customZone:
            return .unavailable(
                reason: "Custom Zones are no longer available.",
                displayID: window.displayID
            )

        case .repairBento:
            // Same command as the menu and shortcut: it repairs Adaptive and
            // Tabbed, and in Manual places one window or arranges several.
            return .ready(.repairBento(
                displayID: window.displayID,
                focusedWindowID: windowID
            ))
        }
    }

    private func presentLayoutWheelUnavailable(_ reason: String, displayID: DisplayID) {
        statusMessage = reason
        presentActionResult(succeeded: false, error: reason, displayID: displayID)
    }

    private func layoutWheelBentoProposal(
        intent: BentoDropIntent,
        sourceWindowID: WindowID,
        displayID: DisplayID
    ) -> BentoCommandProposal? {
        guard var session = sessionStore.session(for: displayID),
              session.mode == .bento,
              let display = system.display(id: displayID),
              let windows = try? observeVisibleWindows()
        else { return nil }
        let nativeObservation = system.nativeDesktopObservation()
        let eligible = bentoEligible(windows.filter { $0.isEligible && !$0.isFloating })
        let displayWindows = eligible.filter { $0.displayID == displayID }
        guard displayWindows.contains(where: { $0.id == sourceWindowID }) else { return nil }
        let baselineFrames = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.frame) })
        let constraints = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.constraints) })
        reconcileBentoSession(&session, windows: displayWindows, display: display,
                              eligible: eligible, observation: nativeObservation)
        guard let plan = BentoDropPlanner().plan(
            intent: intent,
            sourceWindowID: sourceWindowID,
            state: session.bentoState,
            baselineFrames: baselineFrames,
            constraints: constraints,
            contextWindowIDs: Set(displayWindows.map(\.id)),
            in: display.visibleFrame
        ) else { return nil }
        if case let .snap(action, _) = intent, BentoDropPlanner.partitionActions.contains(action) {
            session.endFollowing()
        }
        return BentoCommandProposal(
            sourceWindowID: sourceWindowID,
            session: session,
            plan: plan,
            display: display,
            windows: windows,
            displayWindows: displayWindows,
            baselineFrames: baselineFrames
        )
    }

    private func commitLayoutWheelBento(_ proposal: BentoCommandProposal) -> Bool {
        var session = proposal.session
        if session.automaticWritesSuspended {
            session.resumeAutomaticWrites()
            guard let resumed = sessionStore.commit(session, replacing: session.revision) else {
                statusMessage = "The Adaptive session changed before the Layout Wheel command could begin. Try again."
                return false
            }
            session = resumed
        }

        let requestedFrames = Dictionary(
            uniqueKeysWithValues: proposal.plan.placements.map { ($0.windowID, $0.frame) }
        )
        // Focus mode and Restore keep the previous tree, so its remembered
        // layouts stay.
        if !proposal.plan.isFocusDrop, session.bentoState != proposal.plan.state { session.forgetRememberedBentoLayouts() }
        session.bentoState = proposal.plan.state
        session.isBentoInitialized = true
        session.windowIDs = Set(proposal.displayWindows.map(\.id))
        session.recordProposedFrames(requestedFrames)
        session.lastWorkArea = proposal.display.visibleFrame

        if proposal.plan.isFocusDrop {
            guard let placement = proposal.plan.placements.first,
                  let sourceFrame = proposal.baselineFrames[proposal.sourceWindowID]
            else {
                statusMessage = "That Layout Wheel command could not form a valid Adaptive placement."
                return false
            }
            let outcome = coordinator.applyFocusDrop(
                placement: placement,
                minimizing: proposal.plan.minimizedWindowIDs,
                sourceBaselineFrame: sourceFrame
            )
            guard outcome.isApplied else {
                statusMessage = outcome.failureReason ?? "That Layout Wheel command could not be applied."
                if case let .degraded(reason) = outcome {
                    suspendAutomaticBentoWrites(
                        displayID: proposal.display.id,
                        sessionID: session.id,
                        error: reason,
                        surfaceFailure: false
                    )
                }
                return false
            }
            session.excludedFocusWindowIDs.formUnion(proposal.plan.excludedWindowIDs)
            session.excludedFocusWindowIDs.remove(proposal.sourceWindowID)
            guard sessionStore.commit(session, replacing: session.revision) != nil else {
                statusMessage = "The Adaptive layout changed while the Layout Wheel command was finishing. Try again."
                pendingWindowEvents.recordTopologyChange()
                schedulePendingWindowEvents()
                return false
            }
            refreshDividerBoundaries(windows: proposal.windows)
            return true
        }

        let commitResult = commitBentoProposal(
            proposal.plan.placements,
            session: &session,
            display: proposal.display,
            recordHistory: true,
            surfaceFailure: false
        )
        guard commitResult.result == .committed else {
            if commitResult.result.needsRepair {
                suspendAutomaticBentoWrites(
                    displayID: proposal.display.id,
                    sessionID: session.id,
                    error: commitResult.failureReason
                        ?? "The Layout Wheel command could not be rolled back.",
                    surfaceFailure: false
                )
            }
            return false
        }

        let changedWindowIDs = Set(proposal.plan.placements.compactMap { placement -> WindowID? in
            guard let baseline = proposal.baselineFrames[placement.windowID],
                  !baseline.approximatelyEquals(placement.frame, tolerance: 0.01)
            else { return nil }
            return placement.windowID
        })
        if !changedWindowIDs.isEmpty {
            scheduleBentoSettlement(
                displayID: proposal.display.id,
                changedWindowIDs: changedWindowIDs,
                requestedFrames: requestedFrames,
                baselineFrames: proposal.baselineFrames
            )
        }
        refreshDividerBoundaries(windows: proposal.windows)
        return true
    }

    private func finishLayoutWheelPlacement(
        outcome: WindowMutationOutcome,
        displayID: DisplayID?
    ) {
        statusMessage = outcome.isApplied
            ? nil
            : outcome.failureReason ?? "That Layout Wheel command could not be applied."
        presentActionResult(succeeded: outcome.isApplied, error: statusMessage, displayID: displayID)
    }

    private func currentDisplayID(for windowID: WindowID) -> DisplayID? {
        try? system.windowSnapshots(ids: [windowID]).first?.displayID
    }

    /// Corrects the reported outcome if the window never actually reached the
    /// frame it was asked for. Deliberately after the fact: an application is
    /// free to apply an Accessibility geometry change on its own run loop, so a
    /// report made at write time cannot tell a refusal from a delay.
    private func verifyPlacementLanded(_ plan: WindowPlacementPlan, displayID: DisplayID?) {
        // Read now, not inside the task: a Bento reflow can land before the
        // task body begins, and a generation read there would not see it.
        let generation = coordinator.mutationGeneration(for: plan.windowID)
        actionVerificationTask?.cancel()
        actionVerificationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let verdict = await self.coordinator.verifyPlacement(plan, since: generation)
            guard !Task.isCancelled, verdict == .failed else { return }
            self.statusMessage = "The window did not move where it was asked to."
            Self.bentoLog.notice("window did not reach its requested placement")
            self.presentActionResult(succeeded: false, error: self.statusMessage, displayID: displayID)
        }
    }

    /// Plans copies of both sessions so preview and commit use the same panes.
    private func planBentoDisplayTransfer(_ actionPlan: WindowActionPlan) throws -> BentoDisplayTransferProposal? {
        guard actionPlan.resolvedAction.isDisplayTransfer,
              var source = sessionStore.session(for: actionPlan.displayID), source.mode != .tabbed,
              let sourceDisplay = system.display(id: source.displayID),
              let destinationDisplay = system.displays().first(where: {
                  $0.id != source.displayID && PlacementBounds.isContained(actionPlan.targetFrame, in: $0.visibleFrame)
              }),
              var destination = sessionStore.session(for: destinationDisplay.id), destination.mode != .tabbed,
              source.mode == .bento || destination.mode == .bento,
              system.nativeDesktopObservation()?.allowsAutomaticLayout(on: destinationDisplay.id) != false
        else { return nil }
        let windows = try observeVisibleWindows()
        let nativeObservation = system.nativeDesktopObservation()
        let eligible = bentoEligible(windows.filter { $0.isEligible && !$0.isFloating })
        guard var moved = eligible.first(where: { $0.id == actionPlan.windowID && $0.displayID == source.displayID })
        else { return nil }
        guard !waitsForSpaceStabilization(moved) else {
            throw WindowSystemError.operationFailed(Self.tabbedSpaceSwitchPending)
        }
        source.resumeAutomaticWrites()
        destination.resumeAutomaticWrites()
        let sourceWindows = eligible.filter { $0.displayID == source.displayID && $0.id != moved.id }
        var destinationWindows = eligible.filter { $0.displayID == destination.displayID }
        if source.mode == .bento {
            reconcileBentoSession(&source, windows: sourceWindows, display: sourceDisplay,
                                  eligible: eligible, observation: nativeObservation, confirmedGone: [moved.id])
        }
        if destination.mode == .bento {
            reconcileBentoSession(&destination, windows: destinationWindows, display: destinationDisplay,
                                  eligible: eligible, observation: nativeObservation)
        }
        moved.displayID = destination.displayID
        moved.frame = actionPlan.targetFrame
        destinationWindows.append(moved)
        var floatingMessage: String?
        var floats = false
        if destination.mode == .bento {
            let insertion = BentoPlanner(newWindowSide: configuration.bentoNewWindowSide,
                                         balancesNewWindows: configuration.bentoBalancesNewWindows).plan(
                state: BentoRuntimeState(layout: destination.bentoState, reinsertionAnchors: destination.bentoReinsertionAnchors),
                observation: BentoObservation(bounds: destinationDisplay.visibleFrame, windows: destinationWindows,
                                              focusedWindowID: destination.focusedWindowID),
                intent: .insert(moved.id), followed: destination.followed)
            switch insertion.pill {
            case let .overflow(message):
                destination.bentoState = insertion.state.layout
                floatingMessage = message
            case .failure:
                destination.bentoState.setFloating(true, windowID: moved.id)
                floatingMessage = "Some windows are floating because their minimum sizes do not fit this display."
            default:
                destination.bentoState = insertion.state.layout
                floatingMessage = nil
            }
            floats = destination.bentoState.floatingWindowIDs.contains(moved.id)
            if floats { destination.automaticallyFloatingWindowIDs.insert(moved.id) }
            else { destination.automaticallyFloatingWindowIDs.remove(moved.id) }
        }
        var sourcePlacements = source.mode == .bento
            ? BentoLayoutEngine(state: source.bentoState).placements(for: sourceWindows, in: sourceDisplay) : []
        if source.mode == .bento, source.shouldApplySingleWindowPlacement(eligibleWindowCount: sourceWindows.count),
           let lone = sourceWindows.first {
            let frame = configuration.singleWindowPlacement.flatMap {
                StandardActionEngine().targetFrame(for: $0, window: lone, display: sourceDisplay)
            } ?? lone.frame
            sourcePlacements = [Placement(windowID: lone.id, frame: frame)]
        }
        var destinationPlacements = destination.mode == .bento
            ? BentoLayoutEngine(state: destination.bentoState).placements(for: destinationWindows, in: destinationDisplay)
            : [Placement(windowID: moved.id, frame: moved.frame)]
        if floats {
            let frame = moved.frame.clamped(to: destinationDisplay.visibleFrame, minimumSize: moved.constraints.minimumSize)
            destinationPlacements.append(Placement(windowID: moved.id, frame: frame))
        } else if destination.mode == .bento, destination.shouldApplySingleWindowPlacement(eligibleWindowCount: destinationWindows.count) {
            let frame = configuration.singleWindowPlacement.flatMap {
                StandardActionEngine().targetFrame(for: $0, window: moved, display: destinationDisplay)
            } ?? moved.frame
            destinationPlacements = [Placement(windowID: moved.id, frame: frame)]
        }
        guard bentoProposalIsContained(sourcePlacements, in: sourceDisplay),
              bentoProposalIsContained(destinationPlacements, in: destinationDisplay) else {
            throw WindowSystemError.operationFailed("That layout would have placed a window outside the screen area.")
        }
        source.windowIDs = Set(sourceWindows.map(\.id))
        source.focusedWindowID = nil
        source.lastObservedFrames = Dictionary(uniqueKeysWithValues: sourceWindows.map { ($0.id, $0.frame) })
        destination.windowIDs = Set(destinationWindows.map(\.id))
        destination.focusedWindowID = moved.id
        if destination.mode == .bento, !destination.bentoInsertionOrder.contains(moved.id) { destination.bentoInsertionOrder.append(moved.id) }
        for (display, proposed, frames) in [(sourceDisplay, source, sourcePlacements),
                                           (destinationDisplay, destination, destinationPlacements)] {
            var session = proposed
            if session.mode == .bento {
                session.isBentoInitialized = true
                session.forgetRememberedBentoLayouts()
            }
            session.recordProposedFrames(Dictionary(uniqueKeysWithValues: frames.map { ($0.windowID, $0.frame) }))
            session.lastWorkArea = display.visibleFrame
            if display.id == source.displayID { source = session } else { destination = session }
        }
        return BentoDisplayTransferProposal(source: source, destination: destination,
            sourceDisplay: sourceDisplay, destinationDisplay: destinationDisplay,
            sourcePlacements: sourcePlacements, destinationPlacements: destinationPlacements,
            windows: windows, floats: floats, floatingMessage: floatingMessage)
    }

    /// The shortcut owns both layouts; AX callbacks must not discover the move
    /// after a normalized single-window frame has already covered a neighbour.
    private func performBentoDisplayTransfer(_ actionPlan: WindowActionPlan) -> Bool? {
        do {
            let generation = spaceStabilizationGeneration
            let nativeObservation = system.nativeDesktopObservation()
            guard let proposal = try planBentoDisplayTransfer(actionPlan) else { return nil }
            let source = proposal.source, destination = proposal.destination
            let sourceDisplay = proposal.sourceDisplay, destinationDisplay = proposal.destinationDisplay
            let sourcePlacements = proposal.sourcePlacements, destinationPlacements = proposal.destinationPlacements
            let placements = sourcePlacements + destinationPlacements
            let isTransferCurrent = { @MainActor in
                let observation = self.system.refreshNativeDesktopObservation()
                let displays = self.system.displays()
                return !self.isShutDown && self.hasAccessibilityPermission && !self.isStabilizingSpace
                    && self.spaceStabilizationGeneration == generation
                    && (observation == nil) == (nativeObservation == nil)
                    && [source, destination].allSatisfy { session in
                        self.sessionStore.isCurrent(session.id, revision: session.revision, on: session.displayID)
                            && observation?.allowsAutomaticLayout(on: session.displayID) != false
                            && observation?.currentSpace(on: session.displayID) == nativeObservation?.currentSpace(on: session.displayID)
                            && (session.nativeSpaceID == nil || observation?.currentSpace(on: session.displayID) == session.nativeSpaceID)
                    }
                    && [sourceDisplay, destinationDisplay].allSatisfy { planned in
                        displays.contains { $0.id == planned.id && $0.visibleFrame == planned.visibleFrame }
                    }
            }
            guard isTransferCurrent() else {
                statusMessage = "The Adaptive layout changed before this update could finish. Try again."
                return false
            }
            var transaction: WindowFrameTransaction
            switch coordinator.beginTransaction(windowIDs: Set(placements.map(\.windowID))) {
            case let .failed(reason): statusMessage = reason; return false
            case let .started(started): transaction = started
            }
            let outcome = coordinator.commit(transaction: &transaction, placements: placements, recordHistory: false,
                destination: DropDestination(displayID: destinationDisplay.id, sourceWindowID: actionPlan.windowID),
                isDisplayTransfer: true, revalidateBeforeEachWrite: true, validating: isTransferCurrent)
            guard outcome.isApplied else {
                statusMessage = outcome.failureReason
                if case let .degraded(reason) = outcome {
                    suspendDisplayTransferOwners(source, destination, error: reason)
                }
                return false
            }
            // Stage both compare-and-swap replacements before publishing either.
            var updatedStore = sessionStore
            guard updatedStore.commit(source, replacing: source.revision) != nil,
                  updatedStore.commit(destination, replacing: destination.revision) != nil else {
                let rollback = coordinator.restoreBaseline(of: transaction)
                statusMessage = "The Adaptive layout changed while macOS was applying it. Try again."
                if case let .degraded(reason) = rollback {
                    suspendDisplayTransferOwners(source, destination, error: reason)
                }
                return false
            }
            sessionStore = updatedStore
            coordinator.recordHistory(of: transaction)
            rememberUserActionDisplay(destination.displayID)
            var transferOwners = Dictionary(uniqueKeysWithValues: [source, destination].compactMap { owner in
                sessionStore.session(for: owner.displayID).map { (owner.displayID, $0) }
            })
            // Only a successful commit from these settlement tasks advances an
            // expected revision. A user action or unrelated sweep still invalidates it.
            let didSettleTransferOwner = { @MainActor (settled: LayoutSession) in
                guard let owner = transferOwners[settled.displayID], owner.id == settled.id,
                      owner.mode == settled.mode, owner.nativeSpaceID == settled.nativeSpaceID else { return }
                transferOwners[settled.displayID] = settled
            }
            let transferIsCurrent = { @MainActor [weak self] in
                guard let self else { return false }
                let observation = self.system.refreshNativeDesktopObservation()
                return transferOwners.values.allSatisfy { owner in
                    self.sessionStore.isCurrent(owner.id, revision: owner.revision, on: owner.displayID)
                        && self.sessionStore.session(for: owner.displayID)?.mode == owner.mode
                        && observation?.allowsAutomaticLayout(on: owner.displayID) != false
                        && observation?.currentSpace(on: owner.displayID) == nativeObservation?.currentSpace(on: owner.displayID)
                } && (observation == nil) == (nativeObservation == nil)
                    && [sourceDisplay, destinationDisplay].allSatisfy { planned in
                        self.system.displays().contains { $0.id == planned.id && $0.visibleFrame == planned.visibleFrame }
                    }
            }
            let didDegradeTransfer: @MainActor (String) -> Void = { [weak self] reason in
                self?.suspendDisplayTransferOwners(source, destination, error: reason, surfaceFailure: true)
            }
            for (display, frames) in [(sourceDisplay, sourcePlacements), (destinationDisplay, destinationPlacements)]
                where sessionStore.session(for: display.id)?.mode == .bento {
                scheduleBentoSettlement(displayID: display.id, changedWindowIDs: Set(frames.map(\.windowID)),
                    requestedFrames: Dictionary(uniqueKeysWithValues: frames.map { ($0.windowID, $0.frame) }),
                    baselineFrames: transaction.baselineFrames, isAuthoritative: true, revalidateBeforeEachWrite: true,
                    didCommitSettlement: didSettleTransferOwner, didDegradeSettlement: didDegradeTransfer, validating: transferIsCurrent)
            }
            statusMessage = proposal.floatingMessage
            refreshDividerBoundaries()
            return true
        } catch {
            statusMessage = error.localizedDescription
            return false
        }
    }

    private func suspendDisplayTransferOwners(
        _ source: LayoutSession, _ destination: LayoutSession, error: String, surfaceFailure: Bool = false
    ) {
        for session in [source, destination] {
            suspendAutomaticBentoWrites(displayID: session.displayID, sessionID: session.id,
                                        error: error, surfaceFailure: false)
        }
        statusMessage = error + " Use Repair Layout on both affected desktops to rebuild their layouts."
        if surfaceFailure {
            presentActionResult(succeeded: false, error: statusMessage, displayID: destination.displayID)
        }
    }

    private func performBentoAction(_ actionPlan: WindowActionPlan) -> Bool {
        guard var session = sessionStore.session(for: actionPlan.displayID),
              let display = system.display(id: actionPlan.displayID),
              let windows = try? observeVisibleWindows()
        else { return false }
        // An explicit shortcut is a new user-owned transaction and therefore
        // clears a scoped recovery stop for this desktop.
        if session.automaticWritesSuspended {
            session.resumeAutomaticWrites()
            guard let resumed = sessionStore.commit(session, replacing: session.revision) else {
                statusMessage = "The Adaptive session changed before the shortcut could begin. Try again."
                return false
            }
            session = resumed
        }
        let nativeObservation = system.nativeDesktopObservation()
        let eligible = bentoEligible(windows.filter { $0.isEligible && !$0.isFloating })
        let displayWindows = eligible.filter { $0.displayID == display.id }
        let frames = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.frame) })
        let constraints = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.constraints) })
        reconcileBentoSession(&session, windows: displayWindows, display: display,
                              eligible: eligible, observation: nativeObservation)
        guard let plan = BentoDropPlanner().plan(
            intent: .snap(action: actionPlan.resolvedAction, frame: actionPlan.targetFrame),
            sourceWindowID: actionPlan.windowID,
            state: session.bentoState,
            baselineFrames: frames,
            constraints: constraints,
            contextWindowIDs: Set(displayWindows.map(\.id)),
            in: display.visibleFrame
        ) else {
            statusMessage = "That shortcut cannot satisfy the Adaptive windows’ minimum sizes."
            return false
        }
        let requestedFrames = Dictionary(uniqueKeysWithValues: plan.placements.map { ($0.windowID, $0.frame) })
        session.bentoState = plan.state
        if BentoDropPlanner.partitionActions.contains(actionPlan.resolvedAction) { session.endFollowing() }
        session.forgetRememberedBentoLayouts()
        session.isBentoInitialized = true
        session.windowIDs = Set(displayWindows.map(\.id))
        session.recordProposedFrames(requestedFrames)
        session.lastWorkArea = display.visibleFrame
        let commitResult = commitBentoProposal(
            plan.placements,
            session: &session,
            display: display,
            recordHistory: true,
            surfaceFailure: false
        )
        guard commitResult.result == .committed else {
            if commitResult.result.needsRepair {
                suspendAutomaticBentoWrites(
                    displayID: display.id,
                    sessionID: session.id,
                    error: commitResult.failureReason ?? "The shortcut layout could not be rolled back.",
                    surfaceFailure: false
                )
            }
            return false
        }

        let changedWindowIDs = Set(plan.placements.compactMap { placement -> WindowID? in
            guard let baseline = frames[placement.windowID],
                  !baseline.approximatelyEquals(placement.frame, tolerance: 0.01)
            else { return nil }
            return placement.windowID
        })
        if !changedWindowIDs.isEmpty {
            scheduleBentoSettlement(
                displayID: display.id,
                changedWindowIDs: changedWindowIDs,
                requestedFrames: requestedFrames,
                baselineFrames: frames
            )
        }
        refreshDividerBoundaries(windows: windows)
        return true
    }

    func repairCurrentLayout() {
        beginHaloForCommand()
        if activeLayoutMode == .tabbed { performTabbed(.repair) }
        else { tileCurrentDisplay() }
    }

    func tileCurrentDisplay() {
        do {
            let focused = try system.focusedWindow()
            let repairDisplayID = actionDisplayID(focused: focused)
            if repairsAfterFocusRestore(on: repairDisplayID, { [weak self] in self?.tileCurrentDisplay() }) { return }
            cancelPendingFocusRestore(on: repairDisplayID)
            guard let focused else {
                statusMessage = "No eligible window or display."
                presentActionResult(succeeded: false, error: statusMessage, displayID: activeDisplayID)
                return
            }
            repairBento(displayID: focused.displayID, focusedWindowID: focused.id)
        } catch {
            statusMessage = error.localizedDescription
            presentActionResult(succeeded: false, error: statusMessage, displayID: activeDisplayID)
        }
    }

    /// - Parameter retriesFocusPeers: False when this Repair already asked
    ///   macOS to restore the Focus mode peers and has waited for them.
    private func repairBento(
        displayID: DisplayID, focusedWindowID: WindowID?, grantingDisplayOverride: Bool = true,
        retriesFocusPeers: Bool = true
    ) {
        if grantingDisplayOverride { releaseDisplayChangeHoldForUserAction(on: displayID) }
        guard displayChangeAllowsLayout(on: displayID) else { return }
        // Repair during Focus mode ends it: the covered peers come back and the
        // previous layout returns, instead of forgetting the minimized peers.
        // Repair then verifies that layout and reports, so success is never
        // shown before the windows are read back. A peer that macOS refuses
        // is named in that report, after the wait.
        if let focusedWindowID,
           sessionStore.session(for: displayID)?.excludedFocusWindowIDs.isEmpty == false,
           let focused = (try? system.windowSnapshots(ids: [focusedWindowID]))?.first,
           performBentoFocusMode(.restore, window: focused, afterRestore: { [weak self] in
               self?.repairBento(displayID: displayID, focusedWindowID: focusedWindowID, retriesFocusPeers: false)
           }) != nil {
            return
        }
        if retriesFocusPeers, retryUnreturnedFocusPeers(displayID: displayID, then: { [weak self] in
            self?.repairBento(displayID: displayID, focusedWindowID: focusedWindowID, retriesFocusPeers: false)
        }) {
            return
        }
        let unreturnedSessionID = sessionStore.session(for: displayID)?.id
        let unreturnedPeers = unreturnedSessionID.flatMap { unreturnedFocusPeers[$0] } ?? []
        do {
            let observedWindows = try observeVisibleWindows()
            let nativeObservation = system.nativeDesktopObservation()
            let windows = (nativeObservation?.windowsOnCurrentSpaces(observedWindows) ?? observedWindows)
                .filter { $0.isEligible && !$0.isFloating }
            let focused = try focusedWindowID.flatMap { try system.windowSnapshots(ids: [$0]).first }
            guard let display = system.display(id: displayID),
                  focusedWindowID == nil || (focused?.isEligible == true && focused?.displayID == displayID) else {
                statusMessage = "The captured window or display is no longer available."
                presentActionResult(succeeded: false, error: statusMessage, displayID: displayID)
                return
            }
            let displayWindows = bentoEligible(windows.filter { $0.displayID == display.id })
            guard !displayWindows.isEmpty else {
                // A display-only Mode command is valid on an empty desktop.
                statusMessage = focusedWindowID == nil ? nil : "No eligible visible windows on the active display."
                refreshDividerBoundaries()
                presentActionResult(succeeded: statusMessage == nil, error: statusMessage, displayID: display.id)
                return
            }
            let repairWindowID = focusedWindowID ?? displayWindows.first?.id
            if var current = sessionStore.session(for: display.id),
               current.automaticWritesSuspended {
                current.resumeAutomaticWrites()
                _ = sessionStore.commit(current, replacing: current.revision)
            }
            var session = sessionStore.activate(
                displayID: display.id,
                windowIDs: Set(displayWindows.map(\.id)),
                focusedWindowID: repairWindowID,
                defaultMode: startingMode(on: display.id, observation: nativeObservation),
                reuseActiveWhenUnmatched: true,
                commitObservation: false,
                nativeSpaceID: nativeObservation?.currentSpace(on: display.id),
                displayIdentifier: display.persistentIdentifier,
                carryOver: configuration.keepsDesktopLayoutsAcrossDisplays
            ).session
            finishDesktopRestoration(session)
            // One window has no layout to repair. Restoring its configured
            // placement is the useful thing to do, and it deliberately leaves
            // the desktop's mode alone: a manual desktop stays manual.
            let unreturnedWarning = unreturnedSessionID.flatMap { sessionID in
                unreturnedFocusPeersWarning(unreturnedPeers, sessionID: sessionID, placed: displayWindows)
            }
            if displayWindows.count == 1, let window = displayWindows.first {
                repairSingleWindow(window, session: session, display: display, unreturnedWarning: unreturnedWarning)
                return
            }
            session.mode = .bento
            session.prepareForRepair()
            session.bentoState.metrics = BentoLayoutMetrics(paneGap: paneGapForLayout)
            var placements: [Placement]
            if displayWindows.count <= 6 {
                let result = BentoPlanner().plan(
                    state: BentoRuntimeState(
                        layout: session.bentoState,
                        reinsertionAnchors: session.bentoReinsertionAnchors
                    ),
                    observation: BentoObservation(
                        bounds: display.visibleFrame,
                        windows: displayWindows,
                        focusedWindowID: repairWindowID
                    ),
                    intent: .retile
                )
                guard result.writesFrames, !result.placements.isEmpty else {
                    statusMessage = "The visible windows cannot form a valid Adaptive layout."
                    presentActionResult(
                        succeeded: false,
                        error: statusMessage,
                        displayID: display.id
                    )
                    return
                }
                session.bentoState = result.state.layout
                session.bentoReinsertionAnchors = result.state.reinsertionAnchors
                session.automaticallyFloatingWindowIDs.removeAll()
                placements = result.placements
            } else {
                reconcileBentoSession(&session, windows: displayWindows, display: display,
                                      eligible: bentoEligible(windows), observation: nativeObservation)
                placements = BentoLayoutEngine(state: session.bentoState)
                    .placements(for: displayWindows, in: display)
            }
            session.isBentoInitialized = true
            session.lastWorkArea = display.visibleFrame
            session.lastObservedFrames = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
            activeDisplayID = display.id
            let sequence = WindowCoordinator.PlacementSequence()
            let commitResult = commitBentoProposal(
                placements,
                session: &session,
                display: display,
                recordHistory: true,
                surfaceFailure: false,
                motion: .repairLayout,
                sequence: sequence
            )
            var applied = commitResult.result == .committed
            var failureReason = commitResult.failureReason
            var overlapping: Set<WindowID> = []
            var verified = true
            if applied {
                // Each write reads the real size back, so a refused size is
                // measured now. Verify the frames the windows took; if any
                // overlap, plan once more with the measured minimums.
                for pass in 0..<2 {
                    let ids = Set(placements.map(\.windowID))
                    // Success needs every placed window read back.
                    guard let actual = try? system.windowSnapshots(ids: ids), Set(actual.map(\.id)) == ids else {
                        verified = false
                        break
                    }
                    overlapping = BentoLayoutVerifier.overlappingWindowIDs(
                        Dictionary(uniqueKeysWithValues: actual.map { ($0.id, $0.frame) }))
                    guard !overlapping.isEmpty, pass == 0, displayWindows.count <= 6 else { break }
                    let replanned = BentoPlanner().plan(
                        state: BentoRuntimeState(layout: session.bentoState,
                                                 reinsertionAnchors: session.bentoReinsertionAnchors),
                        observation: BentoObservation(bounds: display.visibleFrame, windows: actual,
                                                      focusedWindowID: repairWindowID),
                        intent: .retile
                    )
                    guard replanned.writesFrames, !replanned.placements.isEmpty else { break }
                    session.bentoState = replanned.state.layout
                    session.lastObservedFrames = Dictionary(uniqueKeysWithValues: replanned.placements.map { ($0.windowID, $0.frame) })
                    placements = replanned.placements
                    // Correct the same Repair Layout action from the measured
                    // frames without waiting for another picture.
                    let replan = commitBentoProposal(placements, session: &session, display: display,
                                                     recordHistory: false, surfaceFailure: false, sequence: sequence)
                    applied = replan.result == .committed
                    if !applied { failureReason = replan.failureReason; break }
                }
            }
            if applied {
                scheduleBentoSettlement(
                    displayID: display.id,
                    changedWindowIDs: Set(placements.map(\.windowID)),
                    requestedFrames: Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) }),
                    baselineFrames: Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.frame) }),
                    isAuthoritative: true
                )
            }
            let overlapNames = displayWindows.filter { overlapping.contains($0.id) }
                .map { $0.title.isEmpty ? ($0.bundleIdentifier ?? "A window") : $0.title }.sorted()
            statusMessage = if !applied {
                failureReason ?? "The Adaptive layout could not be repaired."
            } else if !verified {
                "BetterTile could not read the repaired windows back to confirm the layout."
            } else if displayWindows.count > 6 {
                "Adaptive manages up to six windows. The others stay floating."
            } else if !overlapNames.isEmpty {
                Self.overlapMessage(overlapNames)
            } else if !session.automaticallyFloatingWindowIDs.isEmpty {
                "Some windows are floating because their minimum sizes do not fit this display."
            } else {
                nil
            }
            // A Focus mode peer that stayed minimized makes an otherwise
            // complete Repair a partial result.
            let partialResult = statusMessage == nil ? unreturnedWarning : nil
            if let partialResult { statusMessage = partialResult.detail }
            presentActionResult(
                succeeded: statusMessage == nil,
                error: statusMessage,
                feedback: partialResult,
                displayID: display.id
            )
            refreshDividerBoundaries(windows: windows)
        } catch {
            statusMessage = error.localizedDescription
            presentActionResult(succeeded: false, error: statusMessage, displayID: displayID)
        }
    }

    /// Returns the only window on a display to its configured placement.
    ///
    /// The desktop's mode is left untouched, and no Bento tree is built: with
    /// one window there is nothing to tile, and a tree seeded here would fight
    /// the placement the moment the work area changed.
    private func repairSingleWindow(
        _ window: WindowSnapshot, session: LayoutSession, display: DisplaySnapshot,
        unreturnedWarning: ResultPillFeedback? = nil
    ) {
        var session = session
        session.hasAppliedSingleWindowPlacement = true
        // A window left floating or focus-excluded by an earlier, busier layout
        // is skipped by reconciliation for as long as those marks survive, so
        // without this the next window to open would not tile with it. Repair
        // is the button people press when something is stuck; it has to clear
        // that state even when there is only one window to place.
        session.prepareForRepair()
        if session.mode == .bento {
            // A returning pane must rebuild after Repair placed the lone visible window.
            session.bentoState = BentoLayoutState(metrics: session.bentoState.metrics)
            session.isBentoInitialized = false
        }
        activeDisplayID = display.id

        guard let action = configuration.singleWindowPlacement,
              let frame = StandardActionEngine().targetFrame(for: action, window: window, display: display)
        else {
            session.lastWorkArea = display.visibleFrame
            _ = sessionStore.commit(session, replacing: session.revision)
            statusMessage = unreturnedWarning?.detail
            presentActionResult(succeeded: true, successMessage: "Nothing to repair",
                                feedback: unreturnedWarning, displayID: display.id)
            return
        }

        let placement = Placement(windowID: window.id, frame: frame)
        session.recordProposedFrames([window.id: frame])
        session.lastWorkArea = display.visibleFrame
        let commitResult = commitBentoProposal(
            [placement],
            session: &session,
            display: display,
            recordHistory: true,
            surfaceFailure: false,
            motion: .repairLayout
        )
        let applied = commitResult.result == .committed
        if commitResult.result == .degraded {
            suspendAutomaticBentoWrites(
                displayID: display.id, sessionID: session.id,
                error: commitResult.failureReason ?? "The window could not be restored.",
                surfaceFailure: false
            )
        } else {
            statusMessage = applied ? nil : (commitResult.failureReason ?? "The window could not be placed.")
        }
        if applied, let unreturnedWarning {
            statusMessage = unreturnedWarning.detail
            presentActionResult(succeeded: false, feedback: unreturnedWarning, displayID: display.id)
        } else {
            presentActionResult(succeeded: applied, error: statusMessage, displayID: display.id)
        }
        refreshDividerBoundaries()
    }

    func beginBentoDrag(displayID: DisplayID, sourceID: WindowID, sourceFrame: BTRect? = nil) -> Bool {
        releaseDisplayChangeHoldForUserAction(on: displayID)
        invalidateMenuPanelFocusReplay()
        cancelPendingFocusRestore(on: displayID)
        guard activeBentoDrag == nil, !tabbedExiting.contains(displayID),
              var layoutSession = sessionStore.session(for: displayID),
              layoutSession.mode == .bento || layoutSession.mode == .tabbed,
              let workArea = system.workArea(for: displayID),
              let windows = try? observeVisibleWindows()
        else { return false }
        // Dragging one tab of a group moves only that window.
        cancelPaneApplicationRequest()
        var tabbedOrigin: UUID?
        // A window that a drag carried here from another desktop belongs to
        // no pane. It joins this drag as a floating window, so the drop
        // planning sees it. Only a committed drop keeps it; any other end
        // removes it, and arrival admission runs after the gesture.
        var provisionalSourceID: WindowID?
        // An older drop's provisional floats on this session end in this
        // drag's start commit. That commit supersedes the drop's placement,
        // which this drag cancels below, so the drag's baseline never holds
        // another window's provisional float. A dragged window that still
        // floats only provisionally stays so, as this drag's.
        let olderProvisionalFloats = provisionalTabbedFloats.keys.filter {
            $0.sessionID == layoutSession.id && $0.displayID == displayID
        }
        var endsOlderProvisionalFloats = false
        if layoutSession.mode == .tabbed, var tabbed = layoutSession.tabbedState {
            for key in olderProvisionalFloats
            where tabbed.floatingWindowIDs.contains(key.windowID) && !tabbed.windowIDs.contains(key.windowID) {
                if key.windowID == sourceID {
                    provisionalSourceID = sourceID
                } else {
                    tabbed.forgetFloating(key.windowID)
                    layoutSession.windowIDs.remove(key.windowID)
                    endsOlderProvisionalFloats = true
                }
            }
            if provisionalSourceID == nil, dragSnap.carriedWindowID == sourceID,
               !tabbed.windowIDs.contains(sourceID), !tabbed.floatingWindowIDs.contains(sourceID) {
                tabbed.addFloating(sourceID)
                provisionalSourceID = sourceID
            }
            layoutSession.tabbedState = tabbed
        }
        let tabbedUndoBaseline = layoutSession.mode == .tabbed ? layoutSession.tabbedState : nil
        let tabbedSpaceID = layoutSession.nativeSpaceID
            ?? system.refreshNativeDesktopObservation()?.currentSpace(on: displayID)
        var tabbedRollbackFrames = layoutSession.lastObservedFrames.filter {
            tabbedUndoBaseline?.windowIDs.contains($0.key) == true || $0.key == sourceID
        }
        if let sourceFrame, tabbedUndoBaseline?.floatingWindowIDs.contains(sourceID) == true {
            tabbedRollbackFrames[sourceID] = sourceFrame
        }
        if layoutSession.mode == .tabbed, var tabbed = layoutSession.tabbedState {
            tabbedOrigin = tabbed.tearOff(sourceID)
            if tabbedOrigin != nil { layoutSession.tabbedState = tabbed }
        }
        guard let dragSession = BentoDragSession(
                  displayID: displayID,
                  sourceWindowID: sourceID,
                  state: layoutSession.bentoState,
                  windows: windows,
                  workArea: workArea
              ),
              case let .started(transaction) = coordinator.beginTransaction(windowIDs: dragSession.managedWindowIDs)
        else { return false }
        layoutSession.resumeAutomaticWrites()
        guard let resumedSession = sessionStore.commit(
            layoutSession,
            replacing: layoutSession.revision
        ) else { return false }
        for key in olderProvisionalFloats { provisionalTabbedFloats.removeValue(forKey: key) }
        if let provisionalSourceID {
            provisionalTabbedFloats[ProvisionalTabbedFloat(windowID: provisionalSourceID, sessionID: resumedSession.id,
                                                           displayID: displayID)] = transaction.id
        }

        // The gesture now owns this desktop revision. An older placement
        // must not drain queued work into the provisional tear-off state.
        tabbedTasks[displayID]?.cancel()
        tabbedQueuedIntents.removeValue(forKey: displayID)
        let droppedTabbedReapply = tabbedNeedsReapply.remove(displayID) != nil
        tabbedNeedsRefresh.remove(displayID)
        windowEventTask?.cancel()
        windowEventTask = nil
        // These callbacks may already belong to the move that triggered the
        // drag monitor. Fitting them here would resize the tree before the
        // drag is frozen. The fresh visible-window snapshot above is the
        // authoritative baseline for this gesture. A different display
        // still owns its pending transfer and any deferred peer snaps.
        let pendingFrames = pendingDisplayTransfers.isEmpty ? [] : pendingWindowEvents.frameEventWindowIDs
        pendingWindowEvents.removeAll()
        for source in Set(pendingDisplayTransfers.values.map(\.source)) where source != displayID {
            pendingWindowEvents.recordFrameChanges(pendingFrames.intersection(transferMembers(on: source)))
        }
        settlementTasks[displayID]?.cancel()
        settlementTasks.removeValue(forKey: displayID)
        bentoDragEventBuffer = WindowEventBuffer()
        activeBentoDrag = ActiveBentoDrag(
            session: dragSession,
            layoutSession: resumedSession,
            transaction: transaction,
            tabbedOrigin: tabbedOrigin,
            tabbedUndoBaseline: tabbedUndoBaseline,
            tabbedSpaceID: tabbedSpaceID,
            tabbedRollbackFrames: tabbedRollbackFrames,
            tabbedWindows: bentoEligible(windows.filter { $0.displayID == displayID && $0.isEligible && !$0.isFloating }),
            droppedTabbedReapply: droppedTabbedReapply,
            provisionalSourceID: provisionalSourceID,
            endsOlderProvisionalFloats: endsOlderProvisionalFloats
        )
        tabbedOverlays[displayID]?.acceptsTabDrags = false
        dividerResize.refresh(boundaries: [])
        return true
    }

    private static let bentoDropMinimumFailure = "That Adaptive drop cannot satisfy the windows’ minimum sizes."
    private static let dropLayoutChanged = "The layout changed during the drag. Try again."
    private static let minimumSizeDoesNotFitSnap = "The window’s minimum size does not fit in that snap area."

    /// Whether the desktop a drag froze is still the one its drop would
    /// change: the same layout session and revision, mode, Space, and work
    /// area. A drop on a changed desktop must write nothing.
    private func dragDesktopIsCurrent(_ active: ActiveBentoDrag, displayID: DisplayID) -> Bool {
        guard let session = sessionStore.session(for: displayID),
              session.id == active.layoutSession.id, session.revision == active.layoutSession.revision,
              session.mode == active.layoutSession.mode,
              system.workArea(for: displayID) == active.session.workArea
        else { return false }
        // An unavailable observation cannot show a Space change.
        guard let space = active.tabbedSpaceID,
              let current = system.refreshNativeDesktopObservation()?.currentSpace(on: displayID) else { return true }
        return current == space
    }

    /// Plans a drop for the drag overlay. Release commits this plan as it is;
    /// it never plans the drop again. Nil means the drag is not current.
    func previewBentoDrag(
        displayID: DisplayID,
        sourceID: WindowID,
        outcome: BentoDragOutcome
    ) -> LayoutDropPreview? {
        guard let active = activeBentoDrag,
              active.session.displayID == displayID,
              active.session.sourceWindowID == sourceID
        else { return nil }
        let dragID = active.transaction.id
        // In Tabbed, a center, tab strip, or empty pane drop adds the window
        // to that pane as its selected tab. The panes are fitted now, so
        // release moves no divider the overlay did not show. A window the
        // pane cannot show is invalid feedback: it never joins as a hidden
        // tab, which its application could bring in front of other panes.
        if active.layoutSession.mode == .tabbed, outcome.addsTab {
            guard let session = sessionStore.session(for: displayID),
                  session.id == active.layoutSession.id, session.revision == active.layoutSession.revision,
                  var state = session.tabbedState, let drop = state.tabDrop(for: outcome)
            else { return .invalid(reason: Self.dropLayoutChanged) }
            state.move(sourceID, to: drop.paneID, at: drop.index)
            let workArea = active.session.workArea, windows = active.tabbedWindows
            do {
                let fitted = try fittedTabbedState(state, in: workArea, windows: windows, focus: sourceID)
                return .ready(PreparedLayoutDrop(outcome: outcome, placements: [], plan: .tabbed(fitted), dragID: dragID))
            } catch {
                guard let tooWide = state.fitFailure(showing: sourceID, in: workArea, windows: windows)?.tooWide,
                      let source = windows.first(where: { $0.id == sourceID })
                else { return .invalid(reason: error.localizedDescription) }
                return .invalid(reason: "\(Self.displayName(of: source)) is too \(tooWide ? "wide" : "tall") for this pane")
            }
        }
        if active.layoutSession.mode == .tabbed, case let .snap(action, frame) = outcome {
            guard let baseline = active.tabbedUndoBaseline,
                  sessionStore.isCurrent(active.layoutSession.id, revision: active.layoutSession.revision, on: displayID),
                  system.workArea(for: displayID) == active.session.workArea,
                  active.tabbedSpaceID == nil || system.nativeDesktopObservation()?.currentSpace(on: displayID) == active.tabbedSpaceID
            else { return .invalid(reason: Self.dropLayoutChanged) }
            // A floating source takes the snap area's frame, which the drag
            // computed on the display under the pointer, if it can hold the
            // window's minimum size.
            if baseline.floatingWindowIDs.contains(sourceID), !BentoDropPlanner.partitionActions.contains(action) {
                if let constraints = active.session.constraints[sourceID], constraints.isResizable,
                   !SnapFrameFit.holds(frame, minimumSize: constraints.minimumSize) {
                    return .invalid(reason: Self.minimumSizeDoesNotFitSnap)
                }
                return .ready(PreparedLayoutDrop(outcome: outcome, placements: [Placement(windowID: sourceID, frame: frame)],
                                                 plan: .frame, dragID: dragID))
            }
            guard let plan = TabbedSnapPlanner.plan(sourceWindowID: sourceID, action: action, scope: .window, state: baseline,
                      windows: active.tabbedWindows, in: active.session.workArea),
                  plan.preservesTarget(in: plan.state, within: active.session.workArea)
            else {
                return .invalid(reason: BentoDropPlanner.partitionActions.contains(action)
                    ? Self.tabbedSnapFailure : tabbedSnapUnavailableReason(action))
            }
            return .ready(PreparedLayoutDrop(outcome: outcome, placements: plan.placements,
                                             plan: .tabbed(plan.state), dragID: dragID))
        }
        let intent: BentoDropIntent? = switch outcome {
        case let .swap(targetWindowID): .pane(targetWindowID)
        case let .insert(targetWindowID, edge): .insert(targetWindowID: targetWindowID, edge: edge)
        case let .snap(action, frame): .snap(action: action, frame: frame)
        case .tab, .restore: nil
        }
        guard let intent else { return nil }
        guard let plan = BentoDropPlanner().plan(
            intent: intent,
            sourceWindowID: sourceID,
            state: active.session.originalState,
            baselineFrames: active.session.baselineFrames,
            constraints: active.session.constraints,
            contextWindowIDs: active.session.contextWindowIDs,
            in: active.session.workArea
        ) else { return .invalid(reason: Self.bentoDropMinimumFailure) }
        return .ready(PreparedLayoutDrop(outcome: outcome, placements: plan.placements, plan: .bento(plan), dragID: dragID))
    }

    /// Ends a drag with a known outcome, planned as the overlay plans it.
    /// Tests use this seam; the live path ends with the overlay's plan.
    func finishBentoDrag(displayID: DisplayID, sourceID: WindowID, outcome: BentoDragOutcome) {
        let end: LayoutDragEnd
        if outcome == .restore {
            end = .restore
        } else {
            switch previewBentoDrag(displayID: displayID, sourceID: sourceID, outcome: outcome) {
            case let .ready(prepared): end = .commit(prepared)
            case let .invalid(reason): end = .failed(reason: reason)
            case nil: return
            }
        }
        finishBentoDrag(displayID: displayID, sourceID: sourceID, end: end)
    }

    /// Commits the plan the drag overlay showed, or restores the window.
    func finishBentoDrag(displayID: DisplayID, sourceID: WindowID, end: LayoutDragEnd) {
        guard var active = activeBentoDrag,
              active.session.displayID == displayID,
              active.session.sourceWindowID == sourceID
        else { return }
        // A removed provisional float needs an arrival pass after the drag.
        // An explicit release below runs while the drag still blocks event
        // passes, so the pass is scheduled here, once the drag has ended.
        var needsArrivalPass = active.endsOlderProvisionalFloats
        func discardProvisionalTabbedSource() {
            if releaseProvisionalTabbedFloats(ownedBy: active.transaction.id) { needsArrivalPass = true }
        }
        defer {
            // Every end of the drag passes here. A provisional float that no
            // placement took over ends with the drag.
            if activeBentoDrag == nil {
                discardProvisionalTabbedSource()
                if needsArrivalPass {
                    pendingWindowEvents.recordTopologyChange()
                    schedulePendingWindowEvents()
                }
            }
            if activeBentoDrag == nil, !isTabbedBusy(on: displayID) {
                drainTabbedQueuedIntent(on: displayID, sessionID: active.layoutSession.id)
                if !isTabbedBusy(on: displayID), tabbedQueuedIntents[displayID] == nil {
                    tabbedOverlays[displayID]?.completeDrop()
                    tabbedOverlays[displayID]?.acceptsTabDrags = true
                }
            }
        }

        if active.layoutSession.mode == .tabbed, let pending = tabbedTasks[displayID] {
            // Beginning this gesture superseded the older placement revision.
            // Keep owning the gesture until its task releases the apply slot.
            pending.cancel()
            let sessionID = active.layoutSession.id
            let revision = active.layoutSession.revision
            Task { @MainActor [weak self] in
                await pending.value
                guard let self, self.activeBentoDrag?.layoutSession.id == sessionID,
                      self.activeBentoDrag?.layoutSession.revision == revision else { return }
                self.finishBentoDrag(displayID: displayID, sourceID: sourceID, end: end)
            }
            return
        }
        var end = end
        let desktopChanged = !dragDesktopIsCurrent(active, displayID: displayID)
        if case let .commit(prepared) = end, prepared.dragID != active.transaction.id || desktopChanged {
            // A plan from another drag, or for a desktop that changed since
            // the overlay showed it, is not this drop. Nothing is written but
            // the dragged window's return.
            end = .failed(reason: Self.dropLayoutChanged)
        }
        if desktopChanged {
            // The slot and checkpoint from before the drag are gone, whatever
            // the release showed: the window takes its slot in the current
            // layout, and one pill at most explains a failed drop.
            _ = coordinator.cancel(transaction: active.transaction)
            let failurePresented = returnDraggedWindowToCurrentLayout(active, sourceID: sourceID, displayID: displayID)
            if case let .failed(reason) = end, !failurePresented {
                statusMessage = reason
                presentActionResult(succeeded: false, error: reason, displayID: displayID)
            }
            discardProvisionalTabbedSource()
            activeBentoDrag = nil
            replayBufferedBentoDragEvents()
            refreshDividerBoundaries()
            return
        }
        if case let .failed(reason) = end, active.layoutSession.mode == .tabbed,
           let baseline = active.tabbedUndoBaseline, !baseline.floatingWindowIDs.contains(sourceID),
           let session = sessionStore.session(for: displayID),
           session.id == active.layoutSession.id, session.revision == active.layoutSession.revision,
           let display = system.displays().first(where: { $0.id == displayID && $0.visibleFrame == active.session.workArea }) {
            // Invalid feedback applies nothing. Tabbed restores its verified
            // checkpoint and original membership, and the pill says why. A
            // floating window has no slot and takes the path below.
            _ = coordinator.cancel(transaction: active.transaction)
            activeBentoDrag = nil
            applyTabbedState(baseline, session: session, display: display, windows: active.tabbedWindows,
                focus: nil, rollbackFrames: active.tabbedRollbackFrames, gestureBaseline: baseline,
                gestureSourceID: sourceID, expectedSpaceID: active.tabbedSpaceID, rejection: reason)
            replayBufferedBentoDragEvents()
            refreshDividerBoundaries()
            return
        }
        if case let .failed(reason) = end {
            // Invalid feedback applies nothing. A tiled window returns to its
            // slot, a floating one stays where it was dropped, and the pill
            // says why.
            statusMessage = reason
            if active.tabbedOrigin != nil {
                _ = finishTabbedDrop(active, sourceID: sourceID, end: .restore)
            }
            if !restoreBentoDragIfNeeded(active.session) {
                presentActionResult(succeeded: false, error: reason, displayID: displayID)
            }
            discardProvisionalTabbedSource()
            activeBentoDrag = nil
            replayBufferedBentoDragEvents()
            refreshDividerBoundaries()
            return
        }
        if active.layoutSession.mode == .tabbed, case let .commit(prepared) = end,
           case let .snap(action, _) = prepared.outcome {
            _ = coordinator.cancel(transaction: active.transaction)
            activeBentoDrag = nil
            if let baseline = active.tabbedUndoBaseline,
               let context = tabbedSnapContext(windowID: sourceID, displayID: displayID, draggedWindowID: sourceID),
               context.session.id == active.layoutSession.id,
               context.session.revision == active.layoutSession.revision,
               context.display.visibleFrame == active.session.workArea,
               active.tabbedSpaceID == nil || system.refreshNativeDesktopObservation()?.currentSpace(on: displayID) == active.tabbedSpaceID {
                // The frame the preview showed, from the display under the
                // pointer; never planned again on the window's own display.
                if case .frame = prepared.plan, let frame = prepared.placements.first?.frame,
                   let before = active.tabbedRollbackFrames[sourceID] {
                    let placement = WindowPlacementPlan(windowID: sourceID, displayID: displayID,
                        sourceFrame: before, targetFrame: frame)
                    let outcome = coordinator.withWindowMotion(.dragSnap) {
                        coordinator.perform(placement, isDrop: true)
                    }
                    switch outcome {
                    case .applied:
                        presentActionResult(succeeded: true, displayID: displayID)
                        // A carried window that this snap placed stays floating here.
                        publishProvisionalTabbedFloat(active.provisionalSourceID, sessionID: active.layoutSession.id,
                                                      displayID: displayID)
                        verifyPlacementLanded(placement, displayID: displayID)
                    case let .failed(reason):
                        presentActionResult(succeeded: false, error: reason, displayID: displayID)
                        discardProvisionalTabbedSource()
                    case let .degraded(reason):
                        // Cleanup can make this window an arrival. Suspend its
                        // owner before that pass can authorize another write.
                        suspendAutomaticBentoWrites(displayID: displayID,
                            sessionID: active.layoutSession.id, error: reason)
                        discardProvisionalTabbedSource()
                    }
                } else {
                    applyTabbedState(baseline, session: context.session, display: context.display,
                        windows: context.windows, focus: sourceID, rememberUndo: true,
                        rollbackFrames: active.tabbedRollbackFrames, snapAction: action, snapScope: .window,
                        preparedDrop: prepared.tabbedState.map { PreparedTabbedArrangement(state: $0, windows: active.tabbedWindows) },
                        gestureBaseline: baseline, gestureSourceID: sourceID,
                        provisionalSourceID: active.provisionalSourceID, expectedSpaceID: active.tabbedSpaceID)
                }
            } else if let baseline = active.tabbedUndoBaseline,
                      let session = sessionStore.session(for: displayID),
                      session.id == active.layoutSession.id, session.revision == active.layoutSession.revision,
                      let display = system.displays().first(where: { $0.id == displayID && $0.visibleFrame == active.session.workArea }) {
                // A failed observation still owns the same-desktop checkpoint.
                // No focus makes preparation reject; its existing recovery path
                // verifies current participants before restoring any frame.
                applyTabbedState(baseline, session: session, display: display, windows: active.tabbedWindows,
                    focus: nil, rollbackFrames: active.tabbedRollbackFrames,
                    snapAction: action, snapScope: .window,
                    preparedDrop: prepared.tabbedState.map { PreparedTabbedArrangement(state: $0, windows: active.tabbedWindows) },
                    gestureBaseline: baseline, gestureSourceID: sourceID,
                    provisionalSourceID: active.provisionalSourceID, expectedSpaceID: active.tabbedSpaceID)
            }
            replayBufferedBentoDragEvents()
            refreshDividerBoundaries()
            return
        }
        if active.layoutSession.mode == .tabbed, finishTabbedDrop(active, sourceID: sourceID, end: end) {
            activeBentoDrag = nil
            replayBufferedBentoDragEvents()
            refreshDividerBoundaries()
            return
        }
        var committed = false
        var frameTransactionCommitted = false
        var recoveryFailurePresented = false
        let isDrop: Bool
        let plannedDrop: BentoDropPlan?
        switch end {
        case let .commit(prepared):
            isDrop = true
            plannedDrop = prepared.bentoPlan
        case .restore, .failed:
            // Only a drop the overlay showed changes the layout. A floating
            // window released or cancelled without one stays floating.
            isDrop = false
            plannedDrop = nil
        }
        // The drop lands on the display the overlay showed it on. The source's
        // center can be on the neighbouring display by now. Each window is
        // checked against the minimum size the overlay planned it with.
        let destination = DropDestination(displayID: displayID, sourceWindowID: sourceID,
                                          minimumSizes: active.session.constraints.mapValues(\.minimumSize))
        var interruptedBeforeWrite = false
        if isDrop {
            guard let plan = plannedDrop else {
                statusMessage = Self.bentoDropMinimumFailure
                if active.tabbedOrigin != nil {
                    _ = finishTabbedDrop(active, sourceID: sourceID, end: .restore)
                }
                let recoveryFailurePresented = restoreBentoDragIfNeeded(active.session)
                if !recoveryFailurePresented {
                    presentActionResult(succeeded: false, error: statusMessage, displayID: displayID)
                }
                activeBentoDrag = nil
                replayBufferedBentoDragEvents()
                refreshDividerBoundaries()
                return
            }
            let sequence = WindowCoordinator.PlacementSequence()
            let dropOutcome: WindowMutationOutcome
            if plan.isFocusDrop, let placement = plan.placements.first,
               let baseline = active.session.baselineFrames[sourceID] {
                dropOutcome = coordinator.withWindowMotion(.dragSnap) { coordinator.applyFocusDrop(
                    placement: placement,
                    minimizing: plan.minimizedWindowIDs,
                    sourceBaselineFrame: baseline,
                    destination: destination,
                    interruptedBeforeWrite: { interruptedBeforeWrite = true }
                ) }
            } else {
                dropOutcome = coordinator.withWindowMotion(.dragSnap, sequence: sequence) { coordinator.commit(
                    transaction: &active.transaction,
                    placements: plan.placements,
                    recordHistory: true,
                    destination: destination
                ) }
            }
            committed = dropOutcome.isApplied
            frameTransactionCommitted = committed
            if case let .degraded(reason) = dropOutcome {
                frameTransactionCommitted = true
                recoveryFailurePresented = true
                suspendAutomaticBentoWrites(
                    displayID: displayID,
                    sessionID: active.layoutSession.id,
                    error: reason
                )
            }
            if committed {
                var proposed = active.layoutSession
                proposed.bentoState = plan.state
                if case let .commit(prepared) = end, case let .snap(action, _) = prepared.outcome,
                   BentoDropPlanner.partitionActions.contains(action) { proposed.endFollowing() }
                if !plan.isFocusDrop { proposed.forgetRememberedBentoLayouts() }
                // A window that refused its new pane is measured by this
                // write; solve again now, so the correction lands with the
                // drop instead of half a second later from settlement.
                var placements = plan.placements
                var correctionDegraded = false
                if !plan.isFocusDrop, proposed.mode == .bento,
                   let display = system.display(id: displayID) {
                    // The drop recorded Undo history; a window only the
                    // correction moves gets its frame from before the drag.
                    let correction = resolvedAfterMeasuredClamps(
                        placements, session: &proposed, display: display, recordHistory: true, sequence: sequence
                    )
                    placements = correction.placements
                    if let reason = correction.degradedReason {
                        correctionDegraded = true
                        recoveryFailurePresented = true
                        suspendAutomaticBentoWrites(
                            displayID: displayID,
                            sessionID: active.layoutSession.id,
                            error: reason
                        )
                    }
                }
                let requestedFrames = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
                proposed.recordProposedFrames(requestedFrames)
                proposed.windowIDs.insert(sourceID)
                if !proposed.bentoInsertionOrder.contains(sourceID) {
                    proposed.bentoInsertionOrder.append(sourceID)
                }
                if plan.isFocusDrop, case let .commit(prepared) = end, case let .snap(action, _) = prepared.outcome {
                    bentoFocusActions[proposed.id] = action
                }
                proposed.excludedFocusWindowIDs.formUnion(plan.excludedWindowIDs)
                proposed.excludedFocusWindowIDs.remove(sourceID)
                proposed.automaticallyFloatingWindowIDs.remove(sourceID)
                if correctionDegraded {
                    // Automatic writes are suspended and the message names
                    // Repair; the drop's session is not committed.
                    committed = false
                } else if sessionStore.commit(
                    proposed,
                    replacing: active.layoutSession.revision
                ) != nil {
                    let changedWindowIDs: Set<WindowID> = Set(placements.compactMap { placement -> WindowID? in
                        guard let baseline = active.transaction.baselineFrames[placement.windowID],
                              !baseline.approximatelyEquals(placement.frame, tolerance: 0.01)
                        else { return nil }
                        return placement.windowID
                    })
                    if proposed.mode == .tabbed {
                        refreshTabbedAfterBentoChange(displayID: displayID, undoBaseline: active.tabbedUndoBaseline)
                    } else if !plan.isFocusDrop, !changedWindowIDs.isEmpty {
                        scheduleBentoSettlement(
                            displayID: displayID,
                            changedWindowIDs: changedWindowIDs,
                            requestedFrames: requestedFrames,
                            baselineFrames: active.transaction.baselineFrames
                        )
                    }
                    statusMessage = nil
                } else {
                    committed = false
                    statusMessage = "The Adaptive layout changed while the drop was finishing. Try again."
                    pendingWindowEvents.recordTopologyChange()
                    schedulePendingWindowEvents()
                    // Keep the physical result visible; the fresh event will
                    // reduce it against the current session instead of merging
                    // the stale drag snapshot.
                }
            } else if !recoveryFailurePresented {
                statusMessage = dropOutcome.failureReason ?? "macOS rejected the Adaptive window update."
            }
        }

        if !committed, !frameTransactionCommitted {
            if interruptedBeforeWrite || active.transaction.interruptedBeforeWrite {
                pendingWindowEvents.recordTopologyChange()
                schedulePendingWindowEvents()
            } else {
                recoveryFailurePresented = restoreBentoDragIfNeeded(active.session)
            }
        }
        if !committed, active.tabbedOrigin != nil {
            _ = finishTabbedDrop(active, sourceID: sourceID, end: .restore)
        }
        if !committed { discardProvisionalTabbedSource() }
        if isDrop, !recoveryFailurePresented {
            presentActionResult(
                succeeded: committed,
                error: committed ? nil : statusMessage,
                displayID: displayID
            )
        }

        activeBentoDrag = nil
        replayBufferedBentoDragEvents()
        refreshDividerBoundaries()
    }

    /// The placement that a drop starts owns the drag's provisional float
    /// from now on.
    private func transferProvisionalTabbedFloat(_ windowID: WindowID?, sessionID: DesktopSessionID,
                                                displayID: DisplayID, to owner: UUID) {
        guard let windowID else { return }
        let key = ProvisionalTabbedFloat(windowID: windowID, sessionID: sessionID, displayID: displayID)
        if provisionalTabbedFloats[key] != nil { provisionalTabbedFloats[key] = owner }
    }

    /// A drop published the window's membership. Its float, if any, is no
    /// longer provisional.
    private func publishProvisionalTabbedFloat(_ windowID: WindowID?, sessionID: DesktopSessionID, displayID: DisplayID) {
        guard let windowID else { return }
        provisionalTabbedFloats.removeValue(
            forKey: ProvisionalTabbedFloat(windowID: windowID, sessionID: sessionID, displayID: displayID))
    }

    /// Ends the provisional floats that `owner` holds. Each float leaves its
    /// own stored session, active or not; no session is selected and no
    /// window moves. A window that joined a pane does not change. No other
    /// drag can be running on that session: a drag's start ends every older
    /// provisional float there. Returns true when the active session
    /// changed, so that an event pass can admit the window.
    @discardableResult
    private func releaseProvisionalTabbedFloats(ownedBy owner: UUID) -> Bool {
        var changedActiveSession = false
        for (key, keyOwner) in provisionalTabbedFloats where keyOwner == owner {
            provisionalTabbedFloats.removeValue(forKey: key)
            if sessionStore.forgetTabbedFloat(key.windowID, sessionID: key.sessionID, on: key.displayID),
               sessionStore.isActive(key.sessionID, on: key.displayID) {
                pendingWindowEvents.recordTopologyChange()
                changedActiveSession = true
            }
        }
        return changedActiveSession
    }

    /// Runs one complete Bento window drag with a known drop outcome. The
    /// live path starts from the drag monitor; tests use this seam.
    @discardableResult
    func completeBentoDrag(displayID: DisplayID, sourceID: WindowID, outcome: BentoDragOutcome,
                           sourceFrame: BTRect? = nil) -> Bool {
        guard beginBentoDrag(displayID: displayID, sourceID: sourceID, sourceFrame: sourceFrame) else { return false }
        finishBentoDrag(displayID: displayID, sourceID: sourceID, outcome: outcome)
        return true
    }

    /// True when every window is still at its verified frame.
    static func tabbedWindowsStayed(_ ids: Set<WindowID>, windows: [WindowSnapshot],
                                    checkpoint: [WindowID: BTRect]) -> Bool {
        let frames = Dictionary(windows.map { ($0.id, $0.frame) }) { first, _ in first }
        return ids.allSatisfy { id in
            guard let frame = frames[id], let verified = checkpoint[id] else { return false }
            return frame.approximatelyEquals(verified, tolerance: 1)
        }
    }

    /// Tabbed drops that are not Bento reflows. A center drop adds the window
    /// to that pane as a tab. A torn-off tab dropped nowhere returns to its
    /// group. Returns false to let Bento handle splits and snaps.
    private func finishTabbedDrop(_ active: ActiveBentoDrag, sourceID: WindowID, end: LayoutDragEnd) -> Bool {
        guard let display = system.display(id: active.session.displayID),
              sessionStore.session(for: active.session.displayID)?.tabbedState != nil
        else { return false }
        // The tab arrangement the overlay prepared for a center drop.
        let preparedState: TabbedLayoutState?
        switch end {
        case let .commit(prepared):
            guard prepared.outcome.addsTab, let state = prepared.tabbedState else { return false }
            preparedState = state
        case .restore:
            guard active.tabbedOrigin != nil else { return false }
            preparedState = nil
        case .failed:
            return false
        }
        _ = coordinator.cancel(transaction: active.transaction)
        if let session = sessionStore.session(for: active.session.displayID),
           session.id == active.layoutSession.id, session.revision == active.layoutSession.revision,
           display.visibleFrame == active.session.workArea,
           let baseline = active.tabbedUndoBaseline {
            var session = session
            let restoring = preparedState == nil
            let state = preparedState ?? baseline
            let windows = (try? observeVisibleWindows()) ?? active.tabbedWindows
            // The dragged window's center can be on the neighbouring display.
            let displayWindows = bentoEligible(windows.filter {
                ($0.displayID == display.id || $0.id == sourceID) && $0.isEligible && !$0.isFloating
            })
            // A press that moved no selected tab, such as a click in a title
            // bar or toolbar, puts the group back without a placement. A
            // placement would activate the selected tab and close a popup
            // the click opened.
            if restoring, Self.tabbedWindowsStayed(Set(baseline.selectedWindowIDs).union([sourceID]),
                                                   windows: displayWindows, checkpoint: active.tabbedRollbackFrames) {
                session.tabbedState = baseline
                session.windowIDs = baseline.windowIDs
                Self.tabbedLog.debug("torn tab restored without placement: no selected tab moved")
                if let committed = sessionStore.commit(session, replacing: session.revision) {
                    // Without a placement, a re-application the gesture took
                    // over still has to run.
                    if active.droppedTabbedReapply { tabbedNeedsReapply.insert(display.id) }
                    showTabbed(session: committed, display: display, windows: displayWindows)
                    return true
                }
            }
            // The tear-off is provisional. Publish membership and Undo only
            // after placement succeeds, restoring the original group on failure.
            let focus = restoring ? baseline.activeWindowID : sourceID
            // A floating window has no slot to return to. If the drop fails,
            // it stays where it was dropped; Undo still floats it where it
            // was before the drag.
            var rollbackFrames = active.tabbedRollbackFrames
            let floated = baseline.floatingWindowIDs.contains(sourceID)
            if floated, let dropped = windows.first(where: { $0.id == sourceID })?.frame {
                rollbackFrames[sourceID] = dropped
            }
            applyTabbedState(state, session: session, display: display, windows: displayWindows,
                focus: focus, rememberUndo: !restoring,
                rollbackFrames: rollbackFrames,
                preparedDrop: preparedState.map { PreparedTabbedArrangement(state: $0, windows: active.tabbedWindows) },
                gestureBaseline: baseline, floatingUndoFrame: floated ? active.tabbedRollbackFrames[sourceID] : nil,
                gestureSourceID: sourceID, provisionalSourceID: active.provisionalSourceID,
                expectedSpaceID: active.tabbedSpaceID)
            return true
        }
        statusMessage = "The desktop changed during the drop. Use Repair Layout to return the window to a pane."
        presentActionResult(succeeded: false, error: statusMessage, displayID: display.id)
        pendingWindowEvents.recordTopologyChange()
        schedulePendingWindowEvents()
        return true
    }

    /// Puts a dragged window in its slot of the current layout after the
    /// layout changed during the drag, for example by a shortcut. Only that
    /// window is written in Bento; Tabbed writes only the frames its current
    /// arrangement changes. Nothing is written on another Space, in another
    /// mode, or when the window is no longer in the layout. Returns true when
    /// a failure was already presented.
    private func returnDraggedWindowToCurrentLayout(
        _ active: ActiveBentoDrag, sourceID: WindowID, displayID: DisplayID
    ) -> Bool {
        guard let session = sessionStore.session(for: displayID), session.id == active.layoutSession.id,
              session.mode == active.layoutSession.mode,
              let display = system.display(id: displayID),
              active.tabbedSpaceID == nil
                || system.refreshNativeDesktopObservation()?.currentSpace(on: displayID) == active.tabbedSpaceID
        else { return false }
        if session.mode == .tabbed {
            // Tabbed queues its own intents during a drag, so its layout
            // changes under a drag only with the display, work area, or a
            // sweep. While the drag's revision stands, its tear-off is still
            // provisional and the arrangement from before the drag is current.
            let unchangedRevision = session.revision == active.layoutSession.revision
            guard var state = unchangedRevision ? active.tabbedUndoBaseline ?? session.tabbedState : session.tabbedState,
                  let windows = try? observeVisibleWindows() else { return false }
            if !state.windowIDs.contains(sourceID) {
                // A newer revision can still hold the drag's provisional
                // tear-off. The tab returns to its pane if that pane remains.
                guard let origin = active.tabbedOrigin, state.floatingWindowIDs.contains(sourceID) else { return false }
                guard state.panes.contains(where: { $0.id == origin }) else {
                    statusMessage = "The desktop changed during the drop. Use Repair Layout to return the window to a pane."
                    presentActionResult(succeeded: false, error: statusMessage, displayID: displayID)
                    return true
                }
                state.move(sourceID, to: origin)
            }
            applyTabbedState(state, session: session, display: display, windows: bentoEligible(windows.filter {
                ($0.displayID == displayID || $0.id == sourceID) && $0.isEligible && !$0.isFloating
            }), focus: nil, gestureBaseline: unchangedRevision ? active.tabbedUndoBaseline : nil,
                gestureSourceID: sourceID)
            return false
        }
        guard session.mode == .bento,
              let slot = session.bentoState.placements(in: display.visibleFrame).first(where: { $0.windowID == sourceID })?.frame,
              let source = try? system.windowSnapshots(ids: [sourceID]).first,
              !source.frame.approximatelyEquals(slot, tolerance: 1)
        else { return false }
        switch coordinator.applyPlacements([Placement(windowID: sourceID, frame: slot)], recordHistory: false,
                                           destination: DropDestination(displayID: displayID, sourceWindowID: sourceID)) {
        case .applied:
            // An application can ignore a write that lands while it finishes
            // its own window drag. Settlement checks the frame and retries.
            scheduleBentoSettlement(displayID: displayID, changedWindowIDs: [sourceID],
                                    requestedFrames: [sourceID: slot], baselineFrames: [sourceID: source.frame])
            return false
        case let .degraded(reason), let .failed(reason):
            suspendAutomaticBentoWrites(displayID: displayID, sessionID: session.id,
                error: "The dragged window could not return to its pane. \(reason)")
            return true
        }
    }

    /// Returns the dragged window to its frame from before the drag. Returns
    /// true when that failed and the failure was already presented.
    @discardableResult
    private func restoreBentoDragIfNeeded(_ session: BentoDragSession) -> Bool {
        // A floating window has no slot; it stays where the drag left it.
        guard session.originalState.root?.contains(windowID: session.sourceWindowID) == true else { return false }
        let restorePlacement = session.restorePlacement
        guard let source = try? observeVisibleWindows().first(where: { $0.id == session.sourceWindowID }),
              !source.frame.approximatelyEquals(restorePlacement.frame, tolerance: 1)
        else { return false }
        // The source returns to its start display, wherever its center is now.
        let outcome = coordinator.applyPlacements(
            [restorePlacement], recordHistory: false,
            destination: DropDestination(displayID: session.displayID, sourceWindowID: session.sourceWindowID)
        )
        let reason: String
        switch outcome {
        case .applied:
            return false
        case let .degraded(degradedReason):
            reason = degradedReason
        case let .failed(failureReason):
            // Nothing was written, so the window is still where the drag left
            // it, away from its pane: the drop did not undo cleanly.
            reason = "The dragged window could not return to its pane. \(failureReason)"
        }
        suspendAutomaticBentoWrites(
            displayID: session.displayID,
            sessionID: activeBentoDrag?.layoutSession.id,
            error: reason
        )
        return true
    }

    private func replayBufferedBentoDragEvents() {
        let buffered = bentoDragEventBuffer.drain()
        pendingWindowEvents.formUnion(buffered)
        // A transfer retry may have fired before the drag cleared pending
        // callbacks. Recheck ownership from a complete inventory on release.
        if !pendingDisplayTransfers.isEmpty {
            pendingWindowEvents.recordFrameChanges(Set(pendingDisplayTransfers.keys))
            pendingWindowEvents.recordTopologyChange()
        }
        // Drag startup discards callbacks, but an existing arrival still needs discovery.
        if !pendingWindowArrivals.isEmpty { pendingWindowEvents.recordTopologyChange() }
        schedulePendingWindowEvents()
    }

    @discardableResult
    func refreshPermission(recoverWindows: Bool = true, recheckApplications: Bool = false) -> Bool {
        let trusted = system.requestAccessibilityPermission(prompt: false)
        let changed = trusted != hasAccessibilityPermission
        let scope = trusted ? system.accessibilityScope : .unknown
        let scopeChanged = trusted && scope != accessibilityScope
        accessibilityScope = scope
        hasAccessibilityPermission = trusted
        if trusted, accessibilityCheckMessage != nil { accessibilityCheckMessage = nil }
        if !trusted {
            settingsForeground.clear()
            workspaceInterrupted?(true)
            stopWindowVisuals()
            focusFrame.stop()
        }
        syncSharedGestureMonitoring()
        syncLayoutWheelMonitoring()

        guard changed else {
            // Switching between two sets of selected apps keeps the same
            // scope. Only retry declined registrations after a permission
            // change, a visit to System Settings or an explicit recheck.
            if scopeChanged || (recheckApplications && hasScopedAccess) {
                system.refreshApplicationObservers(repairingAccess: true)
            }
            return trusted
        }
        if !trusted {
            cancelPaneApplicationRequest()
            tabbedTasks.values.forEach { $0.cancel() }
            allTabbedOverlays.forEach { $0.hide() }
            dragSnap.cancel()
            layoutWheel.cancel(reason: .permissionUnavailable)
        }
        applicationRecoveryPendingWindows.removeAll()
        applicationRecoveryFrameEventPIDs.removeAll()
        system.resetCachedWindows()
        if trusted {
            isWaitingForAccessibilityPermission = false
            permissionPollTask?.cancel()
            system.startWindowObservation()
            statusMessage = hasScopedAccess ? Self.scopedAccessMessage : Self.accessibilityGranted
            workspaceResumed?()
            if recoverWindows { refreshActiveWindows(force: true) }
            focusFrame.refresh()
            if effectiveWindowMotion == .spring { springMotion?.prepare() }
        } else {
            system.stopWindowObservation()
            dividerResize.hideAndCancel()
            statusMessage = "Accessibility access was removed. Re-enable BetterTile in System Settings."
        }
        return trusted
    }

    static let scopedAccessMessage = "Only allowed apps can be managed. Review access in System Settings → Privacy & Security."

    func requestAccessibilityPermission() {
        guard !refreshPermission() else { return }
        _ = system.requestAccessibilityPermission(prompt: true)
        updateConfiguration { $0.accessibilityPromptRequested = true }
        waitForAccessibilityPermission()
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
              NSWorkspace.shared.open(url) else {
            accessibilityCheckMessage = "Open System Settings → Privacy & Security to review BetterTile’s access."
            statusMessage = accessibilityCheckMessage
            return
        }
        if !hasAccessibilityPermission { waitForAccessibilityPermission() }
    }

    private func waitForAccessibilityPermission() {
        accessibilityCheckMessage = nil
        isWaitingForAccessibilityPermission = true
        statusMessage = "Enable Accessibility access for BetterTile in System Settings → Privacy & Security."
        startPermissionPolling()
    }

    func recheckAccessibilityPermission() {
        if refreshPermission(recheckApplications: true) {
            statusMessage = hasScopedAccess ? Self.scopedAccessMessage : Self.accessibilityGranted
        } else {
            accessibilityCheckMessage = "Access is still off. Turn on BetterTile in Privacy & Security, then check again."
            statusMessage = accessibilityCheckMessage
        }
    }

    /// Returns false when the change was refused. `statusMessage` has the reason.
    @discardableResult func updateConfiguration(_ update: (inout BetterTileConfiguration) -> Void) -> Bool {
        var candidate = configuration
        update(&candidate)
        if layoutWheelRefusal != nil { layoutWheelRefusal = nil }
        do {
            let validated = try candidate.validated()
            guard validated != configuration else { return true }
            // A new choice must not take the keys of a stored layout shortcut,
            // also while Saved Layouts is off.
            for (file, settings) in savedLayoutActions.store.values {
                if let key = settings.shortcut,
                   let problem = SavedLayoutShortcutPolicy.conflict(key, configuration: validated, layouts: [:]),
                   SavedLayoutShortcutPolicy.conflict(key, configuration: configuration, layouts: [:]) == nil {
                    let reason = "\(problem) Saved Layout: \(savedLayoutActions.name(of: file) ?? "Saved Layout")."
                    if validated.layoutWheel != configuration.layoutWheel { layoutWheelRefusal = reason }
                    statusMessage = reason; savedLayoutActions.message = reason; return false
                }
            }
            // A new choice must not silently take the keys of a command.
            for (command, key) in commandShortcuts {
                guard SavedLayoutShortcutPolicy.conflict(key, configuration: validated, layouts: [:]) != nil,
                      SavedLayoutShortcutPolicy.conflict(key, configuration: configuration, layouts: [:]) == nil else { continue }
                let reason = "Conflicts with \(commands.title(command)). Choose another shortcut."
                if validated.layoutWheel != configuration.layoutWheel { layoutWheelRefusal = reason }
                statusMessage = reason
                return false
            }
            // Nor the keys of the Window Switcher. A stored clash is not a new choice.
            let switcherKeys = switcherTrigger.keys
            if validated.shortcuts.contains(where: { binding in
                switcherKeys.contains { key in binding.shortcut.map { SavedLayoutShortcutPolicy.same($0, key) } == true }
                    && !configuration.shortcuts.contains(binding)
            }) {
                statusMessage = "Conflicts with Window Switcher. Choose another shortcut."
                return false
            }
            let previous = configuration
            let changes = ConfigurationChangeSet.between(previous, validated)
            let gapChanged = validated.bentoInnerGap != previous.bentoInnerGap
            let presentationChanged = validated.tabbedStripPresentation != previous.tabbedStripPresentation
            configuration = validated
            if validated.windowMotion == .instant && approvedGlide { revokeGlide() }
            applyRuntimeConfiguration(changes)
            if effectiveWindowMotion == .spring,
               previous.windowMotion != validated.windowMotion || changes.contains(.applicationRules) {
                springMotion?.prepare()
            }
            scheduleConfigurationSave()
            statusMessage = nil
            refreshSavedLayoutActions()
            if !previous.keyboardShortcutsEnabled && validated.keyboardShortcutsEnabled { workspaceResumed?() }
            if gapChanged {
                if paneGapBeforeRelayout == nil { paneGapBeforeRelayout = previous.bentoInnerGap }
                paneGapRelayoutPending = true
                schedulePaneGapRelayout()
            }
            if presentationChanged { refreshActiveWindows(force: false) }
            return true
        } catch {
            statusMessage = error.localizedDescription
            return false
        }
    }

    private func schedulePaneGapRelayout() {
        guard paneGapRelayoutTask == nil, !isShutDown else { return }
        let sleep = paneGapRelayoutSleep
        paneGapRelayoutTask = Task { @MainActor [weak self] in
            do { try await sleep(.milliseconds(75)) } catch { return }
            guard let self, !Task.isCancelled, !self.isShutDown else { return }
            self.paneGapRelayoutTask = nil
            if !self.applyPendingPaneGap() { self.schedulePaneGapRelayout() }
        }
    }

    private var canRelayoutPaneGap: Bool {
        !isShutDown && !primaryButtonIsPressed()
            && !isStabilizingSpace && activeBentoDrag == nil && !dragSnap.isGestureActive
            && !dividerResize.isDragging && !linkedResize.isResizing
            && tabbedTasks.isEmpty && settlementTasks.isEmpty
            && windowEventTask == nil && pendingWindowEvents.isEmpty
    }

    /// One latest value, with no queued placements behind a gesture or a slow app.
    private func applyPendingPaneGap() -> Bool {
        guard paneGapRelayoutPending else { return true }
        guard canRelayoutPaneGap else { return false }
        paneGapBeforeRelayout = nil
        refreshActiveWindows(force: true, relayoutPaneGap: true)
        // An unsuccessful inventory or placement retains the request. Ordinary
        // refreshes retry it; do not poll an unavailable application every 75 ms.
        return true
    }

    private func completePendingPaneGapIfApplied() {
        guard paneGapRelayoutPending, paneGapBeforeRelayout == nil,
              tabbedTasks.isEmpty else { return }
        let gap = configuration.bentoInnerGap
        guard sessionStore.sessions.values.allSatisfy({ session in
            switch session.mode {
            case .manual, .linked, .tabbed: return true
            case .bento:
                return !session.automaticWritesSuspended && session.bentoState.metrics.paneGap == gap
            }
        }) else { return }
        paneGapRelayoutPending = false
    }

    func assign(shortcut: KeyboardShortcut?, to action: WindowAction) {
        updateConfiguration { configuration in
            if let index = configuration.shortcuts.firstIndex(where: { $0.action == action }) {
                configuration.shortcuts[index].shortcut = shortcut
            } else {
                configuration.shortcuts.append(.init(action: action, shortcut: shortcut))
            }
        }
    }

    func setShortcutCaptureActive(_ isActive: Bool) {
        isShortcutCaptureActive = isActive
        if isActive { workspaceInterrupted?(false); workspaceShortcutChanged?() }
        isActive ? shortcuts.suspend() : shortcuts.resume()
        syncLayoutWheelMonitoring()
        if !isActive { workspaceResumed?() }
    }

    private func syncLayoutWheelMonitoring() {
        if hasAccessibilityPermission, !isShortcutCaptureActive {
            layoutWheel.resume()
        } else {
            layoutWheel.suspend(reason: isShortcutCaptureActive ? .shortcutRecording : .permissionUnavailable)
        }
    }

    func flushConfiguration() {
        configurationSaveTask?.cancel()
        configurationSaveTask = nil
        persistConfiguration()
    }

    func shutdown() {
        settingsForeground.clear()
        stopWindowVisuals()
        savedLayoutActions.stop()
        displayTriggerRuntime?.stop()
        displayChangeHoldTask?.cancel()
        focusWarningTask?.cancel()
        savedLayoutApplier?.stop()
        cancelPaneApplicationRequest()
        for id in Array(completedRequestFocus.keys) { releaseCompletedRequestFocus(id) }
        paneApplicationArrivalGuards.removeAll()
        cancelPendingFocusRestore(on: nil, remembersPeers: false)
        for pid in Array(launchDiscoveries.keys) { endLaunchDiscovery(pid, reason: "shutdown") }
        guard !isShutDown else { return }
        paneGapRelayoutTask?.cancel()
        paneGapRelayoutTask = nil
        paneGapRelayoutPending = false
        absenceConfirmationTask?.cancel()
        arrivalSweepTask?.cancel()
        desktopArrivalTask?.cancel()
        for transfer in pendingDisplayTransfers.values { transfer.retry.cancel() }
        pendingDisplayTransfers.removeAll()
        replayedTransferFrames.removeAll()
        confirmedOverhangs.removeAll()
        tabbedCurtainRecheckTask?.cancel()
        // A new process cannot tell which windows Focus mode minimized.
        let peers = sessionStore.retainedSessionIDs.reduce(into: Set<WindowID>()) { ids, id in
            if let session = sessionStore.retainedSession(id) { ids.formUnion(session.excludedFocusWindowIDs) }
        }
        if !peers.isEmpty { _ = coordinator.restoreFocusDropPeers(peers) }
        // A held divider can roll back to pane frames. Finish that rollback
        // before restoring the windows' Native entry frames.
        dividerResize.hideAndCancel()
        for (displayID, session) in sessionStore.sessions where session.mode == .tabbed {
            if let display = system.display(id: displayID),
               let windows = try? observeVisibleWindows() {
                _ = coordinator.applyPlacements(
                    tabbedRestorationPlacements(baselineFrames: session.tabbedBaselineFrames, on: display, windows: windows),
                    recordHistory: false
                )
            }
        }
        tabbedTasks.values.forEach { $0.cancel() }
        tabbedFocusTask?.cancel()
        tabbedResizeReleaseTask?.cancel()
        allTabbedOverlays.forEach {
            $0.hide()
            $0.acceptsTabDrags = true
        }
        isShutDown = true
        tabbedOverlays.removeAll()
        spacePanelOverlays.removeAll()
        spacePanelCorrections.removeAll()
        #if DEBUG
        tracePendingArrivals("arrival_dropped", reason: "shutdown")
        #endif
        pendingWindowArrivals.removeAll()
        applicationRecoveryPendingWindows.removeAll()
        applicationRecoveryFrameEventPIDs.removeAll()
        for token in notificationTokens {
            for center in notificationCenters { center.removeObserver(token) }
        }
        notificationTokens.removeAll()
        notificationCenters.removeAll()
        actionVerificationTask?.cancel()
        flushConfiguration()
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        applicationRecoveryTask?.cancel()
        applicationRecoveryTask = nil
        applicationRecoveryDeadline = nil
        permissionPollTask?.cancel()
        windowEventTask?.cancel()
        pendingBentoFocusCheck = false
        spaceStabilizationTask?.cancel()
        displayRefreshDebouncer.cancel()
        settlementTasks.values.forEach { $0.cancel() }
        system.stopDisplayReconfigurationMonitoring()
        // After the last frame writes above, so none is left to restore.
        system.restoreEnhancedUserInterfaceBeforeQuit()
        system.stopWindowObservation()
        layoutWheel.stop()
        shortcuts.stop()
        sharedGestureEvents.stop()
        dragSnap.stop()
        titleBarDoubleClick.stop()
        linkedResize.stop()
        // Last, because the end of a drag refreshes the effects.
        focusFrame.stop()
        resultPill?.hide()
        resultPill = nil
        automaticResultPills.values.forEach { $0.hide() }
        automaticResultPills.removeAll()
    }

    private func scheduleConfigurationSave() {
        guard configurationLoadError == nil else { return }
        configurationNeedsSave = true
        configurationSaveTask?.cancel()
        configurationSaveTask = Task { @MainActor [clock, weak self] in
            try? await clock.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.configurationSaveTask = nil
            self?.persistConfiguration()
        }
    }

    private func persistConfiguration() {
        guard configurationLoadError == nil, configurationNeedsSave else { return }
        let interval = Self.signposter.beginInterval("saveConfiguration")
        defer { Self.signposter.endInterval("saveConfiguration", interval) }
        do {
            // Other settings are saved also when the presets cannot be. The
            // wheel then waits for the next save, at the latest when BetterTile quits.
            let begun = commandSettings.beginSave(configuration, over: store)
            try store.save(begun.configuration)
            guard begun.isComplete else { return }
            commandSettings.finishSave()
            configurationNeedsSave = false
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func applyRuntimeConfiguration(_ changes: ConfigurationChangeSet) {
        if !changes.isDisjoint(with: [.shortcuts, .layoutWheel]) { workspaceShortcutChanged?() }
        let interval = Self.signposter.beginInterval("applyConfiguration")
        defer { Self.signposter.endInterval("applyConfiguration", interval) }
        if !changes.isDisjoint(with: [.snapping, .bentoGeometry, .applicationRules, .overlayAppearance, .overlayCapture]) {
            dragSnap.configuration = configuration
        }
        if !changes.isDisjoint(with: [.layoutWheel, .overlayAppearance, .overlayCapture]) {
            layoutWheel.configuration = configuration
        }
        if !changes.isDisjoint(with: [.linkedResize, .applicationRules]) {
            linkedResize.configuration = configuration
        }
        if !changes.isDisjoint(with: [.snapping, .linkedResize]) {
            syncSharedGestureMonitoring()
        }
        if !changes.isDisjoint(with: [.divider, .bentoGeometry, .overlayAppearance]) {
            dividerResize.configuration = configuration
        }
        if changes.contains(.overlayCapture) {
            allTabbedOverlays.forEach { $0.showsOverlaysInScreenRecordings = configuration.showsOverlaysInScreenRecordings }
        }
        if changes.contains(.resultPills) {
            hideSuppressedResultPills()
        }
        if effectiveWindowMotion == .instant || changes.contains(.overlayCapture) {
            springMotion?.finish()
        }
        if changes.contains(.focusHalo) {
            applyFocusEffects()
        }
        if changes.contains(.overlayCapture) {
            focusHalo.presenter.showsInScreenRecordings = configuration.showsOverlaysInScreenRecordings
            focusFrame.presenter.showsInScreenRecordings = configuration.showsOverlaysInScreenRecordings
        }
        if changes.contains(.overlayAppearance) {
            allTabbedOverlays.forEach { $0.overlayAppearance = configuration.overlayAppearance }
            resultPill?.overlayAppearance = configuration.overlayAppearance
        }
        if changes.contains(.shortcuts) {
            shortcuts.isEnabled = runsActionRegistration && configuration.keyboardShortcutsEnabled
            shortcuts.update(bindings: configuration.shortcuts)
        }
        if changes.contains(.titleBar) {
            titleBarDoubleClick.isEnabled = configuration.doubleClickTitleBarToMaximize
        }
        if changes.contains(.applicationRules) {
            titleBarDoubleClick.applicationRules = configuration.applicationRules
            refreshActiveWindows(force: true)
        }
        if changes.contains(.accessibilityWrites) {
            system.enhancedUserInterfacePolicy = configuration.enhancedUserInterfacePolicy
        }
        if changes.contains(.workArea) {
            system.leavesSpaceForDock = configuration.leavesSpaceForDock
            scheduleDisplayRefresh()
        }
        if changes.contains(.activationPolicy) {
            applyDockPolicy()
        }
        if changes.contains(.menuBarIcon) {
            setMenuBarItemsVisible(MenuBarItemVisibility(configuration))
        }
        if !changes.isDisjoint(with: [.divider, .bentoGeometry, .linkedResize]) {
            refreshDividerBoundaries()
        }
    }

    private func syncSharedGestureMonitoring() {
        let hasChooser = paneApplicationPopover != nil || tabbedOverlays.values.contains(where: \.hasLayoutGallery)
        let observesRequests = paneApplicationRequest != nil
            || !completedRequestFocus.isEmpty
        // A click can raise a window above its border without another event.
        let watchesBorder = configuration.focusEffects.showsBorder
        dragSnap.observesChooserMouseDown = hasChooser || observesRequests || watchesBorder
        dragSnap.observesRequestMouseSequence = paneApplicationRequest != nil
        guard !isShutDown, hasAccessibilityPermission,
              configuration.snappingEnabled || configuration.linkedResizeEnabled || hasChooser || observesRequests
                || watchesBorder
        else {
            sharedGestureEvents.stop()
            setUsesSharedGestureEvents(false)
            return
        }
        setUsesSharedGestureEvents(sharedGestureEvents.start())
    }

    private func setUsesSharedGestureEvents(_ enabled: Bool) {
        dragSnap.setUsesSharedGestureEvents(enabled)
        linkedResize.setUsesSharedGestureEvents(enabled)
    }

    private func applyDockPolicy() {
        guard !isShutDown else { return }
        NSApp.setActivationPolicy(configuration.showDockIcon ? .regular : .accessory)
        // Launch already applied the Finder icon and told the Dock tile plug-in. A new Dock icon
        // needs only the running app's picture.
        if configuration.showDockIcon { AppIconStyle.selected().showInDock() }
    }

    func installWorkspaceTriggers(center: NotificationCenter = .default,
                                  workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard !isShutDown else { return }
        for candidate in [center, workspaceCenter] where !notificationCenters.contains(where: { $0 === candidate }) {
            notificationCenters.append(candidate)
        }
        notificationTokens.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.workspaceRuntime?.dockMayResize()
                self.scheduleDisplayRefresh()
            }
        })
        notificationTokens.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.titleBarDoubleClick.refreshSystemPolicy()
                guard self.refreshPermission(recoverWindows: false) else { return }
                self.refreshActiveWindows(force: true)
            }
        })
        notificationTokens.append(center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.layoutWheel.handleApplicationDeactivated()
                self.flushConfiguration()
            }
        })
        // A flight can still contain a picture of the hidden app. Do not
        // wait for the next layout pass or the landing read to retire it.
        notificationTokens.append(workspaceCenter.addObserver(
            forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = application?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                self.stopWindowVisuals()
                if let pid { self.focusFrame.applicationHidden(pid) }
            }
        })
        let topologyNames: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didWakeNotification,
        ]
        for name in topologyNames {
            notificationTokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                // Read on the posting turn: the application's state is the state at launch.
                let launched = name == NSWorkspace.didLaunchApplicationNotification ? application.map { LaunchedApplication($0) } : nil
                let quitPID = name == NSWorkspace.didTerminateApplicationNotification ? application?.processIdentifier : nil
                #if DEBUG
                if let launched, MainActor.assumeIsolated({ ArrivalTrace.shared.isEnabled }) {
                    MainActor.assumeIsolated { ArrivalTrace.shared.record("app_launch_notification", pid: launched.processIdentifier,
                        outcome: launched.isManaged ? "managed" : "not_managed") }
                }
                #endif
                Task { @MainActor in
                    guard let self, !self.isShutDown else { return }
                    self.workspaceRuntime?.dockMayResize()
                    switch name {
                    case NSWorkspace.didLaunchApplicationNotification: self.handleApplicationLaunch(launched)
                    case NSWorkspace.didTerminateApplicationNotification: self.handleApplicationTermination(processIdentifier: quitPID)
                    default: self.handleApplicationTopologyChange(waking: name == NSWorkspace.didWakeNotification)
                    }
                }
            })
        }
        // Each sleep allows one wake Apply, even though a wake sends two notifications. Display changes
        // during sleep are held until the wake.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            notificationTokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isShutDown else { return }
                    self.handleDisplayChange(.sleep)
                    self.displayTriggerRuntime?.sleeping()
                }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            notificationTokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isShutDown else { return }
                    self.handleDisplayChange(.wake)
                    self.displayTriggerRuntime?.wake()
                }
            })
        }
        // A user may go straight from System Settings to the newly allowed
        // app without bringing BetterTile to the front.
        notificationTokens.append(workspaceCenter.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification,
                                                                object: nil, queue: .main) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.apple.systempreferences" else { return }
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.refreshPermission(recheckApplications: true)
            }
        })
        // After a wake at the lock screen, a different app becoming active means the user unlocked.
        notificationTokens.append(workspaceCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = application?.bundleIdentifier
            let processIdentifier = application?.processIdentifier
            // The observer runs on the main queue. Record intent before a queued
            // placement continuation can raise or finish the request.
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                if let application, application.processIdentifier != getpid(), application.activationPolicy == .regular {
                    self.settingsForeground.otherAppActivated()
                }
                self.handleDisplayChangeApplicationActivation(bundleID: bundleID)
                self.displayTriggerRuntime?.applicationActivated(bundleID: bundleID)
                self.requestApplicationActivated(bundleID, processIdentifier: processIdentifier)
            }
        })
        notificationTokens.append(workspaceCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                self.handleDisplayChange(.sessionResigned)
                self.displayTriggerRuntime?.sessionResigned()
            }
        })
        notificationTokens.append(workspaceCenter.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                self.handleDisplayChange(.sessionBecameActive)
                self.displayTriggerRuntime?.sessionBecameActive()
            }
        })
        notificationTokens.append(workspaceCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsForeground.changingSpace() }
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.beginActiveSpaceStabilization()
            }
        })
        notificationTokens.append(workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let managed = app.map { $0.processIdentifier != getpid() && $0.activationPolicy == .regular && !$0.isHidden } ?? false
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.handleApplicationActivation(fromManagedApplication: managed)
            }
        })
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.watchdog()
            }
        }
        timer.tolerance = 2.5
        RunLoop.main.add(timer, forMode: .common)
        watchdogTimer = timer
    }

    /// A launched application's first window usually exists before its
    /// observer is installed, so no creation notification follows, and the
    /// launch sweep is the only prompt read. That sweep can omit the window: the
    /// window server can list it as not on screen yet. Launch discovery then
    /// reads that one application again, on a bounded schedule, until its first
    /// ordinary window shows. See `LaunchDiscoverySchedule`.
    func handleApplicationLaunch(_ launch: LaunchedApplication?) {
        refreshApplicationTopology(retiring: launch?.processIdentifier)
        guard let launch, launch.isManaged else { return }
        startLaunchDiscovery(launch.processIdentifier)
    }

    /// Retires only the quitting process's arrivals and discovery. Arrivals and
    /// discoveries of other applications keep their own deadlines.
    func handleApplicationTermination(processIdentifier: Int32?) {
        guard !isShutDown else { return }
        stopWindowVisuals()
        if let processIdentifier, processIdentifier == menuForeground?.processIdentifier { menuForeground = nil }
        if let processIdentifier { forgetUnreturnedFocusPeers(ofProcess: processIdentifier) }
        refreshApplicationTopology(retiring: processIdentifier)
    }

    /// Wake, and any topology change without a process, starts over: every
    /// pending arrival and launch discovery ends, and the forced refresh (after
    /// a wake, the display hold's own sweeps) reads every application again.
    func handleApplicationTopologyChange(waking: Bool = false) {
        guard !isShutDown else { return }
        if waking {
            handleDisplayChange(.wake)
            dragSnap.cancel()
            layoutWheel.cancel(reason: .waking)
        }
        #if DEBUG
        tracePendingArrivals("arrival_dropped", reason: "application_topology_refresh")
        #endif
        if !isHoldingDisplayChange { pendingWindowArrivals.removeAll() }
        for pid in Array(launchDiscoveries.keys) { endLaunchDiscovery(pid, reason: "topology_reset") }
        refreshApplicationTopologyNow()
    }

    private func refreshApplicationTopology(retiring processIdentifier: Int32?) {
        guard !isShutDown else { return }
        if let processIdentifier {
            pendingWindowArrivals.removeAll { $0.processIdentifier == processIdentifier }
            endLaunchDiscovery(processIdentifier, reason: "application_launched_or_quit")
        }
        refreshApplicationTopologyNow()
        // The forced refresh does not discharge arrivals; their own passes continue.
        if !pendingWindowArrivals.isEmpty, !isHoldingDisplayChange {
            pendingWindowEvents.recordTopologyChange()
            schedulePendingWindowEvents()
        }
    }

    private func refreshApplicationTopologyNow() {
        savedLayoutInventoryRevision &+= 1
        system.refreshApplicationObservers(repairingAccess: false)
        dividerResize.hideAndCancel()
        refreshActiveWindows(force: true)
        refreshPaneApplicationWindowChoices()
    }

    private struct LaunchDiscovery {
        /// Scheduled turns so far, deferred ones included. Bounds the schedule.
        var turns = 0
        /// Reads of the application so far, scheduled and focus-requested.
        var reads = 0
        /// Reads that a focus change requested. They do not use up scheduled turns.
        var focusReads = 0
        var lastFocusRead: BetterTileClock.Instant?
        var task: Task<Void, Never>?
        var focusTask: Task<Void, Never>?
    }
    private var launchDiscoveries: [Int32: LaunchDiscovery] = [:]
    var hasLaunchDiscovery: Bool { !launchDiscoveries.isEmpty }

    private var placesNewWindows: Bool {
        sessionStore.containsActiveSession { $0.mode == .bento || $0.mode == .tabbed }
    }

    private nonisolated static func isOrdinary(_ window: WindowSnapshot) -> Bool { window.isEligible && !window.isFloating }

    private func startLaunchDiscovery(_ pid: Int32) {
        guard !isShutDown, hasAccessibilityPermission, placesNewWindows,
              system is any LaunchedApplicationReading, launchDiscoveries[pid] == nil,
              // The launch sweep just recorded these windows.
              !observedRuleWindows.contains(where: { $0.processIdentifier == pid && Self.isOrdinary($0) })
        else { return }
        #if DEBUG
        arrivalTrace.record("launch_discovery_started", pid: pid, reason: "application_launch_sweep_omitted_window")
        #endif
        launchDiscoveries[pid] = LaunchDiscovery()
        scheduleLaunchDiscovery(pid, after: LaunchDiscoverySchedule.delay(beforeTurn: 0))
    }

    private func scheduleLaunchDiscovery(_ pid: Int32, after delay: Duration?) {
        guard var discovery = launchDiscoveries[pid] else { return }
        guard let delay else {
            // The last scheduled read may have fallen inside a long
            // linked resize. Include that app in the release inventory.
            if linkedResize.isResizing { pendingWindowEvents.recordTopologyChange() }
            endLaunchDiscovery(pid, reason: "bound_reached")
            return
        }
        discovery.task?.cancel()
        let clock = clock
        discovery.task = Task { @MainActor [weak self] in
            try? await clock.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.launchDiscoveries[pid]?.task = nil
            self.launchDiscoveries[pid]?.turns += 1
            guard self.launchDiscoveryRead(pid) else { return }
            self.scheduleLaunchDiscovery(pid, after: LaunchDiscoverySchedule.delay(beforeTurn: self.launchDiscoveries[pid]?.turns ?? .max))
        }
        launchDiscoveries[pid] = discovery
    }

    /// A focus change of the application can mean that its window just showed.
    /// Such reads are coalesced, at most one per `LaunchDiscoverySchedule.focusReadInterval`
    /// and `focusReadLimit` in all, and leave the scheduled turns untouched.
    private func requestLaunchDiscoveryFocusRead(_ pid: Int32) {
        guard var discovery = launchDiscoveries[pid], discovery.focusTask == nil,
              discovery.focusReads < LaunchDiscoverySchedule.focusReadLimit else { return }
        let clock = clock
        let earliest = discovery.lastFocusRead.map { $0.advanced(by: LaunchDiscoverySchedule.focusReadInterval) }
        let delay = earliest.map { max(.zero, clock.now.duration(to: $0)) } ?? .zero
        discovery.focusTask = Task { @MainActor [weak self] in
            if delay > .zero { try? await clock.sleep(for: delay) } else { await Task.yield() }
            guard !Task.isCancelled, let self, self.launchDiscoveries[pid] != nil else { return }
            self.launchDiscoveries[pid]?.focusTask = nil
            self.launchDiscoveries[pid]?.focusReads += 1
            self.launchDiscoveries[pid]?.lastFocusRead = clock.now
            self.launchDiscoveryRead(pid, isScheduled: false)
        }
        launchDiscoveries[pid] = discovery
    }

    private func endLaunchDiscovery(_ pid: Int32, reason: String) {
        guard let discovery = launchDiscoveries.removeValue(forKey: pid) else { return }
        discovery.task?.cancel()
        discovery.focusTask?.cancel()
        #if DEBUG
        arrivalTrace.record("launch_discovery_ended", pid: pid, outcome: "\(discovery.reads)_reads", reason: reason)
        #endif
    }

    /// One discovery read of the application, unless something defers it.
    /// - Parameter isScheduled: Only a scheduled turn may ask for a complete
    ///   inventory, so one launch without exact identities causes at most one
    ///   such inventory per scheduled turn (`LaunchDiscoverySchedule.delays`).
    /// - Returns: Whether discovery continues.
    @discardableResult
    func launchDiscoveryRead(_ pid: Int32, isScheduled: Bool = true) -> Bool {
        guard launchDiscoveries[pid] != nil else { return false }
        guard !isShutDown, hasAccessibilityPermission, placesNewWindows,
              let reader = system as? any LaunchedApplicationReading else {
            endLaunchDiscovery(pid, reason: "not_placing_windows")
            return false
        }
        // What defers the event pass defers the read, and so does Saved Layout
        // Apply; their own sweeps observe the window. A pending creation of this
        // application owns its window until its own readiness deadline.
        guard !defersWindowEventWork, savedLayoutApplier?.ownedDisplayID == nil,
              !pendingWindowArrivals.contains(where: { $0.processIdentifier == pid }) else { return true }
        launchDiscoveries[pid]?.reads += 1
        let result = reader.readLaunchedApplication(processIdentifier: pid)
        #if DEBUG
        arrivalTrace.record("launch_discovery_read", pid: pid, outcome: {
            switch result {
            case .windows: "windows"; case .notReady: "not_ready"; case .unavailable: "unavailable"
            case .needsCompleteInventory: "needs_complete_inventory"
            }
        }())
        #endif
        switch result {
        case .unavailable:
            endLaunchDiscovery(pid, reason: "application_unavailable")
            return false
        case .notReady:
            return true
        case .needsCompleteInventory:
            // Without an exact identity the read places nothing. The inventory's ordinary
            // filter decides, and ends discovery when it sees the window.
            if isScheduled { requestCompleteInventoryForDiscovery() }
            return true
        case let .windows(windows):
            // Decided by each window's current state: a window first read as
            // floating or not yet eligible counts once it is ordinary.
            let ordinary = windows.filter { Self.isOrdinary($0) }
            guard !ordinary.isEmpty else { return true }
            placeDiscoveredWindows(ordinary)
            return launchDiscoveries[pid] != nil
        }
    }

    /// A gesture, a display hold or a Space change defers window-event passes
    /// and launch discovery reads alike.
    var isWindowGestureActive: Bool {
        activeBentoDrag != nil || isPointerHoldingWindow
    }

    /// The part of a window gesture that lasts until the user lets go.
    var isPointerHoldingWindow: Bool {
        dragSnap.isGestureActive || dividerResize.isDragging || linkedResize.isResizing
    }

    private var defersWindowEventWork: Bool {
        isWindowGestureActive || isStabilizingSpace || isHoldingDisplayChange
    }

    /// Hands discovery's window to a complete inventory: the arrival delay, as
    /// for a created arrival, unless a failed inventory's backoff owns the retry.
    /// A request while a topology pass is queued joins that pass.
    private func requestCompleteInventoryForDiscovery() {
        pendingWindowEvents.recordTopologyChange()
        let backoff = windowEventRetryBackoff.delay
        schedulePendingWindowEvents(after: backoff > WindowEventRetryBackoff.initialDelay ? backoff : .milliseconds(8))
    }

    /// The conditions under which a window read on its own may join the last
    /// complete inventory. Otherwise peers' cached frames can be stale, for
    /// example a native snap whose frame event is still queued, and the
    /// window must go through a complete inventory. Created-window reads and
    /// launch discovery share them.
    private var canPlaceFromCachedRead: Bool {
        pendingWindowEvents.frameEventWindowIDs.isEmpty && !pendingBentoFocusCheck
            && pendingRestoredWindowDeadlines.isEmpty && applicationRecoveryPendingWindows.isEmpty
            && applicationRecoveryFrameEventPIDs.isEmpty && system.unresponsiveApplicationRecoveryDeadlines.isEmpty
            && windowEventRetryBackoff.delay == WindowEventRetryBackoff.initialDelay
    }

    /// Places a launched application's window from its own read, as a created
    /// window's targeted read does, then lets one complete inventory validate it.
    /// When the cache may be stale, a complete inventory places it instead, after
    /// the queued frame events are classified, and ends discovery when it sees it.
    private func placeDiscoveredWindows(_ windows: [WindowSnapshot]) {
        guard canPlaceFromCachedRead, let reader = system as? any CreatedWindowReading,
              let merged = reader.cachedVisibleWindows(adding: windows) else {
            #if DEBUG
            for window in windows { arrivalTrace.record("launch_discovery_deferred_to_inventory", pid: window.processIdentifier,
                windowID: window.id, reason: canPlaceFromCachedRead ? "cache_unavailable" : "pending_events_or_recovery") }
            #endif
            requestCompleteInventoryForDiscovery()
            return
        }
        recordObservedWindows(merged, observation: system.nativeDesktopObservation())
        do {
            placesCreatedWindowsInThisTurn = true
            defer { placesCreatedWindowsInThisTurn = false }
            refreshActiveWindows(force: false, windows: merged)
        }
        pendingWindowEvents.recordTopologyChange()
        schedulePendingWindowEvents()
    }

    /// Any read that shows the application's first ordinary window ends its discovery.
    private func endLaunchDiscoveries(satisfiedBy windows: [WindowSnapshot]) {
        guard !launchDiscoveries.isEmpty else { return }
        for pid in Array(launchDiscoveries.keys) where windows.contains(where: {
            $0.processIdentifier == pid && Self.isOrdinary($0)
        }) {
            endLaunchDiscovery(pid, reason: "window_observed")
        }
    }

    private var displayChangeWorkspaceIsActive = true
    private var displayChangeScreenWasLocked = false
    private var displayChangeLastLockCheck: TimeInterval = -.infinity
    private var displayHoldTabbedHandoffs: [UUID: LayoutSession] = [:]
    private struct DisplayHoldRecovery {
        var owner: LayoutSession
        /// The frames a Manual recovery restores, in the coordinates of `reference`.
        var frames: [WindowID: BTRect]
        /// Other frames that this transaction wrote. A window at none of these
        /// frames, nor at its restoration frame, changed during the hold.
        var written: [WindowID: [BTRect]]
        /// The display frame when `frames` and `written` were recorded.
        var reference: BTRect?
        var participants: [WindowID: Int32]
        let restoreRevision: UInt64?
        var didRecoverDisplay: (@MainActor () -> Void)?
    }
    private var displayHoldRecoveries: [DisplayID: DisplayHoldRecovery] = [:]
    /// Display frames from the last refresh outside a hold. A gesture's
    /// baseline was recorded in these coordinates.
    private var settledDisplayFrames: [DisplayID: BTRect] = [:]
    private var displayHoldFloatRetries: [DisplayID: (DesktopSessionID, Set<WindowID>)] = [:]
    private struct DeferredTabbedExit {
        var owner: DesktopSessionID
        var destination: LayoutMode
        var focus: WindowID?
    }
    private var deferredTabbedExits: [DisplayID: DeferredTabbedExit] = [:]
    private var tabbedExitRequests: [DisplayID: UUID] = [:]

    private static func isLockApplication(_ bundleID: String?) -> Bool {
        bundleID == DisplayTriggerRuntime.loginWindowBundleID || bundleID == "com.apple.ScreenSaver.Engine"
    }
    var displayChangeScreenIsLocked: () -> Bool = {
        BetterTileModel.isLockApplication(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    func handleDisplayChangeApplicationActivation(bundleID: String?) {
        guard displayChangeWorkspaceIsActive else { return }
        if Self.isLockApplication(bundleID) || displayChangeScreenIsLocked() {
            displayChangeScreenWasLocked = true
            startDisplayChangeHold(.sessionResigned)
        } else if displayChangeScreenWasLocked {
            displayChangeScreenWasLocked = false
            startDisplayChangeHold(.sessionBecameActive)
        }
    }

    private var displayChangeTime: TimeInterval { displayChangeTime(after: .zero) }

    private func displayChangeTime(after delay: Duration) -> TimeInterval {
        if displayChangeTimeOrigin == nil { displayChangeTimeOrigin = clock.now }
        let elapsed = (clock.now - displayChangeTimeOrigin! + delay).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    func handleDisplayReconfiguration(_ flags: CGDisplayChangeSummaryFlags) {
        let displayChangeFlags: CGDisplayChangeSummaryFlags = [.addFlag, .removeFlag, .enabledFlag, .disabledFlag,
                                                               .mirrorFlag, .unMirrorFlag]
        if !flags.contains(.beginConfigurationFlag), !flags.isDisjoint(with: displayChangeFlags) {
            reconfigurationReportedDisplayChange = true
        }
        handleDisplayChange(flags.contains(.beginConfigurationFlag)
            ? .displayReconfigurationBegan : .displayReconfigurationEnded)
        scheduleDisplayRefresh()
    }

    func handleDisplayChange(_ event: DisplayChangeHold.Event) {
        guard !isShutDown else { return }
        if event == .sessionResigned { displayChangeWorkspaceIsActive = false }
        if event == .sessionBecameActive { displayChangeWorkspaceIsActive = true }
        if !isHoldingDisplayChange { displayHoldHasOtherCause = false }
        let tokenBefore = displayChangeHold.token
        let arrangement = system.displayArrangement()
        switch event {
        case .screenParametersChanged:
            // AppKit also posts this for unrelated reasons. Only a changed
            // arrangement starts or extends a hold.
            let reference = isHoldingDisplayChange ? heldDisplayArrangement : settledDisplayArrangement
            if arrangement != reference {
                startDisplayChangeHold(event)
                heldDisplayArrangement = arrangement
            }
        case .displayReconfigurationBegan:
            if displayChangeHold.pendingReconfigurationCount == 0 { reconfigurationStartArrangement = arrangement }
            startDisplayChangeHold(event)
        case .displayReconfigurationEnded:
            startDisplayChangeHold(event)
            if displayChangeHold.pendingReconfigurationCount == 0, let start = reconfigurationStartArrangement {
                reconfigurationStartArrangement = nil
                let reportedChange = reconfigurationReportedDisplayChange
                reconfigurationReportedDisplayChange = false
                // The callbacks reach the main actor late when it is busy, so the
                // begin can already see the new arrangement. Release only when the
                // displays also match the last settled arrangement and no end
                // reported an added, removed or mirrored display.
                if reportedChange || arrangement != start || arrangement != settledDisplayArrangement {
                    displayHoldHasOtherCause = true
                    heldDisplayArrangement = arrangement
                } else if !displayHoldHasOtherCause, !displayChangeScreenIsLocked() {
                    // Every reconfiguration ended where it began: nothing to wait for.
                    endUnchangedDisplayChangeHold()
                    return
                }
            }
        case .sleep, .wake, .sessionResigned, .sessionBecameActive:
            startDisplayChangeHold(event)
        }
        if displayChangeScreenIsLocked() {
            displayChangeScreenWasLocked = true
            // A hold start earlier in this call already restarted the event tap.
            startDisplayChangeHold(.sessionResigned, restartsEventTap: displayChangeHold.token == tokenBefore)
        }
    }

    /// Captures the pre-transition membership without reading AX during sleep
    /// or lock. A partial wake inventory cannot replace this base. Runs after
    /// gesture interruption, which restores a dragged tab to its pane. Only
    /// windows with a place in the layout count, floats included. Focus mode
    /// only adds to `windowIDs`, so it can keep windows that already left. An
    /// Adaptive desktop has no tree for its only window; outside Focus, which
    /// needs a tree, `windowIDs` is then exact.
    private func captureDisplayChangeExpectedWindows() {
        displayChangeExpectedWindows = sessionStore.sessions.values.reduce(into: Set<WindowID>()) { ids, session in
            let placed: Set<WindowID>
            switch session.mode {
            case .manual: return
            case .bento:
                let tree = session.bentoState.root.map { Set($0.windowIDs) } ?? session.windowIDs
                placed = tree.union(session.bentoState.floatingWindowIDs)
            case .tabbed:
                placed = (session.tabbedState?.windowIDs ?? []).union(session.tabbedState?.floatingWindowIDs ?? [])
            case .linked: placed = session.windowIDs
            }
            ids.formUnion(placed.subtracting(session.excludedFocusWindowIDs))
        }
    }

    private func endUnchangedDisplayChangeHold() {
        guard displayChangeHold.releaseUnchanged(token: displayChangeHold.token) != nil else { return }
        Self.bentoLog.debug("display hold released: arrangement unchanged")
        displayChangeHoldTask?.cancel()
        finishDisplayChangeHold(windows: try? observeVisibleWindows())
    }

    private func startDisplayChangeHold(_ event: DisplayChangeHold.Event, restartsEventTap: Bool = true) {
        workspaceInterrupted?(event == .sleep || event == .sessionResigned || displayChangeScreenWasLocked)
        if !isHoldingDisplayChange {
            displayChangeExpectedWindows = nil
            heldDisplayArrangement = system.displayArrangement()
        }
        if event != .displayReconfigurationBegan, event != .displayReconfigurationEnded { displayHoldHasOtherCause = true }
        if event == .sessionResigned { displayChangeLastLockCheck = displayChangeTime }
        displayChangeHold.receive(event, at: displayChangeTime)
        displayChangeUserOverrides.removeAll()
        // A press the shared event tap received before this hold can still wait
        // in its main-queue delivery. Restarting the tap retires that generation,
        // so the old press is dropped; a new press reaches the new generation.
        let restartsEventTap = restartsEventTap && sharedGestureEvents.isUsingEventTap
        if restartsEventTap { sharedGestureEvents.stop() }
        interruptGesturesForDisplayChange()
        if restartsEventTap { setUsesSharedGestureEvents(sharedGestureEvents.start()) }
        if displayChangeExpectedWindows == nil,
           [.sleep, .wake, .sessionResigned, .sessionBecameActive].contains(event) {
            captureDisplayChangeExpectedWindows()
        }
        Self.bentoLog.debug("display hold started: \(event.rawValue, privacy: .public)")
        displayChangeHoldTask?.cancel()
        windowEventTask?.cancel()
        windowEventTask = nil
        cancelPendingFocusRestore(on: nil)
        applicationRecoveryTask?.cancel()
        applicationRecoveryTask = nil
        applicationRecoveryDeadline = nil
        for (display, taskID) in tabbedTaskIDs {
            if let owner = sessionStore.session(for: display), !owner.automaticWritesSuspended {
                displayHoldTabbedHandoffs[taskID] = owner
            }
        }
        tabbedTasks.values.forEach { $0.cancel() }
        tabbedFocusTask?.cancel()
        tabbedResizeReleaseTask?.cancel()
        settlementTasks.values.forEach { $0.cancel() }
        settlementTasks.removeAll()
        spaceStabilizationTask?.cancel()
        isStabilizingSpace = false
        spaceStabilizationGeneration &+= 1
        pendingWindowEvents.recordTopologyChange()
        let token = displayChangeHold.token
        displayChangeHoldTask = Task { @MainActor [weak self, clock] in
            while !Task.isCancelled {
                guard let self, !self.isShutDown, self.displayChangeHold.token == token else { return }
                guard let delay = self.sampleDisplayChangeHold(token: token) else { return }
                try? await clock.sleep(for: delay)
            }
        }
    }

    private func recordDisplayChangeObservation(windows: [WindowSnapshot]? = nil) {
        guard !displayChangeHold.isWaitingForWakeOrUnlock else { return }
        // Past the limit, end the hold instead of starting another inventory.
        if windows == nil, settleOverdueDisplayChangeHold(cancellingSampler: true) { return }
        if let observed = windows ?? (try? observeVisibleWindows()) {
            recordObservedWindows(observed, observation: system.nativeDesktopObservation())
        }
        let connected = system.connectedDisplayIDs()
        for (id, overlay) in tabbedOverlays where !connected.contains(id) { overlay.hide() }
        pendingWindowEvents.recordTopologyChange()
    }

    /// Returns the next sample delay, or nil when only a new event can restart sampling.
    private func sampleDisplayChangeHold(token: UInt64) -> Duration? {
        let tick = Duration.milliseconds(250)
        guard displayChangeHold.isWaitingForWakeOrUnlock else {
            return sampleActiveDisplayChangeHold(token: token) ? nil : tick
        }
        // Only an active workspace can recover a missed unlock notification.
        guard displayChangeScreenWasLocked, displayChangeWorkspaceIsActive else { return nil }
        let lockInterval: TimeInterval = 2
        func lockCheckIsDue(after delay: Duration) -> Bool {
            displayChangeTime(after: delay) - displayChangeLastLockCheck >= lockInterval
        }
        if lockCheckIsDue(after: .zero) {
            displayChangeLastLockCheck = displayChangeTime
            if !displayChangeScreenIsLocked() {
                displayChangeScreenWasLocked = false
                startDisplayChangeHold(.sessionBecameActive)
                return nil
            }
        }
        // A display event can restart sampling between checks. Skip only ticks
        // that would fail the same elapsed-time test on the restarted schedule.
        var delay = Duration.seconds(lockInterval)
        while delay > tick, lockCheckIsDue(after: delay - tick) {
            delay -= tick
        }
        return delay
    }

    private func sampleActiveDisplayChangeHold(token: UInt64) -> Bool {
        guard isHoldingDisplayChange, displayChangeHold.token == token else { return true }
        // The limit is a time limit. Check it before the synchronous inventory,
        // which can take seconds when applications do not answer.
        if displayChangeHold.isPastLimit(at: displayChangeTime) {
            return settleOverdueDisplayChangeHold(cancellingSampler: false)
        }
        let windows = try? observeVisibleWindows()
        recordDisplayChangeObservation(windows: windows)
        let frames = windows.flatMap { observed -> [WindowID: BTRect]? in
            let required = (displayChangeExpectedWindows ?? []).subtracting(confirmedGoneWindowIDs)
                .subtracting(confirmedMinimizedWindowIDs.intersection(displayChangeActiveMinimizedWindows))
            let eligible = Set(observed.filter(\.isEligible).map(\.id))
            guard required.isSubset(of: eligible) else { return nil }
            return Dictionary(uniqueKeysWithValues: observed.map { ($0.id, $0.frame) })
        }
        guard displayChangeHold.sample(displaySignature: Set(system.displays()), windowFrames: frames,
                                       at: displayChangeTime, token: token) != nil else { return false }
        displayChangeHoldTask = nil
        finishDisplayChangeHold(windows: windows)
        return true
    }

    /// Ends a hold whose time limit has passed, without another inventory.
    private func settleOverdueDisplayChangeHold(cancellingSampler: Bool) -> Bool {
        guard displayChangeHold.isPastLimit(at: displayChangeTime),
              displayChangeHold.sample(displaySignature: [], windowFrames: nil, at: displayChangeTime,
                                       token: displayChangeHold.token) != nil else { return false }
        if cancellingSampler { displayChangeHoldTask?.cancel() }
        displayChangeHoldTask = nil
        finishDisplayChangeHold(windows: nil)
        return true
    }

    private func finishDisplayChangeHold(windows: [WindowSnapshot]?) {
        defer { workspaceResumed?() }
        settledDisplayArrangement = system.displayArrangement()
        // Every settlement path ends the wake readiness wait: quiet sampling,
        // the time limit and the early release of an unchanged arrangement.
        displayChangeExpectedWindows = nil
        displayChangeActiveMinimizedWindows.removeAll()
        reconfigurationStartArrangement = nil
        reconfigurationReportedDisplayChange = false
        displayChangeUserOverrides.removeAll()
        let reason = displayChangeHold.settledByLimit ? "limit" : "quiet"
        Self.bentoLog.debug("display hold settled: \(reason, privacy: .public)")
        // Restore and close events cancel deferred Tabbed removal. Apply any
        // remaining minimize evidence only after the inactive hold settles.
        let deferred = displayChangeDeferredMinimizedWindows.intersection(confirmedMinimizedWindowIDs)
        for id in deferred { sessionStore.removeMinimizedTabbedWindow(id) }
        displayChangeDeferredMinimizedWindows.removeAll()
        // Restore a returning display's saved mode before creating its first
        // session. Shortcut and Dock observation still resume after recovery.
        workspaceRuntime?.resumeBindings()
        let closed = confirmedGoneWindowIDs
        let minimized = confirmedMinimizedWindowIDs
        // A display hold can absorb the Space stabilization that normally
        // finishes the Settings return. Settle it before restoring window order.
        settingsForeground.settled()
        refreshActiveWindows(force: true, windows: windows, desktopTransition: true)
        confirmedGoneWindowIDs.formUnion(closed)
        confirmedMinimizedWindowIDs.formUnion(minimized)
        displayHoldTabbedHandoffs = displayHoldTabbedHandoffs.filter { tabbedTaskIDs.values.contains($0.key) }
        recoverAfterDisplayChange()
        let exits = deferredTabbedExits
        deferredTabbedExits.removeAll()
        for (display, exit) in exits where sessionStore.session(for: display)?.id == exit.owner {
            leaveTabbed(displayID: display, destination: exit.destination, focusedWindowID: exit.focus)
        }
        let retries = displayHoldFloatRetries
        displayHoldFloatRetries.removeAll()
        for (display, retry) in retries where sessionStore.session(for: display)?.id == retry.0 {
            retryAutomaticFloats(retry.1, on: display, deferrals: 0)
        }
        // Preserve lifecycle evidence for the ordinary sweep after the transition.
        pendingWindowEvents.recordTopologyChange()
        schedulePendingWindowEvents()
    }

    private func retainDisplayHoldRecovery(owner: LayoutSession, frames: [WindowID: BTRect],
                                           written: [WindowID: [BTRect]], reference: BTRect?,
                                           restoreRevision: UInt64? = nil, didRecoverDisplay: (@MainActor () -> Void)? = nil) {
        let participants = Dictionary(uniqueKeysWithValues: observedRuleWindows.filter {
            frames[$0.id] != nil
        }.map { ($0.id, $0.processIdentifier) })
        displayHoldRecoveries[owner.displayID] = DisplayHoldRecovery(owner: owner, frames: frames, written: written,
            reference: reference, participants: participants, restoreRevision: restoreRevision, didRecoverDisplay: didRecoverDisplay)
        tabbedCommittedLayouts.removeValue(forKey: owner.id)
    }

    /// A gesture recorded its baseline before the hold, in settled display coordinates.
    private func gestureReferenceFrame(on displayID: DisplayID) -> BTRect? {
        settledDisplayFrames[displayID] ?? system.display(id: displayID)?.frame
    }

    private func interruptGesturesForDisplayChange() {
        stopWindowVisuals()
        if let interrupted = dividerResize.interruptForDisplayChange(),
           let owner = sessionStore.session(for: interrupted.displayID) {
            retainDisplayHoldRecovery(owner: owner, frames: interrupted.frames,
                written: interrupted.applied.mapValues { [$0] }, reference: gestureReferenceFrame(on: interrupted.displayID))
        }
        // Native linked resizing writes neighbours from its own display link.
        // Stop it before its queued tick or release can write in the hold.
        if let interrupted = linkedResize.interruptForDisplayChange(),
           let owner = sessionStore.session(for: interrupted.displayID) {
            retainDisplayHoldRecovery(owner: owner, frames: interrupted.frames,
                written: interrupted.applied.mapValues { [$0] }, reference: gestureReferenceFrame(on: interrupted.displayID))
        }
        if let active = activeBentoDrag {
            var owner = active.layoutSession
            if let baseline = active.tabbedUndoBaseline {
                owner.tabbedState = baseline
                owner.windowIDs = baseline.windowIDs
                if let restored = sessionStore.commit(owner, replacing: owner.revision) { owner = restored }
            }
            activeBentoDrag = nil
            retainDisplayHoldRecovery(owner: owner, frames: active.transaction.baselineFrames,
                written: active.transaction.lastAppliedFrames.mapValues { [$0] },
                reference: gestureReferenceFrame(on: owner.displayID))
            replayBufferedBentoDragEvents()
        }
        // The model has relinquished ownership before the controller calls its
        // ordinary cancellation callback, so no gesture rollback can dispatch.
        dragSnap.cancel()
    }

    private func displayHoldDesktopIsCurrent(_ owner: LayoutSession) -> Bool {
        guard !isShutDown, hasAccessibilityPermission, !isStabilizingSpace,
              sessionStore.session(for: owner.displayID)?.id == owner.id else { return false }
        let observation = system.refreshNativeDesktopObservation()
        guard observation?.allowsAutomaticLayout(on: owner.displayID) != false else { return false }
        return observation?.currentSpace(on: owner.displayID) == owner.nativeSpaceID
    }

    private func recoverAfterDisplayChange() {
        let recoveries = displayHoldRecoveries
        displayHoldRecoveries.removeAll()
        for (displayID, recovery) in recoveries {
            let bindingsIntact = { @MainActor in
                guard let revision = recovery.restoreRevision else { return true }
                return self.validateSavedLayoutBindings(Set(recovery.frames.keys), asOf: revision)
            }
            guard !isHoldingDisplayChange,
                  var owner = sessionStore.session(for: displayID), owner.id == recovery.owner.id,
                  owner.mode == recovery.owner.mode, owner.bentoState == recovery.owner.bentoState,
                  owner.tabbedState == recovery.owner.tabbedState, !owner.automaticWritesSuspended,
                  displayHoldDesktopIsCurrent(owner),
                  let display = system.display(id: displayID),
                  let observed = try? observeVisibleWindows(), bindingsIntact() else { continue }
            let windows = (system.nativeDesktopObservation()?.windowsOnCurrentSpaces(observed) ?? observed)
                .filter { $0.displayID == displayID && $0.isEligible && !$0.isFloating }
            let currentIDs = Set(windows.map(\.id))
            guard recovery.participants.allSatisfy({ id, pid in
                windows.contains { $0.id == id && $0.processIdentifier == pid }
            }) else { continue }
            if owner.mode == .tabbed {
                tabbedCommittedLayouts.removeValue(forKey: owner.id)
                refreshActiveWindows(force: true)
                continue
            }
            let placements: [Placement]
            if owner.mode == .bento {
                placements = owner.bentoState.placements(in: display.visibleFrame).filter { currentIDs.contains($0.windowID) }
            } else {
                // Manual frames are absolute. Follow a moved display origin, and
                // write nothing on a display that changed size.
                let reference = recovery.reference ?? display.frame
                guard abs(reference.size.width - display.frame.size.width) < 0.5,
                      abs(reference.size.height - display.frame.size.height) < 0.5 else { continue }
                let dx = display.frame.minX - reference.minX, dy = display.frame.minY - reference.minY
                let current = Dictionary(windows.map { ($0.id, $0.frame) }) { first, _ in first }
                placements = recovery.frames.sorted { $0.key < $1.key }.compactMap { id, frame in
                    guard let now = current[id] else { return nil }
                    // Keep a frame that the user or macOS changed during the hold.
                    let ours = [frame] + (recovery.written[id] ?? [])
                    guard ours.contains(where: { $0.offsetBy(dx: dx, dy: dy).approximatelyEquals(now, tolerance: 2) }) else { return nil }
                    let target = frame.offsetBy(dx: dx, dy: dy).clamped(to: display.visibleFrame)
                    return target.approximatelyEquals(now, tolerance: 0.5) ? nil : Placement(windowID: id, frame: target)
                }
            }
            let token = displayChangeHold.token
            let revision = owner.revision
            let valid = { @MainActor in
                !self.isShutDown && self.displayChangeHold.token == token && !self.isHoldingDisplayChange
                    && self.sessionStore.isCurrent(owner.id, revision: revision, on: displayID)
                    && self.displayHoldDesktopIsCurrent(owner) && bindingsIntact()
                    && (recovery.restoreRevision == nil || windows.allSatisfy {
                        recovery.frames[$0.id] == nil || self.rule(for: $0).allowsBentoParticipation
                    })
            }
            // Every window can keep a newer frame; then nothing needs writing.
            let outcome: WindowMutationOutcome = placements.isEmpty ? .applied : coordinator.applyPlacements(placements,
                recordHistory: false, revalidateBeforeEachWrite: true, validating: valid)
            if outcome.isApplied {
                owner.recordProposedFrames(Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) }))
                if sessionStore.commit(owner, replacing: revision) != nil, bindingsIntact() { recovery.didRecoverDisplay?() }
            } else if valid() {
                suspendAutomaticBentoWrites(displayID: displayID, sessionID: owner.id,
                    error: "The interrupted layout could not be restored. Use Repair Layout.")
            }
        }
    }

    private func completeDisplayHoldTabbedHandoff(_ taskID: UUID, on displayID: DisplayID) {
        guard let owner = displayHoldTabbedHandoffs.removeValue(forKey: taskID),
              let retained = sessionStore.retainedSession(owner.id), retained.revision == owner.revision,
              !retained.automaticWritesSuspended else { return }
        tabbedCommittedLayouts.removeValue(forKey: owner.id)
        // Usually the post-hold transition owns this placement. If cancellation
        // completed later, that transition saw a busy display; resume it now.
        if !isHoldingDisplayChange, sessionStore.isActive(owner.id, on: displayID) { refreshActiveWindows(force: true) }
    }

    private func displayChangeAllowsLayout(on displayID: DisplayID) -> Bool {
        !isHoldingDisplayChange || displayChangeUserOverrides.contains(displayID)
    }

    private func releaseDisplayChangeHoldForUserAction(on displayID: DisplayID) {
        // Only a newer mode choice replaces a Tabbed exit in progress; `setMode`
        // records its own request. Other explicit actions keep the exit.
        displayHoldRecoveries.removeValue(forKey: displayID)
        savedLayoutApplier?.userActed(on: displayID)
        guard isHoldingDisplayChange else { return }
        // A shortcut can reach the replacement display before the hold settles.
        // Retain the absent screen's sessions before activating that target.
        let displays = system.displays()
        sessionStore.observeDisplays(displays)
        sessionStore.removeMissingDisplays(Set(displays.map(\.id)), at: displayChangeTime)
        forgetEndedTabbedSessions(displayIDs: displays.map(\.id))
        let firstOverride = displayChangeUserOverrides.insert(displayID).inserted
        if firstOverride, sessionStore.session(for: displayID)?.windowIDs.isEmpty != false {
            // Choose the carried mode before interpreting the shortcut. A
            // later restoration must not undo a snap planned as Manual.
            refreshActiveWindows(force: false)
        }
    }

    /// Coalesces Core Graphics and AppKit display notifications into the same
    /// refresh. AppKit remains the fallback when callback registration fails.
    func scheduleDisplayRefresh() {
        handleDisplayChange(.screenParametersChanged)
        layoutWheel.cancel(reason: .displayChanged)
        displayRefreshDebouncer.schedule { [weak self] in
            guard let self else { return }
            if let remembered = self.userActionDisplayID, !self.system.connectedDisplayIDs().contains(remembered) {
                self.userActionDisplayID = nil
            }
            self.refreshActiveWindows(force: true)
            self.savedLayoutInventoryRevision &+= 1
            self.refreshSavedLayoutActionTarget()
            self.focusFrame.refresh()
            self.displayTriggerRuntime?.displaysChanged()
        }
    }

    func beginActiveSpaceStabilization() {
        settingsForeground.changingSpace()
        if pendingWorkspaceVisit != nil || pendingDesktopArrival != nil {
            WorkspaceVisitCheck.trace("SpaceChangeObserved", pending: pendingWorkspaceVisit ?? pendingDesktopArrival)
        }
        stopWindowVisuals()
        workspaceInterrupted?(false)
        desktopArrivalTask?.cancel()
        for transfer in pendingDisplayTransfers.values { transfer.retry.cancel() }
        pendingDisplayTransfers.removeAll()
        replayedTransferFrames.removeAll()
        confirmedOverhangs.removeAll()
        desktopArrivalTask = nil
        awaitingFirstArrival.removeAll()
        missingArrivalCheck = nil
        finishingArrivalCheck = false
        checkedSuppressedArrival = false
        invalidateMenuPanelFocusReplay()
        menuRestoresAwaitingFrames.removeAll()
        savedLayoutApplier?.desktopDidChange()
        cancelPaneApplicationRequest()
        #if DEBUG
        tracePendingArrivals("arrival_dropped", reason: "space_stabilization_restarts_discovery")
        #endif
        pendingWindowArrivals.removeAll()
        applicationRecoveryTask?.cancel()
        applicationRecoveryTask = nil
        applicationRecoveryDeadline = nil
        tabbedFocusTask?.cancel()
        tabbedResizeReleaseTask?.cancel()
        tabbedResizeReleaseTask = nil
        tabbedQueuedIntents.removeAll()
        tabbedNeedsRefresh.removeAll()
        tabbedNeedsReapply.removeAll()
        tabbedTasks.values.forEach { $0.cancel() }
        for overlay in allTabbedOverlays {
            if overlay.keepsPanelsOnSpace { overlay.prepareForSpaceChange() }
            else { overlay.hide() }
        }
        // macOS can carry a dragged window to the new desktop. The drag
        // continues there once the desktop settles.
        dragSnap.suspendForDesktopChange()
        if dragSnap.carriedWindowID != nil { heldCarriedWindowArrival = true }
        layoutWheel.cancel(reason: .spaceChanged)
        dividerResize.hideAndCancel()
        windowEventTask?.cancel()
        windowEventTask = nil
        settlementTasks.values.forEach { $0.cancel() }
        settlementTasks.removeAll()
        spaceStabilizationTask?.cancel()
        if isHoldingDisplayChange {
            pendingWindowEvents.recordTopologyChange()
            return
        }
        selectNativeDesktopSessions()
        selectSpacePanelOverlays()
        spaceStabilizationGeneration &+= 1
        let generation = spaceStabilizationGeneration
        isStabilizingSpace = true
        spaceStabilizationTask = Task { @MainActor [clock, weak self] in
            guard let self else { return }
            var stabilizer = DesktopObservationStabilizer()
            var latestWindows: [WindowSnapshot] = []
            for _ in 0..<4 {
                guard !Task.isCancelled, self.spaceStabilizationGeneration == generation else { return }
                guard let sampled = try? self.observeVisibleWindows() else {
                    self.isStabilizingSpace = false
                    self.settingsForeground.clear()
                    self.pendingWorkspaceVisit?.wake()
                    self.pendingDesktopArrival?.wake()
                    self.allTabbedOverlays.forEach { $0.hide() }
                    self.schedulePendingWindowEvents()
                    self.dragSnap.resumeAfterDesktopChange()
                    return
                }
                latestWindows = sampled
                let eligible = sampled.filter { $0.isEligible && !$0.isFloating }
                let membership = Dictionary(grouping: eligible, by: \.displayID)
                    .mapValues { Set($0.map(\.id)) }
                if stabilizer.observe(membership) { break }
                try? await clock.sleep(for: .milliseconds(75))
            }
            guard !Task.isCancelled, self.spaceStabilizationGeneration == generation else { return }
            self.pendingWindowEvents.removeAll()
            self.coordinator.finishExpectedMutations(observing: latestWindows)
            self.suppressSpaceFrameEventsUntil = clock.now.advanced(by: .milliseconds(300))
            self.isStabilizingSpace = false
            self.settingsForeground.settled()
            self.focusFrame.refresh()
            if self.pendingWorkspaceVisit != nil || self.pendingDesktopArrival != nil {
                WorkspaceVisitCheck.trace("SpaceSettled", pending: self.pendingWorkspaceVisit ?? self.pendingDesktopArrival)
                self.pendingWorkspaceVisit?.wake()
                self.pendingDesktopArrival?.wake()
            }
            self.refreshActiveWindows(force: true, windows: latestWindows, desktopTransition: true)
            self.savedLayoutInventoryRevision &+= 1
            let returned = Set(latestWindows.filter {
                self.applicationRecoveryFrameEventPIDs[$0.id] == $0.processIdentifier
            }.map(\.id))
            if !returned.isEmpty {
                self.pendingWindowEvents.recordFrameChanges(returned)
                self.pendingWindowEvents.recordTopologyChange()
            }
            self.schedulePendingWindowEvents()
            // After the refresh, so the drag resolves on the selected
            // destination layout and its Adaptive drag cannot skip the refresh.
            self.dragSnap.resumeAfterDesktopChange()
        }
    }

    private func spacePanelOwnerIsCurrent(_ session: LayoutSession, overlay: TabbedOverlayController) -> Bool {
        guard tabbedOverlays[session.displayID] === overlay else { return false }
        let observation = system.refreshNativeDesktopObservation()
        guard observation?.allowsAutomaticLayout(on: session.displayID) != false else { return false }
        guard let space = session.nativeSpaceID, let observation else { return !overlay.keepsPanelsOnSpace }
        return overlay.keepsPanelsOnSpace && observation.currentSpace(on: session.displayID) == space
            && observation.allowsAutomaticLayout(on: session.displayID)
    }

    /// A sweep can select the incoming desktop before its Space notification.
    /// Detach the outgoing owner without hiding its retained surfaces.
    private func selectTabbedOverlay(for session: LayoutSession) {
        guard system.nativeDesktopObservation() != nil else {
            discardSpacePanelOverlays()
            return
        }
        guard session.nativeSpaceID != nil else { return }
        let incoming = spacePanelOverlays[session.id]
        if let previous = tabbedOverlays[session.displayID], previous !== incoming {
            if previous.keepsPanelsOnSpace { previous.prepareForSpaceChange() }
            else { previous.hide() }
        }
        tabbedOverlays[session.displayID] = incoming
    }

    private func discardSpacePanelOverlays() {
        spacePanelOverlays.values.forEach { $0.hide() }
        tabbedOverlays = tabbedOverlays.filter { !$0.value.keepsPanelsOnSpace }
        spacePanelOverlays.removeAll()
        spacePanelCorrections.removeAll()
    }

    private func selectSpacePanelOverlays() {
        guard let observation = system.nativeDesktopObservation() else {
            discardSpacePanelOverlays()
            return
        }
        spacePanelCorrections.formUnion(spacePanelOverlays.keys)
        for display in system.displays() {
            if let active = sessionStore.session(for: display.id),
               active.nativeSpaceID == observation.currentSpace(on: display.id),
               observation.allowsAutomaticLayout(on: display.id), active.mode == .tabbed {
                tabbedOverlays[display.id] = spacePanelOverlays[active.id]
            } else if tabbedOverlays[display.id]?.keepsPanelsOnSpace == true {
                tabbedOverlays.removeValue(forKey: display.id)
            }
        }
    }

    /// A native Space change selects an established exact runtime session immediately.
    /// Membership still stabilizes twice before the normal refresh may write.
    private func selectNativeDesktopSessions() {
        guard let observation = system.refreshNativeDesktopObservation() else {
            savedLayoutApplier?.updateUndoDesktops(nil, displays: [])
            nativeFullscreenDisplayIDs.removeAll()
            return
        }
        // Use one display list for this observation. Overlay selection and the
        // refresh after stabilization each read the displays again.
        let displays = system.displays()
        savedLayoutApplier?.updateUndoDesktops(observation, displays: displays)
        sessionStore.observeDisplays(displays)
        sessionStore.removeMissingNativeSpaces(observation.knownSpacesByDisplay, at: displayChangeTime)
        // The first screen list can omit a connected display. Clean up
        // confirmed Space removals now. The settled refresh retires displays.
        forgetEndedTabbedSessions(displayIDs: sessionStore.storedDisplayIDs)
        for (displayID, nativeSpaceID) in observation.currentSpaceByDisplay {
            // Keep a recovering inferred owner until stable membership can establish overlap.
            if let inferred = sessionStore.session(for: displayID), inferred.nativeSpaceID == nil,
               !sessionStore.allSessions(for: displayID).contains(where: { $0.nativeSpaceID == nativeSpaceID }),
               !applicationRecoveryPendingWindows.isEmpty || !applicationRecoveryFrameEventPIDs.isEmpty
                   || !system.unresponsiveApplicationRecoveryDeadlines.isEmpty {
                continue
            }
            sessionStore.select(
                displayID: displayID,
                nativeSpaceID: nativeSpaceID,
                defaultMode: startingMode(on: displayID, observation: observation)
            )
        }
        nativeFullscreenDisplayIDs = Set(observation.currentSpaceByDisplay.compactMap {
            observation.fullscreenSpaceIDs.contains($0.value) ? $0.key : nil
        })
    }

    func handleApplicationActivation(fromManagedApplication: Bool = true) {
        pendingWorkspaceVisit?.wake()
        // Dismissal starts the fade. BetterTile can remain active after it
        // ends, so only a different foreground owner replaces this choice.
        if menuForeground != nil,
           let front = (system as? any TabbedWindowSystem)?.frontmostProcessIdentifier, front != getpid() {
            menuForeground = nil
        }
        layoutWheel.cancel(reason: .applicationActivated)
        refreshFocusedDisplayWithoutLayout(recordsUserAction: fromManagedApplication)
        handleTabbedFocus()
        focusHalo.applicationActivated()
        focusFrame.refresh()
        if effectiveWindowMotion == .spring { springMotion?.prepare() }
    }

    // Mission Control can finish the move after both stable samples, with
    // neither a new window event nor updated Space membership. Share the
    // checks across empty managed displays and stop when they fill up.
    private func watchForFirstArrival(on displayID: DisplayID) {
        guard !isShutDown, !isStabilizingSpace else { return }
        awaitingFirstArrival.insert(displayID)
        // A new notification during the optional final sleep deserves
        // its own retry window. Keep all displays already awaiting a scan.
        if finishingArrivalCheck {
            desktopArrivalTask?.cancel()
            desktopArrivalTask = nil
            finishingArrivalCheck = false
        }
        guard desktopArrivalTask == nil else { return }
        desktopArrivalTask = Task { @MainActor [weak self, clock] in
            defer {
                if !Task.isCancelled {
                    self?.desktopArrivalTask = nil
                    self?.awaitingFirstArrival.removeAll()
                    self?.missingArrivalCheck = nil
                    self?.finishingArrivalCheck = false
                }
            }
            for delay in [100, 250, 500, nil] {
                if let delay {
                    try? await clock.sleep(for: .milliseconds(delay))
                } else {
                    // A late signal can land just before the final scan.
                    // Allow one more check only if it has not had 100 ms.
                    guard let deadline = self?.missingArrivalCheck, deadline > clock.now else { return }
                    self?.finishingArrivalCheck = true
                    try? await clock.sleep(until: deadline)
                }
                guard let self, !Task.isCancelled, !self.isShutDown else { return }
                let observation = self.system.nativeDesktopObservation()
                self.awaitingFirstArrival = self.awaitingFirstArrival.filter { displayID in
                    guard let current = self.sessionStore.session(for: displayID),
                          !current.automaticWritesSuspended else { return false }
                    // A visible window can temporarily match its old session
                    // before macOS reports which Space is now on screen.
                    guard let space = observation?.currentSpace(on: displayID) else { return true }
                    return self.acceptsFirstArrival(current) || current.nativeSpaceID != space
                }
                guard !self.awaitingFirstArrival.isEmpty else { return }
                self.pendingWindowEvents.recordTopologyChange()
                self.schedulePendingWindowEvents(expeditesArrival: true)
            }
        }
    }

    // The only indication of a move can be a late AX notification.
    // A complete inventory can still miss the window, especially if a
    // peer closure bypassed the targeted read. Reuse the shared checks
    // without assuming a destination or placing from stale coordinates.
    private func canWatchForMissingArrival(_ id: WindowID) -> Bool {
        observedProcessIdentifiers[id] != nil && pendingDisplayTransfers[id] == nil
            && !confirmedGoneWindowIDs.contains(id) && !confirmedMinimizedWindowIDs.contains(id)
    }

    private func watchForMissingArrival() {
        for session in sessionStore.sessions.values where acceptsFirstArrival(session) {
            missingArrivalCheck = clock.now.advanced(by: .milliseconds(100))
            watchForFirstArrival(on: session.displayID)
        }
    }

    private func discoverUnreadableFocus(_ event: WindowSystemEvent, hasFallback: Bool) {
        guard sessionStore.sessions.values.contains(where: { acceptsFirstArrival($0) }) else { return }
        // The adapter can return another recent application's window.
        // Only trust a mismatch if the sender still owns the foreground.
        let front = (system as? any TabbedWindowSystem)?.frontmostProcessIdentifier
        guard front == event.processIdentifier || (front == nil && !hasFallback) else { return }
        // AX sends focus for the application. If its window is still
        // unreadable, one missing member warrants a shared inventory check.
        // Only the fresh inventory can identify and place the arrival.
        func matches(_ id: WindowID) -> Bool {
            observedProcessIdentifiers[id] == event.processIdentifier
                && canWatchForMissingArrival(id) && !observedRuleWindows.contains(where: { $0.id == id })
        }
        guard event.windowID.map(matches) ?? observedProcessIdentifiers.keys.contains(where: matches) else { return }
        // A burst of unreadable focus callbacks shares the immediate
        // inventory. Keep the last signal's follow-up even across turns.
        let covered = missingArrivalCheck.map { clock.now < $0 } ?? false
        watchForMissingArrival()
        if !covered { discoverDesktopArrival() }
    }

    private func transferMembers(on source: DisplayID) -> Set<WindowID> {
        guard let session = sessionStore.session(for: source) else { return [] }
        return session.windowIDs.union(session.bentoState.root?.windowIDs ?? [])
            .union(session.tabbedState?.windowIDs ?? [])
    }

    private func targetedFrameInventory(_ changed: Set<WindowID>) -> [WindowSnapshot]? {
        guard !pendingDisplayTransfers.values.contains(where: { clock.now >= $0.deadline }),
              let targeted = try? system.cachedVisibleWindows(refreshing: changed) else { return nil }
        var needsSweep = false
        for window in targeted where changed.contains(window.id) {
            if prepareDesktopArrival(window, onFocus: false) {
                needsSweep = true
            } else if pendingDisplayTransfers[window.id] != nil || confirmedOverhangs[window.id] != nil {
                // Ownership can change even when the frame stays the same.
                needsSweep = true
            }
        }
        return needsSweep ? nil : targeted
    }

    // A monitor move can precede updated Space ownership. Keep its frame
    // event until a full inventory resolves the conflict or the last check
    // confirms the old owner. Unrelated desktops continue to reconcile.
    private func deferDisplayTransfer(_ window: WindowSnapshot) {
        let id = window.id
        guard pendingDisplayTransfers[id] == nil else { return }
        let retry = Task { @MainActor [weak self, clock] in
            for delay in [100, 250, 500] {
                try? await clock.sleep(for: .milliseconds(delay))
                guard let self, !Task.isCancelled, !self.isShutDown else { return }
                self.pendingWindowEvents.recordFrameChanges([id])
                self.pendingWindowEvents.recordTopologyChange()
                self.schedulePendingWindowEvents(expeditesArrival: true)
            }
        }
        pendingDisplayTransfers[id] = PendingDisplayTransfer(
            source: window.displayID, deadline: clock.now.advanced(by: .milliseconds(850)), retry: retry
        )
    }

    private func discoverDesktopArrival() {
        guard sessionStore.sessions.values.contains(where: { acceptsFirstArrival($0) }) else { return }
        pendingWindowEvents.recordTopologyChange()
        schedulePendingWindowEvents(expeditesArrival: true)
    }

    private func acceptsFirstArrival(_ session: LayoutSession) -> Bool {
        session.windowIDs.isEmpty && managesArrivals(session)
    }

    private func managesArrivals(_ session: LayoutSession) -> Bool {
        (session.mode == .bento || session.mode == .tabbed) && !session.automaticWritesSuspended
    }

    private func isConfirmedOverhang(_ window: WindowSnapshot) -> Bool {
        guard let held = confirmedOverhangs[window.id] else { return false }
        return held.pid == window.processIdentifier && held.source == window.displayID && held.frame == window.frame
    }

    private func conflictingDestination(_ window: WindowSnapshot) -> DisplayID? {
        if isConfirmedOverhang(window) { return nil }
        // A window can physically cross displays before its Space changes.
        guard settledDisplayFrames[window.displayID]?.contains(window.frame.center) == false,
              window.isEligible, !window.isFloating, rule(for: window).allowsBentoParticipation else { return nil }
        return settledDisplayFrames.first { id, bounds in
            guard bounds.contains(window.frame.center), let session = sessionStore.session(for: id) else { return false }
            // Only an empty desktop starts a hold. A different arrival
            // cannot settle an existing window's ownership conflict.
            guard managesArrivals(session), session.windowIDs.isEmpty || pendingDisplayTransfers[window.id] != nil
            else { return false }
            // A fixed-size window can join Tabbed, but Adaptive floats it.
            return session.mode == .tabbed
                || (window.constraints.isResizable && window.constraints.isMovable)
        }?.key
    }

    // AX can omit a window from the first sweep after a focused or
    // targeted read. Preserve the same evidence for both signal types.
    private func prepareDesktopArrival(_ window: WindowSnapshot, onFocus: Bool) -> Bool {
        guard needsDesktopArrival(window, onFocus: onFocus) else { return false }
        if conflictingDestination(window) != nil {
            deferDisplayTransfer(window)
            if onFocus { pendingWindowEvents.recordFrameChanges([window.id]) }
        } else if !isConfirmedOverhang(window) {
            watchForFirstArrival(on: window.displayID)
        }
        return true
    }

    private func needsDesktopArrival(_ window: WindowSnapshot, onFocus: Bool = false) -> Bool {
        // A brand-new window belongs to the creation readiness path.
        guard observedProcessIdentifiers[window.id] == window.processIdentifier else { return false }
        // A focus notification can be the only signal. Its cached Space
        // may still name the source even though the frame has crossed.
        if onFocus, isConfirmedOverhang(window) {
            // Revalidate on a new focus event without restarting the retry loop.
            return true
        }
        if conflictingDestination(window) != nil { return pendingDisplayTransfers[window.id] == nil }
        guard savedLayoutWindowLocations?[window.id]?.display != window.displayID,
              let session = sessionStore.session(for: window.displayID),
              acceptsFirstArrival(session) else { return false }
        return window.isEligible && !window.isFloating && rule(for: window).allowsBentoParticipation
    }

    private func refreshFocusedDisplayWithoutLayout(recordsUserAction: Bool) {
        dividerResize.hideAndCancel()
        guard !isStabilizingSpace, let focused = try? system.focusedWindow() else { return }
        if recordsUserAction, prepareDesktopArrival(focused, onFocus: true) { discoverDesktopArrival() }
        if recordsUserAction, focused.isEligible, rule(for: focused).allowsDirectPlacement {
            refreshSavedLayoutActionTarget(remembering: focused.displayID)
        } else {
            activeDisplayID = focused.displayID
            refreshSavedLayoutActionTarget()
        }
        refreshDividerBoundaries()
    }

    func watchdog() {
        displayTriggerRuntime?.pruneRuns()
        if isHoldingDisplayChange { recordDisplayChangeObservation(); return }
        guard refreshPermission() else { return }
        guard activeBentoDrag == nil, !isStabilizingSpace else { return }
        let priorRecoveryGeneration = applicationRecoveryGeneration
        if applicationRecoveryGeneration == nil,
           !applicationRecoveryPendingWindows.isEmpty || !applicationRecoveryFrameEventPIDs.isEmpty
               || !system.unresponsiveApplicationRecoveryDeadlines.isEmpty {
            applicationRecoveryGeneration = spaceStabilizationGeneration
        }
        defer { applicationRecoveryGeneration = priorRecoveryGeneration }
        retryDeferredTabbedRepair()
        guard let windows = try? observeVisibleWindows(reconcilesRecovery: true) else { return }
        let nativeObservation = system.nativeDesktopObservation()
        recordObservedWindows(windows, observation: nativeObservation)
        recordEmptyDesktops(windows, observation: nativeObservation)
        let frameEvents = applicationRecoveryFrameEventPIDs
        if !frameEvents.isEmpty, windows.contains(where: { frameEvents[$0.id] != nil }) {
            pendingWindowEvents.recordTopologyChange()
            processPendingWindowEvents(windows: windows)
            return
        }
        if !dividerResize.isDragging {
            coordinator.verifyExpectedMutations(observing: windows)
        }
        let workAreaSignature = displayWorkAreaSignature(system.displays())
        if workAreaSignature != lastDisplayWorkAreaSignature {
            lastDisplayWorkAreaSignature = workAreaSignature
            dividerResize.hideAndCancel()
            refreshActiveWindows(force: true, windows: windows)
            return
        }
        let signature = windowSignature(windows)
        let returning = applicationRecoveryPendingWindows
        if (paneGapRelayoutPending && paneGapBeforeRelayout == nil && canRelayoutPaneGap)
            || signature != lastVisibleSignature
            || (!returning.isEmpty && windows.contains { returning[$0.id] == $0.processIdentifier })
            || hasLostOnScreenProtection(windows: windows, observation: nativeObservation) {
            refreshActiveWindows(force: false, windows: windows)
            return
        }
        let driftedWindowIDs = sessionStore.driftedManagedWindowIDs(in: windows)
        if !driftedWindowIDs.isEmpty {
            pendingWindowEvents.recordFrameChanges(driftedWindowIDs)
            schedulePendingWindowEvents()
        }
    }

    /// A recovery generation guards writes; it does not mean this read will
    /// reconcile arrivals. Frame-only and presentation reads still need to
    /// queue a topology pass when they release a hold.
    private func observeVisibleWindows(reconcilesRecovery: Bool = false, forRestore: Bool = false) throws -> [WindowSnapshot] {
        // Classification and placement can record the same inventory twice.
        // A missing owner can hide even if the visible windows stay the same.
        checkMenuVisibilityOnObservation = menuForeground != nil
        let heldBeforeRead = Set(system.unresponsiveApplicationRecoveryDeadlines.keys)
        var observed: [WindowSnapshot] = []
        #if DEBUG
        var arrivalReadSucceeded = false
        tracePendingArrivals("readiness_attempt", reason: "visible_window_inventory")
        defer {
            if arrivalTrace.isEnabled {
                arrivalTrace.observe(observed)
                for window in observed {
                    arrivalTrace.disposition("inventory_finished", windowID: window.id, reason: "visible_window_inventory")
                }
                for arrival in pendingWindowArrivals {
                    let found = observed.filter { window in
                        window.processIdentifier == arrival.processIdentifier
                            && (arrival.windowID.map { $0 == window.id } ?? !arrival.observedIDs.contains(window.id))
                    }
                    if found.isEmpty {
                        arrivalTrace.record("readiness_outcome", pid: arrival.processIdentifier, windowID: arrival.windowID,
                            outcome: arrivalReadSucceeded ? "omitted" : "read_failed")
                    } else {
                        for window in found { arrivalTrace.record("readiness_outcome", pid: window.processIdentifier,
                            windowID: window.id, outcome: "readable") }
                    }
                }
            }
        }
        #endif
        defer {
            let released = heldBeforeRead.subtracting(system.unresponsiveApplicationRecoveryDeadlines.keys)
            let returning = observed.filter {
                released.contains($0.processIdentifier) && !confirmedGoneWindowIDs.contains($0.id)
            }
            for window in returning {
                applicationRecoveryPendingWindows[window.id] = window.processIdentifier
            }
            if !returning.isEmpty, !reconcilesRecovery {
                pendingWindowEvents.recordTopologyChange()
                schedulePendingWindowEvents()
            }
        }
        guard !forRestore, var eligible = applicationRecoveryProbePIDs else {
            defer { scheduleUnresponsiveApplicationRecovery() }
            observed = try forRestore ? system.restoreVisibleWindows() : system.visibleWindows()
            #if DEBUG
            arrivalReadSucceeded = true
            #endif
            return observed
        }
        let requested = eligible
        defer {
            applicationRecoveryProbePIDs = eligible
            let now = applicationRecoveryUptime()
            for pid in eligible {
                applicationRecoveries[pid]?.notBefore = now + 1
            }
            for pid in requested.subtracting(eligible) {
                applicationRecoveries[pid]?.attempts += 1
                let attempts = applicationRecoveries[pid]?.attempts ?? 0
                applicationRecoveries[pid]?.notBefore = now + pow(2, Double(attempts - 1))
            }
            scheduleUnresponsiveApplicationRecovery()
        }
        observed = try system.visibleWindows(recoveringApplicationPIDs: &eligible)
        #if DEBUG
        arrivalReadSucceeded = true
        #endif
        return observed
    }

    /// Select current bookkeeping before a retained event can defer arrival placement.
    private func prepareApplicationRecoverySessions(windows: [WindowSnapshot]) {
        guard applicationRecoveryGeneration != nil else { return }
        let observation = system.nativeDesktopObservation()
        let windows = observation?.windowsOnCurrentSpaces(windows) ?? windows
        let returningDisplays = Set(windows.filter {
            applicationRecoveryPendingWindows[$0.id] == $0.processIdentifier
                || applicationRecoveryFrameEventPIDs[$0.id] == $0.processIdentifier
        }.map(\.displayID))
        let firstNativeDisplays = Set(sessionStore.sessions.values.filter { session in
            guard session.nativeSpaceID == nil,
                  let space = observation?.currentSpace(on: session.displayID) else { return false }
            return !sessionStore.allSessions(for: session.displayID).contains { $0.nativeSpaceID == space }
                && bentoEligible(windows).contains { $0.displayID == session.displayID && $0.isEligible
                    && !$0.isFloating && session.windowIDs.contains($0.id) }
        }.map(\.displayID))
        for displayID in returningDisplays.union(firstNativeDisplays) {
            let observedIDs = Set(bentoEligible(windows).filter {
                $0.displayID == displayID && $0.isEligible && !$0.isFloating
            }.map(\.id))
            var selectedStore = sessionStore
            if let nativeSpaceID = observation?.currentSpace(on: displayID),
               let inferred = selectedStore.session(for: displayID), inferred.nativeSpaceID == nil,
               !inferred.windowIDs.isDisjoint(with: observedIDs),
               !selectedStore.allSessions(for: displayID).contains(where: { $0.nativeSpaceID == nativeSpaceID }) {
                // The overlap anchor identifies this inferred desktop without replacing its user's state.
                selectedStore.update(displayID) { $0.nativeSpaceID = nativeSpaceID }
            }
            let activation = selectedStore.activate(
                displayID: displayID,
                windowIDs: observedIDs,
                focusedWindowID: selectedStore.session(for: displayID)?.focusedWindowID.flatMap {
                    observedIDs.contains($0) ? $0 : nil
                },
                defaultMode: startingMode(on: displayID, observation: observation),
                reuseActiveWhenUnmatched: false,
                commitObservation: false,
                nativeSpaceID: observation?.currentSpace(on: displayID)
            )
            if observation == nil {
                // Public fallback needs an existing overlap anchor, not an old desktop guess.
                guard !activation.previousWindowIDs.isDisjoint(with: observedIDs) else {
                    if let active = sessionStore.session(for: displayID) {
                        applicationRecoveryFallbackMatches[active.id] = false
                    }
                    continue
                }
                applicationRecoveryFallbackMatches[activation.session.id] = true
            } else {
                applicationRecoveryFallbackMatches.removeValue(forKey: activation.session.id)
            }
            sessionStore = selectedStore
        }
    }

    private func completeApplicationRecoveryReconciliation(windows: [WindowSnapshot], session: LayoutSession) {
        let reconciled = windows.filter {
            $0.displayID == session.displayID && applicationRecoveryPendingWindows[$0.id] == $0.processIdentifier
        }
        guard !reconciled.isEmpty else { return }
        let observation = system.refreshNativeDesktopObservation()
        guard !isStabilizingSpace,
              applicationRecoveryGeneration == nil || applicationRecoveryGeneration == spaceStabilizationGeneration,
              sessionStore.isCurrent(session.id, revision: session.revision, on: session.displayID),
              observation?.allowsAutomaticLayout(on: session.displayID) != false,
              recoveryObservationMatches(observation, session: session) else { return }
        let held = system.unresponsiveApplicationRecoveryDeadlines
        for window in reconciled where held[window.processIdentifier] == nil {
            applicationRecoveryPendingWindows.removeValue(forKey: window.id)
        }
    }

    /// Windows of applications the last sweep did not read. Their absence
    /// does not count toward removal. Native membership on another desktop
    /// still lets such a pane leave.
    /// Confirmed destruction and minimization override every exemption.
    private func unreadApplicationWindowIDs(
        on displayID: DisplayID,
        observation: NativeDesktopObservation?
    ) -> Set<WindowID> {
        let space = observation?.currentSpace(on: displayID)
        let unreadable = system.unreadableApplicationWindowIDs.filter { windowID in
            guard let memberships = observation?.windowMembership[windowID], !memberships.isEmpty,
                  let space else { return true }
            return memberships == [space]
        }
        return unreadable
    }

    /// Wake once after a held application's deadline, then back off. Recovery
    /// observes the current desktop; it never retains a placement proposal.
    private func scheduleUnresponsiveApplicationRecovery() {
        // A deferred pass cannot advance the retry deadline. Release
        // refreshes the inventory and resumes pending recovery.
        guard !isShutDown, !defersWindowEventWork else { return }
        let deadlines = system.unresponsiveApplicationRecoveryDeadlines
        applicationRecoveries = applicationRecoveries.filter { deadlines[$0.key] != nil }
        for pid in deadlines.keys where applicationRecoveries[pid] == nil {
            applicationRecoveries[pid] = ApplicationRecovery()
        }
        guard let next = deadlines.compactMap({ pid, deadline -> TimeInterval? in
            guard let recovery = applicationRecoveries[pid], recovery.attempts < 3 else { return nil }
            return max(deadline + 0.1, recovery.notBefore)
        }).min()
        else {
            applicationRecoveryTask?.cancel()
            applicationRecoveryTask = nil
            applicationRecoveryDeadline = nil
            return
        }
        if let scheduled = applicationRecoveryDeadline, scheduled <= next { return }
        applicationRecoveryTask?.cancel()
        applicationRecoveryDeadline = next
        let generation = spaceStabilizationGeneration
        let delay = max(0, next - applicationRecoveryUptime())
        let clock = applicationRecoveryClock
        applicationRecoveryTask = Task { @MainActor [weak self] in
            try? await clock.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.applicationRecoveryTask = nil
            self.applicationRecoveryDeadline = nil
            guard !self.isShutDown, !self.isStabilizingSpace,
                  self.spaceStabilizationGeneration == generation else { return }
            let now = self.applicationRecoveryUptime()
            let due = self.system.unresponsiveApplicationRecoveryDeadlines.filter { pid, deadline in
                guard let recovery = self.applicationRecoveries[pid], recovery.attempts < 3 else { return false }
                return max(deadline + 0.1, recovery.notBefore) <= now
            }
            if !due.isEmpty {
                self.pendingWindowEvents.recordTopologyChange()
                // Apply schedules this pass when it releases the display.
                // Until then, a new timer would retry the same expired deadline.
                guard self.savedLayoutApplier?.ownedDisplayID == nil else { return }
                self.applicationRecoveryGeneration = generation
                self.applicationRecoveryProbePIDs = Set(due.keys)
                defer {
                    self.applicationRecoveryGeneration = nil
                    self.applicationRecoveryProbePIDs = nil
                }
                self.processPendingWindowEvents()
            }
            self.scheduleUnresponsiveApplicationRecovery()
        }
    }

    private func receiveWindowSystemEvent(_ event: WindowSystemEvent) {
        #if DEBUG
        if event.kind == .created {
            arrivalTrace.record("window_created_received", pid: event.processIdentifier, windowID: event.windowID)
            if isStabilizingSpace { arrivalTrace.record("arrival_deferred", pid: event.processIdentifier,
                windowID: event.windowID, reason: "space_stabilization") }
        }
        if event.kind == .destroyed { arrivalTrace.record("arrival_dropped", pid: event.processIdentifier,
            windowID: event.windowID, reason: "window_destroyed") }
        #endif
        guard !isShutDown else { return }
        if event.kind == .destroyed || event.kind == .minimized {
            // A Spring picture can include several windows, so a lost window
            // ends it. The peers that Focus mode minimizes are in no picture;
            // their late events must not cut the motion of the focus window.
            // The halo has one owner and survives them too.
            if event.kind == .destroyed || !isFocusModePeer(event.windowID) { coordinator.motion.finish(losing: event.windowID) }
            focusHalo.windowBecameUnavailable(event.windowID)
        }
        focusFrame.windowEvent(event)
        if menuForeground?.processIdentifier == event.processIdentifier {
            observeMenuWindowVisibility(event)
        }
        switch event.kind {
        case .created, .destroyed, .minimized, .restored, .focused:
            savedLayoutInventoryRevision &+= 1
            pendingWorkspaceVisit?.wake(process: event.kind == .focused ? nil : event.processIdentifier)
        case .moved, .resized:
            if let id = event.windowID { workspaceGeometryChanged?(id) }
        }
        if launchDiscoveries[event.processIdentifier] != nil {
            // A creation keeps its own arrival, token, deadline and targeted read; discovery
            // defers to it and continues afterwards, because the created window can be a
            // splash or panel while the ordinary window was built before the observer.
            if event.kind == .focused { requestLaunchDiscoveryFocusRead(event.processIdentifier) }
        }
        receiveApplicationRequestLifecycle(event)
        if event.kind == .focused { receivePaneApplicationFocus(event) }
        // Resolve the focus now, while it is still on that window. A later
        // focus change elsewhere must not erase a check this one needs.
        if event.kind == .focused, !pendingBentoFocusCheck, bentoFocusLandsInLayout(event) {
            pendingBentoFocusCheck = true
        }
        // Lifecycle evidence survives gesture buffering and Space stabilization.
        // A stale scan must not restore a pane before minimization is observed.
        if let windowID = event.windowID {
            if !replayedTransferFrames.isEmpty,
               event.kind == .moved || event.kind == .resized || event.kind == .destroyed {
                replayedTransferFrames.remove(windowID)
            }
            if event.kind == .minimized {
                confirmedMinimizedWindowIDs.insert(windowID)
                if displayChangeHold.isWaitingForWakeOrUnlock {
                    displayChangeDeferredMinimizedWindows.insert(windowID)
                    displayChangeActiveMinimizedWindows.remove(windowID)
                } else {
                    displayChangeDeferredMinimizedWindows.remove(windowID)
                    sessionStore.removeMinimizedTabbedWindow(windowID)
                    displayChangeActiveMinimizedWindows.insert(windowID)
                }
            }
            if event.kind == .restored {
                // The active desktop handles the return below unless the event is buffered.
                sessionStore.forgetRestoredFocusPeer(windowID, includingActive: isHoldingDisplayChange || isStabilizingSpace)
            }
            if event.kind == .restored || event.kind == .destroyed {
                displayChangeDeferredMinimizedWindows.remove(windowID)
                confirmedMinimizedWindowIDs.remove(windowID)
                displayChangeActiveMinimizedWindows.remove(windowID)
                for sessionID in unreturnedFocusPeers.keys {
                    recordUnreturnedFocusPeers([], returned: [windowID], sessionID: sessionID)
                }
            }
            if event.kind == .destroyed {
                pendingWindowArrivals.removeAll {
                    $0.processIdentifier == event.processIdentifier
                        && $0.windowID == windowID
                }
                applicationRecoveryPendingWindows.removeValue(forKey: windowID)
                applicationRecoveryFrameEventPIDs.removeValue(forKey: windowID)
                coordinator.removeClosedWindow(windowID)
                confirmedGoneWindowIDs.insert(windowID)
                for id in bentoStateBeforeFocus.keys
                    where bentoStateBeforeFocus[id]?.layout.root?.contains(windowID: windowID) == true {
                    bentoStateBeforeFocus[id]?.closedWindowIDs.insert(windowID)
                }
                for displayID in focusRestores.keys
                    where focusRestores[displayID]?.session.excludedFocusWindowIDs.contains(windowID) == true
                        || focusRestores[displayID]?.session.bentoState.root?.contains(windowID: windowID) == true {
                    focusRestores[displayID]?.closedWindowIDs.insert(windowID)
                }
                sessionStore.removeClosedTabbedWindow(windowID)
                tabbedSteppedWindows.removeValue(forKey: windowID)
                tabbedReadoptedArrivals.remove(windowID)
                tabbedRetriedAutomaticFloats.remove(windowID)
                tabbedUndo = tabbedUndo.mapValues { histories in
                    histories.map { original in
                        var step = original
                        step.state.removeClosedWindow(windowID)
                        step.floatingFrames.removeValue(forKey: windowID)
                        return step
                    }
                }
            }
        }
        if let windowID = event.windowID, event.kind == .destroyed || event.kind == .minimized {
            // Update cached content before stabilization or gesture buffering can defer a sweep.
            for overlay in spacePanelOverlays.values {
                overlay.removeUnavailableWindows([windowID], closed: event.kind == .destroyed)
            }
        }
        if isHoldingDisplayChange {
            pendingWindowEvents.record(event)
            return
        }
        guard !isStabilizingSpace else { return }
        // A wheel aimed at a window that just went away must not fall through to
        // whatever replaces it.
        if let windowID = event.windowID, event.kind == .destroyed || event.kind == .minimized {
            layoutWheel.handleTargetLost(windowID: windowID)
        }
        if event.kind == .moved || event.kind == .resized,
           (suppressSpaceFrameEventsUntil.map { clock.now >= $0 } ?? true),
           let windowID = event.windowID,
           system.unresponsiveApplicationRecoveryDeadlines[event.processIdentifier] != nil {
            applicationRecoveryFrameEventPIDs[windowID] = event.processIdentifier
        }
        if event.kind == .created,
           placesNewWindows {
            if let index = pendingWindowArrivals.firstIndex(where: {
                $0.processIdentifier == event.processIdentifier && $0.windowID == event.windowID
            }) {
                #if DEBUG
                arrivalTrace.record("arrival_coalesced", pid: event.processIdentifier, windowID: event.windowID, reason: "duplicate_creation_identity")
                #endif
                // Several unmapped creations cannot be discharged by one readable window.
                // A repeated callback for one element is not another window.
                let repeatsElement = event.creationToken != nil
                    && pendingWindowArrivals[index].creationToken == event.creationToken
                if event.windowID == nil, !repeatsElement { pendingWindowArrivals[index].hasMultipleUnknownCreations = true }
            } else {
                pendingWindowArrivals.append(PendingWindowArrival(
                    processIdentifier: event.processIdentifier,
                    windowID: event.windowID,
                    observedIDs: Set(observedRuleWindows.filter {
                        $0.processIdentifier == event.processIdentifier
                    }.map(\.id)),
                    deadline: windowArrivalNow().addingTimeInterval(0.5),
                    creationToken: event.creationToken))
            }
        }
        if let activeBentoDrag {
            #if DEBUG
            if event.kind == .created { arrivalTrace.record("arrival_deferred", pid: event.processIdentifier,
                windowID: event.windowID, reason: "adaptive_drag") }
            #endif
            bentoDragEventBuffer.record(event)
            if let windowID = event.windowID,
               activeBentoDrag.session.managedWindowIDs.contains(windowID),
               event.kind == .destroyed || event.kind == .minimized {
                dragSnap.cancel()
            }
            return
        }
        switch event.kind {
        case .moved, .resized:
            if let until = suppressSpaceFrameEventsUntil, clock.now < until {
                // Ignore stale coordinates, but a previously tiled window
                // absent from the stable sample may have just arrived.
                if !checkedSuppressedArrival, let id = event.windowID, savedLayoutWindowLocations?[id] == nil {
                    checkedSuppressedArrival = true
                    discoverDesktopArrival()
                }
                return
            }
            pendingWindowEvents.record(event)
            if let windowID = event.windowID { previewTabbedNativeResize(windowID) }
            // Do not leave a handle at a coordinate macOS has invalidated.
            if !dividerResize.isDragging { dividerResize.refresh(boundaries: []) }
        case .restored:
            if let windowID = event.windowID {
                pendingRestoredWindowDeadlines[windowID] = Date().addingTimeInterval(0.5)
                for displayID in sessionStore.sessions.keys {
                    guard let session = sessionStore.session(for: displayID),
                          session.excludedFocusWindowIDs.contains(windowID)
                    else { continue }
                    // A peer left minimized self-heals on the next reconcile,
                    // so an incomplete restore is logged rather than surfaced.
                    // Repair still knows the peer and tries it again.
                    let peers = session.excludedFocusWindowIDs.subtracting([windowID])
                    restoreFocusPeers(peers, sessionID: session.id)
                    sessionStore.update(displayID) {
                        $0.excludedFocusWindowIDs.removeAll()
                    }
                    if session.mode == .bento,
                       let display = system.display(id: displayID) {
                        scheduleBentoFocusRestore(session: session, display: display)
                    }
                }
                dragSnap.prepareForRestoredWindowDrag(windowID: windowID)
            }
            pendingWindowEvents.record(event)
        case .created, .destroyed, .minimized:
            pendingWindowEvents.record(event)
        case .focused:
            if effectiveWindowMotion == .spring { springMotion?.prepare() }
            // AX focus events already have their own coalesced visibility checks below.
            // Record the target without the activation path's divider inventory.
            let current = try? system.focusedWindow()
            if let current, current.processIdentifier == event.processIdentifier,
               event.windowID == nil || event.windowID == current.id, prepareDesktopArrival(current, onFocus: true) {
                discoverDesktopArrival()
            } else if current?.processIdentifier != event.processIdentifier {
                discoverUnreadableFocus(event, hasFallback: current != nil)
            }
            if let focused = current, focused.isEligible,
               focused.processIdentifier == event.processIdentifier,
               event.windowID == nil || event.windowID == focused.id,
               rule(for: focused).allowsDirectPlacement {
                recordWorkspaceFocus(focused.id)
                refreshSavedLayoutActionTarget(remembering: focused.displayID)
            }
            if let focused = current, focused.processIdentifier == event.processIdentifier,
               event.windowID == nil || event.windowID == focused.id {
                focusHalo.focusChanged(to: focused)
                endFocusWarning(focused)
            }
            handleTabbedFocus()
            layoutWheel.handleFocusedWindowChanged()
        }
        schedulePendingWindowEvents(expeditesArrival: event.kind == .created && !pendingWindowArrivals.isEmpty)
    }

    /// Places a new window from a read of its own Accessibility element, before
    /// any complete inventory. Space membership and the WindowServer record are
    /// read for that one window; every other window comes from the last
    /// inventory, which any other window event invalidates. The topology flag
    /// stays set, so one complete inventory follows to validate the result.
    /// - Returns: Whether this event pass is finished.
    private func placeCreatedWindowsFromTargetedReads() -> Bool {
        guard let reader = system as? any CreatedWindowReading,
              !pendingWindowArrivals.isEmpty,
              pendingWindowArrivals.allSatisfy({ $0.creationToken != nil && !$0.hasMultipleUnknownCreations }),
              canPlaceFromCachedRead
        else { return false }
        let now = windowArrivalNow()
        var read: [(index: Int, window: WindowSnapshot)] = []
        var waiting = false
        for index in pendingWindowArrivals.indices {
            guard let token = pendingWindowArrivals[index].creationToken else { continue }
            let arrival = pendingWindowArrivals[index]
            // The deadline and an unreadable element hand the arrival to the complete inventory.
            guard arrival.deadline > now else { pendingWindowArrivals[index].creationToken = nil; return false }
            let result = reader.readCreatedWindow(token: token)
            if case let .window(window) = result {
                resolveApplicationRequestCreation(window, token: token)
            }
            #if DEBUG
            arrivalTrace.record("targeted_read", pid: arrival.processIdentifier, windowID: { if case let .window(w) = result { w.id } else { nil } }(),
                outcome: { switch result { case .window: "readable"; case .notReady: "not_ready"; case .unavailable: "unavailable" } }())
            #endif
            switch result {
            // An early floating verdict can be a standard window still being built. The arrival stays pending for a later read.
            case let .window(window) where window.isFloating: break
            case let .window(window): read.append((index, window))
            case .notReady: waiting = true
            case .unavailable: pendingWindowArrivals[index].creationToken = nil; return false
            }
        }
        var windows: [WindowSnapshot] = []
        if !read.isEmpty {
            guard let merged = reader.cachedVisibleWindows(adding: read.map(\.window)) else { return false }
            windows = merged
        }
        for index in read.map(\.index).sorted(by: >) { pendingWindowArrivals.remove(at: index) }
        if !read.isEmpty {
            recordObservedWindows(windows, observation: system.nativeDesktopObservation())
            // A floating window or one that cannot be tiled joins no layout; nothing is placed for it.
            if read.contains(where: { $0.window.isEligible }) {
                placesCreatedWindowsInThisTurn = true
                defer { placesCreatedWindowsInThisTurn = false }
                refreshActiveWindows(force: false, windows: windows)
            }
        }
        schedulePendingWindowEvents(after: waiting ? .milliseconds(8) : WindowEventRetryBackoff.initialDelay)
        return true
    }

    private func bentoFocusLandsInLayout(_ event: WindowSystemEvent) -> Bool {
        let sessions = sessionStore.sessions.values.filter { $0.mode == .bento }
        guard !sessions.isEmpty else { return false }
        let focusedID: WindowID
        if let windowID = event.windowID {
            focusedID = windowID
        } else {
            guard let focused = try? system.focusedWindow(),
                  focused.processIdentifier == event.processIdentifier else { return false }
            focusedID = focused.id
        }
        return sessions.contains { $0.windowIDs.contains(focusedID) }
    }

    private func bentoPeersNeedTopologyRefresh() -> Bool {
        let sessions = sessionStore.sessions.values.filter { $0.mode == .bento }
        let expectedPeers = sessions.flatMap { session in
            Set(session.bentoState.root?.windowIDs ?? [])
                .subtracting(session.excludedFocusWindowIDs)
                .subtracting(confirmedGoneWindowIDs)
                .subtracting(confirmedMinimizedWindowIDs)
                .map { (windowID: $0, displayID: session.displayID) }
        }
        let expectedIDs = Set(expectedPeers.map(\.windowID))
        guard !expectedIDs.isEmpty else { return false }
        guard let refreshed = try? system.cachedVisibleWindows(refreshing: expectedIDs) else { return true }
        let snapshots = Dictionary(uniqueKeysWithValues: refreshed.map { ($0.id, $0) })
        return expectedPeers.contains { peer in
            guard let snapshot = snapshots[peer.windowID] else { return true }
            return !snapshot.isEligible || snapshot.isFloating
                || !rule(for: snapshot).allowsBentoParticipation || snapshot.displayID != peer.displayID
        }
    }

    private func schedulePendingWindowEvents(after requestedDelay: Duration? = nil, expeditesArrival: Bool = false) {
        // A failed inventory owns the pending retry; a duplicate creation must not cancel its backoff.
        let expeditesArrival = expeditesArrival && windowEventRetryBackoff.delay == WindowEventRetryBackoff.initialDelay
        // A failed frame-only read leaves no topology flag, but its backoff still owns the next retry.
        let arrivalDelay = windowEventRetryBackoff.delay > WindowEventRetryBackoff.initialDelay
            ? windowEventRetryBackoff.delay : .milliseconds(8)
        let delay: Duration = expeditesArrival ? .zero
            : requestedDelay ?? (pendingWindowArrivals.isEmpty ? WindowEventRetryBackoff.initialDelay : arrivalDelay)
        guard !isShutDown else { return }
        #if DEBUG
        if isWindowGestureActive || isStabilizingSpace {
            tracePendingArrivals("arrival_deferred", reason: isWindowGestureActive ? "drag" : "space_stabilization")
        }
        #endif
        guard !defersWindowEventWork, !pendingWindowEvents.isEmpty || pendingBentoFocusCheck else { return }
        // Frame traffic must not postpone an already queued window arrival.
        if windowEventTask != nil, windowEventTaskIncludesTopology,
           !expeditesArrival || windowEventTaskIsImmediate {
            #if DEBUG
            tracePendingArrivals("arrival_coalesced", reason: "topology_deadline_already_queued")
            #endif
            return
        }
        windowEventTask?.cancel()
        windowEventTaskIncludesTopology = pendingWindowEvents.topologyChanged
        windowEventTaskIsImmediate = delay == .zero
        #if DEBUG
        tracePendingArrivals("event_pass_queued", reason: "delay_\(delay)")
        #endif
        let sleep = windowEventSleep
        windowEventTask = Task { @MainActor [weak self] in
            // Defer one actor turn to keep AX delivery non-reentrant; readable arrivals need no timer.
            guard !Task.isCancelled else { return }
            if delay > .zero { try? await sleep(delay) }
            guard let self, !Task.isCancelled else { return }
            #if DEBUG
            self.tracePendingArrivals("event_pass_started", reason: "queued_task")
            #endif
            self.windowEventTask = nil
            self.windowEventTaskIncludesTopology = false
            self.windowEventTaskIsImmediate = false
            self.processPendingWindowEvents()
        }
    }

    func processPendingWindowEvents(windows suppliedWindows: [WindowSnapshot]? = nil, forceRefresh: Bool = false) {
        if savedLayoutApplier?.ownedDisplayID != nil { return }
        guard !defersWindowEventWork, !pendingWindowEvents.isEmpty || pendingBentoFocusCheck else { return }
        if suppliedWindows == nil, !forceRefresh, placeCreatedWindowsFromTargetedReads() { return }
        let priorRecoveryGeneration = applicationRecoveryGeneration
        if applicationRecoveryGeneration == nil,
           !applicationRecoveryPendingWindows.isEmpty || !applicationRecoveryFrameEventPIDs.isEmpty
               || !system.unresponsiveApplicationRecoveryDeadlines.isEmpty {
            applicationRecoveryGeneration = spaceStabilizationGeneration
        }
        defer { applicationRecoveryGeneration = priorRecoveryGeneration }
        let pendingEvents = pendingWindowEvents
        var changedIDs = pendingEvents.frameEventWindowIDs
        var refreshTopology = pendingEvents.topologyChanged
            || (pendingBentoFocusCheck && bentoPeersNeedTopologyRefresh())
        if !refreshTopology, changedIDs.isEmpty {
            pendingBentoFocusCheck = false
            windowEventRetryBackoff.reset()
            return
        }
        let observationGeneration = spaceStabilizationGeneration
        let windows: [WindowSnapshot]
        // A frame notification can be the only signal of a display transfer.
        // Never admit a new participant from a partial inventory.
        if let suppliedWindows {
            windows = suppliedWindows
        } else if !refreshTopology, !changedIDs.isEmpty,
                  let targeted = targetedFrameInventory(changedIDs) {
            windows = targeted
        } else {
            guard let completeSweep = try? observeVisibleWindows(reconcilesRecovery: refreshTopology) else {
                if refreshTopology { pendingWindowEvents.recordTopologyChange() }
                schedulePendingWindowEvents(after: windowEventRetryBackoff.nextDelayAfterFailure())
                return
            }
            windows = completeSweep
        }
        if !refreshTopology {
            refreshTopology = windows.contains { changedIDs.contains($0.id) && needsDesktopArrival($0) }
        }
        for window in windows {
            // A peer closure can trigger source reconciliation before the
            // moving window's frame notification, or without one at all.
            if conflictingDestination(window) != nil,
               changedIDs.contains(window.id) || (refreshTopology &&
                   observedProcessIdentifiers[window.id] == window.processIdentifier) {
                deferDisplayTransfer(window)
            }
        }
        let visibleIDs = Set(windows.map(\.id))
        // The moving window can return before a peer's pending snap is
        // readable. Keep the original retry deadline for both events.
        let missingFrames: Set<WindowID> = pendingDisplayTransfers.isEmpty ? [] :
            changedIDs.subtracting(visibleIDs)
                .subtracting(confirmedGoneWindowIDs).subtracting(confirmedMinimizedWindowIDs)
        var missingBySource: [DisplayID: Set<WindowID>] = [:]
        if !missingFrames.isEmpty {
            for source in Set(pendingDisplayTransfers.values.map(\.source)) {
                missingBySource[source] = transferMembers(on: source).intersection(missingFrames)
            }
        }
        // Only a fresh peer move can start another check. It may arrive
        // in the same pass that expires the original transfer.
        if changedIDs.contains(where: {
            !visibleIDs.contains($0) && !replayedTransferFrames.contains($0) && canWatchForMissingArrival($0)
        }) {
            watchForMissingArrival()
        }
        for (id, transfer) in pendingDisplayTransfers {
            // A drag can discard a buffered frame. Always expire the hold,
            // even if this pass belongs to a different window.
            let expired = clock.now >= transfer.deadline
            guard expired || changedIDs.contains(id) else { continue }
            if !expired, missingFrames.contains(id) || missingBySource[transfer.source]?.isEmpty == false {
                continue
            }
            if let window = windows.first(where: { $0.id == id }), window.displayID == transfer.source,
               conflictingDestination(window) != nil {
                guard expired else { continue }
                confirmedOverhangs[id] = (window.processIdentifier, transfer.source, window.frame)
            }
            transfer.retry.cancel()
            pendingDisplayTransfers.removeValue(forKey: id)
            refreshTopology = true
        }
        // The adapter caches this by generation; ordinary frame merges do not advance it.
        let nativeObservation = system.nativeDesktopObservation()
        let eligible = bentoEligible(windows.filter { $0.isEligible && !$0.isFloating })
        recordObservedWindows(windows, observation: nativeObservation)
        let recoveredFrameIDs = Set(windows.filter {
            applicationRecoveryFrameEventPIDs[$0.id] == $0.processIdentifier
                && !confirmedGoneWindowIDs.contains($0.id)
        }.map(\.id))
        var recoveryFrameResults = Dictionary(uniqueKeysWithValues: recoveredFrameIDs.map { ($0, RecoveryFrameResult.deferred) })
        func recordRecoveryFrameResult(_ result: RecoveryFrameResult, on displayID: DisplayID) {
            for window in windows where window.displayID == displayID && recoveredFrameIDs.contains(window.id) {
                recoveryFrameResults[window.id] = result
            }
        }
        changedIDs.formUnion(recoveredFrameIDs)
        // A peer's resize can also write every window in the source tree.
        // Retain the peer event until the transfer check releases the tree.
        var deferredFrames: Set<WindowID> = []
        if !pendingDisplayTransfers.isEmpty {
            let sources = Set(pendingDisplayTransfers.values.map(\.source))
            deferredFrames = Set(windows.filter { sources.contains($0.displayID) && changedIDs.contains($0.id) }.map(\.id))
            for source in sources {
                if let missing = missingBySource[source] { deferredFrames.formUnion(missing) }
            }
            changedIDs.subtract(deferredFrames)
        }
        // Any sweep can read a held app before its recovery timer fires.
        let previousRecoveryGeneration = applicationRecoveryGeneration
        if applicationRecoveryGeneration == nil, !recoveredFrameIDs.isEmpty {
            applicationRecoveryGeneration = observationGeneration
        }
        defer { applicationRecoveryGeneration = previousRecoveryGeneration }
        pendingWindowEvents.acknowledge(pendingEvents)
        replayedTransferFrames = deferredFrames
        if !deferredFrames.isEmpty { pendingWindowEvents.recordFrameChanges(deferredFrames) }
        // Hold release does not observe off-screen windows. A stale classification
        // must also leave their exact event identities for the current desktop.
        let previousFallbackMatches = applicationRecoveryFallbackMatches
        defer { applicationRecoveryFallbackMatches = previousFallbackMatches }
        prepareApplicationRecoverySessions(windows: windows)
        let recoverySessions = sessionStore.sessions
        defer {
            let recoveredDisplayIDs = Set(windows.filter { recoveredFrameIDs.contains($0.id) }.map(\.displayID))
            let currentDisplays = Set(recoverySessions.values.filter { session in
                recoveredDisplayIDs.contains(session.displayID)
                    && recoveryDesktopIsCurrent(for: session)
                    && sessionStore.session(for: session.displayID)?.id == session.id
            }.map(\.displayID))
            let classifiedIDs = Set(windows.filter {
                recoveredFrameIDs.contains($0.id) && currentDisplays.contains($0.displayID)
                    && recoveryFrameResults[$0.id]?.isHandled == true
            }.map(\.id))
            let heldPIDs = Set(system.unresponsiveApplicationRecoveryDeadlines.keys)
            applicationRecoveryFrameEventPIDs = applicationRecoveryFrameEventPIDs.filter {
                (heldPIDs.contains($0.value) || !classifiedIDs.contains($0.key))
                    && !confirmedGoneWindowIDs.contains($0.key)
            }
            pendingWindowEvents.recordFrameChanges(Set(windows.filter {
                applicationRecoveryFrameEventPIDs[$0.id] == $0.processIdentifier
            }.map(\.id)))
        }
        pendingBentoFocusCheck = false
        windowEventRetryBackoff.reset()
        let now = Date()
        pendingRestoredWindowDeadlines = pendingRestoredWindowDeadlines.filter { windowID, deadline in
            !visibleIDs.contains(windowID) && deadline > now
        }
        // A successful sweep can omit a window whose first AX snapshot is not ready.
        let arrivalNow = windowArrivalNow()
        pendingWindowArrivals.removeAll { arrival in
            #if DEBUG
            if arrivalTrace.isEnabled, (arrival.deadline <= arrivalNow
                || system.unresponsiveApplicationRecoveryDeadlines[arrival.processIdentifier] != nil),
                !windows.contains(where: { window in
                    window.processIdentifier == arrival.processIdentifier
                        && (arrival.windowID.map { $0 == window.id } ?? !arrival.observedIDs.contains(window.id))
                }) {
                arrivalTrace.record("arrival_dropped", pid: arrival.processIdentifier, windowID: arrival.windowID,
                    reason: arrival.deadline <= arrivalNow ? "readiness_deadline" : "unresponsive_application_recovery")
            }
            #endif
            return arrival.deadline <= arrivalNow
                || system.unresponsiveApplicationRecoveryDeadlines[arrival.processIdentifier] != nil
                // A floating or ineligible window may still become an ordinary window before the deadline.
                || (!arrival.hasMultipleUnknownCreations && windows.contains { window in
                    !window.isFloating && window.isEligible && window.processIdentifier == arrival.processIdentifier
                        && (arrival.windowID.map { $0 == window.id }
                            ?? !arrival.observedIDs.contains(window.id))
                })
        }
        let shouldRetryWindowReadiness = !pendingRestoredWindowDeadlines.isEmpty
            || !pendingWindowArrivals.isEmpty
        // A readable floating arrival rarely changes class; recheck it at the ordinary cadence.
        let arrivalsAreReadable = pendingRestoredWindowDeadlines.isEmpty && pendingWindowArrivals.allSatisfy { arrival in
            !arrival.hasMultipleUnknownCreations && windows.contains { window in
                window.processIdentifier == arrival.processIdentifier
                    && (arrival.windowID.map { $0 == window.id } ?? !arrival.observedIDs.contains(window.id))
            }
        }
        if shouldRetryWindowReadiness { pendingWindowEvents.recordTopologyChange() }
        defer {
            if shouldRetryWindowReadiness {
                schedulePendingWindowEvents(after: arrivalsAreReadable ? WindowEventRetryBackoff.initialDelay : nil)
            }
        }
        guard !changedIDs.isEmpty else {
            if refreshTopology {
                refreshActiveWindows(force: forceRefresh, windows: windows, recoveryFrameResults: recoveryFrameResults)
            } else {
                refreshDividerBoundaries(windows: windows)
            }
            return
        }

        let windowsByID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let externalIDs = Set(changedIDs.filter { id in
            guard let frame = windowsByID[id]?.frame else { return false }
            return !coordinator.matchesExpectedMutation(windowID: id, actualFrame: frame)
        })
        coordinator.finishExpectedMutations(observing: windows)
        for id in recoveredFrameIDs where !externalIDs.contains(id) {
            recoveryFrameResults[id] = .handled
        }
        guard !externalIDs.isEmpty else {
            if refreshTopology {
                refreshActiveWindows(force: forceRefresh, windows: windows, recoveryFrameResults: recoveryFrameResults)
            } else {
                refreshDividerBoundaries(windows: windows)
            }
            return
        }

        var classifiedFramesMayHaveChanged = false
        let displayIDs = Set(externalIDs.compactMap { windowsByID[$0]?.displayID })
        for displayID in displayIDs {
            // A BetterTile divider commit owns its read-back settlement. Do
            // not start a second adoption cycle from the same AX callbacks.
            if let session = sessionStore.session(for: displayID), session.mode == .tabbed {
                guard settlementTasks[displayID] == nil else { continue }
                // A new window's frame callback cannot resize an existing pane.
                if !externalIDs.isDisjoint(with: session.tabbedState?.selectedWindowIDs ?? []) {
                    classifiedFramesMayHaveChanged = true
                }
                adoptTabbedResize(of: externalIDs, session: session, windows: windows)
                recordRecoveryFrameResult(.handled, on: displayID)
                continue
            }
            if sessionStore.session(for: displayID)?.mode == .manual {
                recordRecoveryFrameResult(.handled, on: displayID)
            }
            guard var session = sessionStore.session(for: displayID),
                  session.mode == .bento,
                  !focusRestoreSessionIDs.contains(session.id),
                  !session.automaticWritesSuspended,
                  let display = system.display(id: displayID)
            else { continue }
            let returningIDs = Set(bentoEligible(windows).filter {
                (previousRecoveryGeneration != nil || recoveredFrameIDs.contains($0.id))
                    && externalIDs.contains($0.id) && $0.displayID == displayID && $0.isEligible && !$0.isFloating
            }.map(\.id)).subtracting(Set(session.bentoState.root?.windowIDs ?? []).union(session.bentoState.floatingWindowIDs))
            let displayWindows = windows.filter {
                $0.displayID == displayID && (session.windowIDs.contains($0.id) || returningIDs.contains($0.id))
            }
            let frames = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.frame) })
            let constraints = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.constraints) })
            let displayChanges = Set(externalIDs.filter { id in
                guard windowsByID[id]?.displayID == displayID, let frame = frames[id] else { return false }
                return recoveredFrameIDs.contains(id)
                    || session.lastObservedFrames[id]?.approximatelyEquals(frame, tolerance: 1) != true
            })
            guard !displayChanges.isEmpty else {
                recordRecoveryFrameResult(.handled, on: displayID)
                continue
            }

            // Classify before fitting. The fitter can only read a moved edge as
            // a divider position, so a window relocated by macOS's own
            // Window > Move & Resize used to have its new far edge mistaken for
            // a dragged divider, collapsing its neighbour to a sliver.
            let expectedFrames = Dictionary(
                uniqueKeysWithValues: session.bentoState
                    .placements(in: display.visibleFrame)
                    .map { ($0.windowID, $0.frame) }
            )
            let classifications = Dictionary(
                uniqueKeysWithValues: displayChanges.compactMap { id -> (WindowID, ExternalWindowChange)? in
                    guard let observed = frames[id] else { return nil }
                    if returningIDs.contains(id),
                       let action = ExternalWindowChangeClassifier.matchDestination(observed, in: display.visibleFrame) {
                        return (id, .snapDestination(action))
                    }
                    guard let expected = expectedFrames[id] else { return nil }
                    return (id, ExternalWindowChangeClassifier.classify(
                        expected: expected,
                        observed: observed,
                        in: display.visibleFrame,
                        edgeTolerance: configuration.adjacencyTolerance
                    ))
                }
            )

            let route = ExternalChangeRouter.route(classifications)
            if settlementTasks[displayID] != nil {
                // Only recovery's genuine native snap supersedes settlement.
                guard applicationRecoveryGeneration != nil, case .snap = route,
                      windows.contains(where: { window in
                          window.displayID == displayID && (recoveredFrameIDs.contains(window.id)
                              || applicationRecoveryPendingWindows[window.id] == window.processIdentifier)
                      }) else { continue }
                settlementTasks.removeValue(forKey: displayID)?.cancel()
            }
            let removedIDs = confirmedGoneWindowIDs.union(confirmedMinimizedWindowIDs)
            let knownSpaceWindowIDs = knownSpaceWindowIDs(
                on: displayID, eligible: eligible, observation: nativeObservation)
            if !recoveredFrameIDs.isDisjoint(with: displayChanges),
               !removedIDs.isDisjoint(with: session.windowIDs
                   .union(session.bentoState.root?.windowIDs ?? [])
                   .union(session.bentoState.floatingWindowIDs)),
               case let .update(updated, _, _) = BentoSessionReducer().reconcile(
                   session: session,
                   observation: BentoObservation(bounds: display.visibleFrame,
                       windows: displayWindows, focusedWindowID: session.focusedWindowID),
                   paneGap: session.paneGap(configured: paneGapForLayout),
                   confirmedGone: confirmedGoneWindowIDs,
                   minimized: confirmedMinimizedWindowIDs,
                   hiddenApplicationWindowIDs: system.hiddenApplicationWindowIDs,
                   knownSpaceWindowIDs: knownSpaceWindowIDs,
                   heldWindowIDs: heldWindowIDs(
                       among: knownSpaceWindowIDs, on: displayID, eligible: eligible, observation: nativeObservation),
                   onScreenWindowIDs: system.unreadOnScreenWindowIDs,
                   now: clock.now,
                   newWindowSide: configuration.bentoNewWindowSide,
                   balancesNewWindows: configuration.bentoBalancesNewWindows
               ) {
                // Keep confirmed removals provisional with the recovery transaction.
                session = updated
                session.windowIDs.subtract(removedIDs)
            }
            let dividerChanges: Set<WindowID>
            switch route {
            case let .snap(windowID, action):
                classifiedFramesMayHaveChanged = true
                // A recognised destination runs through the same planner a
                // BetterTile shortcut uses, so macOS's commands and BetterTile's
                // own produce identical layouts rather than two rules.
                let sourceBaselineFrame = session.lastObservedFrames[windowID]
                    ?? (returningIDs.contains(windowID) ? frames[windowID] : nil)
                if !returningIDs.isEmpty {
                    session.windowIDs.formUnion(returningIDs)
                    session.isBentoInitialized = true
                }
                let result = applyExternalSnap(
                    windowID: windowID,
                    action: action,
                    session: &session,
                    sourceBaselineFrame: sourceBaselineFrame,
                    displayWindows: displayWindows,
                    display: display
                )
                recordRecoveryFrameResult(.mutation(result), on: displayID)
                continue
            case .restoreLayout:
                classifiedFramesMayHaveChanged = true
                // Unrecognised movement cannot be expressed as a weight change.
                // Put the layout back rather than let the tree drift out of
                // step with the windows; general adoption is handled separately.
                recordRecoveryFrameResult(.mutation(
                    restoreBentoLayout(session: session, displayWindows: displayWindows, display: display)
                ), on: displayID)
                continue
            case .none:
                recordRecoveryFrameResult(.handled, on: displayID)
                continue
            case let .fitDividers(ids):
                classifiedFramesMayHaveChanged = true
                dividerChanges = ids
            }

            guard let fitted = BentoLayoutFitter(tolerance: configuration.adjacencyTolerance).fit(
                state: session.bentoState,
                currentFrames: frames,
                changedWindowIDs: dividerChanges,
                in: display.visibleFrame,
                constraints: constraints
            ) else {
                recordRecoveryFrameResult(.mutation(
                    restoreBentoLayout(session: session, displayWindows: displayWindows, display: display)
                ), on: displayID)
                continue
            }
            session.bentoState = fitted.state
            // An adopted edge resize is a layout change like a divider drag:
            // restoring a tree remembered at an earlier minimize would undo it.
            session.forgetRememberedBentoLayouts()
            let placements = fitted.placements.filter { session.windowIDs.contains($0.windowID) }
            let commitResult = commitBentoProposal(
                placements,
                session: &session,
                display: display,
                surfaceFailure: false
            )
            recordRecoveryFrameResult(.mutation(commitResult.result), on: displayID)
            if commitResult.result == .committed {
                scheduleBentoSettlement(displayID: displayID, changedWindowIDs: dividerChanges)
            } else if commitResult.result.needsRepair {
                suspendAutomaticBentoWrites(
                    displayID: displayID,
                    sessionID: session.id,
                    error: commitResult.failureReason ?? "The divider change could not be adopted."
                )
            }
        }
        if refreshTopology {
            // Classification without a mutation leaves this inventory current.
            refreshActiveWindows(force: forceRefresh, windows: classifiedFramesMayHaveChanged ? nil : windows,
                                 revalidatesSuppliedWindows: true, recoveryFrameResults: recoveryFrameResults)
        } else {
            refreshDividerBoundaries()
        }
    }

    /// Routes an externally produced snap through the same planner
    /// `performBentoAction` uses, so a macOS Move & Resize command and the
    /// equivalent BetterTile shortcut resolve to the same layout, including its
    /// pane-swap behaviour.
    @discardableResult
    private func applyExternalSnap(
        windowID: WindowID,
        action: WindowAction,
        session: inout LayoutSession,
        sourceBaselineFrame: BTRect?,
        displayWindows: [WindowSnapshot],
        display: DisplaySnapshot
    ) -> BentoProposalCommitResult {
        let baselineFrames = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.frame) })
        let constraints = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.constraints) })
        guard let partition = action.partition,
              let plan = BentoDropPlanner().plan(
                  intent: .snap(action: action, frame: partition.frame(in: display.visibleFrame)),
                  sourceWindowID: windowID,
                  state: session.bentoState,
                  baselineFrames: baselineFrames,
                  constraints: constraints,
                  contextWindowIDs: Set(displayWindows.map(\.id)),
                  in: display.visibleFrame
              )
        else {
            if applicationRecoveryFrameEventPIDs[windowID] == nil {
                restoreBentoLayout(session: session, displayWindows: displayWindows, display: display)
            }
            return .rejected
        }
        // Apply before committing. A proposed tree that the coordinator could
        // not realise must not become the session's state, or the layout and
        // the windows disagree from then on.
        session.bentoState = plan.state
        if !plan.isFocusDrop { session.forgetRememberedBentoLayouts() }
        // macOS's Window > Fill resolves to the same focus plan a BetterTile
        // maximize does, and a focus plan covers its peers instead of tiling
        // beside them. Committing only its placement would leave those peers
        // visible under the filled window while the tree still called them
        // tiled.
        if plan.isFocusDrop {
            guard let sourceBaselineFrame else {
                restoreBentoLayout(session: session, displayWindows: displayWindows, display: display)
                return .rejected
            }
            return applyExternalFocusDrop(
                plan: plan,
                action: action,
                windowID: windowID,
                session: &session,
                sourceBaselineFrame: sourceBaselineFrame,
                displayWindows: displayWindows,
                display: display
            )
        }
        let commitResult = commitBentoProposal(
            plan.placements,
            session: &session,
            display: display,
            surfaceFailure: false
        )
        guard commitResult.result == .committed else {
            if commitResult.result.needsRepair {
                suspendAutomaticBentoWrites(
                    displayID: display.id,
                    sessionID: session.id,
                    error: commitResult.failureReason ?? "The external window change could not be adopted."
                )
            }
            return commitResult.result
        }
        scheduleBentoSettlement(displayID: display.id, changedWindowIDs: Set(plan.placements.map(\.windowID)))
        refreshDividerBoundaries()
        return .committed
    }

    /// Names the windows that cannot fit beside each other. A long window
    /// title is shortened by its rendered width, so the rest of the message
    /// stays within the result pill's two lines.
    nonisolated static func overlapMessage(_ names: [String]) -> String {
        ResultPillLayout.detail(naming: Array(names.prefix(2))) { titles in
            "\(titles.joined(separator: " and ")) cannot fit beside each other at their minimum sizes."
        }
    }

    /// A window beyond Bento's six panes floats where it opened. Say so at
    /// once, with what the user can do, instead of leaving it over the tiles
    /// silently.
    private func announceBentoOverflow(before: LayoutSession, on display: DisplaySnapshot, windows: [WindowSnapshot]) {
        guard let after = sessionStore.session(for: display.id), after.mode == .bento,
              (after.bentoState.root?.windowIDs.count ?? 0) >= 6 else { return }
        let newlyFloating = after.automaticallyFloatingWindowIDs.subtracting(before.automaticallyFloatingWindowIDs)
        guard let window = windows.first(where: { newlyFloating.contains($0.id) }) else { return }
        statusMessage = ResultPillLayout.detail(naming: window.title.isEmpty ? [] : [window.title]) { titles in
            let name = titles.first.map { "“\($0)”" } ?? "This window"
            return "Adaptive manages up to six windows. \(name) stays floating: drop it on a pane to swap, or switch this desktop to Tabbed."
        }
        presentActionResult(succeeded: false, error: statusMessage, displayID: display.id)
    }

    private func endBentoFocusForPartition(
        _ action: WindowAction,
        window: WindowSnapshot,
        target: LayoutWheelTarget? = nil,
        restoringSession: LayoutSession?,
        cyclesShortcut: Bool = false
    ) -> Bool {
        guard BentoDropPlanner.partitionActions.contains(action),
              var session = sessionStore.session(for: window.displayID), session.mode == .bento,
              let display = system.display(id: window.displayID) else { return false }
        if restoringSession?.id == session.id, let restoringSession {
            session.excludedFocusWindowIDs.formUnion(restoringSession.excludedFocusWindowIDs)
        }
        let peers = session.excludedFocusWindowIDs
        guard !peers.isEmpty else { return false }
        let target = target ?? LayoutWheelTarget(
            windowID: window.id,
            displayID: display.id,
            visibleFrame: display.visibleFrame,
            desktopSessionID: session.id,
            nativeSpaceID: session.nativeSpaceID
                ?? system.refreshNativeDesktopObservation()?.currentSpace(on: display.id),
            layoutMode: session.mode
        )
        restoreFocusPeers(peers, sessionID: session.id)
        sessionStore.update(display.id) { $0.excludedFocusWindowIDs.removeAll() }
        if let windows = try? observeVisibleWindows(),
           peers.allSatisfy({ id in windows.contains { $0.id == id && $0.displayID == display.id && $0.isEligible } }) {
            bentoStateBeforeFocus.removeValue(forKey: session.id)
            return false
        }
        scheduleBentoFocusRestore(session: session, display: display, onPeersReturned: { [weak self] in
            self?.performLayoutWheel(.windowAction(action), for: target, cyclesShortcut: cyclesShortcut)
        })
        return true
    }

    /// Maximize, Almost Maximize, Center, or Center & Resize on a tiled Bento
    /// window enters Focus mode at once, as a drag to such a zone does: the
    /// window is placed and its peers are minimized in one transaction.
    /// Restore, the same action again, or restoring any peer from the Dock
    /// ends it and returns the previous layout. Another focus action resizes
    /// the window and keeps its peers away. Nil means the action is not a
    /// Focus mode action for this window.
    private func performBentoFocusMode(
        _ action: WindowAction,
        window: WindowSnapshot,
        afterRestore: (@MainActor () -> Void)? = nil
    ) -> Bool? {
        guard action.isRestore || BentoDropPlanner.focusActions.contains(action),
              var session = sessionStore.session(for: window.displayID), session.mode == .bento,
              session.windowIDs.contains(window.id),
              let display = system.display(id: window.displayID) else { return nil }
        let isInFocusMode = !session.excludedFocusWindowIDs.isEmpty
        guard !isInFocusMode || !session.automaticWritesSuspended else { return nil }
        lastBentoFocusMessage = nil
        lastBentoFocusFeedback = nil
        if isInFocusMode, action.isRestore || action == bentoFocusActions[session.id] ?? .maximize {
            let peers = session.excludedFocusWindowIDs
            let refused = restoreFocusPeers(peers, sessionID: session.id)
            sessionStore.update(display.id) { $0.excludedFocusWindowIDs.removeAll() }
            // A Repair reports after the wait. At the deadline a plain
            // Restore reports only a peer whose application is not
            // responding, unless it already reported that peer here. A slow
            // peer that is still minimized stays recorded without a report.
            scheduleBentoFocusRestore(session: session, display: display, afterRestore: afterRestore,
                                      reportsUnreturnedPeers: afterRestore == nil, reportedPeers: refused)
            if !refused.isEmpty {
                // A fixed title: an application name must not pick the
                // title by keyword, as a free-form failure reason does.
                // An unreadable peer whose application still answers can be on
                // another Space, and without a desktop observation nothing says
                // so. Only a minimized or a not-answering peer is reported.
                let away = focusPeersAway(refused, sessionID: session.id)
                statusMessage = [
                    away.minimized.isEmpty ? nil : unreturnedFocusPeersMessage(away.minimized),
                    // The title already says "Use Repair Layout".
                    away.notResponding.isEmpty ? nil
                        : notRespondingFocusPeersMessage(away.notResponding, remedy: .tryAgain),
                ].compactMap { $0 }.joined(separator: " ")
                // A peer that is not reported leaves Restore a success. It stays
                // recorded, so Repair still tries it again.
                guard statusMessage?.isEmpty == false else {
                    statusMessage = nil
                    lastBentoFocusMessage = "Layout restored"
                    return true
                }
                lastBentoFocusFeedback = .failure(title: "Use Repair Layout", detail: statusMessage)
                return false
            }
            lastBentoFocusMessage = "Layout restored"
            return true
        }
        guard !action.isRestore, let windows = try? observeVisibleWindows() else { return nil }
        let displayWindows = windows.filter {
            $0.displayID == display.id && session.windowIDs.contains($0.id) && $0.isEligible && !$0.isFloating
        }
        // A lone window has no peers to cover; it is placed normally.
        guard displayWindows.count > 1 || isInFocusMode else { return nil }
        statusMessage = nil
        guard let plan = BentoDropPlanner().plan(
            intent: .snap(action: action, frame: display.visibleFrame),
            sourceWindowID: window.id,
            state: session.bentoState,
            baselineFrames: Dictionary(displayWindows.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first }),
            constraints: Dictionary(displayWindows.map { ($0.id, $0.constraints) }, uniquingKeysWith: { first, _ in first }),
            contextWindowIDs: Set(displayWindows.map(\.id)),
            in: display.visibleFrame
        ) else {
            statusMessage = "The window’s minimum size does not fit in that area."
            return false
        }
        // An explicit action owns the desktop again after a recovery stop.
        if session.automaticWritesSuspended {
            session.resumeAutomaticWrites()
            guard let resumed = sessionStore.commit(session, replacing: session.revision) else {
                statusMessage = "The Adaptive layout changed before Focus mode could begin. Try again."
                return false
            }
            session = resumed
        }
        let previousSnapshot = bentoStateBeforeFocus[session.id]
        if !isInFocusMode || previousSnapshot == nil {
            bentoStateBeforeFocus[session.id] = BentoFocusSnapshot(
                layout: session.bentoState,
                processes: Dictionary(displayWindows.map { ($0.id, FocusPeerProcess(window: $0)) },
                                      uniquingKeysWith: { first, _ in first })
            )
        }
        guard applyExternalFocusDrop(
            plan: plan, action: action, windowID: window.id, session: &session,
            sourceBaselineFrame: window.frame, displayWindows: displayWindows, display: display
        ) == .committed else {
            bentoStateBeforeFocus[session.id] = previousSnapshot
            statusMessage = statusMessage ?? "Focus mode could not place the window and minimize its peers."
            return false
        }
        let covered = sessionStore.session(for: display.id)?.excludedFocusWindowIDs.count ?? 0
        lastBentoFocusMessage = "Focus mode · \(covered) minimized"
        return true
    }

    /// Restore outside Focus mode on a tiled window. Its history can hold a
    /// frame from before the layout, which would put it over its peers while
    /// the layout still counts it as tiled. It returns to its pane instead.
    /// Nil means that ordinary Restore applies.
    private func planBentoPaneRestore(_ window: WindowSnapshot) -> LayoutWheelPlanOutcome? {
        guard let session = sessionStore.session(for: window.displayID), session.mode == .bento,
              session.excludedFocusWindowIDs.isEmpty,
              session.bentoState.root?.contains(windowID: window.id) == true,
              let display = system.display(id: window.displayID),
              let windows = try? observeVisibleWindows() else { return nil }
        let displayWindows = bentoEligible(windows.filter {
            $0.displayID == display.id && session.windowIDs.contains($0.id) && $0.isEligible && !$0.isFloating
        })
        guard displayWindows.count > 1, displayWindows.contains(where: { $0.id == window.id }) else { return nil }
        // After a move from another display, Restore returns the window there.
        if case let .ready(plan) = coordinator.planExact(.restore, for: window.id),
           !PlacementBounds.isReachable(plan.targetFrame, in: display.visibleFrame) { return nil }
        let placements = BentoLayoutEngine(state: session.bentoState).placements(for: displayWindows, in: display)
        guard let pane = placements.first(where: { $0.windowID == window.id })?.frame else { return nil }
        guard !window.frame.approximatelyEquals(pane, tolerance: 2) else {
            return .unavailable(reason: "This window is already in its pane.", displayID: display.id)
        }
        return .ready(.bento(BentoCommandProposal(
            sourceWindowID: window.id, session: session,
            plan: BentoDropPlan(state: session.bentoState, placements: placements),
            display: display, windows: windows, displayWindows: displayWindows,
            baselineFrames: Dictionary(displayWindows.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        )))
    }

    private func commitBentoPaneRestore(_ outcome: LayoutWheelPlanOutcome) {
        switch outcome {
        case let .ready(.bento(proposal)):
            statusMessage = nil
            let succeeded = commitLayoutWheelBento(proposal)
            presentActionResult(succeeded: succeeded, error: statusMessage, successMessage: "Layout restored",
                                displayID: proposal.display.id)
        case let .unavailable(reason, displayID):
            statusMessage = reason
            presentActionResult(succeeded: false, error: reason, displayID: displayID)
        case .ready:
            return
        }
    }

    private func isFocusModePeer(_ id: WindowID?) -> Bool {
        guard let id else { return false }
        return sessionStore.containsActiveSession { $0.excludedFocusWindowIDs.contains(id) }
    }

    /// Repair asks macOS again for each Focus mode peer that did not come
    /// back, and for peers that Focus mode still covers. It waits for the
    /// accepted requests before it lays out the display. Returns true when
    /// `repair` runs after that wait.
    private func retryUnreturnedFocusPeers(
        displayID: DisplayID, then repair: @escaping @MainActor () -> Void
    ) -> Bool {
        guard let session = sessionStore.session(for: displayID), session.mode == .bento,
              let display = system.display(id: displayID) else { return false }
        var outstanding = (unreturnedFocusPeers[session.id] ?? []).union(session.excludedFocusWindowIDs)
        guard !outstanding.isEmpty else { return false }
        // Repair ends Focus mode. Without this, the Repair after the wait
        // would see Focus mode again and restore the peers once more.
        sessionStore.update(displayID) { $0.excludedFocusWindowIDs.removeAll() }
        // A peer already back on screen needs no request. A peer on another
        // Space is not this desktop's to bring back.
        let windows = (try? observeVisibleWindows()) ?? []
        let visible = outstanding.filter { id in windows.contains { $0.id == id && $0.isEligible } }
        let elsewhere = focusPeersOnOtherSpaces(outstanding)
        recordUnreturnedFocusPeers([], returned: visible.union(elsewhere), sessionID: session.id)
        outstanding.subtract(visible.union(elsewhere))
        guard !outstanding.isEmpty else { return false }
        let requested = outstanding.subtracting(restoreFocusPeers(outstanding, sessionID: session.id))
        guard !requested.isEmpty else { return false }
        var waiting = session
        waiting.excludedFocusWindowIDs = requested
        scheduleBentoFocusRestore(session: waiting, display: display, onPeersReturned: repair)
        return true
    }

    /// The partial result of a Repair that placed the windows it could while
    /// a Focus mode peer stayed minimized. Peers that Repair placed are no
    /// longer unreturned. Nil when no unreturned peer is still minimized.
    private func unreturnedFocusPeersWarning(
        _ peers: Set<WindowID>, sessionID: DesktopSessionID, placed: [WindowSnapshot]
    ) -> ResultPillFeedback? {
        guard !peers.isEmpty else { return nil }
        let placedIDs = Set(placed.map(\.id))
        recordUnreturnedFocusPeers([], returned: placedIDs, sessionID: sessionID)
        let away = focusPeersAway(peers.subtracting(placedIDs), sessionID: sessionID)
        guard !away.isEmpty else { return nil }
        let minimized = away.minimized.isEmpty ? nil : unreturnedFocusPeersMessage(away.minimized)
            + (away.minimized.count == 1 ? " Restore it from the Dock." : " Restore them from the Dock.")
        let notResponding = away.notResponding.isEmpty ? nil : notRespondingFocusPeersMessage(away.notResponding)
        return .layoutResult(title: "Layout partly applied",
                             detail: [minimized, notResponding].compactMap { $0 }.joined(separator: " "),
                             kind: .warning, actions: [])
    }

    /// Asks macOS to restore the Focus mode peers. A peer that macOS refuses
    /// stays known as unreturned, so Repair tries it again and can name it.
    @discardableResult
    private func restoreFocusPeers(_ peers: Set<WindowID>, sessionID: DesktopSessionID) -> Set<WindowID> {
        let refused = coordinator.restoreFocusDropPeers(peers)
        for (windowID, reason) in refused.sorted(by: { $0.key < $1.key }) {
            Self.bentoLog.notice(
                "focus-drop peer \(windowID.rawValue, privacy: .private) not restored: \(reason, privacy: .private)")
        }
        recordUnreturnedFocusPeers(Set(refused.keys), sessionID: sessionID)
        return Set(refused.keys)
    }

    private func recordUnreturnedFocusPeers(
        _ unreturned: Set<WindowID>, returned: Set<WindowID> = [], sessionID: DesktopSessionID
    ) {
        var peers = unreturnedFocusPeers[sessionID] ?? []
        let added = unreturned.subtracting(peers)
        peers.subtract(returned)
        peers.formUnion(unreturned)
        unreturnedFocusPeers[sessionID] = peers.isEmpty ? nil : peers
        var unknown = added.filter { unreturnedFocusPeerProcesses[$0] == nil }
        // A hung application cannot answer a read, so prefer the process
        // read at Focus entry, then WindowServer's owner, then a read.
        for id in unknown {
            if let process = bentoStateBeforeFocus[sessionID]?.processes[id] {
                unreturnedFocusPeerProcesses[id] = process
                unknown.remove(id)
            }
        }
        if !unknown.isEmpty, let presence = windowServerPresence(for: unknown) {
            for (id, window) in presence {
                unreturnedFocusPeerProcesses[id] = FocusPeerProcess(processIdentifier: window.processIdentifier)
                unknown.remove(id)
            }
        }
        if !unknown.isEmpty {
            for window in (try? system.windowSnapshots(ids: unknown)) ?? [] {
                unreturnedFocusPeerProcesses[window.id] = FocusPeerProcess(window: window)
            }
        }
        pruneUnreturnedFocusPeerProcesses()
    }

    private func forgetUnreturnedFocusPeers(sessionID: DesktopSessionID) {
        guard unreturnedFocusPeers.removeValue(forKey: sessionID) != nil else { return }
        pruneUnreturnedFocusPeerProcesses()
    }

    /// A quit application's windows cannot come back. Its minimized windows
    /// may never send a destroyed notification, so its termination ends
    /// their record.
    private func forgetUnreturnedFocusPeers(ofProcess processIdentifier: Int32) {
        let gone = Set(unreturnedFocusPeerProcesses.filter { $0.value.processIdentifier == processIdentifier }.keys)
        guard !gone.isEmpty else { return }
        for sessionID in Array(unreturnedFocusPeers.keys) {
            recordUnreturnedFocusPeers([], returned: gone, sessionID: sessionID)
        }
    }

    private func pruneUnreturnedFocusPeerProcesses() {
        guard !unreturnedFocusPeerProcesses.isEmpty else { return }
        let recorded = unreturnedFocusPeers.values.reduce(into: Set<WindowID>()) { $0.formUnion($1) }
        unreturnedFocusPeerProcesses = unreturnedFocusPeerProcesses.filter { recorded.contains($0.key) }
    }

    /// The process of a Focus mode peer, read while its application answered.
    struct FocusPeerProcess: Hashable, Sendable {
        var processIdentifier: Int32
        var bundleIdentifier: String?
        /// False when WindowServer supplied the process without its bundle.
        var knowsBundleIdentifier: Bool

        init(processIdentifier: Int32, bundleIdentifier: String? = nil, knowsBundleIdentifier: Bool = false) {
            self.processIdentifier = processIdentifier
            self.bundleIdentifier = bundleIdentifier
            self.knowsBundleIdentifier = knowsBundleIdentifier
        }

        init(window: WindowSnapshot) {
            self.init(processIdentifier: window.processIdentifier, bundleIdentifier: window.bundleIdentifier,
                      knowsBundleIdentifier: true)
        }
    }

    /// Recorded Focus mode peers that are still away, by how BetterTile
    /// knows it.
    struct FocusPeersAway: Equatable {
        /// Read back as minimized.
        var minimized: Set<WindowID> = []
        /// Unreadable while the application does not answer, and not on
        /// screen in WindowServer.
        var notResponding: Set<WindowID> = []
        /// On another Space, including a window's own full-screen Space. Not
        /// away from this desktop in a way Repair can fix, so not reported.
        var elsewhere: Set<WindowID> = []
        var isEmpty: Bool { minimized.isEmpty && notResponding.isEmpty }
    }

    /// Peers that the last desktop observation places only on Spaces that
    /// are not current on any display. The observation is cached; reading it
    /// asks no application.
    private func focusPeersOnOtherSpaces(_ windowIDs: Set<WindowID>) -> Set<WindowID> {
        guard let observation = system.nativeDesktopObservation() else { return [] }
        let current = Set(observation.currentSpaceByDisplay.values)
        return windowIDs.filter { id in
            guard let membership = observation.windowMembership[id], !membership.isEmpty else { return false }
            return membership.isDisjoint(with: current)
        }
    }

    /// Sorts recorded peers that are still away, and forgets peers that moved
    /// to another Space.
    ///
    /// - A peer on another Space leaves the record without a report. The
    ///   Accessibility read cannot see it and WindowServer shows it off
    ///   screen, but its application answers; the user moved it.
    /// - A readable peer is away while it is minimized.
    /// - An unreadable peer is not responding only with direct evidence:
    ///   its application stopped answering Accessibility calls. It is away
    ///   while WindowServer does not show it on screen.
    /// - Any other unreadable peer, for example one that closed or one on
    ///   another Space without a desktop observation, is not reported, even
    ///   when macOS refused its restore.
    ///
    /// Each application is read at most until it stops answering, so a hung
    /// application costs one timeout per check, not one per window.
    private func focusPeersAway(_ windowIDs: Set<WindowID>, sessionID: DesktopSessionID) -> FocusPeersAway {
        guard !windowIDs.isEmpty else { return FocusPeersAway() }
        var away = FocusPeersAway()
        away.elsewhere = focusPeersOnOtherSpaces(windowIDs)
        recordUnreturnedFocusPeers([], returned: away.elsewhere, sessionID: sessionID)
        let read = readFocusPeers(windowIDs.subtracting(away.elsewhere))
        away.minimized = Set(read.snapshots.values.filter(\.isMinimized).map(\.id))
        guard !read.notAnswering.isEmpty else { return away }
        let presence = windowServerPresence(for: read.notAnswering) ?? [:]
        away.notResponding = read.notAnswering.filter { presence[$0]?.isOnScreen != true }
        return away
    }

    /// Reads recorded peers one application at a time. A peer of an
    /// application already held as not answering, or that stopped answering
    /// earlier in this read, is not read at all.
    private func readFocusPeers(
        _ windowIDs: Set<WindowID>
    ) -> (snapshots: [WindowID: WindowSnapshot], notAnswering: Set<WindowID>) {
        var snapshots: [WindowID: WindowSnapshot] = [:]
        var notAnswering: Set<WindowID> = []
        var silent: Set<Int32> = []
        // Evidence that an application does not answer: a call that waited
        // out its timeout holds it for 2 s (`UnresponsiveApplicationGate`), and
        // a sweep then keeps it in inventory backoff, up to
        // `maximumInventoryBackoffSeconds`, without messaging it. A targeted
        // read during that backoff can fail without a call, so the call hold
        // alone could expire while the application is still stopped.
        //
        // Before a read, only the call hold skips it. The sweep's unread set
        // is rebuilt only by a complete sweep, and an application that
        // becomes active again releases the gate but not that set, so a
        // recovered application must still be read.
        for id in windowIDs.sorted() {
            let process = unreturnedFocusPeerProcesses[id]?.processIdentifier
            if let process, silent.contains(process) { notAnswering.insert(id); continue }
            if !system.isApplicationUnresponsive(for: id),
               let snapshot = (try? system.windowSnapshots(ids: [id]))?.first {
                snapshots[id] = snapshot
                continue
            }
            // After a failed read, the read itself can have timed out, or run a
            // sweep that left the application unread during its backoff.
            if system.isApplicationUnresponsive(for: id) || system.unreadableApplicationWindowIDs.contains(id) {
                notAnswering.insert(id)
                if let process { silent.insert(process) }
            }
        }
        return (snapshots, notAnswering)
    }

    private func windowServerPresence(for windowIDs: Set<WindowID>) -> [WindowID: WindowServerPresence]? {
        (system as? any WindowStackReading)?.windowServerPresence(for: windowIDs)
    }

    /// The Restore result at the end of the wait, for definite failures only:
    /// a peer whose application is not responding. A peer that is still
    /// minimized there gets no pill, because an application can take longer
    /// to show its window. It stays recorded, so a later Repair tries it again
    /// and reports it. Nil when no peer's application is not responding.
    private func focusPeersNotRespondingFeedback(_ away: FocusPeersAway) -> ResultPillFeedback? {
        guard !away.notResponding.isEmpty else { return nil }
        // The same pill as a refusal whose application is not responding.
        return .failure(title: "Use Repair Layout",
                        detail: notRespondingFocusPeersMessage(away.notResponding, remedy: .tryAgain))
    }

    /// Names the applications whose Focus mode peers stayed minimized, such
    /// as "The TextEdit window stayed minimized."
    private func unreturnedFocusPeersMessage(_ windowIDs: Set<WindowID>) -> String {
        Self.unreturnedFocusPeersMessage(names: focusPeerApplicationNames(windowIDs), windowCount: windowIDs.count)
    }

    /// Names the applications of peers that did not come back because they
    /// do not answer, such as "The TextEdit window did not come back.
    /// TextEdit is not responding."
    private func notRespondingFocusPeersMessage(
        _ windowIDs: Set<WindowID>, remedy: NotRespondingRemedy = .repairLayout
    ) -> String {
        let processes = Set(windowIDs.compactMap { unreturnedFocusPeerProcesses[$0]?.processIdentifier })
        return Self.notRespondingFocusPeersMessage(
            names: focusPeerApplicationNames(windowIDs), windowCount: windowIDs.count,
            applicationCount: processes.count, remedy: remedy)
    }

    /// Each application name once, in window order. The recorded process
    /// and bundle name a stopped or hung application without a window read.
    private func focusPeerApplicationNames(_ windowIDs: Set<WindowID>) -> [String] {
        var names: [String] = []
        for id in windowIDs.sorted() {
            guard let process = unreturnedFocusPeerProcesses[id],
                  let name = applicationNameForProcess(process)
                    ?? process.bundleIdentifier.map(Self.applicationName(for:)),
                  !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }

    nonisolated static func unreturnedFocusPeersMessage(names: [String], windowCount: Int) -> String {
        focusPeersSentence(names: names, windowCount: windowCount) { subject, _ in "\(subject) stayed minimized." }
    }

    /// What a not-responding sentence tells the user to do.
    enum NotRespondingRemedy: Sendable {
        /// "Use Repair Layout when it responds."
        case repairLayout
        /// "Try again when it responds.", under a "Use Repair Layout" title.
        case tryAgain
    }

    /// Such as "TextEdit is not responding, so its window did not come back.
    /// Use Repair Layout when it responds."
    /// - Parameter applicationCount: The number of applications, when known,
    ///   for peers whose applications have no name.
    nonisolated static func notRespondingFocusPeersMessage(
        names: [String], windowCount: Int, applicationCount: Int = 0, remedy: NotRespondingRemedy = .repairLayout
    ) -> String {
        let windows = windowCount == 1 ? "window" : "windows"
        let several = names.isEmpty ? applicationCount > 1 : names.count > 1
        let action = switch remedy {
        case .repairLayout: several ? "Use Repair Layout when they respond." : "Use Repair Layout when it responds."
        case .tryAgain: several ? "Try again when they respond." : "Try again when it responds."
        }
        let rest = " not responding, so \(several ? "their" : "its") \(windows) did not come back. " + action
        guard !names.isEmpty else { return (several ? "Some applications are" : "An application is") + rest }
        let shown = Array(names.prefix(2))
        let more = names.count - shown.count
        return ResultPillLayout.detail(naming: shown) { titles in
            let list = switch (titles.count, more) {
            case (1, _): titles[0]
            case (_, 0): "\(titles[0]) and \(titles[1])"
            case (_, 1): "\(titles[0]), \(titles[1]), and 1 more app"
            default: "\(titles[0]), \(titles[1]), and \(more) more apps"
            }
            return list + (several ? " are" : " is") + rest
        }
    }

    /// Builds a sentence about the peers' windows, such as "The TextEdit and
    /// Terminal windows", shortening the names, not the words around them.
    private nonisolated static func focusPeersSentence(
        names: [String], windowCount: Int, _ compose: (String, [String]) -> String
    ) -> String {
        let noun = windowCount == 1 ? "window" : "windows"
        guard !names.isEmpty else {
            return compose(windowCount == 1 ? "A window" : "\(windowCount) windows", [])
        }
        let shown = Array(names.prefix(2))
        let more = names.count - shown.count
        return ResultPillLayout.detail(naming: shown) { titles in
            let list = switch (titles.count, more) {
            case (1, _): titles[0]
            case (_, 0): "\(titles[0]) and \(titles[1])"
            default: "\(titles[0]), \(titles[1]), and \(more) more"
            }
            return compose("The \(list) \(noun)", titles)
        }
    }

    private func scheduleBentoFocusRestore(
        session: LayoutSession,
        display: DisplaySnapshot,
        afterRestore: (@MainActor () -> Void)? = nil,
        onPeersReturned: (@MainActor () -> Void)? = nil,
        reportsUnreturnedPeers: Bool = false,
        reportedPeers: Set<WindowID> = []
    ) {
        // Applications restore minimized windows asynchronously. Lay the
        // display out only once every peer is back, or the focused window
        // keeps a frame that overlaps the returning peers.
        // Only this desktop's layout may be restored; after a Space
        // switch the display shows another session. The returning peers
        // change the revision, so it cannot guard this wait.
        let sessionID = session.id
        let peers = session.excludedFocusWindowIDs
        cancelPendingFocusRestore(on: display.id)
        focusRestoreGeneration &+= 1
        let generation = focusRestoreGeneration
        let task = Task { @MainActor [clock, weak self] in
            defer {
                if let self, self.focusRestores[display.id]?.generation == generation {
                    self.focusRestores.removeValue(forKey: display.id)
                }
            }
            let deadline = clock.now.advanced(by: .milliseconds(1500))
            while let self, !self.isShutDown, !Task.isCancelled,
                  self.focusRestores[display.id]?.generation == generation {
                guard let current = self.sessionStore.session(for: display.id), current.mode == .bento,
                      current.id == sessionID else {
                    self.cancelPendingFocusRestore(on: display.id)
                    return
                }
                let windows = (try? self.observeVisibleWindows()) ?? []
                // A missing AX snapshot can be a peer still returning. Only
                // direct closure evidence releases its place in this wait.
                let closed = self.focusRestores[display.id]?.closedWindowIDs ?? []
                let back = peers.allSatisfy { id in
                    windows.contains { $0.id == id && $0.displayID == display.id && $0.isEligible }
                        || closed.contains(id)
                }
                if back || clock.now >= deadline {
                    guard var restored = self.sessionStore.session(for: display.id), restored.mode == .bento,
                          restored.id == sessionID else {
                        self.cancelPendingFocusRestore(on: display.id)
                        return
                    }
                    // A peer seen back on screen is no longer minimized, even
                    // if its restored notification has not arrived yet.
                    // Otherwise the layout that follows leaves it out.
                    let returned = peers.filter { id in
                        windows.contains { $0.id == id && $0.displayID == display.id && $0.isEligible }
                    }
                    self.confirmedMinimizedWindowIDs.subtract(returned)
                    // A peer still away at the deadline, minimized or unread,
                    // stays known so Repair can try it again.
                    let unreturned = peers.subtracting(returned).subtracting(closed)
                    self.recordUnreturnedFocusPeers(unreturned, returned: returned.union(closed), sessionID: sessionID)
                    if !back { Self.bentoLog.notice("focus-drop peer return wait timed out") }
                    if let onPeersReturned {
                        self.bentoStateBeforeFocus.removeValue(forKey: sessionID)
                        self.focusRestores.removeValue(forKey: display.id)
                        onPeersReturned()
                        return
                    }
                    // A sweep while the peers were minimized can drop them from
                    // the session's members. They are members again on return.
                    let members = restored.windowIDs.union(peers)
                    if let snapshot = self.bentoStateBeforeFocus.removeValue(forKey: restored.id) {
                        var previous = snapshot.layout
                        // A closed pane leaves permanently. An unread peer at
                        // the deadline keeps an anchor, just like a minimized
                        // peer, so its later return can rebuild this tree.
                        for id in snapshot.closedWindowIDs.union(closed) { previous.remove(id) }
                        let present = Set(windows.filter { $0.displayID == display.id && $0.isEligible }.map(\.id))
                        let unavailable = Set(previous.root?.windowIDs ?? []).subtracting(present)
                        let stillMinimized = peers.filter { id in windows.contains { $0.id == id && $0.isMinimized } }
                        var runtime = BentoRuntimeState(layout: previous, reinsertionAnchors: restored.bentoReinsertionAnchors)
                        let observation = BentoObservation(bounds: display.visibleFrame, windows: windows.filter {
                            $0.displayID == display.id && members.contains($0.id) && $0.isEligible
                        })
                        for id in unavailable.sorted() where runtime.layout.root?.contains(windowID: id) == true {
                            runtime = BentoPlanner().plan(state: runtime, observation: observation,
                                                          intent: .remove(id, minimized: true)).state
                        }
                        self.confirmedMinimizedWindowIDs.formUnion(stillMinimized)
                        restored.bentoState = runtime.layout
                        restored.bentoReinsertionAnchors = runtime.reinsertionAnchors
                    }
                    let displayWindows = windows.filter {
                        $0.displayID == display.id && members.contains($0.id) && $0.isEligible
                    }
                    // Commit the returned peers as members too, so a divider drag
                    // or Maximize right after the restore includes them.
                    restored.windowIDs.formUnion(displayWindows.map(\.id))
                    // Sweeps can observe arrivals while this wait owns the
                    // layout. Keep unplaced windows out of committed membership
                    // so the next pass measures them before their first write.
                    let represented = Set(restored.bentoState.root?.windowIDs ?? [])
                        .union(restored.bentoState.floatingWindowIDs)
                    let arrivals = Set(self.bentoEligible(windows.filter {
                        $0.displayID == display.id && $0.isEligible && !$0.isFloating
                    }).map(\.id)).subtracting(represented)
                    restored.windowIDs.subtract(arrivals)
                    let result = self.restoreBentoLayout(
                        session: restored, displayWindows: displayWindows, display: display,
                        suspendOnRejection: true, motion: .adaptiveChange
                    )
                    // Measure arrivals in the next actor turn, after Focus releases
                    // ownership. A stale transaction already schedules its own
                    // retry; this only starts it sooner.
                    if !arrivals.isEmpty, result == .committed || result == .stale {
                        self.pendingWindowEvents.recordTopologyChange()
                        self.schedulePendingWindowEvents(expeditesArrival: true)
                    }
                    // Report only a definite failure: a peer whose application does
                    // not answer and that is off screen. A slow application's peer
                    // that is still minimized is not reported; it stays recorded.
                    let unreported = reportsUnreturnedPeers && result == .committed
                        ? self.focusPeersAway(unreturned.subtracting(reportedPeers), sessionID: sessionID) : FocusPeersAway()
                    if let feedback = self.focusPeersNotRespondingFeedback(unreported) {
                        self.statusMessage = feedback.detail
                        self.presentActionResult(succeeded: false, feedback: feedback, displayID: display.id)
                    }
                    if let afterRestore {
                        self.focusRestores.removeValue(forKey: display.id)
                        afterRestore()
                    }
                    return
                }
                try? await clock.sleep(for: .milliseconds(50))
            }
        }
        focusRestores[display.id] = FocusRestore(
            task: task, session: session, generation: generation,
            closedWindowIDs: confirmedGoneWindowIDs.union(bentoStateBeforeFocus[sessionID]?.closedWindowIDs ?? [])
        )
    }

    /// Applies a focus plan that arrived from macOS rather than from a drag.
    ///
    /// Mirrors the focus-drop branch of `finishBentoDrag`: one placement and
    /// the peers it covers are minimized together so a rejected write rolls
    /// both back, and the covered peers are recorded so restoring one brings
    /// back the rest.
    private func applyExternalFocusDrop(
        plan: BentoDropPlan,
        action: WindowAction,
        windowID: WindowID,
        session: inout LayoutSession,
        sourceBaselineFrame: BTRect,
        displayWindows: [WindowSnapshot],
        display: DisplaySnapshot
    ) -> BentoProposalCommitResult {
        guard let placement = plan.placements.first else { return .rejected }
        let expectedRevision = session.revision
        guard recoveryDesktopIsCurrent(for: session),
              sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) else {
            Self.bentoLog.notice("discarded stale focus plan for revision \(expectedRevision, privacy: .public)")
            pendingWindowEvents.recordTopologyChange()
            if !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) {
                schedulePendingWindowEvents()
            }
            return .stale
        }
        let outcome = coordinator.applyFocusDrop(
            placement: placement,
            minimizing: plan.minimizedWindowIDs,
            sourceBaselineFrame: sourceBaselineFrame,
            validating: {
                self.recoveryDesktopIsCurrent(for: session)
                    && self.sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id)
            }
        )
        guard outcome.isApplied else {
            let stale = !recoveryDesktopIsCurrent(for: session)
                || !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id)
            if stale {
                pendingWindowEvents.recordTopologyChange()
                if !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) {
                    schedulePendingWindowEvents()
                }
            }
            if case let .degraded(reason) = outcome {
                suspendAutomaticBentoWrites(displayID: display.id, sessionID: session.id, error: reason)
                return .degraded
            }
            if !stale { statusMessage = outcome.failureReason }
            return stale ? .stale : .rejected
        }
        bentoFocusActions[session.id] = action
        session.excludedFocusWindowIDs.formUnion(plan.excludedWindowIDs)
        session.excludedFocusWindowIDs.remove(windowID)
        session.recordProposedFrames([placement.windowID: placement.frame])
        guard let committed = sessionStore.commit(session, replacing: expectedRevision) else {
            Self.bentoLog.error("CAS conflict after a focus plan on revision \(expectedRevision, privacy: .public)")
            pendingWindowEvents.recordTopologyChange()
            if !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) {
                schedulePendingWindowEvents()
            }
            return .stale
        }
        session = committed
        // A focus plan covers rather than tiles, so there are no sibling frames
        // to settle. Settling here would read the covered peers as drift.
        refreshDividerBoundaries()
        return .committed
    }

    /// Validates, applies, and only then commits a proposed Bento layout.
    /// Distinguishes a rejected platform write from a stale proposal so ambient
    /// conflicts can be re-reduced without needlessly suspending the display.
    /// The failure reason accompanies the result so callers surface the cause
    /// of the exact operation they attempted.
    @discardableResult
    private func commitBentoProposal(
        _ placements: [Placement],
        session: inout LayoutSession,
        display: DisplaySnapshot,
        recordHistory: Bool = false,
        surfaceFailure: Bool = true,
        revalidateBeforeEachWrite: Bool = false,
        motion: WindowMotionKind? = nil,
        sequence: WindowCoordinator.PlacementSequence = .init(),
        didCommitSettlement: @MainActor (LayoutSession) -> Void = { _ in },
        validating ownerIsCurrent: () -> Bool = { true }
    ) -> (result: BentoProposalCommitResult, failureReason: String?) {
        #if DEBUG
        arrivalTrace.decided(placements, mode: "Adaptive")
        #endif
        let expectedRevision = session.revision
        guard displayChangeAllowsLayout(on: display.id), ownerIsCurrent(), recoveryDesktopIsCurrent(for: session),
              sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) else {
            statusMessage = "The Adaptive layout changed before this update could finish. Try again."
            Self.bentoLog.notice("discarded stale proposal for revision \(expectedRevision, privacy: .public)")
            pendingWindowEvents.recordTopologyChange()
            if !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) {
                schedulePendingWindowEvents()
            }
            if surfaceFailure {
                presentActionResult(succeeded: false, error: statusMessage, displayID: display.id)
            }
            return (.stale, statusMessage)
        }
        guard bentoProposalIsContained(placements, in: display) else {
            statusMessage = "That layout would have placed a window outside the screen area."
            Self.bentoLog.error("rejected proposal: a pane fell outside the work area")
            if surfaceFailure {
                presentActionResult(succeeded: false, error: statusMessage, displayID: display.id)
            }
            return (.rejected, statusMessage)
        }
        let applyOutcome = coordinator.withWindowMotion(motion, sequence: sequence) {
            coordinator.applyPlacements(placements, recordHistory: recordHistory,
                revalidateBeforeEachWrite: revalidateBeforeEachWrite || applicationRecoveryGeneration != nil, validating: {
                    ownerIsCurrent() && self.recoveryDesktopIsCurrent(for: session)
                        && self.sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id)
                })
        }
        guard applyOutcome.isApplied else {
            if case .failed = applyOutcome,
               !recoveryDesktopIsCurrent(for: session)
                || !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) {
                pendingWindowEvents.recordTopologyChange()
                if !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) {
                    schedulePendingWindowEvents()
                }
                return (.stale, applyOutcome.failureReason)
            }
            statusMessage = applyOutcome.failureReason ?? "That layout could not be applied."
            Self.bentoLog.error("proposal rejected by the window system")
            if surfaceFailure {
                presentActionResult(succeeded: false, error: statusMessage, displayID: display.id)
            }
            if case .degraded = applyOutcome {
                return (.degraded, statusMessage)
            }
            return (.rejected, statusMessage)
        }
        // An app can refuse the first size. Correct its actual frame without
        // another capture or a second wait on the same user action.
        let correction = resolvedAfterMeasuredClamps(
            placements, session: &session, display: display, recordHistory: recordHistory, sequence: sequence,
            revalidateBeforeEachWrite: revalidateBeforeEachWrite, validating: ownerIsCurrent
        )
        if let reason = correction.degradedReason {
            // Losing a binding or failing a rollback ends the whole action.
            // A second replan cannot establish consent for a replacement.
            statusMessage = reason
            Self.bentoLog.error("measured-clamp correction could not finish safely")
            if surfaceFailure {
                presentActionResult(succeeded: false, error: statusMessage, displayID: display.id)
            }
            return (.degraded, statusMessage)
        }
        guard recoveryDesktopIsCurrent(for: session),
              sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) else {
            pendingWindowEvents.recordTopologyChange()
            if !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) {
                schedulePendingWindowEvents()
            }
            return (.stale, "The desktop changed during placement.")
        }
        let placements = correction.placements
        session.recordProposedFrames(
            Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
        )
        guard let committed = sessionStore.commit(session, replacing: expectedRevision) else {
            // Main-actor calls cannot normally race while the coordinator is
            // applying synchronously. If re-entrant platform work does mutate
            // the session, discard the stale value and reduce a fresh event.
            statusMessage = "The Adaptive layout changed while macOS was applying it. Try again."
            Self.bentoLog.error("CAS conflict after applying revision \(expectedRevision, privacy: .public)")
            pendingWindowEvents.recordTopologyChange()
            if !sessionStore.isCurrent(session.id, revision: expectedRevision, on: display.id) {
                schedulePendingWindowEvents()
            }
            if surfaceFailure {
                presentActionResult(succeeded: false, error: statusMessage, displayID: display.id)
            }
            return (.stale, statusMessage)
        }
        session = committed
        didCommitSettlement(committed)
        return (.committed, nil)
    }

    /// Recovery can spend time reading new minimums after its first Space check.
    private func recoveryDesktopIsCurrent(for session: LayoutSession) -> Bool {
        guard let generation = applicationRecoveryGeneration else { return true }
        let observation = system.refreshNativeDesktopObservation()
        return !isStabilizingSpace && generation == spaceStabilizationGeneration
            && observation?.allowsAutomaticLayout(on: session.displayID) != false
            && recoveryObservationMatches(observation, session: session)
    }

    private func recoveryObservationMatches(_ observation: NativeDesktopObservation?, session: LayoutSession) -> Bool {
        if let matched = applicationRecoveryFallbackMatches[session.id] { return matched && observation == nil }
        return observation?.currentSpace(on: session.displayID) == session.nativeSpaceID
    }

    /// A write reads each size back. When an application clamped a window
    /// larger than its pane, that minimum is now known: solve the same tree
    /// again and write once more in the same pass, so the correction lands
    /// with the placement instead of as a separate, later jump.
    private func resolvedAfterMeasuredClamps(
        _ placements: [Placement],
        session: inout LayoutSession,
        display: DisplaySnapshot,
        recordHistory: Bool, sequence: WindowCoordinator.PlacementSequence,
        revalidateBeforeEachWrite: Bool = false, validating ownerIsCurrent: () -> Bool = { true }
    ) -> (placements: [Placement], degradedReason: String?) {
        let ids = Set(placements.map(\.windowID))
        guard session.mode == .bento, placements.count > 1,
              Set(session.bentoState.root?.windowIDs ?? []) == ids,
              let measured = try? system.windowSnapshots(ids: ids), measured.count == ids.count
        else { return (placements, nil) }
        let requested = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
        let clamped = measured.contains { window in
            guard let frame = requested[window.id] else { return false }
            return window.frame.size.width > frame.size.width + 2 || window.frame.size.height > frame.size.height + 2
        }
        guard clamped,
              let solved = BentoConstraintSolver().solve(
                  state: session.bentoState, in: display.visibleFrame,
                  constraints: Dictionary(uniqueKeysWithValues: measured.map { ($0.id, $0.constraints) }))
        else { return (placements, nil) }
        let next = solved.placements(in: display.visibleFrame)
        let nextFrames = Dictionary(uniqueKeysWithValues: next.map { ($0.windowID, $0.frame) })
        guard nextFrames != requested, bentoProposalIsContained(next, in: display) else { return (placements, nil) }
        // The first write already recorded undo frames for the windows it
        // moved. A window only the correction moves gets its frame from
        // before the action; the others keep their single entry.
        let actionBaseline = coordinator.lastPlacementBaselineFrames
        // A cleanly rolled-back correction keeps the first placement.
        let outcome = coordinator.withWindowMotion(nil, sequence: sequence) {
            coordinator.applyPlacements(next, recordHistory: false,
                revalidateBeforeEachWrite: revalidateBeforeEachWrite || applicationRecoveryGeneration != nil, validating: {
                    ownerIsCurrent() && self.recoveryDesktopIsCurrent(for: session)
                        && self.sessionStore.isCurrent(session.id, revision: session.revision, on: display.id)
                })
        }
        switch outcome {
        case .applied:
            session.bentoState = solved
            if recordHistory {
                coordinator.recordHistory(actionBaseline.filter { id, baseline in
                    guard let first = requested[id], let corrected = nextFrames[id] else { return false }
                    return baseline.approximatelyEquals(first, tolerance: 0.01)
                        && !corrected.approximatelyEquals(first, tolerance: 0.01)
                })
            }
            return (next, nil)
        case let .degraded(reason):
            return (placements, reason)
        case let .failed(reason):
            return (placements, sequence.interrupted ? reason : nil)
        }
    }

    // MARK: - Application rules

    private struct SavedLayoutWindowLocation: Equatable {
        var display: DisplayID
        var spaces: Set<NativeSpaceID>?
    }
    private var savedLayoutWindowLocations: [WindowID: SavedLayoutWindowLocation]?

    /// Reuse reconciliation's snapshots and its native observation; compare each inventory once.
    private func recordObservedWindows(_ windows: [WindowSnapshot], observation: NativeDesktopObservation?) {
        if !confirmedOverhangs.isEmpty {
            confirmedOverhangs = confirmedOverhangs.filter { id, held in
                windows.contains { $0.id == id && $0.processIdentifier == held.pid
                    && $0.displayID == held.source && $0.frame == held.frame }
            }
        }
        let previousOwners = observedProcessIdentifiers
        var owners = [WindowID: Int32](minimumCapacity: windows.count)
        let eligibleCount = windows.count(where: \.isEligible)
        var next = [WindowID: SavedLayoutWindowLocation](minimumCapacity: eligibleCount)
        for window in windows {
            owners[window.id] = window.processIdentifier
            if window.isEligible {
                next[window.id] = SavedLayoutWindowLocation(
                    display: window.displayID, spaces: observation?.windowMembership[window.id])
            }
        }
        // Only a missing window needs a lookup in the stored layouts.
        // It can still belong to an inactive Space on a connected display.
        if previousOwners.keys.contains(where: { owners[$0] == nil }) {
            for id in sessionStore.bentoWindowIDsOnActiveDisplays where owners[id] == nil {
                owners[id] = previousOwners[id]
            }
        }
        observedProcessIdentifiers = owners
        if let previous = savedLayoutWindowLocations, previous != next { savedLayoutInventoryRevision &+= 1 }
        savedLayoutWindowLocations = next
        let inventoryChanged = observedRuleWindows != windows
        let restoreChanged = updateMenuWindowVisibility(windows, inventoryChanged: inventoryChanged)
        if inventoryChanged { observedRuleWindows = windows }
        // Moving an excluded window changes no pane. A restore can also
        // return to exactly the frame in the last inventory.
        if inventoryChanged || restoreChanged, !tabbedOverlays.isEmpty, !isStabilizingSpace,
           let front = protectedTabbedForeground, front != getpid() || menuProtectedProcess != nil {
            updateProtectedOcclusion(front: front)
        }
        endLaunchDiscoveries(satisfiedBy: windows)
    }

    /// Desktops where the last settled look found no visible window, also none
    /// that no layout takes: a floating, a fixed-size or an excluded one.
    @ObservationIgnored private(set) var emptyDesktops: Set<SavedLayoutDesktop> = []

    /// - Parameter windows: Every window of a complete, settled read.
    private func recordEmptyDesktops(_ windows: [WindowSnapshot], observation: NativeDesktopObservation?) {
        guard let observation else { return emptyDesktops.removeAll() }
        // A later save or restore then needs no visit to find these windows.
        if canRememberWorkspaceChanges { system.confirmClosedWindows() }
        let shown = observation.windowsOnCurrentSpaces(windows).filter { !$0.isMinimized }
        let minimized = Set(windows.lazy.filter(\.isMinimized).map(\.id))
        // A window can go to a desktop that is not on screen.
        let used = observation.windowMembership.reduce(into: Set<NativeSpaceID>()) {
            if !minimized.contains($1.key) { $0.formUnion($1.value) }
        }
        emptyDesktops = emptyDesktops.filter {
            observation.knownSpacesByDisplay[$0.displayID]?.contains($0.spaceID) == true && !used.contains($0.spaceID)
        }
        // An app that does not answer can have a window anywhere on screen.
        let isComplete = system.unreadVisibleApplicationBundles.isEmpty
            && system.unresponsiveApplicationRecoveryDeadlines.isEmpty
        for (display, space) in observation.currentSpaceByDisplay {
            let desktop = SavedLayoutDesktop(displayID: display, spaceID: space)
            if isComplete, !used.contains(space), !shown.contains(where: { $0.displayID == display }) {
                emptyDesktops.insert(desktop)
            } else {
                emptyDesktops.remove(desktop)
            }
        }
    }

    /// Snapshots already read by normal reconciliation. Settings never polls AX.
    private(set) var observedRuleWindows: [WindowSnapshot] = [] {
        didSet { refreshPaneApplicationWindowChoices() }
    }

    /// The name a person sees for the display of a window.
    func displayName(of window: WindowSnapshot) -> String {
        savedLayoutDisplayName(window.displayID, among: system.displays()) { savedLayoutScreenName($0) }
    }

    func matchingRuleWindows(for bundleIdentifier: String) -> [WindowSnapshot] {
        guard hasAccessibilityPermission else { return [] }
        return observedRuleWindows.filter { $0.bundleIdentifier == bundleIdentifier }
    }

    static func applicationIcon(for bundleIdentifier: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    func setRule(_ rule: ApplicationRule, for bundleIdentifier: String) {
        updateConfiguration { $0.applicationRules.set(rule, for: bundleIdentifier) }
        statusMessage = rule == .manageNormally
            ? "\(Self.ruleApplicationName(for: bundleIdentifier)) is managed normally again."
            : "\(Self.ruleApplicationName(for: bundleIdentifier)): \(rule.title)."
    }

    func clearRule(for bundleIdentifier: String) {
        updateConfiguration { $0.applicationRules.clear(bundleIdentifier) }
    }

    /// Keeps the rule either way. A rule that is off leaves the app managed normally.
    func setRuleEnabled(_ isEnabled: Bool, for bundleIdentifier: String) {
        guard let rule = configuration.applicationRules.configuredRule(for: bundleIdentifier) else { return }
        updateConfiguration { $0.applicationRules.setEnabled(isEnabled, for: bundleIdentifier) }
        statusMessage = isEnabled
            ? "\(Self.ruleApplicationName(for: bundleIdentifier)): \(rule.title)."
            : "\(Self.ruleApplicationName(for: bundleIdentifier)) is managed normally while its rule is off."
    }

    /// Moves a rule, with its participation and Enabled state, to another app, for example to repair a rule
    /// whose app is missing. Does nothing when the other app already has a rule.
    func moveRule(from bundleIdentifier: String, to replacement: String) {
        let rules = configuration.applicationRules
        guard let rule = rules.configuredRule(for: bundleIdentifier), !replacement.isEmpty,
              replacement == bundleIdentifier || rules.configuredRule(for: replacement) == nil else { return }
        let isEnabled = rules.isEnabled(for: bundleIdentifier)
        updateConfiguration {
            $0.applicationRules.clear(bundleIdentifier)
            $0.applicationRules.set(rule, for: replacement)
            $0.applicationRules.setEnabled(isEnabled, for: replacement)
        }
    }

    private static func ruleApplicationName(for bundleIdentifier: String) -> String {
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            .map { ApplicationCatalog.displayName(for: $0, metadata: nil) }
        return ApplicationRuleAppName.displayName(bundleIdentifier: bundleIdentifier, knownName: name)
    }

    static func applicationName(for bundleIdentifier: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return FileManager.default.displayName(atPath: url.path)
        }
        // An application that is not installed keeps its rule and its
        // identifier, so a rule set carried between Macs is not silently lost.
        return bundleIdentifier
    }

    /// The rule the user has set for the application owning this window.
    private func rule(for window: WindowSnapshot) -> ApplicationRule {
        configuration.applicationRules.rule(for: window.bundleIdentifier)
    }

    /// Windows Bento may lay out. Excluded applications keep their own size and
    /// position instead of becoming panes.
    /// In Bento, a window that cannot be resized or moved, such as
    /// Calculator, floats: a pane would ask it for a frame it refuses, and
    /// every placement would be rejected. Tabbed keeps such a window as a
    /// tab; its backdrop covers the rest of the pane.
    private func bentoEligible(_ windows: [WindowSnapshot]) -> [WindowSnapshot] {
        windows.filter {
            guard !confirmedMinimizedWindowIDs.contains($0.id), rule(for: $0).allowsBentoParticipation,
                  arrivingWindow?.isOnItsWay($0) != true else { return false }
            if sessionStore.session(for: $0.displayID)?.mode == .tabbed { return true }
            return $0.constraints.isResizable && $0.constraints.isMovable
        }
    }

    /// Bento panes are derived from the whole work area, so a pane that leaves
    /// it is a bad proposal. Stricter than the coordinator's reachability rule,
    /// which only asks whether a deliberately placed window is still grabbable.
    private func bentoProposalIsContained(_ placements: [Placement], in display: DisplaySnapshot) -> Bool {
        placements.allSatisfy { PlacementBounds.isContained($0.frame, in: display.visibleFrame) }
    }

    /// Re-applies the tree the session already holds, returning the windows to
    /// the last arrangement BetterTile considered valid.
    @discardableResult
    private func restoreBentoLayout(
        session: LayoutSession,
        displayWindows: [WindowSnapshot],
        display: DisplaySnapshot,
        suspendOnRejection: Bool = false,
        motion: WindowMotionKind? = nil
    ) -> BentoProposalCommitResult {
        guard !session.automaticWritesSuspended else { return .rejected }
        let placements = BentoLayoutEngine(state: session.bentoState)
            .placements(for: displayWindows, in: display)
        guard !placements.isEmpty else { return .rejected }
        var proposed = session
        let commitResult = commitBentoProposal(
            placements,
            session: &proposed,
            display: display,
            surfaceFailure: false,
            motion: motion
        )
        if commitResult.result.needsRepair || (suspendOnRejection && commitResult.result == .rejected) {
            suspendAutomaticBentoWrites(
                displayID: display.id,
                sessionID: session.id,
                error: commitResult.failureReason ?? "The previous layout could not be restored."
            )
        }
        refreshDividerBoundaries()
        return commitResult.result
    }

    /// Stop the damaged session without selecting it or replacing a newer layout.
    private func suspendAutomaticBentoWrites(
        displayID: DisplayID,
        sessionID: DesktopSessionID? = nil,
        error: String,
        surfaceFailure: Bool = true
    ) {
        guard let owner = sessionID ?? sessionStore.session(for: displayID)?.id else { return }
        Self.bentoLog.error("suspending automatic Bento placement after incomplete recovery")
        sessionStore.suspendAutomaticWrites(sessionID: owner, on: displayID)
        statusMessage = sessionStore.isActive(owner, on: displayID)
            ? error + repairLayoutRecoverySuffix
            : error + " Use Repair Layout on the other desktop to rebuild the layout."
        if surfaceFailure {
            presentActionResult(succeeded: false, error: statusMessage, displayID: displayID)
        }
    }

    private func scheduleBentoSettlement(
        displayID: DisplayID,
        changedWindowIDs: Set<WindowID>,
        requestedFrames: [WindowID: BTRect]? = nil,
        baselineFrames: [WindowID: BTRect]? = nil,
        isAuthoritative: Bool = false,
        workArea: BTRect? = nil,
        revalidateBeforeEachWrite: Bool = false,
        didCommitSettlement: @escaping @MainActor (LayoutSession) -> Void = { _ in },
        didDegradeSettlement: (@MainActor (String) -> Void)? = nil,
        validating ownerIsCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        guard let scheduledSession = sessionStore.session(for: displayID) else { return }
        // A clamp correction can change frames after the caller planned
        // them; the session records the frames finally written.
        let requestedFrames = requestedFrames.map { requested in
            requested.merging(scheduledSession.lastObservedFrames.filter { requested[$0.key] != nil }) { _, written in written }
        }
        let sessionID = scheduledSession.id
        let revision = scheduledSession.revision
        let recoveryGeneration = applicationRecoveryGeneration
        let recoveryFallbackMatches = applicationRecoveryFallbackMatches
        let nativeObservation = system.nativeDesktopObservation()
        let stabilizationGeneration = spaceStabilizationGeneration
        let scheduledWorkArea = system.workArea(for: displayID)
        let settlementIsCurrent = { @MainActor [weak self] in
            guard let self else { return false }
            let observation = self.system.refreshNativeDesktopObservation()
            return !Task.isCancelled && !self.isShutDown && self.hasAccessibilityPermission
                && !self.isStabilizingSpace && self.spaceStabilizationGeneration == stabilizationGeneration
                && self.sessionStore.session(for: displayID)?.id == sessionID
                && self.sessionStore.session(for: displayID)?.mode == .bento
                && self.sessionStore.session(for: displayID)?.automaticWritesSuspended == false
                && self.system.workArea(for: displayID) == scheduledWorkArea
                && (observation == nil) == (nativeObservation == nil)
                && observation?.allowsAutomaticLayout(on: displayID) != false
                && observation?.currentSpace(on: displayID) == nativeObservation?.currentSpace(on: displayID)
                && ownerIsCurrent()
        }
        let mutationGenerations = Dictionary(uniqueKeysWithValues: changedWindowIDs.map {
            ($0, coordinator.mutationGeneration(for: $0))
        })
        settlementTasks[displayID]?.cancel()
        let taskGeneration = (settlementTaskGenerations[displayID] ?? 0) &+ 1
        settlementTaskGenerations[displayID] = taskGeneration
        settlementTasks[displayID] = Task { @MainActor [clock, weak self] in
            guard let self else { return }
            defer {
                if self.settlementTaskGenerations[displayID] == taskGeneration {
                    self.settlementTasks.removeValue(forKey: displayID)
                    self.settlementTaskGenerations.removeValue(forKey: displayID)
                }
            }
            var previous: [WindowID: BTRect]?
            var latestWindows: [WindowSnapshot] = []
            let started = clock.now
            for _ in 0..<8 {
                try? await clock.sleep(for: .milliseconds(40))
                // Timed before the read, so a stall after it does not age the sample.
                let elapsed = clock.now - started
                guard settlementIsCurrent(),
                      self.sessionStore.isCurrent(sessionID, revision: revision, on: displayID),
                      let sampled = try? (self.system.cachedVisibleWindows(refreshing: scheduledSession.windowIDs)
                        ?? self.observeVisibleWindows())
                else { return }
                latestWindows = sampled
                #if DEBUG
                self.arrivalTrace.observe(sampled)
                #endif
                let frames = Dictionary(uniqueKeysWithValues: sampled.filter { changedWindowIDs.contains($0.id) }.map { ($0.id, $0.frame) })
                let hasResponded = baselineFrames == nil || frames.allSatisfy { id, frame in
                    guard let baseline = baselineFrames?[id] else { return false }
                    return requestedFrames?[id]?.approximatelyEquals(baseline, tolerance: 1) == true
                        || !frame.approximatelyEquals(baseline, tolerance: 1)
                }
                if let previous, frames.count == changedWindowIDs.count,
                   hasResponded,
                   frames.allSatisfy({ id, frame in previous[id]?.approximatelyEquals(frame, tolerance: 1) == true }),
                   !Self.awaitsClampConfirmation(
                       sampled, changed: changedWindowIDs, requested: requestedFrames, elapsed: elapsed
                   ) {
                    break
                }
                previous = frames
            }
            guard !Task.isCancelled else { return }
            self.coordinator.finishExpectedMutations(upTo: mutationGenerations)
            // Delayed recovery corrections keep the original desktop guard.
            let previousRecoveryGeneration = self.applicationRecoveryGeneration
            let previousFallbackMatches = self.applicationRecoveryFallbackMatches
            self.applicationRecoveryGeneration = recoveryGeneration
            self.applicationRecoveryFallbackMatches = recoveryFallbackMatches
            defer {
                self.applicationRecoveryGeneration = previousRecoveryGeneration
                self.applicationRecoveryFallbackMatches = previousFallbackMatches
            }
            self.correctBentoAfterSettlement(
                displayID: displayID,
                sessionID: sessionID,
                revision: revision,
                changedWindowIDs: changedWindowIDs,
                windows: latestWindows,
                requestedFrames: requestedFrames,
                baselineFrames: baselineFrames,
                isAuthoritative: isAuthoritative,
                workArea: workArea,
                revalidateBeforeEachWrite: revalidateBeforeEachWrite,
                didCommitSettlement: didCommitSettlement, didDegradeSettlement: didDegradeSettlement, validating: settlementIsCurrent
            )
        }
    }

    /// True while a changed window that settled larger than requested, and
    /// larger than its known minimum, can still be a pending clamp. The
    /// minimum-size learner confirms one only
    /// `WindowMinimumSizeLearner.clampConfirmationDelay` after the write, so
    /// settlement samples until then and the confirmed minimum reaches the
    /// correction below.
    nonisolated static func awaitsClampConfirmation(
        _ windows: [WindowSnapshot],
        changed: Set<WindowID>,
        requested: [WindowID: BTRect]?,
        elapsed: Duration
    ) -> Bool {
        guard let requested, elapsed < .seconds(WindowMinimumSizeLearner.clampConfirmationDelay) else { return false }
        return windows.contains { window in
            // A fixed-size window keeps its size; that is no pending clamp.
            guard changed.contains(window.id), window.constraints.isResizable,
                  let frame = requested[window.id] else { return false }
            let size = window.frame.size, minimum = window.constraints.minimumSize
            return (size.width > frame.size.width + 2 && minimum.width < size.width - 2)
                || (size.height > frame.size.height + 2 && minimum.height < size.height - 2)
        }
    }

    /// True when a window's constraints now require a larger minimum than
    /// they did in `earlier`.
    nonisolated static func gainedMinimumSize(_ windows: [WindowSnapshot], since earlier: [WindowSnapshot]) -> Bool {
        let before = Dictionary(earlier.map { ($0.id, $0.constraints.minimumSize) }, uniquingKeysWith: { first, _ in first })
        return windows.contains { window in
            guard let minimum = before[window.id] else { return false }
            return window.constraints.minimumSize.width > minimum.width + 0.5
                || window.constraints.minimumSize.height > minimum.height + 0.5
        }
    }

    private func correctBentoAfterSettlement(
        displayID: DisplayID,
        sessionID: DesktopSessionID,
        revision: UInt64,
        changedWindowIDs: Set<WindowID>,
        windows: [WindowSnapshot],
        requestedFrames: [WindowID: BTRect]?,
        baselineFrames: [WindowID: BTRect]?,
        isAuthoritative: Bool,
        workArea: BTRect?,
        revalidateBeforeEachWrite: Bool = false,
        didCommitSettlement: @escaping @MainActor (LayoutSession) -> Void = { _ in },
        didDegradeSettlement: (@MainActor (String) -> Void)? = nil,
        validating ownerIsCurrent: @escaping @MainActor () -> Bool
    ) {
        guard ownerIsCurrent(), sessionStore.isCurrent(sessionID, revision: revision, on: displayID),
              var session = sessionStore.session(for: displayID), session.mode == .bento,
              let display = system.display(id: displayID)
        else { return }
        #if DEBUG
        defer { if arrivalTrace.isEnabled { arrivalTrace.settled(windows.filter { changedWindowIDs.contains($0.id) }) } }
        #endif
        var settledWindows = windows
        var learnedMinimum = false
        if let requestedFrames {
            let actualFrames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
            for windowID in changedWindowIDs.sorted() {
                guard let requested = requestedFrames[windowID], let actual = actualFrames[windowID] else { continue }
                guard !actual.approximatelyEquals(requested, tolerance: 2) else { continue }
                Self.bentoLog.notice("window did not settle at its requested placement")
            }
        }
        if let requestedFrames, let baselineFrames {
            let actualFrames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
            for windowID in changedWindowIDs {
                guard let requested = requestedFrames[windowID],
                      let baseline = baselineFrames[windowID],
                      let actual = actualFrames[windowID]
                else { continue }
                learnedMinimum = system.observeApplicationEnforcedMinimum(
                    windowID: windowID,
                    requested: requested,
                    baseline: baseline,
                    actual: actual
                ) || learnedMinimum
            }
            if learnedMinimum, let refreshed = try? observeVisibleWindows() {
                settledWindows = refreshed
            }
        }
        // The write's readback may already have measured the minimum that
        // made a window settle larger than requested. That is the same
        // evidence; the layout must still be solved around it.
        if !learnedMinimum, let requestedFrames {
            learnedMinimum = windows.contains { window in
                guard changedWindowIDs.contains(window.id), let requested = requestedFrames[window.id] else { return false }
                let minimum = window.constraints.minimumSize
                return (window.frame.size.width > requested.size.width + 2 && minimum.width >= window.frame.size.width - 2)
                    || (window.frame.size.height > requested.size.height + 2 && minimum.height >= window.frame.size.height - 2)
            }
        }

        let nativeObservation = system.nativeDesktopObservation()
        let eligible = bentoEligible(settledWindows.filter { $0.isEligible && !$0.isFloating })
        let displayWindows = settledWindows.filter { session.windowIDs.contains($0.id) && $0.displayID == displayID }
        // A lone window owns a native divider edit, but an authoritative
        // transfer or reflow must still verify its requested frame.
        guard isAuthoritative || displayWindows.count > 1 else {
            refreshDividerBoundaries()
            return
        }
        let frames = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.frame) })
        let constraints = Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.constraints) })
        Self.bentoLog.debug("settlement branch: \(learnedMinimum ? "minimum-size resolve" : "layout fit", privacy: .public)")
        if learnedMinimum {
            if let solved = BentoConstraintSolver().solve(
                state: session.bentoState,
                in: display.visibleFrame,
                constraints: constraints
            ) {
                session.bentoState = solved
            } else {
                reconcileBentoSession(&session, windows: displayWindows, display: display,
                                      eligible: eligible, observation: nativeObservation)
            }
            let placements = BentoLayoutEngine(state: session.bentoState).placements(for: displayWindows, in: display)
            let commitResult = commitBentoProposal(
                placements,
                session: &session,
                display: display,
                surfaceFailure: false, revalidateBeforeEachWrite: revalidateBeforeEachWrite,
                didCommitSettlement: didCommitSettlement, validating: ownerIsCurrent
            )
            if commitResult.result.needsRepair {
                let reason = commitResult.failureReason ?? "Adaptive could not fit this window's minimum size."
                if let didDegradeSettlement { didDegradeSettlement(reason) }
                else { suspendAutomaticBentoWrites(displayID: displayID, sessionID: session.id, error: reason) }
            } else if commitResult.result == .rejected, isAuthoritative,
                      let didDegradeSettlement, ownerIsCurrent() {
                // Undoing this correction can restore an already-overlapping
                // transfer baseline. Only its current owners may be stopped.
                didDegradeSettlement(commitResult.failureReason ?? "Adaptive could not fit this window's minimum size.")
            } else if commitResult.result == .committed, isAuthoritative || workArea != nil {
                // Transfers own their correction even without a work-area change.
                // A synchronous clamp solve may have changed the final requests.
                let committedPlacements = placements.map {
                    Placement(windowID: $0.windowID, frame: session.lastObservedFrames[$0.windowID] ?? $0.frame)
                }
                scheduleAuthoritativePlacementSettlement(
                    displayID: displayID,
                    sessionID: sessionID,
                    workArea: workArea ?? display.visibleFrame,
                    placements: committedPlacements,
                    revalidateBeforeEachWrite: revalidateBeforeEachWrite,
                    didCommitSettlement: didCommitSettlement, didDegradeSettlement: didDegradeSettlement, validating: ownerIsCurrent
                )
            }
            refreshDividerBoundaries()
            return
        }
        // Repair and display reflows own their requested layout. Learn a real
        // minimum before retrying; a refused width will not improve on retry.
        // Never interpret a partially applied reflow as a native divider drag.
        if isAuthoritative, let requestedFrames {
            let placements = requestedFrames.map { Placement(windowID: $0.key, frame: $0.value) }
            let tiledFrames = frames.filter { !session.bentoState.floatingWindowIDs.contains($0.key) }
            if !BentoLayoutVerifier.overlappingWindowIDs(tiledFrames).isEmpty
                || placements.contains(where: { frames[$0.windowID]?.approximatelyEquals($0.frame, tolerance: 2) != true }) {
                scheduleAuthoritativePlacementSettlement(
                    displayID: displayID,
                    sessionID: sessionID,
                    workArea: workArea ?? display.visibleFrame,
                    placements: placements,
                    revalidateBeforeEachWrite: revalidateBeforeEachWrite,
                    didCommitSettlement: didCommitSettlement, didDegradeSettlement: didDegradeSettlement, validating: ownerIsCurrent
                )
            } else if let workArea {
                session.lastWorkArea = workArea
                session.recordProposedFrames(requestedFrames)
                if let committed = sessionStore.commit(session, replacing: revision) { didCommitSettlement(committed) }
            }
            refreshDividerBoundaries(windows: settledWindows)
            return
        }
        if let fitted = BentoLayoutFitter(tolerance: configuration.adjacencyTolerance).fit(
            state: session.bentoState,
            currentFrames: frames,
            changedWindowIDs: changedWindowIDs,
            in: display.visibleFrame,
            constraints: constraints
        ) {
            session.bentoState = fitted.state
            let placements = fitted.placements.filter { session.windowIDs.contains($0.windowID) }
            let commitResult = commitBentoProposal(
                placements,
                session: &session,
                display: display,
                surfaceFailure: false, revalidateBeforeEachWrite: revalidateBeforeEachWrite,
                didCommitSettlement: didCommitSettlement, validating: ownerIsCurrent
            )
            if commitResult.result.needsRepair {
                let reason = commitResult.failureReason ?? "Adaptive could not adopt the settled divider."
                if let didDegradeSettlement { didDegradeSettlement(reason) }
                else { suspendAutomaticBentoWrites(displayID: displayID, sessionID: session.id, error: reason) }
            }
        }
        refreshDividerBoundaries()
    }

    private func refreshActiveWindows(
        force: Bool,
        windows suppliedWindows: [WindowSnapshot]? = nil,
        revalidatesSuppliedWindows: Bool = false,
        desktopTransition: Bool = false,
        recoveryFrameResults: [WindowID: RecoveryFrameResult]? = nil,
        relayoutPaneGap: Bool = false
    ) {
        guard !isShutDown else { return }
        // A display override admits explicit work before the deadline. Past
        // it, end the hold first; its settlement runs this refresh's work.
        if isHoldingDisplayChange, settleOverdueDisplayChangeHold(cancellingSampler: true) { return }
        if isHoldingDisplayChange && displayChangeUserOverrides.isEmpty {
            recordDisplayChangeObservation(windows: suppliedWindows)
            return
        }
        let isPaneGapOnlyRefresh = relayoutPaneGap
        let relayoutPaneGap = relayoutPaneGap
            || (paneGapRelayoutPending && paneGapBeforeRelayout == nil && canRelayoutPaneGap)
        guard !isStabilizingSpace || desktopTransition else { return }
        guard activeBentoDrag == nil else {
            pendingWindowEvents.recordTopologyChange()
            return
        }
        guard hasAccessibilityPermission || refreshPermission(recoverWindows: false) else {
            activeDisplayID = system.displays().first(where: \.isMain)?.id
            return
        }
        let priorRecoveryGeneration = applicationRecoveryGeneration
        if applicationRecoveryGeneration == nil,
           !applicationRecoveryPendingWindows.isEmpty || !applicationRecoveryFrameEventPIDs.isEmpty
               || !system.unresponsiveApplicationRecoveryDeadlines.isEmpty {
            applicationRecoveryGeneration = spaceStabilizationGeneration
        }
        defer { applicationRecoveryGeneration = priorRecoveryGeneration }
        if let request = paneApplicationRequest, !paneApplicationOwnerIsCurrent(request) {
            cancelPaneApplicationRequest(id: request.id)
        }
        guard var observedWindows = suppliedWindows ?? (try? observeVisibleWindows(reconcilesRecovery: true)) else { return }
        // Classification can outlast a Space change whose notification is still queued, so a reused
        // inventory needs fresh native membership for every window. Without it, observe again.
        let revalidates = revalidatesSuppliedWindows && suppliedWindows != nil
        let nativeObservation = revalidates ? system.refreshNativeDesktopObservation() : system.nativeDesktopObservation()
        if revalidates, nativeObservation.map({ observation in
            observedWindows.contains { $0.isEligible && observation.windowMembership[$0.id]?.isEmpty != false }
        }) ?? true {
            guard let reobserved = try? observeVisibleWindows(reconcilesRecovery: true) else { return }
            observedWindows = reobserved
        }
        #if DEBUG
        arrivalTrace.observe(observedWindows)
        if arrivalTrace.isEnabled { for window in observedWindows {
            arrivalTrace.disposition("reconciliation_started", windowID: window.id, reason: "active_windows")
        } }
        #endif
        defer { scheduleUnresponsiveApplicationRecovery() }
        recordObservedWindows(observedWindows, observation: nativeObservation)
        recordEmptyDesktops(observedWindows, observation: nativeObservation)
        if nativeObservation == nil { discardSpacePanelOverlays() }
        let windows = nativeObservation?.windowsOnCurrentSpaces(observedWindows) ?? observedWindows
        let previousFallbackMatches = applicationRecoveryFallbackMatches
        defer { applicationRecoveryFallbackMatches = previousFallbackMatches }
        prepareApplicationRecoverySessions(windows: windows)
        // The event pass supplies its results to avoid re-entering classification.
        if !desktopTransition, recoveryFrameResults == nil,
           windows.contains(where: { applicationRecoveryFrameEventPIDs[$0.id] == $0.processIdentifier }) {
            pendingWindowEvents.recordTopologyChange()
            processPendingWindowEvents(windows: windows, forceRefresh: force)
            return
        }
        let unresolvedRecoveryWindows = windows.filter {
            recoveryFrameResults != nil
                && applicationRecoveryFrameEventPIDs[$0.id] == $0.processIdentifier
                && recoveryFrameResults?[$0.id]?.isHandled != true
        }
        let unmatchedRecoveryDisplays = sessionStore.sessions.values.filter {
            applicationRecoveryFallbackMatches[$0.id] == false
        }.map(\.displayID)
        let unresolvedRecoveryDisplays = Set(unresolvedRecoveryWindows.map(\.displayID)).union(unmatchedRecoveryDisplays)
        pendingWindowEvents.recordFrameChanges(Set(unresolvedRecoveryWindows.map(\.id)))
        // Destroyed-window identifiers are a batch consumed by exactly one
        // completed sweep that is not a desktop transition. Capturing here
        // means an early return above leaves them pending for the next
        // attempt, while identifiers belonging to manual-mode desktops or
        // sessions that were never initialised still expire at the end of
        // that sweep instead of accumulating forever.
        let consumedRecoveryWindows = applicationRecoveryPendingWindows.filter { id, pid in
            windows.contains { $0.id == id && $0.processIdentifier == pid }
        }
        let consumedDestroyedWindowIDs = confirmedGoneWindowIDs
        let consumedMinimizedWindowIDs = confirmedMinimizedWindowIDs
        #if DEBUG
        if arrivalTrace.isEnabled {
            for window in windows where !window.isEligible || window.isFloating {
                arrivalTrace.disposition("arrival_dropped", windowID: window.id, reason: "ineligible_or_floating")
            }
        }
        #endif
        let eligible = windows.filter { $0.isEligible && !$0.isFloating }
        let signature = windowSignature(eligible)
        let windowSetChanged = signature != lastVisibleSignature
        lastVisibleSignature = signature
        if force || windowSetChanged {
            NSLog("BetterTile: detected %d eligible visible window%@.", eligible.count, eligible.count == 1 ? "" : "s")
        }
        let focused = try? system.focusedWindow()
        let displays = system.displays()
        lastDisplayWorkAreaSignature = displayWorkAreaSignature(displays)
        if !isHoldingDisplayChange {
            settledDisplayFrames = Dictionary(displays.map { ($0.id, $0.frame) }) { first, _ in first }
        }
        let displayIDs = Set(displays.map(\.id))
        for id in automaticResultPills.keys.filter({ !displayIDs.contains($0) }) {
            automaticResultPills.removeValue(forKey: id)?.hide()
        }
        for id in tabbedOverlays.keys.filter({ !displayIDs.contains($0) }) {
            tabbedOverlays[id]?.hide()
            tabbedOverlays.removeValue(forKey: id)
            tabbedTasks.removeValue(forKey: id)?.cancel()
            tabbedTaskIDs.removeValue(forKey: id)
        }
        sessionStore.observeDisplays(displays)
        if !isHoldingDisplayChange { sessionStore.removeMissingDisplays(displayIDs, at: displayChangeTime) }
        if let nativeObservation, !isHoldingDisplayChange {
            sessionStore.removeMissingNativeSpaces(nativeObservation.knownSpacesByDisplay, at: displayChangeTime)
            nativeFullscreenDisplayIDs = Set(nativeObservation.currentSpaceByDisplay.compactMap {
                nativeObservation.fullscreenSpaceIDs.contains($0.value) ? $0.key : nil
            })
        } else {
            nativeFullscreenDisplayIDs.removeAll()
        }
        forgetEndedTabbedSessions(displayIDs: displayIDs)
        if let nativeObservation {
            savedLayoutApplier?.updateUndoDesktops(nativeObservation, displays: displays)
        }
        var resolvedActiveDisplay: DisplayID?
        var sweepCommitted = true
        var sweepNeedsRetry = false
        var deferredWindowIDs: Set<WindowID> = []
        let ambientReconciler = AmbientLayoutReconciler(
            paneGap: paneGapForLayout,
            adjacencyTolerance: configuration.adjacencyTolerance,
            singleWindowPlacement: configuration.singleWindowPlacement,
            newWindowSide: configuration.bentoNewWindowSide,
            balancesNewWindows: configuration.bentoBalancesNewWindows
        )

        for display in displays {
            // A gesture can delay classification past the last transfer
            // check. A launch must not adopt an unprocessed snap as the
            // source baseline. The event pass releases the expired transfer.
            let awaitsTransfer = pendingDisplayTransfers.values.contains { transfer in
                guard transfer.source == display.id else { return false }
                return clock.now < transfer.deadline
                    || !pendingWindowEvents.frameEventWindowIDs.isDisjoint(with: transferMembers(on: display.id))
            }
            if !displayChangeAllowsLayout(on: display.id) || awaitsTransfer {
                deferredWindowIDs.formUnion(transferMembers(on: display.id))
                continue
            }
            if isPaneGapOnlyRefresh {
                guard sessionStore.session(for: display.id)?.mode == .bento else { continue }
            }
            if savedLayoutApplier?.ownedDisplayID == display.id { continue }
            if !desktopTransition, savedLayoutApplier?.sourceDisplayIDs.contains(display.id) == true {
                // `didFinish` of the applier runs this check.
                deferredWindowIDs.formUnion(transferMembers(on: display.id))
                pendingWindowEvents.recordTopologyChange()
                continue
            }
            // A shared layout cannot admit arrivals over an unresolved native snap.
            if unresolvedRecoveryDisplays.contains(display.id),
               sessionStore.session(for: display.id)?.mode == .bento,
               sessionStore.session(for: display.id)?.automaticWritesSuspended == false {
                if let session = sessionStore.session(for: display.id) {
                    deferredWindowIDs.formUnion(session.windowIDs)
                    deferredWindowIDs.formUnion(session.bentoState.root?.windowIDs ?? [])
                    deferredWindowIDs.formUnion(session.bentoState.floatingWindowIDs)
                }
                continue
            }
            var displayWindows = bentoEligible(eligible.filter { $0.displayID == display.id })
            // A held drag carried this window from another desktop. The
            // destination layout neither places nor admits it before the drop
            // or release; the event pass after the gesture does.
            if let carried = dragSnap.carriedWindowID, displayWindows.contains(where: { $0.id == carried }),
               sessionStore.session(for: display.id).map({ Self.layoutHolds(carried, in: $0) }) != true {
                displayWindows.removeAll { $0.id == carried }
                pendingWindowEvents.recordTopologyChange()
            }
            let activation = sessionStore.activate(
                displayID: display.id,
                windowIDs: Set(displayWindows.map(\.id)),
                focusedWindowID: focused?.displayID == display.id ? focused?.id : nil,
                defaultMode: startingMode(on: display.id, observation: nativeObservation),
                reuseActiveWhenUnmatched: !desktopTransition,
                commitObservation: false,
                nativeSpaceID: nativeObservation?.currentSpace(on: display.id),
                displayIdentifier: display.persistentIdentifier,
                carryOver: configuration.keepsDesktopLayoutsAcrossDisplays
            )
            if desktopTransition, displayWindows.isEmpty, acceptsFirstArrival(activation.session),
               nativeObservation?.allowsAutomaticLayout(on: display.id) != false {
                watchForFirstArrival(on: display.id)
            }
            finishDesktopRestoration(activation.session)
            selectTabbedOverlay(for: activation.session)
            if focused?.displayID == display.id { resolvedActiveDisplay = display.id }
            #if DEBUG
            if arrivalTrace.isEnabled {
                let reason: String? = if activation.session.automaticWritesSuspended { "automatic_writes_suspended" }
                    else if focusRestoreSessionIDs.contains(activation.session.id) { "focus_restore" }
                    else if nativeObservation?.allowsAutomaticLayout(on: display.id) == false { "native_space_disallows_layout" }
                    else { nil }
                if let reason {
                    for window in displayWindows { arrivalTrace.disposition("arrival_deferred", windowID: window.id, reason: reason) }
                }
            }
            #endif
            if focusRestoreSessionIDs.contains(activation.session.id) {
                var waiting = activation.session
                let represented = Set(waiting.bentoState.root?.windowIDs ?? [])
                    .union(waiting.bentoState.floatingWindowIDs)
                    .union(focusRestores[display.id]?.session.excludedFocusWindowIDs ?? [])
                // Preserve known peers even while they are unread or minimized.
                // New arrivals remain unmeasured if Restore later goes stale.
                waiting.windowIDs = represented
                let committed = sessionStore.commit(
                    waiting,
                    replacing: activation.session.revision
                ) != nil
                sweepCommitted = sweepCommitted && committed
                sweepNeedsRetry = sweepNeedsRetry || !committed
                continue
            }
            if nativeObservation?.allowsAutomaticLayout(on: display.id) == false {
                hideTabbedOverlay(on: display.id)
                let committed = sessionStore.commit(
                    activation.session,
                    replacing: activation.session.revision
                ) != nil
                sweepCommitted = sweepCommitted && committed
                sweepNeedsRetry = sweepNeedsRetry || !committed
                continue
            }
            // A window that just appeared on a managed desktop is measured
            // before it is placed, so its first placement and every later
            // preview use its real minimum. Entering a mode or returning to a
            // desktop measures nothing: those windows are already visible.
            if activation.session.mode != .manual, !activation.wasCreated, !desktopTransition,
               !activation.session.automaticWritesSuspended {
                let known = activation.previousWindowIDs
                let arrivals = Set(displayWindows.filter { !reservesPaneApplicationWindow($0) }.map(\.id)).subtracting(known)
                if !arrivals.isEmpty {
                    #if DEBUG
                    if arrivalTrace.isEnabled { for id in arrivals {
                        arrivalTrace.disposition("arrival_probe_preflight_started", windowID: id, reason: "current_desktop")
                    } }
                    #endif
                    let originalFrames = displayWindows.filter { arrivals.contains($0.id) }
                        .map { Placement(windowID: $0.id, frame: $0.frame) }
                    if case let .degraded(reason) = coordinator.probeMinimumSizes(for: arrivals, validating: {
                        self.recoveryDesktopIsCurrent(for: activation.session)
                            && self.sessionStore.isCurrent(activation.session.id,
                                revision: activation.session.revision, on: display.id)
                    }) {
                        // A window can float without another write, so put
                        // it back now instead of relying on its placement.
                        Self.bentoLog.error("\(reason, privacy: .private)")
                        if !coordinator.applyPlacements(originalFrames, recordHistory: false, revalidateBeforeEachWrite: applicationRecoveryGeneration != nil, validating: {
                            self.recoveryDesktopIsCurrent(for: activation.session)
                                && self.sessionStore.isCurrent(activation.session.id,
                                    revision: activation.session.revision, on: display.id)
                        }).isApplied {
                            suspendAutomaticBentoWrites(displayID: display.id, sessionID: activation.session.id, error: reason)
                            sweepCommitted = false
                            continue
                        }
                    }
                    if let measured = try? system.windowSnapshots(ids: arrivals) {
                        let byID = Dictionary(measured.map { ($0.id, $0) }) { first, _ in first }
                        displayWindows = displayWindows.map { byID[$0.id] ?? $0 }
                    }
                }
            }
            if activation.session.mode == .tabbed {
                refreshTabbedSession(
                    activation.session, display: display, windows: displayWindows,
                    // An app can keep a closed window without a closed event.
                    closed: consumedDestroyedWindowIDs.union(system.closedWindowIDs),
                    away: consumedMinimizedWindowIDs
                        .union(windows.filter { $0.displayID != display.id || !$0.isEligible }.map(\.id))
                        .union(activation.session.tabbedState?.windowIDs.filter { id in
                            guard let memberships = nativeObservation?.windowMembership[id],
                                  let space = activation.session.nativeSpaceID else { return false }
                            return !memberships.isEmpty && memberships != [space]
                        } ?? []),
                    focused: focused?.id, force: force || desktopTransition
                )
                continue
            }
            hideTabbedOverlay(on: display.id)
            let reconcilesBentoPresence = activation.session.mode == .bento
                && !activation.session.automaticWritesSuspended
                && !activation.wasCreated
                && !desktopTransition
                && activation.session.isBentoInitialized
            #if DEBUG
            if arrivalTrace.isEnabled { for window in displayWindows {
                arrivalTrace.disposition("adaptive_plan_started", windowID: window.id, reason: "ambient_reconcile")
            } }
            #endif
            var arrivalSession = activation.session
            let desktop = nativeObservation?.currentSpace(on: display.id).map { SavedLayoutDesktop(displayID: display.id, spaceID: $0) }
            if let desktop, let returns = savedLayoutApplier?.lateReturns(to: desktop, among: displayWindows, observation: nativeObservation) {
                for (id, earlier) in returns { Self.recognize(id, from: earlier, in: &arrivalSession) }
            }
            let knownSpaceWindowIDs = self.knownSpaceWindowIDs(
                on: display.id, eligible: eligible, observation: nativeObservation)
            let transition = ambientReconciler.transition(
                session: arrivalSession,
                observation: AmbientLayoutObservation(
                    display: display,
                    windows: displayWindows,
                    wasCreated: activation.wasCreated,
                    previousWindowIDs: activation.previousWindowIDs,
                    isDesktopTransition: desktopTransition,
                    requestsRelayout: relayoutPaneGap,
                    confirmedGone: consumedDestroyedWindowIDs,
                    confirmedMinimized: consumedMinimizedWindowIDs,
                    hiddenApplicationWindowIDs: reconcilesBentoPresence ? system.hiddenApplicationWindowIDs : [],
                    knownSpaceWindowIDs: knownSpaceWindowIDs,
                    heldWindowIDs: heldWindowIDs(
                        among: knownSpaceWindowIDs, on: display.id, eligible: eligible, observation: nativeObservation),
                    onScreenWindowIDs: system.unreadOnScreenWindowIDs,
                    now: clock.now
                )
            )
            if reconcilesBentoPresence {
                logHeldAbsences(in: transition.session)
                recordOnScreenProtection(
                    in: transition.session,
                    observed: Set(displayWindows.map(\.id)),
                    knownSpaceWindowIDs: knownSpaceWindowIDs
                )
            }
            // A desktop-switch sweep keeps the stored tree. A window that
            // arrived with the switch, for example dragged here in Mission
            // Control, joins in a normal sweep once the switch settles. A
            // window that left while the user was away, or closed just before
            // the switch, gives its room back in normal sweeps too: they
            // corroborate its absence and then remove its pane.
            // A desktop with one window has no tree yet. A second window that
            // arrived while it was hidden needs the same normal sweep.
            if desktopTransition, activation.session.mode == .bento, !activation.session.isBentoInitialized,
               !activation.wasCreated, displayWindows.count > 1 { scheduleArrivalSweep(for: activation.session) }
            if desktopTransition, activation.session.mode == .bento, activation.session.isBentoInitialized {
                let layout = transition.session.bentoState
                let known = Set(layout.root?.windowIDs ?? []).union(layout.floatingWindowIDs)
                let observed = Set(displayWindows.map(\.id))
                if !observed.subtracting(known).isEmpty {
                    scheduleArrivalSweep(for: activation.session)
                }
                // A suspended session runs no reducer, and a held window keeps
                // its pane, so neither needs the follow-up.
                if !activation.session.automaticWritesSuspended,
                   !Set(layout.root?.windowIDs ?? []).subtracting(observed)
                       .subtracting(heldWindowIDs(among: knownSpaceWindowIDs, on: display.id,
                           eligible: eligible, observation: nativeObservation)).isEmpty {
                    scheduleAbsenceConfirmation(for: activation.session)
                }
            }

            switch transition {
            case let .placeSingleWindow(proposed, placement):
                var session = proposed
                let result = commitBentoProposal(
                    [placement],
                    session: &session,
                    display: display,
                    surfaceFailure: false,
                    motion: .adaptiveChange
                )
                sweepCommitted = sweepCommitted && result.result == .committed
                sweepNeedsRetry = sweepNeedsRetry || (result.result != .committed
                    && (result.result != .stale
                        || !sessionStore.isCurrent(session.id, revision: session.revision, on: display.id)))
                if result.result.needsRepair {
                    suspendAutomaticBentoWrites(
                        displayID: display.id,
                        sessionID: session.id,
                        error: result.failureReason ?? "The window could not follow the desktop update."
                    )
                }
            case let .applyLayout(proposed, placements, settleWorkArea):
                var session = proposed
                let result = commitBentoProposal(
                    placements,
                    session: &session,
                    display: display,
                    surfaceFailure: false,
                    motion: .adaptiveChange
                )
                let applied = result.result == .committed
                sweepCommitted = sweepCommitted && applied
                sweepNeedsRetry = sweepNeedsRetry || (result.result != .committed
                    && (result.result != .stale
                        || !sessionStore.isCurrent(session.id, revision: session.revision, on: display.id)))
                if result.result.needsRepair {
                    suspendAutomaticBentoWrites(
                        displayID: display.id,
                        sessionID: session.id,
                        error: result.failureReason ?? "Adaptive could not follow the desktop update."
                    )
                }
                if applied {
                    scheduleBentoSettlement(
                        displayID: display.id,
                        changedWindowIDs: Set(placements.map(\.windowID)),
                        requestedFrames: Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) }),
                        baselineFrames: Dictionary(uniqueKeysWithValues: displayWindows.map { ($0.id, $0.frame) }),
                        isAuthoritative: true,
                        workArea: settleWorkArea
                    )
                } else if settleWorkArea != nil, !result.result.needsRepair {
                    statusMessage = result.failureReason ?? "Some windows could not follow the updated screen area."
                    presentActionResult(succeeded: false, error: statusMessage, displayID: display.id)
                }
            case let .observe(session):
                #if DEBUG
                if arrivalTrace.isEnabled {
                    for id in session.bentoState.floatingWindowIDs {
                        arrivalTrace.disposition("arrival_dropped", windowID: id, reason: "adaptive_floating_policy")
                    }
                }
                #endif
                let committed = sessionStore.commit(session, replacing: session.revision) != nil
                sweepCommitted = sweepCommitted && committed
                sweepNeedsRetry = sweepNeedsRetry || !committed
            }
            if sweepCommitted, let desktop { savedLayoutApplier?.endLateReturns(to: desktop, of: Set(displayWindows.map(\.id))) }
            announceBentoOverflow(before: activation.session, on: display, windows: displayWindows)
        }
        if sweepCommitted {
            // A closure can precede the Space notification. After ownership
            // settles, release its now-inactive return evidence even when a
            // transition deliberately leaves the active tree for a later pass.
            for id in consumedDestroyedWindowIDs.sorted() { sessionStore.removeClosedTabbedWindow(id) }
            if !desktopTransition {
                for display in displays where tabbedTasks[display.id] == nil
                    && !unresolvedRecoveryDisplays.contains(display.id) {
                    guard let session = sessionStore.session(for: display.id), session.mode != .tabbed,
                          !focusRestoreSessionIDs.contains(session.id) else { continue }
                    completeApplicationRecoveryReconciliation(
                        windows: windows.filter { consumedRecoveryWindows[$0.id] == $0.processIdentifier },
                        session: session
                    )
                }
            }
            // A desktop-transition sweep deliberately does not reconcile its
            // stored tree. Retain destroyed and minimize evidence for the first
            // normal sweep, so the reducer still removes a closed pane at once
            // and captures a minimized pane's reinsertion anchor.
            if !desktopTransition {
                let consumed = consumedDestroyedWindowIDs.subtracting(deferredWindowIDs)
                confirmedGoneWindowIDs.subtract(consumed)
                let stillReportedVisible = Set(windows.filter(\.isEligible).map(\.id))
                confirmedMinimizedWindowIDs.subtract(
                    consumedMinimizedWindowIDs.subtracting(stillReportedVisible).subtracting(deferredWindowIDs)
                )
            }
        } else {
            pendingWindowEvents.recordTopologyChange()
            if sweepNeedsRetry { schedulePendingWindowEvents() }
        }
        activeDisplayID = resolvedActiveDisplay
            ?? activeDisplayID.flatMap { current in displays.contains(where: { $0.id == current }) ? current : nil }
            ?? displays.first(where: { !(sessionStore.session(for: $0.id)?.windowIDs.isEmpty ?? true) })?.id
            ?? displays.first(where: \.isMain)?.id
        if desktopTransition, windows.contains(where: { applicationRecoveryPendingWindows[$0.id] == $0.processIdentifier }) {
            pendingWindowEvents.recordTopologyChange()
            schedulePendingWindowEvents()
        }
        system.updateManagedWindowIDs(Set(eligible.map(\.id)).union(sessionStore.sessions.values.flatMap { $0.tabbedState?.windowIDs ?? [] }))
        refreshDividerBoundaries(windows: eligible)
        if relayoutPaneGap, sweepCommitted { completePendingPaneGapIfApplied() }
    }

    private func scheduleAuthoritativePlacementSettlement(
        displayID: DisplayID,
        sessionID: DesktopSessionID,
        workArea: BTRect,
        placements: [Placement],
        revalidateBeforeEachWrite: Bool = false,
        didCommitSettlement: @escaping @MainActor (LayoutSession) -> Void = { _ in },
        didDegradeSettlement: (@MainActor (String) -> Void)? = nil,
        validating ownerIsCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        guard let scheduledSession = sessionStore.session(for: displayID),
              scheduledSession.id == sessionID
        else { return }
        let revision = scheduledSession.revision
        let recoveryGeneration = applicationRecoveryGeneration
        let recoveryFallbackMatches = applicationRecoveryFallbackMatches
        let nativeObservation = system.nativeDesktopObservation()
        let stabilizationGeneration = spaceStabilizationGeneration
        settlementTasks[displayID]?.cancel()
        let taskGeneration = (settlementTaskGenerations[displayID] ?? 0) &+ 1
        settlementTaskGenerations[displayID] = taskGeneration
        let ownedGenerations = Dictionary(uniqueKeysWithValues: placements.map {
            ($0.windowID, coordinator.mutationGeneration(for: $0.windowID))
        })
        settlementTasks[displayID] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.settlementTaskGenerations[displayID] == taskGeneration {
                    self.settlementTasks.removeValue(forKey: displayID)
                    self.settlementTaskGenerations.removeValue(forKey: displayID)
                }
            }
            let settlementIsCurrent = { @MainActor in
                let observation = self.system.refreshNativeDesktopObservation()
                guard !Task.isCancelled, !self.isShutDown, self.hasAccessibilityPermission,
                      !self.isStabilizingSpace, self.spaceStabilizationGeneration == stabilizationGeneration,
                      self.sessionStore.isCurrent(sessionID, revision: revision, on: displayID),
                      let current = self.sessionStore.session(for: displayID), current.mode == .bento,
                      !current.automaticWritesSuspended,
                      self.system.displays().contains(where: { $0.id == displayID && $0.visibleFrame == workArea }),
                      (observation == nil) == (nativeObservation == nil),
                      observation?.allowsAutomaticLayout(on: displayID) != false,
                      observation?.currentSpace(on: displayID) == nativeObservation?.currentSpace(on: displayID),
                      ownerIsCurrent()
                else { return false }
                guard let recoveryGeneration else { return true }
                let previousRecoveryGeneration = self.applicationRecoveryGeneration
                let previousFallbackMatches = self.applicationRecoveryFallbackMatches
                self.applicationRecoveryGeneration = recoveryGeneration
                self.applicationRecoveryFallbackMatches = recoveryFallbackMatches
                defer {
                    self.applicationRecoveryGeneration = previousRecoveryGeneration
                    self.applicationRecoveryFallbackMatches = previousFallbackMatches
                }
                return self.recoveryDesktopIsCurrent(for: scheduledSession)
                    && self.sessionStore.isCurrent(sessionID, revision: revision, on: displayID)
            }
            let outcome = await self.coordinator.settleAuthoritativePlacements(placements, since: ownedGenerations,
                floatingWindowIDs: scheduledSession.bentoState.floatingWindowIDs,
                revalidateBeforeEachWrite: revalidateBeforeEachWrite || recoveryGeneration != nil, validating: settlementIsCurrent)
            let isDegraded = if case .degraded = outcome { true } else { false }
            guard isDegraded || settlementIsCurrent()
            else { return }

            switch outcome {
            case .applied:
                let frames = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
                if var current = self.sessionStore.session(for: displayID) {
                    current.lastWorkArea = workArea
                    current.recordProposedFrames(frames)
                    if let committed = self.sessionStore.commit(current, replacing: revision) { didCommitSettlement(committed) }
                }
            case let .degraded(reason):
                if let didDegradeSettlement { didDegradeSettlement(reason) }
                else { self.suspendAutomaticBentoWrites(displayID: displayID, sessionID: sessionID, error: reason) }
            case let .failed(reason):
                // A transfer still owns both desktops when bounded verification
                // fails, even if every retry call returned without an AX error.
                if let didDegradeSettlement {
                    didDegradeSettlement(reason)
                    self.refreshDividerBoundaries()
                    return
                }
                if let windows = try? self.observeVisibleWindows() {
                    let placementIDs = Set(placements.map(\.windowID))
                    let actualFrames = Dictionary(uniqueKeysWithValues: windows.compactMap { window in
                        placementIDs.contains(window.id) ? (window.id, window.frame) : nil
                    })
                    if var current = self.sessionStore.session(for: displayID) {
                        current.recordProposedFrames(actualFrames)
                        if let committed = self.sessionStore.commit(current, replacing: revision) { didCommitSettlement(committed) }
                    }
                }
                self.statusMessage = reason
                self.presentActionResult(
                    succeeded: false,
                    error: self.statusMessage,
                    displayID: displayID
                )
            }
            self.refreshDividerBoundaries()
        }
    }

    private func reconcileBentoSession(
        _ session: inout LayoutSession,
        windows: [WindowSnapshot],
        display: DisplaySnapshot,
        eligible: [WindowSnapshot],
        observation: NativeDesktopObservation?,
        confirmedGone: Set<WindowID> = [],
        minimized: Set<WindowID> = []
    ) {
        let knownSpaceWindowIDs = knownSpaceWindowIDs(
            on: display.id, eligible: eligible, observation: observation)
        let transition = BentoSessionReducer().reconcile(
            session: session,
            observation: BentoObservation(
                bounds: display.visibleFrame,
                windows: windows,
                focusedWindowID: session.focusedWindowID
            ),
            paneGap: session.paneGap(configured: paneGapForLayout),
            confirmedGone: confirmedGone,
            minimized: minimized.union(confirmedMinimizedWindowIDs),
            hiddenApplicationWindowIDs: system.hiddenApplicationWindowIDs,
            knownSpaceWindowIDs: knownSpaceWindowIDs,
            heldWindowIDs: heldWindowIDs(
                among: knownSpaceWindowIDs, on: display.id, eligible: eligible, observation: observation),
            onScreenWindowIDs: system.unreadOnScreenWindowIDs,
            now: clock.now,
            newWindowSide: configuration.bentoNewWindowSide,
            balancesNewWindows: configuration.bentoBalancesNewWindows
        )
        guard case let .update(updated, _, _) = transition else { return }
        session = updated
        logHeldAbsences(in: session)
    }

    /// Windows of a held application among windows that macOS still reports on
    /// this desktop, and windows of applications that the last sweep did not
    /// read. The inventory skips these applications, so their windows are
    /// absent by BetterTile's choice and keep their panes, even without native
    /// membership. Membership alone still uses the finite absence budget.
    /// Confirmed closure and minimization override the reducer's exemption.
    private func heldWindowIDs(
        among windowIDs: Set<WindowID>,
        on displayID: DisplayID,
        eligible: [WindowSnapshot],
        observation: NativeDesktopObservation?
    ) -> Set<WindowID> {
        let held = system.unresponsiveApplicationRecoveryDeadlines
        let knownHeld = windowIDs.filter { observedProcessIdentifiers[$0].map { held[$0] != nil } ?? false }
        return knownHeld.union(unreadApplicationWindowIDs(on: displayID, observation: observation))
            .subtracting(eligible.filter { $0.displayID != displayID }.map(\.id))
    }

    /// Windows that macOS reports as members of only the current desktop of
    /// `displayID`, less windows that the inventory places on another
    /// display. Ambient, command, recovery and settlement reconciliation and
    /// the watchdog's protection check use the same set.
    private func knownSpaceWindowIDs(
        on displayID: DisplayID,
        eligible: [WindowSnapshot],
        observation: NativeDesktopObservation?
    ) -> Set<WindowID> {
        (observation?.exclusiveWindowIDs(on: displayID) ?? [])
            .subtracting(eligible.filter { $0.displayID != displayID }.map(\.id))
    }

    /// Records which missing panes of `session` the reducer just kept only
    /// because of on-screen evidence. See `onScreenProtectedPanes`.
    private func recordOnScreenProtection(
        in session: LayoutSession,
        observed: Set<WindowID>,
        knownSpaceWindowIDs: Set<WindowID>
    ) {
        let protected = Set(session.bentoState.root?.windowIDs ?? [])
            .subtracting(observed)
            .intersection(BentoSessionReducer.onScreenProtectedWindowIDs(
                knownSpaceWindowIDs: knownSpaceWindowIDs,
                onScreenWindowIDs: system.unreadOnScreenWindowIDs
            ))
        onScreenProtectedPanes[session.id] = protected.isEmpty ? nil : protected
    }

    /// True when a missing pane of an active Adaptive session lost the
    /// protection that the last reducer pass used to keep it: the window is no
    /// longer on screen, or no longer a member of only this desktop. The
    /// reducer has not counted that pane as absent yet. The check uses the
    /// reducer's predicate with the watchdog's inventory and native
    /// observation. Suspended and Focus mode sessions, and held windows, keep
    /// their own rules.
    private func hasLostOnScreenProtection(
        windows: [WindowSnapshot],
        observation: NativeDesktopObservation?
    ) -> Bool {
        guard !onScreenProtectedPanes.isEmpty else { return false }
        let active = sessionStore.sessions.values
        let existing = Set(active.flatMap { sessionStore.allSessions(for: $0.displayID) }.map(\.id))
        onScreenProtectedPanes = onScreenProtectedPanes.filter { existing.contains($0.key) }
        let eligible = windows.filter { $0.isEligible && !$0.isFloating }
        return active.contains { session in
            guard session.mode == .bento, session.isBentoInitialized, !session.automaticWritesSuspended,
                  !focusRestoreSessionIDs.contains(session.id),
                  let protected = onScreenProtectedPanes[session.id] else { return false }
            let stillProtected = BentoSessionReducer.onScreenProtectedWindowIDs(
                knownSpaceWindowIDs: knownSpaceWindowIDs(
                    on: session.displayID, eligible: eligible, observation: observation),
                onScreenWindowIDs: system.unreadOnScreenWindowIDs
            )
            return !protected.subtracting(stillProtected)
                .intersection(session.bentoState.root?.windowIDs ?? [])
                .subtracting(heldWindowIDs(among: protected, on: session.displayID,
                    eligible: eligible, observation: observation))
                .isEmpty
        }
    }

    private func logHeldAbsences(in session: LayoutSession) {
        if !session.presence.pending.isEmpty {
            Self.bentoLog.debug("holding absent panes until closure is confirmed")
            scheduleAbsenceConfirmation(for: session)
        }
    }

    /// Do not arrange a desktop automatically just before Restore replaces its layout.
    /// This defers only the extra checks for arrivals and closures. Window events,
    /// pending writes and checks for other desktops still run as usual.
    private func deferSweepForRestore(_ session: LayoutSession) -> Bool {
        guard let space = session.nativeSpaceID,
              restoringDesktops.contains(.init(displayID: session.displayID, spaceID: space)) else { return false }
        needsSweepAfterRestore = true
        return true
    }

    /// Recheck what is visible after success, cancellation or interruption. Hidden
    /// desktops get the usual arrival and closure checks on their next visit.
    func resumeAdaptiveSweeps() {
        restoringDesktops.removeAll()
        guard needsSweepAfterRestore else { return }
        needsSweepAfterRestore = false
        scheduleArrivalSweep()
    }

    private func scheduleArrivalSweep(for session: LayoutSession? = nil) {
        if let session, deferSweepForRestore(session) { return }
        guard arrivalSweepTask == nil, !isShutDown else { return }
        arrivalSweepTask = Task { @MainActor [clock, weak self] in
            try? await clock.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.arrivalSweepTask = nil
            self.pendingWindowEvents.recordTopologyChange()
            self.schedulePendingWindowEvents()
        }
    }

    /// Some applications keep a closed document window alive off screen, so
    /// no destroyed event arrives and closure waited for the watchdog's
    /// sweeps. While a pane is missing, sweep again shortly so the required
    /// consecutive misses accumulate in under a second.
    private func scheduleAbsenceConfirmation(for session: LayoutSession) {
        guard !deferSweepForRestore(session), absenceConfirmationTask == nil, !isShutDown else { return }
        absenceConfirmationTask = Task { @MainActor [clock, weak self] in
            try? await clock.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.absenceConfirmationTask = nil
            self.pendingWindowEvents.recordTopologyChange()
            self.schedulePendingWindowEvents()
        }
    }

    private func displayWorkAreaSignature(_ displays: [DisplaySnapshot]) -> String {
        displays.sorted { $0.id < $1.id }.map { display in
            let frame = display.visibleFrame
            return "\(display.id.rawValue):\(frame.minX):\(frame.minY):\(frame.size.width):\(frame.size.height):\(display.scaleFactor)"
        }.joined(separator: "|")
    }

    /// Gestures keep measured minimums, so a drag preview stops where
    /// release stops. A minimum is not a permanent floor: every write reads
    /// the real size back, and any accepted smaller size, including the
    /// user's own edge resize, lowers it at once.
    /// Divider and linked-resize gestures do not name a display, so they
    /// cancel every pending Focus mode restore.
    func prepareWindowGesture() {
        invalidateMenuPanelFocusReplay()
        cancelPendingFocusRestore(on: nil)
        stopWindowVisuals()
    }

    private func stopWindowVisuals() {
        coordinator.motion.finish()
        focusHalo.cancel(atOnce: true)
        focusFrame.gestureBegan()
    }

    // MARK: Focus halo

    /// The one entry point for a BetterTile feature that focused a window,
    /// including the switcher and Dock. The caller has confirmed native
    /// focus on `windowID`. A repeat call for the same window is harmless.
    func showFocusHalo(on windowID: WindowID, reason: FocusHaloReason,
                       stillRequested: @escaping @MainActor () -> Bool = { true }) {
        focusHalo.showFocusHalo(on: windowID, reason: reason, stillRequested: stillRequested)
    }

    private func makeFocusHaloHookup() -> FocusHaloHookup {
        let presenter = focusHaloPresenterFactory()
        presenter.showsInScreenRecordings = configuration.showsOverlaysInScreenRecordings
        presenter.color = configuration.focusEffects.color
        springMotion?.halo = presenter as? FocusHaloController
        return FocusHaloHookup(mode: configuration.activeFocusHalo, presenter: presenter, environment: .init(
            now: { [clock] in clock.now },
            focusedWindow: { [weak self] in (try? self?.system.focusedWindow()) ?? nil },
            hasKeyboardFocus: { [weak self] window in
                self?.workspaceHasFocus(window.id, process: window.processIdentifier, reported: window) == true
            },
            snapshot: { [weak self] id in (try? self?.system.windowSnapshots(ids: [id]))?.first },
            isWindowGestureActive: { [weak self] in self?.isWindowGestureActive ?? false },
            windowNumber: { [weak self] window in
                (self?.system as? any TabbedWindowSystem)?.windowNumbers(for: [window])[window.id]
            },
            highlight: { [weak self] window, number, show in
                self?.springMotion?.highlight(window.id, number: number, owner: window.processIdentifier,
                                              afterLanding: show) ?? .stationary
            },
            cancelMovingHalo: { [weak self] in self?.springMotion?.cancelFocusHalo() },
            played: { [weak self] in self?.focusFrame.haloPlayed() }
        ))
    }

    // MARK: Focus border and dimming

    private func makeFocusFrameHookup() -> FocusFrameHookup {
        let presenter = focusFramePresenterFactory()
        presenter.showsInScreenRecordings = configuration.showsOverlaysInScreenRecordings
        presenter.effects = configuration.focusEffects
        springMotion?.focusEffects = presenter as? any GlideFocusEffects
        springMotion?.haloColor = configuration.focusEffects.color
        let hookup = FocusFrameHookup(presenter: presenter, environment: .init(
            focusedWindow: { [weak self] in
                // The end of a canceled drag refreshes the effects, also after access was removed.
                guard let self, self.hasAccessibilityPermission, !self.isShutDown else { return nil }
                return (try? self.system.focusedWindow()) ?? nil
            },
            hasKeyboardFocus: { [weak self] window in
                self?.workspaceHasFocus(window.id, process: window.processIdentifier, reported: window) == true
            },
            isWindowGestureActive: { [weak self] in self?.isWindowGestureActive ?? false },
            primaryButtonIsPressed: { [weak self] in self?.primaryButtonIsPressed() == true },
            isTransientPopup: { [weak self] in (self?.system as? any TabbedWindowSystem)?.isTransientPopup($0) == true },
            frontProcess: { [weak self] in (self?.system as? any TabbedWindowSystem)?.frontmostProcessIdentifier },
            hasNoFocusedWindow: { [weak self] in (self?.system as? any TabbedWindowSystem)?.applicationFocus(of: $0) == .noWindow },
            windowNumber: { [weak self] window in
                (self?.system as? any TabbedWindowSystem)?.windowNumbers(for: [window])[window.id]
            }
        ), clock: clock)
        hookup.dimsOnFocusChange = configuration.activeFocusHalo == .off
        return hookup
    }

    private func applyFocusEffects() {
        focusHalo.mode = configuration.activeFocusHalo
        focusHalo.presenter.color = configuration.focusEffects.color
        springMotion?.haloColor = configuration.focusEffects.color
        focusFrame.dimsOnFocusChange = configuration.activeFocusHalo == .off
        focusFrame.effects = configuration.focusEffects
        syncSharedGestureMonitoring()
    }

    private func refreshDividerBoundaries(windows suppliedWindows: [WindowSnapshot]? = nil) {
        // Activation and other refreshes cannot restore a stale handle
        // while the native edge owns the gesture.
        guard !linkedResize.isResizing else { return }
        let presentation = dividerPresentation(windows: suppliedWindows ?? ((try? observeVisibleWindows()) ?? []))
        dividerResize.refresh(
            boundaries: presentation.boundaries, obscuringFrames: presentation.obscuringFrames,
            managedWindowIDs: presentation.managedWindowIDs
        )
    }

    func dividerPresentation(windows: [WindowSnapshot]) -> (boundaries: [BoundaryDescriptor], obscuringFrames: [BTRect], managedWindowIDs: [DisplayID: Set<WindowID>]) {
        let displays = Dictionary(uniqueKeysWithValues: system.displays().map { ($0.id, $0) })
        var boundaries: [BoundaryDescriptor] = []
        var managedWindowIDs: [DisplayID: Set<WindowID>] = [:]
        var tabbedObscuringFrames: [BTRect] = []
        let chrome = allTabbedOverlays.reduce(into: Set<Int>()) { $0.formUnion($1.windowNumbers) }
        let order = sessionStore.containsActiveSession(where: { $0.mode == .tabbed })
            ? (system as? any TabbedWindowSystem)?.stackingOrder(for: windows, excluding: chrome) : nil
        var displaysWithVerifiedOrder: Set<DisplayID> = []
        for (displayID, session) in sessionStore.sessions {
            guard !nativeFullscreenDisplayIDs.contains(displayID) else { continue }
            guard let display = displays[displayID] else { continue }
            let contextWindows = windows.filter { session.windowIDs.contains($0.id) && $0.displayID == displayID }
            switch session.mode {
            case .manual where configuration.linkedResizeEnabled:
                let linkedBoundaries = LinkedResizeEngine(
                    tolerance: configuration.adjacencyTolerance
                ).boundaries(in: contextWindows, displayID: displayID)
                for boundary in linkedBoundaries {
                    managedWindowIDs[displayID, default: []].formUnion(boundary.beforeWindowIDs)
                    managedWindowIDs[displayID, default: []].formUnion(boundary.afterWindowIDs)
                }
                boundaries += linkedBoundaries
            case .tabbed:
                // Pane boundaries stay usable when an app clamps or displaces
                // its selected window. Inactive tabs are layout members too.
                let members = session.tabbedState?.windowIDs ?? []
                managedWindowIDs[displayID] = members
                boundaries += session.bentoState.boundaries(in: display.visibleFrame, displayID: displayID)
                if let state = session.tabbedState, let order {
                    let selected = Set(state.selectedWindowIDs)
                    let selectedIndices = order.indices.filter { order[$0].windowID.map(selected.contains) == true }
                    if selectedIndices.count == selected.count, let backmost = selectedIndices.max() {
                        displaysWithVerifiedOrder.insert(displayID)
                        tabbedObscuringFrames += order.prefix(backmost).filter {
                            $0.windowID.map { !members.contains($0) } ?? true
                        }.map(\.frame).filter { $0.intersection(display.visibleFrame) != nil }
                    }
                }
            case .bento:
                managedWindowIDs[displayID, default: []].formUnion(session.bentoState.root?.windowIDs ?? [])
                boundaries += BentoBoundaryResolver(tolerance: configuration.adjacencyTolerance).boundaries(
                    state: session.bentoState,
                    windows: contextWindows,
                    displayID: displayID,
                    bounds: display.visibleFrame
                )
            case .manual, .linked:
                break
            }
        }
        let frontmostPID = (system as? any TabbedWindowSystem)?.frontmostProcessIdentifier
            ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        return (boundaries, tabbedObscuringFrames + DividerHandleOcclusion.obscuringFrames(
            in: windows.filter {
                $0.processIdentifier == frontmostPID && !displaysWithVerifiedOrder.contains($0.displayID)
            },
            excluding: managedWindowIDs.values.reduce(into: Set<WindowID>()) { $0.formUnion($1) }
        ), managedWindowIDs)
    }

    private func windowSignature(_ windows: [WindowSnapshot]) -> String {
        windows.filter(\.isEligible).map { "\($0.displayID.rawValue):\($0.id.rawValue)" }.sorted().joined(separator: "|")
    }

    /// Records the outcome of a user action and shows its Result pill when
    /// the Result pills setting allows it. Internal so tests can present each kind.
    /// - Parameter feedback: A pill that already says what went wrong,
    ///   used instead of one read from `error`.
    /// - Parameter finishingSetup: The Save or Restore that worked completely.
    ///   It changes only how its notice ends.
    func presentActionResult(
        succeeded: Bool,
        error: String? = nil,
        successMessage: String? = nil,
        feedback: ResultPillFeedback? = nil,
        displayID: DisplayID?,
        finishingSetup: SetupProgress.Operation? = nil,
        setupIssue: SetupIssue? = nil
    ) {
        focusHalo.actionFinished(succeeded: succeeded)
        let feedback = feedback ?? (succeeded
            ? successMessage.map(ResultPillFeedback.success) ?? ResultPillFeedback.success()
            : ResultPillFeedback.failure(error))
        lastActionFeedback = feedback
        guard !silencesStepResults else { return }
        let workArea: BTRect?
        if let displayID {
            workArea = system.workArea(for: displayID)
        } else {
            let displays = system.displays()
            workArea = (displays.first(where: \.isMain) ?? displays.first)?.visibleFrame
        }
        // The display can be gone. The notice of a longer command has no time limit, so its result still ends it.
        guard let workArea else { resultPill?.hide(); return }
        // The check belongs to Save or Restore itself. Ordinary result messages,
        // including an optional explanation after the check, keep the user's setting.
        let completedSetup = succeeded && feedback.kind == .success ? finishingSetup : nil
        guard completedSetup != nil || setupIssue != nil || resultPillsShow(feedback.kind) else { resultPill?.hide(); return }
        let controller = resultPill ?? resultPillFactory()
        resultPill = controller
        controller.overlayAppearance = configuration.overlayAppearance
        controller.show(feedback, in: workArea, finishingSetup: completedSetup, setupIssue: setupIssue) { [weak self] in
            self?.resultPillsShow(.success) == true
        }
    }

    /// Says what a longer command does now. It is not a result, so nothing else changes.
    /// - Parameter setup: Only for Save and Restore. The other commands keep the plain notice.
    func presentProgress(_ title: String, detail: String, displayID: DisplayID, setup: SetupProgress? = nil) {
        guard setup != nil || resultPillsShow(.success), let display = system.display(id: displayID) else { return }
        let controller = resultPill ?? resultPillFactory()
        resultPill = controller
        controller.overlayAppearance = configuration.overlayAppearance
        controller.show(.progress(title, detail: detail, setup: setup), on: display)
    }

    func hideProgress() { resultPill?.hide() }

    func hideSetupProgress() {
        if resultPill?.isShowingSetup == true { resultPill?.hide() }
    }

    /// The one Result pills gate. Every pill passes here after the caller
    /// records `lastActionFeedback`, so Settings, Saved Layouts and Copy
    /// Diagnostics keep the outcome when the pill does not show. The gate
    /// never changes `statusMessage`; each caller owns it.
    private func resultPillsShow(_ kind: ResultPillFeedback.Kind) -> Bool {
        configuration.resultPills.shows(isProblem: kind != .success)
    }

    /// Hides each pill on screen whose kind the Result pills setting now
    /// suppresses, on every display. Pills the setting still allows stay.
    private func hideSuppressedResultPills() {
        for controller in [resultPill].compactMap({ $0 }) + Array(automaticResultPills.values) {
            guard !controller.isShowingSetup, let kind = controller.visibleKind, !resultPillsShow(kind) else { continue }
            controller.hide()
        }
    }

    private func startPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { @MainActor [clock, weak self] in
            for _ in 0..<120 {
                try? await clock.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                if self.refreshPermission() { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.isWaitingForAccessibilityPermission = false
            self.accessibilityCheckMessage = "Still waiting for access. Return to BetterTile or choose Check Again after enabling it."
        }
    }
}

private enum LayoutWheelPlanOutcome {
    case ready(LayoutWheelModelPlan)
    case unavailable(reason: String, displayID: DisplayID?)
}

private enum LayoutWheelModelPlan {
    case desktop(LayoutWheelCommand)
    case action(WindowActionPlan)
    case bento(BentoCommandProposal)
    case tabbed(TabbedSnapPlan, WindowAction, DisplayID)
    case tabCommand(WindowAction, DisplayID)
    case repairBento(displayID: DisplayID, focusedWindowID: WindowID)
}

private struct BentoDisplayTransferProposal {
    var source: LayoutSession
    var destination: LayoutSession
    var sourceDisplay: DisplaySnapshot
    var destinationDisplay: DisplaySnapshot
    var sourcePlacements: [Placement]
    var destinationPlacements: [Placement]
    var windows: [WindowSnapshot]
    var floats: Bool
    var floatingMessage: String?
}

private struct BentoCommandProposal {
    var sourceWindowID: WindowID
    var session: LayoutSession
    var plan: BentoDropPlan
    var display: DisplaySnapshot
    var windows: [WindowSnapshot]
    var displayWindows: [WindowSnapshot]
    var baselineFrames: [WindowID: BTRect]
}

/// The Tabbed arrangement a drag overlay showed, with the window snapshots it
/// was planned from. Release places exactly this.
private struct PreparedTabbedArrangement {
    var state: TabbedLayoutState
    var windows: [WindowSnapshot]
}

private struct ActiveBentoDrag {
    var session: BentoDragSession
    var layoutSession: LayoutSession
    var transaction: WindowFrameTransaction
    /// The tab group a dragged Tabbed tab was torn from.
    var tabbedOrigin: UUID?
    /// The Tabbed state before the drag, for Undo.
    var tabbedUndoBaseline: TabbedLayoutState?
    var tabbedSpaceID: NativeSpaceID?
    var tabbedRollbackFrames: [WindowID: BTRect]
    var tabbedWindows: [WindowSnapshot]
    /// A pending Tabbed re-application the gesture took over.
    var droppedTabbedReapply = false
    /// A window carried from another desktop that floats in the Tabbed
    /// state only for this drag.
    var provisionalSourceID: WindowID?
    /// The drag's start removed an older drop's provisional float. That
    /// window needs an arrival pass when the drag ends.
    var endsOlderProvisionalFloats = false
}

/// A carried window's provisional float in one stored Tabbed session.
private struct ProvisionalTabbedFloat: Hashable {
    let windowID: WindowID
    let sessionID: DesktopSessionID
    let displayID: DisplayID
}

private struct TabbedCommittedLayout: Equatable {
    var paneFrames: [UUID: BTRect]
    var selected: Set<WindowID>
}

private struct TabbedUndoStep {
    var state: TabbedLayoutState
    var floatingFrames: [WindowID: BTRect] = [:]
}

private enum PendingTabbedIntent {
    case ui(TabbedUIIntent)
    case snap(WindowID, WindowAction, NativeSpaceID?)
    case command(WindowAction, WindowID, NativeSpaceID?)
}

// MARK: - Experimental Tabbed sessions
extension BetterTileModel {
    /// AX can report the last managed window while Settings or an excluded
    /// application is in front. Check the actual owner when ordering windows.
    private var protectedTabbedForeground: Int32? {
        if settingsForeground.protectsSettings { return getpid() }
        guard let front = (system as? any TabbedWindowSystem)?.frontmostApplication else { return nil }
        // The menu defers focus until dismissal and keeps its own ordering rules.
        if front.processIdentifier == getpid() {
            if let frames = ownWindowFrames() { return frames.isEmpty ? menuProtectedProcess : front.processIdentifier }
            if let menuProtectedProcess { return menuProtectedProcess }
            return menuPanelIsShown() ? nil : front.processIdentifier
        }
        let rule = configuration.applicationRules.rule(for: front.bundleIdentifier)
        return rule.allowsBentoParticipation ? nil : front.processIdentifier
    }

    private func allowsAutomaticTabbedRaise() -> Bool { protectedTabbedForeground == nil }

    /// A restore can precede a readable frame. Neither a stale minimized
    /// snapshot nor a different window of that app settles the restore.
    private func observeMenuWindowVisibility(_ event: WindowSystemEvent) {
        var changed = false
        if let id = event.windowID {
            if event.kind == .restored {
                changed = menuRestoresAwaitingFrames.insert(id).inserted
            } else if event.kind == .minimized || event.kind == .destroyed {
                changed = menuRestoresAwaitingFrames.remove(id) != nil
            }
        }
        if event.kind == .created || event.kind == .focused || (event.kind == .restored && event.windowID == nil) {
            // A minimize can account for an already listed window. It cannot
            // account for another window that has not appeared in a scan.
            if menuWindowVisibility == .listed, let id = event.windowID,
               observedRuleWindows.contains(where: { $0.id == id && $0.processIdentifier == event.processIdentifier }) {
                return
            }
            changed = menuWindowVisibility.knownAbsent
            menuWindowVisibility = .unknown
        }
        if changed, !tabbedOverlays.isEmpty, !isStabilizingSpace, let front = protectedTabbedForeground {
            updateProtectedOcclusion(front: front)
        }
    }

    private func updateMenuWindowVisibility(_ windows: [WindowSnapshot], inventoryChanged: Bool) -> Bool {
        guard let pid = menuForeground?.processIdentifier else { return false }
        let pending = menuRestoresAwaitingFrames.count
        let previousVisibility = menuWindowVisibility
        // An app can unhide without activating. Recheck only when a fresh
        // inventory cannot distinguish that from an app that is still hidden.
        if !inventoryChanged {
            guard checkMenuVisibilityOnObservation, menuProtectedProcess == pid,
                  pending > 0 || previousVisibility == .unknown || previousVisibility == .applicationHidden
            else { return false }
        }
        checkMenuVisibilityOnObservation = false
        var listed = false
        for window in windows where window.processIdentifier == pid {
            listed = true
            if window.isHidden {
                menuRestoresAwaitingFrames.removeAll()
            } else if !window.isMinimized {
                menuRestoresAwaitingFrames.remove(window.id)
            }
        }
        if listed {
            menuWindowVisibility = .listed
        } else {
            // A hide and unhide cannot restore a minimized window. An
            // unrelated frame change must not erase that evidence.
            if previousVisibility == .listed {
                let minimized = observedRuleWindows.allSatisfy {
                    $0.processIdentifier != pid || $0.isMinimized || confirmedMinimizedWindowIDs.contains($0.id)
                }
                menuWindowVisibility = minimized ? .minimized : .unknown
            }
            if pending > 0 || menuWindowVisibility != .minimized {
                // A creation can precede its window ID. Check the owner.
                if menuProtectedProcess == pid, system.isKnownApplicationHidden(pid) {
                    menuRestoresAwaitingFrames.removeAll()
                    menuWindowVisibility = .applicationHidden
                } else if menuWindowVisibility == .applicationHidden {
                    menuWindowVisibility = .unknown
                }
            }
        }
        return pending != menuRestoresAwaitingFrames.count || previousVisibility != menuWindowVisibility
    }

    func ownWindowGeometryChanged() {
        guard !tabbedOverlays.isEmpty, !isStabilizingSpace,
              (system as? any TabbedWindowSystem)?.frontmostProcessIdentifier == getpid() else { return }
        updateProtectedOcclusion(front: getpid())
    }

    // Settings can open over an excluded app from the menu. Retain both
    // sets of frames, including when the last BetterTile window closes.
    private func protectedFrames(front: Int32, windows: [WindowSnapshot] = [],
                                 focused: WindowSnapshot? = nil) -> [BTRect]? {
        let own = front == getpid()
        let frames = own ? ownWindowFrames() : []
        guard var frames else { return nil }
        if let pid = own ? menuProtectedProcess : front {
            if !menuRestoresAwaitingFrames.isEmpty, pid == menuProtectedProcess { return nil }
            guard let foreign = foregroundFrames(for: pid, windows: windows, focused: focused) else {
                return pid == menuProtectedProcess && menuWindowVisibility.knownAbsent ? frames : nil
            }
            frames.append(contentsOf: foreign)
        }
        return frames
    }

    private func updateProtectedOcclusion(front: Int32) {
        let frames = protectedFrames(front: front)
        for (display, overlay) in tabbedOverlays {
            let fallback = settledDisplayFrames[display].map { [$0] } ?? []
            overlay.updateFloatingOcclusion(frames ?? fallback)
        }
    }

    /// Placement can supply just the participating windows. Include other
    /// windows of the foreground app from the last unfiltered inventory.
    /// Nil means no evidence. An empty array means all known windows are hidden.
    func foregroundFrames(for pid: Int32, windows: [WindowSnapshot], focused: WindowSnapshot?) -> [BTRect]? {
        var known = false
        var byID: [WindowID: BTRect] = [:]
        func include(_ window: WindowSnapshot) {
            guard window.processIdentifier == pid else { return }
            known = true
            byID[window.id] = window.isMinimized || window.isHidden ? nil : window.frame
        }
        observedRuleWindows.forEach { include($0) }
        windows.forEach { include($0) }
        if let focused { include(focused) }
        return known ? Array(byID.values) : nil
    }

    private func refreshTabbedSession(
        _ original: LayoutSession, display: DisplaySnapshot, windows: [WindowSnapshot],
        closed: Set<WindowID>, away: Set<WindowID>, focused: WindowID?, force: Bool
    ) {
        guard displayChangeAllowsLayout(on: display.id) else { return }
        guard tabbedTasks[display.id] == nil else {
            #if DEBUG
            if arrivalTrace.isEnabled { for window in windows {
                arrivalTrace.disposition("arrival_deferred", windowID: window.id, reason: "tabbed_reconciliation_in_progress")
            } }
            #endif
            tabbedNeedsRefresh.insert(display.id)
            return
        }
        // A requested arrival goes directly to its final pane before ordinary
        // reconciliation can run an intermediate placement of the old selections.
        if let request = paneApplicationRequest, request.displayID == display.id,
           automaticallyPlacePaneApplicationArrival(request, windows: windows) { return }
        #if DEBUG
        if arrivalTrace.isEnabled { for window in windows {
            arrivalTrace.disposition("tabbed_plan_started", windowID: window.id, reason: "reconcile_membership")
        } }
        #endif
        // Plan with the same minimums the placement uses.
        let windows = ignoringOversizedSeeds(windows, in: display.visibleFrame)
        var session = original
        let wasUninitialized = session.tabbedState == nil
        // An explicit mode change saves its baseline before the first sweep.
        let requestedEntry = !session.tabbedHasEntryBaseline && tabbedEntryBaselines[session.id] != nil
        let entersFromAdaptive = tabbedEntryBaselines[session.id]?.mode == .bento
        var state = session.tabbedState ?? TabbedLayoutState(
            preset: configuration.defaultTabbedPreset, presentation: configuration.tabbedStripPresentation,
            floatingWindowIDs: entersFromAdaptive ? session.bentoState.floatingWindowIDs : [],
            automaticallyFloating: entersFromAdaptive ? session.automaticallyFloatingWindowIDs : [])
        let entering = !session.tabbedHasEntryBaseline
        if entering {
            if tabbedEntryBaselines[session.id] == nil {
                // A desktop that starts in Tabbed has no prior managed mode.
                var baseline = original
                baseline.mode = .manual
                tabbedEntryBaselines[session.id] = baseline
            }
            session.tabbedHasEntryBaseline = true
            session.tabbedBaselineFrames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
            // Stored now, so a failed or deferred entry placement does not run
            // the entry again on every later sweep.
            if let committed = sessionStore.commit(session, replacing: session.revision) { session = committed }
        }
        let before = state
        reservePaneApplicationArrivals(in: &state, session: session, windows: windows)
        state.setPresentation(configuration.tabbedStripPresentation)
        if wasUninitialized {
            state.reconcile(windowIDs: windows.map(\.id), removed: closed, away: away, focused: focused)
        } else {
            let arrivals = state.reconcile(windowIDs: windows.map(\.id), removed: closed, away: away,
                                           fittingIn: display.visibleFrame, windows: windows, followed: session.followed)
            logTabbedAdoptions(arrivals, transition: entering ? "entry arrival" : "arrival",
                               before: before, windows: windows, bounds: display.visibleFrame)
        }
        // Both a fresh preset and a restored layout offer automatic floats
        // a pane. User-floated windows retain their floating status.
        if entering, !state.automaticallyFloatingWindowIDs.isEmpty {
            let returning = state
            let returned = state.returnAutomaticFloats(state.automaticallyFloatingWindowIDs,
                                                       fittingIn: display.visibleFrame, windows: windows,
                                                       selecting: true, keeping: focused ?? state.activeWindowID, followed: session.followed)
            logTabbedAdoptions(returned, transition: "entry return", before: returning,
                               windows: windows, bounds: display.visibleFrame)
        }
        if wasUninitialized, configuration.tabbedEntryPlacement == .onePerPane {
            let incomingSelection = focused.flatMap { state.windowIDs.contains($0) ? $0 : nil }
                ?? state.activeWindowID
            // A stable reading order ranks equal scores and orders overflow tabs.
            let remaining = windows.filter { state.windowIDs.contains($0.id) }.sorted {
                if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
                if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
                return $0.id < $1.id
            }
            state.applyPreset(configuration.defaultTabbedPreset, grouping: .distributeWindows)
            // Preset leaves need not follow reading order (Grid is column-first).
            // Fill panes by geometry, including empty panes, before placement.
            let paneFrames = state.frames(in: display.visibleFrame).sorted {
                if $0.value.minY != $1.value.minY { return $0.value.minY < $1.value.minY }
                return $0.value.minX < $1.value.minX
            }
            let panes = paneFrames.map(\.key)
            // Match windows to panes jointly by overlap, including overflow
            // choices. With fewer windows than panes, any pane can stay empty.
            let assignment = TabbedEntryAssignment.assign(windows: remaining, paneFrames: paneFrames.map(\.value))
            if !panes.isEmpty {
                // Each extra tab joins the pane it overlaps most.
                for (index, tabs) in assignment.panes.enumerated() {
                    for (position, id) in tabs.enumerated() { state.move(id, to: panes[index], at: position) }
                }
                for pane in state.panes {
                    if let first = pane.tabs.first { state.select(first) }
                }
            }
            // Distribution selects each pane's first tab. Entry must keep the
            // incoming focused member visible before fitting and placement.
            if let incomingSelection { state.select(incomingSelection) }
        }
        session.tabbedState = state
        session.windowIDs = state.windowIDs
        // A new window that fits no pane floats. Move it fully onto the work
        // area at its own size when it can be, and say why it is not a tab.
        let floated = wasUninitialized ? [] : state.floatingWindowIDs
            .subtracting(before.floatingWindowIDs).subtracting(before.windowIDs)
            .intersection(state.automaticallyFloatingWindowIDs)
        var restorationFrames: [WindowID: BTRect] = [:]
        for window in windows where floated.contains(window.id) {
            let bounds = display.visibleFrame
            guard window.frame.size.width <= bounds.size.width, window.frame.size.height <= bounds.size.height,
                  !PlacementBounds.isContained(window.frame, in: bounds) else { continue }
            restorationFrames[window.id] = window.frame.clamped(to: bounds)
        }
        let floatedNames = windows.filter { floated.contains($0.id) }.map(Self.displayName(of:))
        var floatedFeedback: ResultPillFeedback?
        if floatedNames.count == 1 {
            floatedFeedback = .failure(title: ResultPillLayout.title(naming: floatedNames[0]) { "\($0) is floating" },
                                       detail: "It doesn’t fit in any pane.")
        } else if floatedNames.count > 1 {
            // One pill names them all; long names shorten, not the sentence.
            let named = floatedNames.count > 3 ? Array(floatedNames.prefix(2)) : floatedNames
            floatedFeedback = .failure(
                title: "\(floatedNames.count) windows are floating",
                detail: ResultPillLayout.detail(naming: named) { titles in
                    switch (titles.count, floatedNames.count) {
                    case (2, 2): "\(titles[0]) and \(titles[1]) don’t fit in any pane."
                    case (2, _): "\(titles[0]), \(titles[1]), and \(floatedNames.count - 2) more don’t fit in any pane."
                    default: "\(titles[0]), \(titles[1]), and \(titles[2]) don’t fit in any pane."
                    }
                }
            )
        }
        // Removals include windows on other displays. Reconciliation above
        // already records actual membership changes; unrelated IDs must not
        // trigger placement and a queued sweep on each display forever.
        let selectionNeedsPlacement = tabbedCommittedLayouts[session.id].map {
            $0.selected != Set(state.selectedWindowIDs)
        } ?? false
        let changed = wasUninitialized || !before.layoutEquals(state) || selectionNeedsPlacement
            || session.lastWorkArea != display.visibleFrame
        if spacePanelCorrections.contains(session.id), changed {
            tabbedOverlays[display.id]?.hide()
        }
        if (changed || force || tabbedEntryBaselines[session.id] != nil), !session.automaticWritesSuspended {
            // A fresh preset has an active tab even when the user's focus
            // belongs to a retained float. Entry must not activate that tab.
            let keepsFloatingFocus = entering && focused.map(state.floatingWindowIDs.contains) == true
            let focus = keepsFloatingFocus ? nil
                : (wasUninitialized || before.activeWindowID != state.activeWindowID ? state.activeWindowID : nil)
            applyTabbedState(state, session: session, display: display, windows: windows,
                             focus: focus,
                             restorationFrames: restorationFrames,
                             arrivals: wasUninitialized ? [] : state.windowIDs.subtracting(before.windowIDs),
                             appliedFeedback: floatedFeedback, focusedBeforePlacement: focused,
                             allowingRaise: {
                                 guard let front = self.protectedTabbedForeground else { return true }
                                 // Entering Tabbed from Settings must leave Settings in front.
                                 return requestedEntry && front != getpid()
                             })
        } else {
            if let committed = sessionStore.commit(session, replacing: session.revision), !force {
                completeApplicationRecoveryReconciliation(windows: windows, session: committed)
            }
            showTabbed(session: session, display: display, windows: windows)
        }
    }

    /// Whether a window is a pane or floating member of the session's
    /// Adaptive or Tabbed layout.
    private static func layoutHolds(_ id: WindowID, in session: LayoutSession) -> Bool {
        if let tabbed = session.tabbedState, tabbed.windowIDs.contains(id) || tabbed.floatingWindowIDs.contains(id) {
            return true
        }
        return session.bentoState.root?.contains(windowID: id) == true || session.bentoState.floatingWindowIDs.contains(id)
    }

    private func activeTabApplication(on displayID: DisplayID) -> String? {
        guard let id = sessionStore.session(for: displayID)?.tabbedState?.activeWindowID else { return nil }
        return (try? system.windowSnapshots(ids: [id]))?.first?.bundleIdentifier
    }

    private func hideTabbedOverlay(on displayID: DisplayID) {
        tabbedOverlays[displayID]?.hide()
        if let session = sessionStore.session(for: displayID) { spacePanelCorrections.remove(session.id) }
    }

    private func showTabbed(session: LayoutSession, display: DisplaySnapshot, windows: [WindowSnapshot]) {
        if let request = paneApplicationRequest, request.displayID == display.id, !paneApplicationOwnerIsCurrent(request) {
            cancelPaneApplicationRequest(id: request.id)
        }
        guard presentsTabbedChrome, session.mode == .tabbed, let state = session.tabbedState, !isStabilizingSpace,
              tabbedEntryBaselines[session.id] == nil,
              !nativeFullscreenDisplayIDs.contains(display.id) else { return }
        let observation = system.nativeDesktopObservation()
        if let space = session.nativeSpaceID, let observation {
            guard sessionStore.session(for: display.id)?.id == session.id,
                  observation.currentSpace(on: display.id) == space,
                  observation.allowsAutomaticLayout(on: display.id) else { return }
        }
        selectTabbedOverlay(for: session)
        let overlay = tabbedOverlays[display.id] ?? tabbedOverlayFactory()
        if session.nativeSpaceID != nil, observation != nil {
            overlay.keepsPanelsOnSpace = true
            spacePanelOverlays[session.id] = overlay
        }
        overlay.acceptsTabDrags = !isTabbedBusy(on: display.id)
        overlay.dividerIsDragging = { [weak self] in self?.dividerResize.isDragging == true }
        overlay.overlayAppearance = configuration.overlayAppearance
        overlay.popupSurface = PaneApplicationPicker.popupSurface
        overlay.showsOverlaysInScreenRecordings = configuration.showsOverlaysInScreenRecordings
        let sessionID = session.id
        overlay.onChooserVisibilityChange = { [weak self] in self?.syncSharedGestureMonitoring() }
        // The focus border must stay below the bar's tabs.
        overlay.onBarReveal = { [weak self] in self?.focusFrame.restack() }
        overlay.onAddApplication = { [weak self, weak overlay] paneID, view, rect in
            guard let self, let overlay, self.sessionStore.session(for: display.id)?.id == sessionID else { return }
            guard self.spacePanelOwnerIsCurrent(session, overlay: overlay) else { return }
            self.invalidateMenuPanelFocusReplay()
            if self.isTabbedBusy(on: display.id) {
                // App selection is independent of tab dragging. Keep one click
                // until the current placement releases the display.
                self.paneApplicationPickerTask?.cancel()
                let clock = self.paneApplicationClock
                let front = self.applicationRequestFrontmost(), keys = self.applicationRequestKeyboard.keyDownCount()
                self.paneApplicationPickerTask = Task { @MainActor [weak self, weak overlay] in
                    guard let self, let overlay else { return }
                    let deadline = self.paneApplicationUptime() + self.paneApplicationTimeout
                    while self.isTabbedBusy(on: display.id) {
                        guard !Task.isCancelled, self.paneApplicationUptime() < deadline,
                              self.spacePanelOwnerIsCurrent(session, overlay: overlay) else { return }
                        try? await clock.sleep(for: .milliseconds(10))
                    }
                    guard !Task.isCancelled, self.spacePanelOwnerIsCurrent(session, overlay: overlay),
                          self.sessionStore.session(for: display.id)?.id == sessionID else { return }
                    self.paneApplicationPickerTask = nil
                    // The picker takes the keyboard, so it must not open over typing or in another app. The
                    // placement itself can bring the app of the active tab to the front.
                    guard self.applicationRequestKeyboard.keyDownCount() == keys else { return }
                    let shown = self.applicationRequestFrontmost()
                    guard shown == front || shown == self.activeTabApplication(on: display.id) else { return }
                    overlay.showPaneApplicationPicker(paneID)
                }
                return
            }
            guard let request = self.beginPaneApplicationPicker(paneID: paneID, on: display.id) else { return }
            overlay.holdApplicationPicker(paneID, enabled: true)
            let picker = self.paneApplicationPopoverFactory(request, self.configuration.overlayAppearance)
            picker.onDismiss = { [weak self] in self?.dismissPaneApplicationPicker(requestID: request.id) }
            self.paneApplicationPopover = picker
            picker.show(relativeTo: rect, of: view, paneFrame: overlay.paneFrameInAppKit(paneID))
        }
        overlay.onPaneRequestAction = { [weak self] requestID, action in
            guard let self, let request = self.paneApplicationRequest, request.id == requestID,
                  request.displayID == display.id, request.sessionID == sessionID else { return }
            self.invalidateMenuPanelFocusReplay()
            self.handlePaneRequestAction(action, requestID: request.id)
        }
        overlay.onDismissApplicationPicker = { [weak self, weak overlay] in
            guard let self, let overlay, self.tabbedOverlays[display.id] === overlay,
                  let request = self.paneApplicationRequest,
                  request.displayID == display.id, request.sessionID == sessionID else { return }
            self.cancelPaneApplicationRequest(id: request.id)
        }
        overlay.onIntent = { [weak self, weak overlay] intent in
            guard let self, self.sessionStore.session(for: display.id)?.id == sessionID else {
                overlay?.completeDrop()
                return
            }
            guard let overlay, self.spacePanelOwnerIsCurrent(session, overlay: overlay) else {
                overlay?.completeDrop()
                return
            }
            // Tab-strip intents go to `handleTabbed` directly; they are user choices like `performTabbed`.
            self.invalidateMenuPanelFocusReplay()
            self.handleTabbed(intent, on: display.id)
            if !self.isTabbedBusy(on: display.id), self.tabbedQueuedIntents[display.id] == nil {
                self.tabbedOverlays[display.id]?.completeDrop()
            }
        }
        let focused = try? system.focusedWindow()
        let obscuring = focused.flatMap { window in
            window.displayID == display.id && !state.windowIDs.contains(window.id) ? window.frame : nil
        }
        let anchors = repairTabbedOrder(state: state, windows: windows, bounds: display.visibleFrame, displayID: display.id)
        var obscuringFrames = obscuring.map { [$0] } ?? []
        // Only unanchored strips use these frames. They can float even
        // when the stack is unreadable and no repair can be scheduled.
        if let front = protectedTabbedForeground {
            obscuringFrames = protectedFrames(front: front, windows: windows, focused: focused) ?? [display.visibleFrame]
        }
        let numbered = Set(state.selectedWindowIDs).union(anchors ?? [])
        let windowNumbers = (system as? any TabbedWindowSystem)?.windowNumbers(
            for: windows.filter { numbered.contains($0.id) }
        ) ?? [:]
        let latest = system.refreshNativeDesktopObservation()
        guard sessionStore.session(for: display.id)?.id == session.id,
              latest?.currentSpace(on: display.id) == observation?.currentSpace(on: display.id),
              latest?.allowsAutomaticLayout(on: display.id) != false else {
            overlay.prepareForSpaceChange()
            return
        }
        overlay.refresh(state: state, bounds: display.visibleFrame, windows: windows,
                        obscuringFrames: obscuringFrames,
                        canUndo: !(tabbedUndo[session.id]?.isEmpty ?? true),
                        selectedWindowNumbers: windowNumbers,
                        // A window without a validated number falls back to the backmost selected tab.
                        curtainAnchorWindowNumber: anchors?.lazy.compactMap { windowNumbers[$0] }.first)
        tabbedOverlays[display.id] = overlay
        prepareApplicationPicker()
        spacePanelCorrections.remove(session.id)
        // A kept curtain over an unverified order is checked again shortly.
        if overlay.needsCurtainVerification, tabbedCurtainRecheckTask == nil {
            let clock = tabbedClock
            tabbedCurtainRecheckTask = Task { @MainActor [weak self] in
                try? await clock.sleep(for: .milliseconds(80))
                guard let self, !Task.isCancelled else { return }
                self.tabbedCurtainRecheckTask = nil
                // Without a window inventory the order cannot be verified;
                // the curtain gives way instead of waiting for one.
                if !self.repairTabbedStacking() {
                    self.allTabbedOverlays.forEach { $0.releaseUnverifiedCurtain() }
                }
            }
        }
    }

    /// Frame rollback belongs to the coordinator. Entry also rolls back the
    /// mode and content reserve, so unchanged title bars never get tab strips.
    @discardableResult
    private func rejectTabbedEntry(on displayID: DisplayID, outcome: WindowMutationOutcome,
                                   selected: [WindowID], windows: [WindowSnapshot]) -> Bool {
        guard let current = sessionStore.session(for: displayID),
              let baseline = tabbedEntryBaselines.removeValue(forKey: current.id) else { return false }
        sessionStore.update(displayID) {
            $0.mode = baseline.mode
            $0.tabbedState = baseline.tabbedState
            $0.bentoState = baseline.bentoState
            $0.windowIDs = baseline.windowIDs
            $0.tabbedHasEntryBaseline = baseline.tabbedHasEntryBaseline
            $0.tabbedBaselineFrames = baseline.tabbedBaselineFrames
            $0.automaticWritesSuspended = baseline.automaticWritesSuspended
            if case .degraded = outcome { $0.suspendAutomaticWrites(observing: windows) }
        }
        let ids = (current.tabbedState?.windowIDs ?? []).union(current.tabbedState?.floatingWindowIDs ?? [])
            .union(selected)
        for id in ids { tabbedSteppedWindows.removeValue(forKey: id) }
        tabbedOverlays[displayID]?.hide()
        tabbedOverlays.removeValue(forKey: displayID)
        let needsRefresh = tabbedNeedsRefresh.remove(displayID) != nil
        tabbedNeedsReapply.remove(displayID)
        tabbedQueuedIntents.removeValue(forKey: displayID)
        let reason: String
        if case .degraded = outcome {
            reason = "The previous arrangement could not be fully restored. Choose a layout to continue."
        } else if let unresponsive = selected.first(where: system.isApplicationUnresponsive(for:)) {
            reason = unavailableTabbedWindowReason(unresponsive, windows: windows)
        } else {
            reason = outcome.failureReason ?? "The layout could not be applied."
        }
        statusMessage = reason
        presentActionResult(succeeded: false,
                            feedback: .failure(title: "Couldn’t enter Tabbed", detail: reason), displayID: displayID)
        refreshDividerBoundaries()
        if needsRefresh { refreshActiveWindows(force: false) }
        schedulePendingWindowEvents()
        return true
    }

    private func unavailableTabbedWindowReason(_ id: WindowID, windows: [WindowSnapshot]) -> String {
        let window = windows.first { $0.id == id } ?? (try? system.windowSnapshots(ids: [id]))?.first
        if let bundleIdentifier = window?.bundleIdentifier {
            let name = Self.applicationName(for: bundleIdentifier)
            if name != bundleIdentifier { return "\(name) is not responding." }
        }
        return "An application is not responding."
    }

    private static let tabbedSnapFailure = "That snap cannot fit every pane within its minimum size and the 12-pane limit."
    private static let tabbedParticipationChanged = "This window no longer participates in Tabbed. Float the window to use this action."
    private static let tabbedSpaceSwitchPending = "Desktop changed. Try again when the Space switch finishes."

    /// A Space switch can replace the session that owns a Tabbed window, so
    /// Tabbed actions wait for it to settle. Other modes act immediately.
    private func waitsForSpaceStabilization(_ window: WindowSnapshot) -> Bool {
        isStabilizingSpace
            && (sessionStore.session(for: window.displayID)?.mode == .tabbed || isTabbedMember(window.id))
    }

    private func tabbedSnapUnavailableReason(_ action: WindowAction) -> String {
        switch action {
        case .maximize: "Choose Single Pane in Layout Gallery to maximize the Tabbed layout."
        case .restore: "Use Tabbed Undo to restore the previous pane arrangement."
        default: "Tabbed supports fixed half, third, two-thirds, quarter, and sixth snaps. Float the window to use this action."
        }
    }

    /// - Parameter displayID: The Tabbed display, when a dragged window's
    ///   center may already be on another display.
    private func usesTabbedSnap(window: WindowSnapshot, on displayID: DisplayID? = nil) -> Bool {
        guard !window.isFloating, rule(for: window).allowsBentoParticipation,
              let session = sessionStore.session(for: displayID ?? window.displayID), session.mode == .tabbed,
              let state = session.tabbedState else { return false }
        return state.windowIDs.contains(window.id) || state.floatingWindowIDs.contains(window.id)
    }

    /// - Parameter draggedWindowID: A dragged window that belongs to this
    ///   display's layout even if its center crossed to another display.
    private func tabbedSnapContext(windowID: WindowID, displayID: DisplayID, draggedWindowID: WindowID? = nil)
        -> (session: LayoutSession, state: TabbedLayoutState, display: DisplaySnapshot, windows: [WindowSnapshot])? {
        guard !isShutDown, !isStabilizingSpace, hasAccessibilityPermission,
              !tabbedExiting.contains(displayID), !nativeFullscreenDisplayIDs.contains(displayID),
              let session = sessionStore.session(for: displayID), session.mode == .tabbed,
              let state = session.tabbedState,
              let display = system.display(id: displayID),
              let allWindows = try? observeVisibleWindows() else { return nil }
        let observation = system.refreshNativeDesktopObservation()
        guard observation?.allowsAutomaticLayout(on: displayID) != false else { return nil }
        if let space = session.nativeSpaceID,
           observation?.currentSpace(on: displayID) != space { return nil }
        let windows = bentoEligible((observation?.windowsOnCurrentSpaces(allWindows) ?? allWindows)
            .filter { ($0.displayID == displayID || $0.id == draggedWindowID) && $0.isEligible && !$0.isFloating })
        guard let source = windows.first(where: { $0.id == windowID }),
              usesTabbedSnap(window: source, on: displayID) else { return nil }
        return (session, state, display, windows)
    }

    private static let tabCommandsUnavailable = "Tab commands work on Tabbed desktops."

    private func performTabbedCommand(_ action: WindowAction, windowID: WindowID?, displayID: DisplayID,
                                      expectedSpaceID: NativeSpaceID? = nil, fromQueue: Bool = false) {
        guard activeMode(for: displayID) == .tabbed else {
            presentLayoutWheelUnavailable(Self.tabCommandsUnavailable, displayID: displayID)
            return
        }
        guard !isShutDown, !isStabilizingSpace, hasAccessibilityPermission,
              !tabbedExiting.contains(displayID), !nativeFullscreenDisplayIDs.contains(displayID),
              let session = sessionStore.session(for: displayID), session.mode == .tabbed,
              let state = session.tabbedState,
              expectedSpaceID == nil || session.nativeSpaceID == expectedSpaceID else { return }
        let observation = system.refreshNativeDesktopObservation()
        guard observation?.allowsAutomaticLayout(on: displayID) != false else { return }
        if let space = session.nativeSpaceID,
           observation?.currentSpace(on: displayID) != space { return }
        guard let windowID else { return }
        guard let sampled = try? system.windowSnapshots(ids: [windowID]),
              let source = (observation?.windowsOnCurrentSpaces(sampled) ?? sampled).first,
              source.displayID == displayID, source.isEligible, !source.isFloating,
              rule(for: source).allowsBentoParticipation,
              state.paneID(containing: windowID) != nil else {
            presentLayoutWheelUnavailable("Focus a tab to use tab commands.", displayID: displayID)
            return
        }
        if isTabbedBusy(on: displayID) {
            tabbedQueuedIntents[displayID, default: []].append(.command(action, windowID, session.nativeSpaceID))
            tabbedOverlays[displayID]?.yieldPressSelection()
            return
        }
        guard let pane = state.pane(containing: windowID), let selected = pane.selected,
              let index = pane.tabs.firstIndex(of: selected) else { return }
        statusMessage = nil
        let intent: TabbedUIIntent
        switch action {
        case .nextTab, .previousTab:
            guard pane.tabs.count > 1 else { return }
            let offset = action == .nextTab ? 1 : -1
            intent = .select(pane.tabs[(index + offset + pane.tabs.count) % pane.tabs.count])
        case .moveTabLeft, .moveTabRight:
            let destination = index + (action == .moveTabRight ? 1 : -1)
            guard pane.tabs.indices.contains(destination) else { return }
            intent = .move(selected, pane: pane.id, index: destination)
        case .moveTabToNextPane, .moveTabToPreviousPane:
            let panes = state.panes
            guard panes.count > 1, let paneIndex = panes.firstIndex(where: { $0.id == pane.id }) else { return }
            let offset = action == .moveTabToNextPane ? 1 : -1
            let destination = panes[(paneIndex + offset + panes.count) % panes.count]
            intent = .move(selected, pane: destination.id, index: nil)
        default: return
        }
        if case let .select(id) = intent {
            guard let sampled = try? system.windowSnapshots(ids: [id]),
                  let target = (observation?.windowsOnCurrentSpaces(sampled) ?? sampled).first,
                  target.displayID == displayID, target.isEligible, !target.isFloating,
                  rule(for: target).allowsBentoParticipation else {
                presentLayoutWheelUnavailable("That window is no longer available.", displayID: displayID)
                return
            }
            focusHalo.actionFocuses(id)
        }
        handleTabbed(intent, on: displayID, fromQueue: fromQueue)
    }

    private func performTabbedSnap(_ action: WindowAction, windowID: WindowID, displayID: DisplayID,
                                   expectedSpaceID: NativeSpaceID? = nil) {
        guard let context = tabbedSnapContext(windowID: windowID, displayID: displayID) else {
            presentLayoutWheelUnavailable("The captured Tabbed window or desktop is no longer available.", displayID: displayID)
            return
        }
        guard BentoDropPlanner.partitionActions.contains(action) else {
            presentLayoutWheelUnavailable(tabbedSnapUnavailableReason(action), displayID: displayID)
            return
        }
        if isTabbedBusy(on: displayID) {
            tabbedQueuedIntents[displayID, default: []].append(.snap(windowID, action, expectedSpaceID))
            tabbedOverlays[displayID]?.yieldPressSelection()
            return
        }
        applyTabbedState(context.state, session: context.session, display: context.display,
            windows: context.windows, focus: windowID, rememberUndo: true, snapAction: action, expectedSpaceID: expectedSpaceID)
    }

    /// The arrangement a Tabbed state takes on a display. Any placement
    /// starts from the sizes the user set, so a pane that grew for a tab that
    /// has since moved, closed, or floated returns to them. A tab that needs
    /// more room grows its pane again from there.
    private func fittedTabbedState(_ state: TabbedLayoutState, in bounds: BTRect,
                                   windows: [WindowSnapshot], focus: WindowID?) throws -> TabbedLayoutState {
        var base = state
        if configuration.tabbedRestoresPaneSizes,
           let preferred = state.withPreferredPaneSizes(),
           (try? preferred.fittingMinimumWidths(in: bounds, windows: windows)) != nil {
            base = preferred
        }
        do {
            let fitted = try base.fittingMinimumWidths(in: bounds, windows: windows)
            _ = try fitted.placements(in: bounds, windows: windows)
            return fitted
        } catch TabbedLayoutError.panesTooSmall {
            // Name the window that does not fit and what is in its way.
            if let focus, let failure = tabbedFitFailure(showing: focus, in: base, windows: windows, bounds: bounds) {
                throw failure
            }
            throw TabbedLayoutError.panesTooSmall
        }
    }

    private func applyTabbedState(
        _ state: TabbedLayoutState, session original: LayoutSession, display: DisplaySnapshot,
        windows: [WindowSnapshot], focus: WindowID?, rememberUndo: Bool = false, consumeUndo: Bool = false,
        selectionOnly: Bool = false, earlyRaise: TabbedEarlyRaise? = nil, rollbackFrames: [WindowID: BTRect]? = nil,
        snapAction: WindowAction? = nil, snapScope: TabbedSnapScope = .pane, preparedDrop: PreparedTabbedArrangement? = nil,
        gestureBaseline: TabbedLayoutState? = nil, floatingUndoFrame: BTRect? = nil,
        floatingUndoSourceID: WindowID? = nil, gestureSourceID: WindowID? = nil,
        provisionalSourceID: WindowID? = nil,
        expectedSpaceID: NativeSpaceID? = nil, restorationFrames: [WindowID: BTRect] = [:],
        arrivals: Set<WindowID> = [], appliedFeedback: ResultPillFeedback? = nil, rejection: String? = nil,
        reportsFailure: Bool = true, focusedBeforePlacement: WindowID? = nil,
        startsImmediately: Bool = false, tabVisit: WorkspaceVisitCheck.TabSelection? = nil,
        allowingRaise: @escaping @MainActor () -> Bool = { true },
        validating additionalValidation: @escaping @MainActor () -> Bool = { true }
    ) {
        let windows = ignoringOversizedSeeds(windows, in: display.visibleFrame)
        guard displayChangeAllowsLayout(on: display.id) else { return }
        guard tabbedTasks[display.id] == nil else {
            #if DEBUG
            if arrivalTrace.isEnabled { for window in windows {
                arrivalTrace.disposition("arrival_deferred", windowID: window.id, reason: "tabbed_placement_in_progress")
            } }
            #endif
            tabbedNeedsReapply.insert(display.id)
            return
        }
        guard sessionStore.isCurrent(original.id, revision: original.revision, on: display.id) else { return }
        let revalidateRecoveryWrites = applicationRecoveryGeneration != nil
        let nativeObservation = system.refreshNativeDesktopObservation()
        let expectedSpace = expectedSpaceID ?? (nativeObservation == nil ? nil : original.nativeSpaceID)
            ?? (snapAction == nil ? nil : nativeObservation?.currentSpace(on: display.id))
        let displayChangeToken = displayChangeHold.token
        // The same desktop, even if its work area changed after planning.
        let isSameDesktopAnyWorkArea = { @MainActor [weak self] in
            guard let self, !self.isShutDown, !self.isStabilizingSpace, self.hasAccessibilityPermission,
                  self.displayChangeHold.token == displayChangeToken, self.displayChangeAllowsLayout(on: display.id),
                  !self.nativeFullscreenDisplayIDs.contains(display.id), !self.tabbedExiting.contains(display.id),
                  self.activeMode(for: display.id) == .tabbed, additionalValidation() else { return false }
            let observation = self.system.refreshNativeDesktopObservation()
            guard (observation != nil) == (nativeObservation != nil),
                  observation?.allowsAutomaticLayout(on: display.id) != false else { return false }
            if let space = expectedSpace, observation?.currentSpace(on: display.id) != space { return false }
            if snapAction != nil, windows.contains(where: {
                (state.windowIDs.contains($0.id) || $0.id == (gestureSourceID ?? focus)) && !self.rule(for: $0).allowsBentoParticipation
            }) { return false }
            return self.sessionStore.session(for: display.id)?.id == original.id
        }
        let isSameDesktop = { @MainActor [weak self] in
            isSameDesktopAnyWorkArea()
                && self?.system.workArea(for: display.id) == display.visibleFrame
        }
        let isCurrent = { @MainActor [weak self] in
            isSameDesktop() && self?.sessionStore.isCurrent(original.id, revision: original.revision, on: display.id) == true
        }
        guard isCurrent() else { return }
        // Exact snaps must restore the actual checkpoint on both axes;
        // one held length can be a minimum rather than a resize step.
        func rollbackSteppedWindowIDs() -> Set<WindowID> {
            snapAction == nil ? Set(self.tabbedSteppedWindows.keys) : []
        }
        let previous = gestureBaseline ?? sessionStore.session(for: display.id)?.tabbedState
        // A drop that did not land restores the membership from before the
        // drag. A window a drag carried here from another desktop was a
        // floating member only for that drag: it leaves the layout, and the
        // next event pass admits it as any arrival. Undo of a drop that
        // landed keeps the gesture baseline, which floats it.
        func restoreGestureMembership() -> LayoutSession {
            guard var baseline = gestureBaseline, isCurrent() else { return original }
            let discards = provisionalSourceID.map {
                baseline.floatingWindowIDs.contains($0) && !baseline.windowIDs.contains($0)
            } ?? false
            if discards, let provisionalSourceID { baseline.forgetFloating(provisionalSourceID) }
            var restored = original
            restored.tabbedState = baseline
            restored.windowIDs = baseline.windowIDs
            restored.lastObservedFrames = rollbackFrames ?? original.lastObservedFrames
            guard let committed = sessionStore.commit(restored, replacing: original.revision) else { return original }
            if discards { pendingWindowEvents.recordTopologyChange() }
            return committed
        }
        // Windows that left the panes, and any new window the caller floated
        // with a frame to put it at.
        let detached = (previous?.windowIDs ?? []).subtracting(state.windowIDs)
            .union(restorationFrames.keys).intersection(state.floatingWindowIDs)
        var selectionOnly = selectionOnly
        // Set when a drag's placement retries after an application refused
        // the size its overlay planned.
        var refitsPreparedDrop = false
        func prepare(_ windows: [WindowSnapshot]) throws -> (state: TabbedLayoutState, placements: [Placement]) {
            // A drag released over invalid feedback places nothing and
            // restores its checkpoint below.
            if let rejection { throw WindowSystemError.operationFailed(rejection) }
            if selectionOnly {
                guard let focus, let window = windows.first(where: { $0.id == focus && $0.isEligible }),
                      let pane = state.panes.first(where: { $0.tabs.contains(focus) }),
                      let frame = state.frames(in: display.visibleFrame)[pane.id] else {
                    throw WindowSystemError.operationFailed("That window is no longer available.")
                }
                let content = state.windowArea(frame)
                // A fixed-size window keeps its size, centred by the planner;
                // its size is the minimum its pane must hold.
                let fixed = !window.constraints.isResizable
                let minimum = fixed ? window.frame.size : window.constraints.minimumSize
                // A pane that grew for a larger tab returns to the size the
                // user set when the newly selected tab fits it, so the full
                // placement below runs; a tab that needs more room grows the
                // pane from that size.
                // A window known to resize in steps keeps the pane that fits
                // the size it holds; the full placement below sets that up.
                let preferred = self.configuration.tabbedRestoresPaneSizes
                    ? state.withPreferredPaneSizes().flatMap {
                        try? $0.fittingMinimumWidths(in: display.visibleFrame, windows: windows)
                    } : nil
                let changesPaneSizes = (preferred ?? state).fittingSteppedGrids(
                    self.tabbedSteppedGrids, in: display.visibleFrame, windows: windows).layout != state.layout
                if !changesPaneSizes, content.size.width + 0.001 >= minimum.width,
                   content.size.height + 0.001 >= minimum.height {
                    if fixed {
                        return (state, try state.placements(in: display.visibleFrame, windows: windows).filter { $0.windowID == focus })
                    }
                    return (state, self.requestingSteppedLengths(
                        [Placement(windowID: focus, frame: content)]))
                }
                selectionOnly = false
            }
            let available = Set(windows.filter {
                $0.isEligible && ($0.displayID == display.id || $0.id == gestureSourceID)
            }.map(\.id))
            guard Set(state.selectedWindowIDs).isSubset(of: available) else {
                throw WindowSystemError.operationFailed("One or more selected tabs are no longer available.")
            }
            var fitted: TabbedLayoutState
            if let snapAction {
                let failure = WindowSystemError.operationFailed(BentoDropPlanner.partitionActions.contains(snapAction)
                    ? Self.tabbedSnapFailure : self.tabbedSnapUnavailableReason(snapAction))
                guard let focus, let source = windows.first(where: { $0.id == focus }),
                      self.usesTabbedSnap(window: source, on: display.id) else { throw failure }
                if let preparedDrop {
                    // A drag commits the arrangement its overlay showed.
                    fitted = preparedDrop.state
                } else {
                    guard let plan = TabbedSnapPlanner.plan(sourceWindowID: focus, action: snapAction, scope: snapScope,
                              state: state, windows: windows, in: display.visibleFrame),
                          plan.preservesTarget(in: plan.state, within: display.visibleFrame) else { throw failure }
                    fitted = plan.state
                }
            } else if let preparedDrop {
                // A drag commits the panes its overlay fitted. After an
                // application refused its size, the same tabs fit again with
                // the size it revealed, as any placement does.
                fitted = refitsPreparedDrop
                    ? try self.fittedTabbedState(preparedDrop.state, in: display.visibleFrame, windows: windows, focus: focus)
                    : preparedDrop.state
            } else {
                // A remembered grid fits the panes to its window's steps.
                fitted = try self.fittedTabbedState(state, in: display.visibleFrame, windows: windows, focus: focus)
                    .fittingSteppedGrids(self.tabbedSteppedGrids, in: display.visibleFrame, windows: windows)
            }
            // A drag places its windows with the constraints its overlay
            // planned with; a minimum read again cannot change the panes.
            var proposed = self.requestingSteppedLengths(try fitted.placements(
                in: display.visibleFrame, windows: refitsPreparedDrop ? windows : preparedDrop?.windows ?? windows))
            let baselineFrames = Dictionary(uniqueKeysWithValues: windows.filter { detached.contains($0.id) }.map {
                ($0.id, restorationFrames[$0.id] ?? original.tabbedBaselineFrames[$0.id]
                    ?? $0.frame.offsetBy(dx: 35, dy: 35).clamped(to: display.visibleFrame))
            })
            proposed.append(contentsOf: self.tabbedRestorationPlacements(
                baselineFrames: baselineFrames, on: display, windows: windows
            ))
            return (fitted, proposed)
        }
        let taskID = UUID()
        var rollbackFailed = false
        // Only known handoffs can leave an unfinished placement to newer work.
        func retainInvalidatedDegradation(_ outcome: WindowMutationOutcome) {
            if case let .degraded(reason) = outcome, !self.isShutDown,
               self.tabbedTaskIDs[display.id] != taskID || Task.isCancelled || !isCurrent() {
                let gestureOwnsRecovery = self.activeBentoDrag?.layoutSession.id == original.id
                    && self.sessionStore.isActive(original.id, on: display.id)
                let workArea = self.system.workArea(for: display.id)
                let workAreaOwnsRecovery = !Task.isCancelled && workArea != nil
                    && workArea != display.visibleFrame && isSameDesktopAnyWorkArea()
                let holdOwnsRecovery = self.displayHoldTabbedHandoffs[taskID].map {
                    $0.id == original.id && $0.revision == original.revision
                        && self.sessionStore.retainedSession(original.id)?.revision == original.revision
                } == true
                if holdOwnsRecovery, !rollbackFailed, let gestureBaseline {
                    // The interrupted rollback also owned the provisional tear-off.
                    // Restore that membership now; the hold still forbids frames.
                    var restored = original
                    restored.tabbedState = gestureBaseline
                    restored.windowIDs = gestureBaseline.windowIDs
                    restored.lastObservedFrames = rollbackFrames ?? original.lastObservedFrames
                    if let committed = self.sessionStore.commit(restored, replacing: original.revision)
                        ?? self.sessionStore.commitRetiredBookkeeping(restored, replacing: original.revision) {
                        self.displayHoldTabbedHandoffs[taskID] = committed
                    }
                }
                if rollbackFailed { self.displayHoldTabbedHandoffs.removeValue(forKey: taskID) }
                guard rollbackFailed || (!gestureOwnsRecovery && !workAreaOwnsRecovery && !holdOwnsRecovery) else { return }
                self.suspendAutomaticBentoWrites(displayID: display.id, sessionID: original.id, error: reason)
            }
        }
        let initial: (state: TabbedLayoutState, placements: [Placement])
        do { initial = try prepare(windows) }
        catch {
            let reason = error.localizedDescription
            guard let rollbackFrames else {
                if let earlyRaise, tabVisit?.allowsRaise() != false { undoEarlyTabRaise(earlyRaise) }
                // No placement starts, so no placement end drops the
                // pressed tab's highlight.
                if let focus { tabbedOverlays[display.id]?.dropPressedSelection(of: focus) }
                Self.tabbedLog.debug("placement not started: \(reason, privacy: .private)")
                if rejectTabbedEntry(on: display.id, outcome: .failed(reason: reason), selected: state.selectedWindowIDs, windows: windows) { return }
                guard reportsFailure else { return }
                statusMessage = reason
                presentActionResult(succeeded: false, error: reason,
                                    feedback: (error as? TabbedFitFailure)?.feedback, displayID: display.id)
                return
            }
            tabbedTaskIDs[display.id] = taskID
            tabbedOverlays[display.id]?.acceptsTabDrags = false
            transferProvisionalTabbedFloat(provisionalSourceID, sessionID: original.id, displayID: display.id, to: taskID)
            tabbedTasks[display.id] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.completeDisplayHoldTabbedHandoff(taskID, on: display.id) }
                defer {
                    // Resumed picker work must capture membership after cleanup.
                    if self.releaseProvisionalTabbedFloats(ownedBy: taskID) { self.schedulePendingWindowEvents() }
                    self.resumeIdlePaneApplicationRequest(on: display.id)
                    if !self.isTabbedBusy(on: display.id), self.tabbedQueuedIntents[display.id] == nil {
                        self.tabbedOverlays[display.id]?.completeDrop()
                        self.tabbedOverlays[display.id]?.acceptsTabDrags = true
                    }
                }
                var restored = await self.coordinator.restoreTabbedFrames(rollbackFrames,
                    required: Set(previous?.selectedWindowIDs ?? []).union(gestureSourceID.map { [$0] } ?? []),
                    on: display.id, exempting: gestureSourceID, steppedWindowIDs: rollbackSteppedWindowIDs(),
                    onRollbackFailure: { rollbackFailed = true }, isCurrent: isCurrent)
                retainInvalidatedDegradation(restored)
                guard self.tabbedTaskIDs[display.id] == taskID else { return }
                self.tabbedTaskIDs.removeValue(forKey: display.id)
                self.tabbedTasks[display.id] = nil
                guard isSameDesktop(), !Task.isCancelled else {
                    if !isSameDesktop() || self.activeBentoDrag?.layoutSession.id != original.id {
                        self.tabbedQueuedIntents.removeValue(forKey: display.id)
                        self.tabbedNeedsReapply.remove(display.id)
                        self.tabbedNeedsRefresh.remove(display.id)
                    }
                    // A work area that changed during the placement, for
                    // example while the Dock settled, needs a placement too.
                    if !Task.isCancelled, isSameDesktopAnyWorkArea() {
                        if self.releaseProvisionalTabbedFloats(ownedBy: taskID) { self.schedulePendingWindowEvents() }
                        self.refreshActiveWindows(force: true)
                    }
                    return
                }
                guard isCurrent() else {
                    self.drainTabbedQueuedIntent(on: display.id, sessionID: original.id, endingProvisionalOwner: taskID)
                    self.schedulePendingWindowEvents()
                    return
                }
                let restoredSession = restoreGestureMembership()
                if restored.isApplied, gestureBaseline != nil,
                   !self.coordinator.raiseTabbedWindows(previous?.selectedWindowIDs ?? []).isApplied {
                    restored = .degraded(reason: "Tabbed could not restore window order. Use Repair Layout.")
                }
                if case let .degraded(reason) = restored {
                    self.suspendAutomaticBentoWrites(displayID: display.id, sessionID: original.id, error: reason)
                } else {
                    self.statusMessage = reason
                    self.showTabbed(session: restoredSession, display: display, windows: windows)
                }
                self.presentActionResult(succeeded: false, error: self.statusMessage, displayID: display.id)
                // The rollback may have reverted a selection the divider
                // pointed at mid-gesture; our restore writes do not refresh it.
                self.refreshDividerBoundaries()
                self.drainTabbedQueuedIntent(on: display.id, sessionID: original.id, endingProvisionalOwner: taskID)
                self.schedulePendingWindowEvents()
            }
            return
        }
        tabbedTaskIDs[display.id] = taskID
        tabbedOverlays[display.id]?.acceptsTabDrags = false
        #if DEBUG
        if arrivalTrace.isEnabled { for window in windows {
            arrivalTrace.disposition("tabbed_placement_queued", windowID: window.id, reason: "main_actor_task")
        } }
        #endif
        // A new window is placed in this turn: its first write waits for no queued
        // task, and the focus the caller just read stands for the focus before it.
        let startsNow = startsImmediately || (placesCreatedWindowsInThisTurn && !arrivals.isEmpty)
        let focusBeforeHint = startsNow ? focusedBeforePlacement : nil
        // The menu panel's ownership of focus is decided for the whole request. A retry after
        // dismissal keeps the deferral, so only the authorized close path can replay focus.
        let requestDefersFocus = menuPanelIsShown()
        let mayDeferFocus = !requestDefersFocus || allowingRaise()
        let requestFocusEpoch = menuPanelFocusEpoch
        transferProvisionalTabbedFloat(provisionalSourceID, sessionID: original.id, displayID: display.id, to: taskID)
        let placement = Self.startTabbedPlacement(immediately: startsNow) { @MainActor [weak self] in
            defer { tabVisit?.check.wake() }
            guard let self else { return }
            defer { self.completeDisplayHoldTabbedHandoff(taskID, on: display.id) }
            #if DEBUG
            if self.arrivalTrace.isEnabled { for window in windows {
                self.arrivalTrace.disposition("tabbed_placement_started", windowID: window.id,
                                              reason: startsNow ? "same_turn" : "main_actor_task")
            } }
            #endif
            defer {
                // Resumed picker work must capture membership after cleanup.
                if self.releaseProvisionalTabbedFloats(ownedBy: taskID) { self.schedulePendingWindowEvents() }
                self.resumeIdlePaneApplicationRequest(on: display.id)
                if !self.isTabbedBusy(on: display.id), self.tabbedQueuedIntents[display.id] == nil {
                    self.tabbedOverlays[display.id]?.completeDrop()
                    self.tabbedOverlays[display.id]?.acceptsTabDrags = true
                }
            }
            var proposal = initial
            var snapPane = snapAction == nil ? nil : focus.flatMap { initial.state.pane(containing: $0) }
            func preservesSnapTarget(_ state: TabbedLayoutState) -> Bool {
                guard let snapAction else { return true }
                guard let focus, let snapPane, let target = snapAction.partition?.frame(in: display.visibleFrame),
                      let pane = state.pane(containing: focus) else { return false }
                return pane.id == snapPane.id && pane.tabs == snapPane.tabs && pane.selected == focus
                    && state.logicalFrames(in: display.visibleFrame)[pane.id]?.approximatelyEquals(target, tolerance: 0.001) == true
            }
            var windows = windows
            // With a readable window order, the focus refresh after a
            // selection raises only panes that activation really exposed.
            let repairsStackingAfterSelection = selectionOnly
                && (self.system as? any TabbedWindowSystem)?.stackingOrder(for: windows, excluding: []) != nil
            var outcome: WindowMutationOutcome = .failed(reason: "The desktop changed.")
            var deferredFocus: WindowID?
            var defersFocus = requestDefersFocus
            var deferredFocusEpoch = requestFocusEpoch
            var fitFailure: TabbedFitFailure?
            // A stepped snap writes again after a placement; if that write
            // fails, focus returns to the window that had it before. Without
            // a focus change, the coordinator reads it at that write.
            let focusBefore = focus == nil ? nil
                : earlyRaise?.previousFocus ?? focusBeforeHint ?? ((try? self.system.focusedWindow()) ?? nil)?.id
            let dropDestination = gestureSourceID.map { DropDestination(displayID: display.id, sourceWindowID: $0,
                minimumSizes: Dictionary((preparedDrop?.windows ?? []).map { ($0.id, $0.constraints.minimumSize) },
                                         uniquingKeysWith: { first, _ in first })) }
            for attempt in 0..<2 {
                rollbackFailed = false
                self.tabbedFocusSuppressedUntil = self.tabbedClock.now.advanced(by: .milliseconds(300))
                let eligibleIDs = selectionOnly
                    ? Set(windows.filter(\.isEligible).map(\.id))
                    : Set(proposal.placements.map(\.windowID))
                var selected = proposal.state.selectedWindowIDs.filter(eligibleIDs.contains)
                if repairsStackingAfterSelection {
                    selected = []
                } else if selectionOnly, let process = windows.first(where: { $0.id == focus })?.processIdentifier {
                    let applicationWindows = Set(windows.filter { $0.processIdentifier == process }.map(\.id))
                    // Activating an app can expose its inactive tabs in other
                    // panes. Without the window order, restore those panes'
                    // selected windows.
                    selected = proposal.state.panes.filter { $0.tabs.contains(where: applicationWindows.contains) }
                        .compactMap(\.selected).filter(eligibleIDs.contains)
                }
                var learnedSize = false
                // The frames the last write accepted, and the window areas
                // they must stay inside.
                var accepted: [WindowID: BTRect] = [:]
                let onSizeMismatch: @MainActor (WindowID, BTRect, BTRect, BTRect) -> Void = { id, requested, baseline, actual in
                    guard proposal.state.windowIDs.contains(id) || detached.contains(id) else { return }
                    // A size within one step of the request is the window's
                    // step, not its minimum. A window that grew by a step
                    // where no growth was accepted resizes in steps: the
                    // retry keeps its pane edges in place.
                    guard SteppedSizeAcceptance.evaluate(requested: requested, actual: actual, allowsGrowth: true) == .rejected else {
                        if actual.size.width > requested.size.width + 2 || actual.size.height > requested.size.height + 2,
                           self.recordSteppedSize(id, requested: requested.size, settled: actual.size, windows: windows) { learnedSize = true }
                        return
                    }
                    learnedSize = self.system.observeApplicationEnforcedMinimum(
                        windowID: id, requested: requested, baseline: baseline, actual: actual
                    ) || learnedSize
                }
                #if DEBUG
                self.arrivalTrace.decided(proposal.placements, mode: "Tabbed")
                #endif
                let requestedFocus = focus.flatMap { eligibleIDs.contains($0) ? $0 : nil }
                // A panel that opens during the placement starts a deferral. A deferral never ends
                // early and never takes a newer epoch.
                if !defersFocus, self.menuPanelIsShown() {
                    defersFocus = true
                    deferredFocusEpoch = self.menuPanelFocusEpoch
                }
                deferredFocus = defersFocus && mayDeferFocus && allowingRaise() ? requestedFocus : nil
                outcome = await self.coordinator.applyTabbed(
                    placements: proposal.placements,
                    rollbackFrames: rollbackFrames,
                    rollbackDisplayID: rollbackFrames == nil ? nil : display.id,
                    rollbackRequired: rollbackFrames == nil ? nil : Set(previous?.selectedWindowIDs ?? []),
                    // Selected tabs and newly floating windows must settle;
                    // hidden tabs stack behind their pane at best effort.
                    required: selectionOnly ? nil : Set(proposal.state.selectedWindowIDs).union(detached),
                    selected: selected,
                    previousSelected: previous?.selectedWindowIDs.filter(eligibleIDs.contains) ?? [],
                    // Keep the menu key; replay successful focus requests after it closes.
                    focus: defersFocus ? nil : requestedFocus,
                    allowingRaise: allowingRaise,
                    focusAlreadyRequested: earlyRaise != nil && attempt == 0,
                    focusCheckpoint: earlyRaise?.previousFocus ?? focusBeforeHint,
                    // A drag drops on this display, whatever display the
                    // dragged window's center reached, with the minimums its
                    // overlay planned with.
                    destination: dropDestination,
                    onSizeMismatch: onSizeMismatch,
                    acceptsSteppedGrowth: true,
                    onApplied: { accepted = $0 },
                    steppedWindowIDs: rollbackSteppedWindowIDs(),
                    onRollbackFailure: { rollbackFailed = true }, revalidateBeforeEachWrite: revalidateRecoveryWrites, isCurrent: isCurrent
                )
                // A window that resizes in steps settled up to one step off
                // its pane. One more write fits the panes to it, or asks an
                // overflowing window for one step less. That write accepts
                // no growth, so two stepped windows never chase each other.
                let checkpoint = rollbackFrames
                    ?? Dictionary(windows.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
                let requested = Dictionary(proposal.placements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first })
                // Window areas, not requests: a window asked for a length on
                // its grid may round up toward its area.
                var areas = proposal.state.layout.contentFrames(in: display.visibleFrame)
                let deviating = Set(accepted.filter { id, frame in
                    requested[id].map { abs($0.size.width - frame.size.width) > 2 || abs($0.size.height - frame.size.height) > 2 } == true
                }.keys)
                // A window with a grid on every axis it settled off was asked
                // for lengths on them; any other window snaps its pane to the
                // lengths it took. A window whose grid this write changed,
                // such as after a font change, snaps too.
                let grids = self.tabbedSteppedGrids
                var known = Set(accepted.keys.filter { id in
                    guard let axes = grids[id], let asked = requested[id]?.size, let size = accepted[id]?.size else { return false }
                    return (abs(size.width - asked.width) <= 2 || axes[.vertical] != nil)
                        && (abs(size.height - asked.height) <= 2 || axes[.horizontal] != nil)
                })
                if outcome.isApplied {
                    for id in proposal.state.selectedWindowIDs {
                        if let requested = requested[id]?.size, let settled = accepted[id]?.size,
                           self.recordSteppedSize(id, requested: requested, settled: settled, windows: windows) {
                            known.remove(id)
                            learnedSize = true
                        }
                    }
                }
                if outcome.isApplied, !Task.isCancelled, isCurrent(), let snap = proposal.state.snappingToSteppedSizes(
                       accepted.filter { !known.contains($0.key) }.mapValues(\.size),
                       // Every remembered window keeps its pane edges, even one
                       // length that is no grid yet, so neighbours never chase.
                       protecting: Set(self.tabbedSteppedWindows.keys).union(deviating),
                       fixedPaneIDs: Set(snapPane.map { [$0.id] } ?? []),
                       in: display.visibleFrame, windows: windows),
                   Set(snap.state.selectedWindowIDs).isSubset(of: Set(snap.placements.map(\.windowID))) {
                    for step in snap.snaps {
                        let axis = step.axis == .vertical ? "width" : "height"
                        let neighbors = step.neighbors.map(\.rawValue).joined(separator: ",")
                        Self.tabbedLog.debug("stepped snap: \(step.windowID.rawValue, privacy: .public) \(axis, privacy: .public) \(step.delta, privacy: .public) pt, neighbours \(neighbors, privacy: .public)")
                    }
                    if snap.snaps.isEmpty {
                        Self.tabbedLog.debug("stepped snap: no pane edge can follow; asking for one step less")
                    }
                    let floating = proposal.placements.filter { !snap.state.windowIDs.contains($0.windowID) }
                    // Windows with grids keep asking for lengths on them.
                    proposal = (snap.state, self.requestingSteppedLengths(snap.placements) + floating)
                    areas = snap.state.layout.contentFrames(in: display.visibleFrame)
                    // A window asked for less than its area can round up
                    // toward it; growth past the area fails below.
                    accepted = [:]
                    outcome = await self.coordinator.applyTabbed(
                        placements: proposal.placements,
                        rollbackFrames: checkpoint,
                        rollbackDisplayID: display.id,
                        rollbackRequired: Set(previous?.selectedWindowIDs ?? []).intersection(checkpoint.keys),
                        required: Set(proposal.state.selectedWindowIDs).union(detached.intersection(floating.map(\.windowID))),
                        selected: [],
                        previousSelected: previous?.selectedWindowIDs.filter(eligibleIDs.contains) ?? [],
                        focus: nil,
                        allowingRaise: allowingRaise,
                        focusCheckpoint: focusBefore,
                        destination: dropDestination,
                        onSizeMismatch: onSizeMismatch,
                        acceptsSteppedGrowth: true,
                        onApplied: { accepted = $0 },
                        steppedWindowIDs: rollbackSteppedWindowIDs(),
                        onRollbackFailure: { rollbackFailed = true }, revalidateBeforeEachWrite: revalidateRecoveryWrites, isCurrent: isCurrent
                    )
                }
                // A selected window that grew past its window area would
                // overlap its neighbour: no snap followed, or a neighbour
                // rounded back up. Put the windows back. A window that grew
                // within one step resizes in steps, so the retry keeps its
                // pane edges in place.
                let overflowing = Set(proposal.state.selectedWindowIDs).filter { id in
                    guard let frame = accepted[id], let area = areas[id] else { return false }
                    return frame.size.width > area.size.width + 2 || frame.size.height > area.size.height + 2
                }
                if outcome.isApplied, !overflowing.isEmpty || !preservesSnapTarget(proposal.state) {
                    // A length that changes a grid gives the retry something new.
                    let asked = Dictionary(proposal.placements.map { ($0.windowID, $0.frame.size) }, uniquingKeysWith: { first, _ in first })
                    for id in overflowing {
                        if let request = asked[id], let settled = accepted[id]?.size,
                           self.recordSteppedSize(id, requested: request, settled: settled, windows: windows), attempt == 0 { learnedSize = true }
                    }
                    let restored = await self.coordinator.restoreTabbedFrames(
                        checkpoint, required: Set(proposal.state.selectedWindowIDs).intersection(checkpoint.keys),
                        on: display.id, exempting: gestureSourceID, steppedWindowIDs: rollbackSteppedWindowIDs(),
                        onRollbackFailure: { rollbackFailed = true }, isCurrent: isCurrent)
                    _ = self.coordinator.raiseTabbedWindows(previous?.selectedWindowIDs.filter(eligibleIDs.contains) ?? [],
                                                            allowingRaise: allowingRaise)
                    outcome = restored.isApplied
                        ? .failed(reason: "A window did not accept its Tabbed size. Choose a larger pane or try Repair Layout.")
                        : restored
                } else if outcome.isApplied {
                    // A length a stepped window settles at off its request
                    // refines its grid.
                    let asked = Dictionary(proposal.placements.map { ($0.windowID, $0.frame.size) }, uniquingKeysWith: { first, _ in first })
                    for (id, frame) in accepted where proposal.state.selectedWindowIDs.contains(id) {
                        if let request = asked[id] { self.recordSteppedSize(id, requested: request, settled: frame.size, windows: windows) }
                    }
                }
                // Retry once, only after a complete rollback and a new size
                // observation. Ignored writes and degraded outcomes never retry.
                // A tab drop keeps the tabs its overlay showed; only the panes
                // adapt to the size the application revealed. A snap drag
                // commits exactly the snap its overlay showed, or fails.
                guard case .failed = outcome, attempt == 0, preparedDrop == nil || snapAction == nil,
                      !Task.isCancelled, isCurrent() else { break }
                let ids = Set(windows.map(\.id))
                // A snapshot can confirm a kept size before the mismatch
                // report sees it, so a larger minimum in the refreshed
                // constraints is the same new observation.
                let reread = (try? self.system.windowSnapshots(ids: ids))
                    .map { self.ignoringOversizedSeeds($0, in: display.visibleFrame) }
                guard learnedSize || reread.map({ Self.gainedMinimumSize($0, since: windows) }) == true else { break }
                refitsPreparedDrop = true
                do {
                    let refreshed = try reread
                        ?? self.ignoringOversizedSeeds(self.system.windowSnapshots(ids: ids), in: display.visibleFrame)
                    guard Set(refreshed.map(\.id)) == ids,
                          refreshed.allSatisfy({ ($0.displayID == display.id || $0.id == gestureSourceID) && $0.isEligible })
                    else { break }
                    selectionOnly = false
                    proposal = try prepare(refreshed)
                    snapPane = snapAction == nil ? nil : focus.flatMap { proposal.state.pane(containing: $0) }
                    windows = refreshed
                } catch {
                    fitFailure = error as? TabbedFitFailure
                    outcome = .failed(reason: error.localizedDescription)
                    break
                }
            }
            let state = proposal.state
            let placements = proposal.placements
            retainInvalidatedDegradation(outcome)
            guard self.tabbedTaskIDs[display.id] == taskID else { return }
            self.tabbedTaskIDs.removeValue(forKey: display.id)
            self.tabbedTasks[display.id] = nil
            guard !Task.isCancelled, isSameDesktop() else {
                if !isSameDesktop() || self.activeBentoDrag?.layoutSession.id != original.id {
                    self.tabbedQueuedIntents.removeValue(forKey: display.id)
                    self.tabbedNeedsReapply.remove(display.id)
                    self.tabbedNeedsRefresh.remove(display.id)
                }
                // A work area that changed during the placement, for
                // example while the Dock settled, needs a placement too.
                if !Task.isCancelled, isSameDesktopAnyWorkArea() {
                    if self.releaseProvisionalTabbedFloats(ownedBy: taskID) { self.schedulePendingWindowEvents() }
                    self.refreshActiveWindows(force: true)
                }
                return
            }
            guard isCurrent() else {
                self.drainTabbedQueuedIntent(on: display.id, sessionID: original.id, endingProvisionalOwner: taskID)
                self.schedulePendingWindowEvents()
                return
            }
            if outcome.isApplied {
                // Correct a later focus change only when the placement never
                // saw the selected tab focused; after that, it is the user's.
                if selectionOnly, let focus, tabVisit == nil {
                    let confirmed = ((try? self.system.focusedWindow()) ?? nil)?.id == focus
                    self.tabbedIntendedFocus = confirmed ? nil : IntendedTabFocus(
                        windowID: focus, until: self.tabbedClock.now.advanced(by: .seconds(1)))
                }
                var proposed = original
                if let snapAction, BentoDropPlanner.partitionActions.contains(snapAction) { proposed.endFollowing() }
                proposed.tabbedState = state
                proposed.windowIDs = state.windowIDs
                proposed.lastWorkArea = display.visibleFrame
                var placedFrames = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
                // An application that resizes in steps settled just short of
                // its pane. Its real frame is the verified one; comparing later
                // events with the request would read it as a user resize.
                for window in (try? self.system.windowSnapshots(ids: Set(placedFrames.keys))) ?? [] {
                    #if DEBUG
                    if self.arrivalTrace.isEnabled { self.arrivalTrace.settled([window], accepted: true) }
                    #endif
                    if let requested = placedFrames[window.id],
                       SteppedSizeAcceptance.evaluate(requested: requested, actual: window.frame, allowsGrowth: true) == .stepped {
                        placedFrames[window.id] = window.frame
                    }
                }
                proposed.lastObservedFrames = selectionOnly
                    ? original.lastObservedFrames.merging(placedFrames) { _, new in new }
                    : placedFrames
                proposed.resumeAutomaticWrites()
                if let committed = self.sessionStore.commit(proposed, replacing: original.revision) {
                    if let tabVisit, let focus, tabVisit.check.selectingTab == focus,
                       committed.tabbedState?.selectedWindowIDs.contains(focus) == true {
                        tabVisit.check.tabCommit = (committed.id, committed.revision)
                    }
                    if committed.tabbedState?.windowIDs.contains(where: { $0 == provisionalSourceID }) == true {
                        self.publishProvisionalTabbedFloat(provisionalSourceID, sessionID: original.id, displayID: display.id)
                    }
                    if let deferredFocus {
                        self.menuPanelDeferredFocus = MenuPanelDeferredFocus(windowID: deferredFocus,
                            displayID: display.id, sessionID: committed.id, spaceID: expectedSpace,
                            usesNativeObservation: nativeObservation != nil, generation: self.spaceStabilizationGeneration,
                            focusEpoch: deferredFocusEpoch)
                        // The panel was dismissed while this placement ran. It focuses only after the Space settles.
                        if !self.menuPanelIsShown() {
                            if deferredFocusEpoch == self.menuPanelFocusEpoch, self.menuPanelDismissalAuthorization() {
                                self.scheduleLateMenuPanelFocus()
                            } else {
                                self.menuPanelDeferredFocus = nil
                            }
                        }
                    }
                    self.tabbedEntryBaselines.removeValue(forKey: original.id)
                    self.completeApplicationRecoveryReconciliation(windows: windows, session: committed)
                    self.statusMessage = nil
                    if consumeUndo { self.tabbedUndo[original.id]?.removeLast() }
                    let movedPane = snapAction == nil || previous?.layout != state.layout
                        || focus.map { previous?.paneID(containing: $0) != state.paneID(containing: $0) } == true
                    if rememberUndo, movedPane, let previous, previous != state {
                        var floatingFrames: [WindowID: BTRect] = [:]
                        // Undo keeps a float's frame without granting picker choices
                        // the display-transfer exemption of a drag.
                        if let floated = floatingUndoSourceID ?? gestureSourceID ?? (snapAction != nil ? focus : nil),
                           previous.floatingWindowIDs.contains(floated),
                           let frame = floatingUndoFrame ?? rollbackFrames?[floated]
                            ?? windows.first(where: { $0.id == floated })?.frame {
                            floatingFrames[floated] = frame
                        }
                        self.rememberTabbedUndo(previous, sessionID: original.id, floatingFrames: floatingFrames)
                    }
                    self.showTabbed(session: committed, display: display, windows: windows)
                    if let committedState = committed.tabbedState {
                        let layout = TabbedCommittedLayout(paneFrames: committedState.frames(in: display.visibleFrame),
                                                           selected: Set(committedState.selectedWindowIDs))
                        let earlier = self.tabbedCommittedLayouts.updateValue(layout, forKey: original.id)
                        let floating = committedState.automaticallyFloatingWindowIDs
                        // A window this placement floated was just checked.
                        let waiting = floating.intersection(previous?.automaticallyFloatingWindowIDs ?? [])
                        if consumeUndo {
                            // Undo brought these floats back on purpose; a later
                            // check must not undo part of it.
                            self.tabbedRetriedAutomaticFloats.formUnion(floating)
                        } else {
                            self.scheduleAutomaticFloatRetry(on: display.id, state: committedState)
                            // A preset, pane, divider, work-area, or selection
                            // change may have made room for a window that
                            // floated on its own.
                            if let earlier, earlier != layout, !waiting.isEmpty {
                                Task { @MainActor [weak self] in
                                    self?.retryAutomaticFloats(waiting, on: display.id, deferrals: 0,
                                                               transition: "layout change")
                                }
                            }
                        }
                    }
                    // Said only once the placement that makes it true landed.
                    if let appliedFeedback {
                        self.presentActionResult(succeeded: false, feedback: appliedFeedback, displayID: display.id)
                    }
                    // Pane edges or the windows that show them changed. The
                    // divider must follow both: a selection changes which
                    // window a divider drag resizes. Window events from our
                    // own writes are suppressed and do not refresh it.
                    let dividerWindows = try? self.system.cachedVisibleWindows(refreshing: Set(windows.map(\.id)))
                    self.refreshDividerBoundaries(windows: dividerWindows)
                }
            } else {
                Self.tabbedLog.error("placement failed\(gestureSourceID == nil ? "" : " after a drag", privacy: .public): \(outcome.failureReason ?? "", privacy: .private)")
                if self.rejectTabbedEntry(on: display.id, outcome: outcome, selected: state.selectedWindowIDs, windows: windows) { return }
                _ = restoreGestureMembership()
                // Windows the placement would have returned stay automatic
                // floats; they get their one later check or a repair.
                if let stored = self.sessionStore.session(for: display.id)?.tabbedState {
                    self.scheduleAutomaticFloatRetry(on: display.id, state: stored)
                }
                // A new window refused the size its pane offered. Adopt it
                // again, once, with the minimum the write revealed: it joins
                // a pane that fits it or floats, and that result explains
                // itself.
                var readoptsArrivals = false
                let fresh = arrivals.subtracting(self.tabbedReadoptedArrivals)
                if case .failed = outcome, !fresh.isEmpty { readoptsArrivals = true }
                if readoptsArrivals {
                    self.tabbedReadoptedArrivals.formUnion(fresh)
                    self.tabbedNeedsRefresh.insert(display.id)
                }
                let reports = reportsFailure && !readoptsArrivals
                if reportsFailure { self.statusMessage = readoptsArrivals ? nil : outcome.failureReason }
                if case .degraded = outcome {
                    self.sessionStore.update(display.id) { $0.suspendAutomaticWrites(observing: windows) }
                } else if let restored = self.sessionStore.session(for: display.id) {
                    // A rejection before any write has nothing to roll back;
                    // the early raise is undone here. After a rollback focus
                    // is already back and is not activated again.
                    if let earlyRaise, tabVisit?.allowsRaise() != false {
                        self.undoEarlyTabRaise(earlyRaise, afterPlacement: true)
                    }
                    // A complete rollback raised the previous selections.
                    // Put their curtains below them again as well.
                    self.showTabbed(session: restored, display: display, windows: windows)
                }
                if reports {
                    self.presentActionResult(succeeded: false, error: outcome.failureReason,
                                             feedback: fitFailure?.feedback, displayID: display.id)
                }
                // An earlier step of this gesture may have pointed the
                // divider at a selection the rollback just reverted.
                self.refreshDividerBoundaries()
            }
            self.drainTabbedQueuedIntent(on: display.id, sessionID: original.id, endingProvisionalOwner: taskID)
            if self.tabbedNeedsFocusRefresh || repairsStackingAfterSelection { self.handleTabbedFocus() }
            // An edge resize released during this placement is read now.
            self.schedulePendingWindowEvents()
        }
        // A placement that finished in this turn has already cleared its own entry.
        if tabbedTaskIDs[display.id] == taskID { tabbedTasks[display.id] = placement }
    }

    /// `Task.immediate` runs the placement up to its first suspension before returning.
    private static func startTabbedPlacement(
        immediately: Bool, _ operation: sending @escaping @isolated(any) () async -> Void
    ) -> Task<Void, Never> {
        immediately ? Task.immediate(operation: operation) : Task(operation: operation)
    }

    /// Each known stepped window's grid per axis. One length is a grid that
    /// only grows a pane too small for it: a window held up by a minimum the
    /// model does not know settles at one length too.
    private var tabbedSteppedGrids: [WindowID: [SplitAxis: SteppedGrid]] {
        tabbedSteppedWindows.mapValues { $0.compactMapValues { SteppedGrid(observed: $0) } }.filter { !$0.value.isEmpty }
    }

    /// Asks each window with a grid for the length on it that fits its area.
    private func requestingSteppedLengths(_ placements: [Placement]) -> [Placement] {
        TabbedLayoutState.requestingSteppedGrids(placements, tabbedSteppedGrids)
    }

    /// Records each length a window settled at off its request, by more than
    /// the half point that rounding a fractional request explains. A length
    /// that takes its request proves no step: a window with a minimum near
    /// its pane takes any larger request. A window that settles off a request
    /// on its own grid has a new grid, such as after a font change, so its
    /// lengths start again from this one.
    /// - Returns: Whether the window's lengths changed.
    @discardableResult
    private func recordSteppedSize(_ id: WindowID, requested: BTSize, settled: BTSize, windows: [WindowSnapshot]) -> Bool {
        let before = tabbedSteppedWindows[id]
        var axes = tabbedSteppedWindows[id] ?? [:]
        // A window held up at its known minimum shows that minimum, not a step.
        let minimum = windows.first { $0.id == id }?.constraints.minimumSize
        for (axis, asked, length, floor) in [(SplitAxis.vertical, requested.width, settled.width, minimum?.width),
                                             (.horizontal, requested.height, settled.height, minimum?.height)]
        where abs(length - asked) > 0.5 && !(length > asked && floor.map { abs(length - $0) <= 2 } == true) {
            let lengths = axes[axis] ?? []
            if SteppedGrid(observed: lengths)?.contains(asked) == true {
                axes[axis] = [length]
            } else {
                axes[axis] = Array((lengths.filter { abs($0 - length) > 0.5 } + [length]).suffix(6))
            }
        }
        if !axes.isEmpty { tabbedSteppedWindows[id] = axes }
        return tabbedSteppedWindows[id] != before
    }

    /// Names the window a Tabbed placement cannot show and what is in its way.
    private func tabbedFitFailure(
        showing id: WindowID, in state: TabbedLayoutState, windows: [WindowSnapshot], bounds: BTRect
    ) -> TabbedFitFailure? {
        guard let problem = state.fitProblem(showing: id, in: bounds, windows: windows) else { return nil }
        let byID = Dictionary(windows.map { ($0.id, $0) }) { first, _ in first }
        func name(_ id: WindowID) -> String { byID[id].map(Self.displayName(of:)) ?? "This window" }
        let window = name(id)
        let doesNotFit = ResultPillLayout.title(naming: window) { "\($0) doesn’t fit here" }
        switch problem {
        case .largerThanDisplay:
            return TabbedFitFailure(title: ResultPillLayout.title(naming: window) { "\($0) is too large for this display" },
                                    detail: "Use a larger display or fewer panes.")
        case .lockedDivider:
            return TabbedFitFailure(title: doesNotFit,
                                    detail: "A locked divider keeps this pane from growing.")
        case let .neighbors(ids):
            var names: [String] = []
            for other in ids where !names.contains(name(other)) { names.append(name(other)) }
            guard !names.isEmpty else {
                return TabbedFitFailure(title: doesNotFit,
                                        detail: "The empty panes beside it can’t get any smaller.")
            }
            // Shorten long names rather than the sentence, so the pill's two
            // lines still say what is in the way.
            let named = names.count > 3 ? Array(names.prefix(2)) : names
            let detail = ResultPillLayout.detail(naming: named) { titles in
                switch (titles.count, names.count) {
                case (1, _): "It would overlap \(titles[0])."
                case (2, 2): "It would overlap \(titles[0]) and \(titles[1])."
                case (2, _): "It would overlap \(titles[0]), \(titles[1]), and \(names.count - 2) more."
                default: "It would overlap \(titles[0]), \(titles[1]), and \(titles[2])."
                }
            }
            return TabbedFitFailure(title: doesNotFit, detail: detail)
        }
    }

    /// The name a person sees for a window: its title, which tells two
    /// windows of one application apart, or else its application's name.
    private static func displayName(of window: WindowSnapshot) -> String {
        if !window.title.isEmpty { return window.title }
        if let name = NSRunningApplication(processIdentifier: window.processIdentifier)?.localizedName { return name }
        if let bundleIdentifier = window.bundleIdentifier { return applicationName(for: bundleIdentifier) }
        return "This window"
    }

    private func rememberTabbedUndo(_ state: TabbedLayoutState, sessionID: DesktopSessionID,
                                    floatingFrames: [WindowID: BTRect] = [:]) {
        tabbedUndo[sessionID, default: []].append(TabbedUndoStep(state: state, floatingFrames: floatingFrames))
        if tabbedUndo[sessionID, default: []].count > 20 { tabbedUndo[sessionID]?.removeFirst() }
    }

    /// True while a Tabbed placement runs or waits on any display. For tests.
    var hasPendingTabbedPlacement: Bool { !tabbedTasks.isEmpty || !tabbedNeedsReapply.isEmpty }

    private func isTabbedBusy(on displayID: DisplayID) -> Bool {
        tabbedTasks[displayID] != nil || (activeBentoDrag?.session.displayID == displayID
            && activeBentoDrag?.layoutSession.mode == .tabbed)
    }

    /// - Parameter raisesEarly: A press or command raises a selected tab
    ///   before the placement. A selection that follows a focus change the
    ///   user made does not: that window is already in front.
    private func handleTabbed(_ intent: TabbedUIIntent, on displayID: DisplayID, raisesEarly: Bool = true,
                              tabVisit: WorkspaceVisitCheck.TabSelection? = nil, fromQueue: Bool = false) {
        // The original choice already interrupted any earlier Apply. Finishing it cannot interrupt a later one.
        if raisesEarly && !fromQueue { releaseDisplayChangeHoldForUserAction(on: displayID) }
        // A manual destination supersedes the request. Observing focus on another
        // pane only changes selection; the captured destination still owns the arrival.
        if raisesEarly { cancelPaneApplicationRequest() }
        guard !isStabilizingSpace, !isShutDown,
              var session = sessionStore.session(for: displayID), session.mode == .tabbed,
              let display = system.display(id: displayID),
              var state = session.tabbedState else { return }
        if raisesEarly { sessionStore.endRestorationOpportunity(on: displayID) }
        if isTabbedBusy(on: displayID) {
            guard tabVisit == nil else { return }
            tabbedQueuedIntents[displayID, default: []].append(.ui(intent))
            tabbedOverlays[displayID]?.yieldPressSelection()
            return
        }
        // A hidden tab that joined when the desktop entered Tabbed was never
        // measured. Measure it now, while it is still behind its pane's
        // selected tab, so its placement can grow the pane at once.
        if case let .select(id) = intent, state.hiddenWindowIDs.contains(id) {
            guard tabVisit?.allowsRaise() != false else { return }
            let original = (try? system.windowSnapshots(ids: [id]))?.first.map { Placement(windowID: id, frame: $0.frame) }
            if case let .degraded(reason) = coordinator.probeMinimumSizes(for: [id]) {
                // Put the window back now: a selection that does not fit
                // writes no frames, so it cannot be left to the placement.
                Self.bentoLog.error("\(reason, privacy: .private)")
                if let original, tabVisit?.bindingIsCurrent() != false,
                   !coordinator.applyPlacements([original], recordHistory: false).isApplied {
                    statusMessage = reason
                    presentActionResult(succeeded: false, error: reason, displayID: displayID)
                }
            }
        }
        // A selected tab's frame is already in its pane, so it comes to the
        // front before anything is read. The placement below verifies it; a
        // selection rejected before that placement undoes the raise.
        var earlyRaise: TabbedEarlyRaise?
        if raisesEarly, case let .select(id) = intent,
           let pane = state.panes.first(where: { $0.tabs.contains(id) && $0.selected != id }) {
            guard tabVisit?.allowsRaise() != false else { return }
            tabbedFocusSuppressedUntil = tabbedClock.now.advanced(by: .milliseconds(300))
            // A local picker can arm a correction only after its own
            // placement commits. A remote visit confirms focus separately.
            tabbedIntendedFocus = tabVisit == nil ? IntendedTabFocus(
                windowID: id, until: tabbedClock.now.advanced(by: .seconds(1))) : nil
            if coordinator.focusTabbedWindow(id).isApplied {
                earlyRaise = TabbedEarlyRaise(raised: id, previousSelected: pane.selected, previousFocus: state.activeWindowID)
            }
        }
        var handedOff = false
        defer {
            if !handedOff {
                if let earlyRaise, tabVisit?.allowsRaise() != false { undoEarlyTabRaise(earlyRaise) }
                if case let .select(id) = intent { tabbedOverlays[displayID]?.dropPressedSelection(of: id) }
            }
        }
        // Refresh only this layout's windows when the snapshot cache is valid;
        // a full scan of every application costs 10-40 ms per action.
        guard let allWindows = (try? system.cachedVisibleWindows(refreshing: Set(state.windowIDs)))
                ?? (try? observeVisibleWindows()) else { return }
        let observation = system.nativeDesktopObservation()
        guard observation?.allowsAutomaticLayout(on: displayID) != false else { return }
        var windows = ignoringOversizedSeeds(bentoEligible((observation?.windowsOnCurrentSpaces(allWindows) ?? allWindows)
            .filter { $0.displayID == displayID && $0.isEligible && !$0.isFloating }), in: display.visibleFrame)
        var focus: WindowID?
        var undo = true
        var consumeUndo = false
        var selectionOnly = false
        var restorationFrames: [WindowID: BTRect] = [:]
        var appliedFeedback: ResultPillFeedback?
        switch intent {
        case let .select(id):
            guard state.paneID(containing: id) != nil else { return }
            state.select(id); focus = id; undo = false; selectionOnly = true
        case let .activate(id):
            guard state.panes.contains(where: { $0.id == id }) else { return }
            tabbedFocusTask?.cancel()
            tabbedNeedsFocusRefresh = false
            state.activatePane(id)
            session.tabbedState = state
            _ = sessionStore.commit(session, replacing: session.revision)
            showTabbed(session: session, display: display, windows: windows)
            return
        case let .close(id):
            let outcome = coordinator.closeWindow(id)
            if !outcome.isApplied { statusMessage = outcome.failureReason }
            return
        // A tab drag whose press selected the dragged tab gives its source
        // pane back the tab shown before that press.
        case let .float(id, reselecting):
            guard windows.contains(where: { $0.id == id }) else { return }
            state.float(id, reselecting: reselecting); focus = id
            session.endFollowing()
        case let .move(id, pane, index, reselecting):
            guard state.panes.contains(where: { $0.id == pane }),
                  windows.contains(where: { $0.id == id }) else { return }
            state.move(id, to: pane, at: index, reselecting: reselecting); focus = id
        case let .split(id, pane, edge, reselecting):
            guard state.panes.contains(where: { $0.id == pane }),
                  windows.contains(where: { $0.id == id }) else { return }
            state.split(paneID: pane, moving: id, edge: edge, reselecting: reselecting); focus = id
        case let .preset(preset, grouping):
            session.endFollowing()
            state.applyPreset(preset, grouping: grouping)
            focus = state.activeWindowID
        case .undo:
            guard let step = tabbedUndo[session.id]?.last else { return }
            var previous = step.state
            previous.setPresentation(configuration.tabbedStripPresentation)
            restorationFrames = step.floatingFrames
            let visible = Set(windows.map(\.id))
            // A window can return after this Undo snapshot was recorded.
            // Restore its saved place through the same fit check as an arrival,
            // before ordinary new windows are added to the active pane.
            let returning = visible.intersection(previous.returnSlots.keys)
            previous.reconcile(windowIDs: returning.sorted(), removed: [], away: previous.windowIDs.subtracting(visible),
                               fittingIn: display.visibleFrame, windows: windows)
            previous.reconcile(windowIDs: windows.map(\.id), removed: [], focused: nil)
            state = previous
            consumeUndo = true
            focus = state.activeWindowID; undo = false
        case .repair:
            state.clearReturnSlots()
            session.prepareForRepair()
            session.resumeAutomaticWrites()
            // Windows that floated on their own come back first, decided
            // without their application's seed; a window the user floated
            // stays floating.
            let returning = state.automaticallyFloatingWindowIDs.intersection(windows.map(\.id))
            if !returning.isEmpty {
                windows = remeasuredForRepair(returning, windows: windows, displayID: displayID)
                let before = state
                let focused = ((try? system.focusedWindow()) ?? nil)?.id ?? state.activeWindowID
                let returned = state.returnAutomaticFloats(returning, fittingIn: display.visibleFrame, windows: windows,
                                                           selecting: true, keeping: focused, followed: session.followed)
                logTabbedAdoptions(returned, transition: "repair", before: before,
                                   windows: windows, bounds: display.visibleFrame)
                let count = returned.filter { !$0.floated }.count
                if count > 0 {
                    appliedFeedback = .success(count == 1 ? "1 window returned to a pane" : "\(count) windows returned to panes")
                }
            }
            // Repair adopts every window outside the panes the same way a
            // late arrival joins, so none is left out of the layout.
            let before = state
            let arrivals = state.reconcile(windowIDs: windows.map(\.id), removed: state.windowIDs.subtracting(windows.map(\.id)),
                                           fittingIn: display.visibleFrame, windows: windows, followed: session.followed)
            logTabbedAdoptions(arrivals, transition: "repair arrival", before: before,
                               windows: windows, bounds: display.visibleFrame)
            focus = state.activeWindowID; undo = false
        case let .removePane(id): state.removeEmptyPane(id)
        case let .adjustDivider(id, delta):
            guard state.adjustDivider(id, by: delta, in: display.visibleFrame) else { return }
        }
        handedOff = true
        applyTabbedState(state, session: session, display: display, windows: windows, focus: focus,
                         rememberUndo: undo, consumeUndo: consumeUndo, selectionOnly: selectionOnly,
                         earlyRaise: earlyRaise,
                         restorationFrames: restorationFrames, appliedFeedback: appliedFeedback,
                         tabVisit: tabVisit, allowingRaise: {
                             tabVisit?.allowsRaise() ?? (raisesEarly || self.allowsAutomaticTabbedRaise())
                         }, validating: { tabVisit?.bindingIsCurrent() ?? true })
    }

    /// Prepares automatic floats for Repair Tabbed. A proven minimum stays.
    /// A window never measured is probed, and the snapshot is read again.
    /// An application's seed came from another window, so this decision
    /// does not use it.
    private func remeasuredForRepair(_ ids: Set<WindowID>, windows: [WindowSnapshot], displayID: DisplayID) -> [WindowSnapshot] {
        let originals = windows.filter { ids.contains($0.id) }.map { Placement(windowID: $0.id, frame: $0.frame) }
        if case let .degraded(reason) = coordinator.probeMinimumSizes(for: ids) {
            Self.tabbedLog.error("\(reason, privacy: .private)")
            if !coordinator.applyPlacements(originals, recordHistory: false).isApplied {
                statusMessage = reason
            }
        }
        let fresh = Dictionary(((try? system.windowSnapshots(ids: ids)) ?? []).map { ($0.id, $0) }) { first, _ in first }
        return windows.map { window in
            guard ids.contains(window.id) else { return window }
            let result = fresh[window.id].flatMap { $0.isEligible && $0.displayID == displayID ? $0 : nil } ?? window
            return Self.ignoringSeed(result)
        }
    }

    /// A seed larger than any pane would block every placement while its
    /// window is selected. Plan without it; the write shows the real minimum.
    private func ignoringOversizedSeeds(_ windows: [WindowSnapshot], in bounds: BTRect) -> [WindowSnapshot] {
        let largest = TabbedLayoutState.contentFrame(bounds, presentation: configuration.tabbedStripPresentation).size
        return windows.map { window in
            let minimum = window.constraints.minimumSize
            return minimum.width > largest.width || minimum.height > largest.height ? Self.ignoringSeed(window) : window
        }
    }

    /// The window planned with its own minimum instead of its application's
    /// seed. The write then shows its real minimum.
    private static func ignoringSeed(_ window: WindowSnapshot) -> WindowSnapshot {
        guard window.constraints.minimumSizeSource == .seed else { return window }
        var result = window
        result.constraints.minimumSize = window.constraints.unseededMinimumSize ?? WindowConstraints().minimumSize
        result.constraints.minimumSizeSource = window.constraints.unseededMinimumSizeSource ?? .default
        result.constraints.unseededMinimumSize = nil
        result.constraints.unseededMinimumSizeSource = nil
        return result
    }

    /// Checks automatic floats again once, a moment after the placement that
    /// floated them settles, with fresh snapshots: an application that was
    /// busy, or applied its size late, may fit by then.
    private func scheduleAutomaticFloatRetry(on displayID: DisplayID, state: TabbedLayoutState) {
        let floating = Set(sessionStore.sessions.values.flatMap { $0.tabbedState?.automaticallyFloatingWindowIDs ?? [] })
        tabbedRetriedAutomaticFloats.formIntersection(floating)
        let fresh = state.automaticallyFloatingWindowIDs.subtracting(tabbedRetriedAutomaticFloats)
        guard !fresh.isEmpty else { return }
        tabbedRetriedAutomaticFloats.formUnion(fresh)
        let delay = tabbedAutomaticFloatRetryDelay
        let clock = tabbedClock
        Task { @MainActor [weak self] in
            try? await clock.sleep(for: delay)
            self?.retryAutomaticFloats(fresh, on: displayID, deferrals: 0)
        }
    }

    /// A returned window is shown as its pane's selected tab, as it was
    /// visible while it floated.
    private func retryAutomaticFloats(
        _ ids: Set<WindowID>, on displayID: DisplayID, deferrals: Int, transition: String = "retry"
    ) {
        if isHoldingDisplayChange, let owner = sessionStore.session(for: displayID) {
            let pending = displayHoldFloatRetries[displayID]
            displayHoldFloatRetries[displayID] = (owner.id, (pending?.0 == owner.id ? pending!.1 : []).union(ids))
            return
        }
        guard !isShutDown, !isStabilizingSpace,
              let session = sessionStore.session(for: displayID), session.mode == .tabbed,
              !session.automaticWritesSuspended,
              let display = system.display(id: displayID),
              let current = session.tabbedState,
              !ids.isDisjoint(with: current.automaticallyFloatingWindowIDs) else { return }
        // Another placement owns the display; check after it.
        if isTabbedBusy(on: displayID) || tabbedExiting.contains(displayID) {
            guard deferrals < 10 else {
                tabbedAutomaticFloatChecksGivenUp += 1
                Self.tabbedLog.debug("gave up checking automatic floats again: the display stayed busy")
                return
            }
            let deferral = tabbedAutomaticFloatRetryDeferral
            let clock = tabbedClock
            Task { @MainActor [weak self] in
                try? await clock.sleep(for: deferral)
                self?.retryAutomaticFloats(ids, on: displayID, deferrals: deferrals + 1, transition: transition)
            }
            return
        }
        tabbedAutomaticFloatChecksRun += 1
        guard let allWindows = try? observeVisibleWindows() else { return }
        let observation = system.nativeDesktopObservation()
        guard observation?.allowsAutomaticLayout(on: displayID) != false else { return }
        let windows = ignoringOversizedSeeds(bentoEligible((observation?.windowsOnCurrentSpaces(allWindows) ?? allWindows)
            .filter { $0.displayID == displayID && $0.isEligible && !$0.isFloating }), in: display.visibleFrame)
        var state = current
        // A silent check never takes the focused window's place. When focus
        // cannot be read, for example from a hung application, the active
        // pane's tab is treated as focused.
        let focused = ((try? system.focusedWindow()) ?? nil)?.id ?? current.activeWindowID
        let returned = state.returnAutomaticFloats(ids, fittingIn: display.visibleFrame, windows: windows,
                                                   selecting: true, keeping: focused, followed: session.followed)
        logTabbedAdoptions(returned, transition: transition, before: current, windows: windows, bounds: display.visibleFrame)
        guard state != current else { return }
        // The user did not ask for this check: a failure leaves the window an
        // automatic float for Repair Tabbed and only logs.
        applyTabbedState(state, session: session, display: display, windows: windows, focus: nil,
                         reportsFailure: false, allowingRaise: allowsAutomaticTabbedRaise)
    }

    /// Records how each window joined, or why it floats, with the inputs of
    /// the decision. Window identifiers and frames only; never titles.
    private func logTabbedAdoptions(
        _ adoptions: [TabbedAdoption], transition: String, before: TabbedLayoutState,
        windows: [WindowSnapshot], bounds: BTRect
    ) {
        guard !adoptions.isEmpty else { return }
        let byID = Dictionary(windows.map { ($0.id, $0) }) { first, _ in first }
        func text(_ frame: BTRect?) -> String {
            guard let frame else { return "none" }
            return String(format: "%.0f,%.0f %.0fx%.0f", frame.minX, frame.minY, frame.size.width, frame.size.height)
        }
        func pane(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }
        for adoption in adoptions {
            let window = byID[adoption.windowID]
            let outcome: String = switch adoption.outcome {
            case let .selected(id): "selected tab of pane \(pane(id))"
            case let .hidden(id): "hidden tab of pane \(pane(id)), which can show it"
            case let .returned(id): "returned to pane \(pane(id))"
            case let .floated(reason): "floating (\(reason.rawValue))"
            }
            let trials = adoption.trials.map { "\(pane($0.paneID)) \(text($0.contentFrame)): \($0.result.rawValue)" }
                .joined(separator: "; ")
            let constraints = window?.constraints
            let minimum = constraints.map { String(format: "%.0fx%.0f", $0.minimumSize.width, $0.minimumSize.height) } ?? "none"
            Self.tabbedLog.debug("""
                \(transition, privacy: .public): window \(adoption.windowID.rawValue, privacy: .public) \
                (\(window?.bundleIdentifier ?? "unknown", privacy: .private)) -> \(outcome, privacy: .public). \
                frame \(text(window?.frame), privacy: .public), \
                resizable \(constraints.map { String($0.isResizable) } ?? "unknown", privacy: .public) \
                (\(constraints?.settabilitySource.rawValue ?? "unknown", privacy: .public)), \
                minimum \(minimum, privacy: .public) (\(constraints?.minimumSizeSource.rawValue ?? "unknown", privacy: .public)), \
                work area \(text(bounds), privacy: .public), active pane \(pane(before.activePaneID), privacy: .public), \
                trials: \(trials, privacy: .public)
                """)
        }
    }

    /// Puts back the tab order and focus from before a selection raised its
    /// tab early, when that selection is rejected before its placement.
    /// - Parameter afterPlacement: A failed placement's rollback may already
    ///   have restored focus, or the user moved it. Focus then returns only
    ///   from the early-raised tab itself.
    private func undoEarlyTabRaise(_ raise: TabbedEarlyRaise, afterPlacement: Bool = false) {
        tabbedIntendedFocus = nil
        if let previous = raise.previousSelected { _ = coordinator.raiseTabbedWindows([previous]) }
        guard let focus = raise.previousFocus else { return }
        if !afterPlacement || (try? system.focusedWindow())?.id == raise.raised {
            _ = coordinator.focusTabbedWindow(focus)
        }
    }

    /// Keeps a native edge resize's frame changes until the button is
    /// released, then processes them again.
    private func deferTabbedResizeUntilRelease(_ windowIDs: Set<WindowID>) {
        pendingWindowEvents.recordFrameChanges(windowIDs)
        guard tabbedResizeReleaseTask == nil else { return }
        let clock = tabbedClock
        tabbedResizeReleaseTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.primaryButtonIsPressed() == true {
                try? await clock.sleep(for: .milliseconds(50))
            }
            guard let self, !Task.isCancelled else { return }
            self.tabbedResizeReleaseTask = nil
            self.schedulePendingWindowEvents()
        }
    }

    /// The user resized a selected window by its edge. As in Bento, a shared
    /// pane edge moves that divider, stopping at each pane's minimum, and any
    /// other change snaps back. Hidden tabs and strips then follow the panes.
    private func adoptTabbedResize(of externalIDs: Set<WindowID>, session: LayoutSession, windows: [WindowSnapshot]) {
        guard !session.automaticWritesSuspended,
              let state = session.tabbedState,
              let display = system.display(id: session.displayID)
        else { return }
        let selected = Set(state.selectedWindowIDs)
        let paneWindows = windows.filter { selected.contains($0.id) && $0.displayID == display.id }
        let changed = Set(paneWindows.filter { window in
            externalIDs.contains(window.id)
                && session.lastObservedFrames[window.id]?.approximatelyEquals(window.frame, tolerance: 1) != true
        }.map(\.id))
        guard !changed.isEmpty else {
            // The edge came back to where it started. The 30 Hz preview can
            // have skipped that last step, so the strips return to the panes,
            // but only once the button is released: the edge may still move.
            // A pass can also come from another window's event while the edge
            // is held; the strips keep the preview until release either way.
            if primaryButtonIsPressed() {
                let paneEvents = externalIDs.intersection(paneWindows.map(\.id))
                if !paneEvents.isEmpty { deferTabbedResizeUntilRelease(paneEvents) }
                return
            }
            if tabbedTasks[display.id] == nil, let overlay = tabbedOverlays[display.id], overlay.state != state {
                overlay.refreshResize(state: state, bounds: display.visibleFrame)
            }
            return
        }
        // A placement in progress reschedules these changes when it finishes.
        if tabbedTasks[display.id] != nil {
            pendingWindowEvents.recordFrameChanges(changed)
            return
        }
        if primaryButtonIsPressed() {
            deferTabbedResizeUntilRelease(changed)
            return
        }
        guard let adopted = state.adoptingResize(
            of: changed,
            frames: Dictionary(uniqueKeysWithValues: paneWindows.map { ($0.id, $0.frame) }),
            constraints: Dictionary(uniqueKeysWithValues: paneWindows.map { ($0.id, $0.constraints) }),
            in: display.visibleFrame,
            tolerance: configuration.adjacencyTolerance
        ) else {
            applyTabbedState(state, session: session, display: display, windows: windows,
                             focus: nil, rollbackFrames: session.lastObservedFrames,
                             allowingRaise: allowsAutomaticTabbedRaise)
            return
        }
        // Native resizing changed one real window already. Publish the new
        // tree only after all selected tabs settle, and restore the verified
        // layout rather than that externally changed frame on failure.
        applyTabbedState(adopted, session: session, display: display, windows: windows,
                         focus: nil, rememberUndo: true, rollbackFrames: session.lastObservedFrames,
                         allowingRaise: allowsAutomaticTabbedRaise)
    }

    /// The layout the tab strips currently show, for tests.
    func presentedTabbedState(on displayID: DisplayID) -> TabbedLayoutState? { tabbedOverlays[displayID]?.state }

    /// While the user drags a selected tab's own edge, the tab strips follow
    /// the shared boundary live, as they do for a divider drag. Hidden tabs
    /// and the committed layout still follow only at release.
    private func previewTabbedNativeResize(_ windowID: WindowID) {
        guard primaryButtonIsPressed(), !dividerResize.isDragging,
              (lastTabbedNativeResizePreview.map { $0.duration(to: tabbedClock.now) >= .seconds(1.0 / 30) } ?? true) else { return }
        guard let session = sessionStore.sessions.values.first(where: {
                  $0.mode == .tabbed && $0.tabbedState?.selectedWindowIDs.contains(windowID) == true
              }),
              // A suspended layout does not adopt the resize at release, so
              // the strips must not preview it either.
              !session.automaticWritesSuspended,
              tabbedTasks[session.displayID] == nil,
              let state = session.tabbedState,
              let overlay = tabbedOverlays[session.displayID],
              let workArea = system.workArea(for: session.displayID),
              let windows = try? system.windowSnapshots(ids: Set(state.selectedWindowIDs))
        else { return }
        lastTabbedNativeResizePreview = tabbedClock.now
        var frames = session.lastObservedFrames.filter { state.selectedWindowIDs.contains($0.key) }
        for window in windows where window.id == windowID { frames[window.id] = window.frame }
        guard let adopted = state.adoptingResize(
            of: [windowID], frames: frames,
            constraints: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.constraints) }),
            in: workArea, tolerance: configuration.adjacencyTolerance
        ) else { return }
        overlay.refreshResize(state: adopted, bounds: workArea)
    }

    /// Tab strips and curtains follow a divider during its drag. Hidden tabs
    /// follow at release, behind the curtain.
    private func followTabbedDividerDrag(displayID: DisplayID, layout: BentoLayoutState, bounds: BTRect) {
        guard var session = sessionStore.session(for: displayID), session.mode == .tabbed,
              let overlay = tabbedOverlays[displayID] else { return }
        session.bentoState = layout
        guard let state = session.tabbedState else { return }
        overlay.refreshResize(state: state, bounds: bounds)
    }

    /// A Bento operation (divider drag, drop) changed a Tabbed tree. Hidden
    /// tabs follow their pane's new frame, stacked behind the selected tab,
    /// and the strips move.
    private func refreshTabbedAfterBentoChange(displayID: DisplayID, undoBaseline: TabbedLayoutState? = nil) {
        guard let session = sessionStore.session(for: displayID), session.mode == .tabbed,
              let state = session.tabbedState,
              let display = system.display(id: displayID),
              let windows = try? observeVisibleWindows()
        else { return }
        // The Bento change already committed, so the state from before it is
        // the Undo step.
        if let undoBaseline, undoBaseline != state { rememberTabbedUndo(undoBaseline, sessionID: session.id) }
        let displayWindows = bentoEligible(windows.filter { $0.displayID == displayID && $0.isEligible && !$0.isFloating })
        applyTabbedState(state, session: session, display: display, windows: displayWindows, focus: nil,
                         allowingRaise: allowsAutomaticTabbedRaise)
    }

    private func drainTabbedQueuedIntent(on displayID: DisplayID, sessionID: DesktopSessionID,
                                         endingProvisionalOwner: UUID? = nil) {
        // Cleanup can advance the session revision. Finish it before the next
        // queued placement captures its owner, including when a peer's close
        // invalidated the preceding drop. The task's defer remains a fallback
        // for exits that never reach this queue.
        if let endingProvisionalOwner, releaseProvisionalTabbedFloats(ownedBy: endingProvisionalOwner) {
            schedulePendingWindowEvents()
        }
        guard !Task.isCancelled, !isStabilizingSpace, !isShutDown,
              sessionStore.session(for: displayID)?.id == sessionID,
              activeMode(for: displayID) == .tabbed else {
            tabbedQueuedIntents.removeValue(forKey: displayID)
            tabbedNeedsRefresh.remove(displayID)
            tabbedNeedsReapply.remove(displayID)
            return
        }
        // Synchronous actions (empty-pane activation, close, unavailable
        // targets) do not start a task. Continue until a placement owns the
        // slot, keeping background work pending behind accepted user actions.
        while !isTabbedBusy(on: displayID),
              var queued = tabbedQueuedIntents[displayID], !queued.isEmpty {
            let intent = queued.removeFirst()
            tabbedQueuedIntents[displayID] = queued.isEmpty ? nil : queued
            if case let .ui(.select(id)) = intent,
               let state = sessionStore.session(for: displayID)?.tabbedState,
               let pane = state.paneID(containing: id) {
                // Resolve membership after the preceding placement settles.
                // Within this selection run, only each pane's latest click
                // matters. A structural action ends the run.
                let laterSelections = queued.prefix {
                    if case .ui(.select) = $0 { return true }
                    return false
                }
                if laterSelections.contains(where: {
                    if case let .ui(.select(other)) = $0 { return state.paneID(containing: other) == pane }
                    return false
                }) { continue }
            }
            switch intent {
            case let .ui(intent): handleTabbed(intent, on: displayID, fromQueue: true)
            case let .snap(id, action, space): performTabbedSnap(action, windowID: id, displayID: displayID, expectedSpaceID: space)
            case let .command(action, id, space):
                performTabbedCommand(action, windowID: id, displayID: displayID, expectedSpaceID: space, fromQueue: true)
            }
        }
        guard !isTabbedBusy(on: displayID) else { return }
        if tabbedNeedsReapply.remove(displayID) != nil {
            refreshTabbedAfterBentoChange(displayID: displayID)
        }
        if tabbedTasks[displayID] == nil, tabbedNeedsRefresh.remove(displayID) != nil {
            refreshActiveWindows(force: false)
        }
    }

    var activeTabbedState: TabbedLayoutState? {
        activeDisplayID.flatMap { sessionStore.session(for: $0)?.tabbedState }
    }

    /// Why no tab bar can show, or nil. Without a display it is the one in use.
    func showTabBarProblem(on requested: DisplayID? = nil) -> String? {
        guard !isShutDown, !isStabilizingSpace, let displayID = requested ?? actionDisplayID(),
              sessionStore.session(for: displayID)?.mode == .tabbed else {
            return "Show Tab Bar is available on a Tabbed desktop."
        }
        return tabbedOverlays[displayID] == nil ? "The tab bar is not available right now." : nil
    }

    func showTabBar(on requested: DisplayID? = nil) {
        if let problem = showTabBarProblem(on: requested) {
            statusMessage = problem
            return
        }
        guard let displayID = requested ?? actionDisplayID(), let overlay = tabbedOverlays[displayID] else { return }
        guard overlay.showTabBar() else {
            statusMessage = overlay.showTabBarFailureReason
            return
        }
        statusMessage = nil
    }

    func performTabbed(_ intent: TabbedUIIntent) {
        do {
            let focused = try system.focusedWindow()
            if let id = actionDisplayID(focused: focused) { releaseDisplayChangeHoldForUserAction(on: id) }
        } catch {
            statusMessage = error.localizedDescription
            presentActionResult(succeeded: false, error: statusMessage, displayID: activeDisplayID)
            return
        }
        invalidateMenuPanelFocusReplay()
        guard let activeDisplayID else { return }
        handleTabbed(intent, on: activeDisplayID)
    }

    private func isTabbedMember(_ id: WindowID) -> Bool {
        sessionStore.containsActiveSession { $0.mode == .tabbed && $0.tabbedState?.windowIDs.contains(id) == true }
    }

    /// Runs after focus changes and application activation. A focused tab
    /// whose application is really in front becomes selected. Otherwise the
    /// stacking repair puts hidden tabs back behind their selected tabs.
    private func handleTabbedFocus() {
        guard !isHoldingDisplayChange, !isStabilizingSpace, sessionStore.containsActiveSession(where: { $0.mode == .tabbed }) else { return }
        tabbedNeedsFocusRefresh = true
        tabbedFocusTask?.cancel()
        let clock = tabbedClock
        let delay = max(.milliseconds(80), tabbedFocusSuppressedUntil.map { tabbedClock.now.duration(to: $0) } ?? .zero)
        tabbedFocusTask = Task { @MainActor [weak self] in
            try? await clock.sleep(for: delay)
            guard let self, !Task.isCancelled, !self.isStabilizingSpace else { return }
            // Showing a tab writes its frame. `didFinish` of the applier comes back to this.
            guard self.savedLayoutApplier?.ownedDisplayID == nil else { return }
            // An unreadable focus cannot become readable by retrying after each
            // placement, so only busy displays keep the refresh pending.
            let focused = (try? self.system.focusedWindow()) ?? nil
            if let focused, self.isTabbedBusy(on: focused.displayID) { return }
            self.tabbedNeedsFocusRefresh = false
            if let focused, self.correctStolenTabbedFocus(focused) { return }
            if let focused, self.isFrontmost(focused),
               let session = self.sessionStore.session(for: focused.displayID), session.mode == .tabbed,
               !session.automaticWritesSuspended, let state = session.tabbedState,
               state.windowIDs.contains(focused.id), state.activeWindowID != focused.id {
                // A main window reported in place of an unreadable popup is
                // not the user's choice. Selecting it would close the popup.
                guard self.isApplicationFocusedWindow(focused) else {
                    Self.tabbedLog.debug("selection skipped: \(focused.id.rawValue, privacy: .public) is not its application's focused window")
                    self.repairTabbedStacking()
                    return
                }
                self.handleTabbed(.select(focused.id), on: focused.displayID, raisesEarly: false)
                return
            }
            self.repairTabbedStacking()
        }
    }

    /// Say that the chosen window is in place, but may not receive typing.
    /// A local pick passes its request. Its focus often arrives within the
    /// correction window, so the Result pill waits for that window to end.
    func warnUnconfirmedFocus(on window: WindowID, display: DisplayID, pick: WorkspaceVisitCheck.TabSelection? = nil,
                              until deadline: BetterTileClock.Instant? = nil) {
        statusMessage = Self.unconfirmedPickerFocus
        focusWarning = (window, ((try? system.focusedWindow()) ?? nil)?.id)
        guard let pick, let deadline else { showFocusWarning(on: display); return }
        focusWarningTask?.cancel()
        focusWarningTask = Task { @MainActor [weak self, clock = tabbedClock] in
            do { try await clock.sleep(until: deadline) } catch { return }
            guard let self, focusWarning?.window == window, statusMessage == Self.unconfirmedPickerFocus,
                  pick.requested() else { return }
            showFocusWarning(on: display)
        }
    }

    private func showFocusWarning(on display: DisplayID) {
        presentActionResult(succeeded: false, feedback: .layoutResult(title: Self.unconfirmedFocusTitle,
            detail: "Select the window before typing.", kind: .warning, actions: []), displayID: display)
    }

    /// A repeated event for the window that already had focus proves nothing.
    /// Verified focus on the chosen window, or focus on a different one, does.
    private func endFocusWarning(_ focused: WindowSnapshot) {
        guard let warning = focusWarning else { return }
        if focused.id == warning.window {
            guard workspaceHasFocus(focused.id, process: focused.processIdentifier, reported: focused) else { return }
        } else if focused.id == warning.reported { return }
        clearFocusWarning()
    }

    private func clearFocusWarning() {
        focusWarning = nil
        focusWarningTask?.cancel()
        if statusMessage == Self.unconfirmedPickerFocus { statusMessage = nil }
        if lastActionFeedback?.message == Self.unconfirmedFocusTitle, resultPill?.isShowingSetup != true {
            resultPill?.hide()
        }
    }

    private func confirmLocalPickerFocus(_ id: WindowID, pick: WorkspaceVisitCheck.TabSelection,
                                         highlight: Bool = true) {
        clearFocusWarning()
        guard highlight else { return }
        showFocusHalo(on: id, reason: .windowSwitcher, stillRequested: pick.allowsRaise)
    }

    /// Activating an application makes its main window key. When that is
    /// another tab of the application the user just selected, focus returns
    /// to the selected tab once instead of changing the selection.
    private func correctStolenTabbedFocus(_ focused: WindowSnapshot) -> Bool {
        guard let intended = tabbedIntendedFocus else { return false }
        // A direct selection ends at the first confirmed focus. The picker
        // also knows whether input since release superseded its request.
        guard intended.until > tabbedClock.now, intended.pick?.requested() != false else {
            tabbedIntendedFocus = nil
            return false
        }
        if focused.id == intended.windowID {
            guard let pick = intended.pick else { tabbedIntendedFocus = nil; return false }
            // Native focus can arrive after the placement finished. Retire
            // its warning and highlight the confirmed target only once.
            if !intended.confirmed || intended.correctionSent,
               let space = sessionStore.session(for: focused.displayID)?.nativeSpaceID,
               committedTabSelection(pick.check, id: focused.id, on: focused.displayID, space: space),
               workspaceHasFocus(focused.id, process: focused.processIdentifier, reported: focused),
               pick.allowsRaise(), intended.until > tabbedClock.now {
                if intended.correctionSent {
                    tabbedIntendedFocus = nil
                } else {
                    tabbedIntendedFocus?.confirmed = true
                }
                confirmLocalPickerFocus(focused.id, pick: pick, highlight: !intended.confirmed)
            }
            return false
        }
        guard isFrontmost(focused),
              let session = sessionStore.session(for: focused.displayID), session.mode == .tabbed,
              let state = session.tabbedState, state.selectedWindowIDs.contains(intended.windowID),
              state.windowIDs.contains(focused.id),
              let target = ((try? observeVisibleWindows()) ?? []).first(where: { $0.id == intended.windowID }),
              target.processIdentifier == focused.processIdentifier else { return false }
        // A main window reported in place of the application's real focused
        // window, such as a popup, did not take focus from the selected tab.
        guard isApplicationFocusedWindow(focused) else {
            Self.tabbedLog.debug("focus correction skipped: \(focused.id.rawValue, privacy: .public) is not its application's focused window")
            return false
        }
        tabbedIntendedFocus = nil
        if let pick = intended.pick {
            guard let space = session.nativeSpaceID,
                  committedTabSelection(pick.check, id: intended.windowID, on: focused.displayID, space: space),
                  state.panes.contains(where: { $0.selected == intended.windowID && $0.tabs.contains(focused.id) }),
                  isFrontmost(focused) else { return false }
            if intended.correctionSent {
                // A repeated sibling notification can precede confirmation.
                // Keep waiting without reselecting the sibling or raising again.
                guard pick.allowsRaise(), intended.until > tabbedClock.now else { return false }
                tabbedIntendedFocus = intended
                return true
            }
        }
        Self.tabbedLog.debug("focus correction: \(focused.id.rawValue, privacy: .public) took focus from selected tab \(intended.windowID.rawValue, privacy: .public)")
        tabbedFocusSuppressedUntil = tabbedClock.now.advanced(by: .milliseconds(300))
        guard allowsAutomaticTabbedRaise(), intended.pick?.allowsRaise() != false, intended.until > tabbedClock.now,
              coordinator.focusTabbedWindow(intended.windowID).isApplied else {
            tabbedFocusSuppressedUntil = nil
            return false
        }
        if let pick = intended.pick {
            let confirmed = workspaceHasFocus(intended.windowID, process: target.processIdentifier)
            // Stacking repair can raise windows too. Leave it to the next
            // focus event if the user took over or focus is still in transit.
            guard pick.allowsRaise() else { return true }
            guard confirmed else {
                warnUnconfirmedFocus(on: intended.windowID, display: focused.displayID, pick: pick, until: intended.until)
                if tabbedIntendedFocus == nil, intended.until > tabbedClock.now {
                    var pending = intended
                    pending.correctionSent = true
                    tabbedIntendedFocus = pending
                }
                return true
            }
            confirmLocalPickerFocus(intended.windowID, pick: pick, highlight: !intended.confirmed)
            // The highlight looks up the window again. Input during that
            // lookup ends the pick, so this repair must not raise for it.
            guard pick.allowsRaise() else { return true }
        }
        repairTabbedStacking()
        return true
    }

    /// `focusedWindow()` skips BetterTile and applications it cannot read,
    /// then reports the last managed application's window. Selecting a tab
    /// activates its application, so only a window whose application is
    /// really in front may select one.
    private func isFrontmost(_ window: WindowSnapshot) -> Bool {
        guard let frontmost = (system as? any TabbedWindowSystem)?.frontmostProcessIdentifier else { return true }
        return frontmost == window.processIdentifier
    }

    /// `focusedWindow()` reports an application's main window when it cannot
    /// read the focused window, such as a small popup. Only a window its
    /// application confirms as focused may select a tab or correct focus.
    private func isApplicationFocusedWindow(_ window: WindowSnapshot) -> Bool {
        guard let tabbed = system as? any TabbedWindowSystem else { return true }
        return tabbed.applicationFocus(of: window) == .confirmed
    }

    /// The window with keyboard focus in the frontmost application. Nil
    /// while BetterTile or an application it cannot read is in front, and
    /// when no window has focus, such as on Finder's desktop. A popup that
    /// closes without focus, such as a browser bubble, or an unreadable
    /// focus, is transient. A standard window, including one the user
    /// floated, a dialog, and a floating panel are not: raising them last
    /// gives focus back.
    private func tabbedKeyWindow() -> TabbedKeyWindow? {
        guard let focused = (try? system.focusedWindow()) ?? nil, isFrontmost(focused),
              let tabbed = system as? any TabbedWindowSystem else { return nil }
        let transient = TabbedKeyWindow.transient(processIdentifier: focused.processIdentifier)
        switch tabbed.applicationFocus(of: focused) {
        case .confirmed:
            return !isTabbedMember(focused.id) && tabbed.isTransientPopup(focused) ? transient : .window(focused.id)
        case .otherWindow(isTransientPopup: true), .unknown: return transient
        case .otherWindow, .noWindow: return nil
        }
    }

    /// Retry a deferred repair even if the foreground changed without a focus notification.
    func retryDeferredTabbedRepair() {
        // A display that left Tabbed has nothing left to repair.
        tabbedRepairDeferred = tabbedRepairDeferred.filter { activeMode(for: $0) == .tabbed }
        guard !tabbedRepairDeferred.isEmpty, !isStabilizingSpace else { return }
        Self.tabbedLog.debug("retrying a deferred stacking repair")
        repairTabbedStacking(on: tabbedRepairDeferred)
    }

    /// Activation can bring an application's hidden tabs in front of their
    /// panes' selected tabs. This reads the real window order and raises only
    /// what must move. It never activates an application, changes a
    /// selection, or moves a window. Chrome then reorders around the
    /// selected tabs.
    /// Returns false when the window inventory could not be read.
    @discardableResult
    private func repairTabbedStacking(on displayIDs: Set<DisplayID>? = nil) -> Bool {
        guard let windows = try? observeVisibleWindows() else { return false }
        let displays = system.displays()
        for session in sessionStore.sessions.values where session.mode == .tabbed {
            if let displayIDs, !displayIDs.contains(session.displayID) { continue }
            guard !session.automaticWritesSuspended, tabbedTasks[session.displayID] == nil,
                  !nativeFullscreenDisplayIDs.contains(session.displayID),
                  let state = session.tabbedState,
                  let display = displays.first(where: { $0.id == session.displayID }) else { continue }
            if presentsTabbedChrome {
                showTabbed(session: session, display: display, windows: windows)
            } else {
                _ = repairTabbedOrder(state: state, windows: windows, bounds: display.visibleFrame, displayID: display.id)
            }
        }
        return true
    }

    /// A shared curtain needs every selected tab above every inactive tab.
    /// Verify the readback after raising; never expose a curtain on intent alone.
    /// Returns the windows the curtain may go directly behind, preferred
    /// first: the backmost kept window or selected tab, then the backmost
    /// selected tab. Nil while the order is not verified.
    /// - Parameter displayID: The display whose deferred repair this
    ///   records or clears.
    func repairTabbedOrder(state: TabbedLayoutState, windows: [WindowSnapshot], bounds: BTRect,
                           displayID: DisplayID? = nil) -> [WindowID]? {
        guard let system = system as? any TabbedWindowSystem else { return nil }
        let chrome = allTabbedOverlays.reduce(into: Set<Int>()) { $0.formUnion($1.windowNumbers) }
        // Floating windows and other windows outside the panes must stay
        // visible above the curtain.
        let members = state.windowIDs
        let aboveCurtain = Set(windows.filter { window in
            window.isEligible && !members.contains(window.id) && window.frame.intersection(bounds) != nil
        }.map(\.id)).union(state.floatingWindowIDs)
        // Floating windows keep their place in the order; the curtain goes
        // behind them. A window of a background application often ignores
        // AXRaise, so raising it never verified and every focus event
        // repeated the raise. Raising one of the front application takes
        // focus, and raising the key window again last would put it back.
        // The front application's floats keep the older raise rule when its
        // key window is transient (a popup, or a focus that cannot be read),
        // so those raises wait, and when no window has focus, such as on
        // Finder's desktop, so they run at once.
        // The focus read runs only when the front application has a
        // floating window. Ineligible windows have no validated number to
        // order the curtain against.
        let front = system.frontmostProcessIdentifier
        let floats = windows.filter {
            aboveCurtain.contains($0.id) && $0.isEligible && $0.frame.intersection(bounds) != nil
        }
        let key = floats.contains { $0.processIdentifier == front } ? tabbedKeyWindow() : nil
        let keepsFrontFloats = if case .window? = key { true } else { false }
        let keptInPlace = Set(floats.filter { keepsFrontFloats || $0.processIdentifier != front }.map(\.id))
        // With no readable front application no float is known to be in
        // the background, so none is left under the curtain unraised.
        let ignoresRaise = front == nil ? [] : Set(floats.filter { $0.processIdentifier != front }.map(\.id))
        guard var order = system.stackingOrder(for: windows, excluding: chrome),
              let repair = state.sharedCurtainStackingRepair(order: order, curtainBounds: bounds,
                                                             aboveCurtain: aboveCurtain, keptInPlace: keptInPlace,
                                                             ignoresRaise: ignoresRaise) else {
            // No raise can repair an order that cannot be read; nothing waits.
            if let displayID { tabbedRepairDeferred.remove(displayID) }
            return nil
        }
        if !repair.isEmpty {
            // Never reorder foreign windows during a held resize.
            guard !dividerResize.isDragging, tabbedResizeReleaseTask == nil else { return nil }
            // A raise of another window of the key window's application moves
            // keyboard focus to it. A key tab or standard window is raised
            // again last. A key popup would close, so raises of its
            // application, and raises that would cover it, wait until focus
            // returns; the curtain is held as for an unverified order.
            let keyPlan = state.keyPreservingRaisePlan(
                repair,
                key: key ?? tabbedKeyWindow(),
                processIdentifiers: Dictionary(windows.map { ($0.id, $0.processIdentifier) }) { first, _ in first },
                frames: Dictionary(windows.map { ($0.id, $0.frame) }) { first, _ in first }
            )
            if let displayID {
                if keyPlan.isDeferred { tabbedRepairDeferred.insert(displayID) } else { tabbedRepairDeferred.remove(displayID) }
            }
            if keyPlan.isDeferred {
                Self.tabbedLog.debug("stacking repair deferred: a popup has focus; \(repair.count - keyPlan.raises.count, privacy: .public) of \(repair.count, privacy: .public) raises wait")
            }
            let plan = keyPlan.raises
            guard !plan.isEmpty else { return nil }
            Self.tabbedLog.debug("stacking repair: raising \(plan.map(\.rawValue).joined(separator: ","), privacy: .public); floats kept in place: \(keptInPlace.map(\.rawValue).sorted().joined(separator: ","), privacy: .public)")
            // Focus changes caused by these raises are not user selections.
            guard allowsAutomaticTabbedRaise() else {
                if let displayID { tabbedRepairDeferred.insert(displayID) }
                return nil
            }
            tabbedFocusSuppressedUntil = max(tabbedFocusSuppressedUntil ?? tabbedClock.now, tabbedClock.now.advanced(by: .milliseconds(300)))
            var deferred = false
            let outcome = coordinator.raiseTabbedWindows(plan, allowingRaise: {
                deferred = !self.allowsAutomaticTabbedRaise()
                return !deferred
            })
            if deferred {
                if let displayID { tabbedRepairDeferred.insert(displayID) }
                return nil
            }
            guard outcome.isApplied else { statusMessage = outcome.failureReason; return nil }
            guard let readback = system.stackingOrder(for: windows, excluding: chrome) else { return nil }
            order = readback
        }
        guard state.sharedCurtainStackingRepair(order: order, curtainBounds: bounds, aboveCurtain: aboveCurtain,
                                                keptInPlace: keptInPlace, ignoresRaise: ignoresRaise)?.isEmpty == true
        else { return nil }
        if let displayID { tabbedRepairDeferred.remove(displayID) }
        return [state.curtainAnchor(order: order, keptInPlace: keptInPlace, ignoresRaise: ignoresRaise),
                state.curtainAnchor(order: order)].compactMap { $0 }
    }

    private func tabbedRestorationPlacements(
        baselineFrames: [WindowID: BTRect],
        on display: DisplaySnapshot,
        windows: [WindowSnapshot]
    ) -> [Placement] {
        let visible = Dictionary(uniqueKeysWithValues: windows.filter {
            $0.displayID == display.id && $0.isEligible
        }.map { ($0.id, $0) })
        return baselineFrames.compactMap { id, frame -> Placement? in
            guard let window = visible[id] else { return nil }
            var restored = frame
            restored.size.width = max(frame.size.width, window.constraints.minimumSize.width)
            restored.size.height = max(frame.size.height, window.constraints.minimumSize.height)
            if restored != frame || !PlacementBounds.isReachable(frame, in: display.visibleFrame) {
                // Native windows may exceed the work area. Keep their minimum size
                // and move the origin into reach instead of shrinking the frame.
                let bounds = display.visibleFrame
                restored.origin.x = min(max(restored.minX, bounds.minX), max(bounds.minX, bounds.maxX - restored.size.width))
                restored.origin.y = min(max(restored.minY, bounds.minY), max(bounds.minY, bounds.maxY - restored.size.height))
            }
            return Placement(windowID: id, frame: restored)
        }
    }

    /// Every activation path drops geometry-dependent history from the old screen.
    private func finishDesktopRestoration(_ session: LayoutSession) {
        guard let restored = sessionStore.lastRestoration else { return }
        tabbedCommittedLayouts.removeValue(forKey: session.id)
        tabbedEntryBaselines.removeValue(forKey: session.id)
        tabbedUndo.removeValue(forKey: session.id)
        coordinator.discardHistory(for: restored.windowIDs)
        let desktop = restored.previousSpaceID.map {
            SavedLayoutDesktop(displayID: restored.previousDisplayID, spaceID: $0)
        }
        savedLayoutApplier?.invalidateUndo(involving: restored.windowIDs, desktop: desktop)
        Self.bentoLog.debug("desktop restored: overlap \(restored.overlap, privacy: .public) of \(restored.observedCount, privacy: .public), same screen \(restored.sameDisplay, privacy: .public)")
    }

    /// Drops the committed layouts of sessions whose display or Space is gone.
    private func forgetEndedTabbedSessions<IDs: Sequence<DisplayID>>(displayIDs: IDs) {
        let connected = Set(displayIDs)
        let sessions = connected.flatMap { sessionStore.allSessions(for: $0) }
        let tabbed = Set(sessions.filter { $0.mode == .tabbed }.map(\.id))
        for id in spacePanelOverlays.keys.filter({ !tabbed.contains($0) }) {
            guard let overlay = spacePanelOverlays.removeValue(forKey: id) else { continue }
            overlay.hide()
            tabbedOverlays = tabbedOverlays.filter { $0.value !== overlay }
            spacePanelCorrections.remove(id)
        }
        let live = Set(sessions.map(\.id))
        // A provisional float whose session is gone has nothing to remove.
        provisionalTabbedFloats = provisionalTabbedFloats.filter { live.contains($0.key.sessionID) }
        tabbedCommittedLayouts = tabbedCommittedLayouts.filter { live.contains($0.key) }
        tabbedEntryBaselines = tabbedEntryBaselines.filter { live.contains($0.key) }
        // A retired desktop is still an owner: a reconnect restores it with
        // the same session ID. The store keeps at most 32 retired desktops
        // and forgets one whose windows all closed, so this stays bounded.
        // The owner set is built once here from the current store.
        let owners = sessionStore.retainedSessionIDs
        func storedOwner(_ id: DesktopSessionID) -> Bool {
            live.contains(id) || owners.contains(id)
        }
        tabbedUndo = tabbedUndo.filter { storedOwner($0.key) }
        onScreenProtectedPanes = onScreenProtectedPanes.filter { storedOwner($0.key) }
        applicationRecoveryFallbackMatches = applicationRecoveryFallbackMatches.filter { storedOwner($0.key) }
        spacePanelCorrections = spacePanelCorrections.filter { storedOwner($0) }
        bentoStateBeforeFocus = bentoStateBeforeFocus.filter { storedOwner($0.key) }
        bentoFocusActions = bentoFocusActions.filter { storedOwner($0.key) }
        unreturnedFocusPeers = unreturnedFocusPeers.filter { storedOwner($0.key) }
        pruneUnreturnedFocusPeerProcesses()
        func displayOwner(_ id: DisplayID) -> Bool {
            connected.contains(id) || sessionStore.session(for: id) != nil || !sessionStore.allSessions(for: id).isEmpty
        }
        tabbedExitRequests = tabbedExitRequests.filter { displayOwner($0.key) }
        deferredTabbedExits = deferredTabbedExits.filter { displayOwner($0.key) }
    }

    #if BETTERTILE_TEST_HOOKS
    /// Fills the desktop-owned maps that only rare recovery paths write, so
    /// lifetime tests can check every map that follows its desktop.
    func seedRareDesktopStateForTesting(_ id: DesktopSessionID, protecting window: WindowID) {
        onScreenProtectedPanes[id, default: []].insert(window)
        applicationRecoveryFallbackMatches[id] = true
        spacePanelCorrections.insert(id)
    }
    #endif

    private func leaveTabbed(displayID: DisplayID, destination: LayoutMode, focusedWindowID: WindowID?,
                             reportsResult: Bool = true) {
        guard let exitOwner = sessionStore.session(for: displayID) else { return }
        guard tabbedExiting.insert(displayID).inserted else {
            deferredTabbedExits[displayID] = DeferredTabbedExit(owner: exitOwner.id, destination: destination, focus: focusedWindowID)
            return
        }
        let exitToken = displayChangeHold.token
        let request = UUID()
        tabbedExitRequests[displayID] = request
        if let session = sessionStore.session(for: displayID) {
            tabbedCommittedLayouts.removeValue(forKey: session.id)
            let ids = (session.tabbedState?.windowIDs ?? []).union(session.tabbedState?.floatingWindowIDs ?? [])
            for id in ids { tabbedSteppedWindows.removeValue(forKey: id) }
        }
        tabbedRepairDeferred.remove(displayID)
        tabbedQueuedIntents.removeValue(forKey: displayID)
        let pending = tabbedTasks[displayID]
        pending?.cancel()
        Task { @MainActor [weak self] in
            await pending?.value
            guard let self else { return }
            defer {
                self.tabbedExiting.remove(displayID)
                if !self.isHoldingDisplayChange, let exit = self.deferredTabbedExits.removeValue(forKey: displayID),
                   self.sessionStore.session(for: displayID)?.id == exit.owner {
                    self.leaveTabbed(displayID: displayID, destination: exit.destination, focusedWindowID: exit.focus)
                }
            }
            let valid = { @MainActor in
                !self.isShutDown && self.tabbedExitRequests[displayID] == request
                    && self.displayChangeHold.token == exitToken && self.displayChangeAllowsLayout(on: displayID)
                    && self.sessionStore.session(for: displayID)?.id == exitOwner.id
                    && self.displayHoldDesktopIsCurrent(exitOwner)
            }
            let deferExit = { @MainActor in
                if !self.isShutDown, self.tabbedExitRequests[displayID] == request,
                   self.displayChangeHold.token != exitToken,
                   self.sessionStore.session(for: displayID)?.id == exitOwner.id,
                   self.sessionStore.session(for: displayID)?.mode == .tabbed {
                    self.deferredTabbedExits[displayID] = DeferredTabbedExit(owner: exitOwner.id, destination: destination, focus: focusedWindowID)
                }
            }
            guard valid() else { deferExit(); return }
            guard !self.isShutDown,
                  var session = self.sessionStore.session(for: displayID),
                  session.mode == .tabbed, !self.isStabilizingSpace,
                  let display = self.system.display(id: displayID),
                  let windows = try? self.observeVisibleWindows() else { return }
            guard valid() else { deferExit(); return }
            if destination == .manual {
                let placements = self.tabbedRestorationPlacements(baselineFrames: session.tabbedBaselineFrames, on: display, windows: windows)
                let outcome: WindowMutationOutcome = placements.isEmpty ? .applied : self.coordinator.applyPlacements(placements, recordHistory: false,
                    revalidateBeforeEachWrite: true, validating: valid)
                guard valid() else { deferExit(); return }
                if !outcome.isApplied { self.statusMessage = outcome.failureReason; return }
            }
            // Bento takes over the tree: every hidden tab gets a pane. Native
            // leaves the tree alone, so the tab groups return with Tabbed.
            if destination == .bento, let state = session.tabbedState {
                var bento = state.unstacked(in: display.visibleFrame)
                // A fixed-size window takes no Bento pane; it floats, as when
                // it arrives on a Bento desktop.
                for window in windows where !(window.constraints.isResizable && window.constraints.isMovable) {
                    bento.remove(window.id)
                }
                session.bentoState = bento
                session.isBentoInitialized = session.bentoState.root != nil
                // Bento offers a pane again only to windows it floated itself.
                session.automaticallyFloatingWindowIDs = state.automaticallyFloatingWindowIDs
                session.tabbedState = nil
            }
            session.mode = destination
            session.resumeAutomaticWrites()
            guard self.sessionStore.commit(session, replacing: session.revision) != nil else { return }
            self.tabbedEntryBaselines.removeValue(forKey: session.id)
            self.tabbedOverlays[displayID]?.hide()
            self.tabbedOverlays.removeValue(forKey: displayID)
            self.forgetEndedTabbedSessions(displayIDs: self.system.connectedDisplayIDs())
            if destination == .bento, var bento = self.sessionStore.session(for: displayID), bento.bentoState.root != nil {
                // Keep the arrangement the user built: apply the unstacked tree
                // instead of re-tiling from scratch.
                let displayWindows = self.bentoEligible(windows.filter {
                    $0.displayID == displayID && $0.isEligible && !$0.isFloating
                })
                let placements = BentoLayoutEngine(state: bento.bentoState).placements(for: displayWindows, in: display)
                let result = self.commitBentoProposal(placements, session: &bento, display: display, surfaceFailure: false,
                    revalidateBeforeEachWrite: true, validating: valid)
                if result.result != .committed, valid() {
                    self.repairBento(displayID: displayID, focusedWindowID: focusedWindowID, grantingDisplayOverride: false)
                } else if reportsResult, result.result == .committed {
                    self.presentActionResult(succeeded: true, displayID: displayID)
                }
                self.refreshDividerBoundaries()
            } else if destination == .bento, valid() {
                self.repairBento(displayID: displayID, focusedWindowID: focusedWindowID, grantingDisplayOverride: false)
            } else {
                self.refreshActiveWindows(force: true)
                if reportsResult, valid() { self.presentManualModeResult(on: displayID) }
            }
        }
    }
}

/// The tab order and focus before a selection raised its tab early.
struct TabbedEarlyRaise {
    let raised: WindowID
    let previousSelected: WindowID?
    let previousFocus: WindowID?
}

/// A Tabbed placement that cannot show a window. The pill uses the title and
/// detail as written; other surfaces read the description.
private struct TabbedFitFailure: LocalizedError {
    var title: String
    var detail: String
    var errorDescription: String? { "\(title). \(detail)" }
    var feedback: ResultPillFeedback { .failure(title: title, detail: detail) }
}

// MARK: - User-requested application arrival in a captured pane
extension BetterTileModel {
    @discardableResult
    func beginPaneApplicationPicker(paneID: UUID, on displayID: DisplayID) -> PaneApplicationRequest? {
        cancelPaneApplicationRequest()
        guard hasAccessibilityPermission else {
            let reason = "Enable Accessibility for BetterTile in System Settings to add windows to a pane."
            statusMessage = reason
            presentActionResult(succeeded: false, error: reason, displayID: displayID)
            return nil
        }
        guard !isShutDown, !isStabilizingSpace,
              !isTabbedBusy(on: displayID),
              let session = sessionStore.session(for: displayID), session.mode == .tabbed,
              !session.automaticWritesSuspended, tabbedEntryBaselines[session.id] == nil,
              let state = session.tabbedState, let index = state.panes.firstIndex(where: { $0.id == paneID }),
              let workArea = system.workArea(for: displayID) else { return nil }
        let observation = system.refreshNativeDesktopObservation()
        guard observation?.allowsAutomaticLayout(on: displayID) != false,
              observation == nil || session.nativeSpaceID == observation?.currentSpace(on: displayID) else { return nil }
        let request = PaneApplicationRequest(paneID: paneID, paneNumber: index + 1, displayID: displayID,
            sessionID: session.id, spaceID: observation?.currentSpace(on: displayID), generation: spaceStabilizationGeneration,
            workArea: workArea)
        paneApplicationRequest = request
        request.windowAtPoint = { [weak self] point in
            try? self?.system.window(at: point)
        }
        updatePaneApplicationPickerWindows(request)
        request.windows = { [weak request] application in
            request?.pickerWindowsByApplication[application.id]
        }
        request.onChooseWindow = { [weak self] application, window in
            self?.useChoosingPaneApplicationWindow(WindowID(rawValue: window.id), application: application, requestID: request.id)
        }
        request.onChoose = { [weak self] app in self?.choosePaneApplication(app, requestID: request.id) }
        request.onExisting = { [weak self] id in self?.useExistingPaneApplicationWindow(id, requestID: request.id) }
        request.onRetry = { [weak self] in
            guard let app = request.application else { return }
            self?.choosePaneApplication(app, requestID: request.id, retry: true)
        }
        request.onCancel = { [weak self] in self?.cancelPaneApplicationRequest(id: request.id) }
        tabbedOverlays[displayID]?.holdApplicationPicker(paneID, enabled: true)
        return request
    }

    private func resumeIdlePaneApplicationRequest(on displayID: DisplayID) {
        guard let request = paneApplicationRequest, request.displayID == displayID, !request.needsPolling else { return }
        advancePaneApplicationRequest()
    }

    private func syncPaneApplicationPolling() {
        guard let request = paneApplicationRequest, request.needsPolling else {
            paneApplicationTask?.cancel(); paneApplicationTask = nil
            return
        }
        guard paneApplicationTask == nil else { return }
        let clock = paneApplicationClock
        paneApplicationTask = Task { @MainActor [weak self, weak request] in
            while !Task.isCancelled {
                try? await clock.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, let request,
                      self.paneApplicationRequest?.id == request.id, request.needsPolling else { return }
                self.advancePaneApplicationRequest()
            }
        }
    }

    private func updatePaneApplicationPickerWindows(_ request: PaneApplicationRequest) {
        let grouped = Dictionary(grouping: observedRuleWindows, by: \.bundleIdentifier)
        let running = paneApplicationLauncher.runningApplicationBundleIdentifiers().union(grouped.keys.compactMap { $0 })
        let windows = running.reduce(into: [String: [ApplicationPickerWindow]]()) { result, app in
            result[app] = paneApplicationWindows(request, applicationID: app, from: grouped[app] ?? []).map {
                ApplicationPickerWindow(id: $0.id.rawValue, title: $0.title)
            }
        }
        if request.pickerWindowsByApplication != windows { request.pickerWindowsByApplication = windows }
    }

    /// Window and application events refresh choices once and validate an idle request's owner.
    private func refreshPaneApplicationWindowChoices() {
        guard let request = paneApplicationRequest else { return }
        guard paneApplicationOwnerIsCurrent(request) else { cancelPaneApplicationRequest(id: request.id); return }
        if request.phase == .choosing { updatePaneApplicationPickerWindows(request) }
        else if case .fallback = request.phase {
            request.existingWindows = paneApplicationWindows(request, from: observedRuleWindows)
            presentPaneApplicationRequest(request)
        }
    }

    private func receiveApplicationRequestLifecycle(_ event: WindowSystemEvent) {
        guard let request = paneApplicationRequest, acceptsPaneApplicationCreation(request),
              request.instance == nil || request.instance?.processIdentifier == event.processIdentifier else { return }
        if event.kind == .created {
            request.arrivalOrder.created(id: event.windowID, token: event.creationToken)
            if let id = event.windowID, !request.baseline.contains(id) {
                request.arrivals.insert(id)
                request.createdAfterRequest.insert(id)
            }
            if let token = event.creationToken { request.creationTokens.insert(token) }
        }
    }

    private func resolveApplicationRequestCreation(_ window: WindowSnapshot, token: UInt64) {
        guard let request = paneApplicationRequest, acceptsPaneApplicationCreation(request),
              request.creationTokens.contains(token), !request.baseline.contains(window.id),
              request.instance == nil || request.instance?.processIdentifier == window.processIdentifier else { return }
        request.arrivals.insert(window.id)
        request.createdAfterRequest.insert(window.id)
        request.arrivalOrder.resolve(window.id, token: token)
    }

    private func acceptsPaneApplicationCreation(_ request: PaneApplicationRequest) -> Bool {
        guard request.deadline.map({ paneApplicationUptime() < $0 }) == true else { return false }
        if request.phase == .waiting { return true }
        if case .fallback = request.phase { return request.fallbackReason == .arrived }
        return false
    }

    /// Creation tokens outlive ordinary arrival readiness. Resolve them even when a
    /// full inventory or a focus event bypassed the optimized creation-event path.
    @discardableResult
    private func automaticallyPlacePaneApplicationArrival(_ request: PaneApplicationRequest,
                                                          windows: [WindowSnapshot]) -> Bool {
        guard acceptsPaneApplicationCreation(request), paneApplicationOwnerIsCurrent(request),
              !isTabbedBusy(on: request.displayID), let app = request.application,
              let instance = request.instance, paneApplicationLauncher.contains(instance, of: app) else { return false }
        if let reader = system as? any CreatedWindowReading {
            for token in request.creationTokens.sorted().prefix(32) {
                switch reader.readCreatedWindow(token: token) {
                case let .window(window):
                    resolveApplicationRequestCreation(window, token: token)
                    // The adapter clears a provisional popup classification on
                    // each targeted read. Keep its element until that verdict settles.
                    if !window.isFloating { request.creationTokens.remove(token) }
                case .unavailable: request.creationTokens.remove(token)
                case .notReady: break
                }
            }
        }
        request.arrivalOrder.observe(windows.filter { !request.baseline.contains($0.id) })
        guard let window = PaneApplicationRequest.automaticArrival(in: paneApplicationWindows(request, from: windows),
            applicationID: app.id, processIdentifier: instance.processIdentifier, baseline: request.baseline,
            displayID: request.displayID, spaceID: request.spaceID, observation: system.nativeDesktopObservation(),
            arrivalOrder: request.arrivalOrder.ids,
            createdAfterRequest: request.launchedInstance == instance ? Set(request.arrivalOrder.ids) : request.createdAfterRequest) else { return false }
        request.automaticPlacement = true
        placePaneApplicationWindow(window.id, request: request, observedWindows: windows)
        return true
    }

    private func paneApplicationOwnerIsCurrent(_ request: PaneApplicationRequest) -> Bool {
        guard paneApplicationRequest?.id == request.id, !isShutDown, !isStabilizingSpace,
              hasAccessibilityPermission, spaceStabilizationGeneration == request.generation,
              let session = sessionStore.session(for: request.displayID), session.id == request.sessionID,
              session.mode == .tabbed, !session.automaticWritesSuspended,
              session.tabbedState?.panes.contains(where: { $0.id == request.paneID }) == true,
              system.workArea(for: request.displayID) == request.workArea else { return false }
        let observation = system.refreshNativeDesktopObservation()
        return observation?.allowsAutomaticLayout(on: request.displayID) != false
            && observation?.currentSpace(on: request.displayID) == request.spaceID
    }

    func cancelPaneApplicationRequest(id: UUID? = nil) {
        if id == nil || paneApplicationRequest?.id == id {
            paneApplicationPickerTask?.cancel(); paneApplicationPickerTask = nil
        }
        guard let request = paneApplicationRequest, id == nil || id == request.id else { return }
        paneApplicationClickTask?.cancel(); paneApplicationClickTask = nil
        request.finishFocusIntent()
        if request.dispatched { retainPaneApplicationArrivalGuard(request) }
        paneApplicationRequest = nil
        request.clickDeadline = nil
        paneApplicationTask?.cancel(); paneApplicationTask = nil
        paneApplicationLaunchTask?.cancel(); paneApplicationLaunchTask = nil
        let picker = paneApplicationPopover
        paneApplicationPopover = nil
        picker?.close()
        request.onChoose = nil; request.onExisting = nil; request.onRetry = nil; request.onCancel = nil
        // The closing picker still shows its window counts. The closure reads only the request.
        request.onChooseWindow = nil
        tabbedOverlays[request.displayID]?.revealRequestWindow(number: nil)
        tabbedOverlays[request.displayID]?.setPaneRequestStatus(nil)
        tabbedOverlays[request.displayID]?.holdApplicationPicker(request.paneID, enabled: false)
    }

    private func retainPaneApplicationArrivalGuard(_ request: PaneApplicationRequest) {
        guard let app = request.application else { return }
        let now = paneApplicationUptime()
        paneApplicationArrivalGuards.removeAll { $0.expiresAt <= now }
        paneApplicationArrivalGuards.append(PaneApplicationArrivalGuard(applicationID: app.id,
            instance: request.instance, baseline: request.baseline, expiresAt: now + 30))
        request.dispatched = false
    }

    func choosePaneApplication(_ application: ApplicationChoice, requestID: UUID, retry: Bool = false) {
        guard let request = paneApplicationRequest, request.id == requestID,
              request.phase != .waiting,
              ApplicationPickerModel.validationMessage(for: application, excluding: []) == nil else { return }
        if case .placing = request.phase { return }
        paneApplicationLaunchTask?.cancel()
        if request.dispatched { retainPaneApplicationArrivalGuard(request) }
        request.application = application
        request.instance = nil
        request.launchedInstance = nil
        request.clickCandidate = nil; request.clickDeadline = nil; request.revealedWindowID = nil
        request.fallbackReason = .other; request.showingWindows = false
        request.arrivals = []; request.createdAfterRequest = []; request.creationTokens = []; request.pendingExistingWindowID = nil
        request.arrivalOrder = ApplicationRequestArrivalOrder()
        request.stillOpening = false
        request.launching = paneApplicationLauncher.runningInstances(of: application).isEmpty
        request.openingStartedAt = paneApplicationUptime()
        request.automaticPlacement = false
        request.finishFocusIntent()
        request.focusIntent = makeApplicationRequestFocus()
        request.focusIntent?.requested.insert(application.id)
        request.focusIntent?.requestStarted(target: application.id)
        request.deadline = paneApplicationUptime() + (request.launching ? max(30, paneApplicationTimeout) : paneApplicationTimeout)
        request.phase = .waiting
        syncPaneApplicationPolling()
        // Publish before any AX inventory or menu discovery. Dispatch yields so AppKit can draw it.
        closeChosenPaneApplicationPicker(request)
        let coordinator = coordinator
        let clock = paneApplicationClock
        paneApplicationLaunchTask = Task { @MainActor [weak self, weak request] in
            await Task.yield()
            guard let self, let request else { return }
            while self.isTabbedBusy(on: request.displayID) {
                guard !Task.isCancelled, self.paneApplicationOwnerIsCurrent(request),
                      request.phase == .waiting else { return }
                try? await clock.sleep(for: .milliseconds(10))
            }
            guard !Task.isCancelled, self.paneApplicationOwnerIsCurrent(request), request.phase == .waiting,
                  let visible = try? self.observeVisibleWindows() else { return }
            request.baseline = Set(visible.map(\.id))
                .union((self.system as? AccessibilityWindowSystem)?.knownWindows().map(\.id) ?? [])
                .union(self.sessionStore.sessions.values.flatMap {
                    ($0.tabbedState?.windowIDs ?? []).union($0.tabbedState?.floatingWindowIDs ?? [])
                })
            let now = self.paneApplicationUptime()
            self.paneApplicationArrivalGuards.removeAll { $0.expiresAt <= now }
            // A guard with a recorded instance reserves only that process's windows. Once the process
            // has ended, in any activation policy, no late window can come from it. Such a guard does not
            // refuse this request, and it is dropped only when this request dispatches.
            let launcher = self.paneApplicationLauncher
            let ended = Set(self.paneApplicationArrivalGuards.filter { arrivalGuard in
                arrivalGuard.applicationID == application.id
                    && arrivalGuard.instance.map { !launcher.isAlive($0, of: application) } == true
            }.map(\.id))
            guard retry || !self.paneApplicationArrivalGuards.contains(where: {
                $0.applicationID == application.id && !ended.contains($0.id)
            }) else {
                self.paneApplicationFallback(request, reason: "An earlier request may still open a window. Choose a window from this desktop, or try again.")
                return
            }
            let instances = self.paneApplicationLauncher.runningInstances(of: application)
            request.instances = instances
            let preferred = self.paneApplicationLauncher.preferredInstance(in: instances)
            guard instances.isEmpty || preferred != nil else {
                self.paneApplicationFallback(request, reason: "Choose a window from this desktop.", kind: .severalCopies)
                return
            }
            request.launching = instances.isEmpty
            request.deadline = self.paneApplicationUptime()
                + (request.launching ? max(30, self.paneApplicationTimeout) : self.paneApplicationTimeout)
            self.paneApplicationArrivalGuards.removeAll { ended.contains($0.id) }
            request.dispatched = true
            request.focusIntent?.expectActivation(of: application.id)
            let valid: @MainActor () -> Bool = { [weak self] in
                !Task.isCancelled && self?.paneApplicationOwnerIsCurrent(request) == true && request.phase == .waiting
            }
            if let instance = preferred {
                request.instance = instance
                let result = await coordinator.requestNewApplicationWindow(processIdentifier: instance.processIdentifier,
                    bundleIdentifier: application.id, validating: valid)
                guard valid() else { return }
                switch result {
                case .requested: break // Never reopen after a successfully dispatched command.
                case .unsupported:
                    do { try await self.paneApplicationLauncher.reopen(application, instance: instance,
                            activating: request.focusIntent?.prepareReopen(of: application.id) == true) }
                    catch {
                        request.focusIntent?.reopenFailed()
                        guard valid() else { return }
                        self.paneApplicationFallback(request, reason: "The application couldn’t be reopened. Use a window from this desktop.", kind: .failed)
                    }
                case let .failed(reason):
                    request.focusIntent?.reopenFailed()
                    self.paneApplicationFallback(request, reason: reason)
                }
            } else {
                do {
                    let instance = try await self.paneApplicationLauncher.launch(application)
                    guard valid() else { return }
                    request.instance = instance
                    request.launchedInstance = instance
                } catch {
                    guard valid() else { return }
                    request.focusIntent?.reopenFailed()
                    self.paneApplicationFallback(request, reason: "The application couldn’t be launched. Choose an existing window or try again.", kind: .failed)
                }
            }
        }
    }

    private func paneApplicationFallback(_ request: PaneApplicationRequest, reason: String,
                                         kind: PaneApplicationRequest.FallbackReason = .other) {
        guard paneApplicationRequest?.id == request.id else { return }
        if kind != .arrived { request.finishFocusIntent() }
        if request.dispatched { retainPaneApplicationArrivalGuard(request) }
        request.phase = .fallback(reason)
        request.fallbackReason = kind
        syncPaneApplicationPolling()
        if kind == .arrived, request.clickDeadline == nil {
            request.clickDeadline = paneApplicationUptime() + paneApplicationClickTimeout
        }
        request.existingWindows = paneApplicationWindows(request, from: observedRuleWindows)
        presentPaneApplicationRequest(request)
    }

    private func paneApplicationWindows(_ request: PaneApplicationRequest, applicationID: String? = nil,
                                        from windows: [WindowSnapshot]) -> [WindowSnapshot] {
        let observation = system.nativeDesktopObservation()
        let localWindows = windows.filter { $0.displayID == request.displayID }
        return PaneApplicationRequest.candidateWindows(applicationID: applicationID ?? request.application?.id ?? "",
            displayID: request.displayID,
            windows: bentoEligible(observation?.windowsOnCurrentSpaces(localWindows) ?? localWindows))
    }

    /// New windows wait outside the layout until the user chooses one explicitly.
    private func reservesPaneApplicationWindow(_ window: WindowSnapshot) -> Bool {
        reservesPaneOwnerWindow(window)
    }

    private func reservesPaneOwnerWindow(_ window: WindowSnapshot, excluding guards: Set<UUID> = []) -> Bool {
        let now = paneApplicationUptime()
        paneApplicationArrivalGuards.removeAll { $0.expiresAt <= now }
        if paneApplicationArrivalGuards.contains(where: { !guards.contains($0.id) && $0.reserves(window) }) { return true }
        guard let request = paneApplicationRequest, request.phase != .choosing,
              window.bundleIdentifier == request.application?.id, !request.baseline.contains(window.id) else { return false }
        return true
    }

    private func reservePaneApplicationArrivals(in state: inout TabbedLayoutState, session: LayoutSession, windows: [WindowSnapshot]) {
        var layout = state.layout
        for window in windows where reservesPaneApplicationWindow(window) {
            guard !state.windowIDs.contains(window.id), !state.floatingWindowIDs.contains(window.id) else { continue }
            layout.setFloating(true, windowID: window.id)

        }
        if state.layout != layout { state.synchronize(with: layout) }
    }

    func advancePaneApplicationRequest() {
        guard let request = paneApplicationRequest else { return }
        guard paneApplicationOwnerIsCurrent(request) else { cancelPaneApplicationRequest(); return }
        defer {
            syncPaneApplicationPolling()
            if paneApplicationRequest?.id == request.id { presentPaneApplicationRequest(request) }
        }
        if case .fallback = request.phase, request.fallbackReason == .arrived,
           automaticallyPlacePaneApplicationArrival(request, windows: observedRuleWindows) { return }
        switch request.phase {
        case .choosing: break
        case .fallback:
            request.existingWindows = paneApplicationWindows(request, from: observedRuleWindows)
            // A click in progress (mouse-down on the window, waiting for mouse-up or the focus read) is
            // not cut off by the timeout. A click pending longer than that lost its mouse-up, for example
            // because the event tap stopped mid-press; it no longer holds the request open.
            let now = paneApplicationUptime()
            let clickPending = request.clickCandidate.map { now - $0.downTime <= paneApplicationPendingClickLimit } ?? false
            if request.fallbackReason == .arrived,
               request.deadline.map({ paneApplicationUptime() >= $0 }) == true {
                // Use here can remain visible after automatic placement has expired.
                request.finishFocusIntent()
            }
            if request.fallbackReason == .arrived, !clickPending, let deadline = request.clickDeadline, now >= deadline {
                // Nobody clicked the new window. Stop waiting; the window stays where macOS put it,
                // and the arrival guard still keeps it out of the layout for a while.
                let name = request.application?.name ?? "app"
                cancelPaneApplicationRequest(id: request.id)
                presentActionResult(succeeded: false, feedback: .failure(title: "Stopped waiting for a click",
                    detail: "The new \(name) window stays where it is."), displayID: request.displayID)
                return
            }
            if request.fallbackReason == .arrived {
                request.arrivals.formUnion(request.existingWindows.filter {
                    !request.baseline.contains($0.id) && $0.processIdentifier == request.instance?.processIdentifier
                }.map(\.id))
            }
            if let id = request.pendingExistingWindowID, !isTabbedBusy(on: request.displayID) {
                request.pendingExistingWindowID = nil
                placePaneApplicationWindow(id, request: request)
            }
        case let .placing(id):
            guard !isTabbedBusy(on: request.displayID) else { return }
            if sessionStore.session(for: request.displayID)?.tabbedState?.pane(containing: id)?.id == request.paneID {
                ApplicationRequestIntent.log.info("placement done target=\(request.application?.id ?? "none", privacy: .private)")
                if let focus = request.focusIntent {
                    _ = focus.restoreUserFocusIfNeeded()
                    request.focusIntent = nil
                    observeCompletedRequestFocus(focus)
                }
                cancelPaneApplicationRequest()
            } else {
                paneApplicationFallback(request, reason: statusMessage ?? "The window couldn’t be added. Choose another window or try again.")
            }
        case .waiting:
            refreshActiveWindows(force: false)
            guard paneApplicationOwnerIsCurrent(request), request.phase == .waiting else { return }
            let now = paneApplicationUptime()
            request.stillOpening = request.launching && now - (request.openingStartedAt ?? now) >= 10
            if let deadline = request.deadline, now >= deadline {
                paneApplicationFallback(request, reason: "No new window arrived. Choose an existing window, or try again.", kind: .timedOut)
                return
            }
            guard let instance = request.instance, let app = request.application,
                  paneApplicationLauncher.contains(instance, of: app) else { return }
            guard !isTabbedBusy(on: request.displayID) else { return }
            if automaticallyPlacePaneApplicationArrival(request, windows: observedRuleWindows) { return }
            let candidates = paneApplicationWindows(request, from: observedRuleWindows)
            if request.creationTokens.isEmpty, candidates.contains(where: { !request.baseline.contains($0.id)
                && $0.processIdentifier == instance.processIdentifier && $0.constraints.isResizable }) {
                paneApplicationFallback(request, reason: "Use a window from this desktop.", kind: .arrived)
            }
        }
    }

    func useExistingPaneApplicationWindow(_ id: WindowID, requestID: UUID) {
        guard let request = paneApplicationRequest, request.id == requestID, case .fallback = request.phase else { return }
        request.automaticPlacement = false
        if isTabbedBusy(on: request.displayID) {
            request.pendingExistingWindowID = id
        } else {
            placePaneApplicationWindow(id, request: request)
        }
    }

    /// Shows the request in its pane. While BetterTile waits for a click on a window it asked the app to
    /// open, that one window is raised (without activating its app) and the pane's panel moves below it,
    /// so the user can see and click it.
    private func presentPaneApplicationRequest(_ request: PaneApplicationRequest) {
        let overlay = tabbedOverlays[request.displayID]
        overlay?.setPaneRequestStatus(request.status)
        guard case .fallback = request.phase, request.fallbackReason == .arrived,
              let window = request.existingWindows.first(where: { request.arrivals.contains($0.id) }),
              let number = (system as? any TabbedWindowSystem)?.windowNumbers(for: [window])[window.id], number > 0,
              request.focusIntent?.allowsRaising == true else {
            overlay?.revealRequestWindow(number: nil)
            return
        }
        if request.revealedWindowID != window.id {
            request.revealedWindowID = window.id
            _ = coordinator.raiseTabbedWindows([window.id])
        }
        overlay?.revealRequestWindow(number: number)
    }

    func dismissPaneApplicationPicker(requestID: UUID) {
        guard let request = paneApplicationRequest, request.id == requestID else { return }
        paneApplicationPopover = nil
        if request.phase == .choosing { cancelPaneApplicationRequest(id: requestID) }
    }

    private func closeChosenPaneApplicationPicker(_ request: PaneApplicationRequest) {
        guard paneApplicationRequest?.id == request.id, request.phase != .choosing else { return }
        let picker = paneApplicationPopover
        paneApplicationPopover = nil
        picker?.close()
        presentPaneApplicationRequest(request)
    }

    func useChoosingPaneApplicationWindow(_ id: WindowID, application: ApplicationChoice, requestID: UUID) {
        guard let request = paneApplicationRequest, request.id == requestID, request.phase == .choosing,
              paneApplicationOwnerIsCurrent(request),
              ApplicationPickerModel.validationMessage(for: application, excluding: []) == nil else { return }
        request.application = application
        request.automaticPlacement = false
        placePaneApplicationWindow(id, request: request)
        closeChosenPaneApplicationPicker(request)
    }

    func handlePaneRequestAction(_ action: PaneRequestAction, requestID: UUID) {
        guard let request = paneApplicationRequest, request.id == requestID,
              paneApplicationOwnerIsCurrent(request) else { return }
        switch action {
        case .cancel: cancelPaneApplicationRequest(id: requestID)
        case .tryAgain: request.onRetry?()
        case let .useWindow(id): useExistingPaneApplicationWindow(id, requestID: requestID)
        case .showWindows:
            request.showingWindows = true
            advancePaneApplicationRequest()
        case .showApp:
            guard let application = request.application else { return }
            let instances = paneApplicationLauncher.runningInstances(of: application)
            guard instances.count == 1, let instance = instances.first,
                  let running = RunningApplicationLookup.application(processIdentifier: instance.processIdentifier),
                  running.bundleIdentifier == application.id, !running.isTerminated, instance.sameLaunch(as: .init(running)) else { return }
            running.activate()
        case .chooseAnotherApp:
            tabbedOverlays[request.displayID]?.showPaneApplicationPicker(request.paneID)
        }
    }

    private static func focusPhaseName(_ phase: PaneApplicationRequest.Phase) -> String {
        switch phase {
        case .choosing: "choosing"
        case .waiting: "waiting"
        case .placing: "placing"
        case .fallback: "fallback"
        }
    }

    /// Both chooser kinds use the same listen-only shared left-mouse feed.
    func receiveTabbedChooserMouseEvent(_ event: GlobalGestureEvent) {
        paneApplicationPopover?.presenter.handleMouseEvent(event)
        // Dismissal may update the dictionary through owner callbacks.
        for overlay in Array(tabbedOverlays.values) { overlay.handleChooserMouseEvent(event) }
    }

    /// A click on an arrived window places it: mouse-down on that window, mouse-up within the drag
    /// threshold, and then that window is the focused window. A drag of the new window is not a click.
    func receivePaneApplicationMouseEvent(_ event: GlobalGestureEvent, feed: String = "injected") {
        if event.kind == .leftMouseDown, event.button == 0 {
            let timestamp = Double(event.timestamp) / 1_000_000_000
            if paneApplicationRequest != nil || !completedRequestFocus.isEmpty {
                ApplicationRequestIntent.log.debug("mouse-down feed=\(feed, privacy: .public) request=\(self.paneApplicationRequest != nil) phase=\(self.paneApplicationRequest.map { Self.focusPhaseName($0.phase) } ?? "none", privacy: .public) helper=\(self.paneApplicationRequest?.focusIntent != nil) observation=\(!self.completedRequestFocus.isEmpty)")
            }
            expireCompletedRequestFocus()
            if !completedRequestFocus.isEmpty {
                let now = paneApplicationUptime()
                if timestamp <= now, now - timestamp <= 1,
                   let window = applicationRequestWindowAtPoint?(event.position)
                       ?? (try? system.window(at: event.position)),
                   window.frame.contains(event.position) {
                    applicationRequestIntent.userChose(window.bundleIdentifier, processIdentifier: window.processIdentifier,
                                                       click: event.timestamp)
                } else {
                    ApplicationRequestIntent.log.debug("mouse-down observation choice=skip reason=timestamp-or-hit")
                }
            }
            if let request = paneApplicationRequest, request.phase != .choosing,
               let started = request.openingStartedAt {
                let now = paneApplicationUptime()
                let reason: String?
                if timestamp < started || timestamp > now || now - timestamp > 1 { reason = "timestamp" }
                else if let window = request.windowAtPoint?(event.position) {
                    if !window.frame.contains(event.position) { reason = "outside-window" }
                    else if !paneApplicationOwnerIsCurrent(request) { reason = "owner-changed" }
                    else if let focus = request.focusIntent {
                        ApplicationRequestIntent.log.debug("mouse-down hit app=\(window.bundleIdentifier ?? "none", privacy: .private) pid=\(window.processIdentifier)")
                        focus.userChose(window.bundleIdentifier, processIdentifier: window.processIdentifier, click: event.timestamp)
                        reason = nil
                    } else { reason = "no-helper" }
                } else { reason = "hit-miss" }
                if let reason {
                    // Age from the click to now and from request start to the click separate a late or
                    // early click from a hit-test or owner failure.
                    ApplicationRequestIntent.log.debug("mouse-down choice=skip reason=\(reason, privacy: .public) age=\(now - timestamp) sinceStart=\(timestamp - started)")
                }
            }
        }
        guard event.button == 0, let request = paneApplicationRequest, request.fallbackReason == .arrived,
              case .fallback = request.phase else { return }
        switch event.kind {
        case .leftMouseDown:
            request.clickCandidate = nil
            let now = paneApplicationUptime()
            let timestamp = Double(event.timestamp) / 1_000_000_000
            guard timestamp > 0, now >= timestamp, now - timestamp <= 1,
                  paneApplicationOwnerIsCurrent(request),
                  let window = request.windowAtPoint?(event.position), request.arrivals.contains(window.id),
                  paneApplicationWindows(request, from: [window]).contains(where: { $0.id == window.id }),
                  window.frame.contains(event.position) else { return }
            request.clickCandidate = PaneApplicationClick(windowID: window.id, processIdentifier: window.processIdentifier,
                                                          downTime: timestamp, downPosition: event.position)
        case .leftMouseDragged:
            if let click = request.clickCandidate, !click.released, click.moved(to: event.position) {
                request.clickCandidate = nil
            }
        case .leftMouseUp:
            guard var click = request.clickCandidate, !click.released else { return }
            guard !click.moved(to: event.position) else { request.clickCandidate = nil; return }
            click.released = true
            request.clickCandidate = click
            // A window that was already focused sends no focus event when it is clicked, so read the
            // focused window once, shortly after the mouse-up.
            let delay = paneApplicationClickConfirmDelay
            let clock = paneApplicationClock
            paneApplicationClickTask?.cancel()
            paneApplicationClickTask = Task { @MainActor [weak self, weak request] in
                try? await clock.sleep(for: delay)
                guard !Task.isCancelled, let self, let request, request.clickCandidate == click else { return }
                self.confirmPaneApplicationClick(request)
            }
        }
    }

    /// A focus change to another window means the click did not land on the new window: drop it.
    private func receivePaneApplicationFocus(_ event: WindowSystemEvent) {
        guard let request = paneApplicationRequest, let click = request.clickCandidate else { return }
        if event.processIdentifier != click.processIdentifier || (event.windowID != nil && event.windowID != click.windowID) {
            request.clickCandidate = nil
        }
    }

    /// Places the clicked arrival only if it is now the focused window. Any other result drops the click:
    /// the user clicks the window again or uses Use here.
    private func confirmPaneApplicationClick(_ request: PaneApplicationRequest) {
        guard paneApplicationRequest?.id == request.id, case .fallback = request.phase,
              request.fallbackReason == .arrived, let click = request.clickCandidate, click.released else { return }
        request.clickCandidate = nil
        guard let window = try? system.focusedWindow(), window.id == click.windowID,
              window.processIdentifier == click.processIdentifier else { return }
        useExistingPaneApplicationWindow(click.windowID, requestID: request.id)
    }

    private func placePaneApplicationWindow(_ id: WindowID, request: PaneApplicationRequest,
                                            observedWindows: [WindowSnapshot]? = nil) {
        guard paneApplicationOwnerIsCurrent(request), !isTabbedBusy(on: request.displayID),
              let visible = observedWindows ?? (try? observeVisibleWindows()),
              let window = paneApplicationWindows(request, from: visible).first(where: { $0.id == id }),
              let applicationID = request.application?.id,
              let session = sessionStore.session(for: request.displayID), var state = session.tabbedState,
              let display = system.display(id: request.displayID) else { return }
        if !request.automaticPlacement {
            // A pane UI choice places the window; it does not choose its app for focus.
            // Keep intent only during this transaction so a newer choice can be restored once.
            if request.focusIntent == nil {
                request.focusIntent = makeApplicationRequestFocus()
                request.focusIntent?.requestStarted(target: applicationID)
            }
            request.focusIntent?.requested.insert(applicationID)
        }
        // Existing windows are revalidated from the current desktop immediately before the transaction.
        if !state.windowIDs.contains(id), !state.floatingWindowIDs.contains(id) {
            var layout = state.layout
            layout.setFloating(true, windowID: id)
            state.synchronize(with: layout)
        }
        let windows = ignoringOversizedSeeds(bentoEligible((system.nativeDesktopObservation()?.windowsOnCurrentSpaces(visible) ?? visible)
            .filter { $0.displayID == request.displayID && $0.isEligible && !$0.isFloating }), in: display.visibleFrame)
        if request.automaticPlacement {
            // Concurrent ordinary arrivals keep the pane that was active before
            // this request selects its destination. Plan them in the same write.
            state.reconcile(windowIDs: windows.filter { !reservesPaneApplicationWindow($0) }.map(\.id),
                removed: [], fittingIn: display.visibleFrame, windows: windows, followed: session.followed)
        }
        let undoSource = state
        state.move(id, to: request.paneID)
        request.phase = .placing(id)
        syncPaneApplicationPolling()
        applyTabbedState(state, session: session, display: display, windows: windows, focus: window.id,
            rememberUndo: true, gestureBaseline: undoSource, floatingUndoSourceID: id, expectedSpaceID: request.spaceID,
            startsImmediately: request.automaticPlacement,
            allowingRaise: {
                request.automaticPlacement
                    ? request.focusIntent?.allowsRaising == true
                    : request.focusIntent?.frontmost() == applicationID
            },
            validating: { [weak self] in
                guard let self, self.paneApplicationOwnerIsCurrent(request),
                      let current = try? self.system.windowSnapshots(ids: [id]),
                      self.paneApplicationWindows(request, from: current).contains(where: { $0.id == id }),
                      self.paneApplicationOwnerIsCurrent(request) else { return false }
                if let memberships = self.system.nativeDesktopObservation()?.windowMembership[id], !memberships.isEmpty {
                    guard let space = request.spaceID, memberships == [space] else { return false }
                }
                return true
            })
    }
}

// MARK: - Commands: what `CommandCenter` needs from the model

extension BetterTileModel {
    /// Where a mode command acts when its surface names no display.
    var modeCommandDisplayID: DisplayID? { actionDisplayID() }

    var tabCommandProblem: String? {
        actionDisplayID().flatMap(activeMode) == .tabbed ? nil : Self.tabCommandsUnavailable
    }

    /// Why no command can arrange a desktop now: the list of windows is not complete.
    var arrangeProblem: String? {
        isStabilizingSpace ? Self.tabbedSpaceSwitchPending : isWindowGestureActive ? WorkspaceRuntime.busy : nil
    }

    func chooseLayoutProblem(on displayID: DisplayID?) -> String? {
        guard hasAccessibilityPermission else { return "Needs Accessibility access" }
        guard !isStabilizingSpace else { return Self.tabbedSpaceSwitchPending }
        return (displayID ?? activeDisplayID).flatMap(activeMode) == .tabbed ? nil : "Choose Layout needs a Tabbed desktop."
    }

    func showLayoutGallery(on displayID: DisplayID?) {
        guard let id = displayID ?? activeDisplayID else { return }
        if tabbedOverlays[id]?.showLayoutGallery() != true {
            presentActionResult(succeeded: false, feedback: .failure(title: "Couldn’t open the Layout Gallery",
                detail: "The tab bar is not available right now."), displayID: id)
        }
    }

    func savedLayoutProblem(_ file: String) -> String? {
        guard savedLayoutsEnabled else { return Self.savedLayoutsOff }
        guard hasAccessibilityPermission else { return "Needs Accessibility access" }
        guard savedLayoutActions.entries.contains(where: { $0.file == file }) else {
            return "This Saved Layout is no longer in the library."
        }
        return savedLayoutApplier == nil ? "Saved Layouts are unavailable." : nil
    }

    /// The wheel names its display. The other surfaces undo the last Apply on any display.
    func undoApplyProblem(on displayID: DisplayID?) -> String? {
        // An earlier Apply or a restored workspace can still be undone. An Undo waits for a command
        // that runs, and an Apply that runs can be undone after it.
        if let applier = savedLayoutApplier, applier.hasCurrentUndo(on: displayID) || applier.isApplyingLayout(on: displayID) { return nil }
        guard savedLayoutsEnabled else { return Self.savedLayoutsOff }
        return displayID == nil ? "There is no Apply to undo." : "There is no Apply to undo on this display."
    }

    func undoApply(on displayID: DisplayID?) { savedLayoutApplier?.startUndo(displayID: displayID) }

    private func captureDisplayID(_ requested: DisplayID?, _ inUse: CommandTarget.DisplayInUse?) -> DisplayID? {
        if requested == nil, let inUse { return inUse.saving }
        return requested ?? actionDisplayID(requiringUserAction: true)
    }

    func saveCurrentLayoutProblem(on displayID: DisplayID?, inUse: CommandTarget.DisplayInUse? = nil) -> String? {
        guard savedLayoutsEnabled else { return Self.savedLayoutsOff }
        guard hasAccessibilityPermission else { return "Save Current Layout needs Accessibility access." }
        return captureDisplayID(displayID, inUse) == nil ? "Focus an app window to save its layout." : nil
    }

    /// The capture of the Saved Layouts page, without the page.
    func saveCurrentLayout(on displayID: DisplayID?) {
        guard let display = captureDisplayID(displayID, nil) else { return }
        withEveryWindow(of: display) { [weak self] in self?.captureCurrentLayout(on: display) } refused: { [weak self] in
            self?.presentActionResult(succeeded: false, feedback: $0 == Self.saveCancelled
                ? .layoutResult(title: "Save cancelled", detail: "Nothing was saved.", kind: .warning, actions: [])
                : .failure(title: "Couldn’t save the layout", detail: $0), displayID: display)
        }
    }

    private static let otherDesktopShows = "Another desktop shows now."
    /// The user stopped the save. That is no failure.
    static let saveCancelled = "Save cancelled. Nothing was saved."

    /// A layout is about all windows of a desktop, so Focus mode ends before a capture.
    /// - Parameter refused: Gets the reason when something changed while the windows came back.
    func withEveryWindow(of display: DisplayID, named name: String = "Save Current Layout", hasWaited: Bool = false,
                         _ capture: @escaping @MainActor () -> Void, refused: @escaping @MainActor (String) -> Void) {
        guard let applier = savedLayoutApplier else { return capture() }
        let captureRefused: @MainActor (any Error) -> Void = {
            refused($0 is CancellationError ? Self.saveCancelled : $0.localizedDescription)
        }
        let arrival = hasWaited || applier.mustWait ? nil : applier.arrival(display) { refused(Self.saveCancelled) }
        if arrival != nil || applier.mustWait {
            let place = arrival == nil ? applier.place(on: display) { [weak self] in applier.destination(display) ?? self?.shownDesktop(on: display) } : nil
            applier.whenIdle(.capture, named: name, after: arrival ?? place?.answer { refused(Self.saveCancelled) }) { [weak self] arrived in
                guard let self, savedLayoutsEnabled else { return refused(Self.savedLayoutsOff) }
                guard arrived else { return refused(SavedLayoutApplier.unconfirmedDesktop) }
                let home = place?.value ?? arrival?.desktop()
                guard home.map({ applier.goTo != nil || self.isShown($0) }) ?? (arrival != nil) else { return refused(Self.otherDesktopShows) }
                let go: @MainActor (BetterTileModel, _ comesBack: Bool) -> Void = { model, comesBack in
                    guard let home, !model.isShown(home) else { return model.withEveryWindow(of: display, named: name, hasWaited: true, capture, refused: refused) }
                    // The command before it went back to its own desktop, or the user already went on. The user chose this one.
                    applier.captureAfterFocus(on: display, at: home, comesBack: comesBack, refused: captureRefused) { [weak model] in
                        guard let model, model.savedLayoutsEnabled else { return refused(Self.savedLayoutsOff) }
                        guard model.isShown(home) else { return refused(Self.otherDesktopShows) }
                        capture()
                    }
                }
                guard let notice = sessionArrival(of: home) else { return go(self, arrival != nil || place?.waitedAtRelease == true) }
                applier.whenIdle(.capture, named: name, after: .init(check: notice, dropped: { refused(Self.saveCancelled) })) { [weak self] arrived in
                    guard let self, savedLayoutsEnabled else { return refused(Self.savedLayoutsOff) }
                    guard arrived else { return refused(SavedLayoutApplier.unconfirmedDesktop) }
                    // The user stood there until now.
                    go(self, true)
                }
            }
            return
        }
        applier.dropNextAction()
        guard isInFocusMode(display) || focusRestores[display] != nil else { return capture() }
        let desktop = sessionStore.session(for: display)?.nativeSpaceID
        applier.captureAfterFocus(on: display, refused: captureRefused) { [weak self] in
            guard let self, savedLayoutsEnabled else { return refused(Self.savedLayoutsOff) }
            guard sessionStore.session(for: display)?.nativeSpaceID == desktop else { return refused(Self.otherDesktopShows) }
            capture()
        }
    }

    private func captureCurrentLayout(on display: DisplayID) {
        let editor = SavedLayoutEditor(files: savedLayoutActions.files)
        var leftOut: String?
        let message = SavedLayoutQuickCapture.save(model: self, editor: editor, displayID: display) { leftOut = $0 }
        savedLayoutActions.refresh()
        let name = editor.url == nil ? nil : editor.document?.name
        statusMessage = name == nil ? message : leftOut
        let problem: ResultPillFeedback = editor.messageStatus?.kind == .bad
            ? .failure(title: "Couldn’t save the layout", detail: message)
            : .layoutResult(title: "Nothing to save yet", detail: message, kind: .warning, actions: [])
        presentActionResult(succeeded: name != nil, feedback: name.map { name in
            leftOut.map { .layoutResult(title: "Saved “\(name)”", detail: $0, kind: .success, actions: []) } ?? .success("Saved “\(name)”")
        } ?? problem, displayID: display)
    }

    // MARK: Command shortcuts

    private static let commandShortcutPrefix = "command:"
    private var switcherTrigger: WorkspaceRuntime.Trigger { workspaceRuntime?.switching.shortcut ?? .off }

    /// A command from a newer version keeps its shortcut in the file and does not use it.
    private var commandShortcuts: [AppCommand: BetterTileCore.KeyboardShortcut] {
        Dictionary(commandSettings.settings.shortcuts.compactMap { id, key in
            let command = AppCommand(id: id)
            return command.exclusion(on: .shortcut) == nil ? (command, key) : nil
        }, uniquingKeysWith: { first, _ in first })
    }

    func commandHolding(_ keys: [BetterTileCore.KeyboardShortcut]) -> AppCommand? {
        commandShortcuts.first { _, held in keys.contains { SavedLayoutShortcutPolicy.same($0, held) } }?.key
    }

    /// Everything that wins over a command. An older version can store a clash.
    /// `recording`: a new shortcut also leaves the keys of layouts that are off now.
    private func commandConflict(_ command: AppCommand, _ key: BetterTileCore.KeyboardShortcut, recording: Bool = false) -> String? {
        if SavedLayoutShortcutPolicy.isDesktopNumber(key) { return "This shortcut is reserved by macOS. Choose another shortcut." }
        return SavedLayoutShortcutPolicy.conflict(key, configuration: configuration,
            layouts: recording ? savedLayoutActions.store.values : savedLayoutActions.activeSettings,
            names: savedLayoutActions.names, commands: commandShortcuts.filter { $0.key != command },
            commandTitle: commands.title, switcher: switcherTrigger)
    }

    /// Why the command's stored shortcut does not work, or nil.
    func commandShortcutProblem(_ command: AppCommand) -> String? {
        guard let key = commandShortcuts[command] else { return nil }
        return commandConflict(command, key)
            ?? (savedLayoutShortcutFailures.contains(Self.commandShortcutPrefix + command.id) ? Self.shortcutNotRegistered : nil)
    }

    /// Returns the reason when nothing changed. A window action and a Saved
    /// Layout keep their shortcuts in their own files, which older versions read.
    @discardableResult func setCommandShortcut(_ command: AppCommand, _ key: BetterTileCore.KeyboardShortcut?) -> String? {
        if let excluded = command.exclusion(on: .shortcut) { return excluded }
        switch command {
        case .window, .savedLayout: return "Set this shortcut on its own page."
        default: break
        }
        if let problem = commandSettingsProblem { return problem }
        if let key {
            guard key.isUsable else {
                return key.modifiers.isEmpty ? "Use at least one of ⌘, ⌥, ⌃ or ⇧ with a key." : "This shortcut cannot be used. Choose another shortcut."
            }
            if let conflict = commandConflict(command, key, recording: true) { return conflict }
        }
        commandSettings.update { $0.shortcuts[command.id] = key }
        scheduleConfigurationSave()
        refreshSavedLayoutActions()
        return nil
    }

    /// Gives every window action its own shortcut back and clears the others.
    /// Saved Layouts keep theirs.
    func resetShortcuts() {
        let before = commandSettings.settings.shortcuts
        // A default can be in use by a command, so the commands let go first.
        commandSettings.update { settings in
            settings.shortcuts = settings.shortcuts.filter { AppCommand(id: $0.key).exclusion(on: .shortcut) != nil }
        }
        guard updateConfiguration({ $0.shortcuts = BetterTileConfiguration.defaultShortcuts }) else {
            commandSettings.update { $0.shortcuts = before }
            return
        }
        guard commandSettings.settings.shortcuts != before else { return }
        scheduleConfigurationSave()
        refreshSavedLayoutActions()
    }

    var hasDefaultShortcuts: Bool {
        configuration.shortcuts == BetterTileConfiguration.defaultShortcuts && commandShortcuts.isEmpty
    }

    // MARK: Menu bar panel

    /// Everything that the user put in the panel, in order. The window actions
    /// are also in `configuration.json`, which can change before the next save.
    private var allPanelItems: [AppCommand] {
        var settings = commandSettings.settings
        if settings.panelWindowActions != configuration.menuBarActions { settings.adopt(configuration) }
        return settings.panelItems
    }

    /// What the panel shows. A command from a newer version stays in the file.
    var panelCommands: [AppCommand] { allPanelItems.filter { $0.exclusion(on: .panel) == nil } }

    /// Returns the reason when a part did not change.
    @discardableResult func setPanelCommands(_ commands: [AppCommand]) -> String? {
        let items = commands + allPanelItems.filter { $0.exclusion(on: .panel) != nil }
        let actions = commands.compactMap { if case let .window(action) = $0 { action } else { nil } }
        guard updateConfiguration({ $0.menuBarActions = actions }) else { return statusMessage }
        guard allPanelItems != items else { return nil }
        if let problem = commandSettingsProblem { return problem }
        commandSettings.update { $0.setPanelItems(items) }
        scheduleConfigurationSave()
        return nil
    }

    // MARK: Desktops

    /// The desktops of one display. It reads no windows, so the panel can use
    /// it before it shows.
    func desktopOrder(on display: DisplayID) -> DesktopNavigation? {
        guard hasAccessibilityPermission else { return nil }
        return system.navigationTopology(displays: system.displays()).flatMap { DesktopNavigation($0, display: display) }
    }

    /// The most desktops on one display.
    var highestDesktopNumber: Int {
        guard hasAccessibilityPermission else { return 0 }
        let displays = system.displays()
        guard let live = system.navigationTopology(displays: displays) else { return 0 }
        return displays.compactMap { DesktopNavigation(live, display: $0.id)?.order.count }.max() ?? 0
    }

    private func handleNamedShortcut(_ name: String) {
        guard name.hasPrefix(Self.commandShortcutPrefix) else { return handleSavedLayoutShortcut(name) }
        let command = AppCommand(id: String(name.dropFirst(Self.commandShortcutPrefix.count)))
        guard configuration.keyboardShortcutsEnabled, commandShortcuts[command] != nil,
              commandShortcutProblem(command) == nil else { return }
        layoutWheel.cancel(reason: .shortcut)
        commands.perform(command, .shortcut)
    }

    // MARK: Wheel presets

    /// Why presets and command shortcuts cannot change in this session, or nil.
    var commandSettingsProblem: String? {
        commandSettings.canSave ? nil : commandSettings.loadProblem ?? configurationSaveBlockedReason
    }

    /// The preset's wheel as it is now. An edit is in the active wheel first and joins its preset with the save.
    func wheelContents(_ preset: LayoutWheelPreset) -> LayoutWheelConfiguration {
        preset.id == commandSettings.settings.activePreset ? configuration.layoutWheel : preset.contents
    }

    /// Makes another preset the wheel. Triggers, size and style stay.
    @discardableResult func activateWheelPreset(_ id: UUID) -> Bool {
        changeWheelPresets { $0.activate(id, current: configuration.layoutWheel) != nil }
    }

    /// Changes the list of presets and makes the active one the wheel. The
    /// list changes only when the wheel did: the next save puts the wheel into
    /// the active preset.
    @discardableResult func changeWheelPresets(_ change: (inout CommandSettings) -> Bool) -> Bool {
        guard commandSettings.canSave else { return false }
        // An open wheel stores the preset that it shows when it closes. A new
        // configuration would close it in the middle of this change.
        layoutWheel.cancel(reason: .configurationChanged)
        var next = commandSettings.settings
        next.adopt(configuration)
        guard change(&next), let wheel = next.activate(next.activePreset, current: configuration.layoutWheel) else { return false }
        // Refuse what the file cannot hold, before it is in the list.
        if next.presets.count > commandSettings.settings.presets.count, !commandSettings.hasRoom(for: next) {
            // The Layout Wheel page shows it.
            layoutWheelRefusal = CommandSettingsStore.tooManyPresets
            statusMessage = layoutWheelRefusal
            return false
        }
        guard updateConfiguration({ $0.layoutWheel = wheel }) else { return false }
        commandSettings.update { $0 = next }
        scheduleConfigurationSave()
        return true
    }

    /// Resets the triggers, the size, the style and the built-in presets. The
    /// user's own presets stay.
    @discardableResult func resetLayoutWheel() -> Bool {
        guard commandSettings.canSave else { return updateConfiguration { $0.layoutWheel = .init() } }
        // As in `changeWheelPresets(_:)`.
        layoutWheel.cancel(reason: .configurationChanged)
        var next = commandSettings.settings
        next.adopt(configuration)
        next.resetBuiltIns()
        guard let wheel = next.activate(next.activePreset, current: .init()),
              updateConfiguration({ $0.layoutWheel = wheel }) else { return false }
        commandSettings.update { $0 = next }
        scheduleConfigurationSave()
        return true
    }

    func activateNextWheelPreset() -> Bool {
        let settings = commandSettings.settings
        guard let index = settings.presets.firstIndex(where: { $0.id == settings.activePreset }) else { return false }
        return activateWheelPreset(settings.presets[(index + 1) % settings.presets.count].id)
    }
}

// MARK: - Saved Layouts: Apply and Undo on the current desktop

extension BetterTileModel {
    var availableDisplays: [DisplaySnapshot] { system.displays() }

    /// Badge rendering uses cached desktop state; Apply refreshes window and desktop observations.
    private func savedLayoutApplySnapshot(refresh: Bool, windows: [WindowSnapshot]? = nil) throws -> SavedLayoutApplySnapshot {
        guard !isShutDown, hasAccessibilityPermission else {
            throw SavedLayoutFileError(message: "Enable Accessibility to apply a Saved Layout.")
        }
        let visible = try windows ?? (refresh ? observeVisibleWindows() : observedRuleWindows)
        guard let observation = refresh ? system.refreshNativeDesktopObservation() : system.nativeDesktopObservation() else {
            throw SavedLayoutFileError(message: "macOS couldn’t identify the current desktop. Saved Layouts are paused.")
        }
        let displays = system.displays()
        let ready = Set(displays.filter { display in
            !isStabilizingSpace && !isTabbedBusy(on: display.id)
                && settlementTasks[display.id] == nil && activeBentoDrag == nil
                && !dragSnap.isGestureActive && !dividerResize.isDragging
                && observation.allowsAutomaticLayout(on: display.id)
        }.map(\.id))
        let allowed = visible.filter { rule(for: $0).allowsBentoParticipation && $0.constraints.isMovable }
        let known = (system as? AccessibilityWindowSystem)?.knownWindows() ?? visible
        let chrome = allTabbedOverlays.reduce(into: Set<Int>()) { $0.formUnion($1.windowNumbers) }
        let order = refresh ? (system as? any TabbedWindowSystem)?.stackingOrder(for: allowed, excluding: chrome) : nil
        return SavedLayoutApplySnapshot(observation: observation, displays: displays, windows: allowed,
            knownWindows: known, sessions: savedLayoutSessions(),
            generation: spaceStabilizationGeneration, isStable: !isStabilizingSpace, readyDisplays: ready,
            suspendedDisplays: Set(sessionStore.sessions.values.filter(\.automaticWritesSuspended).map(\.displayID)),
            tabbedPresentation: configuration.tabbedStripPresentation,
            followedLayouts: Dictionary(uniqueKeysWithValues: displays.compactMap { display in
                sessionStore.session(for: display.id)?.followed.map { (display.id, $0) }
            }), sessionOwners: Dictionary(uniqueKeysWithValues: displays.compactMap { display in
                sessionStore.session(for: display.id).map { (display.id, $0) }
            }), stackingOrder: order, workspaceBindingRevision: workspaceBindingRevision, closedWindowIDs: confirmedGoneWindowIDs)
    }

    /// A menu/shortcut target is refreshed on events and on the click, never while rendering.
    func refreshSavedLayoutActionTarget() {
        refreshSavedLayoutActionTarget(remembering: nil)
    }

    private func refreshSavedLayoutActionTarget(remembering displayID: DisplayID?) {
        // Share the connected IDs for this refresh only. Focus can move between
        // the original event and the menu update, so read the window again.
        let observation = system.nativeDesktopObservation()
        let connected = system.connectedDisplayIDs()
        if let displayID { rememberUserActionDisplay(displayID, connectedIDs: connected) }
        savedLayoutApplier?.updateUndoDesktops(observation, connected: connected)
        for (display, space) in observation?.currentSpaceByDisplay ?? [:] where observation?.fullscreenSpaceIDs.contains(space) == false {
            lastDesktops[display] = space
        }
        savedLayoutFollowingDisplayID = actionDisplayID(requiringUserAction: true, connectedIDs: connected)
        savedLayoutActionTargetName = savedLayoutFollowingDisplayID.flatMap { id in
            savedLayoutScreenName(id) ?? "Selected screen"
        }
    }

    var followedSavedLayout: FollowedLayout? { followedSavedLayout(on: nil) }

    /// Nil means the display in use.
    func followedSavedLayout(on displayID: DisplayID?) -> FollowedLayout? {
        guard let display = displayID ?? savedLayoutFollowingDisplayID,
              let session = sessionStore.session(for: display),
              session.nativeSpaceID == system.nativeDesktopObservation()?.currentSpace(on: display) else { return nil }
        return session.followed
    }

    func stopFollowingSavedLayout(on displayID: DisplayID? = nil) {
        guard let display = displayID ?? savedLayoutFollowingDisplayID, followedSavedLayout(on: display) != nil else { return }
        sessionStore.update(display) { $0.endFollowing() }
    }

    @discardableResult func applySavedLayoutAction(_ file: String, display requested: DisplayID? = nil,
                                                on expected: SavedLayoutDesktop? = nil, reviewed: SavedLayoutReview? = nil, selectedInSettings: Bool = false,
                                                hasWaited: Bool = false) -> Bool {
        invalidateMenuPanelFocusReplay()
        guard savedLayoutsEnabled else { statusMessage = Self.savedLayoutsOff; return false }
        guard let applier = savedLayoutApplier else { return false }
        if let reviewed {
            guard workspaceAvailable, reviewed.desktop == expected,
                  reviewed.generation == spaceStabilizationGeneration else { return false }
        }
        // A confirmed Dock preview, an explicit workspace selection and the
        // Layout Wheel name their own display. Other actions need a focused one.
        let selected = selectedInSettings && workspaceAvailable ? expected?.displayID : nil
        guard !selectedInSettings || selected != nil,
              let display = reviewed?.desktop.displayID ?? selected ?? requested ?? actionDisplayID(requiringUserAction: true),
              system.connectedDisplayIDs().contains(display) else {
            statusMessage = hasWaited ? SavedLayoutApplier.displayIsAway : "Focus an app window to apply a layout."
            savedLayoutActions.message = statusMessage; return false
        }
        do {
            // An Apply that had to wait goes back to its desktop by itself.
            if let expected, !hasWaited || reviewed != nil {
                guard expected.displayID == display, !defersWindowEventWork,
                      let observation = system.refreshNativeDesktopObservation(),
                      observation.currentSpace(on: display) == expected.spaceID,
                      observation.allowsAutomaticLayout(on: display) else { return false }
            }
            let document = try savedLayoutActions.load(file)
            if let reviewed, reviewed.document != document {
                statusMessage = SavedLayoutApplier.fileChanged
                return false
            }
            let arrival = hasWaited || applier.mustWait ? nil : applier.arrival(display) { [weak self] in
                self?.statusMessage = SavedLayoutApplier.cancelled
            }
            if arrival != nil || applier.mustWait {
                // The user is on the way to another desktop, and the layout is for that one.
                let place = arrival == nil ? applier.place(on: display) : nil
                let desktop = expected ?? place?.value, isKnown = arrival == nil && (expected != nil || place?.isKnown != false)
                // The same layout is already on its way. It stays the last one that the user chose.
                // A save, a restore or a capture that waits still follows.
                if isKnown, applier.isApplying(document, on: display, desktop: desktop) {
                    if [.apply, .undo].contains(applier.waitingRequest) { applier.dropNextAction() }
                    return true
                }
                // During a switch the provisional desktop can still be the one this Apply started on.
                // Only a confirmed match makes the second choice a duplicate.
                let repeatedOn = isKnown ? nil : applier.applyingDesktop(for: document, on: display)
                guard !isKnown || applier.canWait(for: desktop, on: display) else {
                    statusMessage = SavedLayoutApplier.desktopNotReady
                    savedLayoutActions.message = statusMessage
                    return false
                }
                statusMessage = nil
                applier.whenIdle(.apply, named: "“\(document.name)”", after: arrival ?? place?.answer { [weak self] in
                    self?.statusMessage = SavedLayoutApplier.cancelled
                }) { [weak self] arrived in
                    guard let self else { return }
                    guard arrived else { return applier.refuse(SavedLayoutApplier.unconfirmedDesktop, on: display) }
                    statusMessage = nil
                    let desktop = expected ?? place?.value ?? arrival?.desktop()
                    if let repeatedOn, desktop == repeatedOn { return }
                    if place != nil, !applier.canWait(for: desktop, on: display) { return applier.refuseToWait(on: display) }
                    goOnApplying(file, document, display: display, on: desktop, reviewed: reviewed, selectedInSettings: selectedInSettings)
                }
                return true
            }
            // A closed app must not open for a desktop that BetterTile does not have yet.
            if let notice = sessionArrival(of: expected) {
                statusMessage = nil
                applier.whenIdle(.apply, named: "“\(document.name)”", after: .init(check: notice, dropped: { [weak self] in
                    self?.statusMessage = SavedLayoutApplier.cancelled
                })) { [weak self] arrived in
                    guard let self else { return }
                    guard arrived else { return applier.refuse(SavedLayoutApplier.unconfirmedDesktop, on: display) }
                    goOnApplying(file, document, display: display, on: expected, reviewed: reviewed, selectedInSettings: selectedInSettings)
                }
                return true
            }
            savedLayoutActions.message = nil
            rememberUserActionDisplay(display)
            releaseDisplayChangeHoldForUserAction(on: display)
            savedLayoutActionFile = file
            applier.start(document, displayID: display, positions: .init(file: file, store: .init(files: savedLayoutActions.files)),
                          requiring: expected, reviewed: reviewed, hasWaited: true)
            refreshSavedLayoutActionTarget()
            return true
        } catch {
            statusMessage = hasWaited ? "This Saved Layout could not be opened."
                : "This Saved Layout could not be opened. Reload the library and try again."
            savedLayoutActions.message = statusMessage; savedLayoutActions.refresh(); return false
        }
    }

    /// The wait of an Apply is over. Only the layout that the user chose may open its apps.
    private func goOnApplying(_ file: String, _ document: SavedLayoutDocument, display: DisplayID, on desktop: SavedLayoutDesktop?,
                              reviewed: SavedLayoutReview?, selectedInSettings: Bool) {
        if let now = try? savedLayoutActions.load(file), now != document {
            statusMessage = SavedLayoutApplier.fileChanged
            savedLayoutActions.message = statusMessage
            return presentActionResult(succeeded: false, error: SavedLayoutApplier.fileChanged, displayID: display)
        }
        guard !applySavedLayoutAction(file, display: display, on: desktop, reviewed: reviewed,
                                     selectedInSettings: selectedInSettings, hasWaited: true) else { return }
        presentActionResult(succeeded: false, error: statusMessage ?? SavedLayoutApplier.reviewChanged, displayID: display)
    }

    func handleSavedLayoutShortcut(_ file: String) {
        guard configuration.keyboardShortcutsEnabled,
              savedLayoutActions.store.settings(for: file).shortcut != nil,
              savedLayoutShortcutProblem(file) == nil else { return }
        layoutWheel.cancel(reason: .shortcut)
        applySavedLayoutReportingRefusal(file)
    }

    /// A shortcut and the Layout Wheel have no page that shows a refusal.
    func applySavedLayoutReportingRefusal(_ file: String, display: DisplayID? = nil) {
        guard !applySavedLayoutAction(file, display: display) else { return }
        presentActionResult(succeeded: false, error: statusMessage, displayID: display ?? actionDisplayID())
    }

    /// Why macOS does not run this action's shortcut, if it refused it.
    func shortcutProblem(_ action: WindowAction) -> String? {
        configuration.keyboardShortcutsEnabled && shortcutFailures.contains(action) ? Self.shortcutNotRegistered : nil
    }

    private static let shortcutNotRegistered =
        "macOS could not register this shortcut. It may be in use. Choose another shortcut."

    func savedLayoutShortcutProblem(_ file: String) -> String? {
        guard savedLayoutsEnabled, let key = savedLayoutActions.store.settings(for: file).shortcut else { return nil }
        return SavedLayoutShortcutPolicy.conflict(key, configuration: configuration,
            layouts: savedLayoutActions.store.values, excluding: file, names: savedLayoutActions.names)
            ?? (savedLayoutShortcutFailures.contains(file) ? Self.shortcutNotRegistered : nil)
    }

    @discardableResult func setSavedLayoutActions(_ file: String, _ value: SavedLayoutActionSettings) -> Bool {
        if let key = value.shortcut, let conflict = SavedLayoutShortcutPolicy.conflict(key,
            configuration: configuration, layouts: savedLayoutActions.store.values, excluding: file, names: savedLayoutActions.names,
            commands: commandShortcuts, commandTitle: commands.title, switcher: switcherTrigger), key != savedLayoutActions.store.settings(for: file).shortcut {
            savedLayoutActions.message = conflict; return false
        }
        let saved = savedLayoutActions.store.set(file, value)
        savedLayoutActions.message = saved ? nil : savedLayoutActions.store.message ?? "This shortcut cannot be used. Choose another shortcut."
        return saved
    }

    func refreshSavedLayoutActions() {
        workspaceShortcutChanged?()
        displayTriggerRuntime?.pruneRuns()
        let values = savedLayoutActions.activeSettings
        let named = values.compactMapValues(\.shortcut).filter { file, key in
            savedLayoutActions.entries.contains { $0.file == file }
                && SavedLayoutShortcutPolicy.conflict(key, configuration: configuration,
                    layouts: values, excluding: file, names: savedLayoutActions.names) == nil
        }
        // Conflicts introduced by an external file are visible on both pages and dispatch neither action.
        let bindings = configuration.shortcuts.map { binding in
            var binding = binding
            if let key = binding.shortcut, values.values.contains(where: { $0.shortcut.map { SavedLayoutShortcutPolicy.same(key, $0) } == true }) {
                binding.shortcut = nil
            }
            return binding
        }
        shortcuts.isEnabled = runsActionRegistration && configuration.keyboardShortcutsEnabled
        let commandKeys = commandShortcuts.filter { commandConflict($0.key, $0.value) == nil }
            .map { (Self.commandShortcutPrefix + $0.key.id, $0.value) }
        shortcuts.update(bindings: bindings, named: runsActionRegistration ? named.merging(commandKeys) { file, _ in file } : [:])
        savedLayoutShortcutFailures = shortcuts.failedNamedBindings
        layoutWheel.savedLayouts = savedLayoutActions.wheelEntries.map { .init(file: $0.file, name: $0.name) }
        if let conflict = values.keys.sorted().compactMap({ savedLayoutShortcutProblem($0) }).first {
            savedLayoutActions.message = conflict; statusMessage = conflict
        }
        refreshSavedLayoutActionTarget()
    }

    func settingsSavedLayoutApplyStarted() { savedLayoutActionFile = nil }

    func navigateSavedLayoutWheel(_ command: LayoutWheelCommand, target: LayoutWheelTarget) {
        if !savedLayoutsEnabled, command.needsSavedLayouts {
            commands.refuse(.action(.savedLayoutsMenu), Self.savedLayoutsOff, .wheel(target))
            return
        }
        switch command {
        case .moreSavedLayouts:
            savedLayoutActions.refresh()
            showSavedLayoutChooser(Array(savedLayoutActions.wheelEntries.dropFirst(5)), target.displayID)
        case .moreLayoutChoices:
            let options = configuration.layoutWheel.group(at: .bottomLeft).options.compactMap { $0 }
            SavedLayoutActionMenu.show(options.map { command in
                (LayoutWheelSlot(command: command).label, { [weak self] in self?.performLayoutWheel(command, for: target) })
            })
        default: break // A category is navigation only; release applies nothing.
        }
    }

    func configureSavedLayoutApply() {
        let applier = SavedLayoutApplier(snapshot: { [weak self] in
                guard let self else { throw CancellationError() }
                return try self.savedLayoutApplySnapshot(refresh: true)
            }, commit: { [weak self] plan, desktop, snapshot, isCurrent in
                guard let self else { return false }
                let committed = await self.commitSavedLayout(plan, desktop: desktop, snapshot: snapshot, isCurrent: isCurrent)
                self.returnToAdaptive(snapshot.adaptiveSources)
                return committed
            })
        applier.workspaceBindingsAreCurrent = { [weak self] ids, revision in
            self?.workspaceBindingsAreCurrent(ids, asOf: revision) == true
        }
        applier.appGroupsStore = appGroupsStore
        // A retired desktop can return on reconnect. Keep its Undo and
        // remembered slots until the store forgets that desktop.
        applier.retainedDesktops = { [weak self] in self?.sessionStore.retainedNativeDesktops ?? [] }
        applier.committedSession = { [weak self] desktop in
            guard let session = self?.sessionStore.session(for: desktop.displayID),
                  session.nativeSpaceID == desktop.spaceID else { return nil }
            return session.id
        }
        applier.focusPlannedTab = { [weak self] in self?.focusPlannedTab(of: $0, on: $1) }
        applier.prepareAppGroups = { [weak self] in await self?.appGroupsLoadTask?.value }
        applier.placementSnapshot = { [weak self] in
            guard let self else { throw CancellationError() }
            return try self.savedLayoutApplySnapshot(refresh: false)
        }
        applier.destinationSnapshot = { [weak self] in
            guard let self, let observation = self.system.refreshNativeDesktopObservation() else { throw CancellationError() }
            var state = try self.savedLayoutApplySnapshot(refresh: false)
            state.observation = observation
            return state
        }
        applier.feedback = { [weak self] in self?.presentSavedLayoutResult($0) }
        applier.currentDisplayID = { [weak self] in self?.actionDisplayID() }
        applier.displayName = { [weak self] id, displays in
            savedLayoutDisplayName(id, among: displays) { self?.savedLayoutScreenName($0) }
        }
        applier.pause = { [clock] in try await clock.sleep(for: $0) }
        applier.isInteracting = { [weak self] in self?.isPointerHoldingWindow == true }
        applier.endFocusMode = { [weak self, clock] display in
            self?.endFocusMode(on: display)
            for _ in 0..<20 where self?.isInFocusMode(display) == true || self?.focusRestores[display] != nil {
                guard (try? await clock.sleep(for: .milliseconds(100))) != nil else { return }
            }
        }
        applier.focusAppsInDock = { [weak self] in self?.focusAppsInDock(on: $0) ?? [] }
        applier.isPointerDown = { [weak self] in self?.primaryButtonIsPressed() == true }
        applier.reservesOtherOwnerWindow = { [weak self] window in self?.reservesPaneOwnerWindow(window) ?? true }
        applier.didFinish = { [weak self] in
            guard let self else { return }
            savedLayoutRequests = [:]
            fittedSavedLayoutPanes = [:]
            // Saved Layouts went off during a workspace restore or an Undo.
            if !savedLayoutsEnabled { sessionStore.endFollowing() }
            schedulePendingWindowEvents()
            if tabbedNeedsFocusRefresh { handleTabbedFocus() }
        }
        applier.arrival = { [weak self] display, dropped in
            var picked: SavedLayoutDesktop?
            return self?.arrival(on: display) { [weak self] in
                guard let self, let display else { return }
                // Apply finds the desktop beside a full-screen app itself.
                picked = fullScreenDisplays.contains(display) ? nil : shownDesktop(on: display)
            }.map { .init(check: $0, dropped: dropped, desktop: { picked }) }
        }
        applier.userArrival = { [weak self] in self?.arrival(on: $0, isWaiting: true, isHere: $1) }
        applier.userOvertakes = { [weak self] in self?.workspaceRuntime?.userOvertakes(on: $0) }
        savedLayoutApplier = applier
        if savedLayoutsEnabled { startSavedLayouts(applier) }
    }

    /// App Groups need the list of installed apps, and the display bindings
    /// follow the displays. Both run only while Saved Layouts is on.
    private func startSavedLayouts(_ applier: SavedLayoutApplier) {
        let groups = appGroupsStore
        applier.isLoadingAppGroups = true
        appGroupsLoadTask = Task { @MainActor [weak self, weak applier] in
            await groups.load()
            guard !Task.isCancelled else {
                if self?.savedLayoutsEnabled != true { groups.releaseApplications() }
                return
            }
            applier?.appGroupsDidLoad()
        }
        configureDisplayTriggers(applier)
    }

    var savedLayoutsEnabled: Bool { savedLayoutActions.isEnabled }

    /// Turns Saved Layouts on or off. Off stops the file watcher, the display
    /// triggers, the app list, the shortcuts and the menus. It deletes nothing.
    func setSavedLayoutsEnabled(_ enabled: Bool) {
        guard enabled != savedLayoutsEnabled, !isShutDown else { return }
        featureDefaults?.set(enabled, forKey: Self.savedLayoutsKey)
        guard let applier = savedLayoutApplier else { savedLayoutActions.setEnabled(enabled); return }
        if enabled {
            savedLayoutActions.setEnabled(true)
            // The current displays are the starting point, so no binding fires now.
            startSavedLayouts(applier)
            if watchesSavedLayouts { savedLayoutActions.start() }
            return
        }
        displayTriggerRuntime?.stop()
        // Its cancelled task still ends, and must not offer Apply after this.
        displayTriggerRuntime?.notice = { _ in }
        displayTriggerRuntime = nil
        for display in pillsThatApply { automaticResultPills[display]?.hide() }
        pillsThatApply = []
        applier.cancelSavedLayout()
        appGroupsLoadTask?.cancel()
        appGroupsLoadTask = nil
        applier.isLoadingAppGroups = false
        appGroupsStore.releaseApplications()
        // The windows stay where they are. New windows no longer join a layout.
        // A workspace restore or an Undo commits only to the session it started
        // from, so following ends when that run does.
        if !applier.isRestoring { sessionStore.endFollowing() }
        savedLayoutActionFile = nil
        savedLayoutActions.setEnabled(false)
    }

    private func configureDisplayTriggers(_ applier: SavedLayoutApplier) {
        let runtime = DisplayTriggerRuntime(applier: applier, initial: DisplayFingerprintReader.current().map(\.fingerprint))
        let files = SavedLayoutFiles.standard
        let triggerStore = displayTriggerStore
        runtime.triggers = { [weak self] in self?.hasAccessibilityPermission == true ? triggerStore.document.triggers : [] }
        runtime.retainedLayoutFiles = { [weak self] in
            guard let self, triggerStore.loadError == nil,
                  let files = self.savedLayoutActions.knownLibraryFiles else { return nil }
            return files.union(triggerStore.document.triggers.map(\.layoutFile))
        }
        runtime.liveDisplays = { DisplayFingerprintReader.current() }
        runtime.isScreenLocked = {
            Self.isLockApplication(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        }
        runtime.loadLayout = { file in
            guard DisplayTriggerDocument.isValidLayoutFile(file) else { return nil }
            return try SavedLayoutValidator.decode(files.read(files.directory.appendingPathComponent(file)))
        }
        runtime.isDisplayChangeHeld = { [weak self] _ in self?.isHoldingDisplayChange ?? true }
        runtime.isReady = { [weak self] id in
            guard let self else { return false }
            return !self.isHoldingDisplayChange && !self.isStabilizingSpace && !self.isTabbedBusy(on: id) && self.settlementTasks[id] == nil
        }
        runtime.isInteracting = { [weak self] in
            guard let self else { return false }
            return self.activeBentoDrag != nil || self.dragSnap.isGestureActive || self.dividerResize.isDragging
                || self.layoutWheel.isOpen || NSEvent.pressedMouseButtons != 0
        }
        runtime.observeFrames = { [weak self] displays in
            guard let self, let windows = try? self.observeVisibleWindows() else { return nil }
            return Dictionary(uniqueKeysWithValues: windows.filter { displays.contains($0.displayID) && $0.isEligible && !$0.isFloating }
                .map { ($0.id, $0.frame) })
        }
        runtime.notice = { [weak self] in self?.presentAutomaticNotice($0) }
        displayTriggerRuntime = runtime
    }

    private func presentAutomaticNotice(_ notice: DisplayTriggerNotice) {
        statusMessage = notice.detail
        showAutomaticPill(.layoutResult(title: notice.title, detail: notice.detail, kind: notice.kind, actions: notice.actions),
                          displayID: notice.displayID, applies: !notice.actions.isEmpty)
    }

    private func showAutomaticPill(_ feedback: ResultPillFeedback, displayID: DisplayID?, applies: Bool = false) {
        lastActionFeedback = feedback
        let displays = system.displays()
        guard let display = displayID.flatMap({ id in displays.first { $0.id == id } })
                ?? displays.first(where: \.isMain) ?? displays.first else { return }
        if applies { pillsThatApply.insert(display.id) } else { pillsThatApply.remove(display.id) }
        // A suppressed pill still replaces the older one on its display.
        guard resultPillsShow(feedback.kind) else { automaticResultPills[display.id]?.hide(); return }
        let controller = automaticResultPills[display.id] ?? resultPillFactory()
        automaticResultPills[display.id] = controller
        controller.overlayAppearance = configuration.overlayAppearance
        controller.show(feedback, on: display)
    }

    /// The sessions as Saved Layouts reads them: process-local state, never saved.
    func savedLayoutSessions() -> [DisplayID: SavedLayoutSession] {
        sessionStore.sessions.mapValues { session in
            if let state = session.tabbedState, session.mode == .tabbed { return .tabbed(state) }
            guard session.mode == .bento else { return .manual }
            var state = session.bentoState
            // Before its first pane, Adaptive still has a gap for the next one.
            if state.root == nil { state.metrics.paneGap = session.paneGap(configured: paneGapForLayout) }
            return .bento(state)
        }
    }

    private func presentSavedLayoutResult(_ result: SavedLayoutFeedback) {
        statusMessage = result.detail
        var actions: [ResultPillAction] = []
        if result.isApply, savedLayoutApplier != nil {
            if result.offersUndo {
                let display = result.displayID
                actions.append(.init(title: "Undo", accessibilityLabel: "Undo the last Saved Layout") { [weak self] in
                    self?.savedLayoutApplier?.startUndo(displayID: display)
                })
            }
            actions.append(.init(title: "Details", accessibilityLabel: "Show Saved Layout details in Settings") { [weak self] in
                self?.requestedSettingsDestination = .savedLayouts
                self?.openSettings()
            })
        }
        let feedback = ResultPillFeedback.layoutResult(title: result.title, detail: result.detail, kind: result.kind, actions: actions)
        if result.automatic {
            showAutomaticPill(feedback, displayID: result.displayID)
        } else {
            // Apply can take seconds, so its action opens with its result.
            beginHaloForCommand()
            presentActionResult(succeeded: result.kind == .success, feedback: feedback, displayID: result.displayID)
        }
    }

    /// An app can report a new position before its size, or a rounded size
    /// before its position. An unrelated frame can be a user's change.
    private static func awaitingSavedFrame(_ frame: BTRect, from old: BTRect, to target: BTRect) -> Bool {
        guard !frame.approximatelyEquals(target, tolerance: 2) else { return false }
        if frame.approximatelyEquals(old, tolerance: 2)
            || frame.approximatelyEquals(BTRect(origin: target.origin, size: old.size), tolerance: 2) { return true }
        guard !SteppedSizeAcceptance.keepsPlace(requested: target, actual: frame) else { return false }
        let sizeFirst = BTRect(origin: old.origin, size: target.size)
        return SteppedSizeAcceptance.evaluate(requested: sizeFirst, actual: frame, allowsGrowth: true) != .rejected
    }

    /// Another window can finish rounding its size while we wait. Do not
    /// use this tolerance to undo a resize after the window has settled.
    private static func isSavedSizeAdjustment(_ frame: BTRect, after seen: BTRect, at target: BTRect) -> Bool {
        func fits(_ actual: BTRect, _ request: BTRect) -> Bool {
            SteppedSizeAcceptance.evaluate(requested: request, actual: actual, allowsGrowth: true) != .rejected
        }
        return fits(seen, target) && fits(frame, target) && fits(frame, seen)
    }

    private func commitSavedLayout(_ plan: SavedLayoutApplyPlan, desktop: SavedLayoutDesktop,
                                   snapshot: SavedLayoutApplySnapshot,
                                   isCurrent: @escaping () -> Bool) async -> Bool {
        guard isCurrent(), let display = snapshot.displays.first(where: { $0.id == desktop.displayID }) else { return false }
        let startsFollowing: Bool
        if case .start = snapshot.followingIntent { startsFollowing = true } else { startsFollowing = false }
        let current = sessionStore.session(for: desktop.displayID)
        if startsFollowing || current?.followed != nil, let owners = snapshot.sessionOwners {
            let previous = owners[desktop.displayID]
            // Return bookkeeping cannot change this proposal's pane policy.
            var previousTabbed = previous?.tabbedState
            var currentTabbed = current?.tabbedState
            previousTabbed?.clearReturnSlots()
            currentTabbed?.clearReturnSlots()
            guard previous?.id == current?.id, previous?.mode == current?.mode,
                  previous?.bentoState == current?.bentoState, previousTabbed == currentTabbed,
                  previous?.followed == current?.followed else { return false }
        }
        var session = current ?? sessionStore.activate(
            displayID: desktop.displayID, windowIDs: [], focusedWindowID: nil,
            defaultMode: configuration.defaultLayoutMode, reuseActiveWhenUnmatched: false, nativeSpaceID: desktop.spaceID,
            displayIdentifier: display.persistentIdentifier, carryOver: configuration.keepsDesktopLayoutsAcrossDisplays).session
        if current == nil { finishDesktopRestoration(session) }
        let owner = session
        let sessionID = session.id
        let recoveryOwner = session
        let displayToken = displayChangeHold.token
        let rollbackFailureGenerations = Dictionary(uniqueKeysWithValues: plan.placements.map {
            ($0.windowID, coordinator.rollbackWriteFailureGeneration(for: $0.windowID))
        })
        var restorationWriteFailed = false
        var placements = plan.placements
        var required: Set<WindowID>?
        if case let .tabbed(state) = plan.targetSession {
            let overrides = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
            guard let proposed = try? state.placements(in: display.visibleFrame, windows: snapshot.windows) else { return false }
            let floats = placements.filter { !state.windowIDs.contains($0.windowID) }
            placements = requestingSteppedLengths(proposed.map {
                Placement(windowID: $0.windowID, frame: overrides[$0.windowID] ?? $0.frame)
            }) + floats
            required = Set(state.selectedWindowIDs).union(floats.map(\.windowID))
        }
        // An extra window that already fits its added pane has no placement, but the new tree holds it.
        let added = plan.extras.compactMap { $0.value == .addedAsPane ? $0.key : nil }
        let ids = Set(placements.map(\.windowID)).union(plan.assignments.values).union(added)
        let participants = Dictionary(uniqueKeysWithValues: snapshot.windows.filter { ids.contains($0.id) }.map { ($0.id, $0) })
        // Recovery after a hold restores only this transaction's windows that
        // started on the target display. A window pulled in from another
        // display keeps its Apply frame: its old frame belongs to that display.
        let localParticipants = participants.filter {
            snapshot.requestedTransfers[$0.key] == nil && $0.value.displayID == desktop.displayID
        }
        let requestedFrames = Dictionary(placements.filter { localParticipants[$0.windowID] != nil }
            .map { ($0.windowID, [$0.frame]) }) { first, _ in first }
        // Cancellation can revoke permission to continue while recovery is
        // still necessary. Neither path may write through a rebound handle.
        let restoreRevision = snapshot.workspaceBindingRevision
        let bindingsIntact = { @MainActor in
            guard self.validateSavedLayoutBindings(ids, asOf: restoreRevision) else {
                self.savedLayoutApplier?.precommitRefusal = .windowsChanged
                return false
            }
            return true
        }
        var acceptedFrames: [WindowID: BTRect] = [:]
        func handOffToDisplayRefresh() -> Bool {
            guard self.displayChangeHold.token != displayToken, !restorationWriteFailed, bindingsIntact(),
                  rollbackFailureGenerations.allSatisfy({ self.coordinator.rollbackWriteFailureGeneration(for: $0.key) == $0.value }),
                  self.sessionStore.isCurrent(sessionID, revision: recoveryOwner.revision, on: desktop.displayID),
                  !recoveryOwner.automaticWritesSuspended else { return false }
            var written = requestedFrames
            for (id, frame) in acceptedFrames where localParticipants[id] != nil { written[id, default: []].append(frame) }
            self.retainDisplayHoldRecovery(owner: recoveryOwner,
                frames: localParticipants.mapValues(\.frame), written: written, reference: display.frame,
                restoreRevision: restoreRevision, didRecoverDisplay: snapshot.didRecoverDisplay)
            self.savedLayoutApplier?.precommitRefusal = .displayChanged
            if !self.isHoldingDisplayChange { self.recoverAfterDisplayChange() }
            return true
        }
        var validatedParticipants: [WindowSnapshot] = []
        // Closures nested in `recover` read this through a main-actor closure. Swift 6.3
        // wrongly treats a direct capture of the variable there as task-isolated.
        let currentValidatedParticipants = { @MainActor in validatedParticipants }
        let currentPlacements = { @MainActor in placements }
        let readParticipants = { @MainActor in
            try self.system.cachedVisibleWindows(refreshing: ids) ?? self.observeVisibleWindows()
        }
        let ownerMatchesObservation = { @MainActor [weak self] (visible: [WindowSnapshot], observation: NativeDesktopObservation?) in
            guard snapshot.sessionIsAvailable(), let self, self.displayChangeAllowsLayout(on: desktop.displayID),
                  !snapshot.isAutomatic || !self.isHoldingDisplayChange,
                  !self.isShutDown, self.hasAccessibilityPermission, !self.isStabilizingSpace,
                  self.sessionStore.session(for: desktop.displayID)?.equalsIgnoringTabbedReturns(owner) == true,
                  self.system.workArea(for: desktop.displayID) == display.visibleFrame,
                  let observation,
                  observation.currentSpace(on: desktop.displayID) == desktop.spaceID,
                  observation.allowsAutomaticLayout(on: desktop.displayID), participants.count == ids.count,
                  bindingsIntact() else { return false }
            // Participant snapshots may carry an older native classification.
            // Reclassify only these windows with the observation taken after their reads.
            let coherent = observation.windowsOnCurrentSpaces(visible.filter { ids.contains($0.id) })
            validatedParticipants = coherent
            // Fresh public visibility is required even if a cached AX handle still resolves.
            return ids.allSatisfy { id in
                guard let before = participants[id], let now = coherent.first(where: { $0.id == id }),
                      now.processIdentifier == before.processIdentifier, now.bundleIdentifier == before.bundleIdentifier,
                      now.isEligible, !now.isFloating,
                      now.constraints.isMovable, self.rule(for: now).allowsBentoParticipation else { return false }
                if let transfer = snapshot.requestedTransfers[id] {
                    guard !transfer.reusesExistingWindow
                        || !SavedLayoutRequestedTransfer.isPaneMember(id, in: self.savedLayoutSessions()[transfer.source.displayID]) else { return false }
                    return transfer.permits(now, observation: observation, displays: self.system.displays())
                }
                let membership = observation.windowMembership[id] ?? []
                return now.displayID == desktop.displayID && (membership.isEmpty || membership == [desktop.spaceID])
            }
        }
        let transactionIsAvailable = { @MainActor in
            snapshot.sessionIsAvailable() && self.displayChangeAllowsLayout(on: desktop.displayID)
                && (!snapshot.isAutomatic || !self.isHoldingDisplayChange)
        }
        let ownerIsCurrent = { @MainActor in
            guard transactionIsAvailable(), !self.isShutDown, self.hasAccessibilityPermission, !self.isStabilizingSpace,
                  let visible = try? readParticipants(),
                  let observation = self.system.refreshNativeDesktopObservation() else { return false }
            return ownerMatchesObservation(visible, observation)
        }
        // Read participants before the forced refresh: a full-inventory fallback
        // can itself observe an endpoint Space change. isCurrent then refreshes
        // destination state; use the latest cached observation to authorize writes.
        let valid = { @MainActor in
            guard transactionIsAvailable(), !self.isShutDown, self.hasAccessibilityPermission, !self.isStabilizingSpace,
                  let visible = try? readParticipants(),
                  isCurrent(), let observation = self.system.nativeDesktopObservation() else { return false }
            // Restore requires positive membership on every forward check.
            // Recovery uses ownerIsCurrent and its independent frame guard.
            if let reviewed = snapshot.reviewedWorkspaceIDs {
                guard ids.isSubset(of: reviewed),
                      reviewed.allSatisfy({ observation.windowMembership[$0] == [desktop.spaceID] }) else { return false }
            }
            return ownerMatchesObservation(visible, observation)
        }
        let reviewedOccupantsMatch = { @MainActor (visible: [WindowSnapshot]) in
            guard let reviewed = snapshot.reviewedWorkspaceIDs else { return true }
            guard ids.isSubset(of: reviewed), isCurrent(),
                  let observation = self.system.nativeDesktopObservation(),
                  reviewed.allSatisfy({ observation.windowMembership[$0] == [desktop.spaceID] }),
                  ownerMatchesObservation(visible, observation) else { return false }
            let eligible = observation.windowsOnCurrentSpaces(visible).filter {
                $0.displayID == desktop.displayID && self.isWorkspaceLayoutWindow($0)
            }
            return Set(eligible.map(\.id)) == reviewed
        }
        guard session.nativeSpaceID == desktop.spaceID, valid() else { return false }
        let displayDestinations = snapshot.requestedTransfers.mapValues { $0.destination.displayID }
        let rollbackDisplays = snapshot.requestedTransfers.mapValues { $0.source.displayID }
        let baseline = Dictionary(uniqueKeysWithValues: snapshot.windows.map { ($0.id, $0.frame) })
        coordinator.earlierFrames = snapshot.undoneSession == nil ? baseline
            : Dictionary(uniqueKeysWithValues: plan.placements.map { ($0.windowID, $0.frame) })
        defer { coordinator.earlierFrames = [:] }
        var ownedGenerations: [WindowID: UInt64] = [:]
        let ownsMutations = { @MainActor in
            ownedGenerations.allSatisfy {
                self.coordinator.mutationGeneration(for: $0.key) == $0.value
            }
        }
        /// Automatic writes wait after an incomplete rollback. An Apply reports it once, with its own
        /// result, because its next try can still place the windows.
        let pauseWrites = { @MainActor (error: String) in
            if snapshot.reviewedWorkspaceIDs == nil {
                self.sessionStore.suspendAutomaticWrites(sessionID: sessionID, on: desktop.displayID)
            } else {
                self.suspendAutomaticBentoWrites(displayID: desktop.displayID, sessionID: sessionID,
                    error: error, surfaceFailure: snapshot.sessionIsAvailable())
            }
        }
        // An app can answer one write in two parts: the place first, or the size first. In between, the place and
        // the size come from two frames that Apply knows.
        func isPartOfReply(_ frame: BTRect, between known: [BTRect]) -> Bool {
            known.contains { SteppedSizeAcceptance.keepsPlace(requested: $0, actual: frame) } && known.contains {
                abs($0.size.width - frame.size.width) <= 2 && abs($0.size.height - frame.size.height) <= 2
            }
        }
        // Escape can arrive between the first read of a frame and the
        // next read. Only this placement can explain a partial reply.
        var outstandingReplies: [WindowID: BTRect] = [:]
        var pointerDuringReplies = false
        func recover() async {
            if handOffToDisplayRefresh() { return }
            // A closed window can fail coordinator preflight before it calls the per-write validator.
            let intact = bindingsIntact(), placements = currentPlacements()
            // Without a write, no window has to go back, and the earlier layout stays in charge.
            guard !placements.isEmpty else { return }
            guard intact else {
                pauseWrites("Saved Layout could not restore all previous frames.")
                return
            }
            let requested = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
            let accepted = acceptedFrames
            // This synchronous restoration allocates its own new generations.
            // Check the checkpoint once; revalidate the owner and physical
            // frames before every write, including restoration's own writes.
            let stillOwnsMutations = ownsMutations()
            let beforeRollback = ownedGenerations
            let replies = outstandingReplies
            var pointerWasDown = pointerDuringReplies
            let canRestore = {
                if self.primaryButtonIsPressed() { pointerWasDown = true }
                guard ownerIsCurrent(), self.activeBentoDrag == nil, !self.dragSnap.isGestureActive,
                      !self.dividerResize.isDragging, stillOwnsMutations else { return false }
                let current = currentValidatedParticipants()
                // A physical move does not allocate a coordinator generation. Keep that newer frame.
                return ids.allSatisfy { id in
                    guard let frame = current.first(where: { $0.id == id })?.frame else { return false }
                    if !pointerWasDown, let seen = replies[id], let from = baseline[id], let to = requested[id],
                       Self.awaitingSavedFrame(seen, from: from, to: to),
                       Self.awaitingSavedFrame(frame, from: from, to: to)
                        || SteppedSizeAcceptance.evaluate(requested: to, actual: frame, allowsGrowth: true) != .rejected { return true }
                    return requested[id]?.approximatelyEquals(frame, tolerance: 2) == true
                        || accepted[id]?.approximatelyEquals(frame, tolerance: 2) == true
                        || baseline[id]?.approximatelyEquals(frame, tolerance: 2) == true
                        || !pointerWasDown && beforeRollback[id] != self.coordinator.mutationGeneration(for: id)
                            && isPartOfReply(frame, between: [requested[id], accepted[id], baseline[id]].compactMap(\.self))
                }
            }
            let restore = placements.compactMap { placement in
                baseline[placement.windowID].map { Placement(windowID: placement.windowID, frame: $0) }
            }
            let failures = ids.map { ($0, self.coordinator.frameWriteFailureGeneration(for: $0)) }
            let rollback = self.coordinator.applyPlacements(restore, recordHistory: false, displayDestinations: rollbackDisplays, revalidateBeforeEachWrite: true, validating: canRestore)
            restorationWriteFailed = failures.contains { self.coordinator.frameWriteFailureGeneration(for: $0.0) != $0.1 }
            if rollback.isApplied {
                // The last validator has already read the frames. A pending reply
                // can still show a rounded size from an earlier pass. Only read
                // here, so that a completed return does not leave a stale Undo.
                for _ in 0..<3 {
                    guard currentValidatedParticipants().contains(where: { window in
                        baseline[window.id]?.approximatelyEquals(window.frame, tolerance: 2) == false
                    }) else { break }
                    do { try await Task { [clock] in try await clock.sleep(for: .milliseconds(50)) }.value }
                    catch { break }
                    guard ownerIsCurrent() else { break }
                }
            }
            if !rollback.isApplied, !handOffToDisplayRefresh() {
                pauseWrites("Saved Layout could not restore all previous frames.")
            }
        }
        // A window that keeps a larger size than its pane, or its old place, decides how the next try plans.
        coordinator.resetRefusedSizes()
        let failedWrites = Dictionary(uniqueKeysWithValues: ids.map { ($0, coordinator.frameWriteFailureGeneration(for: $0)) })
        /// - Parameter restored: The coordinator already put the windows back, so only its own evidence counts.
        let noteRefusals = { @MainActor (restored: Bool) in
            guard let applier = self.savedLayoutApplier else { return }
            let current = restored ? [] : (try? self.observeVisibleWindows()) ?? []
            for placement in currentPlacements() {
                let id = placement.windowID
                if required?.contains(id) != false, self.coordinator.frameWriteFailureGeneration(for: id) != failedWrites[id] {
                    applier.failedWindows.insert(id)
                    continue
                }
                let frame = current.first(where: { $0.id == id })?.frame
                if let size = frame?.size ?? self.coordinator.refusedSizes[id] {
                    let kept = BTSize(width: size.width > placement.frame.size.width + 2 ? size.width : 0,
                                      height: size.height > placement.frame.size.height + 2 ? size.height : 0)
                    if kept != .zero { applier.refusedSizes[id] = kept; continue }
                }
                if let frame, baseline[id]?.approximatelyEquals(frame, tolerance: 2) == true,
                   !SteppedSizeAcceptance.keepsPlace(requested: placement.frame, actual: frame) { applier.unmovedWindows.insert(id) }
            }
        }
        // Compare only before this transaction's first write. Settlement must accept
        // the transaction's own new frames, and a refusal must preserve the older Undo.
        guard let beforeWrite = try? observeVisibleWindows(forRestore: snapshot.reviewedWorkspaceIDs != nil) else { return false }
        guard reviewedOccupantsMatch(beforeWrite) else {
            savedLayoutApplier?.precommitRefusal = .windowsChanged
            return false
        }
        // A pane that already fits needs no write. A new plan must not overwrite a move
        // that happened before the first write either. An earlier try can still get a reply.
        var panes = Set<WindowID>()
        if case let .bento(state) = plan.targetSession { panes = Set(state.root?.windowIDs ?? []) }
        let written = Set(placements.map(\.windowID))
        var inPlace = baseline.filter { ids.contains($0.key) && panes.contains($0.key) && !written.contains($0.key) }
        func isEarlierReply(_ window: WindowSnapshot, from settled: BTRect) -> Bool {
            guard let earlier = savedLayoutRequests[window.id],
                  !earlier.approximatelyEquals(settled, tolerance: 2) else { return false }
            return window.frame.approximatelyEquals(earlier, tolerance: 2)
                || !pointerDuringReplies && (Self.awaitingSavedFrame(window.frame, from: settled, to: earlier)
                    || SteppedSizeAcceptance.evaluate(requested: earlier, actual: window.frame, allowsGrowth: true) != .rejected)
        }
        // A failed write to another window can lead to a retry. Check the previous
        // fitted frames too, before a new plan can treat a move as its starting point.
        let previouslyFitted = fittedSavedLayoutPanes
        if savedLayoutApplier?.isApplyingLayout(on: desktop.displayID) == true { fittedSavedLayoutPanes = inPlace }
        var changedBeforeWrite = false
        for participant in participants.values {
            guard let window = beforeWrite.first(where: { $0.id == participant.id }) else { changedBeforeWrite = true; continue }
            if let settled = previouslyFitted[window.id] ?? inPlace[window.id],
               !window.frame.approximatelyEquals(settled, tolerance: 2), !isEarlierReply(window, from: settled) {
                savedLayoutApplier?.precommitRefusal = .beforeWrite("A window moved, so the layout stopped.", retry: false)
                return false
            }
            if !window.frame.approximatelyEquals(participant.frame, tolerance: 2) { changedBeforeWrite = true }
        }
        if changedBeforeWrite {
            savedLayoutApplier?.precommitRefusal = .beforeWrite("A window kept moving, so nothing was changed.")
            return false
        }
        // Restore puts each window back where it was. An app that keeps its own size
        // there, such as one with a largest width, is no reason to undo the desktop.
        // Apply can place any app. It accepts a smaller size in the pane, and plans once more
        // for an app that stays larger before it accepts that size too.
        let acceptsLarger = snapshot.reviewedWorkspaceIDs != nil || snapshot.acceptsKeptSizes
        let acceptsSize = { (requested: BTRect, actual: BTRect) in
            SteppedSizeAcceptance.evaluate(requested: requested, actual: actual, allowsGrowth: true) != .rejected
                || SteppedSizeAcceptance.keepsPlace(requested: requested, actual: actual)
                    && (acceptsLarger || actual.size.width <= requested.size.width + 2 && actual.size.height <= requested.size.height + 2)
        }
        var outcome = WindowMutationOutcome.applied
        var keepsLargerSize = false
        var restoreFirstPass = false
        switch plan.targetSession {
        case let .tabbed(state):
            let selected = required ?? []
            // Background tabs are best effort. Their frames count for recovery only,
            // never for deciding whether the selected tabs and floats fit.
            var recoveryFrames: [WindowID: (frame: BTRect, generation: UInt64)] = [:]
            let noteUnmoved: @MainActor (WindowID, BTRect, BTRect, BTRect) -> Void = { id, requested, before, actual in
                guard selected.contains(id), actual.approximatelyEquals(before, tolerance: 2),
                      !SteppedSizeAcceptance.keepsPlace(requested: requested, actual: actual) else { return }
                self.savedLayoutApplier?.unmovedWindows.insert(id)
            }
            // An app can move a window that is larger than its pane back, so that it stays on the display.
            // The window then still covers its pane. A frame that does not is no evidence of that.
            func movedOntoDisplay(_ frame: BTRect, from pane: BTRect) -> Bool {
                func fits(_ start: Double, _ end: Double, _ asked: Double, _ askedEnd: Double, _ limit: Double, _ limitEnd: Double) -> Bool {
                    abs(start - asked) <= 2 || start < asked && start >= limit - 2 && end >= askedEnd - 2 && end <= limitEnd + 2
                }
                return !SteppedSizeAcceptance.keepsPlace(requested: pane, actual: frame)
                    && fits(frame.minX, frame.maxX, pane.minX, pane.maxX, display.frame.minX, display.frame.maxX)
                    && fits(frame.minY, frame.maxY, pane.minY, pane.maxY, display.frame.minY, display.frame.maxY)
            }
            for attempt in 0..<2 where !placements.isEmpty {
                // Tabbed validates between writes and handles its own rollback while it waits.
                // Pin each window's first new frame at its pane. A later poll must not replace
                // that evidence with another size the user chose at the same position.
                let before = Dictionary(uniqueKeysWithValues: validatedParticipants.map { ($0.id, $0.frame) })
                let targets = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
                let generations = Dictionary(uniqueKeysWithValues: ids.map { ($0, coordinator.mutationGeneration(for: $0)) })
                var first: [WindowID: (frame: BTRect, generation: UInt64)] = [:]
                // The last write of this pass to each window, forward or back.
                var ownWrites: [WindowID: UInt64] = [:]
                var firstSizes: [WindowID: BTSize] = [:]
                var settled: [WindowID: BTRect] = [:]
                var pointerWasDown = false
                // The size can come before the place, or after it. A rounded size is known from the first time it shows.
                @MainActor func noteFirstSize(_ window: WindowSnapshot) {
                    guard firstSizes[window.id] == nil, let target = targets[window.id], let old = before[window.id],
                          !old.approximatelyEquals(BTRect(origin: old.origin, size: window.frame.size), tolerance: 0.5),
                          [old, target].contains(where: { SteppedSizeAcceptance.keepsPlace(requested: $0, actual: window.frame) }),
                          SteppedSizeAcceptance.evaluate(requested: target, actual: BTRect(origin: target.origin, size: window.frame.size),
                                                         allowsGrowth: true) != .rejected else { return }
                    firstSizes[window.id] = window.frame.size
                }
                @MainActor func noteFirstFrames() {
                    if self.primaryButtonIsPressed() { pointerWasDown = true }
                    for window in currentValidatedParticipants() {
                        let generation = self.coordinator.mutationGeneration(for: window.id)
                        guard generation != generations[window.id] else { continue }
                        if ownWrites[window.id] == nil { ownWrites[window.id] = generation }
                        noteFirstSize(window)
                        guard first[window.id] == nil else { continue }
                        // A second pass can write the same rounded size to a background tab.
                        let previous = recoveryFrames[window.id]
                        let repeated = previous?.generation == generations[window.id]
                            && previous?.frame.approximatelyEquals(window.frame, tolerance: 0.5) == true
                        guard let target = targets[window.id], window.displayID == desktop.displayID,
                              repeated || before[window.id]?.approximatelyEquals(window.frame, tolerance: 0.5) == false,
                              SteppedSizeAcceptance.keepsPlace(requested: target, actual: window.frame)
                                || movedOntoDisplay(window.frame, from: target) else { continue }
                        first[window.id] = (window.frame, generation)
                    }
                }
                let validateTabs = { @MainActor in
                    guard valid() else { return false }
                    noteFirstFrames()
                    return true
                }
                let noteSettled: @MainActor (WindowID, BTRect, BTRect, BTRect) -> Void = { id, requested, before, actual in
                    settled[id] = actual
                    guard !pointerWasDown, selected.contains(id), movedOntoDisplay(actual, from: requested) else {
                        noteUnmoved(id, requested, before, actual)
                        return
                    }
                    // The next try makes room, also when the window already had this place.
                    self.savedLayoutApplier?.refusedSizes[id] = .init(
                        width: actual.size.width > requested.size.width + 2 ? actual.size.width : 0,
                        height: actual.size.height > requested.size.height + 2 ? actual.size.height : 0)
                }
                // An app can reach its final size in two steps. The coordinator saw this frame hold still.
                // It counts only near the requested one, and only if no drag can explain the second step.
                @MainActor func settledFrame(_ id: WindowID) -> BTRect? {
                    guard !pointerWasDown, selected.contains(id), let target = targets[id], let frame = settled[id],
                          SteppedSizeAcceptance.evaluate(requested: target, actual: frame, allowsGrowth: true) != .rejected
                            || movedOntoDisplay(frame, from: target) else { return nil }
                    return frame
                }
                // Rollback can start, or go on, while an app has answered only a part.
                @MainActor func isPartlyAnswered(_ window: WindowSnapshot) -> Bool {
                    guard !pointerWasDown, let old = before[window.id], let target = targets[window.id] else { return false }
                    let rounded = firstSizes[window.id].map { BTRect(origin: target.origin, size: $0) }
                    return isPartOfReply(window.frame, between: [old, target, first[window.id]?.frame, settledFrame(window.id), rounded].compactMap(\.self))
                }
                // A retry must not overwrite a change that would have blocked rollback.
                @MainActor func framesAreCurrent(restoring: Bool) -> Bool {
                    // A frame can arrive between the last check and Escape.
                    if restoring { noteFirstFrames() }
                    let matches = currentValidatedParticipants().allSatisfy { window in
                        // Rollback writes too, and an app can show its place in the layout a little longer.
                        // Any other write is newer.
                        let generation = self.coordinator.mutationGeneration(for: window.id)
                        if let ours = ownWrites[window.id], generation != ours { return false }
                        // Rollback can already have restored this window. Before a retry,
                        // a move back to its old place is a newer choice.
                        if restoring || first[window.id] == nil,
                           before[window.id]?.approximatelyEquals(window.frame, tolerance: 2) == true { return true }
                        // Tabbed also restores peers it never had to write. Leave a moved peer alone.
                        guard generation != generations[window.id] else { return false }
                        if restoring, isPartlyAnswered(window) { return true }
                        if let written = first[window.id] {
                            if written.frame.approximatelyEquals(window.frame, tolerance: 2)
                                || settledFrame(window.id)?.approximatelyEquals(window.frame, tolerance: 2) == true { return true }
                        } else if self.coordinator.frameWriteFailureGeneration(for: window.id) != failedWrites[window.id] {
                            // A failed write can need rollback before its first validation.
                            return true
                        }
                        return targets[window.id]?.approximatelyEquals(window.frame, tolerance: 2) == true
                    }
                    if !matches { self.savedLayoutApplier?.precommitRefusal = .windowsChanged }
                    return matches
                }
                outcome = await coordinator.applyTabbed(placements: placements,
                    required: required, selected: state.selectedWindowIDs,
                    previousSelected: session.tabbedState?.selectedWindowIDs ?? [], focus: nil,
                    allowingRaise: { !snapshot.isAutomatic || self.allowsAutomaticTabbedRaise() },
                    displayDestinations: displayDestinations,
                    onSizeMismatch: snapshot.reviewedWorkspaceIDs == nil ? noteSettled : nil, acceptsSteppedGrowth: true, acceptsKeptSizes: true,
                    onApplied: { acceptedFrames = $0; settled = $0 },
                    rollbackValidating: { ownerIsCurrent() && framesAreCurrent(restoring: true) },
                    onRollbackWrite: { ownWrites[$0] = $1 }, revalidateBeforeEachWrite: true,
                    onFinalValidationFailure: { self.savedLayoutApplier?.recordFailure(.coordinatorFinalOwnership) }, isCurrent: validateTabs)
                switch outcome {
                case .applied:
                    for (id, write) in first where !selected.contains(id) { recoveryFrames[id] = write }
                case .degraded:
                    // An app can leave its rollback write unanswered. Its frame is still the one from this pass.
                    for (id, write) in first { recoveryFrames[id] = (write.frame, ownWrites[id] ?? write.generation) }
                case .failed:
                    // Rollback put each background tab back to where this pass began.
                    for (id, generation) in ownWrites where !selected.contains(id) {
                        recoveryFrames[id] = before[id].map { ($0, generation) }
                    }
                }
                // After a clean failure the coordinator has undone just this pass.
                if attempt == 1, case .failed = outcome { restoreFirstPass = true }
                // A window that resizes in steps can round up past its pane.
                // Ask once more, for the next smaller step.
                guard attempt == 0, outcome.isApplied, valid() else { break }
                for placement in placements {
                    guard let frame = acceptedFrames[placement.windowID],
                          frame.size.width > placement.frame.size.width + 2 || frame.size.height > placement.frame.size.height + 2,
                          SteppedSizeAcceptance.evaluate(requested: placement.frame, actual: frame, allowsGrowth: true) == .stepped else { continue }
                    recordSteppedSize(placement.windowID, requested: placement.frame.size, settled: frame.size, windows: snapshot.windows)
                }
                let smaller = requestingSteppedLengths(placements)
                guard smaller != placements else { break }
                guard framesAreCurrent(restoring: false) else {
                    outcome = .degraded(reason: SavedLayoutCommitRefusal.windowsChanged.message)
                    break
                }
                placements = smaller
            }
            keepsLargerSize = placements.contains { placement in
                acceptedFrames[placement.windowID].map { !acceptsSize(placement.frame, $0) } == true
            }
            for (id, write) in recoveryFrames where coordinator.mutationGeneration(for: id) == write.generation {
                acceptedFrames[id] = write.frame
            }
        case .bento, .manual:
            // A reviewed Restore and its Undo pin occupants and original
            // frames. No picture capture can run between that read and the write.
            let motion: WindowMotionKind? = snapshot.reviewedWorkspaceIDs == nil ? .savedLayoutApply : nil
            for placement in placements { savedLayoutRequests[placement.windowID] = placement.frame }
            if !placements.isEmpty { outcome = coordinator.withWindowMotion(motion) {
                coordinator.applyPlacements(placements, recordHistory: false, displayDestinations: displayDestinations,
                    rollbackValidating: ownerIsCurrent, revalidateBeforeEachWrite: true,
                    onFinalValidationFailure: { self.savedLayoutApplier?.recordFailure(.coordinatorFinalOwnership) },
                    validating: valid)
            } }
        }
        // An app that stays larger than its Manual or floating place, or a tab that is larger than its pane, can
        // reach past the edge. Then it moves inside.
        var shown = ids
        if case let .tabbed(state) = plan.targetSession { shown = Set(state.selectedWindowIDs) }
        let loose = placements.filter { !panes.contains($0.windowID) }
        // The coordinator verifies Tabbed placements. Undo has no assignments and checks exact frames itself.
        let restoring = snapshot.reviewedWorkspaceIDs != nil && !plan.assignments.isEmpty
        let verifyLoose = !loose.isEmpty && plan.targetSession.mode != .tabbed
            && (restoring || savedLayoutApplier?.isApplyingLayout(on: desktop.displayID) == true)
        func tookPlace(_ window: WindowSnapshot, at place: BTRect) -> Bool {
            window.displayID == desktop.displayID && window.tookPlace(at: place, in: display.visibleFrame)
        }
        // Manual windows and floats lack Adaptive's settlement check. A late
        // position can look like a refusal. A late size can make the app look
        // too large and trigger a second move while the first is in flight.
        if plan.targetSession.mode != .tabbed, outcome.isApplied, !loose.isEmpty {
            let targets = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
            func awaitingReply(_ window: WindowSnapshot) -> Bool {
                guard !panes.contains(window.id), let from = baseline[window.id], let to = targets[window.id] else { return false }
                return Self.awaitingSavedFrame(window.frame, from: from, to: to)
            }
            if validatedParticipants.contains(where: awaitingReply) {
                ownedGenerations = Dictionary(uniqueKeysWithValues: ids.map { ($0, coordinator.mutationGeneration(for: $0)) })
                pointerDuringReplies = primaryButtonIsPressed()
                outstandingReplies = Dictionary(uniqueKeysWithValues: validatedParticipants.map { ($0.id, $0.frame) })
                // Keep the first read only until the reply arrives. Escape may
                // have to reverse a split write or a peer's rounded size.
                for window in validatedParticipants {
                    guard let from = baseline[window.id], let to = targets[window.id] else { continue }
                    if window.displayID == desktop.displayID && acceptsSize(to, window.frame)
                        || !pointerDuringReplies && Self.awaitingSavedFrame(window.frame, from: from, to: to) {
                        acceptedFrames[window.id] = window.frame
                    }
                }
                for _ in 0..<3 {
                    do { try await clock.sleep(for: .milliseconds(50)) }
                    catch { await recover(); return false }
                    guard valid() else { await recover(); return false }
                    pointerDuringReplies = pointerDuringReplies || primaryButtonIsPressed()
                    guard ownsMutations(), validatedParticipants.allSatisfy({ window in
                        guard let seen = outstandingReplies[window.id] else { return false }
                        if seen.approximatelyEquals(window.frame, tolerance: 2) { return true }
                        guard let from = baseline[window.id], let to = targets[window.id] else { return false }
                        guard Self.awaitingSavedFrame(seen, from: from, to: to) else {
                            return !pointerDuringReplies && Self.isSavedSizeAdjustment(window.frame, after: seen, at: to)
                        }
                        // A click does not stop an expected move. If the frame
                        // also changed unexpectedly, protect a possible drag.
                        let destination = snapshot.requestedTransfers[window.id]?.destination.displayID ?? desktop.displayID
                        if to.approximatelyEquals(window.frame, tolerance: 2) { return window.displayID == destination }
                        guard !pointerDuringReplies else { return false }
                        if Self.awaitingSavedFrame(window.frame, from: from, to: to) { return true }
                        return destination == desktop.displayID && tookPlace(window, at: to)
                    }) else {
                        savedLayoutApplier?.precommitRefusal = .windowsChanged
                        await recover()
                        return false
                    }
                    for window in validatedParticipants {
                        outstandingReplies[window.id] = window.frame
                        if let to = targets[window.id], tookPlace(window, at: to) { acceptedFrames[window.id] = window.frame }
                    }
                    if !validatedParticipants.contains(where: awaitingReply) { break }
                }
                outstandingReplies.removeAll()
                acceptedFrames.removeAll()
            }
        }
        if !loose.isEmpty, outcome.isApplied, !keepsLargerSize, valid() {
            let current = Dictionary(uniqueKeysWithValues: ((try? observeVisibleWindows()) ?? []).map { ($0.id, $0) })
            var larger = Set(loose.filter { current[$0.windowID]?.isTooLarge(for: $0.frame) == true }.map(\.windowID))
            let moved = loose.compactMap { placement -> Placement? in
                guard let window = current[placement.windowID], window.isLarger(than: placement.frame),
                      !verifyLoose || tookPlace(window, at: placement.frame) else { return nil }
                let frame = window.frame.moved(into: display.visibleFrame)
                return frame.approximatelyEquals(window.frame) ? nil : Placement(windowID: window.id, frame: frame)
            }
            for placement in moved where outcome.isApplied {
                // An app that refuses twice keeps the place of the layout. It does not stop the others.
                for attempt in 0..<2 {
                    let inside = coordinator.applyPlacements([placement], recordHistory: false, rollbackValidating: ownerIsCurrent,
                                                             revalidateBeforeEachWrite: true, validating: valid)
                    if case .failed = inside, valid() {
                        if attempt == 1 { larger.insert(placement.windowID) }
                        continue
                    }
                    if !inside.isApplied { outcome = inside }
                    else if let index = placements.firstIndex(where: { $0.windowID == placement.windowID }) { placements[index] = placement }
                    break
                }
            }
            savedLayoutApplier?.largerWindows = larger.intersection(shown)
        }
        ownedGenerations = Dictionary(uniqueKeysWithValues: ids.map { ($0, coordinator.mutationGeneration(for: $0)) })
        guard outcome.isApplied else {
            savedLayoutApplier?.recordFailure(.modelPlacement)
            noteRefusals(true)
            // A session hold can stop both validators before they check the in-memory window identities.
            _ = bindingsIntact()
            if restoreFirstPass { await recover() }
            else if case .degraded = outcome, !handOffToDisplayRefresh() {
                pauseWrites("Saved Layout left an incomplete layout.")
            }
            return false
        }
        guard valid(), !keepsLargerSize else {
            savedLayoutApplier?.recordFailure(.modelPostPlacement)
            noteRefusals(false); await recover(); return false
        }
        if verifyLoose {
            // Pin the size the app accepted before yielding. Recovery must recognize a stepped peer's
            // frame if another window refused, and still leave a later physical move alone.
            for placement in loose {
                if let window = validatedParticipants.first(where: { $0.id == placement.windowID }), tookPlace(window, at: placement.frame) {
                    acceptedFrames[placement.windowID] = window.frame
                }
            }
        }
        let settledPanesUnchanged = { @MainActor in
            for window in validatedParticipants where panes.contains(window.id) {
                let id = window.id
                guard let settled = acceptedFrames[id] ?? inPlace[id],
                      !settled.approximatelyEquals(window.frame, tolerance: 2) else { continue }
                if acceptedFrames[id] == nil, isEarlierReply(window, from: settled) {
                    // The coordinator can now correct this late reply. Its confirmation protects the pane again.
                    inPlace.removeValue(forKey: id)
                    continue
                }
                if written.isEmpty {
                    // Nothing was written, so keep the earlier Undo. Another try would write over this change.
                    self.savedLayoutApplier?.precommitRefusal = .beforeWrite("A window moved, so the layout stopped.", retry: false)
                } else { self.savedLayoutApplier?.precommitRefusal = .windowsChanged }
                return false
            }
            return true
        }
        if case let .bento(state) = plan.targetSession, !placements.isEmpty {
            let changed = Dictionary(uniqueKeysWithValues: placements.map { ($0.windowID, $0.frame) })
            // Settle only validated participants: Undo restores a tree that can hold other windows.
            let tiled = snapshot.windows.filter { ids.contains($0.id) && state.root?.contains(windowID: $0.id) == true }.map {
                Placement(windowID: $0.id, frame: changed[$0.id] ?? $0.frame)
            }
            // Escape can precede the first check. Once a pane settles, recovery
            // must leave a later resize alone, even while another pane waits.
            let first = validatedParticipants
            outstandingReplies = Dictionary(uniqueKeysWithValues: first.filter { panes.contains($0.id) }.map { ($0.id, $0.frame) })
            pointerDuringReplies = pointerDuringReplies || primaryButtonIsPressed()
            // Undo can ask for frames that already lay over each other, as after Grow or Move.
            let settled = await coordinator.settleAuthoritativePlacements(tiled,
                floatingWindowIDs: BentoLayoutVerifier.overlappingWindowIDs(Dictionary(uniqueKeysWithValues: tiled.map { ($0.windowID, $0.frame) })),
                revalidateBeforeEachWrite: true, didRetry: { ownedGenerations.merge($0) { _, new in new } },
                onFailure: { cause in
                    self.savedLayoutApplier?.recordSettlementFailure(cause)
                }, accepts: acceptsSize, onSettledFrame: { id, frame in
                    if outstandingReplies.removeValue(forKey: id) != nil { acceptedFrames[id] = frame }
                }, onAcceptedSizes: { frames in
                    acceptedFrames.merge(frames) { _, latest in latest }
                }, validating: {
                    pointerDuringReplies = pointerDuringReplies || self.primaryButtonIsPressed()
                    return valid() && settledPanesUnchanged()
                })
            guard settled.isApplied else {
                for window in first where outstandingReplies[window.id] != nil {
                    if let target = changed[window.id], let from = baseline[window.id],
                       window.displayID == desktop.displayID && acceptsSize(target, window.frame)
                        || !pointerDuringReplies && Self.awaitingSavedFrame(window.frame, from: from, to: target) {
                        acceptedFrames[window.id] = window.frame
                    }
                }
                noteRefusals(false); await recover(); return false
            }
            outstandingReplies.removeAll()
            guard valid(), settledPanesUnchanged() else {
                savedLayoutApplier?.recordFailure(.modelPostSettlement)
                noteRefusals(false); await recover(); return false
            }
        }
        // Capture signatures ignore vacancy UUIDs. A metadata-only restart may
        // need the planner's equivalent tree before its anchors can be installed.
        if !plan.isEmpty || (startsFollowing && snapshot.followingIntent.make(plan: plan, session: session) == nil) {
            let unmatched = Set(plan.unmatchedWindowIDs)
            // Restore puts windows back. It does not decide for the user which ones float.
            var automatic = snapshot.reviewedWorkspaceIDs == nil ? [] : session.automaticallyFloatingWindowIDs
                .union(session.tabbedState?.automaticallyFloatingWindowIDs ?? [])
            var chosen = session.bentoState.floatingWindowIDs.union(session.tabbedState?.floatingWindowIDs ?? []).subtracting(automatic)
            for (id, isAutomatic) in snapshot.automaticFloats {
                if isAutomatic { automatic.insert(id); chosen.remove(id) } else { chosen.insert(id); automatic.remove(id) }
            }
            // The way back from Tabbed is to the frames from before it, not to ones from an earlier time in Tabbed.
            if session.mode != .tabbed { session.tabbedBaselineFrames = [:] }
            session.mode = plan.targetSession.mode
            session.savedLayoutPaneGap = nil
            // The layout has its places now. If an app refuses its pane on the next visit, the desktop stays Tabbed.
            session.tabbedHasEntryBaseline = session.mode == .tabbed
            session.automaticallyFloatingWindowIDs = []
            session.excludedFocusWindowIDs = []
            forgetUnreturnedFocusPeers(sessionID: session.id)
            session.bentoReinsertionAnchors = [:]
            switch plan.targetSession {
            case .manual: session.tabbedState = nil; session.bentoState = BentoLayoutState(); session.windowIDs = []
            case var .bento(state):
                state.floatingWindowIDs.formUnion(unmatched)
                session.tabbedState = nil; session.bentoState = state
                session.savedLayoutPaneGap = state.metrics.paneGap
                session.windowIDs = Set(state.root?.windowIDs ?? [])
                session.isBentoInitialized = true
                // The window that is alone has its place now. The next visit must not fill the display with it.
                if snapshot.windows.filter({ $0.displayID == desktop.displayID && isWorkspaceLayoutWindow($0)
                    && $0.constraints.isResizable && $0.constraints.isMovable }).count == 1 {
                    session.hasAppliedSingleWindowPlacement = true
                }
                if snapshot.reviewedWorkspaceIDs != nil {
                    keepAdaptiveState(of: &session, chosen: chosen, automatic: automatic, hadNoRoom: snapshot.automaticFloats.values.contains(true),
                                      windows: snapshot.windows.filter { ids.contains($0.id) || snapshot.automaticFloats[$0.id] == true }, in: display)
                }
            case var .tabbed(state):
                var layout = state.layout
                layout.floatingWindowIDs.formUnion(unmatched); state.synchronize(with: layout)
                state.keepAutomaticFloats(automatic)
                session.tabbedState = state; session.windowIDs = state.windowIDs
                session.savedLayoutPaneGap = state.layout.metrics.paneGap
                session.tabbedBaselineFrames.merge(baseline) { old, _ in old }
            }
            if let earlier = snapshot.undoneSession, earlier.mode == session.mode { bringBack(earlier, in: &session, windows: snapshot.windows) }
            session.lastWorkArea = display.visibleFrame
            session.resumeAutomaticWrites()
            session.recordProposedFrames(Dictionary(uniqueKeysWithValues: ((try? observeVisibleWindows()) ?? []).map { ($0.id, $0.frame) }))
        }
        session.followed = snapshot.followingIntent.make(plan: plan, session: session)
        // Include placement, settlement and session-preparation reads in the input turn.
        // The proposal is still local; cancellation can restore the original session's frames.
        guard await savedLayoutInputCheckpoint() else { await recover(); return false }
        // A targeted read can verify the original windows but miss a new
        // sibling. Re-read all occupants after the final suspension point.
        if snapshot.reviewedWorkspaceIDs != nil {
            guard let final = try? observeVisibleWindows(forRestore: true), reviewedOccupantsMatch(final) else {
                savedLayoutApplier?.recordFailure(.modelFinalValidation)
                savedLayoutApplier?.precommitRefusal = .windowsChanged
                await recover()
                return false
            }
        }
        guard valid(), settledPanesUnchanged() else {
            savedLayoutApplier?.recordFailure(.modelFinalValidation)
            await recover(); return false
        }
        guard ownsMutations() else {
            savedLayoutApplier?.recordFailure(.modelFinalValidation)
            savedLayoutApplier?.precommitRefusal = .mutationChanged
            await recover(); return false
        }
        if verifyLoose {
            // A successful write can leave the window where it started, even on the other display.
            // Use the final ownership read so an app has the input turn to finish moving.
            let missed = loose.filter { placement in
                guard let window = validatedParticipants.first(where: { $0.id == placement.windowID }) else { return true }
                return !tookPlace(window, at: placement.frame)
            }
            if !missed.isEmpty {
                savedLayoutApplier?.recordFailure(.modelFinalValidation)
                savedLayoutApplier?.unmovedWindows.formUnion(missed.map(\.windowID))
                await recover(); return false
            }
        }
        guard sessionStore.commitIgnoringTabbedReturns(session, replacing: owner) != nil else {
            savedLayoutApplier?.recordFailure(.modelSessionCommit)
            await recover(); return false
        }
        tabbedEntryBaselines.removeValue(forKey: session.id)
        if startsFollowing, session.followed == nil { savedLayoutApplier?.recordFollowingFailure() }
        if !plan.placements.isEmpty {
            coordinator.recordHistory(baseline.filter { id, _ in plan.placements.contains { $0.windowID == id } })
        }
        if !plan.isEmpty { refreshDividerBoundaries(windows: (try? observeVisibleWindows()) ?? snapshot.windows) }
        return true
    }
}

private extension LayoutWheelCommand {
    /// The wheel's own steps to a Saved Layout. The catalog commands answer in `CommandCenter`.
    var needsSavedLayouts: Bool {
        switch self {
        case .savedLayouts, .moreSavedLayouts, .savedLayout: true
        default: false
        }
    }
}

/// An open picker owns one observation. Only an explicit selection reads the target again.
struct WorkspaceObservation {
    let inventory: WindowInventory
    let windows: [WindowSnapshot]
    let desktop: NativeDesktopObservation?
    let frontmostPID: Int32?
    let focusedID: WindowID?
    let generation: Int
    let target: SavedLayoutDesktop?
    let bindingRevision: UInt64
    var unresolvedPickerSpaces: [WindowID: NativeSpaceID] = [:]
    var incompleteActivationProcesses: Set<Int32> = []
    /// Apps with a window on screen that did not answer. An empty name means
    /// that the window server gave no list.
    var unreadApplications: [String] = []

    /// Whole-app activation needs evidence for every sibling, including
    /// ordinary windows the app or the desktop lookup left out of the list.
    func canActivate(_ row: WindowInventory.Row, forDesktopOnly: Bool = false) -> Bool {
        !incompleteActivationProcesses.contains(row.processIdentifier)
            && inventory.canActivateApplication(for: row.id, among: windows, forDesktopOnly: forDesktopOnly)
    }

    /// A capture query can supply a picture for a verified picker row, but
    /// can never add a row. Offscreen without known membership stays private.
    func thumbnailTargets(for ids: Set<WindowID>, includeRemote: Bool,
                          number: (WindowID, Int32, UInt64) -> UInt32?) -> [WindowID: WindowThumbnailProvider.Target] {
        var targets: [WindowID: WindowThumbnailProvider.Target] = [:]
        for row in inventory.rows where ids.contains(row.id) && row.canShowPicture {
            let other: NativeSpaceID?
            switch row.location {
            case .visible: other = nil
            case .remote:
                guard includeRemote, row.spaces.count == 1, let space = row.spaces.first,
                      let desktop, desktop.knownSpacesByDisplay[row.displayID]?.contains(space) == true,
                      !desktop.currentSpaceByDisplay.values.contains(space) else { continue }
                other = space
            case .unknown: continue
            }
            guard let bundle = row.bundleIdentifier, let id = number(row.id, row.processIdentifier, bindingRevision)
            else { continue }
            targets[row.id] = .init(number: id, pid: row.processIdentifier, bundleID: bundle, otherDesktop: other)
        }
        return targets
    }
}

extension BetterTileModel {
    private var workspaceSessionAvailable: Bool {
        !isShutDown && hasAccessibilityPermission && !isWindowGestureActive
            && !isHoldingDisplayChange && !isShortcutCaptureActive
            && displayChangeWorkspaceIsActive && !displayChangeScreenWasLocked && savedLayoutApplier?.isPlacing != true
    }

    var workspaceAvailable: Bool { workspaceSessionAvailable && !isStabilizingSpace }

    /// This user's session is on screen and unlocked.
    var isSessionActive: Bool { displayChangeWorkspaceIsActive && !displayChangeScreenWasLocked }

    var workspaceGeneration: Int { spaceStabilizationGeneration }

    func isWorkspaceCurrent(_ generation: Int) -> Bool {
        workspaceAvailable && spaceStabilizationGeneration == generation
    }

    /// Also while a desktop or a display changes, for a surface that opens then.
    func connectedDisplays() -> [DisplaySnapshot] { system.displays() }

    func workspaceDisplays() -> [DisplaySnapshot] { workspaceAvailable ? system.displays() : [] }

    /// A launch may wait for desktop stabilization and arriving windows.
    /// An active gesture, focus change or layout operation takes priority.
    var canAwaitWorkspaceWindows: Bool {
        (bentoStateBeforeFocus.isEmpty || keptFocusModes.isSuperset(of: focusModeDesktops)) && focusRestores.isEmpty && isIdleApartFromFocusMode
    }

    private var isIdleApartFromFocusMode: Bool { workspaceSessionAvailable && tabbedTasks.isEmpty }

    /// A display can disappear while Focus mode is on. Until the desktop shows again, its session is
    /// retired. Follow its remaining windows to their new desktop, even when macOS renumbered it.
    private var retiredFocusModes: [(desktop: SavedLayoutDesktop, session: LayoutSession)] {
        let retired = sessionStore.retiredSessions.filter { !$0.session.excludedFocusWindowIDs.isEmpty }
        guard !retired.isEmpty, let live = system.nativeDesktopObservation() else { return [] }
        return retired.compactMap { owner in
            let session = owner.session
            let windows = owner.windowIDs.subtracting(session.excludedFocusWindowIDs)
            let spaces = Set(windows.compactMap { id in
                live.windowMembership[id].flatMap { $0.count == 1 ? $0.first : nil }
            })
            if spaces.count == 1, let space = spaces.first, !live.fullscreenSpaceIDs.contains(space),
               let display = live.knownSpacesByDisplay.first(where: { $0.value.contains(space) })?.key {
                return (.init(displayID: display, spaceID: space), session)
            }
            guard let space = session.nativeSpaceID, live.knownSpacesByDisplay[session.displayID]?.contains(space) == true,
                  !live.fullscreenSpaceIDs.contains(space) else { return nil }
            return (.init(displayID: session.displayID, spaceID: space), session)
        }
    }

    /// A drag or a double click on a title bar starts Focus mode without a record of the layout before.
    var focusModeDesktops: [SavedLayoutDesktop] {
        let returning = Set(focusRestores.values.map(\.session.id))
        let covered = sessionStore.storedDisplayIDs.flatMap { sessionStore.allSessions(for: $0) }
            .filter { !$0.excludedFocusWindowIDs.isEmpty || returning.contains($0.id) || bentoStateBeforeFocus[$0.id] != nil }
        var desktops = Set(retiredFocusModes.map(\.desktop))
        for session in covered {
            if let space = session.nativeSpaceID { desktops.insert(.init(displayID: session.displayID, spaceID: space)) }
        }
        return Array(desktops)
    }

    /// Whether Focus mode has windows of the desktop that shows in the Dock.
    func isInFocusMode(_ display: DisplayID) -> Bool {
        guard let session = sessionStore.session(for: display) else { return false }
        return !session.excludedFocusWindowIDs.isEmpty || retiredFocusModes.contains {
            $0.desktop.displayID == display && $0.desktop.spaceID == session.nativeSpaceID
        }
    }

    func focusModeWindows(on desktop: SavedLayoutDesktop) -> Set<WindowID> {
        var peers = desktopBarSessions(on: desktop.displayID).first { $0.nativeSpaceID == desktop.spaceID }?.excludedFocusWindowIDs ?? []
        for owner in retiredFocusModes where owner.desktop == desktop { peers.formUnion(owner.session.excludedFocusWindowIDs) }
        return peers
    }

    /// The apps with a window that did not come back from the Dock when Focus mode ended on the desktop that shows.
    private func focusAppsInDock(on display: DisplayID) -> [String] {
        guard let session = sessionStore.session(for: display), let peers = unreturnedFocusPeers[session.id] else { return [] }
        let away = focusPeersAway(peers, sessionID: session.id)
        let read = Dictionary(uniqueKeysWithValues: ((try? system.windowSnapshots(ids: away.minimized)) ?? []).map { ($0.id, FocusPeerProcess(window: $0)) })
        return Set(away.minimized.union(away.notResponding).map { id in
            let process = read[id] ?? unreturnedFocusPeerProcesses[id]
            return process.flatMap(applicationNameForProcess) ?? process?.bundleIdentifier.flatMap { savedLayoutApplier?.application($0)?.name } ?? "An app"
        }).sorted()
    }

    /// The large window of Focus mode on the desktop that shows, and the action that made it large.
    func focusMode(on display: DisplayID) -> (window: WindowID, action: WindowAction)? {
        guard let session = sessionStore.session(for: display), session.mode == .bento, !session.excludedFocusWindowIDs.isEmpty,
              let window = session.windowIDs.subtracting(session.excludedFocusWindowIDs).sorted().first else { return nil }
        return (window, bentoFocusActions[session.id] ?? .maximize)
    }

    /// Starts Focus mode again as it was.
    /// - Returns: Whether it is on now.
    func startFocusMode(_ focus: (window: WindowID, action: WindowAction)) -> Bool {
        guard let window = try? system.windowSnapshots(ids: [focus.window]).first, !window.isMinimized else { return false }
        return isInFocusMode(window.displayID) || performBentoFocusMode(focus.action, window: window) == true
    }

    /// Brings back the windows that Focus mode minimized on the desktop that shows.
    func endFocusMode(on display: DisplayID) {
        guard var session = sessionStore.session(for: display), focusRestores[display]?.session.id != session.id else { return }
        // macOS merged these windows into an existing desktop. Bring back the peers with that desktop,
        // but never replace its panes with the layout of the disconnected display.
        for owner in retiredFocusModes where owner.desktop.displayID == display && owner.desktop.spaceID == session.nativeSpaceID {
            var retired = owner.session
            retired.excludedFocusWindowIDs.removeAll()
            guard sessionStore.commitRetiredBookkeeping(retired, replacing: retired.revision) != nil else { continue }
            bentoStateBeforeFocus.removeValue(forKey: retired.id)
            bentoFocusActions.removeValue(forKey: retired.id)
            sessionStore.update(display) { $0.excludedFocusWindowIDs.formUnion(owner.session.excludedFocusWindowIDs) }
            guard let current = sessionStore.session(for: display) else { return }
            session = current
        }
        guard bentoStateBeforeFocus[session.id] != nil || !session.excludedFocusWindowIDs.isEmpty else { return }
        let id = session.windowIDs.subtracting(session.excludedFocusWindowIDs).sorted().first
        if session.mode == .bento, let window = id.flatMap({ try? system.windowSnapshots(ids: [$0]).first }), window.displayID == display,
           performBentoFocusMode(.restore, window: window) != nil { return }
        // The large window is gone, or the desktop has another mode. The others still come back.
        restoreFocusPeers(session.excludedFocusWindowIDs, sessionID: session.id)
        sessionStore.update(display) { $0.excludedFocusWindowIDs.removeAll() }
        if session.mode == .bento, let screen = system.display(id: display) { return scheduleBentoFocusRestore(session: session, display: screen) }
        recordUnreturnedFocusPeers(session.excludedFocusWindowIDs, sessionID: session.id)
        bentoStateBeforeFocus.removeValue(forKey: session.id)
        awaitFocusPeers(of: session, on: display)
    }

    /// Outside Adaptive the windows only need time to leave the Dock. The ones that stay there are named in a save.
    private func awaitFocusPeers(of session: LayoutSession, on display: DisplayID) {
        cancelPendingFocusRestore(on: display)
        focusRestoreGeneration &+= 1
        let generation = focusRestoreGeneration, peers = session.excludedFocusWindowIDs
        let task = Task { @MainActor [clock, weak self] in
            let deadline = clock.now.advanced(by: .milliseconds(1900))
            while let self, !isShutDown, !Task.isCancelled, let restore = focusRestores[display], restore.generation == generation {
                let left = peers.subtracting(restore.closedWindowIDs)
                let back = Set(((try? system.windowSnapshots(ids: left)) ?? []).filter { !$0.isMinimized }.map(\.id))
                if back == left || clock.now >= deadline {
                    confirmedMinimizedWindowIDs.subtract(back)
                    recordUnreturnedFocusPeers([], returned: back.union(restore.closedWindowIDs), sessionID: session.id)
                    focusRestores.removeValue(forKey: display)
                    return
                }
                try? await clock.sleep(for: .milliseconds(50))
            }
        }
        focusRestores[display] = FocusRestore(task: task, session: session, generation: generation, closedWindowIDs: confirmedGoneWindowIDs)
    }

    func windowsInDock(_ windows: Set<WindowID>) -> Set<WindowID> {
        guard !windows.isEmpty else { return [] }
        return Set(((try? system.windowSnapshots(ids: windows)) ?? []).filter(\.isMinimized).map(\.id))
    }

    /// Nothing could end Focus mode on these desktops, or a desktop is gone. Its windows stay in the Dock.
    func forgetFocusMode(on desktops: Set<SavedLayoutDesktop>) {
        bentoStateBeforeFocus = bentoStateBeforeFocus.filter { id, _ in
            guard let session = sessionStore.retainedSession(id), let space = session.nativeSpaceID else { return false }
            return !desktops.contains(.init(displayID: session.displayID, spaceID: space))
        }
    }

    var isStabilizingWorkspace: Bool { isStabilizingSpace || !settlementTasks.isEmpty }

    func lastDesktop(on display: DisplayID) -> NativeSpaceID? {
        lastDesktops[display].flatMap { system.nativeDesktopObservation()?.knownSpacesByDisplay[display]?.contains($0) == true ? $0 : nil }
    }

    /// Also while a layout is on its way, when `workspaceTopology` gives nothing.
    func shownDesktop(on display: DisplayID) -> SavedLayoutDesktop? {
        system.refreshNativeDesktopObservation()?.currentSpace(on: display).map { .init(displayID: display, spaceID: $0) }
    }

    func isShown(_ desktop: SavedLayoutDesktop) -> Bool { shownDesktop(on: desktop.displayID) == desktop }

    func isSliding(_ display: DisplayID) -> Bool { system.desktopMotion(checking: nil)?[display] == .sliding }

    /// The notice of macOS comes a little after the desktop shows. Until then the session is the one of the old desktop.
    private func hasSession(_ live: NativeDesktopObservation, on display: DisplayID?) -> Bool {
        live.currentSpaceByDisplay.allSatisfy { id, space in
            guard display == nil || id == display, live.allowsAutomaticLayout(on: id),
                  let known = sessionStore.session(for: id)?.nativeSpaceID else { return true }
            return known == space
        }
    }

    /// How long a command waits for the notice.
    private static let noticeLimit = Duration.milliseconds(1_500)

    /// What a command waits for that already has its desktop: it waited for another command, or the user named the desktop.
    /// - Returns: Nil when BetterTile has the session, or another desktop shows. The command goes back to its own then.
    private func sessionArrival(of desktop: SavedLayoutDesktop?) -> (@MainActor () -> SavedLayoutApplier.Arrival)? {
        guard let desktop else { return nil }
        /// Nil when macOS does not answer.
        func isReady() -> Bool? {
            guard let live = system.refreshNativeDesktopObservation(),
                  let current = live.currentSpace(on: desktop.displayID) else { return nil }
            return current != desktop.spaceID || hasSession(live, on: desktop.displayID)
        }
        guard isReady() != true else { return nil }
        let start = clock.now
        return { [weak self] in
            guard let self else { return .unavailable }
            let isReady = isReady() == true
            if isReady, !isStabilizingSpace { return .ready }
            guard clock.now - start >= Self.noticeLimit else { return .waiting }
            return isReady ? .ready : .unavailable
        }
    }

    /// What a command waits for when the user chooses it on the way to another desktop. It is for the desktop that shows then.
    /// The user can also go on after the choice, before the wait ends. The command stays with the desktop that they picked.
    /// - Parameters:
    ///   - display: Nil for any display.
    ///   - isWaiting: Another command runs. Its own steps do not count, and `sessionArrival` waits for the notice after it.
    ///   - isHere: The user stands on the desktop that they picked, as far as macOS shows it. The last call counts.
    /// - Returns: Nil when the desktops stand still and no key from just before the choice can still move them.
    private func arrival(on display: DisplayID?, isWaiting: Bool = false,
                         isHere: @escaping @MainActor () -> Void) -> (@MainActor () -> SavedLayoutApplier.Arrival)? {
        /// Only the display of the command. Another one that goes on and on must not hold the command.
        func shown(_ live: NativeDesktopObservation) -> [DisplayID: NativeSpaceID] {
            live.currentSpaceByDisplay.filter { display == nil || $0.key == display }
        }
        let switchLimit = isWaiting ? .milliseconds(3_000) : Self.noticeLimit
        let departures = DesktopDepartureCheck(clock: clock, limit: switchLimit)
        // Motion that started before the running command pressed its keys
        // still belongs to the user while the same desktop is leaving.
        var userSlides: [DisplayID: SavedLayoutDesktop] = [:]
        func motion() -> [DisplayID: NativeDesktopMotion]? {
            guard let states = system.desktopMotion(checking: departures) else { return nil }
            var continuing: [DisplayID: SavedLayoutDesktop] = [:]
            let motion = states.filter { item in
                guard isWaiting, let shown = shownDesktop(on: item.key) else { return true }
                if workspaceRuntime?.isLeaving(shown) == true,
                   item.value != .sliding || userSlides[item.key] != shown { return false }
                if item.value == .sliding { continuing[item.key] = shown }
                return true
            }
            userSlides = continuing
            // Let both displays finish a switch before reading their windows.
            return motion.filter { display == nil || $0.key == display || !isWaiting && $0.value == .sliding }
        }
        // A command can be waiting for a notice about a desktop that was
        // already visible at the choice. Only a new press can move it again.
        var arrived: [DisplayID: ContinuousClock.Instant] = [:]
        func isStepping(_ id: DisplayID, in live: NativeDesktopObservation) -> Bool {
            guard isWaiting, let step = workspaceRuntime?.pendingStep(on: id), step.pressed != arrived[id] else { return false }
            return live.knownSpacesByDisplay[id]?.contains(step.from) == true
        }
        /// Whether the user went to the desktop that shows. The steps of the running command do not count, nor its way home.
        func isUsers(_ space: NativeSpaceID, on id: DisplayID, in live: NativeDesktopObservation) -> Bool {
            guard isWaiting, let runtime = workspaceRuntime else { return true }
            return runtime.isUserChoice(.init(displayID: id, spaceID: space))
                || runtime.commandHome(on: id)?.spaceID == space && !isStepping(id, in: live)
        }
        let chosen = ProcessInfo.processInfo.systemUptime
        let keys = KeysBeforeChoice(workspaceRuntime)
        let firstRead = motion(), first = firstRead ?? [:], initial = system.refreshNativeDesktopObservation()
        let before = initial.map(shown)
        let isOnItsWay = isWaiting && workspaceRuntime?.userOvertakes(on: display) != nil
        if isWaiting, let before, let runtime = workspaceRuntime {
            for (id, space) in before {
                guard let step = runtime.pendingStep(on: id), step.from != space else { continue }
                if runtime.commandHome(on: id)?.spaceID != space { arrived[id] = step.pressed }
                runtime.confirmStep(at: .init(displayID: id, spaceID: space), pressed: step.pressed)
            }
        }
        let wasRead = !isStabilizingSpace && initial.map { hasSession($0, on: isWaiting ? display : nil) } != false
            || isWaiting && (isOnItsWay || !keys.mayBeQueued || initial.map { live in shown(live).contains { isUsers($1, on: $0, in: live) } } != true)
        // The running command has its own steps. The commands for all desktops wait for a password field themselves.
        let looksForSlide = isWaiting ? keys.age != nil && !isOnItsWay : display != nil || keys.age != nil
        // After several quick keys, macOS shows one desktop after the other. The next one takes a moment to show too.
        // The notice and its first stable frames can arrive in the gap between
        // two slides. The last key can be older than a single switch by then.
        let justSettled = suppressSpaceFrameEventsUntil.map { clock.now < $0 } == true
        let expectsSwitch = looksForSlide && (keys.canStartSlide || justSettled && keys.mayBeQueued)
        var mayStillSlide = expectsSwitch || !wasRead && keys.mayBeQueued ? clock.now + KeysBeforeChoice.firstSign : nil
        guard firstRead == nil || !first.isEmpty || !wasRead || mayStillSlide != nil else { return nil }
        var slides = firstRead == nil || first.values.contains(.sliding), last = before, start = clock.now, isNoted = false
        let pick = display.map { display in
            // While the notice is on its way, the last keys are the ones that led here.
            DesktopPick(slides: firstRead == nil || first[display] == .sliding, space: before?[display], at: clock.now, mayHaveKeys: keys.mayBeQueued,
                        earlierSlideUntil: wasRead && !keys.mayBeTheCommand ? mayStillSlide : nil, isHere: isHere)
        }
        return { [weak self] in
            guard let self else { return .unavailable }
            // A read that begins at the boundary can precede the first incoming
            // window. Use the time of the observation, not when its checks finish.
            let observedAt = clock.now
            let now = motion()
            // A failed read says nothing about the slide. It neither releases the command nor extends the wait.
            let live = system.refreshNativeDesktopObservation(), current = live.map(shown)
            guard let now, let live, let current, !current.isEmpty else {
                return clock.now - start < switchLimit ? .waiting : .unavailable
            }
            if current != last {
                if keys.mayBeQueued, current.contains(where: { $1 != last?[$0] && isUsers($1, on: $0, in: live) && !isStepping($0, in: live) }) {
                    mayStillSlide = clock.now + KeysBeforeChoice.firstSign
                }
                (last, start) = (current, clock.now)
            } else if now.values.contains(.sliding) { mayStillSlide = nil }
            slides = slides || now.values.contains(.sliding)
            // An empty desktop looks the same while it shows and while another one comes.
            let stands = now.isEmpty || !now.values.contains(.sliding) && current != before
            let isUsers = current.allSatisfy { isUsers($1, on: $0, in: live) }
            if let display {
                pick?.look(slides: now[display] == .sliding, space: current[display], at: clock.now,
                           hasActed: workspaceRuntime?.visitInputIsQuiet(chosen) == false, isUsers: isUsers)
            } else if isWaiting, stands, isUsers {
                // The running command can go on from here. The choice stays with this desktop.
                isHere()
                isNoted = true
            }
            let isRead = isWaiting || !isStabilizingSpace && hasSession(live, on: nil)
            // While another command runs, a longer wait costs nothing.
            let limit = slides ? switchLimit : !isRead ? Self.noticeLimit : .milliseconds(800)
            guard stands && isRead && mayStillSlide.map({ observedAt > $0 }) != false || clock.now - start >= limit else { return .waiting }
            if display.map({ now[$0] == .sliding }) ?? now.values.contains(.sliding) { return .unavailable }
            // The notice never came. The windows are those of this desktop, but the session is not. Another display may still wait for its own.
            if !isWaiting, !hasSession(live, on: display) { return .unavailable }
            if pick?.isKnown != true, !isNoted { isHere() }
            return .ready
        }
    }

    /// The last key press before a choice, as its age and nothing else.
    @MainActor private struct KeysBeforeChoice {
        /// On macOS 27 the first windows of the next desktop appeared 50 to 200 ms after the keys. Until then nothing shows the switch.
        static let firstSign = Duration.milliseconds(200)
        /// Nil during Secure Input, when BetterTile does not ask, and without the Workspaces feature.
        let age: TimeInterval?
        private let isSecure: Bool
        init(_ runtime: WorkspaceRuntime?) {
            isSecure = runtime?.passwordFieldIsActive == true
            age = isSecure ? nil : runtime?.secondsSinceKeyDown()
        }
        /// Use the same interval as the wait for a slide. Without an answer there is no evidence either way.
        var mayBeQueued: Bool { age.map { $0 <= 1.5 } ?? true }
        /// A command shortcut can hide the preceding desktop key. Look for motion even for a fresh key.
        var canStartSlide: Bool { age.map { $0 <= 0.4 } ?? isSecure }
        /// A key less than 50 ms old can be the command itself. If another key arrives before
        /// any motion, it must not redirect a command chosen on a stationary desktop.
        var mayBeTheCommand: Bool { age.map { $0 < 0.05 } ?? false }
    }

    /// Which desktop the user meant, when they choose a command near a switch. macOS names a desktop only when its slide ends,
    /// and it does not tell when the slide began. So a slide after the choice can come from keys before it.
    @MainActor private final class DesktopPick {
        /// On macOS 27 the first windows appeared within 200 ms of the keys. Allow twice that for a queued switch.
        /// A swipe may leave no input timestamp. Without recent keys, keep the first desktop that stands still.
        private static let latestSign = Duration.milliseconds(400)
        private let mayHaveKeys: Bool
        /// Until then, a slide comes from keys before the choice. macOS shows it before the one of later keys.
        private let earlierSlideUntil: ContinuousClock.Instant?
        private var space: NativeSpaceID?
        /// Nil during a slide.
        private var stoodSince: ContinuousClock.Instant?
        private var isFinal = false
        private(set) var isKnown = false
        private let isHere: @MainActor () -> Void

        init(slides: Bool, space: NativeSpaceID?, at now: ContinuousClock.Instant, mayHaveKeys: Bool,
             earlierSlideUntil: ContinuousClock.Instant?, isHere: @escaping @MainActor () -> Void) {
            (self.space, self.mayHaveKeys, self.earlierSlideUntil, self.isHere) = (space, mayHaveKeys, earlierSlideUntil, isHere)
            if !slides, space != nil { stoodSince = now; note() }
        }
        private func note() {
            isKnown = true
            isFinal = !mayHaveKeys
            isHere()
        }

        /// - Parameters:
        ///   - hasActed: The user pressed a key or clicked after the choice.
        ///   - isUsers: False on a desktop where only the running command went. The user did not pick it.
        func look(slides: Bool, space current: NativeSpaceID?, at now: ContinuousClock.Instant, hasActed: Bool, isUsers: Bool) {
            guard !isFinal, let current else { return }
            let isOther = current != space, canBeEarlier = earlierSlideUntil.map { now <= $0 } == true
            if isOther, isKnown, !isUsers { return isFinal = true }
            // The user stood there at the choice, and goes on now.
            if slides || isOther, !canBeEarlier, let stoodSince,
               hasActed || slides && now - stoodSince > Self.latestSign { return isFinal = true }
            if !slides || isOther && (hasActed || !mayHaveKeys) {
                note()
                // The user came here with the choice made. What they press now is for later.
                if hasActed, isOther || !canBeEarlier { isFinal = true }
            }
            if slides { stoodSince = nil } else if isOther || stoodSince == nil { stoodSince = now }
            space = current
        }
    }

    /// The displays that show a full-screen app instead of a desktop.
    var fullScreenDisplays: [DisplayID] {
        guard let live = system.refreshNativeDesktopObservation() else { return [] }
        return live.currentSpaceByDisplay.filter { live.fullscreenSpaceIDs.contains($0.value) }.keys.sorted()
    }

    /// A sweep is on its way that can still change the layout of a desktop
    /// that just appeared. Save and Restore wait for it, up to their own limit.
    var expectsLayoutSweep: Bool {
        arrivalSweepTask != nil || absenceConfirmationTask != nil || windowEventTask != nil
    }

    var canRememberWorkspaceChanges: Bool {
        canAwaitWorkspaceWindows && isStill
    }

    private var isStill: Bool { !isStabilizingSpace && settlementTasks.isEmpty && pendingWindowArrivals.isEmpty }

    /// The desktop that shows here is ready for a layout, and BetterTile has its session. Focus mode can still be on for other desktops.
    func isReadyForLayout(on display: DisplayID) -> Bool {
        sessionStore.session(for: display).flatMap { bentoStateBeforeFocus[$0.id] } == nil
            && focusRestores.isEmpty && isIdleApartFromFocusMode && isStill
            && system.refreshNativeDesktopObservation().map { hasSession($0, on: display) } != false
    }

    /// The Desktop Bar needs only the order and current desktop during placement.
    /// Reuse the caller’s display list. Only an opened preview reads the windows.
    func desktopBarTopology(displays: [DisplaySnapshot]) -> NativeDesktopObservation? {
        workspaceAvailable ? system.navigationTopology(displays: displays) : nil
    }

    /// The order while a desktop change settles, to draw only. Actions wait
    /// for `workspaceAvailable`.
    func settlingDesktopTopology() -> NativeDesktopObservation? {
        guard workspaceSessionAvailable, isStabilizingSpace else { return nil }
        return system.navigationTopology(displays: system.displays())
    }

    /// The bundle ID of each window that BetterTile knows, also on other desktops.
    func windowApps() -> [WindowID: String] {
        let known = (system as? AccessibilityWindowSystem)?.knownWindows() ?? observedRuleWindows
        return Dictionary(known.compactMap { window in window.bundleIdentifier.map { (window.id, $0) } }) { first, _ in first }
    }

    func desktopBarSessions(on display: DisplayID) -> [LayoutSession] {
        sessionStore.allSessions(for: display)
    }

    /// A desktop saved empty has only a mode to restore. Check it without
    /// changing the session when Restore cannot account for every window.
    func alreadyUsesWorkspaceMode(_ mode: LayoutMode, on desktop: SavedLayoutDesktop, current: NativeSpaceID) -> Bool {
        let display = desktop.displayID
        let active = sessionStore.session(for: display)?.nativeSpaceID
        guard !isTabbedBusy(on: display), active == nil || active == current else { return false }
        let sessions = sessionStore.allSessions(for: display).filter { $0.nativeSpaceID == desktop.spaceID }
        if let session = sessions.first {
            return sessions.count == 1 && !session.automaticWritesSuspended && session.mode.availableMode == mode.availableMode
        }
        // Only an unvisited desktop uses the starting mode. A visible
        // desktop's session may still be waiting for its native identity.
        guard desktop.spaceID != current, !sessionStore.retainedNativeDesktops.contains(desktop),
              let entry = workspaceRuntime?.bindings.entry(for: desktop) else { return false }
        let initial = entry.defaultMode?.mode ?? configuration.defaultLayoutMode
        return initial.availableMode == mode.availableMode
    }

    /// Change only session state. An empty desktop has no frame to write.
    func restoreEmptyWorkspace(_ desktop: SavedLayoutDesktop, mode: LayoutMode, current: NativeSpaceID,
                               verifiedElsewhere: Set<WindowID>) -> Bool {
        guard canRememberWorkspaceChanges, !isTabbedBusy(on: desktop.displayID) else { return false }
        return sessionStore.restoreEmptyMode(mode.availableMode, on: desktop, current: current,
                                             verifiedElsewhere: verifiedElsewhere)
    }

    var workspaceBindingRevision: UInt64 { system.pickerBindingRevision }

    /// Undo also brings back what a saved session does not have.
    private func bringBack(_ earlier: LayoutSession, in session: inout LayoutSession, windows: [WindowSnapshot]) {
        let open = Set(windows.map(\.id)), automatic = earlier.automaticallyFloatingWindowIDs.intersection(open)
        session.automaticallyFloatingWindowIDs = automatic
        session.savedLayoutPaneGap = earlier.savedLayoutPaneGap
        session.bentoReinsertionAnchors = earlier.bentoReinsertionAnchors.filter { open.contains($0.key) }
        session.hasAppliedSingleWindowPlacement = earlier.hasAppliedSingleWindowPlacement
        guard var tabs = session.tabbedState else { return }
        tabs.keepAutomaticFloats(automatic.union(earlier.tabbedState?.automaticallyFloatingWindowIDs ?? []))
        session.tabbedState = tabs
        if earlier.tabbedHasEntryBaseline { session.tabbedBaselineFrames = earlier.tabbedBaselineFrames.filter { open.contains($0.key) } }
    }

    /// Undo and a stopped Apply put windows back on another display, where Adaptive can have forgotten them. Without
    /// this, the next check gives a floating window a pane, and places a window that is alone again.
    private func returnToAdaptive(_ sources: [WindowID: LayoutSession]) {
        guard !sources.isEmpty else { return }
        let live = system.refreshNativeDesktopObservation()
        for (id, earlier) in sources {
            sessionStore.update(earlier.displayID) { session in
                guard let space = session.nativeSpaceID, live?.windowMembership[id] == [space] else { return }
                Self.recognize(id, from: earlier, in: &session)
            }
        }
    }

    /// Every later change on that desktop stays.
    private static func recognize(_ id: WindowID, from earlier: LayoutSession, in session: inout LayoutSession) {
        guard session.id == earlier.id, session.mode == .bento else { return }
        if earlier.hasAppliedSingleWindowPlacement { session.hasAppliedSingleWindowPlacement = true }
        guard earlier.bentoState.floatingWindowIDs.contains(id), session.bentoState.root?.contains(windowID: id) != true else { return }
        session.bentoState.floatingWindowIDs.insert(id)
        if earlier.automaticallyFloatingWindowIDs.contains(id) { session.automaticallyFloatingWindowIDs.insert(id) }
    }

    /// A layout does not say why a window floats. Without this, a window that Adaptive leaves outside the
    /// panes would stay a user's float. For a save of an earlier version, only the lack of a free pane tells.
    ///
    /// - Parameters:
    ///   - chosen: Windows that the user floated, before the save or in this session.
    ///   - automatic: Windows that Adaptive floated.
    ///   - hadNoRoom: At the save, some windows had no room in a pane.
    private func keepAdaptiveState(of session: inout LayoutSession, chosen: Set<WindowID>, automatic: Set<WindowID>, hadNoRoom: Bool,
                                   windows: [WindowSnapshot], in display: DisplaySnapshot) {
        let state = session.bentoState
        let tiled = windows.filter { $0.constraints.isResizable && $0.constraints.isMovable }
        if case .vacant = state.root, tiled.count == 1 {
            // Adaptive has no panes for a window that is alone. The next window makes them.
            session.bentoState = BentoLayoutState(metrics: state.metrics)
            session.savedLayoutPaneGap = nil
            session.isBentoInitialized = false
            session.hasAppliedSingleWindowPlacement = true
            return
        }
        let planner = BentoPlanner(newWindowSide: configuration.bentoNewWindowSide,
                                   balancesNewWindows: configuration.bentoBalancesNewWindows)
        let observation = BentoObservation(bounds: display.visibleFrame, windows: tiled)
        if case .vacant = state.root, tiled.count > 1, hadNoRoom || chosen.isDisjoint(with: tiled.map(\.id)) {
            // Save writes no panes for windows that need more room than the display has.
            // Let Adaptive arrange them again, so that they do not stay floating.
            let together = planner.plan(state: .init(layout: BentoLayoutState(metrics: state.metrics)),
                                        observation: observation, intent: .activate).state.layout
            if hadNoRoom || (tiled.count <= planner.maximumManagedWindows
                && BentoConstraintSolver().solve(state: together, in: display.visibleFrame, constraints: observation.constraints) == nil) {
                session.bentoState = BentoLayoutState(floatingWindowIDs: state.floatingWindowIDs.subtracting(Set(tiled.map(\.id)).subtracting(chosen)),
                                                      metrics: state.metrics)
                session.savedLayoutPaneGap = nil
                session.isBentoInitialized = false
                return
            }
        }
        session.automaticallyFloatingWindowIDs = state.floatingWindowIDs.subtracting(chosen).intersection(tiled.map(\.id)).filter { id in
            // One that fits now floated in the saved setup by choice.
            automatic.contains(id) || planner.plan(state: .init(layout: state), observation: observation, intent: .insert(id))
                .state.layout.root?.contains(windowID: id) != true
        }
    }

    static let accessibilityGranted = "Accessibility access granted."

    func isWorkspaceLayoutWindow(_ window: WindowSnapshot) -> Bool {
        window.isEligible && !window.isFloating && rule(for: window).allowsBentoParticipation
            && !reservesPaneOwnerWindow(window)
    }

    /// Apps that did not answer the last read. An empty name is an unknown app.
    var silentWorkspaceApplications: Set<String> {
        system.unlocatedPickerBundles.union(system.unreadVisibleApplicationBundles).filter {
            $0.isEmpty || configuration.applicationRules.rule(for: $0).allowsBentoParticipation
        }
    }

    /// An unanswered app can also have a window away from the current desktops. A full window
    /// list can rule that out, but it cannot resolve a window with no known desktop.
    var unreadWorkspaceWindows: (mayBeElsewhere: Bool, singleApp: String?) {
        let unread = silentWorkspaceApplications
        let elsewhere = unread.contains {
            $0.isEmpty || system.unlocatedPickerBundles.contains($0) || !system.unreadApplicationsOnlyOnScreen.contains($0)
        }
        guard unread.count == 1, let app = unread.first, !app.isEmpty,
              system.unreadVisibleApplicationBundles.contains(app) else { return (elsewhere, nil) }
        return (elsewhere, app)
    }

    var workspaceReadIsComplete: Bool {
        system.unreadOnScreenWindowIDs.isEmpty && system.unreadableApplicationWindowIDs.isEmpty
            && silentWorkspaceApplications.isEmpty
    }

    func workspaceBindingsAreCurrent(_ ids: Set<WindowID>, asOf revision: UInt64,
                                     visits: Set<WindowID> = []) -> Bool {
        ids.allSatisfy { system.restoreBindingIsCurrent($0, asOf: revision, visit: visits.contains($0)) }
    }

    /// An interrupted Apply can keep its Undo until recovery finishes. That Undo must never reach a replacement.
    private func validateSavedLayoutBindings(_ ids: Set<WindowID>, asOf revision: UInt64) -> Bool {
        let changed = ids.filter {
            confirmedGoneWindowIDs.contains($0) || !system.restoreBindingIsCurrent($0, asOf: revision, visit: false)
        }
        guard !changed.isEmpty else { return true }
        savedLayoutApplier?.invalidateUndo(involving: changed, desktop: nil)
        return false
    }

    /// Grows while desktops show. A window found here was only kept by its app.
    var closedWorkspaceWindows: Set<WindowID> { system.closedWindowIDs }

    func keepsClosedWorkspaceWindow(_ instance: PaneApplicationInstance) -> Bool {
        guard let date = instance.launchDate else { return false }
        return system.keepsClosedWorkspaceWindow(processIdentifier: instance.processIdentifier, launchDate: date)
    }

    /// These windows looked closed when their desktop showed last. Only another visit can tell.
    var suspectedWorkspaceWindows: Set<WindowID> { system.suspectedClosedWindowIDs.subtracting(system.closedWindowIDs) }

    /// The launcher of Restore. It can reopen an app that kept only closed windows.
    var setupApplicationLauncher: any PaneApplicationLaunching {
        WorkspacePaneApplicationLauncher(
            launchTimeout: 10,
            unreachable: { [weak self] in self?.system.unreachableWindowNumbers ?? [] },
            hasShownWindow: { [weak self] pid, date in
                self?.system.hasShownWorkspaceWindow(processIdentifier: pid, launchDate: date) == true
            })
    }

    func workspaceTopology() -> NativeDesktopObservation? {
        workspaceAvailable ? system.refreshNativeDesktopObservation() : nil
    }

    func navigationOrigin(on display: DisplayID) -> (SavedLayoutDesktop, DesktopNavigation)? {
        guard workspaceAvailable, let live = system.refreshNativeDesktopObservation(),
              let proof = DesktopNavigation(live, display: display) else { return nil }
        return (.init(displayID: display, spaceID: proof.current), proof)
    }

    struct WorkspaceArrival {
        let desktop: SavedLayoutDesktop
        let observation: NativeDesktopObservation
        let generation: Int
        let inputSince: TimeInterval
    }

    /// Creation is intentionally separate. A failed visit can never turn
    /// into an Add action or open the overview.
    func createWorkspaceDesktop(from origin: SavedLayoutDesktop, started: TimeInterval) async -> WorkspaceArrival? {
        let generation = spaceStabilizationGeneration
        guard let created = await coordinator.createDesktop(from: origin, allowed: {
            self.isWorkspaceCurrent(generation) && WindowCoordinator.noWorkspaceInput(since: started)
        }) else { return nil }
        return await settledArrival(.init(displayID: origin.displayID, spaceID: created),
                                    after: generation, since: started, route: nil)
    }

    /// Every intermediate desktop needs its own notification and settlement.
    /// An activation request or a changed WindowServer ID alone is insufficient.
    /// `notStarted` reports the one end that proves that nothing moved: its
    /// time passed without a desktop change. Any other end leaves that open.
    private func settledArrival(_ target: SavedLayoutDesktop, after generation: Int,
                                since started: TimeInterval, route: DesktopRoute?,
                                receipt: DesktopStepReceipt? = nil, travel: DesktopTravel = .init(),
                                notStarted start: (after: Duration, report: () -> Void)? = nil) async -> WorkspaceArrival? {
        var confirmedSince: TimeInterval? = receipt == nil ? started : nil
        let check = WorkspaceVisitCheck()
        pendingDesktopArrival = check
        var startBy = start.map { clock.now + $0.after }
        let apps = system as? any TabbedWindowSystem
        var front = apps?.frontmostProcessIdentifier
        let deadline = clock.now + .milliseconds(2_200)
        while clock.now < deadline, pendingDesktopArrival === check {
            // A slow app comes to the front late, and only then can its desktop
            // start to move.
            if let start, apps?.frontmostProcessIdentifier != front {
                front = apps?.frontmostProcessIdentifier
                startBy = clock.now + start.after
            }
            if let start, let startBy, clock.now >= startBy, spaceStabilizationGeneration == generation {
                start.report()
                return nil
            }
            guard !Task.isCancelled, !isShutDown, hasAccessibilityPermission, !isHoldingDisplayChange,
                  spaceStabilizationGeneration <= generation + 1 else { return nil }
            if let receipt {
                switch travel.status(receipt, started) {
                case .interrupted: return nil
                case .pending:
                    guard confirmedSince == nil else { return nil }
                case let .confirmed(since):
                    // Never move the idle boundary past subsequent user input.
                    if confirmedSince == nil { confirmedSince = since }
                }
            }
            if let since = confirmedSince, route != nil, !travel.inputIsQuiet(since) { return nil }
            if spaceStabilizationGeneration == generation + 1 && !isStabilizingSpace, let since = confirmedSince {
                guard workspaceAvailable, let observation = system.refreshNativeDesktopObservation(),
                      observation.currentSpace(on: target.displayID) == target.spaceID,
                      route?.agrees(with: observation, at: target.spaceID) ?? observation.allowsAutomaticLayout(on: target.displayID)
                else { return nil }
                if target.spaceID == route?.destination || route == nil { rememberUserActionDisplay(target.displayID) }
                return WorkspaceArrival(desktop: target, observation: observation,
                                        generation: generation + 1, inputSince: since)
            }
            await check.wait(until: min(deadline, clock.now + .milliseconds(40)), clock: clock)
        }
        return nil
    }

    typealias WindowChoice = (id: WindowID, source: WorkspaceObservation)

    /// A logical row can survive an AX element changing its WindowServer
    /// number. Only a first visit may promote a reserved number once.
    private func pickerBindingMatches(_ row: WindowInventory.Row, in source: WorkspaceObservation) -> Bool {
        system.restoreBindingIsCurrent(row.id, asOf: source.bindingRevision, visit: row.requiresVisit)
    }

    /// A provisional row authorizes travel only. Never issue an AX window
    /// action until the same owner, number and desktop have been observed.
    private func travelInventory(_ route: DesktopRoute, at current: NativeSpaceID, choice: WindowChoice?,
                                 in reading: WorkspaceObservation? = nil) -> WorkspaceObservation? {
        let expected = choice.flatMap { selection in selection.source.inventory.rows.first { $0.id == selection.id } }
        guard choice == nil || expected != nil, !coordinator.popupHasFocus(),
              let fresh = reading ?? observeWorkspace(app: expected?.bundleIdentifier),
              let observation = fresh.desktop, route.agrees(with: observation, at: current)
        else { return nil }
        if let expected, let choice {
            guard let row = fresh.inventory.rows.first(where: { $0.id == expected.id }),
                  row.bundleIdentifier == expected.bundleIdentifier, row.processIdentifier == expected.processIdentifier,
                  row.location == .remote, !row.isFullScreen, !row.isHidden, !row.isMinimized,
                  row.displayID == route.origin.displayID, row.spaces == [route.destination],
                  expected.spaces == row.spaces, expected.displayID == row.displayID,
                  let hit = (system as? any WindowStackReading)?.windowServerPresence(for: [row.id])?[row.id],
                  !hit.isOnScreen, hit.processIdentifier == row.processIdentifier,
                  pickerBindingMatches(expected, in: choice.source) else { return nil }
            if current == route.origin.spaceID {
                guard choice.source.generation == fresh.generation,
                      fresh.frontmostPID == choice.source.frontmostPID || fresh.frontmostPID == row.processIdentifier,
                      case .visitAndRecheck = choice.source.inventory.resolve(row.id, in: fresh.inventory) else { return nil }
            }
        }
        return fresh
    }

    /// Whether a visit without a desktop shortcut can arrive. It runs the
    /// checks of `requestDesktopActivation` and activates nothing.
    /// One `reading` can answer for every desktop of a menu.
    func desktopReach(from origin: SavedLayoutDesktop, to target: NativeSpaceID,
                      in reading: WorkspaceObservation? = nil) -> DesktopReach {
        guard origin.spaceID != target else { return .yes }
        guard workspaceAvailable, let topology = workspaceTopology(),
              let route = DesktopRoute(from: origin, to: target, observation: topology),
              let fresh = travelInventory(route, at: origin.spaceID, choice: nil, in: reading), fresh.frontmostPID != nil
        else { return .unknown }
        if requestDesktopActivation(route, probing: fresh) { return .yes }
        // An app that did not answer could still own a window there.
        return fresh.unreadApplications.isEmpty && fresh.incompleteActivationProcesses.isEmpty ? .no("") : .unknown
    }

    private enum VisitActivation { case sent, declined, stale }

    /// Process activation can expose a sibling. Validate the whole decision
    /// inside both activation attempts, after resolving the running copy.
    /// Only a declined request with current evidence can try desktop travel.
    private func activateForVisit(_ row: WindowInventory.Row, in fresh: WorkspaceObservation,
                                  presented: WorkspaceObservation?, focusedWindow: WindowSnapshot? = nil,
                                  probing: Bool = false, allowed: () -> Bool) -> VisitActivation {
        let pid = row.processIdentifier
        let original = presented ?? fresh
        guard let bundle = row.bundleIdentifier, !bundle.isEmpty,
              let selected = original.inventory.rows.first(where: { $0.id == row.id }),
              let before = fresh.desktop, let foreground = fresh.frontmostPID,
              let tabs = system as? any TabbedWindowSystem,
              !fresh.incompleteActivationProcesses.contains(pid) else { return .stale }
        let siblings = fresh.inventory.rows.filter { $0.processIdentifier == pid }
        // The picker excludes minimized windows. Keep a minimized sibling
        // as evidence only for the pinned, focused-window fallback. It
        // belongs to a desktop but must be off screen in WindowServer.
        let minimized = fresh.windows.filter { $0.processIdentifier == pid && $0.isMinimized }
        let onScreen = Set(siblings.lazy.filter { $0.location == .visible }.map(\.id))
        let offScreen = Set(siblings.lazy.filter { $0.location == .remote }.map(\.id)).union(minimized.map(\.id))
        guard row.location == .remote, offScreen.contains(row.id), minimized.allSatisfy({ sibling in
            guard focusedWindow != nil, sibling.bundleIdentifier == bundle, !sibling.isHidden, !sibling.isFullScreen,
                  let current = before.currentSpace(on: sibling.displayID) else { return false }
            return before.windowMembership[sibling.id] == [current]
        }), siblings.allSatisfy({
            $0.bundleIdentifier == bundle && $0.spaces.count == 1 && $0.location != .unknown
        }), fresh.windows.allSatisfy({
            $0.processIdentifier != pid || onScreen.contains($0.id) || offScreen.contains($0.id)
        }) else { return .stale }

        var stale = false
        func isCurrent() -> Bool {
            guard !stale, !Task.isCancelled, allowed(), !coordinator.popupHasFocus(),
                  focusedWindow.map({ tabs.applicationFocus(of: $0) == .confirmed }) ?? true,
                  let live = system.desktopForActivation(of: pid, onScreen: onScreen, offScreen: offScreen),
                  live.currentSpaceByDisplay == before.currentSpaceByDisplay,
                  live.knownSpacesByDisplay == before.knownSpacesByDisplay,
                  live.fullscreenSpaceIDs == before.fullscreenSpaceIDs, live.desktopOrder == before.desktopOrder,
                  tabs.frontmostProcessIdentifier == foreground, isWorkspaceCurrent(fresh.generation),
                  siblings.allSatisfy({ live.windowMembership[$0.id] == $0.spaces && pickerBindingMatches($0, in: fresh) }),
                  minimized.allSatisfy({
                      live.windowMembership[$0.id] == before.windowMembership[$0.id] &&
                          system.restoreBindingIsCurrent($0.id, asOf: fresh.bindingRevision, visit: false)
                  }),
                  pickerBindingMatches(selected, in: original), !Task.isCancelled, allowed()
            else { stale = true; return false }
            return true
        }
        if probing { return isCurrent() ? .sent : .stale }
        WorkspaceVisitCheck.trace("RequestActivation")
        let result = coordinator.activateApplication(bundleIdentifier: bundle, processIdentifier: pid) { isCurrent() }
        if stale { return .stale }
        WorkspaceVisitCheck.trace(result == .unavailable ? "ActivationDeclined" : "ActivationSent")
        // A request that went out late or in the other way can still move the
        // desktop. So every sent request gets its time before a shortcut.
        return result == .unavailable ? .declined : .sent
    }

    /// Without a desktop shortcut, accept one known destination for the
    /// entire app or its exact focused window. Never try a speculative raise
    /// to change the app's preferred window on another desktop.
    /// `reading` answers from windows that were just read, without the activation.
    /// `keepsFront`: a desktop shortcut can also go there, so activate only an
    /// app that is sure to bring this desktop and no other. Never bring it
    /// before the window that the user last used there.
    func requestDesktopActivation(_ route: DesktopRoute, choice: WindowChoice? = nil, probing reading: WorkspaceObservation? = nil,
                                  keepsFront: Bool = false, allowed: () -> Bool = { true }) -> Bool {
        let probing = reading != nil
        guard coordinator.desktopFollowsApplications,
              let fresh = travelInventory(route, at: route.origin.spaceID, choice: choice, in: reading),
              fresh.frontmostPID != nil, !Task.isCancelled, allowed() else { return false }
        var candidates = fresh.inventory.rows.filter { row in
            row.displayID == route.origin.displayID && row.spaces == [route.destination]
                && row.location == .remote && !row.isFullScreen && !row.isHidden && !row.isMinimized
                && !row.isHiddenTab && (choice == nil || choice?.id == row.id)
        }
        // The rows are in the order of last use. An unread app could own the
        // window in front.
        if keepsFront, let front = candidates.first {
            guard fresh.unreadApplications.isEmpty else { return false }
            if windowRecency.contains(front.id) { candidates = [front] }
        }
        if let candidate = candidates.first(where: { fresh.canActivate($0, forDesktopOnly: true) }) {
            if !probing { invalidateMenuPanelFocusReplay() }
            return activateForVisit(candidate, in: fresh, presented: choice?.source, probing: probing, allowed: allowed) == .sent
        }
        // With windows on several desktops, macOS picks one of them.
        guard !keepsFront, let target = candidates.first(where: {
            $0.canCloseOrMinimize && !fresh.incompleteActivationProcesses.contains($0.processIdentifier)
        }) else { return false }
        let id = target.id
        // travelInventory already checked the original binding. A visit-only
        // reservation may now have its first AX handle. Pin that fresh handle
        // and check both revisions again before activation.
        return system.withPickerWindow(id, asOf: fresh.bindingRevision, remote: true) { window in
            guard let (row, _, decision) = verifiedWorkspaceTarget(id, from: fresh, actionWindow: window),
                  case .visitAndRecheck(route.origin.displayID, route.destination) = decision,
                  row.canCloseOrMinimize else { return false }
            if !probing { invalidateMenuPanelFocusReplay() }
            return activateForVisit(target, in: fresh, presented: choice?.source,
                                    focusedWindow: window, probing: probing, allowed: allowed) == .sent
        }
    }

    @MainActor struct DesktopTravel {
        var inputIsQuiet: @MainActor (TimeInterval) -> Bool = WindowCoordinator.noWorkspaceInput(since:)
        var status: @MainActor (DesktopStepReceipt, TimeInterval) -> DesktopStepReceipt.Status = WindowCoordinator.desktopStepStatus
        var step: (@MainActor (DesktopRoute, NativeSpaceID, TimeInterval, () -> Bool) async -> DesktopStepResult)?
        /// Whether an app can take this trip in one move, before any step.
        var activatesFirst: @MainActor (DesktopRoute) -> Bool = { _ in false }

        /// Tells when the user's input stops the trip.
        func reporting(_ stopped: @escaping @MainActor () -> Void) -> Self {
            var travel = self
            travel.inputIsQuiet = { [inputIsQuiet] in
                let isQuiet = inputIsQuiet($0)
                if !isQuiet { stopped() }
                return isQuiet
            }
            travel.status = { [status] in
                let result = status($0, $1)
                if result == .interrupted { stopped() }
                return result
            }
            return travel
        }
    }

    func navigateWorkspace(from origin: SavedLayoutDesktop, to target: NativeSpaceID,
                           started: TimeInterval, shortcuts: Bool,
                           authorized: () -> Bool = { true }) async -> WorkspaceArrival? {
        await navigateWorkspace(from: origin, to: target, started: started,
                                travel: desktopTravel(shortcuts: shortcuts), authorized: authorized)
    }

    var desktopStepsAreOn: Bool { coordinator.desktopStepsAreOn }
    var desktopFollowsApplications: Bool { coordinator.desktopFollowsApplications }
    var frontmostProcess: Int32? { (system as? any TabbedWindowSystem)?.frontmostProcessIdentifier }
    func canStep(on route: DesktopRoute) -> Bool { coordinator.canStep(on: route) }
    func missingDesktopShortcuts(upTo count: Int) -> [Int] { coordinator.missingDesktopShortcuts(upTo: count) }

    /// `activatesFirst` is for a visit that the user asked for. Restore
    /// keeps the route that it reviewed.
    func desktopTravel(shortcuts: Bool, activatesFirst: Bool = false) -> DesktopTravel {
        var travel = DesktopTravel()
        if shortcuts {
            travel.step = coordinator.requestDesktopStep
            if activatesFirst { travel.activatesFirst = coordinator.passesDesktops }
        }
        return travel
    }

    /// macOS reports a new desktop only when its slide has ended, about half a
    /// second after the start. An activation without a report for this long
    /// moves nothing. A shorter wait could press a key during the slide.
    static let activationStartLimit = Duration.milliseconds(1_200)

    func navigateWorkspace(from origin: SavedLayoutDesktop, to target: NativeSpaceID,
                           started: TimeInterval, travel: DesktopTravel, choice: WindowChoice? = nil,
                           afterActivation: Bool = false, authorized: () -> Bool = { true }) async -> WorkspaceArrival? {
        guard workspaceAvailable, let topology = workspaceTopology(),
              let route = DesktopRoute(from: origin, to: target, observation: topology) else { return nil }
        var current = origin.spaceID
        var since = started
        var activated = afterActivation
        if !afterActivation, travel.step != nil, travel.activatesFirst(route) {
            let generation = spaceStabilizationGeneration
            func allowed() -> Bool {
                !Task.isCancelled && authorized() && isWorkspaceCurrent(generation) && travel.inputIsQuiet(started)
            }
            guard allowed() else { return nil }
            if requestDesktopActivation(route, choice: choice, keepsFront: true, allowed: allowed) {
                activated = true
                var stayed = false
                let arrival = await settledArrival(.init(displayID: origin.displayID, spaceID: target), after: generation,
                    since: started, route: route, travel: travel, notStarted: (Self.activationStartLimit, { stayed = true }))
                if let arrival { return authorized() ? arrival : nil }
                // macOS can accept the request and stay. The steps below may
                // only start from the desktop where the trip began.
                guard stayed, allowed(), let live = workspaceTopology(), route.agrees(with: live, at: origin.spaceID) else { return nil }
            }
        }
        for _ in route.stops.dropFirst() {
            let generation = spaceStabilizationGeneration
            func allowed() -> Bool {
                !Task.isCancelled && authorized() && isWorkspaceCurrent(generation) && travel.inputIsQuiet(since)
            }
            guard allowed() else { return nil }
            let result: DesktopStepResult
            if let step = travel.step {
                guard choice == nil || travelInventory(route, at: current, choice: choice) != nil,
                      !coordinator.popupHasFocus() else { return nil }
                result = await step(route, current, since, allowed)
            } else { result = .unavailable }
            let expected: NativeSpaceID
            let receipt: DesktopStepReceipt?
            switch result {
            case .unavailable:
                guard current == origin.spaceID, !activated,
                      requestDesktopActivation(route, choice: choice, allowed: allowed) else { return nil }
                expected = target
                receipt = nil
            case .interrupted: return nil
            case let .posted(next, posted):
                guard route.allows(next, from: current) else { return nil }
                expected = next
                receipt = posted
            }
            let next = SavedLayoutDesktop(displayID: origin.displayID, spaceID: expected)
            guard let arrival = await settledArrival(next, after: generation, since: since, route: route,
                                                     receipt: receipt, travel: travel), authorized() else { return nil }
            if expected == target { return arrival }
            since = arrival.inputSince
            current = expected
        }
        return nil
    }

    func workspaceDesktop(on requested: DisplayID? = nil) -> (SavedLayoutDesktop, NativeDesktopObservation)? {
        guard workspaceAvailable else { return nil }
        let connected = system.connectedDisplayIDs()
        // A newly added Space can have no focused window. Only a sole display
        // provides an unambiguous destination without a previous user action.
        guard let display = requested ?? actionDisplayID(requiringUserAction: true, connectedIDs: connected)
                ?? (connected.count == 1 ? connected.first : nil),
              connected.contains(display),
              let observation = system.refreshNativeDesktopObservation(),
              let space = observation.currentSpace(on: display), observation.allowsAutomaticLayout(on: display)
        else { return nil }
        return (SavedLayoutDesktop(displayID: display, spaceID: space), observation)
    }

    /// focusedWindow() can fall back to the main or first window. Only
    /// the application's focused-window attribute can confirm the choice.
    private func workspaceHasFocus(_ id: WindowID, process: Int32, reported: WindowSnapshot? = nil) -> Bool {
        workspaceFocus(id, process: process, reported: reported) == .confirmed
    }

    private func workspaceFocus(_ id: WindowID, process: Int32, reported: WindowSnapshot?) -> ApplicationFocusMatch {
        guard let tabs = system as? any TabbedWindowSystem,
              let actual = reported ?? (try? system.focusedWindow()),
              actual.id == id, actual.processIdentifier == process, !actual.isMinimized, !actual.isHidden
        else { return .unknown }
        let evidence = tabs.applicationFocus(of: actual)
        return tabs.frontmostProcessIdentifier == process ? evidence : .unknown
    }

    private func recordWorkspaceFocus(_ id: WindowID) {
        guard windowRecency.first != id else { return }
        windowRecency.removeAll { $0 == id }
        windowRecency.insert(id, at: 0)
        if windowRecency.count > 128 { windowRecency.removeLast() }
    }

    private func workspaceInventory(_ windows: [WindowSnapshot], desktop: NativeDesktopObservation?,
                                    visitOnlyIDs: Set<WindowID> = []) -> WindowInventory {
        let evidence = (system as? any WindowStackReading)?.windowServerPresence(for: Set(windows.map(\.id)))
        let verified = windows.filter { window in
            guard window.isEligible, rule(for: window).allowsDirectPlacement,
                  !system.isApplicationUnresponsive(for: window.id) else { return false }
            if let hit = evidence?[window.id] {
                return hit.processIdentifier == window.processIdentifier
                    && (hit.isOnScreen || desktop?.windowMembership[window.id]?.count == 1)
            }
            // Without WindowServer evidence only the public, current desktop sweep is usable.
            return evidence == nil || (desktop == nil && evidence?.isEmpty == true)
        }
        var offscreen = Set<WindowID>()
        let visible = Set(verified.compactMap { window -> WindowID? in
            if let hit = evidence?[window.id] {
                if !hit.isOnScreen { offscreen.insert(window.id); return nil }
                return window.id
            }
            if let spaces = desktop?.windowMembership[window.id],
               let current = desktop?.currentSpace(on: window.displayID), !spaces.contains(current) { return nil }
            return window.id
        })
        workspaceRevision &+= 1
        return WindowInventory(revision: workspaceRevision, verifiedWindows: verified, visibleWindowIDs: visible,
                               confirmedOffscreenIDs: offscreen, visitOnlyIDs: visitOnlyIDs,
                               hasExactVisibility: evidence?.isEmpty == false,
                               desktop: desktop, sessions: sessionStore)
    }

    func thumbnails(for source: WorkspaceObservation, rows: [WindowSwitcherRow], dockPreview: Bool = false) -> WindowThumbnails? {
        // Reserve a stable icon slot immediately. The first visible rows check
        // system access asynchronously before enumerating any capture sources.
        guard workspaceAvailable, windowPreviews.requested, let adapter = system as? AccessibilityWindowSystem,
              source.generation == spaceStabilizationGeneration else { return nil }
        let includeRemote = windowPreviews.includeOtherDesktops && workspaceRuntime?.switching.remote == true
        let targets = source.thumbnailTargets(for: Set(rows.map(\.id)), includeRemote: includeRemote,
                                              number: adapter.thumbnailNumber(for:pid:asOf:))
        guard !targets.isEmpty else { return nil }
        let revision = source.bindingRevision, generation = source.generation
        let session = WindowThumbnails(access: windowPreviews, targets: targets) { [weak self, weak adapter] id, target in
            guard let self, isWorkspaceCurrent(generation) else { return false }
            if target.otherDesktop != nil,
               !windowPreviews.includeOtherDesktops || workspaceRuntime?.switching.remote != true { return false }
            return adapter?.permitsThumbnail(id, target: target, asOf: revision) == true
        }
        if dockPreview {
            session.titleBarHeight = { [weak adapter] id, frame in
                await adapter?.dockTitleBarHeight(for: id, frame: frame) ?? 0
            }
        }
        return session
    }

    /// The window menu and the Dock preview can offer explicit restore
    /// actions. Hovering alone does not perform them.
    /// Hover and quick switching never inspect hidden applications.
    func otherWindows(from source: WorkspaceObservation, app: String? = nil,
                      includeRemote: Bool = true,
                      running: () -> [NSRunningApplication] = { NSWorkspace.shared.runningApplications }) -> [OtherWindow] {
        guard isWorkspaceCurrent(source.generation) else { return [] }
        var result: [OtherWindow] = []
        let fullScreen = Set(source.inventory.rows.filter(\.isFullScreen).map(\.id))
        let candidates = source.windows.filter { window in
            (window.isMinimized || window.isFullScreen || fullScreen.contains(window.id)) && !window.isHidden
                && (app == nil || app == window.bundleIdentifier)
                && rule(for: window).allowsDirectPlacement && !system.isApplicationUnresponsive(for: window.id)
        }
        if !candidates.isEmpty, let desktop = source.desktop,
           let evidence = (system as? any WindowStackReading)?.windowServerPresence(for: Set(candidates.map(\.id))) {
            var seen = Set<WindowID>()
            for window in candidates {
                guard let bundle = window.bundleIdentifier, !bundle.isEmpty,
                      seen.insert(window.id).inserted,
                      let hit = evidence[window.id], hit.processIdentifier == window.processIdentifier,
                      let spaces = desktop.windowMembership[window.id], spaces.count == 1, let space = spaces.first,
                      let current = desktop.currentSpace(on: window.displayID),
                      desktop.knownSpacesByDisplay[window.displayID]?.contains(space) == true,
                      includeRemote || current == space else { continue }
                if window.isFullScreen || desktop.fullscreenSpaceIDs.contains(space) {
                    guard !window.isMinimized, desktop.fullscreenSpaceIDs.contains(space),
                          hit.isOnScreen == (space == current) else { continue }
                    result.append(.fullScreen(window, space: space, source: source))
                } else if window.isMinimized, !hit.isOnScreen, canRememberWorkspaceChanges {
                    let owner = SavedLayoutDesktop(displayID: window.displayID, spaceID: space)
                    if current == space {
                        result.append(.minimized(window, owner, asOf: source.bindingRevision))
                    } else if let proof = DesktopNavigation(desktop, display: window.displayID), proof.order.contains(space) {
                        result.append(.minimized(window, owner, asOf: source.bindingRevision, visit: proof))
                    }
                }
            }
        }
        for application in running() where application.activationPolicy == .regular && application.isHidden {
            guard application.processIdentifier != getpid(), let bundle = application.bundleIdentifier,
                  app == nil || app == bundle, application.launchDate != nil, !application.isTerminated,
                  configuration.applicationRules.rule(for: bundle).allowsDirectPlacement else { continue }
            result.append(.hidden(application))
        }
        return result
    }

    /// Pin the original AX reference for a single focus request and verify arrival without retrying it.
    private func visitFullScreenWindow(_ window: WindowSnapshot, space: NativeSpaceID,
                                       source: WorkspaceObservation, stillRequested: () -> Bool) async -> Bool {
        let display = window.displayID
        guard let before = source.desktop, let foreground = source.frontmostPID,
              let origin = before.currentSpace(on: display), let order = before.desktopOrder[display],
              let spaces = before.knownSpacesByDisplay[display], order.count == spaces.count, Set(order) == spaces,
              spaces.contains(origin), spaces.contains(space), !spaces.contains(where: { $0.rawValue == 0 }),
              before.currentSpaceByDisplay.count == before.knownSpacesByDisplay.count,
              before.currentSpaceByDisplay.allSatisfy({ before.knownSpacesByDisplay[$0.key]?.contains($0.value) == true }),
              before.knownSpacesByDisplay.allSatisfy({ $0.key == display || spaces.isDisjoint(with: $0.value) }),
              before.fullscreenSpaceIDs.contains(space), before.windowMembership[window.id] == [space],
              let tabs = system as? any TabbedWindowSystem, let server = system as? any WindowStackReading,
              stillRequested(), !coordinator.popupHasFocus() else { return false }
        let remote = origin != space
        let arrival = source.generation + (remote ? 1 : 0)
        func check(arrived: Bool) -> Bool {
            var active = before.currentSpaceByDisplay
            if arrived { active[display] = space }
            return system.withPickerWindow(window.id, asOf: source.bindingRevision, remote: remote && !arrived) { live in
                // The coordinator brings the application forward after asking
                // for focus. Refuse if its own focused window could be a sibling.
                guard live.id == window.id, live.processIdentifier == window.processIdentifier,
                      live.bundleIdentifier == window.bundleIdentifier, live.displayID == display,
                      live.isFullScreen == window.isFullScreen, !live.isHidden, !live.isMinimized,
                      rule(for: live).allowsDirectPlacement, !system.isApplicationUnresponsive(for: live.id),
                      !tabs.isTransientPopup(live), tabs.applicationFocus(of: live) == .confirmed,
                      let desktop = system.refreshNativeDesktopObservation(),
                      desktop.currentSpaceByDisplay == active, desktop.knownSpacesByDisplay == before.knownSpacesByDisplay,
                      desktop.fullscreenSpaceIDs == before.fullscreenSpaceIDs, desktop.desktopOrder == before.desktopOrder,
                      desktop.windowMembership[live.id] == [space],
                      let hit = server.windowServerPresence(for: [live.id])?[live.id],
                      hit.processIdentifier == live.processIdentifier, hit.isOnScreen == (arrived || !remote),
                      tabs.frontmostProcessIdentifier == (arrived ? live.processIdentifier : foreground),
                      isWorkspaceCurrent(arrived ? arrival : source.generation), !Task.isCancelled, stillRequested()
                else { return false }
                if arrived || (!remote && foreground == live.processIdentifier) { return true }
                invalidateMenuPanelFocusReplay()
                return coordinator.focusWindow(live.id).isApplied
            }
        }
        guard check(arrived: false) else { return false }
        for _ in 0..<55 {
            guard !Task.isCancelled, stillRequested(), !isShutDown, hasAccessibilityPermission,
                  !isHoldingDisplayChange, spaceStabilizationGeneration <= arrival else { return false }
            if isWorkspaceCurrent(arrival), tabs.frontmostProcessIdentifier == window.processIdentifier {
                guard check(arrived: true) else { return false }
                recordWorkspaceFocus(window.id)
                rememberUserActionDisplay(display)
                return true
            }
            do { try await clock.sleep(for: .milliseconds(40)) } catch { return false }
        }
        return false
    }

    /// A minimized window cannot be visited by activating its app. Confirm
    /// that the desktop order and exact window survived the user's choice.
    func restoreVisitOrigin(_ choice: OtherWindow, generation: Int) -> SavedLayoutDesktop? {
        guard case let .minimized(expected, target, revision, proof?) = choice, isWorkspaceCurrent(generation),
              !coordinator.popupHasFocus(), let fresh = observeWorkspace(app: expected.bundleIdentifier), fresh.generation == generation,
              otherWindows(from: fresh, app: expected.bundleIdentifier, running: { [] }).contains(where: { candidate in
                  guard case let .minimized(live, owner, _, current?) = candidate else { return false }
                  return current == proof && owner == target && live.id == expected.id
                      && live.processIdentifier == expected.processIdentifier
                      && live.bundleIdentifier == expected.bundleIdentifier
              }), system.restoreBindingIsCurrent(expected.id, asOf: revision, visit: false) else { return nil }
        return .init(displayID: proof.display, spaceID: proof.current)
    }

    /// Keep the original card's binding even if the arrival read has
    /// learned newer identities for unrelated windows.
    func minimizedAfterVisit(_ choice: OtherWindow, arrival: WorkspaceArrival) -> OtherWindow? {
        guard case let .minimized(window, target, revision, .some) = choice,
              arrival.desktop == target, isWorkspaceCurrent(arrival.generation),
              let arrived = observeWorkspace(includeRemote: false), arrived.generation == arrival.generation,
              arrived.windows.contains(where: { $0.id == window.id && $0.isMinimized }),
              system.restoreBindingIsCurrent(window.id, asOf: revision, visit: false) else { return nil }
        return .minimized(window, target, asOf: revision)
    }

    /// A second check immediately before the write binds a minimized window
    /// to its original process and its current desktop. A hidden app is an
    /// explicit app-level choice and never claims a particular window.
    func restoreOtherWindow(_ choice: OtherWindow, generation: Int,
                            focusIfRequested: (@MainActor () -> Bool)? = nil) async -> Bool {
        guard isWorkspaceCurrent(generation), !Task.isCancelled else { return false }
        switch choice {
        case let .fullScreen(window, space, source):
            guard generation == source.generation, let focusIfRequested else { return false }
            return await visitFullScreenWindow(window, space: space, source: source, stillRequested: focusIfRequested)
        case let .hidden(application):
            return await coordinator.showHiddenApplication(application) {
                self.isWorkspaceCurrent(generation)
                    && self.configuration.applicationRules.rule(for: application.bundleIdentifier).allowsDirectPlacement
            }
        case let .minimized(window, owner, revision, visit):
            // An AX element can be rebound to another native window of
            // the same process between the card, the visit and the raise.
            func stillBound() -> Bool {
                system.restoreBindingIsCurrent(window.id, asOf: revision, visit: false)
            }
            guard visit == nil, canRememberWorkspaceChanges, rule(for: window).allowsDirectPlacement,
                  owner.displayID == window.displayID, stillBound() else { return false }
            let foreground = focusIfRequested == nil ? nil : (system as? any TabbedWindowSystem)?.frontmostProcessIdentifier
            let restored = system.withPickerWindow(window.id, asOf: revision, remote: false) { live in
                coordinator.restoreMinimizedWindow(window, live: live) {
                    guard !self.system.hiddenApplicationWindowIDs.contains(window.id),
                          let observation = self.system.refreshNativeDesktopObservation(),
                          observation.currentSpace(on: owner.displayID) == owner.spaceID,
                          self.system.desktopForRestoring([window.id], in: observation).windowMembership[window.id] == [owner.spaceID],
                          observation.allowsAutomaticLayout(on: owner.displayID),
                          let hit = (self.system as? any WindowStackReading)?.windowServerPresence(for: [window.id])?[window.id],
                          hit.processIdentifier == window.processIdentifier, !hit.isOnScreen else { return false }
                    return self.canRememberWorkspaceChanges && self.isWorkspaceCurrent(generation)
                        && !Task.isCancelled && focusIfRequested?() != false && stillBound()
                }
            }
            if restored, let focusIfRequested, let foreground {
                await focusAfterRestore(window, on: owner, generation: generation, foreground: foreground) {
                    focusIfRequested() && stillBound()
                }
            }
            return restored
        }
    }

    // MARK: Restore Setup brings windows to their desktop

    enum WorkspaceCarry {
        case arrived(WorkspaceArrival), refused
        /// The user clicked or typed. The window can be on any desktop of the way.
        case interrupted
    }

    /// Takes one window along to another desktop of its display.
    func carryWorkspaceWindow(_ id: WindowID, from origin: SavedLayoutDesktop, to target: NativeSpaceID, started: TimeInterval,
                              otherShortcuts: Bool, stepping: @escaping @MainActor (NativeSpaceID, NativeSpaceID) -> Void,
                              authorized: @escaping () -> Bool) async -> WorkspaceCarry {
        guard workspaceAvailable, let topology = workspaceTopology(), topology.windowMembership[id] == [origin.spaceID],
              let route = DesktopRoute(from: origin, to: target, observation: topology) else { return .refused }
        let generation = spaceStabilizationGeneration
        let since: TimeInterval
        switch await coordinator.carryWindow(id, on: route, since: started, otherShortcuts: otherShortcuts,
                                             setupProgress: resultPill, stepping: stepping, allowed: authorized) {
        case let .arrived(time): since = time
        case .refused: return .refused
        case .interrupted: return .interrupted
        }
        // The layout of the new desktop starts only after macOS reports the switch.
        let deadline = clock.now + .seconds(4)
        while clock.now < deadline, authorized() {
            if spaceStabilizationGeneration > generation, !isStabilizingSpace, let desktop = workspaceTopology(),
               desktop.currentSpace(on: origin.displayID) == target {
                return .arrived(.init(desktop: .init(displayID: origin.displayID, spaceID: target), observation: desktop,
                                      generation: spaceStabilizationGeneration, inputSince: since))
            }
            do { try await clock.sleep(for: .milliseconds(40)) } catch { return .refused }
        }
        return .refused
    }

    /// Known windows that did not answer this read, with their desktops. Only
    /// a visit shows whether such a window is still open.
    func silentWorkspaceWindows(in state: WorkspaceObservation) -> [(app: String?, desktop: SavedLayoutDesktop)] {
        guard let desktop = state.desktop else { return [] }
        let observed = Set(state.windows.map(\.id))
        let places = desktop.windowMembership.compactMapValues { $0.count == 1 ? $0.first : nil }
            .merging(state.unresolvedPickerSpaces) { $1 }
        return places.sorted { $0.key < $1.key }.compactMap { id, space in
            guard !observed.contains(id), let display = desktop.desktopOrder.first(where: { $0.value.contains(space) })?.key,
                  !desktop.fullscreenSpaceIDs.contains(space) else { return nil }
            return (system.applicationBundle(of: id)?.lowercased(), .init(displayID: display, spaceID: space))
        }
    }

    /// The window comes back on the desktop that shows. That is its own.
    func unminimizeWorkspaceWindow(_ window: WindowSnapshot, on desktop: SavedLayoutDesktop) async -> Bool {
        await restoreOtherWindow(.minimized(window, desktop, asOf: workspaceBindingRevision), generation: spaceStabilizationGeneration)
    }

    /// Moves a window to the desktop that another display shows. The layout
    /// that follows gives it its place.
    func moveWorkspaceWindow(_ window: WindowSnapshot, to display: DisplaySnapshot) -> Bool {
        let area = display.visibleFrame
        let size = BTSize(width: min(window.frame.size.width, area.size.width), height: min(window.frame.size.height, area.size.height))
        let frame = BTRect(x: area.minX + (area.size.width - size.width) / 2, y: area.minY + (area.size.height - size.height) / 2,
                           width: size.width, height: size.height)
        let isMoved = coordinator.applyPlacements([.init(windowID: window.id, frame: frame)], recordHistory: false,
                                                  displayDestinations: [window.id: display.id]).isApplied
        if isMoved, window.displayID != display.id {
            // The display that lost the window fills the empty pane now.
            pendingWindowEvents.recordTopologyChange()
            schedulePendingWindowEvents()
        }
        return isMoved
    }

    enum WorkspacePlacementResult { case placed, refused(larger: Bool), moved, changed }

    /// Each individual try can follow a pause. The batch's review still has to authorize this window.
    func tryWorkspacePlacement(_ placement: Placement, on desktop: SavedLayoutDesktop, from review: SavedLayoutApplySnapshot,
                               validating isCurrent: () -> Bool, pause: () async throws -> Void) async -> WorkspacePlacementResult {
        let id = placement.windowID, display = desktop.displayID
        guard let before = review.windows.first(where: { $0.id == id }), before.displayID == display,
              review.observation.windowMembership[id] == [desktop.spaceID],
              let owner = review.sessionOwners?[display], owner.nativeSpaceID == desktop.spaceID,
              let area = review.displays.first(where: { $0.id == display })?.visibleFrame else { return .changed }
        func participant() -> WindowSnapshot? {
            guard canRememberWorkspaceChanges, isWorkspaceCurrent(review.generation), isCurrent(),
                  let visible = try? system.cachedVisibleWindows(refreshing: [id]) ?? observeVisibleWindows(forRestore: true),
                  let observation = workspaceTopology(), observation.currentSpace(on: display) == desktop.spaceID,
                  observation.allowsAutomaticLayout(on: display), observation.windowMembership[id] == [desktop.spaceID],
                  let window = observation.windowsOnCurrentSpaces(visible.filter { $0.id == id }).first,
                  window.displayID == display, window.processIdentifier == before.processIdentifier,
                  window.bundleIdentifier == before.bundleIdentifier, window.constraints.isMovable, isWorkspaceLayoutWindow(window),
                  system.workArea(for: display) == area, sessionStore.session(for: display)?.equalsIgnoringTabbedReturns(owner) == true,
                  workspaceBindingsAreCurrent([id], asOf: review.workspaceBindingRevision) else { return nil }
            return window
        }
        guard let start = participant() else { return .changed }
        // A failed batch can leave a window at the requested origin with a newly revealed minimum.
        // Never probe over another move, even if the original handle is still current.
        guard start.frame.approximatelyEquals(before.frame, tolerance: 2) else {
            return start.tookPlace(at: placement.frame, in: area) ? .placed : .moved
        }
        let outcome = coordinator.applyPlacements([placement], recordHistory: false, revalidateBeforeEachWrite: true) {
            guard let window = participant() else { return false }
            return window.frame.approximatelyEquals(before.frame, tolerance: 2) || window.tookPlace(at: placement.frame, in: area)
        }
        // The app can answer first and move its window back after that.
        if outcome.isApplied { try? await pause() }
        guard let actual = participant() else { return .changed }
        if outcome.isApplied, actual.tookPlace(at: placement.frame, in: area) { return .placed }
        guard actual.frame.approximatelyEquals(before.frame, tolerance: 2) else { return .moved }
        return .refused(larger: actual.isLarger(than: placement.frame))
    }

    /// The window with the keyboard would bring its own tab to the front again, as would an app that
    /// just opened. The planned tab of that pane takes the keyboard instead.
    private func focusPlannedTab(of session: SavedLayoutSession, on desktop: SavedLayoutDesktop) {
        guard case let .tabbed(state) = session, system.nativeDesktopObservation()?.currentSpace(on: desktop.displayID) == desktop.spaceID,
              let focused = (try? system.focusedWindow()) ?? nil, isFrontmost(focused), isApplicationFocusedWindow(focused),
              let planned = state.pane(containing: focused.id)?.selected, planned != focused.id else { return }
        tabbedFocusSuppressedUntil = tabbedClock.now.advanced(by: .milliseconds(300))
        tabbedIntendedFocus = IntendedTabFocus(windowID: planned, until: tabbedClock.now.advanced(by: .seconds(1)))
        _ = coordinator.focusTabbedWindow(planned)
    }

    func showWorkspaceApplication(_ bundleIdentifier: String) async -> Bool {
        let hidden = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).filter { !$0.isTerminated && $0.isHidden }
        guard hidden.count == 1 else { return false }
        return await coordinator.showHiddenApplication(hidden[0]) { !Task.isCancelled }
    }

    func openWorkspaceWindow(of bundleIdentifier: String, process: Int32, authorized: @escaping @MainActor @Sendable () -> Bool) async -> Bool {
        await coordinator.requestNewApplicationWindow(processIdentifier: process, bundleIdentifier: bundleIdentifier,
                                                      validating: authorized) == .requested
    }

    /// macOS switches only the desktops of the display with the pointer.
    func keepPointer(on display: DisplayID) {
        guard let frame = system.display(id: display)?.frame, system is AccessibilityWindowSystem else { return }
        coordinator.keepPointer(in: frame)
    }
    /// Save, Restore or Apply is over. The user gets the pointer and the keyboard back.
    func returnInput() {
        coordinator.returnPointer()
        coordinator.returnKeyboard()
    }
    func takeKeyboardFromPasswordField(waitingSince start: TimeInterval) async -> Bool {
        guard !displayChangeScreenIsLocked() else { return false }
        return await coordinator.takeKeyboardFromPasswordField(waitingSince: start)
    }

    func leaveFullScreen(on display: DisplayID, since: TimeInterval, allowed: () -> Bool) async -> TimeInterval? {
        keepPointer(on: display)
        return await coordinator.leaveFullScreen(on: display, since: since) { !Task.isCancelled && allowed() }
    }

    /// A direct Dock choice asks for focus too. Wait for the exact window
    /// to appear, then use the same checks as any other window selection.
    /// The window menu only asks to restore and never schedules a raise.
    private func focusAfterRestore(_ window: WindowSnapshot, on owner: SavedLayoutDesktop,
                                   generation: Int, foreground: Int32,
                                   stillRequested: @escaping @MainActor () -> Bool) async {
        guard let server = system as? any WindowStackReading else { return }
        var previous: BTRect?
        for _ in 0..<12 {
            do { try await clock.sleep(for: .milliseconds(90)) } catch { return }
            guard !Task.isCancelled, stillRequested(), isWorkspaceCurrent(generation) else { return }
            // WindowServer marks the window on screen while the Dock is
            // still animating it. AXWindows can time out during that interval.
            let frame = server.windowServerFrames(for: [window.id])?[window.id]
            defer { previous = frame }
            guard let frame, !frame.isEmpty, frame == previous, canRememberWorkspaceChanges else { continue }
            guard let hit = server.windowServerPresence(for: [window.id])?[window.id],
                  hit.processIdentifier == window.processIdentifier else { return }
            guard hit.isOnScreen else { continue }
            guard let current = observeWorkspace(includeRemote: false, app: window.bundleIdentifier),
                  current.generation == generation,
                  current.frontmostPID == foreground || current.frontmostPID == window.processIdentifier,
                  current.desktop?.currentSpace(on: owner.displayID) == owner.spaceID,
                  let row = current.inventory.rows.first(where: { $0.id == window.id }),
                  row.displayID == owner.displayID, row.spaces == [owner.spaceID], row.location == .visible,
                  row.processIdentifier == window.processIdentifier, row.bundleIdentifier == window.bundleIdentifier,
                  !row.isHiddenTab, !row.isFullScreen else { return }
            if current.focusedID == window.id {
                if current.frontmostPID == window.processIdentifier && stillRequested() {
                    showFocusHalo(on: window.id, reason: .windowSwitcher, stillRequested: stillRequested)
                }
            } else {
                focusWorkspaceWindow(window.id, from: current) {
                    !Task.isCancelled && self.canRememberWorkspaceChanges && stillRequested()
                }
            }
            return
        }
    }

    func observeWorkspace(includeRemote: Bool = true, app: String? = nil) -> WorkspaceObservation? {
        guard workspaceAvailable else { return nil }
        // Focus can establish a previously unknown AX identity. Resolve it
        // before pinning the picker revision so that it cannot invalidate a
        // first-visit card in the observation we are still constructing.
        let reported = try? system.focusedWindow()
        guard workspaceAvailable, let windows = try? system.pickerWindows(includeRemote: includeRemote, app: app),
              workspaceAvailable else { return nil }
        let bindingRevision = system.pickerBindingRevision
        // Supplement this presentation only. The layout engine still sees
        // only the windows it observed through Accessibility.
        var desktop = system.nativeDesktopObservation()
        if let current = desktop {
            let minimized = Set(windows.lazy.filter { $0.isMinimized && (app == nil || app == $0.bundleIdentifier) }.map(\.id))
            if !minimized.isEmpty { desktop = system.desktopForRestoring(minimized, in: current) }
        }
        if includeRemote, canRememberWorkspaceChanges { system.confirmClosedWindows() }
        for id in system.closedWindowIDs { desktop?.windowMembership[id] = nil }
        let visits = includeRemote ? system.pickerVisitSpaces : [:]
        for (id, space) in visits { desktop?.windowMembership[id] = [space] }
        // An application with no windows here can still report the main
        // window on another desktop as focused. It must remain selectable.
        let frontmost = (system as? any TabbedWindowSystem)?.frontmostProcessIdentifier
        let focused = reported.flatMap { window -> WindowSnapshot? in
            guard window.processIdentifier == frontmost, !window.isHidden, !window.isMinimized,
                  visits[window.id] == nil else { return nil }
            guard let desktop else { return window }
            return desktop.windowsOnCurrentSpaces([window]).first
        }
        if let focused { recordWorkspaceFocus(focused.id) }
        let rank = Dictionary(uniqueKeysWithValues: windowRecency.enumerated().map { ($1, $0) })
        let sorted = windows.sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        let target = (focused?.displayID ?? userActionDisplayID).flatMap { display in
            desktop?.currentSpace(on: display).map { SavedLayoutDesktop(displayID: display, spaceID: $0) }
        }
        let inventory = workspaceInventory(sorted, desktop: desktop, visitOnlyIDs: Set(visits.keys))
        var incomplete = includeRemote ? system.omittedPickerProcesses : []
        if includeRemote {
            let unread = system.unlocatedPickerBundles.union(system.unreadVisibleApplicationBundles)
            if !unread.isEmpty {
                for window in windows where unread.contains("") || unread.contains(window.bundleIdentifier ?? "") {
                    incomplete.insert(window.processIdentifier)
                }
            }
        }
        return WorkspaceObservation(inventory: inventory, windows: sorted, desktop: desktop,
                                    frontmostPID: frontmost, focusedID: focused?.id, generation: spaceStabilizationGeneration,
                                    target: target, bindingRevision: bindingRevision,
                                    unresolvedPickerSpaces: includeRemote ? system.unresolvedPickerSpaces : [:],
                                    incompleteActivationProcesses: incomplete,
                                    unreadApplications: system.unreadVisibleApplicationBundles)
    }

    enum WorkspaceVisit {
        case activated(WorkspaceObservation)
        case navigate(from: SavedLayoutDesktop, to: NativeSpaceID, afterActivation: Bool)
        case unavailable
    }

    /// Activation can choose a desktop when the whole app is there. It
    /// cannot identify a sibling. Verify the exact window again on arrival.
    func requestWorkspaceVisit(_ id: WindowID, from source: WorkspaceObservation,
                               afterActivation: Bool = false, stillRequested: () -> Bool = { true }) -> WorkspaceVisit {
        guard workspaceAvailable, spaceStabilizationGeneration == source.generation,
              let row = source.inventory.rows.first(where: { $0.id == id }), row.location == .remote,
              let bundle = row.bundleIdentifier, !row.isFullScreen, !coordinator.popupHasFocus(),
              let fresh = observeWorkspace(app: bundle), fresh.generation == source.generation,
              let foreground = source.frontmostPID,
              fresh.frontmostPID == foreground || (afterActivation && fresh.frontmostPID == row.processIdentifier),
              case let .visitAndRecheck(display, space) = source.inventory.resolve(id, in: fresh.inventory),
              let evidence = (system as? any WindowStackReading)?.windowServerPresence(for: [id])?[id],
              evidence.processIdentifier == row.processIdentifier, !evidence.isOnScreen,
              pickerBindingMatches(row, in: source), workspaceAvailable, spaceStabilizationGeneration == source.generation
        else { return .unavailable }
        guard !Task.isCancelled, stillRequested() else { return .unavailable }
        settingsForeground.clear()
        var attemptedActivation = afterActivation
        if !afterActivation, !row.requiresVisit, coordinator.desktopFollowsApplications, fresh.canActivate(row) {
            switch activateForVisit(row, in: fresh, presented: source, allowed: stillRequested) {
            case .sent: return .activated(fresh)
            case .stale: return .unavailable
            case .declined:
                attemptedActivation = true
                guard !Task.isCancelled, stillRequested() else { return .unavailable }
            }
        }
        guard let current = fresh.desktop, let proof = DesktopNavigation(current, display: display),
              proof.order.contains(space), proof.current != space else { return .unavailable }
        if afterActivation {
            // A delayed fallback must still refer to the original numbered
            // desktop and the same foreground app or the one we activated.
            guard let before = source.desktop, DesktopNavigation(before, display: display) == proof else { return .unavailable }
        }
        return .navigate(from: .init(displayID: display, spaceID: proof.current), to: space,
                         afterActivation: attemptedActivation)
    }

    enum VisitStatus { case waiting, confirmingFocus, arrived, cancelled }

    /// A provisional raise can be rolled back. Only the placement that
    /// accepted this particular selection can confirm it.
    private func committedTabSelection(_ check: WorkspaceVisitCheck, id: WindowID, on display: DisplayID,
                                       space: NativeSpaceID) -> Bool {
        guard check.selectingTab == id, let commit = check.tabCommit,
              let current = sessionStore.session(for: display) else { return false }
        return current.id == commit.session && current.revision == commit.revision && current.nativeSpaceID == space
            && current.mode == .tabbed && !current.automaticWritesSuspended
            && current.tabbedState?.selectedWindowIDs.contains(id) == true
    }

    func verifyWorkspaceVisit(_ id: WindowID, from source: WorkspaceObservation, navigated: Bool = false,
                              arrivalGeneration: Int? = nil, check: WorkspaceVisitCheck = .init(),
                              stillRequested: @escaping @MainActor () -> Bool = { true }) -> VisitStatus {
        let expected = arrivalGeneration ?? source.generation + 1
        guard !isShutDown, hasAccessibilityPermission, !isHoldingDisplayChange, !isWindowGestureActive,
              expected > source.generation, spaceStabilizationGeneration <= expected else { return .cancelled }
        if isStabilizingSpace || spaceStabilizationGeneration < expected { return .waiting }
        guard workspaceAvailable, stillRequested(), let target = source.inventory.rows.first(where: { $0.id == id }),
              target.location == .remote, let space = target.spaces.first else { return .cancelled }
        if isTabbedBusy(on: target.displayID) {
            return check.selectingTab == nil ? .waiting : .confirmingFocus
        }
        if check.selectingTab != nil, !committedTabSelection(check, id: id, on: target.displayID, space: space) {
            return .cancelled
        }
        guard let arrived = observeWorkspace(includeRemote: false, app: target.bundleIdentifier),
              arrived.generation == expected, arrived.desktop?.currentSpace(on: target.displayID) == space,
              pickerBindingMatches(target, in: source) else { return .cancelled }
        // A Space can settle one observation before AXWindows includes the
        // requested document. Wait for it without selecting a sibling.
        guard let row = arrived.inventory.rows.first(where: { $0.id == id }) else { return .waiting }
        guard navigated || arrived.frontmostPID == row.processIdentifier else { return .cancelled }
        WorkspaceVisitCheck.trace("TargetAvailable")
        switch source.inventory.resolve(id, in: arrived.inventory, afterVisit: true) {
        case .focus:
            let reported = arrived.focusedID == id && arrived.frontmostPID == row.processIdentifier
            let window = reported ? arrived.windows.first { $0.id == id } : nil
            let focus = reported ? workspaceFocus(id, process: row.processIdentifier, reported: window) : .unknown
            var focused = focus == .confirmed
            // A main-window fallback can name the target when the app says
            // no window has focus. Allow one request in that case. An
            // unreadable focus, popup or sibling cannot authorize it.
            if !reported || (window != nil && focus == .noWindow) {
                if check.focusRequested { return .confirmingFocus }
                guard navigated || source.canActivate(target) else { return .cancelled }
                switch attemptWorkspaceFocus(id, from: arrived, confirmLocally: false,
                                             unfocusedFallback: window, stillRequested: stillRequested) {
                case .rejected: return .cancelled
                case .inconclusive: break
                case .requested:
                    check.focusRequested = true
                    focused = workspaceHasFocus(id, process: row.processIdentifier)
                case .confirmed:
                    focused = workspaceHasFocus(id, process: row.processIdentifier)
                }
            }
            guard isWorkspaceCurrent(expected), pickerBindingMatches(target, in: source),
                  stillRequested() else { return .cancelled }
            guard focused else { return .confirmingFocus }
            recordWorkspaceFocus(id)
            WorkspaceVisitCheck.trace("KeyboardFocusConfirmed")
            showFocusHalo(on: id, reason: .windowSwitcher, stillRequested: stillRequested)
            return stillRequested() ? .arrived : .cancelled
        case .selectTab:
            guard !check.focusRequested else { return .cancelled }
            let selection = WorkspaceVisitCheck.TabSelection(check: check, bindingIsCurrent: { [weak self] in
                guard let self, self.isWorkspaceCurrent(expected) else { return false }
                return self.pickerBindingMatches(target, in: source) && self.pickerBindingMatches(row, in: arrived)
            }, requested: stillRequested)
            guard focusWorkspaceWindow(id, from: arrived, confirmLocally: false,
                                       tabVisit: selection, stillRequested: stillRequested) else { return .cancelled }
            check.focusRequested = true
            return .confirmingFocus
        default: return .cancelled
        }
    }

    /// Recheck only the exact clicked window. Focus, close and minimize
    /// must never substitute another window from the same application.
    private func verifiedWorkspaceTarget(_ id: WindowID, from source: WorkspaceObservation, actionWindow: WindowSnapshot? = nil)
        -> (WindowInventory.Row, NativeDesktopObservation?, WindowInventory.Decision)? {
        guard workspaceAvailable, source.generation == spaceStabilizationGeneration,
              let row = source.inventory.rows.first(where: { $0.id == id }),
              row.location == .visible || (actionWindow != nil && row.location == .remote && row.canCloseOrMinimize),
              !nativeFullscreenDisplayIDs.contains(row.displayID), !isTabbedBusy(on: row.displayID),
              let tabs = system as? any TabbedWindowSystem, let foreground = source.frontmostPID,
              !coordinator.popupHasFocus(), system.connectedDisplayIDs().contains(row.displayID)
        else { return nil }
        let target = actionWindow ?? (try? system.windowSnapshots(ids: [id]).first)
        guard let window = target, window.id == id, !tabs.isTransientPopup(window) else { return nil }
        if row.location == .remote {
            switch tabs.applicationFocus(of: window) {
            case .unknown, .otherWindow(isTransientPopup: true): return nil
            case .confirmed, .noWindow, .otherWindow: break
            }
        }
        let desktop = system.refreshNativeDesktopObservation()
        guard (desktop != nil) == (source.desktop != nil),
              desktop?.allowsAutomaticLayout(on: row.displayID) != false,
              workspaceAvailable, source.generation == spaceStabilizationGeneration,
              tabs.frontmostProcessIdentifier == foreground else { return nil }
        let fresh = workspaceInventory([window], desktop: desktop)
        guard let checked = fresh.rows.first else { return nil }
        return (checked, desktop, source.inventory.resolve(id, in: fresh))
    }

    func performSwitcherAction(_ action: WindowSwitcherAction, on id: WindowID, from source: WorkspaceObservation) -> Bool {
        guard isWorkspaceCurrent(source.generation),
              let original = source.inventory.rows.first(where: { $0.id == id }), original.canCloseOrMinimize
        else { return false }
        return system.withPickerWindow(id, asOf: source.bindingRevision, remote: original.location == .remote) { window in
            guard let (row, _, decision) = verifiedWorkspaceTarget(id, from: source, actionWindow: window),
                  row.canCloseOrMinimize, original.location == row.location else { return false }
            // A direct button press never visits the Space, raises a window or activates its app.
            switch decision {
            case .focus where row.location == .visible, .visitAndRecheck where row.location == .remote: break
            default: return false
            }
            invalidateMenuPanelFocusReplay()
            switch action {
            case .close: return coordinator.closeWindow(id).isApplied
            case .minimize: return coordinator.minimizeWindow(id).isApplied
            }
        }
    }

    /// Bring the chosen window forward, then place it like any other window action.
    func placeWorkspaceWindow(_ action: WindowAction, id: WindowID, from source: WorkspaceObservation) -> Bool {
        guard isWorkspaceCurrent(source.generation),
              let row = source.inventory.rows.first(where: { $0.id == id }), row.canCloseOrMinimize, row.location == .visible,
              focusWorkspaceWindow(id, from: source, localPick: true),
              let window = try? system.windowSnapshots(ids: [id]).first, window.id == id,
              window.processIdentifier == row.processIdentifier else { return false }
        perform(action, halo: .command, window: window)
        return true
    }

    /// Hide or quit the application of the chosen window. Quit asks like the
    /// Dock does, so the application can offer to save changes.
    func performApplicationAction(_ action: WindowApplicationAction, on id: WindowID, from source: WorkspaceObservation) -> Bool {
        guard isWorkspaceCurrent(source.generation), let row = source.inventory.rows.first(where: { $0.id == id }),
              row.processIdentifier != getpid(), let bundle = row.bundleIdentifier, action.isAllowed(for: bundle),
              pickerBindingMatches(row, in: source),
              // A closed window can stay in the list off screen.
              let hit = windowServerPresence(for: [id])?[id], hit.processIdentifier == row.processIdentifier,
              hit.isOnScreen || row.location != .visible else { return false }
        return applicationControl(action, row.processIdentifier, bundle)
    }

    @discardableResult
    func focusWorkspaceWindow(_ id: WindowID, from source: WorkspaceObservation, confirmLocally: Bool = true,
                              unfocusedFallback: WindowSnapshot? = nil,
                              tabVisit: WorkspaceVisitCheck.TabSelection? = nil, localPick: Bool = false,
                              stillRequested: @escaping @MainActor () -> Bool = { true }) -> Bool {
        switch attemptWorkspaceFocus(id, from: source, confirmLocally: confirmLocally,
                                     unfocusedFallback: unfocusedFallback, tabVisit: tabVisit,
                                     localPick: localPick, stillRequested: stillRequested) {
        case .confirmed, .requested: return true
        case .inconclusive, .rejected: return false
        }
    }

    /// A focus read can change while the target is being verified. Only a
    /// dispatched request consumes the visit's single opportunity to raise.
    private enum WorkspaceFocusAttempt { case confirmed, requested, inconclusive, rejected }

    private func attemptWorkspaceFocus(
        _ id: WindowID, from source: WorkspaceObservation, confirmLocally: Bool,
        unfocusedFallback: WindowSnapshot? = nil, tabVisit: WorkspaceVisitCheck.TabSelection? = nil,
        localPick: Bool = false, stillRequested: @escaping @MainActor () -> Bool
    ) -> WorkspaceFocusAttempt {
        // Targeted AX reads can take long enough for a click or a new chord.
        guard let (row, desktop, decision) = verifiedWorkspaceTarget(id, from: source),
              stillRequested(), pickerBindingMatches(row, in: source) else { return .rejected }
        settingsForeground.clear()
        switch decision {
        case .selectTab:
            guard let session = sessionStore.session(for: row.displayID), !session.automaticWritesSuspended,
                  session.tabbedState?.hiddenWindowIDs.contains(id) == true,
                  let space = desktop?.currentSpace(on: row.displayID), session.nativeSpaceID == space,
                  desktop?.windowMembership[id] == [space] else { return .rejected }
            invalidateMenuPanelFocusReplay()
            guard confirmLocally || tabVisit != nil else { return .rejected }
            // The short correction window needs only the original binding
            // and input boundary. Release the rest of the picker inventory.
            let selection = tabVisit ?? WorkspaceVisitCheck.TabSelection(check: .init(), bindingIsCurrent: {
                [weak self, generation = source.generation, revision = source.bindingRevision, visit = row.requiresVisit] in
                guard let self, self.isWorkspaceCurrent(generation) else { return false }
                return self.system.restoreBindingIsCurrent(id, asOf: revision, visit: visit)
            }, requested: stillRequested)
            selection.check.selectingTab = id
            handleTabbed(.select(id), on: row.displayID, tabVisit: selection)
            if confirmLocally, let pending = tabbedTasks[row.displayID] {
                Task { @MainActor [weak self] in
                    await pending.value
                    guard let self, !pending.isCancelled, selection.requested(),
                          !self.isTabbedBusy(on: row.displayID),
                          self.committedTabSelection(selection.check, id: id, on: row.displayID, space: space)
                    else { return }
                    let confirmed = self.workspaceHasFocus(id, process: row.processIdentifier)
                    guard selection.allowsRaise() else { return }
                    if localPick {
                        let until = self.tabbedClock.now.advanced(by: .seconds(1))
                        self.tabbedIntendedFocus = IntendedTabFocus(windowID: id, until: until,
                                                                    pick: selection, confirmed: confirmed)
                        if !confirmed {
                            self.warnUnconfirmedFocus(on: id, display: row.displayID, pick: selection, until: until)
                        }
                    }
                    if confirmed { self.confirmLocalPickerFocus(id, pick: selection) }
                }
            }
            return .requested
        case .focus:
            guard tabVisit == nil else { return .rejected }
            if let unfocusedFallback {
                let focus = workspaceFocus(id, process: row.processIdentifier, reported: unfocusedFallback)
                guard stillRequested(), pickerBindingMatches(row, in: source), isWorkspaceCurrent(source.generation)
                else { return .rejected }
                switch focus {
                case .confirmed: return .confirmed
                case .unknown: return .inconclusive
                case .otherWindow: return .rejected
                case .noWindow: break
                }
            }
            invalidateMenuPanelFocusReplay()
            guard coordinator.focusWindow(id).isApplied else { return .rejected }
            // A remote visit confirms focus once, against its original
            // binding. Do not repeat those reads in this nested raise.
            if !confirmLocally {
                return pickerBindingMatches(row, in: source) && stillRequested() ? .requested : .rejected
            }
            let focused = workspaceHasFocus(id, process: row.processIdentifier)
            guard pickerBindingMatches(row, in: source) else { return .rejected }
            if focused, stillRequested() {
                recordWorkspaceFocus(id)
                WorkspaceVisitCheck.trace("KeyboardFocusConfirmed")
                showFocusHalo(on: id, reason: .windowSwitcher, stillRequested: stillRequested)
            }
            return .requested
        case .visitAndRecheck, .manual, .cancel:
            return .rejected
        }
    }
}
