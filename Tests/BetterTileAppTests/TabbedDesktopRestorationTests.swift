import AppKit
import Testing
@testable import BetterTileApp
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor private final class TabbedDesktopFixture {
    let system: FakeAppWindowSystem
    let model: BetterTileModel
    let display: DisplayID
    let home = NativeSpaceID(rawValue: 101)
    let away = NativeSpaceID(rawValue: 102)
    let ids: [WindowID]
    var homeSessionID: DesktopSessionID?
    var other: [WindowSnapshot]
    var state: TabbedLayoutState? { session(display)?.tabbedState }
    var bounds: BTRect { system.availableDisplays.first { $0.id == display }!.visibleFrame }

    init(count: Int = 6, sameApp: Bool = false, secondDisplay: Bool = false) {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        self.system = system
        let display = system.mainDisplay.id
        self.display = display
        let ids = (0..<count).map { WindowID(rawValue: "desktop-window-\($0)") }
        self.ids = ids
        let home = NativeSpaceID(rawValue: 101)
        let away = NativeSpaceID(rawValue: 102)
        system.windows = ids.enumerated().map { index, id in
            WindowSnapshot(id: id, processIdentifier: sameApp && (index == 1 || index == 2) ? 501 : Int32(410 + index),
                bundleIdentifier: sameApp && (index == 1 || index == 2) ? "com.example.shared" : "com.example.desktop\(index)",
                title: "Document \(index)", frame: BTRect(x: 100, y: 100, width: 400, height: 300), displayID: display,
                constraints: .init(minimumSize: .init(width: 120, height: 80), minimumSizeSource: .hint))
        }
        other = (0..<2).map { index in
            WindowSnapshot(id: .init(rawValue: "other-\(index)"), processIdentifier: Int32(610 + index),
                frame: BTRect(x: 150 + Double(index) * 400, y: 100, width: 350, height: 500), displayID: display)
        }
        var current = [display: home]
        var known = [display: Set([home, away])]
        var membership = Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, Set([home])) } + other.map { ($0.id, Set([away])) })
        if secondDisplay {
            let second = DisplayID(rawValue: "secondary-desktop")
            system.availableDisplays.append(.init(id: second, frame: BTRect(x: 1000, y: 0, width: 1000, height: 800),
                                                  visibleFrame: BTRect(x: 1000, y: 0, width: 1000, height: 800)))
            current[second] = .init(rawValue: 201)
            known[second] = [.init(rawValue: 201), .init(rawValue: 202)]
            for index in 0..<2 {
                let w = WindowSnapshot(id: .init(rawValue: "secondary-\(index)"), processIdentifier: Int32(710 + index),
                    frame: BTRect(x: 1050 + Double(index) * 450, y: 80, width: 400, height: 600), displayID: second)
                system.windows.append(w)
                membership[w.id] = [.init(rawValue: 201)]
            }
        }
        system.desktopObservation = .init(currentSpaceByDisplay: current, knownSpacesByDisplay: known, windowMembership: membership)
        system.focusedID = ids[0]
        model = makeModel(system: system)
        model.configuration.defaultLayoutMode = .manual
        model.configuration.defaultTabbedPreset = .focus
    }
    func session(_ id: DisplayID) -> LayoutSession? {
        (Mirror(reflecting: model).children.first { $0.label?.hasSuffix("sessionStore") == true }?.value as? LayoutSessionStore)?.session(for: id)
    }
    func settle() async throws {
        await system.advance(by: .milliseconds(350))
        try #require(await system.waitFor {
            !self.model.isStabilizingSpace && !self.model.hasPendingTabbedPlacement && self.model.windowEventTask == nil
        })
        await system.join(model.tabbedFocusTask)
    }
    func start() async throws {
        model.setActiveMode(.tabbed)
        try await settle()
        try #require(state?.windowIDs == Set(ids))
        model.performTabbed(.preset(.focus, grouping: .distributeWindows))
        try await settle()
        model.performTabbed(.select(ids[0]))
        try await settle()
        try #require(state?.panes.count == 3)
        homeSessionID = try #require(session(display)?.id)
    }
    func action(_ intent: TabbedUIIntent) async throws {
        model.performTabbed(intent)
        try await settle()
    }
    func focus(_ id: WindowID) async throws {
        system.focusedID = id
        let pid = try #require(system.windows.first { $0.id == id }?.processIdentifier)
        system.eventHandler?(.init(kind: .focused, windowID: id, processIdentifier: pid))
        try await settle()
    }
    func switchTo(_ space: NativeSpaceID, windows: [WindowSnapshot], focus: WindowID) async throws {
        system.windows = windows
        system.focusedID = focus
        system.desktopObservation?.currentSpaceByDisplay[display] = space
        model.beginActiveSpaceStabilization()
        try await settle()
        let active = try #require(session(display))
        try #require(active.nativeSpaceID == space)
        #expect(active.mode == (space == home ? .tabbed : .manual))
        if space == home {
            #expect(active.id == homeSessionID)
            try #require(active.tabbedState != nil)
        }
    }
    func event(_ kind: WindowSystemEvent.Kind, _ id: WindowID, pid: Int32? = nil) {
        system.eventHandler?(.init(kind: kind, windowID: id,
            processIdentifier: pid ?? system.windows.first { $0.id == id }!.processIdentifier))
    }
    func add(_ id: WindowID, pid: Int32 = 900, bundle: String = "com.example.arrival", title: String = "Document 1") {
        system.windows.append(.init(id: id, processIdentifier: pid, bundleIdentifier: bundle, title: title,
            frame: BTRect(x: bounds.minX + 100, y: bounds.minY + 100, width: 350, height: 300), displayID: display))
        system.desktopObservation?.windowMembership[id] = [home]
        event(.created, id)
    }
}

