import AppKit
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@Test(.macOSTestApplication) func stageManagerThumbnailFramesAreRejected() {
    let full = BTRect(x: 100, y: 100, width: 800, height: 600)
    let decorated = BTRect(x: 100, y: 99, width: 800, height: 601)
    let thumbnail = BTRect(x: 20, y: 100, width: 160, height: 120)
    #expect(OnscreenWindowMatcher.matches(accessibilityFrame: full, windowServerFrame: decorated))
    #expect(!OnscreenWindowMatcher.matches(accessibilityFrame: full, windowServerFrame: thumbnail))
}

@Test(.macOSTestApplication) func windowSnapshotsKeepDisplayOrderAtEdgesAndOutsideTheScreens() {
    typealias System = AccessibilityWindowSystem
    let primary: System.SnapshotDisplay = (DisplayID(rawValue: "primary"), BTRect(x: 0, y: 0, width: 900, height: 600))
    let above: System.SnapshotDisplay = (DisplayID(rawValue: "above"), BTRect(x: 0, y: -500, width: 900, height: 500))
    let left: System.SnapshotDisplay = (DisplayID(rawValue: "left"), BTRect(x: -800, y: 0, width: 800, height: 600))
    let screens = [primary, above, left].sorted(by: System.precedes)
    #expect(screens.map(\.id) == [left.id, above.id, primary.id])
    #expect(System.display(containing: BTPoint(x: 0, y: 10), in: screens)?.id == left.id)
    #expect(System.display(containing: BTPoint(x: 450, y: 0), in: screens)?.id == above.id)
    #expect(System.display(containing: BTPoint(x: 450, y: 340), in: screens)?.frame == primary.frame)
    #expect(System.display(containing: BTPoint(x: 1200, y: 10), in: screens)?.id == left.id)
    #expect(System.display(containing: BTPoint(x: 0, y: 0), in: []) == nil)
}

@Test(.macOSTestApplication) @MainActor
func measuredWorkAreasUseTheSameDockAndCoordinatesAsDisplaySnapshots() {
    let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let id = DisplayID(rawValue: "left")
    let frame = BTRect(x: -1200, y: -100, width: 1200, height: 820)
    let visible = CGRect(x: -1190, y: 200, width: 1170, height: 770)
    func area(_ dock: DockFootprint?) -> BTRect {
        AccessibilityWindowSystem.MeasuredScreen.workArea(
            in: (id, frame), visibleFrame: visible, mainFrame: main, dock: dock
        )
    }
    let expected = BTRect(x: -1190, y: -70, width: 1170, height: 770)
    #expect(area(nil) == expected)
    #expect(area(DockFootprint(displayID: DisplayID(rawValue: "other"), edge: .bottom, thickness: 120)) == expected)
    for edge in [DockEdge.left, .right, .bottom] {
        let dock = DockFootprint(displayID: id, edge: edge, thickness: 120)
        #expect(area(dock) == dock.workArea(fullFrame: frame, appKitVisibleFrame: expected))
    }
}

@Test(.macOSTestApplication) @MainActor
func targetedDisplayLookupsKeepScreenIdentityAndScale() throws {
    let screen = try #require(NSScreen.screens.first)
    let frame = CoordinateConverter.toTopLeft(screen.frame, mainScreenFrame: screen.frame)
    let id = DisplayID(rawValue: "primary")
    let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    let measured = AccessibilityWindowSystem.MeasuredScreen(bounds: (id, frame), screen: screen, number: number)
    let display = measured.snapshot(mainFrame: screen.frame, dock: nil)
    #expect(display.id == id)
    #expect(display.frame == frame)
    #expect(display.scaleFactor == Double(screen.backingScaleFactor))
    #expect(display.isMain == (screen == NSScreen.main))
    if let number, let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() {
        #expect(display.persistentIdentifier == (CFUUIDCreateString(nil, uuid) as String))
    }
    let unnamed = AccessibilityWindowSystem.MeasuredScreen(bounds: (id, frame), screen: screen, number: nil)
    #expect(unnamed.snapshot(mainFrame: screen.frame, dock: nil).persistentIdentifier == nil)
}

