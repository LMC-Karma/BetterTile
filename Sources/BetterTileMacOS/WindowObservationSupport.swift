import ApplicationServices
import BetterTileCore
import Darwin
import Foundation
import os

struct ApplicationLaunchInstance: Hashable {
    var processIdentifier: pid_t
    var generation: UInt64
}

enum PickerLaunch {
    /// Absence of a date is never evidence that a PID still names the
    /// same app. AppKit can compare the two running instances directly.
    static func matches(_ previous: UInt64?, _ current: UInt64?, sameInstance: () -> Bool) -> Bool {
        guard previous == current else { return false }
        return previous != nil || sameInstance()
    }
}

struct WindowIdentityRecord: Equatable {
    var windowID: WindowID
    var application: ApplicationLaunchInstance
    var accessibilityHashes: Set<CFHashCode>
    var exactWindowID: CGWindowID?
    // Some apps return an empty AXWindows list on another Space. Keep the
    // exact reference with its launch identity until that identity retires.
    // It never participates in placement or in the visible window cache.
    var pickerReference: AXUIElement?
    var bindingRevision: UInt64 = 0
    // Only a first exact promotion may carry a visit's Restore approval.
    // A subsequent bind changes bindingRevision, even if the number returns.
    var promotedAt: UInt64?

    func needsPickerRead(observed: Set<CFHashCode>?, desktop: NativeDesktopObservation,
                         server: WindowServerIndex) -> Bool {
        guard let observed, accessibilityHashes.isDisjoint(with: observed),
              let spaces = desktop.windowMembership[windowID], spaces.count == 1,
              let space = spaces.first, !desktop.currentSpaceByDisplay.values.contains(space),
              let exactWindowID else { return false }
        return server.isOffscreenWindow(exactWindowID, processIdentifier: application.processIdentifier)
    }

    func matchesPickerReference(launch: ApplicationLaunchInstance, hash: CFHashCode, number: CGWindowID?) -> Bool {
        guard launch == application, accessibilityHashes.contains(hash),
              let exactWindowID, exactWindowID != 0 else { return false }
        return number == exactWindowID
    }
}

struct WindowIdentityRegistry {
    private struct ElementKey: Hashable {
        var application: ApplicationLaunchInstance
        var accessibilityHash: CFHashCode
    }

    private struct ExactKey: Hashable {
        var application: ApplicationLaunchInstance
        var exactWindowID: CGWindowID
    }

    private(set) var records: [WindowID: WindowIdentityRecord] = [:]
    private var elementIDs: [ElementKey: WindowID] = [:]
    private var exactIDs: [ExactKey: WindowID] = [:]
    // Reserve only an opaque ID. This is deliberately outside the layout,
    // mutation and Accessibility lookup tables until an exact AX match.
    private var visits: [ExactKey: WindowID] = [:]
    private var nextWindowSequence: UInt64 = 0
    // One value per presentation pins every row without duplicating the registry.
    // Survives removeAll(), like the window sequence.
    private(set) var bindingRevision: UInt64 = 0

    func registeredWindow(application: ApplicationLaunchInstance, number: CGWindowID) -> WindowID? {
        exactIDs[ExactKey(application: application, exactWindowID: number)]
    }

    /// Only an identified window of this launch can rule out a missing one.
    /// An unknown Accessibility element could be that window with a new reference.
    func omits(_ missing: Set<WindowID>, in server: WindowServerIndex,
               listedBy: (ApplicationLaunchInstance) -> Set<CFHashCode>?) -> Bool {
        var owners = Set<ApplicationLaunchInstance>()
        for id in missing {
            guard let record = records[id], let number = record.exactWindowID,
                  server.isOffscreenWindow(number, processIdentifier: record.application.processIdentifier) else { return false }
            owners.insert(record.application)
        }
        for owner in owners {
            guard let hashes = listedBy(owner) else { return false }
            for hash in hashes {
                guard let id = windowID(application: owner, accessibilityHash: hash),
                      exactWindowID(for: id) != nil, !missing.contains(id) else { return false }
            }
        }
        return !owners.isEmpty
    }

    mutating func reserveVisit(application: ApplicationLaunchInstance, number: CGWindowID) -> WindowID? {
        let key = ExactKey(application: application, exactWindowID: number)
        guard number != 0, exactIDs[key] == nil else { return nil }
        if let existing = visits[key] { return existing }
        let id = nextID(application)
        visits[key] = id
        bindingRevision &+= 1
        return id
    }

    func reservedVisit(application: ApplicationLaunchInstance, number: CGWindowID) -> WindowID? {
        visits[ExactKey(application: application, exactWindowID: number)]
    }

    func matchesVisit(_ id: WindowID, application: ApplicationLaunchInstance, number: CGWindowID,
                      asOf revision: UInt64) -> Bool {
        let key = ExactKey(application: application, exactWindowID: number)
        if visits[key] == id { return true }
        guard exactIDs[key] == id, let record = pickerRecord(for: id, asOf: revision) else { return false }
        return record.application == application && record.exactWindowID == number
    }

    private mutating func nextID(_ application: ApplicationLaunchInstance) -> WindowID {
        nextWindowSequence &+= 1
        return WindowID(rawValue: "\(application.processIdentifier):\(application.generation):\(nextWindowSequence)")
    }

    func pickerRecord(for id: WindowID, asOf revision: UInt64) -> WindowIdentityRecord? {
        guard let record = records[id], let number = record.exactWindowID, number != 0,
              record.bindingRevision > 0, record.bindingRevision <= revision else { return nil }
        return record
    }

