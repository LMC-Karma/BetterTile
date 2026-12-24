import AppKit
import BetterTileCore
@testable import BetterTileMacOS
import Testing
@testable import BetterTileApp

/// A window too wide for every pane, but not for the display, floats at its
/// own size as an automatic float, moved fully onto the work area. The pill
/// names the window by its title, though Peer belongs to the same app.
@Test(.appTestApplication) @MainActor func aNewWindowThatFitsNoPaneFloatsOnScreenAndSaysSo() async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let peer = WindowID(rawValue: "peer")
    system.windows.append(WindowSnapshot(
        id: peer, processIdentifier: 900_011, bundleIdentifier: "com.apple.finder", title: "Peer",
        frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: system.mainDisplay.id
    ))
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.configuration.defaultTabbedPreset = .columns
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 2 })
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.move(peer, pane: right, index: nil))
    try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == peer })
    await system.advance(by: .milliseconds(300))

    let big = WindowID(rawValue: "big")
    var window = WindowSnapshot(
        id: big, processIdentifier: 900_012, bundleIdentifier: "com.apple.finder", title: "Big",
        frame: BTRect(x: 300, y: 100, width: 950, height: 500), displayID: system.mainDisplay.id
    )
    window.constraints.minimumSize = BTSize(width: 950, height: 400)
    system.windows.append(window)
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: big, processIdentifier: 900_012))

    #expect(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(big) == true })
    #expect(model.activeTabbedState?.windowIDs.contains(big) == false)
    #expect(model.lastActionFeedback?.message == "Big is floating")
    #expect(model.lastActionFeedback?.detail == "It doesn’t fit in any pane.")
    let placed = await system.waitFor {
        let frame = system.windows.first { $0.id == big }?.frame
        return frame.map { PlacementBounds.isContained($0, in: system.mainDisplay.visibleFrame) } == true
    }
    #expect(placed, "\(system.windows.first { $0.id == big }?.frame as Any)")
    #expect(system.windows.first { $0.id == big }?.frame.size == BTSize(width: 950, height: 500))
    #expect(model.activeTabbedState?.automaticallyFloatingWindowIDs == [big])
}

/// A new window whose minimum shows only when it refuses its pane's size is
/// adopted again with that minimum. No pane can show it beside the other
/// pane, so it floats automatically, and the pill says so instead of
/// reporting the refused size.
@Test(.appTestApplication) @MainActor func aNewWindowThatRefusesItsPaneIsAdoptedAgainAndFloats() async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let peer = WindowID(rawValue: "peer")
    system.windows.append(WindowSnapshot(
        id: peer, processIdentifier: 900_021, title: "Peer",
        frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: system.mainDisplay.id
    ))
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.configuration.defaultTabbedPreset = .columns
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 2 })
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.move(peer, pane: right, index: nil))
    try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == peer })
    model.performTabbed(.select(system.windows[0].id))
    await system.advance(by: .milliseconds(300))

    let big = WindowID(rawValue: "big")
    system.windows.append(WindowSnapshot(
        id: big, processIdentifier: 900_022, title: "Big",
        frame: BTRect(x: 100, y: 100, width: 960, height: 500), displayID: system.mainDisplay.id
    ))
    // The app reports nothing; it clamps any narrower write to 960, which
    // reading the size back after a write reveals, as Accessibility does.
    system.enforcedMinimumWidths[big] = 960
    system.measuresOnWrite = true
    system.unprobeableWindowIDs = [big]
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: big, processIdentifier: 900_022))

    let feedback = model.lastActionFeedback
    var shown: [String] = []
    #expect(await system.waitFor(timeout: .seconds(3)) {
        if model.lastActionFeedback != feedback, let message = model.lastActionFeedback?.message,
           shown.last != message { shown.append(message) }
        return model.activeTabbedState?.automaticallyFloatingWindowIDs == [big]
            && model.lastActionFeedback?.message == "Big is floating"
    }, "\(model.lastActionFeedback as Any) \(model.activeTabbedState?.panes.map(\.tabs) as Any)")
    #expect(shown == ["Big is floating"], "\(shown)")
    #expect(model.activeTabbedState?.windowIDs.contains(big) == false)
    #expect(model.statusMessage == nil)
    #expect(await system.waitFor {
        system.windows.first { $0.id == big }.map { PlacementBounds.isContained($0.frame, in: system.mainDisplay.visibleFrame) } == true
    })

    func readoptedCount() -> Int? {
        Mirror(reflecting: model).children.first { $0.label == "_tabbedReadoptedArrivals" || $0.label == "tabbedReadoptedArrivals" }
            .flatMap { ($0.value as? Set<WindowID>)?.count }
    }
    #expect(readoptedCount() == 1)
    system.windows.removeAll { $0.id == big }
    system.eventHandler?(.init(kind: .destroyed, windowID: big, processIdentifier: 900_022))
    #expect(readoptedCount() == 0)
}

