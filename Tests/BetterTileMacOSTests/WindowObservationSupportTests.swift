import AppKit
import BetterTileTestSupport
@preconcurrency import ApplicationServices
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@Test(.macOSTestApplication) func aFirstVisitRequiresOneInactiveOrdinaryDesktopAndANormalWindow() {
    let display = DisplayID(rawValue: "primary")
    let home = NativeSpaceID(rawValue: 1), away = NativeSpaceID(rawValue: 2)
    var desktop = NativeDesktopObservation(currentSpaceByDisplay: [display: home],
                                           knownSpacesByDisplay: [display: [home, away]])
    var row = WindowServerRecord(windowID: 80, processIdentifier: 7, layer: 0,
                                 frame: .init(x: 60, y: 40, width: 380, height: 300), isOnscreen: false, alpha: 1)
    #expect(row.destination(in: desktop, spaces: [away]) == nil)
    desktop.desktopOrder[display] = [home, away]
    #expect(row.destination(in: desktop, spaces: [away]) == .init(displayID: display, spaceID: away))
    #expect(WindowServerIndex(records: [row]).visitCandidates.isEmpty)
    #expect(WindowServerIndex(records: [row], collectVisits: true).visitCandidates == [row])
    var conflict = row
    conflict.isOnscreen = true
    #expect(WindowServerIndex(records: [row, conflict], collectVisits: true).visitCandidates.isEmpty)
    #expect(WindowServerIndex(records: [conflict, row], collectVisits: true).visitCandidates.isEmpty)
    #expect(row.destination(in: desktop, spaces: [home]) == nil)
    #expect(row.destination(in: desktop, spaces: [home, away]) == nil)
    #expect(row.destination(in: desktop, spaces: []) == nil)
    desktop.fullscreenSpaceIDs = [away]
    #expect(row.destination(in: desktop, spaces: [away]) == nil)
    desktop.fullscreenSpaceIDs = []
    row.isOnscreen = true
    #expect(!row.isVisitCandidate)
    row.isOnscreen = false
    row.layer = 1
    #expect(!row.isVisitCandidate)
    row.layer = 0
    row.frame.size.height = 30
    #expect(!row.isVisitCandidate)
    row.frame.size.height = .infinity
    #expect(!row.isVisitCandidate)
}

@Test(.macOSTestApplication) func aFirstVisitDoesNotInventAnAccessibilityIdentity() throws {
    var registry = WindowIdentityRegistry()
    let launch = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let firstReservation = registry.reserveVisit(application: launch, number: 81)
    let first = try #require(firstReservation)
    let originalRevision = registry.bindingRevision
    #expect(registry.reserveVisit(application: launch, number: 81) == first)
    #expect(registry.records.isEmpty)
    #expect(registry.pickerRecord(for: first, asOf: originalRevision) == nil)
    #expect(registry.resolve(application: launch, accessibilityHash: 1, exactWindowID: 99) != first)
    #expect(registry.resolve(application: launch, accessibilityHash: 2, exactWindowID: 81) == first)
    #expect(registry.pickerRecord(for: first, asOf: originalRevision) == nil)
    #expect(registry.reserveVisit(application: launch, number: 81) == nil)
    let nextReservation = registry.reserveVisit(application: launch, number: 82)
    let next = try #require(nextReservation)
    _ = registry.removeClosedWindowsAfterSweep(observedApplications: [launch: []],
                                               windowServer: WindowServerIndex(records: []))
    #expect(registry.resolve(application: launch, accessibilityHash: 3, exactWindowID: 82) != next)
    let staleReservation = registry.reserveVisit(application: launch, number: 83)
    let stale = try #require(staleReservation)
    _ = registry.remove(processIdentifier: 42)
    #expect(registry.resolve(application: launch, accessibilityHash: 4, exactWindowID: 83) != stale)
    let replacedReservation = registry.reserveVisit(application: launch, number: 84)
    let replaced = try #require(replacedReservation)
    let relaunched = ApplicationLaunchInstance(processIdentifier: 42, generation: 2)
    #expect(registry.resolve(application: relaunched, accessibilityHash: 1, exactWindowID: 84) != replaced)
}

@Test(.macOSTestApplication) func provisionalWindowIdentityBindsExactIDWithoutChangingCoreID() throws {
    var registry = WindowIdentityRegistry()
    let application = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)

    let provisional = registry.resolve(
        application: application,
        accessibilityHash: 100,
        exactWindowID: nil
    )
    let bound = registry.resolve(
        application: application,
        accessibilityHash: 100,
        exactWindowID: 700
    )
    let refreshedElement = registry.resolve(
        application: application,
        accessibilityHash: 101,
        exactWindowID: 700
    )

    #expect(bound == provisional)
    #expect(refreshedElement == provisional)
    #expect(registry.exactWindowID(for: provisional) == 700)
    #expect(registry.windowID(forExactWindowID: 700) == provisional)
    #expect(registry.windowID(application: application, accessibilityHash: 101) == provisional)
}

@Test(.macOSTestApplication) func processAndCGWindowIDReuseCannotInheritOldIdentity() {
    var registry = WindowIdentityRegistry()
    let firstLaunch = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let secondLaunch = ApplicationLaunchInstance(processIdentifier: 42, generation: 2)
    let first = registry.resolve(
        application: firstLaunch,
        accessibilityHash: 100,
        exactWindowID: 700
    )
    let second = registry.resolve(
        application: secondLaunch,
        accessibilityHash: 100,
        exactWindowID: 700
    )
    #expect(first != second)

    registry.remove(first)
    let reused = registry.resolve(
        application: firstLaunch,
        accessibilityHash: 200,
        exactWindowID: 700
    )
    #expect(reused != first)
}

@Test(.macOSTestApplication, arguments: [false, true])
func offscreenWindowKeepsItsIdentityAcrossSweeps(exactIdentityAvailable: Bool) {
    var registry = WindowIdentityRegistry()
    let application = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let exactID: CGWindowID? = exactIdentityAvailable ? 700 : nil
    let original = registry.resolve(application: application, accessibilityHash: 100, exactWindowID: exactID)

    // The app still lists the window, but WindowServer filters it from the
    // active Space. It is no longer in the active managed/recent window sets.
    for _ in 0..<4 {
        _ = registry.removeClosedWindowsAfterSweep(observedApplications: [application: [100]], windowServer: nil)
    }
    let returning = registry.resolve(application: application, accessibilityHash: 100, exactWindowID: exactID)
    #expect(returning == original)
    #expect(registry.windowID(application: application, accessibilityHash: 100) == original)

    // A failed AX enumeration or a skipped hidden app supplies no evidence
    // that its windows closed. A successful empty list does.
    #expect(registry.removeClosedWindowsAfterSweep(observedApplications: [:], windowServer: nil).isEmpty)
    #expect(registry.removeClosedWindowsAfterSweep(observedApplications: [application: []], windowServer: nil).isEmpty)
    let pruned = registry.removeClosedWindowsAfterSweep(
        observedApplications: [application: []],
        windowServer: WindowServerIndex(records: [])
    )
    if exactIdentityAvailable {
        #expect(pruned.map(\.windowID) == [original])
    } else {
        #expect(pruned.isEmpty)
        // The public identity fallback waits for destruction/termination.
        registry.remove(original)
    }
    #expect(registry.records.isEmpty)
}