    /// The opaque ID is never reused. Only an exact launch and window number
    /// can promote a reservation to an Accessibility record with that same ID.
    func restoreBindingIsCurrent(_ id: WindowID, asOf revision: UInt64, visit: Bool) -> Bool {
        guard revision <= bindingRevision else { return false }
        guard let record = records[id] else { return visit && visits.values.contains(id) }
        return record.bindingRevision <= revision || (visit && record.promotedAt == record.bindingRevision)
    }

    mutating func resolve(
        application: ApplicationLaunchInstance,
        accessibilityHash: CFHashCode,
        exactWindowID: CGWindowID?,
        pickerReference: AXUIElement? = nil
    ) -> WindowID {
        let elementKey = ElementKey(
            application: application,
            accessibilityHash: accessibilityHash
        )
        if let existing = elementIDs[elementKey] {
            bind(exactWindowID, to: existing, reference: pickerReference)
            return existing
        }

        if let exactWindowID,
           let existing = exactIDs[ExactKey(
               application: application,
               exactWindowID: exactWindowID
           )] {
            elementIDs[elementKey] = existing
            records[existing]?.accessibilityHashes.insert(accessibilityHash)
            bindingRevision &+= 1
            records[existing]?.bindingRevision = bindingRevision
            records[existing]?.pickerReference = pickerReference
            return existing
        }

        let reserved = exactWindowID.flatMap {
            visits.removeValue(forKey: ExactKey(application: application, exactWindowID: $0))
        }
        let windowID = reserved ?? nextID(application)
        records[windowID] = WindowIdentityRecord(
            windowID: windowID,
            application: application,
            accessibilityHashes: [accessibilityHash],
            exactWindowID: nil
        )
        elementIDs[elementKey] = windowID
        bind(exactWindowID, to: windowID, reference: pickerReference)
        if reserved != nil { records[windowID]?.promotedAt = bindingRevision }
        return windowID
    }

    func windowID(
        application: ApplicationLaunchInstance,
        accessibilityHash: CFHashCode
    ) -> WindowID? {
        elementIDs[ElementKey(
            application: application,
            accessibilityHash: accessibilityHash
        )]
    }

    /// Match the launch, not just the PID, so a restarted app cannot claim
    /// windows retained from its previous process instance.
    func windowIDs(belongingTo applications: Set<ApplicationLaunchInstance>) -> Set<WindowID> {
        Set(records.values.filter { applications.contains($0.application) }.map(\.windowID))
    }

    func exactWindowID(for windowID: WindowID) -> CGWindowID? {
        records[windowID]?.exactWindowID
    }

    func windowID(forExactWindowID exactWindowID: CGWindowID) -> WindowID? {
        records.values.first { $0.exactWindowID == exactWindowID }?.windowID
    }

    @discardableResult
    mutating func remove(_ windowID: WindowID) -> WindowIdentityRecord? {
        guard let record = records.removeValue(forKey: windowID) else { return nil }
        for hash in record.accessibilityHashes {
            elementIDs.removeValue(forKey: ElementKey(
                application: record.application,
                accessibilityHash: hash
            ))
        }
        if let exactWindowID = record.exactWindowID {
            exactIDs.removeValue(forKey: ExactKey(
                application: record.application,
                exactWindowID: exactWindowID
            ))
        }
        return record
    }

    mutating func remove(processIdentifier: pid_t) -> [WindowIdentityRecord] {
        visits = visits.filter { $0.key.application.processIdentifier != processIdentifier }
        let removed = records.values.filter { $0.application.processIdentifier == processIdentifier }
        for record in removed { remove(record.windowID) }
        return removed
    }

    mutating func removeAll() {
        visits.removeAll()
        records.removeAll()
        elementIDs.removeAll()
        exactIDs.removeAll()
    }

    /// Accessibility can omit another Space's windows even on a successful
    /// read. Require either WindowServer absence or an invalid cached AX element
    /// to confirm closure. An AX read failure alone does not prove destruction.
    mutating func removeClosedWindowsAfterSweep(
        observedApplications: [ApplicationLaunchInstance: Set<CFHashCode>],
        windowServer: WindowServerIndex?,
        accessibilityStatus: (WindowID) -> AXError? = { _ in nil }
    ) -> [WindowIdentityRecord] {
        if let windowServer, !visits.isEmpty {
            visits = visits.filter { key, _ in
                windowServer.containsIdentity(key.exactWindowID, processIdentifier: key.application.processIdentifier)
            }
        }
        let removed = records.values.filter { record in
            guard let hashes = observedApplications[record.application],
                  record.accessibilityHashes.isDisjoint(with: hashes)
            else { return false }
            if let exactID = record.exactWindowID, let windowServer,
               !windowServer.containsIdentity(exactID, processIdentifier: record.application.processIdentifier) {
                return true
            }
            return accessibilityStatus(record.windowID) == .invalidUIElement
        }
        for record in removed { remove(record.windowID) }
        return removed
    }