@Test(.macOSTestApplication) func windowSystemNeverManagesItsOwnApplicationWindows() {
    #expect(!AccessibilityWindowSystem.shouldManageApplication(
        processIdentifier: 42,
        ownProcessIdentifier: 42,
        activationPolicy: .regular,
        isHidden: false,
        includeHidden: false
    ))
    #expect(AccessibilityWindowSystem.shouldManageApplication(
        processIdentifier: 43,
        ownProcessIdentifier: 42,
        activationPolicy: .regular,
        isHidden: false,
        includeHidden: false
    ))
}

/// A failed read of a title-bar button, or of its enabled state, is not
/// evidence for a popup verdict; only an absent attribute is.
@Test(.macOSTestApplication) func popupButtonReadsMapFailuresToUnreadable() {
    typealias System = AccessibilityWindowSystem
    #expect(System.buttonState(reference: .attributeUnsupported, enabled: nil) == .missing)
    #expect(System.buttonState(reference: .noValue, enabled: nil) == .missing)
    #expect(System.buttonState(reference: .cannotComplete, enabled: nil) == .unreadable)
    #expect(System.buttonState(reference: .success, enabled: (.success, false)) == .disabled)
    #expect(System.buttonState(reference: .success, enabled: (.success, true)) == .enabled)
    #expect(System.buttonState(reference: .success, enabled: (.attributeUnsupported, nil)) == .enabled)
    #expect(System.buttonState(reference: .success, enabled: (.cannotComplete, nil)) == .unreadable)
}

/// The adapter's targeted-read entry point keeps the recorded name of a launch while
/// the per-PID lookup answers nothing or something else. The PID has no process, so
/// the launch comes from the seeded record, as during a nil LaunchServices answer.
@Test(.macOSTestApplication) @MainActor func targetedReadApplicationKeepsTheRecordedNameOfItsLaunch() {
    let system = AccessibilityWindowSystem()
    let pid = pid_t(Int32.max - 7)
    var lookups: [pid_t] = []
    var answer: String? = nil
    system.runningApplicationLookup = { _ in nil }
    system.targetedReadBundleLookup = { lookups.append($0); return answer }
    let launch = system.recordLaunchForTesting(pid: pid, bundleIdentifier: "com.example.Fixture")
    var read = system.targetedReadApplication(forPID: pid)
    #expect(read.instance == launch)
    #expect(read.bundleIdentifier == "com.example.Fixture")
    answer = "com.example.Other"
    read = system.targetedReadApplication(forPID: pid)
    #expect(read.bundleIdentifier == "com.example.Fixture")
    #expect(lookups.isEmpty)
    // A launch recorded without a name asks the lookup.
    let unnamed = pid - 1
    system.recordLaunchForTesting(pid: unnamed, bundleIdentifier: nil)
    answer = "com.example.Fresh"
    #expect(system.targetedReadApplication(forPID: unnamed).bundleIdentifier == "com.example.Fresh")
    #expect(lookups == [unnamed])
}

/// A made-up application for lookup tests. It never names a real process.
private final class ReportedApplication: NSRunningApplication, @unchecked Sendable {
    private let reportedProcessIdentifier: pid_t
    private let reportedLaunchDate: Date?
    private let reportedBundleIdentifier: String?
    private let reportsTermination: Bool

    init(processIdentifier: pid_t, launchDate: Date? = nil, bundleIdentifier: String? = nil, terminated: Bool = false) {
        reportedProcessIdentifier = processIdentifier
        reportedLaunchDate = launchDate
        reportedBundleIdentifier = bundleIdentifier
        reportsTermination = terminated
        super.init()
    }

    override var processIdentifier: pid_t { reportedProcessIdentifier }
    override var launchDate: Date? { reportedLaunchDate }
    override var bundleIdentifier: String? { reportedBundleIdentifier }
    override var isTerminated: Bool { reportsTermination }
}