/// Ten switches with changing focus on the other desktop.
@Test(.appTestApplication) @MainActor func tenDesktopRoundTripsKeepThreePaneOrderAndSelection() async throws {
    let f = TabbedDesktopFixture()
    defer { f.model.shutdown() }
    try await f.start()
    let before = try #require(f.state)
    let windows = f.system.windows
    for i in 0..<10 {
        try await f.switchTo(f.away, windows: f.other, focus: f.other[i % 2].id)
        try await f.focus(f.other[(i + 1) % 2].id)
        try await f.switchTo(f.home, windows: windows, focus: f.ids[0])
        #expect(f.state?.panes == before.panes)
        #expect(f.state?.frames(in: f.bounds) == before.frames(in: f.bounds))
    }
}

/// Activation switches Space and focuses a previously hidden tab.
@Test(.appTestApplication) @MainActor func spaceActivationSelectsHiddenTabWithoutReordering() async throws {
    let f = TabbedDesktopFixture()
    defer { f.model.shutdown() }
    try await f.start()
    let before = try #require(f.state)
    let windows = f.system.windows
    let hidden = f.ids[4]
    try #require(before.hiddenWindowIDs.contains(hidden))
    try await f.switchTo(f.away, windows: f.other, focus: f.other[0].id)
    try await f.switchTo(f.home, windows: windows, focus: hidden)
    try await f.focus(hidden)
    #expect(f.state?.activeWindowID == hidden)
    #expect(f.state?.panes.map(\.tabs) == before.panes.map(\.tabs))
    #expect(f.state?.frames(in: f.bounds) == before.frames(in: f.bounds))
}

/// A relaunch must not reuse a return slot matched by title or bundle.
@Test(.appTestApplication) @MainActor func relaunchDoesNotReuseClosedWindowsPaneSlots() async throws {
    let f = TabbedDesktopFixture(sameApp: true)
    defer { f.model.shutdown() }
    try await f.start()
    let destination = try #require(f.state?.activePaneID)
    for id in [f.ids[1], f.ids[2]] {
        f.system.windows.removeAll { $0.id == id }
        f.event(.destroyed, id, pid: 501)
    }
    try await f.settle()
    let replacements = [WindowID(rawValue: "restored-new-1"), .init(rawValue: "restored-new-2")]
    for (index, id) in replacements.enumerated() {
        f.add(id, pid: 950, bundle: "com.example.shared", title: "Document \(index + 1)")
    }
    try await f.settle()
    for id in replacements {
        #expect(f.state?.paneID(containing: id) == destination)
    }
    #expect(f.state?.windowIDs.isDisjoint(with: [f.ids[1], f.ids[2]]) == true)
}