    private mutating func bind(_ exactWindowID: CGWindowID?, to windowID: WindowID, reference: AXUIElement?) {
        guard let exactWindowID, var record = records[windowID] else { return }
        if record.exactWindowID == exactWindowID, record.pickerReference != nil || reference == nil { return }
        let key = ExactKey(application: record.application, exactWindowID: exactWindowID)
        visits.removeValue(forKey: key)
        guard exactIDs[key] == nil || exactIDs[key] == windowID else {
            // This AX hash now points to another registered window. Never
            // authorize a card using the old number, even if it returns.
            bindingRevision &+= 1
            records[windowID]?.bindingRevision = bindingRevision
            records[windowID]?.pickerReference = nil
            return
        }
        if let previous = record.exactWindowID, previous != exactWindowID {
            exactIDs.removeValue(forKey: ExactKey(
                application: record.application,
                exactWindowID: previous
            ))
        }
        bindingRevision &+= 1
        record.bindingRevision = bindingRevision
        record.exactWindowID = exactWindowID
        record.pickerReference = reference
        records[windowID] = record
        exactIDs[key] = windowID
    }
}

@MainActor
final class ExactWindowIDResolver {
    private typealias Function = @convention(c) (
        AXUIElement,
        UnsafeMutablePointer<CGWindowID>
    ) -> AXError

    private nonisolated static let log = Logger(
        subsystem: "com.lmckarma.BetterTile",
        category: "PrivateAPI"
    )
    private let frameworkHandle: UnsafeMutableRawPointer?
    private let function: Function?
    private var loggedCallFailure = false

    var isAvailable: Bool { function != nil }

    init(disabled: Bool = UserDefaults.standard.bool(forKey: "disablePrivateAPIs")) {
        guard !disabled else {
            frameworkHandle = nil
            function = nil
            Self.log.notice("private window identity disabled by user default")
            return
        }
        // ApplicationServices is already a public dependency. Search its loaded
        // images without adding a private framework or symbol as a launch link.
        let handle = dlopen(nil, RTLD_LAZY | RTLD_LOCAL)
        frameworkHandle = handle
        if let symbol = handle.flatMap({ dlsym($0, "_AXUIElementGetWindow") }) {
            function = unsafeBitCast(symbol, to: Function.self)
            Self.log.notice("private window identity available")
        } else {
            function = nil
            Self.log.notice("private window identity unavailable; using frame correlation")
        }
    }

    func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let function else { return nil }
        var windowID = kCGNullWindowID
        let error = function(element, &windowID)
        guard error == .success, windowID != kCGNullWindowID else {
            if !loggedCallFailure {
                loggedCallFailure = true
                Self.log.notice(
                    "private window identity returned no usable ID; using frame correlation"
                )
            }
            return nil
        }
        return windowID
    }
}

func makeWindowServerIDArray(_ ids: Set<CGWindowID>) -> CFArray {
    // Core Graphics expects raw CGWindowID entries, not CFNumber objects.
    // Nil callbacks keep Core Foundation from retaining those numeric values.
    var values = ids.sorted().map { UnsafeRawPointer(bitPattern: UInt($0)) }
    return values.withUnsafeMutableBufferPointer {
        CFArrayCreate(kCFAllocatorDefault, $0.baseAddress, $0.count, nil)
    }
}

struct WindowServerRecord: Equatable {
    var windowID: CGWindowID
    var processIdentifier: pid_t
    var layer: Int
    var frame: BTRect
    var isOnscreen: Bool
    var alpha: Double?

    var isVisitCandidate: Bool { !isOnscreen && isOrdinaryWindow }

    /// Both visible and remote lists can contain menu bars, shadows and palettes.
    var isOrdinaryWindow: Bool {
        guard let alpha, alpha > 0, alpha <= 1 else { return false }
        return windowID != 0 && processIdentifier > 0 && layer == 0 && Self.hasWindowSize(frame)
            && frame.minX.isFinite && frame.minY.isFinite && frame.maxX.isFinite && frame.maxY.isFinite
    }

    static func hasWindowSize(_ frame: BTRect) -> Bool { frame.size.width >= 80 && frame.size.height >= 48 }

    func destination(in desktop: NativeDesktopObservation, spaces: Set<NativeSpaceID>?,
                     unlocated: () -> Void = {}) -> SavedLayoutDesktop? {
        guard isVisitCandidate else { return nil }
        guard let spaces, spaces.count == 1, let space = spaces.first,
              let display = desktop.knownSpacesByDisplay.first(where: { $0.value.contains(space) })?.key else {
            unlocated()
            return nil
        }
        guard !desktop.currentSpaceByDisplay.values.contains(space),
              !desktop.fullscreenSpaceIDs.contains(space) else { return nil }
        guard let navigation = DesktopNavigation(desktop, display: display), navigation.order.contains(space) else {
            unlocated()
            return nil
        }
        return SavedLayoutDesktop(displayID: display, spaceID: space)
    }
}

/// Windows that an application keeps but that nobody can see or reach. The
/// window server lists them next to the real windows of other desktops.
///
/// - On no desktop: the application never showed the window, or it is a tab
///   behind another tab. Minimized and hidden windows keep their desktop.
/// - Closed: it is off screen while its desktop shows, and its application
///   answers without it, in two sweeps. It keeps that desktop, so it looks open
///   again from any other desktop. Only a visit can tell, and the answer is remembered.
struct UnreachableWindows {
    struct Key: Hashable {
        let application: ApplicationLaunchInstance
        let number: CGWindowID
    }

    /// A known window in one sweep.
    struct Sighting {
        let key: Key
        let isListed: Bool
        let isOffScreen: Bool
        let spaces: Set<NativeSpaceID>
    }