@Test(.macOSTestApplication) func exactWindowServerJoinDoesNotAcceptOverlappingSameAppFallback() {
    let frame = BTRect(x: 100, y: 100, width: 600, height: 400)
    let displayID = DisplayID(rawValue: "main")
    let window = WindowSnapshot(
        id: WindowID(rawValue: "behind"),
        processIdentifier: 42,
        frame: frame,
        displayID: displayID
    )
    let index = WindowServerIndex(records: [
        WindowServerRecord(
            windowID: 10,
            processIdentifier: 42,
            layer: 0,
            frame: frame,
            isOnscreen: true
        ),
        WindowServerRecord(
            windowID: 20,
            processIdentifier: 42,
            layer: 0,
            frame: frame,
            isOnscreen: false
        ),
    ])

    #expect(index.contains(window, exactWindowID: nil))
    #expect(!index.contains(window, exactWindowID: 20))
    #expect(index.contains(window, exactWindowID: 10))
    #expect(index.containsIdentity(20, processIdentifier: 42))
    #expect(!index.containsIdentity(20, processIdentifier: 43))
}

/// Only a window that the window server shows on screen, at the normal window
/// layer and for the same application, is positive on-screen evidence. A closed
/// window that its application keeps alive off screen is not.
@Test(.macOSTestApplication) func onScreenEvidenceNeedsAnOnScreenNormalLayerRecordOfTheSameApplication() {
    let frame = BTRect(x: 0, y: 0, width: 500, height: 400)
    let index = WindowServerIndex(records: [
        WindowServerRecord(windowID: 10, processIdentifier: 42, layer: 0, frame: frame, isOnscreen: true),
        WindowServerRecord(windowID: 20, processIdentifier: 42, layer: 0, frame: frame, isOnscreen: false),
        WindowServerRecord(windowID: 30, processIdentifier: 42, layer: 3, frame: frame, isOnscreen: true),
    ])
    #expect(index.isOnScreen(10, processIdentifier: 42))
    #expect(!index.isOnScreen(10, processIdentifier: 43), "another application's record is no evidence")
    #expect(!index.isOnScreen(20, processIdentifier: 42), "kept alive off screen")
    #expect(!index.isOnScreen(30, processIdentifier: 42), "not the normal window layer")
    #expect(!index.isOnScreen(40, processIdentifier: 42), "no record")
}

@Test(.macOSTestApplication) func onlyACompleteListCanConfineAnUnreadAppToTheVisibleDesktops() {
    let frame = BTRect(x: 0, y: 0, width: 450, height: 300)
    let mail = WindowServerRecord(windowID: 1, processIdentifier: 51, layer: 0, frame: frame, isOnscreen: true)
    var other = WindowServerRecord(windowID: 2, processIdentifier: 52, layer: 0, frame: frame, isOnscreen: false)
    let apps: [pid_t: String] = [51: "Mail", 52: "Notes"]
    let index = WindowServerIndex(records: [mail, other], collectVisits: true, sourceCount: 2)
    #expect(index.onlyOnScreen(in: apps) == ["Mail"])
    #expect(index.onlyOnScreen(in: [51: "Mail", 52: "Mail"]).isEmpty, "Two copies of the same app")
    #expect(index.onlyOnScreen(in: [51: ""]).isEmpty)
    #expect(WindowServerIndex(records: [mail], collectVisits: true, sourceCount: 2).onlyOnScreen(in: apps).isEmpty)
    #expect(WindowServerIndex(records: [mail], sourceCount: 1).onlyOnScreen(in: apps).isEmpty)
    other.processIdentifier = 51
    #expect(WindowServerIndex(records: [mail, other], collectVisits: true, sourceCount: 2).onlyOnScreen(in: apps).isEmpty,
            "Even a window that is missing alpha blocks the exception")
    other.windowID = 1
    #expect(WindowServerIndex(records: [mail, other], collectVisits: true, sourceCount: 2).onlyOnScreen(in: apps).isEmpty)
}

/// macOS lists layer-zero menu bar strips off screen for every app.
@Test(.macOSTestApplication) func offScreenMenuBarStripsDoNotPutAnUnreadAppOnOtherDesktops() {
    func row(_ number: Int, _ width: Double, _ height: Double, pid: Int = 51, onScreen: Bool = false, alpha: Double? = 1) -> NSDictionary {
        var row: [CFString: Any] = [kCGWindowNumber: number, kCGWindowOwnerPID: pid, kCGWindowLayer: 0,
                                    kCGWindowIsOnscreen: onScreen,
                                    kCGWindowBounds: ["X": 0.0, "Y": 0.0, "Width": width, "Height": height] as NSDictionary]
        row[kCGWindowAlpha] = alpha
        return row as NSDictionary
    }
    // Two processes of one app.
    func onlyOnScreen(_ rows: [NSDictionary], missing: Int = 0, collectVisits: Bool = true) -> Set<String> {
        let records = AccessibilityWindowSystem.windowServerRecords(from: rows, defaultOnscreen: false, readVisibleAlpha: true)
        return WindowServerIndex(records: records, collectVisits: collectVisits, sourceCount: rows.count + missing)
            .onlyOnScreen(in: [51: "Mail", 52: "Mail"])
    }
    let window = row(1, 450, 300, onScreen: true)
    let strips = [row(2, 1512, 33), row(3, 1512, 33, pid: 52), row(4, 79, 300), row(5, 450, 47)]

    #expect(onlyOnScreen([window] + strips) == ["Mail"])
    for alpha in [nil, 0.0] {
        #expect(onlyOnScreen([window] + strips + [row(6, 80, 48, pid: 52, alpha: alpha)]).isEmpty, "A window elsewhere")
    }
    for size in [(Double.nan, 33.0), (1512, -1)] {
        #expect(onlyOnScreen([window, row(6, size.0, size.1)]).isEmpty, "A row that says nothing about its size")
    }
    #expect(onlyOnScreen([row(2, 1512, 33, onScreen: true)] + strips.dropFirst()).isEmpty, "No window shows")
    #expect(onlyOnScreen([window] + strips + [[kCGWindowNumber: 6, kCGWindowOwnerPID: 51, kCGWindowLayer: 0]]).isEmpty)
    #expect(onlyOnScreen([window] + strips + [row(2, 1512, 33)]).isEmpty, "A repeated number")
    #expect(onlyOnScreen([window] + strips, missing: 1).isEmpty)
    #expect(onlyOnScreen([window] + strips, collectVisits: false).isEmpty)
}

