import AppKit
@preconcurrency import ApplicationServices
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

struct PickerWindowDiscoveryTests {
    private typealias Discovery = PickerWindowDiscovery<Int>

    @Test func activationRejectsChangedOwnersVisibilityDuplicatesAndLateSiblings() {
        let a = row
        var b = a
        b.windowID += 1
        b.isOnscreen = true
        var extra = a
        extra.windowID += 2
        func accepted(_ records: [WindowServerRecord]) -> Bool {
            WindowServerIndex(records: records, collectVisits: true).confirmsActivation(
                of: a.processIdentifier, onScreen: [b.windowID], offScreen: [a.windowID])
        }
        #expect(accepted([a, b]))
        #expect(!accepted([a]))
        #expect(!accepted([b]))
        #expect(!accepted([a, b, a]))
        #expect(!accepted([a, b, b]))
        #expect(!accepted([a, b, extra]))
        #expect(!accepted([a, b, extra, extra]))
        extra.isOnscreen = true
        #expect(!accepted([a, b, extra]))
        extra.processIdentifier += 1
        #expect(accepted([a, b, extra]))
        #expect(accepted([a, b, extra, extra]))
        var collision = extra
        collision.processIdentifier = a.processIdentifier
        #expect(!accepted([a, b, extra, collision]))
        #expect(!accepted([a, b, collision, extra]))
        var replaced = a
        replaced.processIdentifier += 1
        #expect(!accepted([replaced, b]))
        replaced = a
        replaced.isOnscreen = true
        #expect(!accepted([replaced, b]))
        replaced = a
        replaced.layer = 1
        #expect(!accepted([replaced, b]))
    }

    @Test func activationNeedsEveryRemoteWindowNumberAndOwnerIncludingFirstVisits() {
        let a = row
        var b = a
        b.windowID += 1
        var c = b
        c.processIdentifier += 1
        c.windowID += 1
        let first = WindowSnapshot(id: .init(rawValue: "a"), processIdentifier: a.processIdentifier,
                                   frame: a.frame, displayID: screen.id)
        var second = first
        second.id = .init(rawValue: "b")
        let numbers = [first.id: a.windowID, second.id: b.windowID]
        func omitted(_ windows: [WindowSnapshot]) -> Set<pid_t> {
            WindowServerIndex.omittedPickerProcesses([a, b, c], windows: windows, number: { numbers[$0] })
        }
        #expect(omitted([first]) == [a.processIdentifier, c.processIdentifier])
        #expect(omitted([first, second]) == [c.processIdentifier])
        second.processIdentifier = c.processIdentifier
        #expect(omitted([first, second]) == [a.processIdentifier, c.processIdentifier])
        #expect(WindowServerIndex.omittedPickerProcesses([a], windows: [first], number: { _ in nil }) == [a.processIdentifier])
        #expect(WindowServerIndex.omittedPickerProcesses([], windows: []) { _ in nil }.isEmpty)
    }

    @Test func aSuccessfulEmptyOrPartialListCannotOmitOrdinaryVisibleWindows() {
        var a = row
        a.isOnscreen = true
        var b = a
        b.windowID += 1
        let index = WindowServerIndex(records: [a, b], collectVisits: true)
        let first = WindowSnapshot(id: .init(rawValue: "a"), processIdentifier: a.processIdentifier,
                                   frame: a.frame, displayID: screen.id)
        var second = first
        second.id = .init(rawValue: "b")
        let numbers = [first.id: a.windowID, second.id: b.windowID]
        #expect(index.unreportedVisibleApplications([], number: { numbers[$0] }) == [a.processIdentifier])
        #expect(index.unreportedVisibleApplications([first], number: { numbers[$0] }) == [a.processIdentifier])
        #expect(index.unreportedVisibleApplications([first, second], number: { numbers[$0] }).isEmpty)
        #expect(index.unreportedVisibleApplications([first], number: { _ in nil }) == [a.processIdentifier])
        #expect(index.unreportedVisibleApplications([first, second], number: { _ in nil }).isEmpty)
        b.alpha = 0
        var small = a
        small.windowID += 2
        small.frame.size.height = 24
        var overlay = a
        overlay.windowID += 3
        overlay.layer = 8
        let surfaces = WindowServerIndex(records: [a, b, small, overlay, row], collectVisits: true)
        #expect(surfaces.unreportedVisibleApplications([first], number: { numbers[$0] }).isEmpty)
    }