    /// The window numbers to leave out of the last sweep.
    private(set) var numbers = Set<CGWindowID>()
    private(set) var closed: [Key: NativeSpaceID] = [:]
    /// Known windows that looked closed while their desktop showed. This never
    /// leaves a window out. It only says that the desktop needs another look.
    private(set) var suspects: [Key: NativeSpaceID] = [:]
    /// What the last sweep found and nobody confirmed yet.
    private var found: [Key: NativeSpaceID] = [:]
    /// Found and confirmed once. An app can leave out an open window for a
    /// moment, so only the second sweep decides. Any other answer starts again.
    private var once: [Key: NativeSpaceID] = [:]
    var unconfirmed: Set<Key> { Set(found.filter { closed[$0.key] != $0.value }.keys) }

    /// Old evidence must not survive a sweep that cannot read the desktops.
    mutating func beginSweep() { found.removeAll(keepingCapacity: true) }

    /// All desktops, for the picker and Desktop Workspaces.
    ///
    /// - Parameters:
    ///   - covers: Whether this sweep reads the application. What is known about the others stays.
    ///   - launch: The running application of a row, or nil when it is hidden or not covered.
    ///   - lists: Whether the application reports this window.
    ///   - answers: Whether the application reported all of its windows with their numbers.
    ///   - desktops: Empty for no desktop. Nil for unknown, which never leaves a window out.
    mutating func update(rows: [WindowServerRecord], showing: Set<NativeSpaceID>,
                         covers: (ApplicationLaunchInstance) -> Bool = { _ in true },
                         launch: (WindowServerRecord) -> ApplicationLaunchInstance?,
                         lists: (Key) -> Bool, answers: (ApplicationLaunchInstance) -> Bool,
                         desktops: (Key) -> Set<NativeSpaceID>?) {
        numbers.removeAll(keepingCapacity: true)
        // A covered key without a row was destroyed or is on screen now.
        var kept = closed.filter { !covers($0.key.application) }
        var stillOnce = once.filter { !covers($0.key.application) }
        defer { once = stillOnce }
        for row in rows {
            guard let application = launch(row) else { continue }
            let key = Key(application: application, number: row.windowID)
            guard !lists(key), let spaces = desktops(key) else { continue }
            guard let space = spaces.first else { numbers.insert(row.windowID); continue }
            guard spaces.count == 1 else { continue }
            if once[key] == space, !showing.contains(space) || answers(application) { stillOnce[key] = space }
            if showing.contains(space) {
                if answers(application) { found[key] = space }
            } else if closed[key] == space {
                kept[key] = space
                numbers.insert(row.windowID)
            }
        }
        closed = kept.merging(found.filter { closed[$0.key] == $0.value }) { $1 }
        numbers.formUnion(closed.keys.map(\.number))
    }

    /// Every sweep sees the known windows of the desktops that show.
    mutating func see(_ sightings: [Sighting], showing: Set<NativeSpaceID>) {
        for window in sightings {
            guard !window.isListed, window.spaces.count == 1, let space = window.spaces.first else {
                suspects[window.key] = nil
                once[window.key] = nil
                continue
            }
            if showing.contains(space) {
                suspects[window.key] = window.isOffScreen ? space : nil
                found[window.key] = suspects[window.key]
            } else if suspects[window.key] != space {
                suspects[window.key] = nil
            }
            if once[window.key] != suspects[window.key] { once[window.key] = nil }
        }
    }

    /// Call only after the desktops have settled. During a desktop change, an
    /// open window can be off screen for a moment, and one sweep can mix two
    /// desktops. `stillHolds` reads each new window once more.
    mutating func confirmClosed(_ stillHolds: (Key, NativeSpaceID) -> Bool) {
        for key in unconfirmed {
            guard let space = found[key], stillHolds(key, space) else { once[key] = nil; continue }
            guard once[key] == space else { once[key] = space; continue }
            once[key] = nil
            closed[key] = space
            numbers.insert(key.number)
        }
        found.removeAll(keepingCapacity: true)
    }

    func hasClosedWindow(of application: ApplicationLaunchInstance) -> Bool {
        closed.keys.contains { $0.application == application }
    }

    func needsLook(_ number: CGWindowID, of application: ApplicationLaunchInstance) -> Bool {
        let key = Key(application: application, number: number)
        return closed[key] != nil || suspects[key] != nil
    }

    /// The user opened the window again, so its desktop no longer matters.
    mutating func reopened(_ number: CGWindowID, of application: ApplicationLaunchInstance) {
        let key = Key(application: application, number: number)
        closed[key] = nil
        found[key] = nil
        once[key] = nil
        suspects[key] = nil
        numbers.remove(number)
    }

    mutating func forget(where isGone: (Key) -> Bool) { suspects = suspects.filter { !isGone($0.key) } }

    mutating func removeAll() { self = .init() }
}

/// One command can see a closed window before the usual two window sweeps.
/// A missing window still means a possible switch until its owner omits it
/// twice on the same desktop. These reads never mark a window as closed.
@MainActor public final class DesktopDepartureCheck {
    private struct Pending {
        let space: NativeSpaceID
        let windows: Set<WindowID>
        let since: BetterTileClock.Instant
        var checked: BetterTileClock.Instant?
        var confirmed = false
    }
    private var pending: [DisplayID: Pending] = [:]
    private let clock: BetterTileClock
    private let limit: Duration

    public init(clock: BetterTileClock, limit: Duration) {
        self.clock = clock
        self.limit = limit
    }

    func reset() { pending.removeAll() }

