import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor private final class DesktopMemoryRestorationFixture {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let model: BetterTileModel
    let a = WindowID(rawValue: "a"), b = WindowID(rawValue: "b")
    init() {
        var display = system.mainDisplay
        display.persistentIdentifier = "A"
        system.availableDisplays = [display]
        system.windows = [a, b].enumerated().map { index, id in
            WindowSnapshot(id: id, processIdentifier: Int32(41 + index), bundleIdentifier: "example.\(id.rawValue)",
                frame: BTRect(x: Double(index * 400), y: 40, width: 400, height: 500), displayID: display.id)
        }
        system.focusedID = b
        system.desktopObservation = NativeDesktopObservation(
            currentSpaceByDisplay: [display.id: .init(rawValue: 1)], knownSpacesByDisplay: [display.id: [.init(rawValue: 1)]],
            windowMembership: [a: [.init(rawValue: 1)], b: [.init(rawValue: 1)]])
        model = makeModel(system: system)
        model.configuration.defaultLayoutMode = .manual
        model.configuration.defaultTabbedPreset = .single
    }
    var display: DisplayID { system.availableDisplays[0].id }
    func store() throws -> LayoutSessionStore {
        try #require(Mirror(reflecting: model).children.first { $0.label?.hasSuffix("sessionStore") == true }?.value as? LayoutSessionStore)
    }
    func idle() async throws {
        await system.advance(by: .seconds(1))
        try #require(await system.waitFor { !self.model.isHoldingDisplayChange && !self.model.hasPendingTabbedPlacement
            && self.model.windowEventTask == nil && self.model.settlementTasks.isEmpty })
    }
    func replaceDisplay(_ name: String, uuid: String, space: UInt64, finish: Bool = true) async throws {
        model.handleDisplayChange(.displayReconfigurationBegan)
        var screen = system.mainDisplay
        screen.id = DisplayID(rawValue: name)
        screen.persistentIdentifier = uuid
        system.availableDisplays = [screen]
        for index in system.windows.indices { system.windows[index].displayID = screen.id }
        let native = NativeSpaceID(rawValue: space)
        system.desktopObservation = NativeDesktopObservation(currentSpaceByDisplay: [screen.id: native],
            knownSpacesByDisplay: [screen.id: [native]], windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, [native]) }))
        if finish { model.handleDisplayChange(.displayReconfigurationEnded); try await idle() }
    }
}

@Test(.appTestApplication, arguments: [false, true], [false, true]) @MainActor
func retiredDesktopLifecycleSurvivesCarryOffRoundTrip(closed: Bool, missingSpace: Bool) async throws {
    let f = DesktopMemoryRestorationFixture()
    defer { f.model.shutdown() }
    f.model.configuration.keepsDesktopLayoutsAcrossDisplays = false
    f.model.setActiveMode(.tabbed)
    try await f.idle()
    let original = try #require(f.store().session(for: f.display))
    try #require(original.tabbedState?.activeWindowID == f.b)
    if missingSpace {
        f.model.handleDisplayChange(.displayReconfigurationBegan)
        f.system.offscreenWindowIDs = [f.a, f.b]
        f.system.desktopObservation = NativeDesktopObservation(
            currentSpaceByDisplay: [f.display: .init(rawValue: 2)],
            knownSpacesByDisplay: [f.display: [.init(rawValue: 2), .init(rawValue: 3)]],
            windowMembership: [f.a: [.init(rawValue: 3)], f.b: [.init(rawValue: 3)]])
        f.model.handleDisplayChange(.displayReconfigurationEnded)
        try await f.idle()
    } else { try await f.replaceDisplay("external", uuid: "B", space: 2) }
    try #require(f.store().retiredSessions.contains { $0.session.id == original.id })
    if closed { f.system.windows.removeAll { $0.id == f.b } }
    else { f.system.windows[1].isMinimized = true }
    f.system.focusedID = f.a
    f.system.eventHandler?(WindowSystemEvent(kind: closed ? .destroyed : .minimized, windowID: f.b, processIdentifier: 42))
    try await f.idle()
    let parked = try #require(f.store().retiredSessions.first { $0.session.id == original.id })
    #expect(parked.session.tabbedState?.windowIDs == [f.a])
    #expect(parked.session.tabbedState?.activeWindowID == f.a)
    #expect(parked.windowIDs.contains(f.b) == !closed)
    f.system.offscreenWindowIDs = []
    try await f.replaceDisplay("laptop-returned", uuid: "A", space: 3)
    let restored = try #require(f.store().session(for: f.display))
    #expect(restored.id == original.id && restored.mode == .tabbed)
    #expect(restored.tabbedState?.windowIDs == [f.a])
    #expect(restored.tabbedState?.activeWindowID == f.a)
}