@Test(.macOSTestApplication) func targetedSnapshotCacheMergesOnlyCompleteRefreshes() throws {
    let displayID = DisplayID(rawValue: "main")
    let first = WindowSnapshot(
        id: WindowID(rawValue: "first"),
        processIdentifier: 1,
        frame: BTRect(x: 0, y: 0, width: 400, height: 400),
        displayID: displayID
    )
    let second = WindowSnapshot(
        id: WindowID(rawValue: "second"),
        processIdentifier: 2,
        frame: BTRect(x: 400, y: 0, width: 400, height: 400),
        displayID: displayID
    )
    var cache = WindowSnapshotCache()
    cache.recordFullSweep([first, second])

    var moved = first
    moved.frame = moved.frame.offsetBy(dx: 20, dy: 0)
    let mergeResult = cache.merge([moved], expectedWindowIDs: [first.id])
    let merged = try #require(mergeResult)
    #expect(merged.first(where: { $0.id == first.id })?.frame == moved.frame)
    #expect(merged.contains(where: { $0.id == second.id }))

    #expect(cache.merge([], expectedWindowIDs: [second.id]) == nil)
    #expect(cache.snapshots == nil)
}

@Test(.macOSTestApplication) @MainActor func aRepeatedCreationCallbackKeepsItsTokenAndUnreadTokensStayBounded() {
    let system = AccessibilityWindowSystem()
    let element = AXUIElementCreateApplication(getpid())
    let token = system.creationToken(for: element, processIdentifier: getpid())
    #expect(system.creationToken(for: AXUIElementCreateApplication(getpid()), processIdentifier: getpid()) == token)
    #expect(system.creationToken(for: AXUIElementCreateApplication(1), processIdentifier: 1) != token)
    for pid in Int32(2)..<80 { _ = system.creationToken(for: AXUIElementCreateApplication(pid), processIdentifier: pid) }
    #expect(system.creationElements.count <= 32)
    #expect(system.readCreatedWindow(token: 999_999) == .unavailable)
}

@Test(.macOSTestApplication) func privateMinimumSizesAreValidatedAndMergedByGreatestDimension() {
    let result = MinimumSizeHintValidator.merged(
        defaultSize: BTSize(width: 120, height: 80),
        hints: [
            BTSize(width: 300, height: 100),
            BTSize(width: 200, height: 240),
            BTSize(width: .nan, height: 100),
            BTSize(width: -1, height: 100),
            BTSize(width: 2_000, height: 100),
        ],
        displaySize: BTSize(width: 1_000, height: 800)
    )
    #expect(result == BTSize(width: 300, height: 240))
}

@Test(.macOSTestApplication) func onlyClearDialogAndFloatingSubrolesFloatAutomatically() {
    #expect(WindowFloatingClassifier.isFloating(subrole: kAXDialogSubrole))
    #expect(WindowFloatingClassifier.isFloating(subrole: kAXSystemDialogSubrole))
    #expect(WindowFloatingClassifier.isFloating(subrole: kAXFloatingWindowSubrole))
    #expect(WindowFloatingClassifier.isFloating(subrole: kAXSystemFloatingWindowSubrole))
    #expect(!WindowFloatingClassifier.isFloating(subrole: kAXStandardWindowSubrole))
    #expect(!WindowFloatingClassifier.isFloating(subrole: nil))
}

@Test(.macOSTestApplication) @MainActor func privateWindowIdentityKillSwitchMakesResolverUnavailable() {
    #expect(!ExactWindowIDResolver(disabled: true).isAvailable)
}

@Test(.macOSTestApplication)
func frameReadbackUsesOneBatchAndFallsBackOnlyForUsableWindows() throws {
    var position = CGPoint(x: -413.5, y: 21.25)
    var size = CGSize(width: 801.5, height: 632.75)
    var stale = CGPoint(x: 4, y: 9)
    let point = try #require(AXValueCreate(.cgPoint, &position))
    let extent = try #require(AXValueCreate(.cgSize, &size))
    let previous = try #require(AXValueCreate(.cgPoint, &stale))
    let expected = BTRect(x: -413.5, y: 21.25, width: 801.5, height: 632.75)
    var calls: [String] = []
    func measure(_ status: AXError, _ values: [Any] = [], fallback: AXValue? = nil) -> BTRect? {
        calls.removeAll()
        return AccessibilityWindowSystem.frameAfterWrite(batch: { result in
            calls.append("batch")
            result = values as CFArray
            return status
        }, read: { name in
            calls.append(name)
            return name == kAXPositionAttribute ? fallback : extent
        })
    }
    #expect(measure(.success, [point, extent]) == expected)
    #expect(calls == ["batch"])
    for status in [AXError.cannotComplete, .invalidUIElement, .apiDisabled] {
        #expect(measure(status, fallback: point) == nil)
        #expect(calls == ["batch"])
    }
    for malformed: [Any] in [[previous, NSNull()], [extent, point], [previous], []] {
        #expect(measure(.success, malformed, fallback: point) == expected)
        #expect(calls == ["batch", kAXPositionAttribute, kAXSizeAttribute])
    }
    #expect(measure(.notImplemented, fallback: point) == expected)
    #expect(calls == ["batch", kAXPositionAttribute, kAXSizeAttribute])
    #expect(measure(.attributeUnsupported) == nil)
    #expect(calls == ["batch", kAXPositionAttribute])
}

@Test(.macOSTestApplication) func malformedRequiredBatchValueRequestsIndividualFallback() throws {
    var point = CGPoint(x: 100, y: 100)
    var size = CGSize(width: 600, height: 400)
    var minimum = CGSize(width: 300, height: 200)
    let pointValue = try #require(AXValueCreate(.cgPoint, &point))
    let sizeValue = try #require(AXValueCreate(.cgSize, &size))
    let minimumValue = try #require(AXValueCreate(.cgSize, &minimum))
    let values: [Any] = [
        kAXWindowRole,
        pointValue,
        sizeValue,
        false,
        false,
        "Window",
        kAXStandardWindowSubrole,
        minimumValue,
        NSNull(),
    ]

    let parsed = try #require(
        AccessibilityWindowSystem.parsedBatchedSnapshotAttributes(values)
    )
    #expect(parsed.minimumSizes == [BTSize(width: 300, height: 200)])

    var malformed = values
    malformed[2] = "not a size"
    #expect(AccessibilityWindowSystem.parsedBatchedSnapshotAttributes(malformed) == nil)
}

@Test(.macOSTestApplication, arguments: ["closed", "ax-present", "ws-present", "ax-read-failed", "ws-read-failed", "no-exact"])
func retainedWindowClosureRequiresBothSuccessfulNativeSources(evidence: String) {
    var registry = WindowIdentityRegistry()
    let application = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let id = registry.resolve(application: application, accessibilityHash: 100,
                              exactWindowID: evidence == "no-exact" ? nil : 700)
    let observations: [ApplicationLaunchInstance: Set<CFHashCode>] = evidence == "ax-read-failed"
        ? [:] : [application: evidence == "ax-present" ? [100] : []]
    let index: WindowServerIndex? = evidence == "ws-read-failed" ? nil : WindowServerIndex(records: evidence == "ws-present" ? [
        WindowServerRecord(windowID: 700, processIdentifier: 42, layer: 0,
                           frame: BTRect(x: 0, y: 0, width: 500, height: 400), isOnscreen: false),
    ] : [])
    let closed = registry.removeClosedWindowsAfterSweep(observedApplications: observations, windowServer: index)
    #expect(closed.map(\.windowID).contains(id) == (evidence == "closed"))
    #expect((registry.records[id] == nil) == (evidence == "closed"))
    #expect(registry.removeClosedWindowsAfterSweep(observedApplications: observations, windowServer: index).isEmpty)
}