    func recheck(_ motion: [DisplayID: NativeDesktopMotion], on desktop: NativeDesktopObservation,
                 missing: (WindowID) -> Bool, omitted: (Set<WindowID>) -> Bool) -> Set<WindowID> {
        let now = clock.now
        var next: [DisplayID: Pending] = [:], ignored = Set<WindowID>()
        for (display, state) in motion where state == .unclear {
            guard let space = desktop.currentSpace(on: display) else { continue }
            let windows = desktop.exclusiveWindowIDs(on: display).filter(missing)
            guard !windows.isEmpty else { continue }
            guard var prior = pending[display], prior.space == space, prior.windows == windows else {
                next[display] = Pending(space: space, windows: windows, since: now)
                continue
            }
            // Allow the ordinary switch to finish without making any Accessibility calls.
            // At the end of the wait, check again even if the first answer was positive.
            if prior.confirmed {
                // Another display can keep the command waiting. The same windows
                // on this desktop need no more reads from their owners.
                ignored.formUnion(windows)
            } else if let checked = prior.checked {
                if now - prior.since >= limit, now - checked >= .milliseconds(200) {
                    guard omitted(windows) else { continue }
                    prior.confirmed = true
                    ignored.formUnion(windows)
                }
            } else if now - prior.since >= limit - .milliseconds(500) {
                guard omitted(windows) else { continue }
                prior.checked = clock.now
            }
            next[display] = prior
        }
        pending = next
        return ignored
    }
}

struct WindowServerIndex {
    // Only an offscreen normal-layer window can confirm a picker target on another Space.
    private enum Visibility { case onScreen, offScreen, otherLayer }
    private var recordsByID: [CGWindowID: (processIdentifier: pid_t, visibility: Visibility)] = [:]
    private var framesByPID: [pid_t: [BTRect]] = [:]
    private var visibleWindows: [CGWindowID: WindowServerRecord] = [:]
    private(set) var visitCandidates: [WindowServerRecord] = []
    private var duplicates = Set<CGWindowID>()
    private(set) var ambiguousProcesses = Set<pid_t>()

    private let hasAllRows: Bool
    /// For `onlyOnScreen`, from a picker read: processes that show a window, and processes with an off-screen row
    /// that can be one. A menu bar strip is too small. A row without a usable size can be anything.
    private var showingProcesses = Set<pid_t>(), offScreenProcesses = Set<pid_t>()