@Test(.appTestApplication) @MainActor
func aShortcutDuringDisplayHoldDoesNotConsumeDesktopRestoration() async throws {
    let f = DesktopMemoryRestorationFixture()
    defer { f.model.shutdown() }
    f.model.setActiveMode(.bento)
    try await f.idle()
    let original = try #require(f.store().session(for: f.display))
    try await f.replaceDisplay("external", uuid: "B", space: 2, finish: false)
    f.model.perform(.leftHalf)
    f.model.handleApplicationTopologyChange()
    #expect(f.model.activeMode(for: f.display) == .bento)
    f.model.handleDisplayChange(.displayReconfigurationEnded)
    try await f.idle()
    let restored = try #require(f.store().session(for: f.display))
    #expect(restored.id == original.id && restored.mode == .bento)
    let left = try #require(f.system.windows.first { $0.id == f.b })
    let right = try #require(f.system.windows.first { $0.id == f.a })
    #expect(left.frame.midX < right.frame.midX)
}

@Test(.appTestApplication) @MainActor
func desktopRestorationDropsOldScreenFrameHistory() async throws {
    let f = DesktopMemoryRestorationFixture()
    defer { f.model.shutdown() }
    f.model.watchdog()
    f.model.perform(.leftHalf)
    let coordinator = try #require(Mirror(reflecting: f.model).children.first {
        $0.label?.hasSuffix("coordinator") == true
    }?.value as? WindowCoordinator)
    try #require(coordinator.retainedState(for: f.b).historyFrames > 0)
    try await f.replaceDisplay("external", uuid: "B", space: 2)
    #expect(coordinator.retainedState(for: f.b).historyFrames == 0)
}

@Test(.appTestApplication) @MainActor
func nativeFullscreenPlaceholdersDoNotEnterDesktopMemory() async throws {
    let f = DesktopMemoryRestorationFixture()
    defer { f.model.shutdown() }
    f.model.setActiveMode(.bento)
    try await f.idle()
    f.system.desktopObservation = NativeDesktopObservation(
        currentSpaceByDisplay: [f.display: .init(rawValue: 2)],
        knownSpacesByDisplay: [f.display: [.init(rawValue: 1), .init(rawValue: 2)]],
        windowMembership: [f.a: [.init(rawValue: 1)], f.b: [.init(rawValue: 1)]],
        fullscreenSpaceIDs: [.init(rawValue: 2)])
    f.model.beginActiveSpaceStabilization()
    try #require(await f.system.waitFor { !f.model.isStabilizingSpace })
    f.model.configuration.keepsDesktopLayoutsAcrossDisplays = false
    try await f.replaceDisplay("external", uuid: "B", space: 3)
    #expect(try f.store().retiredSessions.count == 1)
    #expect(try f.store().retiredSessions.allSatisfy { $0.session.nativeSpaceID != .init(rawValue: 2) })
}

@Test(.appTestApplication) @MainActor
func retiredDesktopInvalidatesSavedApplyUndoWithoutWritingFrames() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    _ = await h.applier.apply(h.document())
    try #require(h.applier.canUndo)
    let writes = h.system.frameWriteCounts
    h.applier.invalidateUndo(involving: Set(h.system.windows.map(\.id)), desktop: nil)
    #expect(!h.applier.canUndo)
    await h.applier.undoLastApply()
    #expect(h.system.frameWriteCounts == writes)
}