@Test(.macOSTestApplication, arguments: ["invalid", "cannot-complete", "unsupported", "success", "missing-element", "ax-present", "unread-app"], [false, true])
func invalidAccessibilityElementConfirmsClosureOnlyAfterSuccessfulAbsentInventory(evidence: String, exact: Bool) {
    var registry = WindowIdentityRegistry()
    let application = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let id = registry.resolve(application: application, accessibilityHash: 100, exactWindowID: exact ? 700 : nil)
    let observations: [ApplicationLaunchInstance: Set<CFHashCode>] = evidence == "unread-app"
        ? [:] : [application: evidence == "ax-present" ? [100] : []]
    // WindowServer can retain an offscreen record after its AX element is destroyed.
    let index = WindowServerIndex(records: [
        WindowServerRecord(windowID: 700, processIdentifier: 42, layer: 0,
                           frame: BTRect(x: 0, y: 0, width: 500, height: 400), isOnscreen: false),
    ])
    var reads = 0
    let closed = registry.removeClosedWindowsAfterSweep(observedApplications: observations, windowServer: index) { requested in
        #expect(requested == id)
        reads += 1
        switch evidence {
        case "cannot-complete": return .cannotComplete
        case "unsupported": return .attributeUnsupported
        case "success": return .success
        case "missing-element": return nil
        default: return .invalidUIElement
        }
    }
    let shouldClose = evidence == "invalid"
    #expect(closed.map(\.windowID) == (shouldClose ? [id] : []))
    #expect((registry.records[id] == nil) == shouldClose)
    #expect(reads == (["ax-present", "unread-app"].contains(evidence) ? 0 : 1))
    #expect(registry.removeClosedWindowsAfterSweep(observedApplications: observations, windowServer: index).isEmpty)
}

@Test(.macOSTestApplication) func motionRequiresTheCurrentAXNumberEvenWhenTheRegistryRemembersAnother() throws {
    let launch = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    var registry = WindowIdentityRegistry()
    let first = registry.resolve(application: launch, accessibilityHash: 1, exactWindowID: 90)
    _ = registry.resolve(application: launch, accessibilityHash: 2, exactWindowID: 91)
    let original = try #require(registry.records[first])
    let confirmed = try #require(original.motionSource(launch: launch, owner: 42, hash: 1, number: 90))
    #expect(confirmed == WindowMotionSource(number: 90, owner: 42, revision: original.bindingRevision))
    #expect(original.motionSource(launch: launch, owner: 42, hash: 1, number: nil) == nil)
    #expect(original.motionSource(launch: launch, owner: 42, hash: 2, number: 90) == nil)
    #expect(original.motionSource(launch: launch, owner: 73, hash: 1, number: 90) == nil)
    let relaunched = ApplicationLaunchInstance(processIdentifier: 42, generation: 2)
    #expect(original.motionSource(launch: relaunched, owner: 42, hash: 1, number: 90) == nil)
    // A conflicting lookup keeps a cached number for later inventory reconciliation.
    _ = registry.resolve(application: launch, accessibilityHash: 1, exactWindowID: 91)
    let conflict = try #require(registry.records[first])
    #expect(conflict.exactWindowID == 90)
    #expect(conflict.motionSource(launch: launch, owner: 42, hash: 1, number: 91) == nil)
}

@Test(.macOSTestApplication) func pickerBindingsExpireOnlyForTheReassignedWindow() {
    let launch = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    var registry = WindowIdentityRegistry()
    let first = registry.resolve(application: launch, accessibilityHash: 1, exactWindowID: 90)
    let second = registry.resolve(application: launch, accessibilityHash: 2, exactWindowID: 91)
    let displayed = registry.bindingRevision
    // A repeated read or a change to another window cannot invalidate this card.
    #expect(registry.resolve(application: launch, accessibilityHash: 1, exactWindowID: 90) == first)
    #expect(registry.pickerRecord(for: first, asOf: displayed)?.exactWindowID == 90)
    #expect(registry.resolve(application: launch, accessibilityHash: 2, exactWindowID: 92) == second)
    #expect(registry.pickerRecord(for: second, asOf: displayed) == nil)
    #expect(registry.pickerRecord(for: first, asOf: displayed)?.exactWindowID == 90)
    // Returning to the old number must not revive a stale action.
    #expect(registry.resolve(application: launch, accessibilityHash: 2, exactWindowID: 91) == second)
    #expect(registry.pickerRecord(for: second, asOf: displayed) == nil)
    let refreshed = registry.bindingRevision
    #expect(registry.pickerRecord(for: second, asOf: refreshed)?.exactWindowID == 91)
    // Another AX reference with the same exact number also retires the card.
    #expect(registry.resolve(application: launch, accessibilityHash: 3, exactWindowID: 91) == second)
    #expect(registry.pickerRecord(for: second, asOf: refreshed) == nil)
    let beforeConflict = registry.bindingRevision
    _ = registry.resolve(application: launch, accessibilityHash: 1, exactWindowID: 91)
    #expect(registry.pickerRecord(for: first, asOf: beforeConflict) == nil)
    registry.removeAll()
    #expect(registry.pickerRecord(for: first, asOf: displayed) == nil)
    let newID = registry.resolve(application: launch, accessibilityHash: 1, exactWindowID: 90)
    #expect(registry.pickerRecord(for: newID, asOf: refreshed) == nil)
}

@Test(.macOSTestApplication) func remotePickerElementNeedsMatchingLaunchHashAndWindowNumber() {
    let launch = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    var record = WindowIdentityRecord(windowID: .init(rawValue: "42:1:1"), application: launch,
                                      accessibilityHashes: [7, 9], exactWindowID: 101)
    #expect(record.matchesPickerReference(launch: launch, hash: 9, number: 101))
    #expect(!record.matchesPickerReference(launch: launch, hash: 8, number: 101))
    #expect(!record.matchesPickerReference(launch: launch, hash: 7, number: 102))
    #expect(!record.matchesPickerReference(launch: launch, hash: 9, number: nil))
    #expect(!record.matchesPickerReference(launch: .init(processIdentifier: 42, generation: 2), hash: 9, number: 101))
    record.exactWindowID = nil
    #expect(!record.matchesPickerReference(launch: launch, hash: 9, number: nil))
}