    init(records: [WindowServerRecord], collectVisits: Bool = false, sourceCount: Int? = nil) {
        hasAllRows = collectVisits && sourceCount == records.count
        for record in records {
            let visibility: Visibility = if record.layer != 0 {
                .otherLayer
            } else {
                record.isOnscreen ? .onScreen : .offScreen
            }
            if collectVisits && record.layer == 0 {
                let frame = record.frame
                let isValid = [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
                    && frame.size.width >= 0 && frame.size.height >= 0
                let hasWindowSize = WindowServerRecord.hasWindowSize(frame)
                if record.isOnscreen {
                    if isValid && hasWindowSize { showingProcesses.insert(record.processIdentifier) }
                } else if !isValid || hasWindowSize {
                    offScreenProcesses.insert(record.processIdentifier)
                }
            }
            // Exact lookups use the first record for a window number. Frame
            // matching still considers every visible normal-layer record.
            if recordsByID[record.windowID] == nil {
                recordsByID[record.windowID] = (record.processIdentifier, visibility)
                // Only a full picker read supplies alpha for onscreen windows.
                if record.isOnscreen {
                    if record.isOrdinaryWindow { visibleWindows[record.windowID] = record }
                } else if collectVisits && record.isVisitCandidate {
                    visitCandidates.append(record)
                }
            } else if collectVisits {
                duplicates.insert(record.windowID)
            }
            if visibility == .onScreen {
                framesByPID[record.processIdentifier, default: []].append(record.frame)
            }
        }
        if !duplicates.isEmpty {
            // Discarding a repeated number must not make its owner appear
            // to have a complete list. Either record can be the ordinary one.
            for row in records where duplicates.contains(row.windowID) && row.isOrdinaryWindow {
                ambiguousProcesses.insert(row.processIdentifier)
            }
            visitCandidates.removeAll { duplicates.contains($0.windowID) }
        }
    }

    var isEmpty: Bool { framesByPID.isEmpty }

    /// Only a complete window list can limit a failed read to the desktops that show.
    /// Count every off-screen normal-layer row of window size, even when a missing alpha prevents a picker visit.
    /// Several processes can belong to the same app.
    func onlyOnScreen(in bundles: [pid_t: String]) -> Set<String> {
        guard hasAllRows, duplicates.isEmpty, !bundles.isEmpty else { return [] }
        let showing = Set(showingProcesses.compactMap { bundles[$0] }.filter { !$0.isEmpty })
        return showing.subtracting(offScreenProcesses.compactMap { bundles[$0] })
    }

    /// An app can fail its first AXWindows read before it has an opaque
    /// window identity. A visible layer-zero window still counts as evidence.
    func hasOnScreenWindow(of pid: pid_t) -> Bool {
        framesByPID[pid]?.isEmpty == false
    }

    /// If AX cannot identify a failed read, an ordinary visible window of
    /// that launch is enough to prevent treating the inventory as complete.
    func needsVisibleRead(_ number: CGWindowID?, processIdentifier: pid_t) -> Bool {
        guard let number, containsIdentity(number, processIdentifier: processIdentifier) else {
            return hasOnScreenWindow(of: processIdentifier)
        }
        return isOnScreen(number, processIdentifier: processIdentifier)
    }

    /// Filtering an unverified window out of the picker cannot prove its
    /// process has only one destination. Compare numbers with their owner,
    /// including all visit-only rows, without making another server request.
    static func omittedPickerProcesses(_ candidates: [WindowServerRecord], windows: [WindowSnapshot],
                                       number: (WindowID) -> CGWindowID?) -> Set<pid_t> {
        guard !candidates.isEmpty else { return [] }
        var owners = [CGWindowID: pid_t]()
        for window in windows {
            if let id = number(window.id) { owners[id] = window.processIdentifier }
        }
        var omitted = Set<pid_t>()
        for row in candidates where owners[row.windowID] != row.processIdentifier {
            omitted.insert(row.processIdentifier)
        }
        return omitted
    }

    func unreportedVisibleApplications(_ snapshots: [WindowSnapshot], number: (WindowID) -> CGWindowID?) -> Set<pid_t> {
        guard !visibleWindows.isEmpty else { return [] }
        var pending = visibleWindows
        var frames: [pid_t: [BTRect]] = [:]
        var seen = Set<WindowID>()
        for window in snapshots where !window.isMinimized && !window.isHidden {
            guard seen.insert(window.id).inserted else { continue }
            let pid = window.processIdentifier
            if let id = number(window.id) {
                if pending[id]?.processIdentifier == pid { pending[id] = nil }
            } else {
                frames[pid, default: []].append(window.frame)
            }
        }
        guard !pending.isEmpty else { return [] }
        let remaining = Dictionary(grouping: pending.values, by: \.processIdentifier)
        return Set(remaining.compactMap { pid, rows in
            Self.covers(rows, with: frames[pid] ?? []) ? nil : pid
        })
    }

    /// Match unnumbered AX windows once each. If two rows overlap, move
    /// an earlier match to another frame before declaring the list incomplete.
    private static func covers(_ rows: [WindowServerRecord], with frames: [BTRect]) -> Bool {
        guard rows.count <= frames.count else { return false }
        var assigned = [Int?](repeating: nil, count: frames.count)
        func match(_ row: Int, visited: inout Set<Int>) -> Bool {
            for index in frames.indices where !visited.contains(index) {
                guard OnscreenWindowMatcher.matches(accessibilityFrame: frames[index],
                                                    windowServerFrame: rows[row].frame) else { continue }
                visited.insert(index)
                if let previous = assigned[index], !match(previous, visited: &visited) { continue }
                assigned[index] = row
                return true
            }
            return false
        }
        for row in rows.indices {
            var visited = Set<Int>()
            guard match(row, visited: &visited) else { return false }
        }
        return true
    }

    /// A process activation can expose any of its windows. Reject a
    /// newly surfaced sibling or a change to a reviewed number or owner.
    func confirmsActivation(of pid: pid_t, onScreen: Set<CGWindowID>, offScreen: Set<CGWindowID>,
                            unreachable: Set<CGWindowID> = []) -> Bool {
        guard !ambiguousProcesses.contains(pid), !offScreen.isEmpty, onScreen.isDisjoint(with: offScreen),
              duplicates.isDisjoint(with: onScreen), duplicates.isDisjoint(with: offScreen),
              onScreen.allSatisfy({ isOnScreen($0, processIdentifier: pid) }),
              offScreen.allSatisfy({ isOffscreenWindow($0, processIdentifier: pid) }) else { return false }
        return visibleWindows.values.allSatisfy { $0.processIdentifier != pid || onScreen.contains($0.windowID) }
            && visitCandidates.allSatisfy {
                $0.processIdentifier != pid || offScreen.contains($0.windowID) || unreachable.contains($0.windowID)
            }
    }

    func containsIdentity(_ windowID: CGWindowID, processIdentifier: pid_t) -> Bool {
        recordsByID[windowID]?.processIdentifier == processIdentifier
    }

    func isOffscreenWindow(_ id: CGWindowID, processIdentifier: pid_t) -> Bool {
        guard let record = recordsByID[id] else { return false }
        return record.processIdentifier == processIdentifier && record.visibility == .offScreen
    }

    /// Any window of the process, on screen or not, at any layer.
    func containsAnyWindow(of processIdentifier: pid_t) -> Bool {
        recordsByID.values.contains { $0.processIdentifier == processIdentifier }
    }

    /// True when the window server shows this window on screen at the normal
    /// window layer. A window on another desktop, a minimized window, a hidden
    /// application's window, and a closed window kept alive off screen are not.
    func isOnScreen(_ windowID: CGWindowID, processIdentifier: pid_t) -> Bool {
        guard let record = recordsByID[windowID] else { return false }
        return record.processIdentifier == processIdentifier && record.visibility == .onScreen
    }

    func contains(_ snapshot: WindowSnapshot, exactWindowID: CGWindowID?) -> Bool {
        if let exactWindowID {
            return isOnScreen(exactWindowID, processIdentifier: snapshot.processIdentifier)
        }
        return framesByPID[pid_t(snapshot.processIdentifier), default: []].contains {
            OnscreenWindowMatcher.matches(
                accessibilityFrame: snapshot.frame,
                windowServerFrame: $0
            )
        }
    }
}

/// A complete sweep reads the window-server list before it reads applications
/// through Accessibility. An application that shows a window during the sweep,
/// as a just-launched application does, can list that window through
/// Accessibility while the earlier list still has it off screen or not at all.
/// The sweep checks such windows once more after the Accessibility reads, with
/// one targeted read of their exact identities. Only windows that the sweep
/// sees for the first time qualify, so a window that stays off screen (on
/// another Space, or a background tab) costs one extra check in its life, not
/// one in every sweep. A window without an exact identity cannot be a
/// candidate: the frame filter of the next complete sweep decides it.
enum LateOnScreenRecheck {
    struct Candidate: Equatable {
        var snapshot: WindowSnapshot
        var exactWindowID: CGWindowID
    }