@Test(.appTestApplication, arguments: [LayoutMode.bento, .tabbed], [1, 2]) @MainActor
func arrivalsAfterAnEmptyDesktopAreMeasuredBeforePlacement(mode: LayoutMode, windowCount: Int) async throws {
    let f = DesktopMemoryRestorationFixture()
    defer { f.model.shutdown() }
    f.model.configuration.defaultLayoutMode = mode
    f.model.configuration.defaultTabbedPreset = .columns
    f.system.windows = []
    f.system.focusedID = nil
    f.system.desktopObservation?.windowMembership = [:]
    f.system.measuresOnWrite = true
    f.model.watchdog()
    try await f.idle()
    try #require(f.model.activeMode(for: f.display) == mode)
    try #require(f.system.probeRequests.isEmpty)
    let arrivals = Array([f.a, f.b].prefix(windowCount))
    // Tabbed selects the last arrival in the active pane. Its selected tab,
    // rather than a hidden peer, must be the one that needs the wider pane.
    let wide = mode == .tabbed && windowCount == 2 ? f.b : f.a
    f.system.windows = arrivals.map { id in
        WindowSnapshot(id: id, processIdentifier: id == f.a ? 41 : 42,
            bundleIdentifier: "example.\(id.rawValue)",
            frame: BTRect(x: 0, y: 0, width: 800, height: 600), displayID: f.display)
    }
    f.system.enforcedMinimumWidths = Dictionary(uniqueKeysWithValues: arrivals.map { ($0, $0 == wide ? 650.0 : 300.0) })
    f.system.focusedID = wide
    f.system.desktopObservation?.windowMembership = Dictionary(uniqueKeysWithValues: arrivals.map { ($0, [.init(rawValue: 1)]) })
    f.model.handleApplicationTopologyChange()
    try await f.idle()
    #expect(f.system.probeRequests == [Set(arrivals)])
    if mode == .tabbed { #expect(f.model.activeTabbedState?.selectedWindowIDs.contains(wide) == true) }
    let frames = f.system.requestedFrames[wide] ?? []
    #expect(!frames.isEmpty)
    #expect(frames.allSatisfy { $0.size.width >= 650 }, "Requested widths: \(frames.map { $0.size.width })")
}

/// Laptop desktop 1 is Adaptive {a,b,e}; desktop 2 is Tabbed {c,d}. macOS
/// merges all five windows onto one external desktop, twice, before the
/// laptop returns. The second merge must keep desktop 2's memory.
/// `.minimize` and carry-over off are controls that already pass.
@Test(.appTestApplication, arguments: RepeatedMergeModelCase.all) @MainActor
func desktopsMergedOnTwoScreenSetupsReturnToTheirOwnModes(_ run: RepeatedMergeModelCase) async throws {
    let f = DesktopMemoryRestorationFixture()
    defer { f.model.shutdown() }
    f.model.configuration.keepsDesktopLayoutsAcrossDisplays = run.carry
    let c = WindowID(rawValue: "c"), d = WindowID(rawValue: "d"), e = WindowID(rawValue: "e")
    for (index, id) in [c, d, e].enumerated() {
        f.system.windows.append(WindowSnapshot(id: id, processIdentifier: Int32(43 + index), bundleIdentifier: "example.\(id.rawValue)",
            frame: BTRect(x: 100 + Double(index * 100), y: 40, width: 400, height: 500), displayID: f.display))
    }
    let firstWindows: Set<WindowID> = [f.a, f.b, e]
    func observeLaptop(_ display: DisplayID, current: UInt64, first: UInt64, second: UInt64) {
        let showsFirst = current == first
        f.system.offscreenWindowIDs = Set(f.system.windows.map(\.id)).filter { firstWindows.contains($0) != showsFirst }
        f.system.focusedID = showsFirst ? f.b : c
        f.system.desktopObservation = NativeDesktopObservation(
            currentSpaceByDisplay: [display: .init(rawValue: current)],
            knownSpacesByDisplay: [display: [.init(rawValue: first), .init(rawValue: second)]],
            windowMembership: Dictionary(uniqueKeysWithValues: f.system.windows.map {
                ($0.id, [NativeSpaceID(rawValue: firstWindows.contains($0.id) ? first : second)])
            }))
    }
    observeLaptop(f.display, current: 1, first: 1, second: 2)
    f.model.setActiveMode(.bento)
    try await f.idle()
    let first = try #require(f.store().session(for: f.display))
    observeLaptop(f.display, current: 2, first: 1, second: 2)
    f.model.beginActiveSpaceStabilization()
    try #require(await f.system.waitFor { !f.model.isStabilizingSpace })
    f.model.setActiveMode(.tabbed)
    try await f.idle()
    let second = try #require(f.store().session(for: f.display))
    try #require(second.id != first.id && second.mode == .tabbed && second.tabbedState?.windowIDs == [c, d])

    // One external desktop shows all five windows.
    f.system.offscreenWindowIDs = []
    try await f.replaceDisplay("external", uuid: "B", space: 21)
    try #require(f.store().retiredSessions.contains { $0.session.id == second.id })
    let index = try #require(f.system.windows.firstIndex { $0.id == d })
    switch run.event {
    case .none: break
    case .close:
        f.system.windows.remove(at: index)
        f.system.eventHandler?(WindowSystemEvent(kind: .destroyed, windowID: d, processIdentifier: 44))
    case .minimize:
        f.system.windows[index].isMinimized = true
        f.system.eventHandler?(WindowSystemEvent(kind: .minimized, windowID: d, processIdentifier: 44))
    }
    try await f.idle()
    // The external screen reconnects with new runtime IDs, still merged.
    try await f.replaceDisplay("external-again", uuid: "B", space: 22)
    let retired = try f.store().retiredSessions
    #expect(retired.contains { $0.session.id == second.id }, "The second merge deleted desktop 2: \(retired.map(\.windowIDs))")

    // The laptop returns with new runtime IDs and its two desktops.
    f.model.handleDisplayChange(.displayReconfigurationBegan)
    var returned = f.system.mainDisplay
    returned.id = DisplayID(rawValue: "returned")
    returned.persistentIdentifier = "A"
    f.system.availableDisplays = [returned]
    for index in f.system.windows.indices { f.system.windows[index].displayID = returned.id }
    if let minimized = f.system.windows.firstIndex(where: { $0.id == d }) { f.system.windows[minimized].isMinimized = run.event == .minimize }
    observeLaptop(returned.id, current: run.firstDesktopFirst ? 31 : 32, first: 31, second: 32)
    f.model.handleDisplayChange(.displayReconfigurationEnded)
    try await f.idle()
    for isFirst in [run.firstDesktopFirst, !run.firstDesktopFirst] {
        if isFirst != run.firstDesktopFirst {
            observeLaptop(returned.id, current: isFirst ? 31 : 32, first: 31, second: 32)
            f.model.beginActiveSpaceStabilization()
            try #require(await f.system.waitFor { !f.model.isStabilizingSpace })
            try await f.idle()
        }
        let session = try #require(f.store().session(for: f.display))
        #expect(session.id == (isFirst ? first.id : second.id), "\(isFirst ? "first" : "second") desktop lost its owner")
        #expect(session.mode == (isFirst ? .bento : .tabbed))
    }
}

struct RepeatedMergeModelCase: Sendable, CustomTestStringConvertible {
    enum Event: String, Sendable { case none, close, minimize }
    var carry: Bool
    var firstDesktopFirst: Bool
    var event: Event
    var testDescription: String { "carry \(carry), first desktop first \(firstDesktopFirst), \(event.rawValue)" }
    static let all: [RepeatedMergeModelCase] = [false, true].flatMap { carry in
        [false, true].flatMap { order in
            [Event.none, .close, .minimize].map { RepeatedMergeModelCase(carry: carry, firstDesktopFirst: order, event: $0) }
        }
    }
}