/// A new window is adopted again only once. When it still refuses its pane
/// because nothing learned its minimum, the refusal is reported and
/// BetterTile does not keep adopting it.
@Test(.appTestApplication) @MainActor func aNewWindowThatRefusesAgainIsReportedNotAdoptedForever() async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let peer = WindowID(rawValue: "peer")
    system.windows.append(WindowSnapshot(
        id: peer, processIdentifier: 900_041, title: "Peer",
        frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: system.mainDisplay.id
    ))
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.configuration.defaultTabbedPreset = .columns
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 2 })
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.move(peer, pane: right, index: nil))
    try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == peer })
    model.performTabbed(.select(system.windows[0].id))
    await system.advance(by: .milliseconds(300))

    let stubborn = WindowID(rawValue: "stubborn")
    system.windows.append(WindowSnapshot(
        id: stubborn, processIdentifier: 900_042, title: "Stubborn",
        frame: BTRect(x: 20, y: 100, width: 960, height: 500), displayID: system.mainDisplay.id
    ))
    // It refuses anything narrower, and nothing records that as a minimum.
    system.enforcedMinimumWidths[stubborn] = 960
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: stubborn, processIdentifier: 900_042))

    #expect(await system.waitFor(timeout: .seconds(3)) { model.lastActionFeedback?.message == "Window refused this size" })
    let writes = system.frameWriteCounts[stubborn, default: 0]
    await system.advance(by: .milliseconds(800))
    #expect(system.frameWriteCounts[stubborn, default: 0] == writes)
    #expect(model.activeTabbedState?.windowIDs.contains(stubborn) != true)
}

/// A Tabbed desktop in One Pane with a small window, ready for arrivals.
@MainActor
private func onePaneFixture() async throws -> (FakeAppWindowSystem, BetterTileModel) {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let model = makeModel(system: system)
    model.configuration.defaultTabbedPreset = .single
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 1 })
    await system.advance(by: .milliseconds(300))
    return (system, model)
}

/// A window whose learned minimum is taller than the work area below the
/// tab strip, so it floats automatically on arrival.
@MainActor
private func addFalselyMeasuredWindow(_ name: String, pid: Int32, to system: FakeAppWindowSystem) -> WindowID {
    let id = WindowID(rawValue: name)
    var window = WindowSnapshot(id: id, processIdentifier: pid, bundleIdentifier: "com.example.\(name)",
                                title: name.capitalized, frame: BTRect(x: 100, y: 5, width: 600, height: 790),
                                displayID: system.mainDisplay.id)
    window.constraints.minimumSize = BTSize(width: 600, height: 790)
    window.constraints.minimumSizeSource = .learned
    system.windows.append(window)
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: id, processIdentifier: pid))
    return id
}