    /// The candidates whose exact identity the targeted read shows on screen at
    /// the normal layer, for their own process. `read` runs at most once, and
    /// not at all without candidates.
    static func admitted(_ candidates: [Candidate], read: (Set<CGWindowID>) -> WindowServerIndex?) -> Set<WindowID> {
        guard !candidates.isEmpty, let index = read(Set(candidates.map(\.exactWindowID))) else { return [] }
        return Set(candidates.filter {
            index.isOnScreen($0.exactWindowID, processIdentifier: $0.snapshot.processIdentifier)
        }.map(\.snapshot.id))
    }
}

/// Which windows of one launched application are shown now, from its own
/// Accessibility snapshots and one targeted window-server read of their exact
/// identities. A window above the normal layer is shown as floating, like the
/// complete inventory classifies it. A window without an exact identity is
/// never shown by this read; an ordinary one is reported so that discovery
/// hands it to a complete inventory, whose frame filter decides it. A floating verdict this early is provisional: the window can still be
/// building its subrole and buttons, so its cached popup verdict is cleared,
/// as a created window's read does.
enum LaunchedWindowVisibility {
    struct Result: Equatable {
        var shown: [WindowSnapshot]
        var provisionalFloatingIDs: Set<WindowID>
        /// An ordinary-looking window that this read cannot identify by exact identity.
        var hasUnidentifiedWindow = false
    }

    static func classify(_ snapshots: [WindowSnapshot], processIdentifier pid: pid_t, exactIDs: [WindowID: CGWindowID],
                         read: (Set<CGWindowID>) -> [WindowServerRecord]?) -> Result {
        var shown: [WindowSnapshot] = []
        let exact = snapshots.filter { exactIDs[$0.id] != nil }
        if !exact.isEmpty, let records = read(Set(exact.compactMap { exactIDs[$0.id] })) {
            let index = WindowServerIndex(records: records)
            for snapshot in exact {
                guard let exactID = exactIDs[snapshot.id] else { continue }
                if let record = records.first(where: { $0.windowID == exactID }),
                   record.processIdentifier == pid, record.layer != 0, record.isOnscreen {
                    var floating = snapshot
                    floating.isFloating = true
                    shown.append(floating)
                } else if index.contains(snapshot, exactWindowID: exactID) {
                    shown.append(snapshot)
                }
            }
        }
        return Result(shown: shown, provisionalFloatingIDs: Set(snapshots.filter(\.isFloating).map(\.id)),
                      hasUnidentifiedWindow: snapshots.contains { exactIDs[$0.id] == nil && $0.isEligible && !$0.isFloating })
    }
}

/// The application-level notifications that every observer registers. A
/// registration can fail while an application is still starting; discovery
/// reads register the missing ones again.
enum ApplicationObservationRepair {
    static let applicationNotifications = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification]

    static func missing(registered: Set<String>) -> [String] {
        applicationNotifications.filter { !registered.contains($0) }
    }
}

/// Closure evidence for the known windows of applications that a sweep did not
/// read, because they were held or kept. Accessibility gives no evidence for
/// them, so only the full WindowServer list, which includes other Spaces and
/// minimized windows, can prove a closure:
/// - a window with an exact identity closes when the list omits that identity;
/// - a window without one closes only when the list has no window of its
///   application at all.
/// Two consecutive complete lists must agree. A missing list, or one with no
/// on-screen window, is not evidence and starts the count again.
struct UnreadWindowClosureEvidence {
    struct Candidate: Equatable {
        var windowID: WindowID
        var processIdentifier: pid_t
        var exactWindowID: CGWindowID?
    }

    private var absentOnce: Set<WindowID> = []

    /// Returns the candidates that this list and the previous one both omitted.
    mutating func confirmClosed(_ candidates: [Candidate], windowServer: WindowServerIndex?) -> Set<WindowID> {
        guard let windowServer, !windowServer.isEmpty else {
            absentOnce.removeAll()
            return []
        }
        let absent = Set(candidates.filter { candidate in
            if let exactWindowID = candidate.exactWindowID {
                return !windowServer.containsIdentity(exactWindowID, processIdentifier: candidate.processIdentifier)
            }
            return !windowServer.containsAnyWindow(of: candidate.processIdentifier)
        }.map(\.windowID))
        let confirmed = absent.intersection(absentOnce)
        absentOnce = absent.subtracting(confirmed)
        return confirmed
    }

    mutating func reset() { absentOnce.removeAll() }
}

/// Decides whether every cached peer is still on screen before a targeted read adds a window.
enum CachedPeerVisibility {
    /// - Parameter windowServer: Reads the WindowServer records for the exact window IDs; not called without peers.
    static func allOnScreen(
        peers: [WindowSnapshot],
        exactWindowIDs: [WindowID: CGWindowID],
        windowServer: (Set<CGWindowID>) -> WindowServerIndex?
    ) -> Bool {
        guard !peers.isEmpty else { return true }
        guard exactWindowIDs.count == peers.count,
              let index = windowServer(Set(exactWindowIDs.values))
        else { return false }
        return peers.allSatisfy { index.contains($0, exactWindowID: exactWindowIDs[$0.id]) }
    }
}