    @Test func visibleWindowsRequireTheSameProcessAndExactNumberWhenKnown() {
        var a = row
        a.isOnscreen = true
        var b = a
        b.windowID += 1
        let index = WindowServerIndex(records: [a, b])
        let first = WindowSnapshot(id: .init(rawValue: "a"), processIdentifier: a.processIdentifier,
                                   frame: a.frame, displayID: screen.id)
        var second = first
        second.id = .init(rawValue: "b")
        let pid = a.processIdentifier
        #expect(index.unreportedVisibleApplications([first, second]) { _ in a.windowID } == [pid])
        #expect(index.unreportedVisibleApplications([first, second]) { $0 == first.id ? nil : b.windowID }.isEmpty)
        #expect(index.unreportedVisibleApplications([first, first]) { _ in nil } == [pid])
        second.processIdentifier += 1
        #expect(index.unreportedVisibleApplications([first, second]) { $0 == first.id ? a.windowID : b.windowID } == [pid])
        #expect(index.unreportedVisibleApplications([first, second]) { _ in nil } == [pid])
    }

    @Test func unnumberedWindowsNeedDistinctMatchingFramesRegardlessOfOrder() {
        var a = row
        a.isOnscreen = true
        var b = a
        b.windowID += 1
        b.frame.origin.x += 240
        let index = WindowServerIndex(records: [a, b])
        var both = WindowSnapshot(id: .init(rawValue: "both"), processIdentifier: a.processIdentifier,
                                  frame: a.frame, displayID: screen.id)
        both.frame.origin.x += 120
        var single = both
        single.id = .init(rawValue: "single")
        for frame in [a.frame, b.frame] {
            single.frame = frame
            #expect(index.unreportedVisibleApplications([both, single]) { _ in nil }.isEmpty)
        }
        both.frame = b.frame
        #expect(index.unreportedVisibleApplications([both, single]) { _ in nil } == [a.processIdentifier])
    }

    @Test func onlyFullPickerReadsCheckVisibleAlphaAndOrdinaryBounds() {
        func record(_ id: Int, width: Int = 80, height: Int = 48, alpha: Double = 1) -> NSDictionary {
            [kCGWindowNumber: id, kCGWindowOwnerPID: id, kCGWindowLayer: 0, kCGWindowIsOnscreen: true,
             kCGWindowAlpha: alpha, kCGWindowBounds: ["X": 10, "Y": 10, "Width": width, "Height": height]]
        }
        let info = [record(1), record(2, width: 79), record(3, height: 47), record(4, alpha: 0)]
        let local = AccessibilityWindowSystem.windowServerRecords(from: info, defaultOnscreen: false)
        #expect(local.allSatisfy { $0.alpha == nil })
        #expect(WindowServerIndex(records: local).unreportedVisibleApplications([]) { _ in nil }.isEmpty)
        let records = AccessibilityWindowSystem.windowServerRecords(
            from: info, defaultOnscreen: false, readVisibleAlpha: true)
        let index = WindowServerIndex(records: records)
        #expect(index.unreportedVisibleApplications([]) { _ in nil } == [1])
        #expect(index.visitCandidates.isEmpty)
    }

    @Test func failedAttributesNeedVisibleEvidenceFromTheSameLaunch() {
        var visible = row
        visible.windowID = 85
        visible.isOnscreen = true
        var popover = visible
        popover.windowID = 92
        popover.layer = 7
        let index = WindowServerIndex(records: [row, visible, popover])
        #expect(index.needsVisibleRead(85, processIdentifier: 7))
        #expect(index.needsVisibleRead(nil, processIdentifier: 7))
        #expect(index.needsVisibleRead(999, processIdentifier: 7))
        #expect(!index.needsVisibleRead(row.windowID, processIdentifier: 7))
        #expect(!index.needsVisibleRead(92, processIdentifier: 7))
        #expect(!index.needsVisibleRead(85, processIdentifier: 9))
        #expect(!index.needsVisibleRead(nil, processIdentifier: 9))
    }