@Test(.macOSTestApplication) func aPickerRereadsOmittedWindowsOnlyOnConfirmedInactiveDesktops() {
    let id = WindowID(rawValue: "42:1:3"), display = DisplayID(rawValue: "screen")
    let here = NativeSpaceID(rawValue: 1), there = NativeSpaceID(rawValue: 2)
    let record = WindowIdentityRecord(windowID: id, application: .init(processIdentifier: 42, generation: 1),
                                      accessibilityHashes: [7, 9], exactWindowID: 101)
    func needs(_ hashes: Set<CFHashCode>?, spaces: Set<NativeSpaceID> = [there], owner: Int32 = 42,
               number: UInt32 = 101, layer: Int = 0, onScreen: Bool = false) -> Bool {
        let observation = NativeDesktopObservation(currentSpaceByDisplay: [display: here],
            knownSpacesByDisplay: [display: [here, there]], windowMembership: [id: spaces])
        let index = WindowServerIndex(records: [.init(windowID: number, processIdentifier: owner, layer: layer,
            frame: BTRect(x: 20, y: 20, width: 480, height: 320), isOnscreen: onScreen)])
        return record.needsPickerRead(observed: hashes, desktop: observation, server: index)
    }
    #expect(needs([]))
    #expect(needs([5, 6]))
    #expect(!needs([5, 7]))
    #expect(!needs(nil))
    #expect(!needs([], spaces: []))
    #expect(!needs([], spaces: [here]))
    #expect(!needs([], spaces: [here, there]))
    #expect(!needs([], owner: 43))
    #expect(!needs([], number: 102))
    #expect(!needs([], layer: 8))
    #expect(!needs([], onScreen: true))
}

@Test(.macOSTestApplication) func terminatedLaunchReturnsEveryIdentityOnceAndKeepsOtherApplications() {
    var registry = WindowIdentityRegistry()
    let terminated = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let other = ApplicationLaunchInstance(processIdentifier: 43, generation: 2)
    let first = registry.resolve(application: terminated, accessibilityHash: 100, exactWindowID: 700)
    let second = registry.resolve(application: terminated, accessibilityHash: 101, exactWindowID: nil)
    let survivor = registry.resolve(application: other, accessibilityHash: 100, exactWindowID: 701)
    let closed = registry.remove(processIdentifier: terminated.processIdentifier)
    #expect(Set(closed.map(\.windowID)) == [first, second])
    #expect(closed.allSatisfy { $0.application == terminated })
    #expect(registry.remove(processIdentifier: terminated.processIdentifier).isEmpty)
    #expect(Set(registry.records.keys) == [survivor])
    #expect(registry.windowID(application: terminated, accessibilityHash: 100) == nil)
    #expect(registry.windowID(forExactWindowID: 700) == nil)
    let relaunched = ApplicationLaunchInstance(processIdentifier: 42, generation: 3)
    let replacement = registry.resolve(application: relaunched, accessibilityHash: 100, exactWindowID: 700)
    #expect(replacement != first && replacement != second)
    #expect(registry.windowID(application: other, accessibilityHash: 100) == survivor)
}

@Test(.macOSTestApplication) func windowServerQueryEncodesRawWindowIDsWithoutObjectBridging() {
    for ids in [Set<CGWindowID>(), Set<CGWindowID>([1, 700, .max])] {
        let array = makeWindowServerIDArray(ids)
        #expect(CFArrayGetCount(array) == ids.count)
        for (index, id) in ids.sorted().enumerated() {
            #expect(UInt(bitPattern: CFArrayGetValueAtIndex(array, index)) == UInt(id))
        }
    }
}

/// Only a popup that closes without focus, such as a browser bubble, is
/// transient. Standard windows, dialogs, and floating panels are not.
@Test(.macOSTestApplication) func transientPopupsAreThePopupsThatAreNotDialogsOrPanels() {
    #expect(WindowFloatingClassifier.isTransientPopup(subrole: "AXUnknown"))
    #expect(!WindowFloatingClassifier.isTransientPopup(subrole: "AXStandardWindow"))
    #expect(!WindowFloatingClassifier.isTransientPopup(subrole: "AXDialog"))
    #expect(!WindowFloatingClassifier.isTransientPopup(subrole: "AXSystemDialog"))
    #expect(!WindowFloatingClassifier.isTransientPopup(subrole: "AXFloatingWindow"))
    #expect(!WindowFloatingClassifier.isTransientPopup(subrole: "AXSystemFloatingWindow"))
    #expect(!WindowFloatingClassifier.isTransientPopup(subrole: nil))
}

@Test(.macOSTestApplication) func cachedPeerVisibilityKeepsOnScreenPeersDropsStaleOnesAndSkipsEmptyLists() {
    let displayID = DisplayID(rawValue: "display")
    func peer(_ name: String, pid: Int32) -> WindowSnapshot {
        WindowSnapshot(id: WindowID(rawValue: name), processIdentifier: pid,
                       frame: BTRect(x: 0, y: 0, width: 400, height: 400), displayID: displayID)
    }
    func record(_ id: CGWindowID, pid: pid_t, onscreen: Bool = true) -> WindowServerRecord {
        WindowServerRecord(windowID: id, processIdentifier: pid, layer: 0,
                           frame: BTRect(x: 0, y: 0, width: 400, height: 400), isOnscreen: onscreen)
    }
    let kept = peer("kept", pid: 1)
    let stale = peer("stale", pid: 2)
    var lookups = 0

    // A peer still on screen is kept.
    #expect(CachedPeerVisibility.allOnScreen(
        peers: [kept], exactWindowIDs: [kept.id: 10],
        windowServer: { _ in lookups += 1; return WindowServerIndex(records: [record(10, pid: 1)]) }))

    // A peer that left the screen makes the cache stale, so the whole list is dropped.
    #expect(!CachedPeerVisibility.allOnScreen(
        peers: [kept, stale], exactWindowIDs: [kept.id: 10, stale.id: 20],
        windowServer: { _ in WindowServerIndex(records: [record(10, pid: 1), record(20, pid: 2, onscreen: false)]) }))

    // An empty list needs no WindowServer read.
    #expect(CachedPeerVisibility.allOnScreen(
        peers: [], exactWindowIDs: [:], windowServer: { _ in lookups += 1; return nil }))
    #expect(lookups == 1)
}

@Test(arguments: ["matching", "visible", "unknown-current-launch", "unknown-recorded-launch",
                  "both-launches-unknown", "reused-pid", "unrecorded"])
func hiddenApplicationLaunchRequiresPositiveCurrentEvidence(evidence: String) {
    let instance = ApplicationLaunchInstance(processIdentifier: 90, generation: 2)
    let currentToken: UInt64? = ["unknown-current-launch", "both-launches-unknown"].contains(evidence) ? nil : 200
    let recordedToken: UInt64? = ["unknown-recorded-launch", "both-launches-unknown"].contains(evidence)
        ? nil : (evidence == "reused-pid" ? 100 : 200)
    var visibilityReads = 0
    var launchReads = 0
    let result = AccessibilityWindowSystem.hiddenApplicationLaunch(
        isHidden: {
            visibilityReads += 1
            return evidence != "visible"
        },
        launchToken: {
            launchReads += 1
            return currentToken
        },
        recordedLaunch: evidence == "unrecorded" ? nil : (recordedToken, instance)
    )
    #expect(result == (evidence == "matching" ? instance : nil))
    let hasRecord = evidence != "unrecorded" && recordedToken != nil
    #expect(visibilityReads == (hasRecord ? 1 : 0))
    #expect(launchReads == (hasRecord && evidence != "visible" ? 1 : 0))
}