/// Repair Tabbed returns windows that floated on their own: it reads them
/// again and adopts them. A window the user floated stays floating. The pill
/// counts the returned windows.
@Test(.appTestApplication) @MainActor func repairTabbedReturnsAutomaticFloatsAndKeepsUserFloats() async throws {
    let (system, model) = try await onePaneFixture()
    defer { model.shutdown() }
    model.tabbedAutomaticFloatRetryDelay = .seconds(60)
    let user = WindowID(rawValue: "user")
    system.windows.append(WindowSnapshot(id: user, processIdentifier: 930_001, title: "User",
                                         frame: BTRect(x: 50, y: 50, width: 400, height: 300), displayID: system.mainDisplay.id))
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: user, processIdentifier: 930_001))
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.contains(user) == true })
    await system.advance(by: .milliseconds(300))
    model.performTabbed(.float(user))
    try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(user) == true })
    await system.advance(by: .milliseconds(300))
    let tall = addFalselyMeasuredWindow("tall", pid: 930_002, to: system)
    try #require(await system.waitFor { model.activeTabbedState?.automaticallyFloatingWindowIDs == [tall] })
    try #require(await system.waitFor { model.lastActionFeedback?.message.hasSuffix("is floating") == true })
    await system.advance(by: .milliseconds(300))
    // The application now reports a smaller minimum.
    let index = try #require(system.windows.firstIndex { $0.id == tall })
    system.windows[index].constraints = WindowConstraints()

    model.performTabbed(.repair)

    #expect(await system.waitFor { model.activeTabbedState?.windowIDs.contains(tall) == true })
    #expect(model.activeTabbedState?.floatingWindowIDs == [user])
    #expect(model.activeTabbedState?.automaticallyFloatingWindowIDs.isEmpty == true)
    #expect(await system.waitFor { model.lastActionFeedback?.message == "1 window returned to a pane" })
}

/// An automatic float is checked again once, a moment after its placement
/// settles, with a fresh snapshot. An application that was busy, or that
/// applied its size late, then gets a pane without a repair.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func anAutomaticFloatIsCheckedAgainOnce(held: Bool) async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.tabbedClock = system.clock
    model.configuration.defaultTabbedPreset = .single
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { !model.hasPendingTabbedPlacement })
    model.tabbedAutomaticFloatRetryDelay = .seconds(1)
    let tall = addFalselyMeasuredWindow("tall", pid: 930_011, to: system)
    try #require(await system.waitFor { model.activeTabbedState?.automaticallyFloatingWindowIDs == [tall] && !model.hasPendingTabbedPlacement })
    let index = try #require(system.windows.firstIndex { $0.id == tall })
    system.windows[index].constraints = WindowConstraints()
    if held {
        model.handleDisplayChange(.displayReconfigurationBegan)
        let writes = system.frameWriteCounts
        await system.advance(by: .seconds(3))
        #expect(system.frameWriteCounts == writes)
        #expect(model.tabbedAutomaticFloatChecksRun == 0)
        #expect(model.tabbedAutomaticFloatChecksGivenUp == 0)
        model.handleDisplayChange(.displayReconfigurationEnded)
    }
    #expect(await system.waitFor(timeout: .seconds(5)) { model.activeTabbedState?.windowIDs.contains(tall) == true && !model.hasPendingTabbedPlacement })
    #expect(model.activeTabbedState?.floatingWindowIDs.isEmpty == true)
    #expect(model.tabbedAutomaticFloatChecksRun == 1)
    await system.advance(by: .seconds(3))
    #expect(model.tabbedAutomaticFloatChecksRun == 1)
}