/// Launch identity comes through the running-application lookup. While the per-PID
/// lookup answers nil, the list's entry names the launch, so the launch keeps its
/// launch date and bundle identifier, and a later real answer for the same launch
/// keeps the same generation. A new launch date at that PID is a new launch.
@Test(.macOSTestApplication) @MainActor func aTargetedReadNamesItsLaunchFromTheListWhileThePerPIDLookupAnswersNil() {
    let system = AccessibilityWindowSystem()
    let pid = pid_t(Int32.max - 17)
    let started = Date(timeIntervalSinceReferenceDate: 1_000)
    let fixture = ReportedApplication(processIdentifier: pid, launchDate: started, bundleIdentifier: "com.example.Fixture")
    var perPID: NSRunningApplication? = nil
    var listed: [NSRunningApplication] = [fixture]
    system.runningApplicationLookup = { pid in
        RunningApplicationLookup.resolve(pid, lookUp: { _ in perPID }, runningApplications: { listed })
    }
    system.targetedReadBundleLookup = { _ in nil }
    let first = system.targetedReadApplication(forPID: pid)
    #expect(first.bundleIdentifier == "com.example.Fixture")
    perPID = fixture
    #expect(system.targetedReadApplication(forPID: pid) == first)
    // Neither answer: the recorded launch stays, as before this lookup existed.
    perPID = nil
    listed = []
    #expect(system.targetedReadApplication(forPID: pid) == first)
    let relaunch = ReportedApplication(processIdentifier: pid, launchDate: started.addingTimeInterval(60),
                                       bundleIdentifier: "com.example.Fixture")
    perPID = relaunch
    let second = system.targetedReadApplication(forPID: pid)
    #expect(second.instance != first.instance)
    #expect(second.bundleIdentifier == "com.example.Fixture")
}

/// A recovery hold on an unreadable application stays while the application runs, even
/// when a per-PID lookup answers nil. The hold of an application that quit is dropped.
@Test(.macOSTestApplication) @MainActor func aRecoveryHoldStaysWhileItsApplicationRuns() {
    let system = AccessibilityWindowSystem()
    let running = pid_t(Int32.max - 11)
    let quit = pid_t(Int32.max - 12)
    system.runningApplicationLookup = { $0 == running ? NSRunningApplication.current : nil }
    system.holdUnreadableApplicationForTesting(pid: running, until: 50)
    system.holdUnreadableApplicationForTesting(pid: quit, until: 60)
    #expect(system.unresponsiveApplicationRecoveryDeadlines == [running: 50])
}

/// Raise, hit testing, application window requests, Show App and reopen need a live
/// AX window or a real activation, so tests cannot run them. Each must find its
/// application through the running-application lookup. Launch identity and recovery
/// holds also have behavior tests above. A direct per-PID
/// lookup can answer nil for a running application and refuse the action.
@Test(.macOSTestApplication) func everyPerPIDApplicationActionUsesTheRunningApplicationLookup() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }
    let adapter = try source("Sources/BetterTileMacOS/AccessibilityWindowSystem.swift")
    for signature in [
        "public var unresponsiveApplicationRecoveryDeadlines: [Int32: TimeInterval] {",
        "public func window(at point: BTPoint) throws -> WindowSnapshot? {",
        "private func applicationInstance(forPID pid: pid_t) -> ApplicationLaunchInstance {",
        "public func raiseWindow(_ id: WindowID, activate: Bool) throws {",
        "public func activateForWindowRequest(processIdentifier: Int32, bundleIdentifier: String) -> Bool {",
        "public func requestNewWindow(processIdentifier: Int32, bundleIdentifier: String,",
    ] {
        let start = try #require(adapter.range(of: signature), "\(signature)")
        let end = try #require(adapter.range(of: "\n    }\n", range: start.upperBound..<adapter.endIndex))
        let body = String(adapter[start.upperBound..<end.lowerBound])
        #expect(body.contains("runningApplicationLookup("), "\(signature)")
        #expect(!body.contains("NSRunningApplication(processIdentifier"), "\(signature)")
    }
    let appRoutes = [
        "Sources/BetterTileApp/BetterTileModel.swift":
            "let running = RunningApplicationLookup.application(processIdentifier: instance.processIdentifier),",
        "Sources/BetterTileApp/PaneApplicationPicker.swift":
            "guard let running = RunningApplicationLookup.application(processIdentifier: instance.processIdentifier),",
    ]
    for (path, route) in appRoutes { #expect(try source(path).contains(route), "\(path)") }
    // Only the lookup asks LaunchServices per PID. Two name lookups have their own
    // fallback.
    let allowed = [
        "Sources/BetterTileMacOS/RunningApplicationLookup.swift": 1,
        "Sources/BetterTileApp/SavedLayoutApplier.swift": 1,
        "Sources/BetterTileApp/BetterTileModel.swift": 1,
    ]
    let sources = try #require(FileManager.default.enumerator(at: root.appending(path: "Sources"), includingPropertiesForKeys: nil))
    var found: [String: Int] = [:]
    for case let url as URL in sources where url.pathExtension == "swift" {
        let count = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "NSRunningApplication(processIdentifier: ").count - 1
        if count > 0 { found[String(url.path.dropFirst(root.path.count + 1)), default: 0] += count }
    }
    #expect(found == allowed)
}