@Test func hiddenApplicationWindowIdentitySelectionRequiresTheCurrentApplicationLaunch() {
    var registry = WindowIdentityRegistry()
    let old = ApplicationLaunchInstance(processIdentifier: 90, generation: 1)
    let current = ApplicationLaunchInstance(processIdentifier: 90, generation: 2)
    let other = ApplicationLaunchInstance(processIdentifier: 91, generation: 1)
    let stale = registry.resolve(application: old, accessibilityHash: 1, exactWindowID: nil)
    let first = registry.resolve(application: current, accessibilityHash: 2, exactWindowID: nil)
    let second = registry.resolve(application: current, accessibilityHash: 3, exactWindowID: nil)
    _ = registry.resolve(application: other, accessibilityHash: 4, exactWindowID: nil)
    #expect(registry.windowIDs(belongingTo: [current]) == [first, second])
    #expect(!registry.windowIDs(belongingTo: [current]).contains(stale))
    registry.remove(first)
    #expect(registry.windowIDs(belongingTo: [current]) == [second])
    #expect(registry.windowIDs(belongingTo: []).isEmpty)
}

private func lateRecord(_ id: CGWindowID, pid: pid_t = 42, layer: Int = 0, onscreen: Bool,
                        frame: BTRect = BTRect(x: 0, y: 0, width: 600, height: 400)) -> WindowServerRecord {
    WindowServerRecord(windowID: id, processIdentifier: pid, layer: layer, frame: frame, isOnscreen: onscreen)
}

private func lateWindow(_ name: String, pid: Int32 = 42, floating: Bool = false,
                        frame: BTRect = BTRect(x: 0, y: 0, width: 600, height: 400)) -> WindowSnapshot {
    WindowSnapshot(id: WindowID(rawValue: name), processIdentifier: pid, frame: frame,
                   displayID: DisplayID(rawValue: "main"), isFloating: floating)
}

/// The live late arrival: the sweep's window-server list, read before the
/// Accessibility reads, has the launched window's record but not on screen. The
/// targeted re-check after the reads admits it once it is on screen, and keeps
/// out a first-seen window that stays off screen or sits above the normal layer.
@Test(.macOSTestApplication) func lateOnScreenRecheckAdmitsAWindowShownDuringTheSweep() {
    let shown = LateOnScreenRecheck.Candidate(snapshot: lateWindow("shown"), exactWindowID: 701)
    let stillHidden = LateOnScreenRecheck.Candidate(snapshot: lateWindow("hidden"), exactWindowID: 702)
    let panel = LateOnScreenRecheck.Candidate(snapshot: lateWindow("panel"), exactWindowID: 703)
    let reused = LateOnScreenRecheck.Candidate(snapshot: lateWindow("reused"), exactWindowID: 704)
    let early = WindowServerIndex(records: [lateRecord(701, onscreen: false)])
    #expect(!early.contains(shown.snapshot, exactWindowID: 701))

    var requested: [Set<CGWindowID>] = []
    let admitted = LateOnScreenRecheck.admitted([shown, stillHidden, panel, reused]) { ids in
        requested.append(ids)
        return WindowServerIndex(records: [lateRecord(701, onscreen: true), lateRecord(702, onscreen: false),
                                           lateRecord(703, layer: 3, onscreen: true), lateRecord(704, pid: 43, onscreen: true)])
    }
    #expect(admitted == [shown.snapshot.id])
    #expect(requested == [[701, 702, 703, 704]], "One targeted read for every candidate")

    var calls = 0
    #expect(LateOnScreenRecheck.admitted([]) { _ in calls += 1; return nil }.isEmpty)
    #expect(calls == 0, "No candidates, no read")
    #expect(LateOnScreenRecheck.admitted([shown]) { _ in nil }.isEmpty, "A failed read admits nothing")
}

/// Discovery's own read: exact identities through one targeted read, panels
/// above the normal layer as floating, and floating verdicts reported as
/// provisional so the adapter clears them. A floating window without an exact
/// identity asks for no inventory.
@Test(.macOSTestApplication) func launchedWindowVisibilityShowsOnlyWindowsWithExactIdentity() {
    let frame = BTRect(x: 0, y: 0, width: 600, height: 400)
    let window = lateWindow("launched", frame: frame)
    let panel = lateWindow("panel", frame: BTRect(x: 10, y: 10, width: 200, height: 100))
    let building = lateWindow("building", floating: true, frame: BTRect(x: 300, y: 300, width: 500, height: 300))

    let exact = LaunchedWindowVisibility.classify([window, panel, building], processIdentifier: 42,
        exactIDs: [window.id: 801, panel.id: 802, building.id: 803]) { _ in
        [lateRecord(801, onscreen: true, frame: frame), lateRecord(802, layer: 3, onscreen: true), lateRecord(803, onscreen: false)]
    }
    #expect(exact.shown.map(\.id) == [window.id, panel.id])
    #expect(exact.shown.first { $0.id == panel.id }?.isFloating == true)
    #expect(exact.provisionalFloatingIDs == [building.id], "An early floating verdict is provisional")
    #expect(!exact.hasUnidentifiedWindow)

    let unidentifiedSplash = LaunchedWindowVisibility.classify([building], processIdentifier: 42, exactIDs: [:]) { _ in nil }
    #expect(unidentifiedSplash.shown.isEmpty && !unidentifiedSplash.hasUnidentifiedWindow)
}

@Test(.macOSTestApplication) func restoreAcceptsOnlyTheFirstExactPromotionOfAReviewedVisit() throws {
    let launch = ApplicationLaunchInstance(processIdentifier: 53, generation: 1)
    var registry = WindowIdentityRegistry()
    let reservation = registry.reserveVisit(application: launch, number: 19)
    let id = try #require(reservation)
    let reviewed = registry.bindingRevision
    #expect(registry.restoreBindingIsCurrent(id, asOf: reviewed, visit: true))
    #expect(!registry.restoreBindingIsCurrent(id, asOf: reviewed, visit: false))
    _ = registry.resolve(application: .init(processIdentifier: 53, generation: 2), accessibilityHash: 88, exactWindowID: 19)
    #expect(registry.resolve(application: launch, accessibilityHash: 99, exactWindowID: 19) == id)
    #expect(registry.restoreBindingIsCurrent(id, asOf: reviewed, visit: true))
    #expect(!registry.restoreBindingIsCurrent(id, asOf: reviewed, visit: false))
    #expect(registry.pickerRecord(for: id, asOf: reviewed) == nil)
    let established = registry.bindingRevision
    for number: CGWindowID in [81, 19] {
        #expect(registry.resolve(application: launch, accessibilityHash: 99, exactWindowID: number) == id)
        #expect(!registry.restoreBindingIsCurrent(id, asOf: reviewed, visit: true))
        #expect(!registry.restoreBindingIsCurrent(id, asOf: established, visit: false))
    }
    let refreshed = registry.bindingRevision
    #expect(registry.restoreBindingIsCurrent(id, asOf: refreshed, visit: false))
    registry.removeAll()
    #expect(!registry.restoreBindingIsCurrent(id, asOf: refreshed, visit: false))
}