/// Closing a selected middle tab leaves pane identity, dimensions and peers intact.
@Test(.appTestApplication) @MainActor func closingMiddleSelectionUsesRightNeighborWithoutResize() async throws {
    let f = TabbedDesktopFixture(count: 7)
    defer { f.model.shutdown() }
    try await f.start()
    try await f.action(.select(f.ids[3]))
    let before = try #require(f.state)
    let home = try #require(f.state?.pane(containing: f.ids[3]))
    f.system.windows.removeAll { $0.id == f.ids[3] }
    f.event(.destroyed, f.ids[3], pid: 413)
    try await f.settle()
    #expect(f.state?.panes.first { $0.id == home.id }?.tabs == [f.ids[0], f.ids[6]])
    #expect(f.state?.panes.first { $0.id == home.id }?.selected == f.ids[6])
    #expect(f.state?.panes.map(\.id) == before.panes.map(\.id))
    #expect(f.state?.frames(in: f.bounds) == before.frames(in: f.bounds))
}

/// Explicit pane activation differs from the still-focused application's pane.
@Test(.appTestApplication) @MainActor func arrivalHonorsActivePaneWithFocusElsewhere() async throws {
    let f = TabbedDesktopFixture()
    defer { f.model.shutdown() }
    try await f.start()
    let target = try #require(f.state?.panes[1].id)
    try await f.action(.activate(target))
    try #require(f.system.focusedID == f.ids[0])
    let arrival = WindowID(rawValue: "active-pane-arrival")
    f.add(arrival)
    try await f.settle()
    #expect(f.state?.paneID(containing: arrival) == target)
    #expect(f.state?.panes.first { $0.id == target }?.selected == arrival)
}

/// Repair keeps a hand-reordered group and a deliberate float on three panes.
@Test(.appTestApplication) @MainActor func repairKeepsReorderedTabsAndUserFloat() async throws {
    let f = TabbedDesktopFixture()
    defer { f.model.shutdown() }
    try await f.start()
    let home = try #require(f.state?.paneID(containing: f.ids[3]))
    try await f.action(.move(f.ids[3], pane: home, index: 0))
    try await f.action(.float(f.ids[5]))
    let before = try #require(f.state)
    let frame = try #require(f.system.windows.first { $0.id == f.ids[5] }?.frame)
    try await f.action(.repair)
    #expect(f.state?.panes == before.panes)
    #expect(f.state?.floatingWindowIDs.contains(f.ids[5]) == true)
    #expect(f.system.windows.first { $0.id == f.ids[5] }?.frame == frame)
}

/// A tab dragged out and dropped back on its own strip takes the first index.
@Test(.appTestApplication) @MainActor func tearOffReturnsToOwnPaneFront() async throws {
    let f = TabbedDesktopFixture(count: 7)
    defer { f.model.shutdown() }
    try await f.start()
    let before = try #require(f.state)
    let home = try #require(before.paneID(containing: f.ids[3]))
    try #require(f.model.beginBentoDrag(displayID: f.display, sourceID: f.ids[3]))
    f.model.finishBentoDrag(displayID: f.display, sourceID: f.ids[3], outcome: .tab(paneID: home, index: 0))
    try await f.settle()
    #expect(f.state?.panes.first { $0.id == home }?.tabs == [f.ids[3], f.ids[0], f.ids[6]])
    #expect(f.state?.panes.first { $0.id == home }?.selected == f.ids[3])
    #expect(f.state?.panes.filter { $0.id != home } == before.panes.filter { $0.id != home })
}

/// A tab dragged out and dropped back on its own strip returns with one Undo step.
@Test(.appTestApplication) @MainActor func tearOffReturnsToOwnPaneEndAndUndoes() async throws {
    let f = TabbedDesktopFixture(count: 7)
    defer { f.model.shutdown() }
    try await f.start()
    let before = try #require(f.state)
    let home = try #require(before.paneID(containing: f.ids[3]))
    try #require(f.model.beginBentoDrag(displayID: f.display, sourceID: f.ids[3]))
    f.model.finishBentoDrag(displayID: f.display, sourceID: f.ids[3], outcome: .tab(paneID: home, index: 2))
    try await f.settle()
    #expect(f.state?.panes.first { $0.id == home }?.tabs == [f.ids[0], f.ids[6], f.ids[3]])
    try await f.action(.undo)
    #expect(f.state?.panes == before.panes)
}