/// Selecting a hidden tab that is larger than its pane grows the pane when
/// the other pane can give the room. When the other windows have since grown
/// and it cannot, the pill names the problem and the previous selection
/// stays; nothing overlaps.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func selectingALargeHiddenTabGrowsItsPaneOrKeepsTheSelection(impossible: Bool) async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let peer = WindowID(rawValue: "peer")
    system.windows.append(WindowSnapshot(id: peer, processIdentifier: 930_401, title: "Peer",
        frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: system.mainDisplay.id))
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.configuration.defaultTabbedPreset = .columns
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 2 })
    let right = try #require(model.activeTabbedState?.panes[1].id)
    model.performTabbed(.move(peer, pane: right, index: nil))
    try #require(await system.waitFor { model.activeTabbedState?.panes[1].selected == peer })
    let first = system.windows[0].id
    model.performTabbed(.select(first))
    await system.advance(by: .milliseconds(300))
    let wide = WindowID(rawValue: "wide")
    var window = WindowSnapshot(id: wide, processIdentifier: 930_402, title: "Wide",
        frame: BTRect(x: 100, y: 100, width: 700, height: 500), displayID: system.mainDisplay.id)
    window.constraints.minimumSize = BTSize(width: 700, height: 300)
    system.windows.append(window)
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: wide, processIdentifier: 930_402))
    // It fits the active pane once the divider moves, so it arrives
    // selected; showing the other tab again hides it.
    try #require(await system.waitFor { model.activeTabbedState?.panes[0].selected == wide })
    await system.advance(by: .milliseconds(300))
    model.performTabbed(.select(first))
    try #require(await system.waitFor { model.activeTabbedState?.hiddenWindowIDs.contains(wide) == true })
    #expect(model.activeTabbedState?.pane(containing: wide)?.id == model.activeTabbedState?.panes[0].id)
    await system.advance(by: .milliseconds(300))
    if impossible {
        for index in system.windows.indices where system.windows[index].id != wide {
            system.windows[index].constraints.minimumSize = BTSize(width: 400, height: 80)
        }
    }

    model.performTabbed(.select(wide))

    if impossible {
        #expect(await system.waitFor { model.lastActionFeedback?.message.hasSuffix("doesn’t fit here") == true },
                "\(model.lastActionFeedback as Any)")
        #expect(model.activeTabbedState?.panes[0].selected == first)
    } else {
        #expect(await system.waitFor { model.activeTabbedState?.panes[0].selected == wide })
        let frames = try #require(model.activeTabbedState?.frames(in: system.mainDisplay.visibleFrame))
        #expect((frames[model.activeTabbedState!.panes[0].id]?.size.width ?? 0) >= 700)
        let shown = [wide, peer].compactMap { id in system.windows.first { $0.id == id }?.frame }
        #expect(shown.count == 2 && (shown[0].maxX <= shown[1].minX || shown[1].maxX <= shown[0].minX), "\(shown)")
    }
}

/// A window whose only large minimum is its application's seed plans
/// without that seed: it joins as the selected tab, and stays selectable,
/// because the write shows its real minimum.
@Test(.appTestApplication) @MainActor func aWindowWithALargeSeedJoinsAndStaysSelectable() async throws {
    let (system, model) = try await onePaneFixture()
    defer { model.shutdown() }
    let first = try #require(system.windows.first?.id)
    let seeded = WindowID(rawValue: "seeded")
    var window = WindowSnapshot(id: seeded, processIdentifier: 930_501, title: "Seeded",
        frame: BTRect(x: 100, y: 5, width: 600, height: 790), displayID: system.mainDisplay.id)
    window.constraints.minimumSize = BTSize(width: 600, height: 790)
    window.constraints.minimumSizeSource = .seed
    system.windows.append(window)
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: seeded, processIdentifier: 930_501))
    let content = TabbedLayoutState.contentFrame(system.mainDisplay.visibleFrame)
    #expect(await system.waitFor { model.activeTabbedState?.activeWindowID == seeded })
    #expect(await system.waitFor { system.windows.first { $0.id == seeded }?.frame == content })
    await system.advance(by: .milliseconds(300))

    model.performTabbed(.select(first))
    try #require(await system.waitFor { model.activeTabbedState?.hiddenWindowIDs.contains(seeded) == true })
    await system.advance(by: .milliseconds(300))
    model.performTabbed(.select(seeded))

    #expect(await system.waitFor { model.activeTabbedState?.activeWindowID == seeded }, "\(model.lastActionFeedback as Any)")
    #expect(await system.waitFor { system.windows.first { $0.id == seeded }?.frame == content })
}

