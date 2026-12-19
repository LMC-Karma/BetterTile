import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@Test(.macOSTestApplication) func seamStackParserReadsOnlyGeometryAndExactIdentity() throws {
    var identities = WindowIdentityRegistry()
    let id = identities.resolve(application: ApplicationLaunchInstance(processIdentifier: 42, generation: 1),
                                accessibilityHash: 5, exactWindowID: 123)
    let record: [CFString: Any] = [
        kCGWindowNumber: 123, kCGWindowOwnerPID: 42, kCGWindowLayer: 3,
        kCGWindowAlpha: 0.5, kCGWindowBounds: ["X": -500.0, "Y": 20.0, "Width": 200.0, "Height": 100.0],
        kCGWindowName: "This field must never be read",
    ]
    var keys = [CFString]()
    var present = [CGWindowID]()
    var searches = [CGWindowID]()
    func parse(_ fields: [CFString: Any], labeled: Bool = true) -> SeamStackEntry? {
        SeamStackRecord.parse(value: { key in
            keys.append(key)
            return fields[key]
        }, shouldLabel: { number in
            present.append(number)
            return labeled
        }) { number in
            searches.append(number)
            return number == 123 ? identities.records[id] : nil
        }
    }
    let entry = try #require(parse(record))
    #expect(keys.count == 5)
    #expect(Set(keys) == [kCGWindowNumber, kCGWindowOwnerPID, kCGWindowLayer, kCGWindowAlpha, kCGWindowBounds])

    #expect(parse([kCGWindowNumber: 456]) == nil)
    #expect(parse(record, labeled: false)?.windowID == nil)
    #expect(present == [123, 456, 123])
    #expect(searches == [123])
    #expect(SeamStackRecord.parseStack([record as NSDictionary], identities: identities, labeling: [id]) == [entry])
    #expect(entry == SeamStackEntry(windowID: id, processIdentifier: 42, layer: 3, alpha: 0.5,
                                    frame: BTRect(x: -500, y: 20, width: 200, height: 100)))
    var mismatch = record
    mismatch[kCGWindowOwnerPID] = 43
    #expect(parse(mismatch)?.windowID == nil)
    #expect(parse(record, labeled: false)?.windowID == nil)
    mismatch = record
    mismatch[kCGWindowAlpha] = nil
    #expect(parse(mismatch)?.alpha == 1)
    mismatch[kCGWindowBounds] = ["X": Double.nan, "Y": 0.0, "Width": 20.0, "Height": 20.0]
    #expect(parse(mismatch) == nil)
}

@Test func seamStackKeepsForeignCoversAndChecksEveryPresentMember() throws {
    var identities = WindowIdentityRegistry()
    let launch = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let listed = identities.resolve(application: launch, accessibilityHash: 1, exactWindowID: 101)
    let absent = identities.resolve(application: launch, accessibilityHash: 2, exactWindowID: 102)
    let cover = identities.resolve(application: launch, accessibilityHash: 3, exactWindowID: 103)
    let unresolved = identities.resolve(application: launch, accessibilityHash: 4, exactWindowID: nil)
    func row(_ number: Int, _ pid: Int = 42) -> NSDictionary {
        [kCGWindowNumber: number, kCGWindowOwnerPID: pid, kCGWindowLayer: 0,
         kCGWindowBounds: ["X": number, "Y": -2, "Width": 300, "Height": 250]]
    }
    let rows = [row(103), row(101), row(201, 75)]
    let managed: Set<WindowID> = [listed, absent]
    let stack = try #require(SeamStackRecord.parseStack(rows, identities: identities, labeling: managed))
    #expect(stack.map(\.windowID) == [nil, listed, nil])
    #expect(stack.map(\.frame.minX) == [103, 101, 201])
    let allForeign = try #require(SeamStackRecord.parseStack(rows, identities: identities, labeling: []))
    #expect(allForeign.count == rows.count)
    #expect(allForeign.allSatisfy { $0.windowID == nil })
    // Label membership can change on a later request for the same stack.
    let changed = try #require(SeamStackRecord.parseStack(rows, identities: identities, labeling: [cover]))
    #expect(changed.map(\.windowID) == [cover, nil, nil])
    #expect(SeamStackRecord.parseStack([], identities: identities, labeling: managed) == [])
    #expect(SeamStackRecord.parseStack([], identities: identities, labeling: [unresolved]) == nil)
    #expect(SeamStackRecord.parseStack(rows + [row(102, 88)], identities: identities, labeling: managed) == nil)
    let broken: NSDictionary = [kCGWindowNumber: 102, kCGWindowOwnerPID: 42]
    #expect(SeamStackRecord.parseStack(rows + [broken], identities: identities, labeling: managed) == nil)
    let recovered = try #require(SeamStackRecord.parseStack(
        rows + [broken, row(102)], identities: identities, labeling: managed))
    #expect(recovered.compactMap(\.windowID) == [listed, absent])
}