/// Auto-hide's small reserve does not prevent a floating center drop or its Undo.
@Test(.appTestApplication) @MainActor func autoHideFloatingCenterDropKeepsOtherPaneOrder() async throws {
    let f = TabbedDesktopFixture()
    defer { f.model.shutdown() }
    f.model.configuration.tabbedStripPresentation = .autoHide
    try await f.start()
    try await f.action(.float(f.ids[5]))
    let before = try #require(f.state)
    let target = try #require(before.panes[1].selected)
    try #require(f.model.beginBentoDrag(displayID: f.display, sourceID: f.ids[5]))
    f.model.finishBentoDrag(displayID: f.display, sourceID: f.ids[5], outcome: .swap(targetWindowID: target))
    try await f.settle()
    #expect(f.state?.paneID(containing: f.ids[5]) == before.paneID(containing: target))
    #expect(f.state?.presentation == .autoHide)
    #expect(f.state?.panes[0] == before.panes[0])
    try await f.action(.undo)
    #expect(f.state?.panes == before.panes && f.state?.floatingWindowIDs == before.floatingWindowIDs)
}

/// A Space switch does not write or publish a queued move before its first placement.
@Test(.appTestApplication) @MainActor func switchBeforePlacementDoesNotPublishUnplacedMove() async throws {
    let f = TabbedDesktopFixture()
    defer { f.model.shutdown() }
    try await f.start()
    let before = try #require(f.state)
    let windows = f.system.windows
    let writes = f.system.frameWriteCounts
    f.model.performTabbed(.move(f.ids[3], pane: before.panes[1].id, index: 0))
    try #require(f.model.hasPendingTabbedPlacement)
    try await f.switchTo(f.away, windows: windows + f.other, focus: f.other[0].id)
    #expect(f.system.frameWriteCounts == writes)
    try await f.switchTo(f.home, windows: windows, focus: f.ids[0])
    #expect(f.state?.panes == before.panes)
    #expect(f.state?.frames(in: f.bounds) == before.frames(in: f.bounds))
}

extension FakeAppWindowSystem {
    /// Simulate a transient gap in the screen list during Space selection.
    func omitDisplayForOneRead(_ id: DisplayID) {
        let displays = availableDisplays
        onDisplays = { [unowned self] in
            availableDisplays.removeAll { $0.id == id }
            onDisplays = { [unowned self] in
                availableDisplays = displays
                onDisplays = nil
            }
        }
    }
}

private enum EntryDisplayOmission: CaseIterable {
    case none, screenOnly, screenAndSpace
}

@Test(.appTestApplication, arguments: EntryDisplayOmission.allCases) @MainActor
private func pendingTabbedEntryRetainsAdaptiveRollbackAcrossDisplayOmission(omission: EntryDisplayOmission) async throws {
    let f = TabbedDesktopFixture(count: 2, secondDisplay: true)
    defer { f.model.shutdown() }
    let system = f.system
    f.model.configuration.tabbedEntryPlacement = .keepAdaptivePanes
    f.model.setActiveMode(.bento)
    try await f.settle()
    let baseline = try #require(f.session(f.display))
    try #require(baseline.mode == .bento && baseline.nativeSpaceID == f.home)
    let frames = system.windows.map(\.frame)
    let writes = system.frameWriteCounts

    // Keep entry pending so a later sweep will have to roll it back.
    system.failedVisibleWindowSweeps = [system.completeSweepCount + 2]
    f.model.setActiveMode(.tabbed)
    try #require(!f.model.hasPendingTabbedPlacement)
    try #require(f.session(f.display)?.mode == .tabbed)
    try #require(system.frameWriteCounts == writes)
    for id in f.ids { system.failedFrameWriteNumbers[id] = [writes[id, default: 0] + 1] }

    // The first screen list can briefly omit the display. The native
    // desktop observation can have the same gap or still list its Space.
    let displays = system.availableDisplays
    let observation = try #require(system.desktopObservation)
    if omission == .screenAndSpace {
        system.desktopObservation?.currentSpaceByDisplay[f.display] = nil
        system.desktopObservation?.knownSpacesByDisplay[f.display] = nil
    }
    var reads = 0
    system.onDisplays = { [unowned system] in
        reads += 1
        system.availableDisplays = omission != .none && reads == 1 ? [displays[1]] : displays
        if reads == 2 { system.desktopObservation = observation }
    }
    f.model.beginActiveSpaceStabilization()
    #expect(reads == 2)
    system.onDisplays = nil
    try await f.settle()
    try #require(system.frameWriteCounts != writes)
    let restored = try #require(f.session(f.display))
    #expect(restored.mode == .bento)
    #expect(restored.id == baseline.id)
    #expect(restored.bentoState.root == baseline.bentoState.root)
    #expect(system.windows.map(\.frame) == frames)
}