/// Leaving Tabbed for Bento hands Tabbed's automatic floats to Bento as its
/// own, so Bento offers them a pane; Bento panes have no tab strip.
@Test(.appTestApplication) @MainActor func leavingForBentoHandsAutomaticFloatsToBento() async throws {
    let (system, model) = try await onePaneFixture()
    defer { model.shutdown() }
    model.tabbedAutomaticFloatRetryDelay = .seconds(60)
    let tall = addFalselyMeasuredWindow("tall", pid: 930_701, to: system)
    try #require(await system.waitFor { model.activeTabbedState?.automaticallyFloatingWindowIDs == [tall] })
    await system.advance(by: .milliseconds(300))

    model.setActiveMode(.bento)
    await system.advance(by: .milliseconds(300))
    // The next desktop sweep offers Bento's own floats a pane.
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: tall, processIdentifier: 930_701))

    // Bento tiles it beside the other window, at least as tall as its minimum.
    #expect(await system.waitFor {
        guard let frame = system.windows.first(where: { $0.id == tall })?.frame,
              let other = system.windows.first(where: { $0.id != tall })?.frame else { return false }
        return frame.origin != BTPoint(x: 100, y: 5) && frame.size.height >= 790
            && (frame.maxX <= other.minX || other.maxX <= frame.minX)
    }, "\(system.windows.map(\.frame))")
}

/// A window 950 pt wide at least: too wide for a pane beside another, but
/// not for the 1000-pt work area.
@MainActor
private func addWideWindow(_ name: String, pid: Int32, to system: FakeAppWindowSystem) -> WindowID {
    let id = WindowID(rawValue: name)
    var window = WindowSnapshot(id: id, processIdentifier: pid, title: name.capitalized,
                                frame: BTRect(x: 20, y: 100, width: 950, height: 500), displayID: system.mainDisplay.id)
    window.constraints.minimumSize = BTSize(width: 950, height: 300)
    system.windows.append(window)
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: id, processIdentifier: pid))
    return id
}

/// Changing the layout to One Pane makes room for an automatic float, so it
/// returns without a repair. Applying a layout focuses the pane's tab, so the
/// float joins behind it as a hidden tab and focus stays; when the float
/// itself keeps focus, it becomes the selected tab. A window the user
/// floated stays floating.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func changingToOnePaneReturnsAnAutomaticFloatAndKeepsUserFloats(floatIsFocused: Bool) async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let model = makeModel(system: system)
    defer { model.shutdown() }
    // The one later check must not be what brings it in.
    model.tabbedAutomaticFloatRetryDelay = .seconds(60)
    model.configuration.defaultTabbedPreset = .columns
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 1 })
    let user = WindowID(rawValue: "user")
    system.windows.append(WindowSnapshot(id: user, processIdentifier: 931_001, title: "User",
                                         frame: BTRect(x: 50, y: 50, width: 400, height: 300), displayID: system.mainDisplay.id))
    system.eventHandler?(WindowSystemEvent(kind: .created, windowID: user, processIdentifier: 931_001))
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.contains(user) == true })
    await system.advance(by: .milliseconds(300))
    model.performTabbed(.float(user))
    try #require(await system.waitFor { model.activeTabbedState?.floatingWindowIDs.contains(user) == true })
    await system.advance(by: .milliseconds(300))
    let wide = addWideWindow("wide", pid: 931_002, to: system)
    try #require(await system.waitFor { model.activeTabbedState?.automaticallyFloatingWindowIDs == [wide] })
    await system.advance(by: .milliseconds(300))

    let shown = system.windows[0].id
    if floatIsFocused {
        system.focusedID = wide
        system.acceptsFocusRequests = false
    }

    model.performTabbed(.preset(.single))

    #expect(await system.waitFor { model.activeTabbedState?.pane(containing: wide) != nil },
            "\(model.activeTabbedState?.panes.map(\.tabs) as Any)")
    #expect(model.activeTabbedState?.floatingWindowIDs == [user])
    if !floatIsFocused {
        await system.advance(by: .milliseconds(300))
        #expect(model.activeTabbedState?.panes.first?.selected == shown)
        #expect(system.focusedID == shown)
    } else {
        #expect(model.activeTabbedState?.panes.first?.selected == wide)
        let content = TabbedLayoutState.contentFrame(system.mainDisplay.visibleFrame)
        #expect(await system.waitFor { system.windows.first { $0.id == wide }?.frame == content })
    }
}