    @MainActor @Test func aSuccessfulListWithOneUnreadableWindowIsIncomplete() {
        var failures = 0
        func read(_ attributes: AccessibilityWindowSystem.SnapshotAttributes?) -> Bool {
            AccessibilityWindowSystem.snapshotGeometry(attributes, displays: [(screen.id, frame)]) {
                failures += 1
            } != nil
        }
        #expect(read(fields))
        // A batch and a scalar fallback that both miss position or size.
        #expect(!read(nil))
        #expect(failures == 1)
        var tiny = fields
        tiny.size = CGSize(width: 10, height: 10)
        #expect(!read(tiny))
        var menu = fields
        menu.role = kAXMenuRole
        #expect(!read(menu))
        #expect(failures == 1)
        var broken = fields
        broken.position.x = .nan
        #expect(!read(broken))
        #expect(failures == 2)
    }

    @MainActor @Test func aWindowOnAnotherDesktopVetoesAWindowlessReopen() {
        let other: NSDictionary = [kCGWindowOwnerPID: 3, kCGWindowLayer: 0]
        let menu: NSDictionary = [kCGWindowOwnerPID: 42, kCGWindowLayer: 25]
        let remote: NSDictionary = [kCGWindowOwnerPID: 42, kCGWindowLayer: 0, kCGWindowIsOnscreen: false]
        let unknown: NSDictionary = [kCGWindowOwnerPID: 42]
        #expect(AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: [other, menu]))
        #expect(!AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: [other, menu, remote]))
        #expect(!AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: [other, unknown]))
        #expect(!AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: nil))
        #expect(!AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: []))
    }

    /// Every app has layer-zero strips for its menu bar, so a running app
    /// without a window never looked windowless.
    @MainActor @Test func menuBarStripsAndClosedWindowsAllowAWindowlessReopen() {
        func row(_ number: Int, _ width: Double, _ height: Double) -> NSDictionary {
            [kCGWindowOwnerPID: 42, kCGWindowLayer: 0, kCGWindowNumber: number,
             kCGWindowBounds: CGRect(x: 0, y: 0, width: width, height: height).dictionaryRepresentation]
        }
        let strip = row(8, 1512, 33), window = row(9, 890, 949)
        #expect(AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: [strip]))
        #expect(!AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: [strip, window]))
        #expect(!AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: [strip, window], unreachable: [8]))
        #expect(AccessibilityWindowSystem.hasNoOrdinaryWindows(42, in: [strip, window], unreachable: [9]))
    }

    @Test func anUndatedLaunchNeedsTheSameLiveAppInstance() {
        var compares = 0
        func same(_ result: Bool) -> Bool { compares += 1; return result }
        #expect(PickerLaunch.matches(7, 7) { same(false) })
        #expect(!PickerLaunch.matches(7, 8) { same(true) })
        #expect(!PickerLaunch.matches(nil, 7) { same(true) })
        #expect(!PickerLaunch.matches(7, nil) { same(true) })
        #expect(compares == 0)
        #expect(PickerLaunch.matches(nil, nil) { same(true) })
        #expect(!PickerLaunch.matches(nil, nil) { same(false) })
        #expect(compares == 2)
    }