@Test(.appTestApplication) @MainActor
func spaceReturnUsesFreshDisplaysAfterSessionSelection() async throws {
    let f = TabbedDesktopFixture(count: 3, secondDisplay: true)
    defer { f.model.shutdown() }
    try await f.start()
    let system = f.system
    let second = system.availableDisplays[1].id
    system.focusedID = system.windows.first { $0.displayID == second }?.id
    f.model.setActiveMode(.bento)
    try await f.settle()
    try #require(f.session(second)?.mode == .bento)
    let home = system.windows
    let peers = home.filter { $0.displayID == second }
    try await f.switchTo(f.away, windows: f.other + peers, focus: f.other[0].id)

    system.windows = home
    system.focusedID = f.ids[0]
    system.desktopObservation?.currentSpaceByDisplay[f.display] = f.home
    let writes = system.frameWriteCounts
    var reads = 0
    system.onDisplays = { [unowned system] in
        reads += 1
        // Disconnect after the first snapshot. Keep the stale window inventory.
        if reads == 2 {
            system.availableDisplays.removeLast()
            system.desktopObservation?.currentSpaceByDisplay[second] = nil
            system.desktopObservation?.knownSpacesByDisplay[second] = nil
        }
    }
    f.model.beginActiveSpaceStabilization()
    #expect(reads == 2, "One read for session selection and one for overlay selection")
    #expect(f.session(f.display)?.id == f.homeSessionID)
    #expect(system.frameWriteCounts == writes)

    // The work area changes again before the first stabilization sample.
    system.availableDisplays[0].visibleFrame.size.width = 900
    var refreshed = false
    system.onDisplays = { refreshed = true }
    var placements: [Placement] = []
    system.onFrameWrite = { id, frame in
        #expect(refreshed)
        placements.append(Placement(windowID: id, frame: frame))
    }
    try await f.settle()
    #expect(f.session(second) == nil)
    #expect(f.session(f.display)?.id == f.homeSessionID)
    #expect(!placements.isEmpty)
    #expect(placements.allSatisfy { f.ids.contains($0.windowID) && $0.frame.maxX <= 900 })
}