@Test func seamStackUsesTheRegistryMatchWhenLaunchesShareAWindowNumber() throws {
    var identities = WindowIdentityRegistry()
    let ids = [42, 43].map { pid in
        identities.resolve(application: ApplicationLaunchInstance(processIdentifier: Int32(pid), generation: 1),
                           accessibilityHash: 1, exactWindowID: 101)
    }
    // Registry order is unspecified. A second launch must not claim the
    // number just because its window is the only one in the layout.
    let first = try #require(identities.windowID(forExactWindowID: 101))
    let other = try #require(ids.first { $0 != first })
    func row(_ id: WindowID) throws -> NSDictionary {
        let owner = try #require(identities.records[id]?.application.processIdentifier)
        return [kCGWindowNumber: 101, kCGWindowOwnerPID: owner, kCGWindowLayer: 1,
                kCGWindowBounds: ["X": -200, "Y": 100, "Width": 200, "Height": 300]]
    }
    let a = try row(first)
    let b = try row(other)
    let stack = try #require(SeamStackRecord.parseStack([a], identities: identities, labeling: [first]))
    #expect(stack.first?.windowID == first)
    #expect(SeamStackRecord.parseStack([b], identities: identities, labeling: [other]) == nil)
    #expect(SeamStackRecord.parseStack([a], identities: identities, labeling: Set(ids)) == nil)
    #expect(SeamStackRecord.parseStack([], identities: identities, labeling: Set(ids)) == [])
    identities.remove(first)
    let remaining = try #require(SeamStackRecord.parseStack([b], identities: identities, labeling: [other]))
    #expect(remaining.first?.windowID == other)
}