    @Test func aFocusReadPreservesTheNextVisitButRetiresEveryOlderBinding() throws {
        var registry = WindowIdentityRegistry()
        let launch = ApplicationLaunchInstance(processIdentifier: 23, generation: 1)
        let other = ApplicationLaunchInstance(processIdentifier: 23, generation: 2)
        let reserved = registry.reserveVisit(application: launch, number: 78)
        let id = try #require(reserved)
        let original = registry.bindingRevision
        #expect(registry.matchesVisit(id, application: launch, number: 78, asOf: original))
        let focused = registry.resolve(application: launch, accessibilityHash: 11, exactWindowID: 78)
        #expect(focused == id)
        #expect(!registry.matchesVisit(id, application: launch, number: 78, asOf: original))
        let current = registry.bindingRevision
        #expect(registry.matchesVisit(id, application: launch, number: 78, asOf: current))
        #expect(!registry.matchesVisit(id, application: other, number: 78, asOf: current))
        #expect(!registry.matchesVisit(id, application: launch, number: 79, asOf: current))
        _ = registry.resolve(application: launch, accessibilityHash: 12, exactWindowID: 78)
        #expect(!registry.matchesVisit(id, application: launch, number: 78, asOf: current))
        _ = registry.remove(processIdentifier: 23)
        #expect(!registry.matchesVisit(id, application: launch, number: 78, asOf: registry.bindingRevision))
    }

    @Test func coldPickerFindsKeyAndMainWithoutAddingThemToTheLayoutList() throws {
        var calls: [[String]] = []
        var fallbacks = 0
        let result = Discovery.read(includeRemote: true, batch: { names in
            calls.append(names)
            return (.success, [[] as [Int], 21, 22])
        }, decode: { $0 as? Int }, fallback: {
            fallbacks += 1
            return []
        })
        let read = try #require(result)
        #expect(read.windows.isEmpty)
        #expect(read.omitted == [21, 22])
        #expect(calls == [[kAXWindowsAttribute, kAXFocusedWindowAttribute, kAXMainWindowAttribute]])
        #expect(fallbacks == 0)
    }

    @Test func localSweepsAndFailedBatchesOnlyUseTheOrdinaryList() throws {
        var batches = 0
        var fallbacks = 0
        func read(remote: Bool, response: [Any]?, list: [Int]?) -> Discovery? {
            Discovery.read(includeRemote: remote, batch: { _ in
                batches += 1
                return (.success, response)
            }, decode: { $0 as? Int }, fallback: {
                fallbacks += 1
                return list
            })
        }
        let local = try #require(read(remote: false, response: [[1], 2, 3], list: [4]))
        #expect(local.windows == [4])
        #expect(local.omitted.isEmpty)
        #expect(batches == 0)
        #expect(fallbacks == 1)

        let malformed: [[Any]?] = [nil, [[1], 2], [NSNull(), 2, 3], [[1, NSNull()], 2, 3]]
        for response in malformed {
            let recovered = try #require(read(remote: true, response: response, list: [4]))
            #expect(recovered.windows == [4])
            #expect(recovered.omitted.isEmpty)
        }
        #expect(read(remote: true, response: [NSNull(), 2, 3], list: nil) == nil)
        #expect(batches == malformed.count + 1)
        #expect(fallbacks == batches + 1)
    }

    @Test func onlyCompatibilityErrorsRetryTheOrdinaryList() {
        var calls = 0
        func read(_ error: AXError) -> Discovery? {
            Discovery.read(includeRemote: true, batch: { _ in (error, nil) }, decode: { $0 as? Int }, fallback: {
                calls += 1
                return [4]
            })
        }
        for error in [AXError.cannotComplete, .apiDisabled, .invalidUIElement] {
            #expect(read(error) == nil)
        }
        #expect(calls == 0)
        #expect(read(.notImplemented)?.windows == [4])
        #expect(read(.attributeUnsupported)?.windows == [4])
        #expect(calls == 2)
    }

    @Test func aVisitNeedsExplicitNonMinimizedEvidence() throws {
        var position = fields.position
        var size = fields.size
        let point = try #require(AXValueCreate(.cgPoint, &position))
        let extent = try #require(AXValueCreate(.cgSize, &size))
        var values: [Any] = [kAXWindowRole, point, extent, false, false, "Document", kAXStandardWindowSubrole]
        #expect(AccessibilityWindowSystem.parsedVisitAttributes(values) == fields)
        values[3] = NSNull()
        #expect(AccessibilityWindowSystem.parsedVisitAttributes(values) == nil)
        values[3] = true
        #expect(AccessibilityWindowSystem.parsedVisitAttributes(values) == nil)
        #expect(AccessibilityWindowSystem.parsedVisitAttributes([]) == nil)
    }