/// A Space switch only on an Adaptive secondary display leaves primary Tabbed panes alone.
@Test(.appTestApplication) @MainActor func secondaryAdaptiveSpaceSwitchKeepsPrimaryTabbedState() async throws {
    let f = TabbedDesktopFixture(secondDisplay: true)
    defer { f.model.shutdown() }
    try await f.start()
    let second = DisplayID(rawValue: "secondary-desktop")
    f.system.focusedID = .init(rawValue: "secondary-0")
    f.model.setActiveMode(.bento)
    try await f.settle()
    let before = try #require(f.state)
    let primary = f.system.windows.filter { $0.displayID == f.display }
    let secondary = f.system.windows.filter { $0.displayID == second }
    let secondaryBefore = try #require(f.session(second))
    try #require(secondaryBefore.nativeSpaceID == NativeSpaceID(rawValue: 201))
    try #require(secondaryBefore.mode == .bento)
    let writes = Dictionary(uniqueKeysWithValues: f.ids.map { ($0, f.system.frameWriteCounts[$0, default: 0]) })
    for _ in 0..<3 {
        f.system.windows = primary
        f.system.focusedID = f.ids[0]
        f.system.desktopObservation?.currentSpaceByDisplay[second] = .init(rawValue: 202)
        f.model.beginActiveSpaceStabilization()
        try await f.settle()
        try #require(f.session(second)?.nativeSpaceID == NativeSpaceID(rawValue: 202))
        #expect(f.session(second)?.mode == .manual)
        #expect(f.session(f.display)?.nativeSpaceID == f.home)
        #expect(f.session(f.display)?.mode == .tabbed)
        f.system.windows = primary + secondary
        f.system.focusedID = .init(rawValue: "secondary-0")
        f.system.desktopObservation?.currentSpaceByDisplay[second] = .init(rawValue: 201)
        f.model.beginActiveSpaceStabilization()
        try await f.settle()
        try #require(f.session(second)?.nativeSpaceID == NativeSpaceID(rawValue: 201))
        #expect(f.session(second)?.id == secondaryBefore.id)
        #expect(f.session(second)?.mode == .bento)
        #expect(f.session(second)?.bentoState == secondaryBefore.bentoState)
        #expect(f.session(f.display)?.nativeSpaceID == f.home)
        #expect(f.session(f.display)?.mode == .tabbed)
        #expect(f.state?.panes == before.panes)
    }
    #expect(f.state?.frames(in: f.bounds) == before.frames(in: f.bounds))
    #expect(Dictionary(uniqueKeysWithValues: f.ids.map { ($0, f.system.frameWriteCounts[$0, default: 0]) }) == writes)
}

/// Removing an active empty pane and Undo restores pane identity and arrival routing.
@Test(.appTestApplication) @MainActor func removeActiveEmptyPaneUndoRestoresArrivalDestination() async throws {
    let f = TabbedDesktopFixture(count: 2)
    defer { f.model.shutdown() }
    try await f.start()
    let empty = try #require(f.state?.panes.last?.id)
    try await f.action(.activate(empty))
    let before = try #require(f.state)
    try await f.action(.removePane(empty))
    try await f.action(.undo)
    #expect(f.state?.panes == before.panes && f.state?.activePaneID == empty)
    let id = WindowID(rawValue: "after-pane-undo")
    f.add(id)
    try await f.settle()
    #expect(f.state?.paneID(containing: id) == empty)
}

/// A keep-groups preset with an empty pane survives a round trip and Undo.
@Test(.appTestApplication) @MainActor func presetThenSpaceRoundTripKeepsUndoGroups() async throws {
    let f = TabbedDesktopFixture()
    defer { f.model.shutdown() }
    try await f.start()
    let before = try #require(f.state)
    try await f.action(.preset(.grid, grouping: .keepTabGroups))
    let grid = try #require(f.state)
    let windows = f.system.windows
    try await f.switchTo(f.away, windows: f.other, focus: f.other[1].id)
    try await f.switchTo(f.home, windows: windows, focus: f.ids[0])
    #expect(f.state?.panes == grid.panes)
    try await f.action(.undo)
    #expect(f.state?.panes == before.panes)
}

/// A hidden-tab focus change in another pane must not reorder a custom strip.
@Test(.appTestApplication) @MainActor func sameAppHiddenFocusKeepsCustomTabOrder() async throws {
    let f = TabbedDesktopFixture(sameApp: true)
    defer { f.model.shutdown() }
    f.system.windows[4].processIdentifier = 501
    f.system.windows[4].bundleIdentifier = "com.example.shared"
    try await f.start()
    let pane = try #require(f.state?.paneID(containing: f.ids[4]))
    try await f.action(.move(f.ids[4], pane: pane, index: 0))
    try await f.action(.select(f.ids[1]))
    let before = try #require(f.state)
    try await f.focus(f.ids[2])
    try await f.focus(f.ids[4])
    #expect(f.state?.panes.map(\.tabs) == before.panes.map(\.tabs))
    #expect(f.state?.activeWindowID == f.ids[4])
    #expect(f.state?.frames(in: f.bounds) == before.frames(in: f.bounds))
}