@Suite(.macOSTestApplication) struct DesktopDepartureTests {
    @Test func theOwnerMustListOnlyOtherIdentifiedWindows() {
        var registry = WindowIdentityRegistry()
        let app = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
        let mail = registry.resolve(application: app, accessibilityHash: 1, exactWindowID: 10)
        _ = registry.resolve(application: app, accessibilityHash: 2, exactWindowID: 11)
        _ = registry.resolve(application: app, accessibilityHash: 3, exactWindowID: nil)
        let server = WindowServerIndex(records: [lateRecord(10, onscreen: false)])
        #expect(registry.omits([mail], in: server) { $0 == app ? [] : nil })
        #expect(registry.omits([mail], in: server) { _ in [2] })
        #expect(!registry.omits([mail], in: server) { _ in [1, 2] })
        #expect(!registry.omits([mail], in: server) { _ in [3] })
        #expect(!registry.omits([mail], in: server) { _ in [4] })
        #expect(!registry.omits([mail], in: server) { _ in nil })
        for row in [lateRecord(10, onscreen: true), lateRecord(10, pid: 7, onscreen: false),
                    lateRecord(10, layer: 1, onscreen: false), lateRecord(11, onscreen: false)] {
            #expect(!registry.omits([mail], in: WindowServerIndex(records: [row])) { _ in [] })
        }
    }

    @Test func eachOwnerMustOmitItsOwnWindow() {
        var registry = WindowIdentityRegistry()
        let first = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
        let second = ApplicationLaunchInstance(processIdentifier: 7, generation: 2)
        let mail = registry.resolve(application: first, accessibilityHash: 1, exactWindowID: 10)
        let notes = registry.resolve(application: second, accessibilityHash: 2, exactWindowID: 12)
        _ = registry.resolve(application: first, accessibilityHash: 2, exactWindowID: 13)
        let server = WindowServerIndex(records: [lateRecord(10, onscreen: false), lateRecord(12, pid: 7, onscreen: false)])
        #expect(registry.omits([mail, notes], in: server) { $0 == first ? [2] : [] })
        #expect(!registry.omits([mail, notes], in: server) { _ in [2] })
        #expect(!registry.omits([mail, notes], in: server) { $0 == first ? [2] : nil })
    }

    @MainActor @Test(arguments: ["closed", "listed", "unreadable", "incoming", "different desktop", "reopened", "reset"])
    func onlyTheSameOmissionAtBothChecksCanExplainADeparture(change: String) {
        let clock = ManualClock()
        let check = DesktopDepartureCheck(clock: clock.clock, limit: .milliseconds(1_500))
        let display = DisplayID(rawValue: "main"), id = WindowID(rawValue: "Mail")
        let home = NativeSpaceID(rawValue: 1), away = NativeSpaceID(rawValue: 2)
        var desktop = NativeDesktopObservation(currentSpaceByDisplay: [display: home],
            knownSpacesByDisplay: [display: [home, away]], windowMembership: [id: [home]])
        var reads = 0
        func checkNow(_ state: NativeDesktopMotion = .unclear) -> Set<WindowID> {
            check.recheck([display: state], on: desktop, missing: { _ in true }) { ids in
                reads += 1
                return ids == [id] && change != "listed" && (change != "unreadable" || reads == 1)
            }
        }
        #expect(checkNow().isEmpty)
        clock.advance(by: .milliseconds(900))
        #expect(checkNow().isEmpty && reads == 0)
        clock.advance(by: .milliseconds(100))
        #expect(checkNow().isEmpty && reads == 1)
        switch change {
        case "incoming": #expect(checkNow(.sliding).isEmpty)
        case "different desktop":
            desktop.currentSpaceByDisplay[display] = away
            desktop.windowMembership[id] = [away]
        case "reopened": #expect(check.recheck([:], on: desktop, missing: { _ in false }, omitted: { _ in true }).isEmpty)
        case "reset": check.reset()
        default: break
        }
        clock.advance(by: .milliseconds(500))
        #expect(checkNow() == (change == "closed" ? [id] : []))
        if change == "closed" {
            // Another display may still be moving. Check the same owner's window list only twice.
            clock.advance(by: .milliseconds(100))
            #expect(checkNow() == [id])
            #expect(checkNow(.sliding).isEmpty && checkNow().isEmpty)
        }
        #expect(reads == (["closed", "unreadable"].contains(change) ? 2 : 1))
    }
}

@Suite("Windows that nobody can reach") struct UnreachableWindowsTests {
    private let home = NativeSpaceID(rawValue: 1), away = NativeSpaceID(rawValue: 2)
    private let launch = ApplicationLaunchInstance(processIdentifier: 7, generation: 1)
    private func row(_ number: CGWindowID, of pid: pid_t = 7) -> WindowServerRecord {
        .init(windowID: number, processIdentifier: pid, layer: 0, frame: .init(x: 60, y: 40, width: 380, height: 300),
              isOnscreen: false, alpha: 1)
    }
    private func sweep(_ windows: inout UnreachableWindows, rows: [CGWindowID], showing: NativeSpaceID,
                       listed: Set<CGWindowID> = [], answers: Bool = true, covers: Bool = true,
                       desktops: [CGWindowID: Set<NativeSpaceID>]) {
        windows.beginSweep()
        windows.update(rows: rows.map { row($0) }, showing: [showing], covers: { _ in covers },
                       launch: { _ in covers ? launch : nil }, lists: { listed.contains($0.number) },
                       answers: { _ in answers }, desktops: { desktops[$0.number] })
    }

    /// Two settled sweeps while its desktop shows.
    private func close(_ windows: inout UnreachableWindows) {
        for _ in 0..<2 {
            sweep(&windows, rows: [4], showing: away, desktops: [4: [away]])
            windows.confirmClosed { _, _ in true }
        }
    }

    /// The window server names no desktop for a window that was never shown,
    /// or for a tab behind another tab. An unknown answer proves nothing.
    @Test func onlyAWindowOnNoDesktopIsLeftOutAtOnce() {
        var windows = UnreachableWindows()
        sweep(&windows, rows: [1, 2, 3], showing: home, desktops: [1: [], 2: [away]])
        #expect(windows.numbers == [1] && windows.closed.isEmpty)
        sweep(&windows, rows: [1], showing: home, listed: [1], desktops: [1: []])
        #expect(windows.numbers.isEmpty, "The app still reports this window")
    }

    @Test func aKeptWindowCountsOnlyAfterConfirmationAndOnlyForItsLaunch() {
        var windows = UnreachableWindows()
        sweep(&windows, rows: [4], showing: away, desktops: [4: [away]])
        windows.confirmClosed { _, _ in true }
        #expect(!windows.hasClosedWindow(of: launch))
        sweep(&windows, rows: [4], showing: away, desktops: [4: [away]])
        windows.confirmClosed { _, _ in true }
        #expect(windows.hasClosedWindow(of: launch))
        #expect(!windows.hasClosedWindow(of: .init(processIdentifier: launch.processIdentifier, generation: 2)))
        windows.reopened(4, of: launch)
        #expect(!windows.hasClosedWindow(of: launch))
    }