struct WindowSnapshotCache {
    private(set) var snapshots: [WindowSnapshot]?

    /// A sweep already sorts by ID and Space classification preserves order.
    /// Share that array unless aliases produced duplicate IDs or the input is unordered.
    mutating func recordFullSweep(_ windows: [WindowSnapshot]) {
        snapshots = Self.ordered(windows)
    }

    mutating func merge(
        _ refreshed: [WindowSnapshot],
        expectedWindowIDs: Set<WindowID>
    ) -> [WindowSnapshot]? {
        let updates = Self.ordered(refreshed)
        guard var current = snapshots, updates.count == expectedWindowIDs.count,
              updates.allSatisfy({ expectedWindowIDs.contains($0.id) }) else {
            invalidate()
            return nil
        }
        // Both lists are ordered. Visit each cached entry at most once,
        // and sort again only when the refresh introduced a new window.
        let end = current.endIndex
        var index = current.startIndex
        for window in updates {
            while index < end, current[index].id < window.id { index += 1 }
            if index < end, current[index].id == window.id {
                current[index] = window
                index += 1
            } else {
                current.append(window)
            }
        }
        if current.endIndex != end { current.sort { $0.id < $1.id } }
        snapshots = current
        return current
    }

    private static func ordered(_ windows: [WindowSnapshot]) -> [WindowSnapshot] {
        for index in windows.indices.dropFirst() where windows[index - 1].id >= windows[index].id {
            let unique = windows.reduce(into: [WindowID: WindowSnapshot]()) { $0[$1.id] = $1 }
            return unique.values.sorted { $0.id < $1.id }
        }
        return windows
    }

    mutating func invalidate() {
        snapshots = nil
    }
}

enum MinimumSizeHintValidator {
    static func merged(
        defaultSize: BTSize,
        hints: [BTSize],
        displaySize: BTSize
    ) -> BTSize {
        hints.reduce(defaultSize) { result, hint in
            guard hint.width.isFinite, hint.height.isFinite,
                  hint.width > 0, hint.height > 0,
                  hint.width <= displaySize.width,
                  hint.height <= displaySize.height
            else { return result }
            return BTSize(
                width: max(result.width, hint.width),
                height: max(result.height, hint.height)
            )
        }
    }
}

enum WindowFloatingClassifier {
    private static let floatingSubroles: Set<String> = [
        kAXDialogSubrole,
        kAXSystemDialogSubrole,
        kAXFloatingWindowSubrole,
        kAXSystemFloatingWindowSubrole,
    ]

    static func isFloating(subrole: String?) -> Bool {
        subrole.map(floatingSubroles.contains) ?? false
    }

    /// A window with a subrole that is neither standard, dialog, nor
    /// floating, such as a browser bubble's AXUnknown, closes when it loses
    /// focus. An unreadable subrole proves nothing.
    static func isTransientPopup(subrole: String?) -> Bool {
        guard let subrole else { return false }
        return subrole != kAXStandardWindowSubrole && !floatingSubroles.contains(subrole)
    }
}

/// Scalar ownership captured on the observer's main run loop before delivery.
struct CapturedWindowObservation {
    var event: WindowSystemEvent
    var application: ApplicationLaunchInstance
    var observerToken: UInt64
}

struct WindowObservationLifetime {
    private struct Installation {
        var application: ApplicationLaunchInstance
        var token: UInt64
    }
    private var installations: [pid_t: Installation] = [:]
    private var nextToken: UInt64 = 0

    mutating func install(_ application: ApplicationLaunchInstance) {
        nextToken &+= 1
        installations[application.processIdentifier] = Installation(application: application, token: nextToken)
    }

    mutating func remove(processIdentifier: pid_t) {
        installations.removeValue(forKey: processIdentifier)
    }

    mutating func removeAll() { installations.removeAll() }

    func capture(
        kind: WindowSystemEvent.Kind,
        application: ApplicationLaunchInstance,
        accessibilityHash: CFHashCode,
        identities: WindowIdentityRegistry
    ) -> CapturedWindowObservation? {
        guard let installation = installations[application.processIdentifier],
              installation.application == application else { return nil }
        let windowID = kind == .focused ? nil : identities.windowID(
            application: application, accessibilityHash: accessibilityHash)
        // An unknown frame event cannot be delivered later either. Keep all
        // known windows, including Manual and floating windows outside a layout.
        if (kind == .moved || kind == .resized), windowID == nil { return nil }
        return CapturedWindowObservation(
            event: WindowSystemEvent(kind: kind, windowID: windowID,
                                     processIdentifier: application.processIdentifier),
            application: application, observerToken: installation.token)
    }

    func event(for captured: CapturedWindowObservation, identities: WindowIdentityRegistry) -> WindowSystemEvent? {
        guard let installation = installations[captured.application.processIdentifier],
              installation.application == captured.application,
              installation.token == captured.observerToken else { return nil }
        let event = captured.event
        if let windowID = event.windowID {
            guard identities.records[windowID]?.application == captured.application else { return nil }
        } else if event.kind != .created && event.kind != .destroyed && event.kind != .focused {
            return nil
        }
        return event
    }
}