@Test(.macOSTestApplication, arguments: [false, true], [false, true]) @MainActor
func seamUnavailableExactIdentitiesRetainLegacyHoverCoverage(partialIdentity: Bool, covered: Bool) throws {
    _ = NSApplication.shared
    var identities = WindowIdentityRegistry()
    let owner = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let left = identities.resolve(application: owner, accessibilityHash: 1,
                                  exactWindowID: partialIdentity ? 101 : nil)
    let right = identities.resolve(application: owner, accessibilityHash: 2, exactWindowID: nil)
    let managed: Set<WindowID> = [left, right]
    var records: [NSDictionary] = [
        [kCGWindowNumber: 101, kCGWindowOwnerPID: 42, kCGWindowLayer: 0,
         kCGWindowBounds: ["X": -20000.0, "Y": -20000.0, "Width": 500.0, "Height": 800.0]],
        [kCGWindowNumber: 102, kCGWindowOwnerPID: 42, kCGWindowLayer: 0,
         kCGWindowBounds: ["X": -19500.0, "Y": -20000.0, "Width": 500.0, "Height": 800.0]],
    ]
    if covered {
        records.insert([kCGWindowNumber: 103, kCGWindowOwnerPID: 7, kCGWindowLayer: 0,
                        kCGWindowBounds: ["X": -19600.0, "Y": -19700.0, "Width": 200.0, "Height": 200.0]], at: 0)
    }
    let stack = SeamStackRecord.parseStack(records, identities: identities, labeling: managed)
    #expect(stack == nil)
    let controller = DividerOverlayController(
        coordinator: WindowCoordinator(system: FakeWindowSystem()), configuration: BetterTileConfiguration()
    )
    defer { controller.hideAndCancel() }
    controller.stackProvider = { _ in stack }
    let boundary = BoundaryDescriptor(
        id: "identity-fallback", displayID: DisplayID(rawValue: "main"), axis: .vertical,
        coordinate: -19500, spanStart: -20000, spanEnd: -19200,
        beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let cover = BTRect(x: -19600, y: -19700, width: 200, height: 200)
    controller.refresh(boundaries: [boundary], obscuringFrames: covered ? [cover] : [],
                       managedWindowIDs: [boundary.displayID: managed])
    let screen = try #require(NSScreen.screens.first)
    controller.updateHover(at: CGPoint(x: -19500, y: screen.frame.maxY + 19600))
    #expect((controller.visibleHandleView?.window?.isVisible == true) == !covered)
}

@Test(.macOSTestApplication) func seamIncompleteStackUsesFallbackInsteadOfUnlabelledLayoutWindows() throws {
    var identities = WindowIdentityRegistry()
    let owner = ApplicationLaunchInstance(processIdentifier: 42, generation: 1)
    let first = identities.resolve(application: owner, accessibilityHash: 1, exactWindowID: 101)
    let second = identities.resolve(application: owner, accessibilityHash: 2, exactWindowID: 102)
    let managed: Set<WindowID> = [first, second]
    let record: [CFString: Any] = [
        kCGWindowNumber: 101, kCGWindowOwnerPID: 42, kCGWindowLayer: 0,
        kCGWindowBounds: ["X": 0.0, "Y": 0.0, "Width": 500.0, "Height": 800.0],
    ]
    var other = record
    other[kCGWindowNumber] = 102
    let stack = try #require(SeamStackRecord.parseStack([record as NSDictionary, other as NSDictionary], identities: identities, labeling: managed))
    #expect(Set(stack.compactMap(\.windowID)) == managed)
    // An inactive or recently closed tab with a retained exact identity may
    // be absent from the on-screen list. It cannot cover the current seam.
    let visibleOnly = try #require(SeamStackRecord.parseStack([record as NSDictionary], identities: identities, labeling: managed))
    #expect(visibleOnly.compactMap(\.windowID) == [first])
    other[kCGWindowOwnerPID] = 99
    #expect(SeamStackRecord.parseStack([record as NSDictionary, other as NSDictionary], identities: identities, labeling: managed) == nil)
    other[kCGWindowOwnerPID] = 42
    other[kCGWindowBounds] = nil
    #expect(SeamStackRecord.parseStack([record as NSDictionary, other as NSDictionary], identities: identities, labeling: managed) == nil)
    // A stale session ID falls back until the next boundary refresh removes it.
    identities.remove(second)
    #expect(SeamStackRecord.parseStack([record as NSDictionary], identities: identities, labeling: managed) == nil)
    #expect(SeamStackRecord.parseStack([record as NSDictionary], identities: identities, labeling: [first]) != nil)
}

@Test func windowServerRecordsKeepOrderGeometryAndVisibilityDefaults() {
    let bounds: NSDictionary = ["X": -800.5, "Y": 32, "Width": 300, "Height": 240.25]
    let first: NSDictionary = [
        kCGWindowNumber: 12, kCGWindowOwnerPID: 42, kCGWindowLayer: 0, kCGWindowBounds: bounds
    ]
    let second: NSDictionary = [
        kCGWindowNumber: 7, kCGWindowOwnerPID: 44, kCGWindowLayer: 3, kCGWindowBounds: bounds,
        kCGWindowIsOnscreen: false
    ]
    let third: NSDictionary = [
        kCGWindowNumber: 11, kCGWindowOwnerPID: 46, kCGWindowLayer: 0, kCGWindowBounds: bounds,
        kCGWindowIsOnscreen: true
    ]
    let malformed: NSDictionary = [
        kCGWindowNumber: 8, kCGWindowOwnerPID: 42, kCGWindowLayer: 0, kCGWindowBounds: ["X": 0]
    ]
    let frame = BTRect(x: -800.5, y: 32, width: 300, height: 240.25)
    for fallback in [true, false] {
        let records = AccessibilityWindowSystem.windowServerRecords(
            from: [first, malformed, second, third], defaultOnscreen: fallback)
        #expect(records == [
            WindowServerRecord(windowID: 12, processIdentifier: 42, layer: 0, frame: frame, isOnscreen: fallback),
            WindowServerRecord(windowID: 7, processIdentifier: 44, layer: 3, frame: frame, isOnscreen: false),
            WindowServerRecord(windowID: 11, processIdentifier: 46, layer: 0, frame: frame, isOnscreen: true)
        ])
    }
}