/// Only two real answers make a window unmovable. An application that did
/// not answer leaves the question open, so a drag asks again on its next
/// tick instead of keeping the window still for the rest of the drag.
/// A busy application that fails the settable question with
/// `cannotComplete` says nothing about its window. The window keeps its
/// previous answer, or counts as movable and resizable when it never
/// answered, instead of being read as fixed-size and dropped from Tabbed.
@Test(.macOSTestApplication) func anUnansweredSettableQuestionKeepsThePreviousVerdict() {
    #expect(AccessibilityWindowSystem.settabilityVerdict(answer: true, previous: false) == (true, .reported))
    #expect(AccessibilityWindowSystem.settabilityVerdict(answer: false, previous: true) == (false, .reported))
    #expect(AccessibilityWindowSystem.settabilityVerdict(answer: nil, previous: false) == (false, .previous))
    #expect(AccessibilityWindowSystem.settabilityVerdict(answer: nil, previous: true) == (true, .previous))
    #expect(AccessibilityWindowSystem.settabilityVerdict(answer: nil, previous: nil) == (true, .assumed))
}

@Test(.macOSTestApplication) func movabilityNeedsAnAnswerBeforeAWindowCountsAsUnmovable() {
    #expect(AccessibilityWindowSystem.movability(position: true, size: nil) == true)
    #expect(AccessibilityWindowSystem.movability(position: false, size: true) == true)
    #expect(AccessibilityWindowSystem.movability(position: false, size: false) == false)
    #expect(AccessibilityWindowSystem.movability(position: nil, size: nil) == nil)
    #expect(AccessibilityWindowSystem.movability(position: false, size: nil) == nil)
}

/// Only a successful read that names the window confirms focus. An
/// application without a focused window, or a failed read, proves nothing.
@Test(.macOSTestApplication) func applicationFocusRequiresAPositiveRead() {
    func focus(_ result: AXError, role: String? = "AXWindow", subrole: String? = "AXStandardWindow",
               matches: Bool = false) -> ApplicationFocusMatch {
        AccessibilityWindowSystem.applicationFocus(readResult: result, focusedRole: role,
                                                   focusedSubrole: subrole, matchesWindow: matches)
    }
    #expect(focus(.success, matches: true) == .confirmed)
    #expect(focus(.success) == .otherWindow(isTransientPopup: false))
    #expect(focus(.success, subrole: "AXUnknown") == .otherWindow(isTransientPopup: true))
    #expect(focus(.success, subrole: "AXDialog") == .otherWindow(isTransientPopup: false))
    // Finder's desktop is a scroll area; no window has focus.
    #expect(focus(.success, role: "AXScrollArea", subrole: nil) == .noWindow)
    #expect(focus(.success, role: nil, subrole: nil) == .unknown)
    #expect(focus(.success, role: nil, matches: true) == .unknown)
    #expect(focus(.success, role: "AXUnknown", subrole: nil) == .unknown)
    #expect(focus(.noValue, role: nil, subrole: nil) == .noWindow)
    #expect(focus(.cannotComplete, role: nil, subrole: nil) == .unknown)
    #expect(focus(.attributeUnsupported, role: nil, subrole: nil) == .unknown)
    #expect(focus(.apiDisabled, matches: true) == .unknown)
}