    @Test func referencesRequireTheExactProcessAndNonzeroNumber() {
        let read = Discovery(windows: [], omitted: [21, 22])
        let aliases = read.references(for: 7, owner: { _ in 7 }, number: { _ in 83 })
        #expect(aliases == [83: 21])
        let otherApp = read.references(for: 7, owner: { $0 == 21 ? 7 : 8 }, number: { UInt32($0) })
        #expect(otherApp == [21: 21])
        let missing = read.references(for: 7, owner: { _ in 7 }, number: { $0 == 21 ? 0 : nil })
        #expect(missing.isEmpty)
    }

    private let frame = BTRect(x: 0, y: 0, width: 1000, height: 700)
    private var screen: DisplaySnapshot {
        .init(id: .init(rawValue: "primary"), frame: frame, visibleFrame: frame)
    }
    private var row: WindowServerRecord {
        .init(windowID: 83, processIdentifier: 7, layer: 0,
              frame: .init(x: 50, y: 40, width: 300, height: 200), isOnscreen: false, alpha: 1)
    }
    private var fields: AccessibilityWindowSystem.SnapshotAttributes {
        .init(role: kAXWindowRole, position: .init(x: 80, y: 90), size: .init(width: 480, height: 350),
              minimized: false, fullScreen: false, title: "Document", subrole: kAXStandardWindowSubrole,
              minimumSizes: [])
    }