/// Once the automatic float has used its retry, the wider work area
/// must trigger a new check even if one display read missed this Space.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func aLargerWorkAreaAfterASpaceChangeReturnsAnAutomaticFloat(firstDisplayReadOmitsDisplay: Bool) async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    let displayID = system.mainDisplay.id
    let space = NativeSpaceID(rawValue: 1)
    system.availableDisplays[0].visibleFrame.size.width = 800
    system.desktopObservation = NativeDesktopObservation(
        currentSpaceByDisplay: [displayID: space],
        knownSpacesByDisplay: [displayID: [space]],
        windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, [space]) })
    )
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.tabbedClock = system.clock
    model.configuration.defaultTabbedPreset = .single
    model.setActiveMode(.tabbed)
    try #require(await system.waitFor { model.activeTabbedState?.windowIDs.count == 1 && !model.hasPendingTabbedPlacement })
    model.tabbedAutomaticFloatRetryDelay = .seconds(1)
    system.desktopObservation?.windowMembership[WindowID(rawValue: "wide")] = [space]
    let wide = addWideWindow("wide", pid: 931_251, to: system)
    try #require(await system.waitFor {
        model.activeTabbedState?.automaticallyFloatingWindowIDs == [wide] && !model.hasPendingTabbedPlacement
    })
    // The one later check runs while the work area is still too small.
    try #require(await system.waitFor(timeout: .seconds(5)) { model.tabbedAutomaticFloatChecksRun == 1 })
    await system.advance(by: .seconds(1))
    try #require(model.tabbedAutomaticFloatChecksRun == 1)
    try #require(model.activeTabbedState?.automaticallyFloatingWindowIDs == [wide])
    let session = try #require(storedSession(model, displayID))
    try #require(session.nativeSpaceID == space)

    system.focusedID = wide
    system.availableDisplays[0].visibleFrame.size.width = 1000
    if firstDisplayReadOmitsDisplay { system.omitDisplayForOneRead(displayID) }
    model.beginActiveSpaceStabilization()
    // The second read restores the missing display during the same pass.
    #expect(system.onDisplays == nil)
    #expect(system.availableDisplays.map(\.id) == [displayID])

    #expect(await system.waitFor(timeout: .seconds(5)) {
        model.activeTabbedState?.panes.first?.selected == wide && !model.hasPendingTabbedPlacement
    }, "\(model.activeTabbedState?.panes.map(\.tabs) as Any)")
    #expect(model.activeTabbedState?.floatingWindowIDs.isEmpty == true)
    #expect(storedSession(model, displayID)?.id == session.id)
    let content = TabbedLayoutState.contentFrame(system.availableDisplays[0].visibleFrame)
    #expect(system.windows.first { $0.id == wide }?.frame == content)
}

@MainActor
private func storedSession(_ model: BetterTileModel, _ displayID: DisplayID) -> LayoutSession? {
    let store = Mirror(reflecting: model).children.first { $0.label?.hasSuffix("sessionStore") == true }?.value
    return (store as? LayoutSessionStore)?.session(for: displayID)
}