    @Test func aClosedWindowIsRememberedAfterItsDesktopShowed() {
        var windows = UnreachableWindows()
        let desktops: [CGWindowID: Set<NativeSpaceID>] = [4: [away], 5: [away]]
        sweep(&windows, rows: [4, 5], showing: home, desktops: desktops)
        windows.confirmClosed { _, _ in true }
        #expect(windows.numbers.isEmpty, "From another desktop, both windows can be open")
        // Window 5 is open: it is on screen here, so it has no off-screen row.
        sweep(&windows, rows: [4], showing: away, desktops: desktops)
        #expect(windows.numbers.isEmpty, "A desktop that still changes proves nothing")
        windows.confirmClosed { _, _ in false }
        windows.confirmClosed { _, _ in true }
        #expect(windows.numbers.isEmpty && windows.unconfirmed.isEmpty, "The second read saw it open, and old evidence is gone")
        close(&windows)
        #expect(windows.numbers == [4])
        sweep(&windows, rows: [4, 5], showing: home, desktops: desktops)
        #expect(windows.numbers == [4] && windows.closed == [.init(application: launch, number: 4): away])
    }

    /// An app can leave out an open window for one read, for example while it
    /// opens. One answer never leaves a window out, and a contrary one starts again.
    @Test(arguments: ["listed", "on screen", "no answer", "moved", "not settled"], [true, false])
    func oneSweepNeverLeavesAWindowOut(_ between: String, isKnown: Bool) {
        var windows = UnreachableWindows()
        let key = UnreachableWindows.Key(application: launch, number: 4)
        func look(listed: Bool = false, offScreen: Bool = true, answers: Bool = true, on space: NativeSpaceID = away, settled: Bool = true) {
            sweep(&windows, rows: offScreen ? [4] : [], showing: space, listed: listed ? [4] : [], answers: answers, desktops: [4: [space]])
            // An app without an answer reports nothing about its known windows either.
            if isKnown, answers { windows.see([.init(key: key, isListed: listed, isOffScreen: offScreen, spaces: [space])], showing: [space]) }
            windows.confirmClosed { _, _ in settled }
        }
        look()
        #expect(windows.closed.isEmpty && windows.numbers.isEmpty)
        switch between {
        case "listed": look(listed: true)
        case "on screen": look(offScreen: false)
        case "no answer": look(answers: false)
        case "moved": look(on: home)
        default: look(settled: false)
        }
        #expect(windows.closed.isEmpty, "Two different answers")
        look()
        #expect(windows.closed.isEmpty, "The first look no longer counts")
        look()
        #expect(windows.closed == [key: away])
    }

    @Test(arguments: ["listed", "no answer", "moved", "on screen", "unknown", "new launch"])
    func anythingElseKeepsTheWindow(_ change: String) {
        var windows = UnreachableWindows()
        if change == "listed" || change == "no answer" {
            // Minimized windows and an app that did not answer.
            for _ in 0..<3 {
                sweep(&windows, rows: [4], showing: away, listed: change == "listed" ? [4] : [], answers: change != "no answer",
                      desktops: [4: [away]])
                windows.confirmClosed { _, _ in true }
            }
            #expect(windows.numbers.isEmpty && windows.closed.isEmpty)
            return
        }
        close(&windows)
        #expect(windows.numbers == [4])
        let third = NativeSpaceID(rawValue: 3)
        switch change {
        case "moved": sweep(&windows, rows: [4], showing: home, desktops: [4: [third]])
        case "on screen": sweep(&windows, rows: [], showing: home, desktops: [:])
        case "unknown": sweep(&windows, rows: [4], showing: home, desktops: [:])
        default:
            windows.update(rows: [row(4)], showing: [home],
                           launch: { _ in .init(processIdentifier: 7, generation: 2) }, lists: { _ in false },
                           answers: { _ in true }, desktops: { _ in [away] })
        }
        #expect(windows.numbers.isEmpty && windows.closed.isEmpty)
    }

    /// Opened and left again before the next read of all desktops.
    @Test func aWindowThatOpensAgainIsNoLongerClosed() {
        var windows = UnreachableWindows()
        close(&windows)
        #expect(windows.needsLook(4, of: launch) && !windows.needsLook(5, of: launch))
        windows.reopened(4, of: launch)
        #expect(windows.numbers.isEmpty && windows.closed.isEmpty)
        sweep(&windows, rows: [4], showing: home, desktops: [4: [away]])
        #expect(windows.numbers.isEmpty, "From another desktop it is an open window again")
    }

    /// Every sweep sees the known windows. Without a confirmation, that never leaves one out.
    @Test(arguments: ["stays", "shown", "listed", "moved", "gone", "opened"])
    func aKnownWindowThatLooksClosedOnlyNeedsAnotherLook(_ change: String) {
        var windows = UnreachableWindows()
        let key = UnreachableWindows.Key(application: launch, number: 4)
        func see(listed: Bool = false, offScreen: Bool = true, on space: NativeSpaceID, showing: NativeSpaceID) {
            windows.see([.init(key: key, isListed: listed, isOffScreen: offScreen, spaces: [space])], showing: [showing])
        }
        see(on: away, showing: home)
        #expect(windows.suspects.isEmpty, "Its desktop does not show")
        see(on: away, showing: away)
        see(on: away, showing: home)
        #expect(windows.suspects == [key: away] && windows.numbers.isEmpty && windows.closed.isEmpty)
        switch change {
        case "shown": see(offScreen: false, on: away, showing: away)
        case "listed": see(listed: true, on: away, showing: home)
        case "moved": see(on: .init(rawValue: 3), showing: home)
        case "gone": windows.forget { $0 == key }
        case "opened": windows.reopened(4, of: launch)
        default: break
        }
        #expect(windows.suspects.isEmpty == (change != "stays"))
        guard change == "stays" else { return }
        // Only settled looks at its own desktop are an answer.
        for _ in 0..<2 {
            windows.beginSweep()
            see(on: away, showing: home)
            windows.confirmClosed { _, _ in true }
        }
        for _ in 0..<2 {
            #expect(windows.closed.isEmpty)
            see(on: away, showing: away)
            windows.confirmClosed { _, _ in true }
        }
        #expect(windows.closed == [key: away] && windows.numbers == [4])
    }

    /// The Window Switcher reads one app at a time.
    @Test func aReadOfOneAppKeepsWhatIsKnownAboutTheOthers() {
        var windows = UnreachableWindows()
        close(&windows)
        sweep(&windows, rows: [4], showing: home, covers: false, desktops: [:])
        #expect(windows.numbers == [4])
    }

    @Test func aWindowThatNobodyCanReachDoesNotStopAnActivation() {
        let index = WindowServerIndex(records: [row(4), row(5)], collectVisits: true)
        #expect(!index.confirmsActivation(of: 7, onScreen: [], offScreen: [5]))
        #expect(index.confirmsActivation(of: 7, onScreen: [], offScreen: [5], unreachable: [4]))
    }
}