    @Test func sameTitleAndBoundsDoNotCombineTwoFirstVisitsOrCreateLayoutBindings() throws {
        let launch = ApplicationLaunchInstance(processIdentifier: 7, generation: 1)
        var registry = WindowIdentityRegistry()
        let references = Discovery(windows: [], omitted: [21, 22]).references(
            for: 7, owner: { _ in 7 }, number: { UInt32($0 + 62) }
        )
        var cards: [WindowSnapshot] = []
        for number in [CGWindowID(83), 84] {
            var server = row
            server.windowID = number
            server.frame.origin.x = -800
            let reservation = registry.reserveVisit(application: launch, number: number)
            let id = try #require(reservation)
            let card = Discovery.visit(id: id, row: server, bundle: "app", screen: screen,
                                       reference: references[number], available: { true }, attributes: { _ in fields })
            cards.append(try #require(card))
        }
        #expect(cards.map(\.title) == ["Document", "Document"])
        #expect(cards[0].frame == fields.windowFrame)
        #expect(cards[0].id != cards[1].id)
        #expect(registry.records.isEmpty)
        let arrived = registry.resolve(application: launch, accessibilityHash: 31, exactWindowID: 83)
        #expect(arrived == cards[0].id)
        #expect(registry.reserveVisit(application: launch, number: 83) == nil)
    }

    @Test func missingOrConflictingMembershipLeavesEvidenceWithoutCreatingACard() {
        let home = NativeSpaceID(rawValue: 1), away = NativeSpaceID(rawValue: 2)
        var state = NativeDesktopObservation(currentSpaceByDisplay: [screen.id: home],
            knownSpacesByDisplay: [screen.id: [home, away]])
        state.desktopOrder[screen.id] = [home, away]
        for spaces: Set<NativeSpaceID>? in [nil, [], [home, away], [.init(rawValue: 19)]] {
            var failures = 0
            let place = row.destination(in: state, spaces: spaces) { failures += 1 }
            #expect(place == nil)
            #expect(failures == 1)
        }
        var notAWindow = row
        notAWindow.frame.size.height = 25
        var failures = 0
        #expect(notAWindow.destination(in: state, spaces: nil) { failures += 1 } == nil)
        #expect(row.destination(in: state, spaces: [home]) { failures += 1 } == nil)
        #expect(row.destination(in: state, spaces: [away]) { failures += 1 }?.spaceID == away)
        #expect(failures == 0)
    }

    @Test func anUnreadFirstListIsIncompleteEvenWhenAnotherAppOnTheSameDesktopResponds() {
        var failures: [WindowID] = []
        var cards: [WindowID] = []
        let desktop = NativeSpaceID(rawValue: 3)
        var topology = NativeDesktopObservation(currentSpaceByDisplay: [screen.id: .init(rawValue: 1)],
            knownSpacesByDisplay: [screen.id: [desktop, .init(rawValue: 1)]])
        topology.desktopOrder[screen.id] = [.init(rawValue: 1), desktop]
        for pid in [Int32(7), 8] {
            var candidate = row
            candidate.processIdentifier = pid
            candidate.windowID = UInt32(pid + 100)
            let list = Discovery.read(includeRemote: true,
                batch: { _ in pid == 7 ? (.cannotComplete, nil) : (.success, [[Int](), NSNull(), NSNull()]) },
                decode: { $0 as? Int }, fallback: { nil })
            let id = WindowID(rawValue: "new-\(pid)")
            #expect(candidate.destination(in: topology, spaces: [desktop])?.spaceID == desktop)
            if let item = Discovery.visit(id: id, row: candidate, bundle: "example.\(pid)", screen: screen,
                reference: nil, applicationRead: list != nil, available: { true },
                attributes: { _ in Issue.record("No supplemental reference to read"); return nil },
                incomplete: { failures.append(id) }) {
                cards.append(item.id)
            }
        }
        #expect(failures == [.init(rawValue: "new-7")])
        #expect(cards == [.init(rawValue: "new-8")])
    }

    @Test func offDisplaySupplementalEvidenceMustBlockSave() {
        var missing: [WindowID] = []
        var outside = fields
        outside.position.x = screen.frame.maxX + 20
        let id = WindowID(rawValue: "new")
        let card = Discovery.visit(id: id, row: row, bundle: "app", screen: screen,
                                   reference: 42, available: { true }, attributes: { _ in outside },
                                   incomplete: { missing.append(id) })
        #expect(card == nil && missing == [id])
    }

    @Test func aTimeoutLeavesEvidenceForSaveButNeverAPickerRow() {
        var failures = 0
        func result(_ fields: AccessibilityWindowSystem.SnapshotAttributes?, reference: Int? = 48) -> WindowSnapshot? {
            Discovery.visit(id: .init(rawValue: "pending"), row: row, bundle: "app", screen: screen,
                            reference: reference, available: { true }, attributes: { _ in fields },
                            incomplete: { failures += 1 })
        }
        #expect(result(nil) == nil)
        #expect(failures == 1)
        var invalid = fields
        invalid.position.x = .infinity
        #expect(result(invalid) == nil)
        #expect(failures == 2)
        var minimized = fields
        minimized.minimized = true
        #expect(result(minimized) == nil)
        #expect(result(fields) != nil)
        #expect(result(nil, reference: nil) != nil)
        #expect(failures == 2)
    }

    @Test func onlyAnUnmatchedWindowCanUseTheNumberedFallback() {
        func card(_ attributes: AccessibilityWindowSystem.SnapshotAttributes?, reference: Int? = 21,
                  available: () -> Bool = { true }) -> WindowSnapshot? {
            Discovery.visit(id: .init(rawValue: "first"), row: row, bundle: "app", screen: screen,
                            reference: reference, available: available, attributes: { _ in attributes })
        }
        #expect(card(nil, reference: nil)?.title == "")
        #expect(card(nil) == nil)
        #expect(card(nil, reference: nil, available: { false }) == nil)
        var hidden = false
        let hiddenDuringRead = card(fields, available: {
            defer { hidden = true }
            return !hidden
        })
        #expect(hiddenDuringRead == nil)
        var invalid = fields
        invalid.minimized = true
        #expect(card(invalid) == nil)
        invalid = fields
        invalid.fullScreen = true
        #expect(card(invalid) == nil)
        invalid = fields
        invalid.subrole = kAXUnknownSubrole
        #expect(card(invalid) == nil)
        invalid = fields
        invalid.position.x = .infinity
        #expect(card(invalid) == nil)
        invalid = fields
        invalid.role = kAXButtonRole
        #expect(card(invalid) == nil)
    }
}