/// During a shrinking live drag, Chromium's readbacks trail the requests by
/// two ticks. Each readback lies between an older readback and the newest
/// request, but above the previous request, so it is no clamp. A real clamp
/// below the previous request is still measured at once.
@Test(.macOSTestApplication) func liveTickReadbacksThatLagBehindTheirRequestsAreNotLearned() {
    var learner = WindowMinimumSizeLearner()
    var requested: [WindowID: BTSize] = [:]
    let id = WindowID(rawValue: "chrome")
    let widths = [800.0, 750, 700, 650, 600, 550, 500]
    var previous = BTRect(x: 200, y: 0, width: widths[0], height: 600)
    for tick in 1..<widths.count {
        let request = BTRect(x: 1000 - widths[tick], y: 0, width: widths[tick], height: 600)
        // The position is applied at once; the size two ticks late.
        let actual = BTRect(x: request.minX, y: 0, width: widths[max(0, tick - 2)], height: 600)
        let learned = AccessibilityWindowSystem.observeLiveReadback(
            &learner, requestedSizes: &requested, windowID: id, application: "com.google.Chrome",
            requested: request, previous: previous, actual: actual, now: Double(tick) / 60
        )
        #expect(!learned, "tick \(tick)")
        previous = actual
    }
    #expect(learner.learnedSizes.isEmpty)
    #expect(learner.applicationSizes.isEmpty)

    // A window that took 650 and then stops at its 620 pt minimum.
    var clamped = WindowMinimumSizeLearner()
    var clampedRequests: [WindowID: BTSize] = [:]
    _ = AccessibilityWindowSystem.observeLiveReadback(
        &clamped, requestedSizes: &clampedRequests, windowID: id, application: nil,
        requested: BTRect(x: 350, y: 0, width: 650, height: 600), previous: BTRect(x: 300, y: 0, width: 700, height: 600),
        actual: BTRect(x: 350, y: 0, width: 650, height: 600), now: 0
    )
    let learned = AccessibilityWindowSystem.observeLiveReadback(
        &clamped, requestedSizes: &clampedRequests, windowID: id, application: nil,
        requested: BTRect(x: 400, y: 0, width: 600, height: 600), previous: BTRect(x: 350, y: 0, width: 650, height: 600),
        actual: BTRect(x: 400, y: 0, width: 620, height: 600), now: 1.0 / 60
    )
    #expect(learned)
    #expect(clamped.learnedSizes[id] == BTSize(width: 620, height: 0))
}

@Test(.macOSTestApplication) func focusFallbackConfirmsASmallerMinimumBeforeReturning() {
    let id = WindowID(rawValue: "resized")
    let frame = BTRect(x: 0, y: 0, width: 400, height: 500)
    var learner = WindowMinimumSizeLearner(learnedSizes: [id: BTSize(width: 600, height: 450)])
    var reads = 0
    let result = AccessibilityWindowSystem.firstFocusFallback(in: [id], needsConfirmation: {
        learner.needsSizeConfirmation(for: $0)
    }) { candidate in
        reads += 1
        learner.observeAcceptedSize(windowID: candidate, application: "fixture", size: frame.size)
        return WindowSnapshot(id: candidate, processIdentifier: 42, frame: frame, displayID: DisplayID(rawValue: "main"),
                              constraints: learner.merging(WindowConstraints(), for: candidate))
    }
    #expect(reads == 2)
    #expect(result?.constraints.minimumSize == BTSize(width: 400, height: 450))
    #expect(learner.applicationSizes["fixture"] == BTSize(width: 400, height: 450))
}

