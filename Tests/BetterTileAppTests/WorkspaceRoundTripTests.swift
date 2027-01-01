// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Shows what macOS shows. An ordinary read returns only the windows of the current
/// desktops. The picker read adds the other desktops and minimized windows.
@MainActor final class ShownDesktopSystem: FakeAppWindowSystem {
    /// The windows from front to back. A new window opens in front.
    private var frontToBack: [WindowID] = []
    func bringToFront(_ id: WindowID) { frontToBack.removeAll { $0 == id }; frontToBack.insert(id, at: 0) }
    var frontWindow: WindowID? { stackingOrder(for: windows, excluding: [])?.first?.windowID }
    override func stackingOrder(for windows: [WindowSnapshot], excluding windowNumbers: Set<Int>) -> [TabbedStackEntry]? {
        for window in self.windows where !frontToBack.contains(window.id) { bringToFront(window.id) }
        let asked = Set(windows.map(\.id)), shown = Dictionary(uniqueKeysWithValues: shown(self.windows).map { ($0.id, $0.frame) })
        return frontToBack.compactMap { id in shown[id].map { .init(windowID: asked.contains(id) ? id : nil, frame: $0) } }
    }
    override func raiseWindow(_ id: WindowID, activate: Bool) throws {
        try super.raiseWindow(id, activate: activate)
        bringToFront(id)
        if activate { onFocus?(id) }
    }
    /// Focus mode minimizes windows itself. As in macOS, a window in the Dock is on no desktop.
    override func setMinimized(_ minimized: Bool, for windowID: WindowID) throws {
        let was = windows.first { $0.id == windowID }?.isMinimized
        try super.setMinimized(minimized, for: windowID)
        guard let index = windows.firstIndex(where: { $0.id == windowID }), windows[index].isMinimized == minimized, was != minimized else { return }
        windows[index].isFloating = minimized
        if minimized { minimizedMembership[windowID] = desktopObservation?.windowMembership[windowID] }
        desktopObservation?.windowMembership[windowID] = minimized ? nil : minimizedMembership.removeValue(forKey: windowID)
        let process = windows[index].processIdentifier
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.eventHandler?(.init(kind: minimized ? .minimized : .restored, windowID: windowID, processIdentifier: process))
        }
    }
    /// macOS says which window has the keyboard after every change.
    var onFocus: ((WindowID) -> Void)?
    /// A window that goes to another display is on the desktop that shows there.
    override func setFrame(_ frame: BTRect, knownCurrentFrame: BTRect?, for windowID: WindowID) throws {
        let before = windows.first { $0.id == windowID }?.displayID
        try super.setFrame(frame, knownCurrentFrame: knownCurrentFrame, for: windowID)
        guard let after = windows.first(where: { $0.id == windowID })?.displayID, after != before,
              let space = desktopObservation?.currentSpaceByDisplay[after] else { return }
        desktopObservation?.windowMembership[windowID] = [space]
    }

    /// Where the user goes now. macOS names a desktop only when it stands still, and shows its windows before that.
    /// The windows of the old desktop leave the screen at once when the new one is empty.
    var coming: [DisplayID: NativeSpaceID] = [:]
    /// A test sees a desktop without windows as macOS shows it: nothing tells whether another one comes.
    var showsEmptyDesktops = false
    /// The list of windows on screen can fail independently of the desktop observation.
    var missingMotionList = false
    /// These windows still have a desktop, but the normal window layer cannot show them.
    var aboveNormalLevel = Set<WindowID>()
    override func desktopMotion(checking departures: DesktopDepartureCheck?) -> [DisplayID: NativeDesktopMotion]? {
        guard !missingMotionList else { departures?.reset(); return nil }
        guard !coming.isEmpty || showsEmptyDesktops, let desktop = desktopObservation else { departures?.reset(); return [:] }
        let places = windows.filter {
            !$0.isMinimized && !$0.isHidden && !aboveNormalLevel.contains($0.id) && !keptClosedWindowIDs.contains($0.id)
        }.compactMap { desktop.windowMembership[$0.id] }
        var onScreen = Set(desktop.currentSpaceByDisplay.values)
        for (display, space) in coming {
            if places.contains([space]) { onScreen.insert(space) } else if let old = desktop.currentSpaceByDisplay[display] { onScreen.remove(old) }
        }
        let initial = desktop.motion(ofWindowsOnScreen: places.filter { !$0.isDisjoint(with: onScreen) })
        func missing(_ id: WindowID) -> Bool {
            !closedWindowIDs.contains(id) && !aboveNormalLevel.contains(id)
                && windows.contains { $0.id == id && !$0.isMinimized && !$0.isHidden }
        }
        let ignored = departures?.recheck(initial, on: desktop, missing: missing) { ids in
            ids.isSubset(of: keptClosedWindowIDs) && ids.isDisjoint(with: unreadableApplicationWindowIDs)
        } ?? []
        let motion = desktop.checkingForDepartures(initial) { !ignored.contains($0) && missing($0) }
        return showsEmptyDesktops ? motion : motion.filter { coming[$0.key] != nil }
    }

    /// Windows whose desktop macOS does not tell. Like macOS, this lists them only while they are on the screen.
    var unplaced: [WindowID: NativeSpaceID] = [:]
    private func shown(_ windows: [WindowSnapshot]) -> [WindowSnapshot] {
        (desktopObservation?.windowsOnCurrentSpaces(windows) ?? windows).filter { window in
            !window.isMinimized && !window.isHidden
                && unplaced[window.id].map { desktopObservation?.currentSpaceByDisplay.values.contains($0) == true } != false
        }
    }
    override func visibleWindows() throws -> [WindowSnapshot] { shown(try super.visibleWindows()) }
    override func visibleWindows(recoveringApplicationPIDs: inout Set<Int32>) throws -> [WindowSnapshot] {
        shown(try super.visibleWindows(recoveringApplicationPIDs: &recoveringApplicationPIDs))
    }
    override func cachedVisibleWindows(adding added: [WindowSnapshot]) -> [WindowSnapshot]? {
        super.cachedVisibleWindows(adding: added).map(shown)
    }
    override func cachedVisibleWindows(refreshing ids: Set<WindowID>) throws -> [WindowSnapshot]? {
        try super.cachedVisibleWindows(refreshing: ids).map(shown)
    }
    override func pickerWindows(includeRemote: Bool, app: String?) throws -> [WindowSnapshot] {
        lastPickerScope = (includeRemote, app)
        let local = try visibleWindows()
        guard let desktop = desktopObservation else { return local }
        let seen = Set(local.map(\.id)), showing = Set(desktop.currentSpaceByDisplay.values)
        return local + windows.filter { window in
            guard !seen.contains(window.id), !window.isHidden, closedWindowsAnswer || !keptClosedWindowIDs.contains(window.id) else { return false }
            if window.isMinimized { return true }
            guard let space = desktop.windowMembership[window.id]?.first, !showing.contains(space) else { return false }
            return includeRemote && !closedWindowIDs.contains(window.id)
        }
    }
}

/// Apps that run, and what they do when Restore asks for a window.
@MainActor final class WorldLauncher: PaneApplicationLaunching {
    unowned let world: DesktopWorld
    /// Apps that do not run. Every other app of the world does.
    var quit = Set<String>()
    /// Apps that macOS is still starting. They answer nothing.
    var starting = Set<String>()
    /// Apps that started a moment ago.
    var new = Set<String>()
    var started: [String: BetterTileClock.Instant] = [:]
    /// The same launch already showed a regular window.
    var hadWindow = Set<String>()
    var launchDate = Date(timeIntervalSinceReferenceDate: 12)
    var undated: StubRunningApplication?
    var onHiddenCheck: ((String) -> Void)?
    var duringMenu: (() -> Void)?
    var unreadWindows = Set<String>()
    var launches: [String] = []
    /// What an app does instead of opening a window on the desktop that shows.
    var opens: (String) -> Void
    init(_ world: DesktopWorld) {
        self.world = world
        opens = { [unowned world] app in world.open(String(app.split(separator: ".").last!)) }
    }
    private func instance(_ id: String) -> PaneApplicationInstance {
        if let undated, id == undated.bundleIdentifier { return .init(undated) }
        return .init(processIdentifier: world.pid(of: id), launchDate: launchDate)
    }
    func isHidden(_ application: ApplicationChoice) -> Bool {
        onHiddenCheck?(application.id)
        return world.system.windows.contains { $0.bundleIdentifier == application.id && $0.isHidden }
    }
    func setupOpening(for application: ApplicationChoice) -> SetupAppOpening? {
        if quit.contains(application.id) { return .start }
        if starting.contains(application.id) || unreadWindows.contains(application.id) { return nil }
        if let undated, application.id == undated.bundleIdentifier {
            return WorkspacePaneApplicationLauncher.setupOpening(for: application, matches: [undated], listed: [undated]) { pid in
                !self.world.system.windows.contains { $0.processIdentifier == pid }
            }
        }
        return world.system.windows.contains { $0.bundleIdentifier == application.id } ? nil : .reopen(instance(application.id))
    }
    func isStarting(_ application: ApplicationChoice) -> Bool { starting.contains(application.id) }
    func mayRestoreWindows(_ application: ApplicationChoice, hasWindow: Bool) -> Bool {
        guard let start = started[application.id] else { return new.contains(application.id) }
        return (hasWindow || !hadWindow.contains(application.id)) && world.model.clock.now - start < .seconds(WorkspacePaneApplicationLauncher.recentLaunch)
    }
    func isNew(_ application: ApplicationChoice) -> Bool {
        guard let start = started[application.id] else { return new.contains(application.id) }
        return world.model.clock.now - start < .seconds(WorkspacePaneApplicationLauncher.firstWindowGrace)
    }
    func runningApplicationBundleIdentifiers() -> Set<String> { [] }
    func runningInstances(of application: ApplicationChoice) -> [PaneApplicationInstance] {
        quit.contains(application.id) ? [] : [instance(application.id)]
    }
    func isAlive(_ instance: PaneApplicationInstance, of application: ApplicationChoice) -> Bool {
        if let undated, application.id == undated.bundleIdentifier {
            return WorkspacePaneApplicationLauncher.isAlive(instance, of: application, listed: { [undated] }, lookUp: { _ in undated })
        }
        return !quit.contains(application.id)
    }
    /// A reopen asks the running process for a window. Keep its process ID when the window appears.
    private(set) var reopening: [String: Int] = [:]
    func reopen(_ application: ApplicationChoice, instance: PaneApplicationInstance, activating: Bool, timeout: TimeInterval) async throws {
        reopening[application.id] = Int(instance.processIdentifier)
        defer { reopening[application.id] = nil }
        _ = try await launch(application)
    }
    func launch(_ application: ApplicationChoice) async throws -> PaneApplicationInstance {
        launches.append(application.id)
        quit.remove(application.id)
        opens(application.id)
        return instance(application.id)
    }
}

/// Desktops where a password field has the keyboard as soon as they show.
@MainActor final class PasswordFields {
    var desktops = Set<UInt64>()
    /// Another app has Secure Input on the whole time, and nothing can end that.
    var stay = false
    /// The field of the desktop that shows has let go of the keyboard.
    var letGo = false
    var shown: UInt64 = 1 { didSet { letGo = false } }
    var isActive: Bool { stay || desktops.contains(shown) && !letGo }
}

/// One display with four desktops. The windows of a desktop that does not show stay as they were.
/// A second display can have the desktops 5 and 6.
@MainActor final class DesktopWorld {
    let root: URL
    let defaults: MemoryDefaults
    let system = ShownDesktopSystem(manualClock: ManualClock())
    let model: BetterTileModel
    let runtime: WorkspaceRuntime
    let passwords = PasswordFields()
    var visits = [UInt64]()
    /// Windows that Restore took along to another desktop.
    var carried = [WindowID]()
    var newWindows = [String]()
    var prompts = [WorkspacePrompt]()
    /// What the user chooses in every question.
    var answer = NSApplication.ModalResponse.alertFirstButtonReturn
    /// Runs while a question is open.
    var onPrompt: (() -> Void)?
    /// Windows that macOS does not let go.
    var stuck = Set<WindowID>()
    /// The windows that Restore tried to take along, and whether it asked for the other shortcuts.
    var carryTries = [(window: WindowID, usesOther: Bool)]()
    /// Only this kind of shortcut takes a window along. Nil for both.
    var workingShortcuts: Bool?
    /// Windows that do not come out of the Dock.
    var docked = Set<WindowID>()
    /// Everything that the notice said.
    var said = [String]()
    /// How often the user clicks while a window is on its way.
    var carryClicks = 0
    var onCarry: (() -> Void)?
    var staysFullScreen = false
    var fullScreenTries = 0
    /// The desktop that macOS shows after a full-screen app.
    var besideFullScreen: UInt64 = 1
    /// Desktops that macOS does not show.
    var closedDesktops = Set<UInt64>()
    var onVisit: ((UInt64) -> Void)?
    /// Visits that macOS does not follow. The first one of a command is 1.
    var refusedVisits = Set<Int>()
    /// The visits that a click of the user stops, by their number.
    var stoppedVisits = Set<Int>()
    var visitTries = 0
    /// How many carries macOS still ignores.
    var refusedCarries = 0
    /// Runs at every pause of a command.
    var onPause: (() async -> Void)?
    /// The user clicks while this is above zero. Each look counts it down.
    var clicks = 0
    /// Runs before every look for input of the user.
    var onLook: (() -> Void)?
    /// When a visit pressed its keys. macOS counts them as input too.
    private var ownKeys: TimeInterval = 0
    private var hidden: (desktops: NativeDesktopObservation, pauses: Int)?
    /// macOS answers no question about desktops for some time.
    func hideDesktops(pauses: Int) {
        hidden = system.desktopObservation.map { ($0, pauses) }
        system.desktopObservation = nil
    }
    lazy var launcher = WorldLauncher(self)
    private var serial = 0
    var screen: DisplaySnapshot { system.availableDisplays[0] }

    /// - Parameter earlier: BetterTile quit in that world and starts again here. No window is open yet.
    init(mode: LayoutMode, after earlier: DesktopWorld? = nil, twoDisplays: Bool = false) throws {
        root = earlier?.root ?? FileManager.default.temporaryDirectory.appendingPathComponent("RoundTrip-" + UUID().uuidString)
        defaults = earlier?.defaults ?? MemoryDefaults()
        earlier?.model.shutdown()
        serial = earlier?.serial ?? 0
        system.drivesPolicyDeadlines = true
        system.simulatesNativeClassification = true
        system.windows = []
        var display = system.mainDisplay
        display.persistentIdentifier = earlier?.screen.persistentIdentifier ?? UUID().uuidString
        system.availableDisplays = [display]
        let spaces = (1...4).map { NativeSpaceID(rawValue: $0) }
        var desktop = NativeDesktopObservation(currentSpaceByDisplay: [display.id: spaces[0]],
                                               knownSpacesByDisplay: [display.id: Set(spaces)], windowMembership: [:])
        desktop.desktopOrder = [display.id: spaces]
        if twoDisplays {
            var other = display
            other.id = .init(rawValue: "other"); other.persistentIdentifier = UUID().uuidString
            other.frame.origin.x += display.frame.size.width; other.visibleFrame.origin.x += display.frame.size.width
            system.availableDisplays.append(other)
            let spaces = [NativeSpaceID(rawValue: 5), NativeSpaceID(rawValue: 6)]
            desktop.currentSpaceByDisplay[other.id] = spaces[0]
            desktop.knownSpacesByDisplay[other.id] = Set(spaces)
            desktop.desktopOrder[other.id] = spaces
        }
        system.desktopObservation = desktop
        system.pickerBindingRevision = 1
        model = makeOffscreenModel(store: ConfigurationStore(fileURL: root.appendingPathComponent("config.json")),
                                   system: system, startRuntime: false, shortcutMonitor: FakeSavedLayoutHotKeys().monitor)
        model.configuration.defaultLayoutMode = mode
        model.primaryButtonIsPressed = { false }
        runtime = WorkspaceRuntime(model: model, defaults: defaults,
                                   store: WorkspaceStore(url: root.appendingPathComponent("Workspaces.json")),
                                   panels: WorkspacePanels(present: { _ in true }, switcherArea: { _ in .init(x: -900, y: 0, width: 800, height: 600) }, observeClicks: { _ in {} }),
                                   secureInputEnabled: { [passwords] in passwords.isActive })
        runtime.canStepToDesktop = { _ in true }
        runtime.visitInputIsQuiet = { _ in true }
        // This world starts at rest. Tests that send keys supply their own event times.
        runtime.secondsSinceKeyDown = { .infinity }
        // No test opens a real dialog. It would wait on the screen for an answer.
        runtime.presentDialog = { Issue.record("Unexpected dialog: \($0.title)"); return .cancel }
        system.onFocus = { [unowned self] in send(.focused, $0) }
        let folder = root
        model.savedLayoutApplier?.observesKeyboard = false
        model.savedLayoutApplier?.application = { id in
            ApplicationChoice(bundleIdentifier: id, name: String(id.split(separator: ".").last!), url: folder.appendingPathComponent(id + ".app"))
        }
    }

    func close() { model.shutdown(); try? FileManager.default.removeItem(at: root) }

    @discardableResult func add(_ app: String, on space: UInt64, _ frame: BTRect? = nil, minimum: BTSize? = nil, process: Int? = nil) -> WindowID {
        serial += 1
        let process = process ?? 100 + serial
        let id = WindowID(rawValue: "\(process):\(serial)"), display = display(of: space)
        var window = WindowSnapshot(id: id, processIdentifier: Int32(process), bundleIdentifier: "com.example." + app, title: "",
            frame: frame ?? .init(x: display.frame.minX + 120 + Double(serial) * 20, y: 80, width: 520, height: 460),
            displayID: display.id, constraints: .init(isMovable: true, isResizable: true))
        if let minimum { window.constraints.minimumSize = minimum }
        system.windows.append(window)
        system.desktopObservation?.windowMembership[id] = [.init(rawValue: space)]
        return id
    }

    /// From here on macOS does not tell the desktop of this window.
    func unplace(_ id: WindowID) {
        system.unplaced[id] = system.desktopObservation?.windowMembership.removeValue(forKey: id)?.first
    }
    /// macOS tells the desktop of this window again.
    func name(_ id: WindowID) {
        if let space = system.unplaced.removeValue(forKey: id) { system.desktopObservation?.windowMembership[id] = [space] }
    }

    var current: UInt64 { shown(on: screen.id) }
    func shown(on display: DisplayID) -> UInt64 { system.desktopObservation!.currentSpace(on: display)!.rawValue }
    func display(of space: UInt64) -> DisplaySnapshot {
        system.availableDisplays.first { system.desktopObservation?.desktopOrder[$0.id]?.contains(.init(rawValue: space)) == true } ?? screen
    }
    func pid(of app: String) -> Int32 { system.windows.first { $0.bundleIdentifier == app }?.processIdentifier ?? 900 }
    /// The desktop of a window. Nil when it is minimized or hidden.
    func place(_ id: WindowID) -> UInt64? {
        guard system.windows.first(where: { $0.id == id }).map({ !$0.isMinimized && !$0.isHidden }) == true else { return nil }
        return system.desktopObservation?.windowMembership[id]?.first?.rawValue
    }
    func edit(_ id: WindowID, _ change: (inout WindowSnapshot) -> Void) {
        if let index = system.windows.firstIndex(where: { $0.id == id }) { change(&system.windows[index]) }
    }
    /// The user moves a window to another desktop, as in Mission Control.
    func move(_ id: WindowID, to space: UInt64) async {
        system.desktopObservation?.windowMembership[id] = [.init(rawValue: space)]
        await tour()
    }
    func resize(_ size: BTSize) async {
        system.availableDisplays[0].frame = .init(x: 0, y: 0, width: size.width, height: size.height)
        system.availableDisplays[0].visibleFrame = system.availableDisplays[0].frame
        model.handleDisplayReconfiguration([.beginConfigurationFlag])
        model.handleDisplayReconfiguration([.setModeFlag])
        await settle(5)
    }

    func minimize(_ id: WindowID) {
        system.minimizedMembership[id] = system.desktopObservation?.windowMembership[id]
        system.desktopObservation?.windowMembership[id] = nil
        // macOS calls a minimized window a dialog until it is open again.
        edit(id) { $0.isMinimized = true; $0.isFloating = true }
        send(.minimized, id)
    }

    func remove(_ id: WindowID) {
        system.windows.removeAll { $0.id == id }
        system.desktopObservation?.windowMembership[id] = nil
        send(.destroyed, id)
    }

    func send(_ kind: WindowSystemEvent.Kind, _ id: WindowID) {
        system.eventHandler?(.init(kind: kind, windowID: id, processIdentifier: Int32(id.rawValue.split(separator: ":")[0])!))
    }

    func frame(_ id: WindowID) -> BTRect? { system.windows.first { $0.id == id }?.frame }

    func session(_ space: UInt64) -> LayoutSession? {
        model.desktopBarSessions(on: display(of: space).id).first { $0.nativeSpaceID?.rawValue == space }
    }

    func settle(_ seconds: Int = 2) async {
        for _ in 0..<(seconds * 10) { await system.advance(by: .milliseconds(100)) }
    }

    @discardableResult func go(to space: UInt64) async -> Bool {
        let display = display(of: space).id
        system.desktopObservation?.currentSpaceByDisplay[display] = .init(rawValue: space)
        passwords.shown = space
        system.focusedID = system.frontWindow
        model.beginActiveSpaceStabilization()
        await system.advance(by: .milliseconds(350))
        guard await system.waitFor({ !self.model.isStabilizingSpace }) else { return false }
        if let front = system.focusedID { send(.focused, front) }
        return true
    }

    /// The user goes to another desktop. The next choice comes before macOS names it.
    func leave(for space: UInt64) { system.coming[display(of: space).id] = .init(rawValue: space) }
    /// The desktop of `leave(for:)` stands still.
    func arrive(after time: Duration = .milliseconds(600)) async {
        let passed = time / .milliseconds(100)
        for _ in 0..<Int(passed) { await system.advance(by: .milliseconds(100)) }
        let coming = system.coming
        system.coming = [:]
        // The notice of macOS comes a little after the name.
        for (display, space) in coming { system.desktopObservation?.currentSpaceByDisplay[display] = space }
        for _ in 0..<2 { await system.advance(by: .milliseconds(100)) }
        for space in coming.values { await go(to: space.rawValue) }
    }

    func renumberDesktops(by step: UInt64) {
        func new(_ space: NativeSpaceID) -> NativeSpaceID { .init(rawValue: space.rawValue + step) }
        guard var desktop = system.desktopObservation else { return }
        desktop.currentSpaceByDisplay = desktop.currentSpaceByDisplay.mapValues(new)
        desktop.knownSpacesByDisplay = desktop.knownSpacesByDisplay.mapValues { Set($0.map(new)) }
        desktop.desktopOrder = desktop.desktopOrder.mapValues { $0.map(new) }
        desktop.windowMembership = desktop.windowMembership.mapValues { Set($0.map(new)) }
        system.desktopObservation = desktop
    }

    /// An app opens a window on the desktop that shows, and comes to the front.
    func open(_ app: String) {
        let id = add(app, on: current, process: launcher.reopening["com.example." + app])
        send(.created, id)
        system.focusedID = id
        send(.focused, id)
    }

    func click(_ id: WindowID) async {
        system.bringToFront(id)
        system.focusedID = id
        send(.focused, id)
        await settle(1)
    }

    /// The user makes one window of an Adaptive desktop large, and the others go to the Dock. After a double click on
    /// the title bar, macOS makes the window large itself.
    func startFocusMode(_ id: WindowID, by way: String = "shortcut") async {
        await click(id)
        switch way {
        case "drag":
            #expect(model.beginBentoDrag(displayID: screen.id, sourceID: id))
            edit(id) { $0.frame.origin = .init(x: 300, y: 10) }
            model.finishBentoDrag(displayID: screen.id, sourceID: id, outcome: .snap(action: .maximize, frame: screen.visibleFrame))
        case "title bar":
            edit(id) { $0.frame = screen.visibleFrame }
            send(.moved, id); send(.resized, id)
        default: model.perform(.maximize)
        }
        await settle()
    }

    /// These windows need some time to leave the Dock.
    func leaveTheDockLate(_ ids: [WindowID], after delay: Duration) {
        system.slowRestoreIDs = Set(ids)
        Task { [system] in
            try? await system.manualClock?.sleep(for: delay)
            system.slowRestoreIDs = []
            for id in ids { try? system.setMinimized(false, for: id) }
        }
    }

    /// macOS often says once more which window has the keyboard.
    func repeatFocus() async {
        if let id = system.focusedID { send(.focused, id) }
        await settle()
    }

    /// The tabs of each pane from left to right, with a star at the one in front.
    func tabs(_ space: UInt64) -> [[String]] {
        session(space)?.tabbedState?.panes.map { pane in pane.tabs.map { $0.rawValue + ($0 == pane.selected ? "*" : "") } } ?? []
    }

    /// The user looks at every desktop and ends on the first.
    func tour() async {
        for space in (system.availableDisplays.count > 1 ? [6, 5] : []) + [UInt64(2), 3, 4, 1] { await go(to: space); await settle() }
    }

    /// Give the preview the app identities of offscreen windows too.
    /// The fake window system otherwise reports only the visible windows.
    func identifyAllWindows(for applier: SavedLayoutApplier) {
        let read = applier.snapshot
        applier.snapshot = { [unowned self] in
            var state = try read()
            state.knownWindows = system.windows
            return state
        }
    }

    /// The user applies a Saved Layout to the desktop that shows. Returns its result.
    /// - Parameter named: The caller names the desktop, as the Desktop Bar and Settings do.
    func apply(_ document: SavedLayoutDocument, named: Bool = false) async throws -> SavedLayoutRun {
        visits = []; carried = []; newWindows = []; prompts = []; launcher.launches = []
        let applier = try #require(model.savedLayoutApplier), before = applier.lastRun?.date
        runtime.applyActions = { [unowned self] in actions }
        runtime.applyLauncher = { [unowned self] in launcher }
        applier.start(document, displayID: screen.id, requiring: named ? .init(displayID: screen.id, spaceID: .init(rawValue: current)) : nil)
        _ = await system.waitFor(timeout: .seconds(600)) { !applier.isBusy && applier.lastRun?.date != before }
        return try #require(applier.lastRun)
    }
    /// Panes side by side, one for each app.
    static func columns(_ apps: String...) -> SavedLayoutDocument {
        var document = SavedLayoutDocument(name: "Work", mode: .bento)
        document.slots = apps.enumerated().map { .init(id: "pane-\($0)", prefer: $1.split(separator: "|").map { .app("com.example." + $0) }) }
        document.layout = .split(axis: .vertical, ratios: apps.map { _ in 1 / Double(apps.count) }, children: document.slots.map { .slot($0.id) })
        return document
    }

    /// A Manual layout with a window in each half of the display.
    static func halves(_ apps: String...) -> SavedLayoutDocument {
        var document = SavedLayoutDocument(name: "Work", mode: .manual)
        document.slots = apps.enumerated().map { .init(id: "pane-\($0)", prefer: [.app("com.example." + $1)]) }
        document.windows = [0, 1].map { .init(slot: "pane-\($0)", rect: .init(x: Double($0) / 2, y: 0, width: 0.5, height: 1)) }
        return document
    }

    /// Tabbed panes side by side. Each one lists the apps of its tabs, and the first is in front.
    static func panes(_ panes: [String]...) -> SavedLayoutDocument {
        var document = SavedLayoutDocument(name: "Work", mode: .tabbed)
        for (index, apps) in panes.enumerated() {
            let slots = apps.map { SavedLayoutSlot(id: "\(index)-\($0)", prefer: [.app("com.example." + $0)]) }
            document.slots += slots
            document.groups.append(.init(id: "group-\(index)", slots: slots.map(\.id), selected: slots[0].id))
        }
        let groups = document.groups.map { SavedLayoutNode.group($0.id) }
        document.layout = groups.count == 1 ? groups[0] : .split(axis: .vertical, ratios: groups.map { _ in 1 / Double(groups.count) }, children: groups)
        return document
    }

    var actions: WorkspaceRestoration.Actions {
        var result = WorkspaceRestoration.Actions(runtime: runtime)
        result.inputIsQuiet = { [self] since in
            onLook?()
            guard !passwords.isActive else { return false }
            guard clicks > 0 else { return since >= ownKeys }
            clicks -= 1
            return false
        }
        result.wait = { [self] delay in
            try Task.checkCancellation()
            hidden?.pauses -= 1
            if let text = runtime.setup.progress, said.last != text { said.append(text) }
            if let shown = hidden, shown.pauses <= 0 { (system.desktopObservation, hidden) = (shown.desktops, nil) }
            await system.advance(by: delay)
            await onPause?()
        }
        result.present = { [self] in prompts.append($0); onPrompt?(); return answer }
        result.wasStopped = { [self] in stoppedVisits.contains(visitTries) }
        result.visit = { [self] from, space, stamp, _ in
            visitTries += 1
            guard !stoppedVisits.contains(visitTries) else { return nil }
            guard !closedDesktops.contains(space.rawValue), !refusedVisits.contains(visitTries) else { ownKeys = ProcessInfo.processInfo.systemUptime; return nil } // real-time: the stamp that a visit compares user input with
            visits.append(space.rawValue)
            onVisit?(space.rawValue)
            guard !Task.isCancelled else { return nil }
            runtime.noteStep(on: from.displayID, from: from.spaceID, to: space)
            return await arrive(from, space, stamp)
        }
        result.carry = { [self] id, from, space, stamp, steps, allowed in
            guard allowed() else { return .interrupted }
            carryTries.append((id, steps))
            // The window that is held by its title bar gets the keyboard.
            system.bringToFront(id)
            system.focusedID = id
            send(.focused, id)
            if refusedCarries > 0 { refusedCarries -= 1; return .refused }
            guard !stuck.contains(id), place(id) == from.spaceID.rawValue, from.spaceID.rawValue == shown(on: from.displayID), workingShortcuts.map({ $0 == steps }) != false else { return .refused }
            onCarry?()
            if carryClicks > 0 { carryClicks -= 1; return .interrupted }
            guard allowed() else { return .interrupted }
            carried.append(id)
            system.desktopObservation?.windowMembership[id] = [space]
            runtime.noteStep(on: from.displayID, from: from.spaceID, to: space)
            return await arrive(from, space, stamp).map { .arrived($0) } ?? .refused
        }
        result.unminimize = { [self] window, desktop in
            guard desktop.spaceID.rawValue == shown(on: desktop.displayID), !docked.contains(window.id) else { return false }
            edit(window.id) { $0.isMinimized = false; $0.isFloating = false }
            system.desktopObservation?.windowMembership[window.id] = system.minimizedMembership.removeValue(forKey: window.id)
            send(.restored, window.id)
            return true
        }
        result.takeKeyboard = { [self] _ in
            guard passwords.isActive, !passwords.stay, clicks == 0 else { return false }
            passwords.letGo = true
            return true
        }
        result.leaveFullScreen = { [self] _, stamp in
            fullScreenTries += 1
            guard !staysFullScreen, await go(to: besideFullScreen) else { return nil }
            return stamp
        }
        result.show = { [self] app in
            for window in system.windows where window.bundleIdentifier == app.id { edit(window.id) { $0.isHidden = false } }
            return true
        }
        result.newWindow = { [self] app, _, current in
            guard !launcher.starting.contains(app.id), current() else { return false }
            launcher.duringMenu?()
            guard current() else { return false }
            newWindows.append(app.id)
            launcher.opens(app.id)
            return true
        }
        return result
    }

    private func arrive(_ from: SavedLayoutDesktop, _ space: NativeSpaceID, _ stamp: TimeInterval) async -> BetterTileModel.WorkspaceArrival? {
        guard await go(to: space.rawValue), let state = model.observeWorkspace(), let desktop = state.desktop else { return nil }
        return .init(desktop: .init(displayID: from.displayID, spaceID: space), observation: desktop,
                     generation: state.generation, inputSince: stamp)
    }

    /// Returns the problem, or nil when the command worked.
    private func run(_ command: WorkspaceRuntime.SetupCommand) async -> String? {
        visits = []; carried = []; newWindows = []; prompts = []; launcher.launches = []; carryTries = []; said = []; visitTries = 0
        if let refusal = runtime.beginSetup(command, revision: runtime.setup.revision, actions: { actions },
                                            launcher: launcher) { return refusal }
        _ = await system.waitFor(timeout: .seconds(600)) { !self.runtime.setup.busy }
        return runtime.setup.busy ? "still busy" : runtime.setup.problem
    }
    func save() async -> String? { await run(.save(nil)) }
    func restore() async -> String? { await run(.restore) }

    /// The saved desktops with windows, in their order.
    var saved: [SavedLayoutDocument] { WorkspaceStore(url: root.appendingPathComponent("Workspaces.json")).load().compactMap(\.checkpoint) }
    func saved(with app: String) -> SavedLayoutDocument? {
        saved.first { $0.slots.contains { $0.prefer == [.app("com.example." + app)] } }
    }

    func shuffle() {
        for index in system.windows.indices where !system.windows[index].isMinimized { system.windows[index].frame.origin.x += 35 }
    }
    var frames: [WindowID: BTRect] { Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) }) }

    /// Moves every window away, restores, and compares each place. A second save writes the same setup.
    func expectRoundTrip(tolerance: Double = 1, sourceLocation: SourceLocation = #_sourceLocation) async {
        let places = frames, first = saved
        shuffle()
        #expect(await restore() == nil, "\(runtime.setup.problem ?? "")", sourceLocation: sourceLocation)
        await settle()
        for (id, place) in places {
            #expect(frame(id)?.approximatelyEquals(place, tolerance: tolerance) == true,
                    "\(id.rawValue) \(place) → \(String(describing: frame(id)))", sourceLocation: sourceLocation)
        }
        #expect(await save() == nil, "\(runtime.setup.problem ?? "")", sourceLocation: sourceLocation)
        #expect(saved == first, sourceLocation: sourceLocation)
    }
}

@MainActor @Suite(.appTestApplication)
struct WorkspaceRoundTripTests {
    /// The desktop changed while it did not show. Its layout follows on the visit, some time after it arrives.
    @Test(arguments: [LayoutMode.bento, .tabbed], ["closed", "opened", "minimized"])
    func aDesktopThatChangedWhileHiddenIsSavedAsItIs(_ mode: LayoutMode, _ change: String) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Brave", on: 2)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        switch change {
        case "closed": world.remove(notes)
        case "opened": world.send(.created, world.add("Preview", on: 2))
        default:
            world.system.windows[world.system.windows.count - 1].isMinimized = true
            world.system.desktopObservation?.windowMembership[notes] = nil
            world.send(.minimized, notes)
        }
        await world.settle()
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        let document = try #require(world.saved(with: "Brave"))
        #expect(document.slots.count == (change == "opened" ? 3 : 1) && document.floats.isEmpty, "\(document)")
        #expect(document.layout?.hasEmptyPane == false, "\(document)")
        await world.expectRoundTrip()
    }

    /// Adaptive has no panes for one window. A second window that opens while the desktop is hidden needs them.
    @Test func aSecondWindowOnAHiddenDesktopGetsItsPane() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Brave", on: 2)
        await world.tour()
        world.add("Notes", on: 2)
        await world.settle()
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        let document = try #require(world.saved(with: "Notes"))
        #expect(document.slots.count == 2 && document.floats.isEmpty && document.layout?.hasEmptyPane == false, "\(document)")
        await world.expectRoundTrip()
    }

    /// Terminal takes whole rows, System Settings has one width, and some apps only show their minimum in use.
    /// Tabbed stops for an app with a largest width, so that pair has no layout to save.
    @Test(arguments: [(LayoutMode.bento, "rows"), (.bento, "cells"), (.bento, "widest"), (.bento, "smallest"),
                      (.tabbed, "rows"), (.tabbed, "smallest"),
                      (.manual, "rows"), (.manual, "cells"), (.manual, "widest"), (.manual, "smallest")])
    func anAppThatKeepsItsOwnSizeDoesNotStopRestore(_ mode: LayoutMode, _ limit: String) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        // A size that each of these apps can have.
        let size = ["rows": BTSize(width: 520, height: 461), "cells": .init(width: 515, height: 455),
                    "widest": .init(width: 440, height: 460)][limit] ?? .init(width: 640, height: 460)
        let id = world.add("Special", on: 2, .init(origin: .init(x: 160, y: 80), size: size))
        world.add("Editor", on: 2)
        world.add("Slides", on: 3)
        switch limit {
        case "rows": world.system.sizeGrids[id] = (.init(width: 0, height: 15), .init(width: 0, height: 11))
        case "cells": world.system.sizeGrids[id] = (.init(width: 9, height: 17), .init(width: 11, height: 13))
        case "smallest":
            world.system.measuresOnWrite = true
            world.system.enforcedMinimumWidths[id] = 640
        default:
            world.system.frameReadbackTransform = {
                $0 == id ? .init(origin: $1.origin, size: .init(width: min($1.size.width, 440), height: $1.size.height)) : $1
            }
        }
        await world.tour()
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.expectRoundTrip(tolerance: 2)
    }

    /// Two windows that need more room than the display has keep their places, and Adaptive goes on with them.
    @Test func windowsThatDoNotFitTogetherAreRestoredWithoutPanes() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let large = BTSize(width: 700, height: 600)
        let music = world.add("Music", on: 1, .init(x: 20, y: 20, width: 700, height: 600), minimum: large)
        let chat = world.add("Chat", on: 1, .init(x: 200, y: 100, width: 700, height: 600), minimum: large)
        await world.tour()
        let places = world.frames
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.saved.first?.floats.count == 2)
        world.shuffle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.frames[music] == places[music] && world.frames[chat] == places[chat])
        // Neither window became a floating window of the user. The one that stays fills the display, and the next one gets a pane.
        #expect(world.session(1)?.bentoState.floatingWindowIDs.isEmpty == true)
        world.remove(music)
        await world.settle()
        let next = world.add("Next", on: 1)
        world.send(.created, next)
        await world.settle()
        #expect(Set(world.session(1)?.bentoState.root?.windowIDs ?? []) == [chat, next])
    }

    /// A minimized window belongs to no desktop, so its desktop is still empty.
    @Test func aDesktopWithoutWindowsKeepsItsModeWithoutANote() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        world.add("Brave", on: 2)
        await world.tour()
        for id in world.system.windows.map(\.id).dropFirst() {
            let index = try #require(world.system.windows.firstIndex { $0.id == id })
            world.system.windows[index].isMinimized = true
            world.system.minimizedMembership[id] = [.init(rawValue: 2)]
            world.system.desktopObservation?.windowMembership[id] = nil
            world.send(.minimized, id)
        }
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.saved.count == 1 && world.frame(notes) != nil)
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.runtime.model.statusMessage == "Setup restored on 4 desktops.")
    }

    // MARK: Restore fixes what it can

    /// Mail on 1, Notes and Brave on 2, Slides and Preview on 3. Desktop 4 is empty.
    private func savedWorld(_ mode: LayoutMode = .bento) async throws -> (DesktopWorld, [String: WindowID]) {
        let world = try DesktopWorld(mode: mode)
        var ids: [String: WindowID] = [:]
        for (app, space) in [("Mail", UInt64(1)), ("Notes", 2), ("Brave", 2), ("Slides", 3), ("Preview", 3)] { ids[app] = world.add(app, on: space) }
        await world.tour()
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        return (world, ids)
    }

    /// Every app has one window on its saved desktop, in its saved place.
    private func expectSaved(_ world: DesktopWorld, _ places: [String: BTRect], sourceLocation: SourceLocation = #_sourceLocation) {
        for (app, space) in ["Mail": UInt64(1), "Notes": 2, "Brave": 2, "Slides": 3, "Preview": 3] {
            let windows = world.system.windows.filter { $0.bundleIdentifier == "com.example." + app && world.place($0.id) == space }
            #expect(windows.count == 1, "\(app)", sourceLocation: sourceLocation)
            #expect(windows.first?.frame.approximatelyEquals(places[app]!, tolerance: 1) == true,
                    "\(app) \(String(describing: windows.first?.frame)) ≠ \(places[app]!)", sourceLocation: sourceLocation)
        }
        #expect(world.current == 1, "Back where it started", sourceLocation: sourceLocation)
    }

    @Test(arguments: [LayoutMode.bento, .tabbed, .manual],
          ["minimized", "minimized elsewhere", "hidden", "other desktop", "empty desktop", "swapped", "closed", "quit", "extra", "typing", "everything"])
    func restoreBringsBackWhatIsMissing(_ mode: LayoutMode, _ change: String) async throws {
        let (world, ids) = try await savedWorld(mode)
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        func with(_ name: String) -> Bool { change == name || change == "everything" }
        if with("minimized") { await world.go(to: 2); world.minimize(ids["Notes"]!); await world.tour() }
        if change == "minimized elsewhere" {
            await world.move(ids["Notes"]!, to: 3)
            await world.go(to: 3); world.minimize(ids["Notes"]!); await world.tour()
        }
        if with("hidden") { world.edit(ids["Slides"]!) { $0.isHidden = true } }
        if with("other desktop") { await world.move(ids["Preview"]!, to: 1) }
        if change == "empty desktop" { await world.move(ids["Mail"]!, to: 4) }
        if change == "swapped" { await world.move(ids["Brave"]!, to: 3); await world.move(ids["Preview"]!, to: 2) }
        if change == "closed" { world.remove(ids["Notes"]!) }
        if with("quit") { world.remove(ids["Brave"]!); world.launcher.quit = ["com.example.Brave"] }
        if with("typing") { world.clicks = 7 }
        let extra = with("extra") ? world.add("Extra", on: 2) : nil
        await world.settle()
        world.shuffle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        expectSaved(world, places)
        #expect(world.prompts.isEmpty)
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        if let extra { #expect(world.place(extra) == 2) }
        #expect(world.launcher.launches == (with("quit") ? ["com.example.Brave"] : change == "closed" ? ["com.example.Notes"] : []))
    }

    /// A click is not the window's fault. Restore tries it again until it is back.
    @Test func clicksWhileAWindowIsOnItsWayOnlyDelayIt() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let notes = ids["Notes"]!, home = world.place(notes)
        await world.move(notes, to: 4)
        world.carryClicks = 5
        // The result of each single layout would replace the notice.
        world.onCarry = { #expect(world.model.silencesStepResults) }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.place(notes) == home && world.carried == [notes])
        #expect(!world.model.silencesStepResults)
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
    }

    @Test func escapeWhileAWindowIsOnItsWayStopsRestore() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        await world.move(ids["Notes"]!, to: 4)
        var press: (@MainActor () -> Void)?
        world.model.savedLayoutApplier?.observesKeyboard = true
        world.runtime.observeEscape = { handler in press = handler; return { press = nil } }
        world.onCarry = { press?() }
        world.carryClicks = 1
        #expect(await world.restore()?.hasPrefix("Restore cancelled.") == true, "\(world.runtime.setup.problem ?? "")")
        #expect(world.carried.isEmpty && !world.runtime.setup.busy && press == nil)
        #expect(world.current == 1, "It ends where it began")
    }

    /// One window cannot come back. Its neighbour takes the room, and a short note says what is missing.
    @Test(arguments: ["not installed", "no window", "only a dialog", "stuck", "keeps its place", "off", "full screen"]) func aWindowThatCannotComeBackIsLeftOut(_ cause: String) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        let notes = ids["Notes"]!
        switch cause {
        case "stuck": await world.move(notes, to: 4); world.stuck = [notes]
        case "keeps its place": break
        case "full screen":
            world.edit(notes) { $0.isFullScreen = true }
            world.system.desktopObservation?.fullscreenSpaceIDs.insert(.init(rawValue: 9))
            world.system.desktopObservation?.windowMembership[notes] = [.init(rawValue: 9)]
        default: world.remove(notes)
        }
        await world.settle()
        world.shuffle()
        switch cause {
        case "not installed":
            let known = try #require(world.model.savedLayoutApplier?.application)
            world.model.savedLayoutApplier?.application = { $0 == "com.example.Notes" ? nil : known($0) }
        case "no window": world.launcher.quit = ["com.example.Notes"]; world.launcher.opens = { _ in }
        case "only a dialog":
            world.launcher.quit = ["com.example.Notes"]
            world.launcher.opens = { _ in
                let dialog = world.add("Notes", on: world.current)
                world.edit(dialog) { $0.isFloating = true }
                world.send(.created, dialog)
            }
        case "off": world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Notes")
        case "keeps its place":
            let kept = try #require(world.frame(notes))
            world.system.frameReadbackTransform = { $0 == notes ? kept : $1 }
        default: break
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        let note = ["not installed": "com.example.Notes isn’t installed.", "no window": "BetterTile couldn’t open a window of Notes.",
                    "only a dialog": "Notes has no window that fits a layout.",
                    "stuck": "BetterTile couldn’t move a window of Notes to its desktop.", "off": "Notes is off in Per-App Rules.",
                    "keeps its place": "Notes keeps its own size or place.", "full screen": "Notes stays in full screen."][cause]!
        // The window that is stuck keeps the fourth desktop in use.
        let left = cause == "stuck" ? " Desktop 4 was saved empty but has windows now, so BetterTile didn’t restore its mode." : ""
        #expect(world.model.statusMessage == "Setup restored on \(cause == "stuck" ? 3 : 4) desktops. " + note + left, "\(world.model.statusMessage ?? "")")
        // The notice sends the user to the Workspaces page, so the page keeps the text. Any other command replaces the status.
        world.model.statusMessage = nil
        #expect(world.runtime.setup.outcome?.hasSuffix(note + left) == true)
        for app in ["Mail", "Slides", "Preview"] {
            #expect(world.frame(ids[app]!)?.approximatelyEquals(places[app]!, tolerance: 1) == true, "\(app)")
        }
        #expect(world.frame(ids["Brave"]!)!.size.width > places["Brave"]!.size.width + 100, "Brave takes the room")
        #expect(world.current == 1 && world.launcher.launches.count <= (cause == "no window" ? 2 : 1))
        #expect(world.system.windows.filter { $0.bundleIdentifier == "com.example.Notes" }.count == (cause == "only a dialog" ? 2 : ["stuck", "keeps its place", "full screen"].contains(cause) ? 1 : 0))
    }

    /// Some apps start with a dialog. Restore then asks for a window.
    @Test func anAppThatStartsWithADialogIsAskedForAWindow() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { _ in
            let window = world.add("Notes", on: world.current)
            if world.newWindows.isEmpty { world.edit(window) { $0.isFloating = true } }
            world.send(.created, window)
        }
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        #expect(world.launcher.launches == ["com.example.Notes"] && world.newWindows == ["com.example.Notes"])
        let windows = world.system.windows.filter { $0.bundleIdentifier == "com.example.Notes" && !$0.isFloating }
        #expect(windows.count == 1 && windows.first?.frame.approximatelyEquals(places["Notes"]!, tolerance: 1) == true)
    }

    /// The only saved app is gone, and the empty desktops have windows now. That is no success.
    @Test func aRestoreWithoutAnyWindowSaysSo() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let notes = world.add("Notes", on: 1)
        await world.tour()
        #expect(await world.save() == nil)
        world.remove(notes)
        for space in [UInt64(2), 3, 4] { world.add("Mail", on: space) }
        world.model.savedLayoutApplier?.application = { _ in nil }
        await world.tour()
        #expect(await world.restore() == "No windows were restored. com.example.Notes isn’t installed. "
            + "Desktop 2, Desktop 3, and Desktop 4 were saved empty but have windows now, so BetterTile didn’t restore their modes.")
    }

    /// One window of an app does not move, and another one takes its place. There is nothing to tell.
    @Test func aStuckWindowWithASubstituteNeedsNoWords() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let extra = world.add("Notes", on: 2)
        await world.tour()
        world.shuffle()
        let stuck = world.frame(ids["Notes"]!)!
        world.system.frameReadbackTransform = { $0 == ids["Notes"]! ? stuck : $1 }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
    }

    /// Two windows of one app stand on their own desktops. The user moves one of them to the other.
    /// Restore brings back that window, whichever was used last.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual], [false, true])
    func theWindowThatMovedComesBack(_ mode: LayoutMode, movedIsInFront: Bool) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let moved = world.add("Brave", on: 2), stays = world.add("Brave", on: 3)
        world.add("Notes", on: 3)
        await world.tour()
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        let places = [moved: world.frame(moved)!, stays: world.frame(stays)!]
        await world.move(moved, to: 3)
        let front = movedIsInFront ? [moved, stays] : [stays, moved]
        world.system.windows = front.map { id in world.system.windows.first { $0.id == id }! } + world.system.windows.filter { !front.contains($0.id) }
        await world.tour()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.tour()
        #expect(world.carried == [moved] && world.place(moved) == 2 && world.place(stays) == 3)
        for (id, place) in places { #expect(world.frame(id)?.approximatelyEquals(place, tolerance: 1) == true, "\(id)") }
    }

    /// A window leaves a desktop that is done. The others move up there, but not in Manual mode.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual]) func aDesktopThatLosesAWindowIsDoneAgain(_ mode: LayoutMode) async throws {
        let (world, ids) = try await savedWorld(mode)
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        let extra = world.add("Slides", on: 2)
        await world.move(ids["Slides"]!, to: 4)
        await world.go(to: 4); world.remove(ids["Slides"]!); await world.go(to: 1)
        world.visits = []
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.carried == [extra], "\(world.carried)")
        // The second visit is for the window.
        #expect(world.visits == (mode == .manual ? [2, 3, 2, 1] : [2, 3, 2, 1, 2, 1]), "\(world.visits)")
        await world.tour()
        expectSaved(world, places)
    }

    /// An app that runs without a window can also answer with a dialog, late, or with nothing at all.
    @Test(arguments: ["a late dialog", "nothing"]) func aRunningAppWithoutAWindowIsAskedForOne(_ answer: String) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        world.launcher.opens = { [unowned world] app in
            let process = Int(world.pid(of: app))
            guard world.newWindows.isEmpty else { world.send(.created, world.add("Notes", on: world.current, process: process)); return }
            guard answer == "a late dialog" else { return }
            var pauses = 0
            world.onPause = { [unowned world] in
                pauses += 1
                guard pauses == 3 else { return }
                world.onPause = nil
                let dialog = world.add("Notes", on: world.current, process: process)
                world.edit(dialog) { $0.isFloating = true }
                world.send(.created, dialog)
            }
        }
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        #expect(world.launcher.launches == ["com.example.Notes"] && world.newWindows == ["com.example.Notes"])
        let windows = world.system.windows.filter { $0.bundleIdentifier == "com.example.Notes" && !$0.isFloating }
        #expect(windows.count == 1 && windows.first?.frame.approximatelyEquals(places["Notes"]!, tolerance: 1) == true)
    }

    /// An app opens its window in the Dock. That is the window, so nothing else opens.
    @Test func aNewWindowInTheDockIsTheWindow() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { [unowned world] _ in
            let window = world.add("Notes", on: world.current)
            world.minimize(window)
            world.send(.created, window)
        }
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        #expect(world.launcher.launches == ["com.example.Notes"] && world.newWindows.isEmpty)
        let windows = world.system.windows.filter { $0.bundleIdentifier == "com.example.Notes" }
        #expect(windows.count == 1 && windows.first?.isMinimized == false)
        #expect(windows.first?.frame.approximatelyEquals(places["Notes"]!, tolerance: 1) == true)
    }

    /// Opening three apps should not add a full desktop pause for each one.
    @Test(arguments: ["Restore", "Apply"]) func readyWindowsDoNotWaitForADesktopSwitch(_ command: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let names = ["Mail", "Music", "Notes"]
        let original = names.map { world.add($0, on: 1) }
        await world.tour()
        try #require(await world.save() == nil)
        for id in original { world.remove(id) }
        await world.settle()
        world.launcher.quit = Set(names.map { "com.example." + $0 })
        var launches = [BetterTileClock.Instant]()
        world.launcher.opens = { [unowned world] key in
            launches.append(world.model.clock.now)
            world.open(String(key.split(separator: ".").last!))
        }
        if command == "Restore" { #expect(await world.restore() == nil) }
        else {
            let applied = try await world.apply(DesktopWorld.columns("Mail", "Music", "Notes"))
            #expect(applied.result.placed == 3)
        }
        try #require(launches.count == 3)
        let interval = launches[2] - launches[0]
        #expect(interval <= .milliseconds(400), "\(command) took \(interval) to reach the third app")
        #expect(world.system.windows.count == 3 && world.newWindows.isEmpty)
    }

    /// Finder can be running without a launch date, with or without another window.
    @Test(arguments: ["Restore", "Apply"], ["windowless", "one open", "starting"])
    func anUndatedAppCanSupplyOneMissingWindow(_ command: String, state: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        let app = "com.example.Finder", hasWindow = state == "one open", first = hasWindow ? "Finder" : "Mail"
        let kept = world.add(first, on: 1, process: hasWindow ? 900 : 101)
        let closed = world.add("Finder", on: 1, process: 900)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(closed)
        await world.settle()
        let choice = try #require(world.model.savedLayoutApplier?.application(app))
        world.launcher.undated = StubRunningApplication(processIdentifier: 900, launchDate: nil, bundleIdentifier: app, url: choice.url)
        let start = world.model.clock.now
        if state == "starting" {
            world.launcher.starting = [app]
            world.onPause = { [unowned world] in
                guard world.runtime.setup.progress?.contains("Finder") == true else { return }
                world.launcher.starting = []
                world.onPause = nil
            }
        }
        world.launcher.opens = { [unowned world] _ in
            if state == "starting" { #expect(world.model.clock.now - start >= .seconds(4)) }
            world.send(.created, world.add("Finder", on: 1, process: 900))
        }
        if command == "Restore" { #expect(await world.restore() == nil) }
        else {
            let run = try await world.apply(DesktopWorld.halves(first, "Finder"))
            #expect(run.result.placed == 2)
        }
        #expect(world.launcher.launches.isEmpty && world.newWindows == [app])
        #expect(world.frame(kept) != nil && world.system.windows.count == 2)
        #expect(world.model.clock.now - start < .seconds(state == "starting" ? 8 : 5))
    }

    /// Menu discovery may suspend after the decision to request a window.
    @Test(arguments: ["replaced", "hidden", "starting", "unreadable", "unknown inventory", "another app", "arrived"])
    func anUndatedRequestRechecksTheAppBeforePressing(_ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        let app = "com.example.Finder", first = change == "replaced" ? "Finder" : "Mail"
        world.add(first, on: 1, process: first == "Finder" ? 900 : 101)
        await world.tour()
        let choice = try #require(world.model.savedLayoutApplier?.application(app))
        let running = StubRunningApplication(processIdentifier: 900, launchDate: nil, bundleIdentifier: app, url: choice.url)
        world.launcher.undated = running
        var checked = false
        world.launcher.duringMenu = { [unowned world] in
            checked = true
            switch change {
            case "replaced":
                world.launcher.undated = StubRunningApplication(processIdentifier: 900, launchDate: nil, bundleIdentifier: app, url: choice.url)
            case "hidden": running.stubHidden = true
            case "starting": running.starting = true
            case "unreadable": world.launcher.unreadWindows.insert(app)
            case "unknown inventory": world.system.unreadVisibleApplicationBundles = [""]
            case "another app": world.system.unreadVisibleApplicationBundles = ["com.example.Other"]
            default: world.send(.created, world.add("Finder", on: 1, process: 900))
            }
        }
        let result = try await world.apply(DesktopWorld.halves(first, "Finder")).result
        #expect(checked && world.launcher.launches.isEmpty)
        #expect(world.newWindows == (change == "another app" ? [app] : []))
        if change == "another app" || change == "arrived" { #expect(result.placed == 2) }
        else { #expect(result.placed == 1 && !result.issues.isEmpty) }
    }

    /// A launch can finish between choosing the missing app and checking how to open it.
    @Test(arguments: ["Restore", "Apply"], ["here", "away", "needs two"])
    func arrivalBeforeOpeningCountsTowardTheShortage(_ command: String, _ arrival: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        let app = "com.example.Notes", needsTwo = arrival == "needs two"
        let first = world.add(needsTwo ? "Notes" : "Mail", on: 1)
        let other = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(other)
        if needsTwo { world.remove(first) }
        await world.settle()
        world.launcher.started[app] = world.model.clock.now
        var checks = 0, arrived: WindowID?
        world.launcher.onHiddenCheck = { [unowned world] key in
            guard key == app else { return }
            checks += 1
            // Apply checks the app for the review and allocation before fill checks it.
            guard checks == (command == "Apply" ? 3 : 1) else { return }
            let id = world.add("Notes", on: arrival == "away" ? 2 : 1)
            world.send(.created, id)
            arrived = id
        }
        if command == "Restore" { #expect(await world.restore() == nil) }
        else {
            let run = try await world.apply(DesktopWorld.halves(needsTwo ? "Notes" : "Mail", "Notes"))
            #expect(run.result.placed == 2)
        }
        let id = try #require(arrived)
        #expect(world.place(id) == 1)
        #expect(world.launcher.launches.isEmpty && world.newWindows == (needsTwo ? [app] : []))
        #expect(world.system.windows.count == 2)
    }

    /// Compare a window the app already showed with a recent launch that
    /// BetterTile never saw open a window, and a launch by the command.
    @Test(arguments: ["Restore", "Apply"], ["recent", "unseen", "background start"])
    func aReadyAppDoesNotWaitForItsLaunchToExpire(command: String, app: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let notes = world.add("Notes", on: 1)
        world.add("Mail", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(notes)
        await world.settle()
        let id = "com.example.Notes"
        let background = app == "background start"
        if background { world.launcher.quit = [id] }
        else {
            world.launcher.started[id] = world.model.clock.now - .seconds(7)
            if app == "recent" { world.launcher.hadWindow.insert(id) }
        }
        var start = world.model.clock.now
        var delay: Duration?
        world.launcher.opens = { [unowned world] key in
            if background && world.launcher.launches.count == 1 {
                start = world.model.clock.now
                world.launcher.started[key] = start
                return
            }
            delay = world.model.clock.now - start
            world.open("Notes")
        }
        if command == "Restore" {
            #expect(await world.restore() == nil)
        } else {
            let result = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
            #expect(result.result.placed == 2)
        }
        let waited = try #require(delay)
        let limit: Duration = background ? .milliseconds(4_550) : app == "recent" ? .milliseconds(1_400) : .milliseconds(3_150)
        #expect(waited <= limit, "\(command) waited \(waited)")
        if app == "unseen" { #expect(waited >= .milliseconds(1_750)) }
        #expect(world.launcher.launches == (background ? [id, id] : [id]) && world.newWindows.isEmpty)
        #expect(world.system.windows.count { $0.bundleIdentifier == id } == 1)
    }

    /// An inactive reopen can return before the window arrives. Starting in
    /// the background and showing a splash screen can take even longer.
    @Test(arguments: ["Restore", "Apply"], ["reopen", "start", "splash", "splash closes", "still starting"])
    func aSlowFirstWindowNeverGetsACompetingRequest(_ command: String, _ way: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        let id = "com.example.Notes"
        world.add("Mail", on: 1)
        let previous = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(previous)
        await world.settle()
        let delay = switch way {
        case "reopen": 8
        case "start": 11
        case "splash": 17
        case "splash closes": 25
        default: 28
        }
        var ticks = 0, splash: WindowID?
        if way != "reopen" { world.launcher.quit = [id] }
        world.launcher.opens = { [unowned world] key in
            guard world.launcher.launches.count == 1 && world.newWindows.isEmpty else { world.open("Notes"); return }
            if way != "reopen" { world.launcher.started[key] = world.model.clock.now }
            if way == "still starting" { world.launcher.starting.insert(key) }
            let process = Int(world.pid(of: key))
            world.onPause = { [unowned world] in
                ticks += 1
                if way.hasPrefix("splash"), ticks == 9 {
                    let window = world.add("Notes", on: 1, process: process)
                    world.edit(window) { $0.isFloating = true }
                    world.send(.created, window)
                    splash = window
                }
                // The splash can close just before the usual response deadline.
                if way == "splash closes", ticks == 22, let panel = splash {
                    world.remove(panel)
                    splash = nil
                }
                if ticks == delay - 4 { world.launcher.starting.remove(key) }
                if ticks == delay {
                    if let splash { world.remove(splash) }
                    world.send(.created, world.add("Notes", on: 1, process: process))
                    world.onPause = nil
                }
            }
        }
        if command == "Restore" { #expect(await world.restore() == nil) }
        else {
            let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
            #expect(run.result.placed == 2)
        }
        #expect(ticks == delay)
        #expect(world.launcher.launches == [id] && world.newWindows.isEmpty)
        #expect(world.system.windows.count { $0.bundleIdentifier == id } == 1)
    }

    /// Neither an unreadable list nor a new launch at the same PID confirms that this launch needs a window.
    @Test(arguments: ["unreadable", "replacement"])
    func aBackgroundStartNeedsTheSameEmptyProcess(_ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.add("Mail", on: 1)
        await world.tour()
        let id = "com.example.Notes"
        world.launcher.quit = [id]
        world.launcher.opens = { [unowned world] key in
            guard world.launcher.launches.count == 1 && world.newWindows.isEmpty else { world.open("Notes"); return }
            world.launcher.started[key] = world.model.clock.now
            world.onPause = { [unowned world] in
                world.onPause = nil
                if change == "unreadable" { world.launcher.unreadWindows.insert(key) }
                else { world.launcher.launchDate.addTimeInterval(1) }
            }
        }
        let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        #expect(world.launcher.launches == [id] && world.newWindows.isEmpty)
        #expect(run.result.placed == 1 && !run.result.issues.isEmpty)
    }

    /// The picker sees only Mail. Notes can reopen only if the launcher confirms that it has no window.
    @Test(arguments: ["Restore", "Apply"], [false, true])
    func aRecentLaunchNeedsProofWhenDesktopsAreUnknown(_ command: String, windowless: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        if windowless { world.remove(notes) }
        else {
            await world.move(notes, to: 2)
            world.unplace(notes)
        }
        world.unplace(mail)
        await world.settle()
        world.launcher.started["com.example.Notes"] = world.model.clock.now
        if command == "Restore" { _ = await world.restore() }
        else {
            let layout = DesktopWorld.halves("Mail", "Notes")
            let run = try await world.apply(layout)
            #expect(run.result.placed == (windowless ? 2 : 1))
            if !windowless { #expect(run.result.issues.contains { $0.slotID == layout.slots[1].id }) }
        }
        #expect(world.launcher.launches == (windowless ? ["com.example.Notes"] : []) && world.newWindows.isEmpty)
        #expect(world.system.windows.count == 2)
        if !windowless { #expect(Set(world.system.windows.map(\.id)) == [mail, notes]) }
    }

    /// A launch can finish seconds before its first ordinary window.
    /// A splash panel is not a reason to press New Window.
    @Test(arguments: ["Restore", "Apply"], ["empty", "splash", "becomes usable", "also shows inspector"])
    func aRecentlyStartedAppCanStillProvideItsFirstWindow(_ command: String, start: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        let id = "com.example.Notes"
        world.add("Mail", on: 1)
        let previous = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(previous)
        let panel = start == "empty" ? nil : world.add("Notes", on: 1)
        if let panel { world.edit(panel) { $0.isFloating = true } }
        await world.settle()
        world.launcher.started[id] = world.model.clock.now - .seconds(6)
        var pauses = 0
        func showInitialWindow() {
            if let panel, start == "becomes usable" || start == "also shows inspector" {
                world.edit(panel) { $0.isFloating = false }
                world.send(.resized, panel)
                if start == "also shows inspector" {
                    let inspector = world.add("Notes", on: 1)
                    world.edit(inspector) { $0.isFloating = true }
                    world.send(.created, inspector)
                }
                return
            }
            if let panel { world.remove(panel) }
            world.open("Notes")
        }
        world.onPause = { [unowned world] in
            guard world.runtime.setup.progress?.contains("Notes") == true else { return }
            pauses += 1
            if pauses == 4 { showInitialWindow() }
        }
        if command == "Restore" { #expect(await world.restore() == nil) }
        else {
            let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
            #expect(run.result.placed == 2)
        }
        #expect(pauses >= 4)
        // The app still completes its launch if the command returned early.
        if pauses < 4 { showInitialWindow() }
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.system.windows.count { $0.bundleIdentifier == id && !$0.isFloating } == 1)
        #expect(pauses < 12, "The app supplied the window after four checks.")
    }

    /// Per-App Rules can change during startup or while BetterTile looks for New Window.
    @Test(arguments: ["Restore", "Apply"], ["reopen", "new window", "menu"])
    func excludingAnAppStopsAPendingRequest(_ command: String, _ request: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let notes = "com.example.Notes", first = request == "reopen" ? "Mail" : "Notes"
        world.add(first, on: 1)
        let second = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(second)
        await world.settle()
        world.launcher.started[notes] = world.model.clock.now - .seconds(7)
        var changed = false
        let exclude = { [unowned world] in
            changed = true
            world.model.configuration.applicationRules.set(.ignoreEverywhere, for: notes)
        }
        if request == "menu" { world.launcher.duringMenu = exclude }
        else {
            world.onPause = { [unowned world] in
                if !changed, world.runtime.setup.progress?.contains("Notes") == true { exclude() }
            }
        }
        if command == "Restore" {
            let message = await world.restore() ?? world.runtime.setup.outcome
            #expect(message?.contains("Notes is off in Per-App Rules.") == true, "\(message ?? "-")")
        } else {
            let run = try await world.apply(DesktopWorld.halves(first, "Notes"))
            #expect(run.result.issues.contains { $0.message.contains("Notes is off in Per-App Rules.") }, "\(run.result.issues)")
        }
        #expect(changed)
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.system.windows.count == 1)
    }

    /// The New Window menu can take longer to answer than the app's startup.
    /// macOS can list the new window before it names its desktop.
    @Test(arguments: ["Restore", "Apply"], ["named", "named later", "unnamed"])
    func aWindowArrivingDuringMenuDiscoveryFillsItsPlace(_ command: String, _ desktop: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let notes = "com.example.Notes"
        world.add("Notes", on: 1)
        let second = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(second)
        await world.settle()
        world.launcher.started[notes] = world.model.clock.now - .seconds(7)
        world.launcher.duringMenu = { [unowned world] in
            world.open("Notes")
            guard desktop != "named", let late = world.system.windows.last?.id else { return }
            world.unplace(late)
            guard desktop == "named later" else { return }
            var pauses = 0
            world.onPause = { [unowned world] in
                pauses += 1
                if pauses == 3 { world.name(late) }
            }
        }
        if command == "Restore" { #expect(await world.restore() == nil) }
        else { #expect(try await world.apply(DesktopWorld.halves("Notes", "Notes")).result.placed == 2) }
        #expect(world.newWindows.isEmpty && world.launcher.launches.isEmpty)
        #expect(world.system.windows.count == 2)
    }

    /// An app started at login can supply two saved windows a few seconds apart.
    @Test(arguments: ["Restore", "Apply"], [false, true])
    func independentlyStartingAppRestoresTwoWindows(_ command: String, splash: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let app = "com.example.Brave"
        let first = world.add("Brave", on: 1), second = world.add("Brave", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(first)
        world.remove(second)
        let panel = splash ? world.add("Brave", on: 1) : nil
        if let panel { world.edit(panel) { $0.isFloating = true } }
        await world.settle()
        world.launcher.starting = [app]
        var firstWindow: BetterTileClock.Instant?
        var provided = 0
        world.onPause = { [unowned world] in
            if let firstWindow {
                guard provided == 1, world.model.clock.now - firstWindow >= .seconds(2) else { return }
            } else {
                guard world.runtime.setup.progress?.contains("Brave") == true else { return }
                if let panel { world.remove(panel) }
                world.launcher.starting = []
                firstWindow = world.model.clock.now
            }
            provided += 1
            world.open("Brave")
        }
        if command == "Restore" { #expect(await world.restore() == nil) }
        else {
            let run = try await world.apply(DesktopWorld.halves("Brave", "Brave"))
            #expect(run.result.placed == 2)
        }
        #expect(provided == 2)
        if provided == 1 { world.open("Brave") }
        world.onPause = nil
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.system.windows.count { $0.bundleIdentifier == app && !$0.isFloating } == 2)
    }

    /// A browser can have shown its first window before the command starts.
    /// If it supplies no second window, one request must still fill the gap.
    @Test(arguments: ["Restore", "Apply"], [1, 6, 0])
    func browserHasAlreadyOpenedItsFirstWindow(_ command: String, age: Int) async throws {
        let secondOnItsWay = age != 0
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let app = "com.example.Brave"
        world.add("Brave", on: 1)
        let second = world.add("Brave", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(second)
        await world.settle()
        let start = world.model.clock.now
        world.launcher.started[app] = start - .seconds(age)
        world.launcher.hadWindow.insert(app)
        var delivered = false
        world.onPause = { [unowned world] in
            guard secondOnItsWay, !delivered, world.model.clock.now - start >= .seconds(2) else { return }
            delivered = true
            world.open("Brave")
        }
        if command == "Restore" { #expect(await world.restore() == nil) }
        else {
            let run = try await world.apply(DesktopWorld.halves("Brave", "Brave"))
            #expect(run.result.placed == 2)
        }
        if secondOnItsWay && !delivered { world.open("Brave") }
        #expect(world.launcher.launches.isEmpty && world.newWindows == (secondOnItsWay ? [] : [app]))
        #expect(world.system.windows.count { $0.bundleIdentifier == app } == 2)
        #expect(world.model.clock.now - start < .seconds(5))
    }

    /// The review saw Notes open. Its replacement process starts in
    /// the background while Restore is still preparing the desktops.
    @Test func restoreDoesNotReopenAnAppAbsentFromTheReview() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let notes = world.add("Notes", on: 1)
        world.add("Mail", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        var closed = false
        world.onPause = { [unowned world] in
            guard !closed, !world.prompts.isEmpty else { return }
            closed = true
            world.remove(notes)
            world.launcher.started["com.example.Notes"] = world.model.clock.now - .seconds(6)
        }
        _ = await world.restore()
        #expect(closed && world.prompts.count == 1 && !world.runtime.setup.busy)
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(!world.system.windows.contains { $0.bundleIdentifier == "com.example.Notes" })
    }

    /// macOS opens the apps after a login, and Restore can start before they are ready.
    @Test func anAppThatIsStillStartingGetsTime() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        world.launcher.starting = ["com.example.Notes"]
        var pauses = 0
        world.onPause = { [unowned world] in
            pauses += 1
            guard pauses == 15 else { return }
            world.launcher.starting = []
            world.send(.created, world.add("Notes", on: world.current))
        }
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        await world.settle()
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty && world.prompts.isEmpty)
        expectSaved(world, places)
    }

    /// The app has finished its start, but it shows nothing or only a start window. Its own window follows.
    @Test(arguments: [false, true]) func anAppThatJustStartedIsNotAskedForAWindow(startWindow: Bool) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        world.launcher.new = ["com.example.Notes"]
        let splash = startWindow ? world.add("Notes", on: world.current) : nil
        if let splash { world.edit(splash) { $0.isFloating = true } }
        var pauses = 0
        world.onPause = { [unowned world] in
            pauses += 1
            guard pauses == 12 else { return }
            if let splash { world.remove(splash) }
            world.send(.created, world.add("Notes", on: world.current))
        }
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.said.contains("Waiting for a window from Notes…") && !world.said.contains("Opening Notes…"), "\(world.said)")
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.system.windows.count { $0.bundleIdentifier == "com.example.Notes" } == 1)
        expectSaved(world, places)
    }

    /// A heavy app after a login needs more than 20 seconds to start. Its own window comes a moment later.
    @Test func anAppThatStartsSlowlyGetsNoSecondWindow() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        await world.settle()
        world.launcher.starting = ["com.example.Notes"]
        var pauses = 0
        world.onPause = { [unowned world] in
            guard world.runtime.setup.progress == "Waiting for a window from Notes…" else { return }
            pauses += 1
            if pauses == 5 { world.launcher.starting = [] }
            if pauses == 10 { world.send(.created, world.add("Notes", on: world.current)) }
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(pauses >= 10 && world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        expectSaved(world, places)
    }

    /// An app can start in the menu bar or in the background, and then it opens no window by itself.
    /// It shows its window when it is opened again.
    @Test(arguments: ["restore", "started by Restore"]) func anAppThatStartsWithoutAWindowIsOpenedAgain(_ way: String) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        await world.settle()
        if way == "started by Restore" { world.launcher.quit = ["com.example.Notes"] } else { world.launcher.new = ["com.example.Notes"] }
        world.launcher.opens = { [unowned world] _ in
            guard way != "started by Restore" || world.launcher.launches.count == 2 else { return }
            world.send(.created, world.add("Notes", on: world.current))
        }
        var pauses = 0
        world.onPause = { [unowned world] in
            pauses += 1
            if pauses == 20 { world.launcher.new = [] }
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        await world.settle()
        #expect(world.launcher.launches.count == (way == "started by Restore" ? 2 : 1) && world.newWindows.isEmpty && world.prompts.isEmpty)
        #expect(world.said.contains("Waiting for a window from Notes…") == (way == "restore"), "\(world.said)")
        #expect(world.said.contains("Opening Notes…"), "\(world.said)")
        expectSaved(world, places)
    }

    /// An app opens in full screen while Restore works. The other desktops still get their windows.
    @Test func anAppThatOpensInFullScreenStopsNothing() async throws {
        let (world, ids) = try await savedWorld(.manual)
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Brave"]!)
        world.launcher.quit = ["com.example.Brave"]
        await world.settle()
        world.shuffle()
        world.besideFullScreen = 2
        world.launcher.opens = { [unowned world] _ in
            let window = world.add("Brave", on: 9)
            world.edit(window) { $0.isFullScreen = true }
            world.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 9)]
            world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 9)
            world.send(.created, window)
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.model.statusMessage == "Setup restored on 4 desktops. Brave stays in full screen.", "\(world.model.statusMessage ?? "")")
        #expect(world.launcher.launches == ["com.example.Brave"] && world.newWindows.isEmpty && world.current == 1)
        for (app, id) in ids where app != "Brave" {
            #expect(world.frame(id)?.approximatelyEquals(places[app]!, tolerance: 1) == true, "\(app)")
        }
    }

    /// Two desktops need a window of one app. The app can open both on one of them, one after another, or on
    /// the desktop where it was last. Every desktop looks as it was saved, and no extra window opens.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual], ["both", "both in front", "one after another", "elsewhere"])
    func anAppBringsBackItsWindowsInItsOwnWay(_ mode: LayoutMode, _ way: String) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        for (app, space) in [("Mail", UInt64(1)), ("Mail", 1), ("Notes", 2), ("Slides", 2), ("Brave", 2), ("Brave", 3), ("Preview", 3)] { world.add(app, on: space) }
        await world.tour()
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        func spots() -> Set<String> {
            Set(world.system.windows.map { "\($0.bundleIdentifier ?? "") \(world.place($0.id) ?? 0) \(Int($0.frame.minX.rounded())) \(Int($0.frame.minY.rounded())) \(Int($0.frame.size.width.rounded()))" })
        }
        let before = spots()
        for window in world.system.windows where window.bundleIdentifier == "com.example.Brave" { world.remove(window.id) }
        world.launcher.quit = ["com.example.Brave"]
        world.launcher.opens = { [unowned world] _ in
            world.send(.created, world.add("Brave", on: way == "elsewhere" && world.newWindows.isEmpty ? 3 : world.current))
            if way.hasPrefix("both") { world.send(.created, world.add("Brave", on: world.current)) }
            if way == "both in front" { world.system.windows.insert(world.system.windows.removeLast(), at: 0) }
            guard way == "one after another", world.newWindows.isEmpty else { return }
            var pauses = 0
            world.onPause = { [unowned world] in
                pauses += 1
                guard pauses == 4 else { return }
                world.onPause = nil
                world.send(.created, world.add("Brave", on: world.current))
            }
        }
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.tour()
        #expect(world.system.windows.count == 7 && spots() == before, "\(spots().symmetricDifference(before).sorted())")
        #expect(world.launcher.launches == ["com.example.Brave"] && world.newWindows.count == (way == "elsewhere" ? 1 : 0))
    }

    /// macOS does not take a window along twice in a row. The third try works.
    @Test func aWindowGetsThreeTries() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        await world.move(ids["Notes"]!, to: 4)
        world.refusedCarries = 2
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        expectSaved(world, places)
    }

    /// The way back after Escape. macOS ignores the first keys.
    /// The finished desktop stays finished, the others stay as they were, and another Restore does the rest.
    @Test func escapeBringsTheUserBack() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }, first = world.saved
        world.shuffle()
        let moved = ids.mapValues { world.frame($0)! }
        world.onVisit = { [unowned world] _ in
            // The first visit is over, so the user is on another desktop.
            guard world.current != 1 else { return }
            world.onVisit = nil
            world.refusedVisits = [world.visitTries + 1, world.visitTries + 2]
            world.runtime.cancelSetup()
        }
        #expect(await world.restore()?.hasPrefix("Restore cancelled.") == true, "\(world.runtime.setup.problem ?? "")")
        #expect(world.current == 1 && world.saved == first)
        for app in ["Notes", "Brave"] { #expect(world.frame(ids[app]!)?.approximatelyEquals(places[app]!, tolerance: 1) == true, "\(app)") }
        for app in ["Slides", "Preview"] { #expect(world.frame(ids[app]!) == moved[app]) }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        expectSaved(world, places)
    }

    /// The user clicks during visits. macOS did nothing wrong, so Restore goes on until every desktop is done.
    @Test func aClickDuringAVisitIsNoRefusal() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.shuffle()
        world.stoppedVisits = [1, 2, 3, 4, 6, 7, 8]
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        expectSaved(world, places)
    }

    /// A start window goes away by itself, and the real window follows. Restore waits for that one.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual]) func aStartWindowIsNotTheWindow(_ mode: LayoutMode) async throws {
        let (world, ids) = try await savedWorld(mode)
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { [unowned world] _ in
            let start = world.add("Notes", on: world.current)
            world.edit(start) { $0.isFloating = true }
            world.send(.created, start)
            var pauses = 0
            world.onPause = { [unowned world] in
                pauses += 1
                guard pauses == 12 else { return }
                world.onPause = nil
                world.remove(start)
                world.send(.created, world.add("Notes", on: world.current))
            }
        }
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        #expect(world.launcher.launches == ["com.example.Notes"] && world.newWindows.isEmpty)
        expectSaved(world, places)
    }

    /// An app shows a sign-in window that cannot change its size. It does not stop the other windows of its desktop.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual]) func aWindowWithAFixedSizeStopsNothing(_ mode: LayoutMode) async throws {
        let (world, ids) = try await savedWorld(mode)
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }
        world.remove(ids["Notes"]!)
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { [unowned world] _ in
            let window = world.add("Notes", on: world.current, .init(x: 350, y: 250, width: 300, height: 300))
            world.edit(window) { $0.constraints = .init(isMovable: true, isResizable: false) }
            world.send(.created, window)
        }
        await world.settle()
        world.shuffle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        let status = world.model.statusMessage ?? ""
        #expect(status.hasPrefix("Setup restored on 4 desktops."), "\(status)")
        if mode == .bento { #expect(status.hasSuffix("Notes keeps its own size or place."), "\(status)") }
        #expect(world.launcher.launches == ["com.example.Notes"])
        for app in ["Mail", "Slides", "Preview"] {
            #expect(world.frame(ids[app]!)?.approximatelyEquals(places[app]!, tolerance: 1) == true, "\(app)")
        }
        #expect(world.place(ids["Brave"]!) == 2 && world.current == 1)
    }

    /// macOS ignores a visit now and then. Every desktop gets a second chance, and no window is missing without a word.
    @Test(arguments: [LayoutMode.bento, .manual], [2, 5]) func ignoredVisitsAreMadeUpFor(_ mode: LayoutMode, _ count: Int) async throws {
        for first in 1...6 {
            let (world, ids) = try await savedWorld(mode)
            defer { world.close() }
            let places = ids.mapValues { world.frame($0)! }
            await world.go(to: 2); world.minimize(ids["Notes"]!); await world.tour()
            world.remove(ids["Brave"]!); world.launcher.quit = ["com.example.Brave"]
            await world.move(ids["Preview"]!, to: 1)
            world.refusedVisits = Set(first..<(first + count))
            let problem = await world.restore()
            await world.settle()
            let status = problem ?? world.model.statusMessage ?? ""
            if count == 2 { #expect(problem == nil && status.hasPrefix("Setup restored on 4 desktops."), "After visit \(first): \(status)") }
            for (app, space) in ["Notes": UInt64(2), "Brave": 2, "Slides": 3, "Preview": 3] {
                let window = world.system.windows.first { $0.bundleIdentifier == "com.example." + app }
                // Without its neighbor a window gets more room.
                let isBack = window.map { world.place($0.id) == space && (count > 2 || $0.frame.approximatelyEquals(places[app]!, tolerance: 1)) } == true
                #expect(isBack || status.contains(app) || status.contains("Desktop \(space)"), "\(app) after visit \(first): \(status)")
            }
        }
    }

    /// The user closed the window on another desktop, but its app keeps it. It does not stop the app from opening a new one.
    @Test(arguments: [true, false]) func aClosedWindowThatItsAppKeepsElsewhereIsOpenedAgain(answers: Bool) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let places = ids.mapValues { world.frame($0)! }, notes = ids["Notes"]!
        await world.move(notes, to: 4)
        world.system.keptClosedWindowIDs = [notes]
        world.system.closedWindowsAnswer = answers
        world.system.applicationBundles[notes] = "com.example.Notes"
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        let open = world.system.windows.filter { $0.bundleIdentifier == "com.example.Notes" && $0.id != notes }
        #expect(open.count == 1 && open.first.map { world.place($0.id) == 2 } == true)
        #expect(open.first?.frame.approximatelyEquals(places["Notes"]!, tolerance: 1) == true, "\(open)")
    }

    /// One desktop does not work out. The note about an app on another desktop still shows.
    @Test func aDesktopThatFailsHidesNoNote() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        world.remove(ids["Notes"]!)
        let known = try #require(world.model.savedLayoutApplier?.application)
        world.model.savedLayoutApplier?.application = { $0 == "com.example.Notes" ? nil : known($0) }
        world.closedDesktops = [3]
        await world.settle()
        let problem = try #require(await world.restore())
        #expect(problem == "3 desktops restored. Desktop 3 isn’t restored. macOS didn’t switch there. com.example.Notes isn’t installed.", "\(problem)")
        // The keys of the visit are BetterTile's own. Nobody has to finish anything.
        #expect(!world.said.contains { $0.hasPrefix("Waiting") } && world.current == 1, "\(world.said)")
    }

    /// The user works for a moment on every desktop. That never adds up to a Mac that stays in use.
    @Test func shortBreaksOfTheUserDoNotAddUp() async throws {
        let (world, _) = try await savedWorld()
        defer { world.close() }
        world.shuffle()
        var titles = [String]()
        world.onVisit = { [unowned world] _ in
            titles.append(world.runtime.setup.progress ?? "")
            world.clicks = 20
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.said.contains("Waiting while you type or click…") && titles.allSatisfy { $0.hasPrefix("Restoring") }, "\(titles)")
    }

    /// The two windows of an app went to other desktops. Each one goes back to its own, and they are not exchanged.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual], [(UInt64(4), UInt64(1)), (4, 2), (3, 2)])
    func twoWindowsOfAnAppGoHome(_ mode: LayoutMode, _ places: (UInt64, UInt64)) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let first = world.add("Brave", on: 2), second = world.add("Brave", on: 4)
        world.add("Notes", on: 4)
        await world.tour()
        #expect(await world.save() == nil)
        await world.move(first, to: places.0)
        await world.move(second, to: places.1)
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.place(first) == 2 && world.place(second) == 4 && world.newWindows.isEmpty, "\(world.carried)")
        // Nothing is left to do, and a new save keeps the same windows.
        #expect(await world.save() == nil)
        #expect(await world.restore() == nil)
        #expect(world.carried.isEmpty && world.place(first) == 2 && world.place(second) == 4)
    }

    /// The user worked in several tabs of a pane. Restore and Apply keep their order and the one in front.
    /// Two of them are windows of one app, and the order of their numbers says nothing.
    @Test(arguments: ["restore", "restore after more work", "restore beside a new tab", "restore beside new tabs", "restore closed apps", "apply", "apply after more work", "apply a closed app"]) func theTabsKeepTheirOrder(_ way: String) async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        world.add("Mail", on: 1)
        let away = world.add("Brave", on: 3), notes = world.add("Notes", on: 2), slides = world.add("Slides", on: 2), brave = world.add("Brave", on: 2)
        await world.tour()
        await world.move(away, to: 2)
        await world.go(to: 2)
        for id in [slides, away, notes, brave] { await world.click(id) }
        let tabs = world.tabs(2)
        try #require(tabs.count == 1 && tabs[0].count == 4 && tabs[0].contains(brave.rawValue + "*"))
        if way.hasPrefix("apply") {
            let applier = try #require(world.model.savedLayoutApplier)
            let document = try SavedLayoutQuickCapture.document(from: applier.captureSetup(displayID: world.screen.id), existingNames: [])
            if way == "apply after more work" { for id in [notes, away] { await world.click(id) } }
            if way == "apply a closed app" {
                world.remove(slides)
                world.launcher.quit = ["com.example.Slides"]
                await world.settle()
            }
            let before = world.tabs(2)
            _ = try await world.apply(document)
            await world.repeatFocus()
            if way == "apply a closed app" { #expect(world.tabs(2)[0].contains(brave.rawValue + "*"), "\(world.tabs(2))"); return }
            #expect(world.tabs(2) == tabs, "\(tabs) → \(world.tabs(2))")
            guard before != tabs else { return }
            await applier.undoLastApply()
            await world.repeatFocus()
            #expect(world.tabs(2) == before, "\(before) → \(world.tabs(2))")
            return
        }
        #expect(await world.save() == nil)
        let first = world.saved
        if way == "restore after more work" { for id in [notes, away] { await world.click(id) } }
        if way == "restore beside new tabs" {
            var new: [WindowID] = []
            for (app, process) in [("Chat", 300), ("Code", 1005)] {
                new.append(world.add(app, on: 2, process: process))
                world.send(.created, new.last!)
                await world.settle()
                await world.click(new.last!)
            }
            try #require(world.tabs(2)[0].count == 6)
            #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
            await world.settle()
            #expect(world.tabs(2) == [tabs[0] + new.map(\.rawValue)], "\(tabs) → \(world.tabs(2))")
            return
        }
        if way == "restore beside a new tab" {
            let chat = world.add("Chat", on: 2)
            world.send(.created, chat)
            await world.settle()
            await world.click(chat)
            #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
            await world.settle()
            #expect(world.tabs(2) == [tabs[0] + [chat.rawValue]], "\(tabs) → \(world.tabs(2))")
            return
        }
        if way == "restore closed apps" {
            for id in [notes, slides] { world.remove(id) }
            world.launcher.quit = ["com.example.Notes", "com.example.Slides"]
            await world.settle()
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        await world.go(to: 2)
        await world.settle()
        if way == "restore closed apps" { #expect(world.tabs(2)[0].contains(brave.rawValue + "*"), "\(world.tabs(2))") }
        else { #expect(world.tabs(2) == tabs, "\(tabs) → \(world.tabs(2))") }
        #expect(await world.save() == nil)
        #expect(world.saved == first)
    }

    /// The user drags a tab again and again. The saved order comes back each time, and the tabs
    /// that were not saved keep the order that the user gave them.
    @Test(arguments: [true, false]) func aDraggedTabGoesBackEachTime(_ restores: Bool) async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        world.add("Mail", on: 2)
        let ids = ["Notes", "Slides", "Brave"].map { world.add($0, on: 1) }
        await world.tour()
        let document = DesktopWorld.panes(["Notes", "Slides", "Brave"])
        _ = try await world.apply(document)
        await world.settle()
        #expect(await world.save() == nil)
        var new: [WindowID] = []
        for app in ["Chat", "Code"] { new.append(world.add(app, on: 1)); world.send(.created, new.last!); await world.settle() }
        for _ in 0..<3 {
            let pane = try #require(world.session(1)?.tabbedState?.panes.first)
            world.model.performTabbed(.move(new[1], pane: pane.id, index: 0))
            world.model.performTabbed(.move(ids[2], pane: pane.id, index: 0))
            await world.settle()
            for id in [new[0], ids[0]] { await world.click(id) }
            try #require(world.tabs(1)[0].map { $0.replacing("*", with: "") } == [ids[2], new[1], ids[0], ids[1], new[0]].map(\.rawValue), "\(world.tabs(1))")
            if restores { #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")") } else { _ = try await world.apply(document) }
            await world.settle()
            #expect(world.tabs(1) == [[ids[0].rawValue + "*"] + [ids[1], ids[2], new[1], new[0]].map(\.rawValue)], "\(world.tabs(1))")
        }
    }

    /// A new window of a saved app is a tab of another pane. Restore leaves it there.
    @Test func aNewTabStaysInItsPane() async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        world.add("Mail", on: 2)
        for app in ["Notes", "Slides", "Brave"] { world.add(app, on: 1) }
        await world.tour()
        _ = try await world.apply(DesktopWorld.panes(["Notes", "Slides"], ["Brave"]))
        await world.settle()
        #expect(await world.save() == nil)
        let new = world.add("Notes", on: 1)
        world.send(.created, new)
        await world.settle()
        world.model.performTabbed(.move(new, pane: try #require(world.session(1)?.tabbedState?.panes.last).id, index: 1))
        await world.settle()
        let before = world.session(1)?.tabbedState?.panes.map(\.tabs)
        try #require(before?.last?.last == new)
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.session(1)?.tabbedState?.panes.map(\.tabs) == before, "\(world.tabs(1))")
    }

    /// An app opens with more windows than the layout needs. The last one has the keyboard, and it is no tab of the layout.
    @Test func moreWindowsOfAnAppStayBehindTheTabOfTheLayout() async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        let notes = world.add("Notes", on: 1)
        world.launcher.quit = ["com.example.Brave"]
        world.launcher.opens = { [unowned world] bundle in for _ in 0..<3 { world.open(String(bundle.split(separator: ".").last!)) } }
        await world.tour()
        _ = try await world.apply(DesktopWorld.panes(["Notes", "Brave"]))
        await world.repeatFocus()
        #expect(world.tabs(1).first?.count == 4 && world.tabs(1).first?.first == notes.rawValue + "*", "\(world.tabs(1))")
        #expect(world.system.focusedID == notes)
    }

    /// A window of another desktop was minimized here. Restore opens it for a moment on this desktop,
    /// after this desktop was done. The saved tab still is in front at the end.
    @Test func aWindowThatPassesThroughLeavesTheTabInFront() async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        let notes = world.add("Notes", on: 1)
        world.add("Slides", on: 1)
        let brave = world.add("Brave", on: 3)
        world.add("Mail", on: 3)
        await world.tour()
        await world.click(notes)
        await world.go(to: 2)
        #expect(await world.save() == nil)
        await world.move(brave, to: 1)
        await world.click(brave)
        world.minimize(brave)
        await world.settle()
        await world.go(to: 2)
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.tour()
        #expect(world.carried == [brave] && world.place(brave) == 3)
        #expect(world.tabs(1).first?.contains(notes.rawValue + "*") == true, "\(world.tabs(1))")
    }

    /// The keyboard goes to another tab while the panes get their windows. Tabbed must not show it before Apply is done.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual]) func aFocusChangeDoesNotDisturbApply(_ target: LayoutMode) async throws {
        let (world, ids) = try await applyWorld(.tabbed)
        defer { world.close() }
        let brave = ids["Brave"]!, notes = ids["Notes"]!
        await world.click(brave)
        var document = DesktopWorld.columns("Mail", "Notes", "Brave")
        if target == .tabbed {
            document.mode = .tabbed
            document.groups = document.slots.map { .init(id: "group-" + $0.id, slots: [$0.id], selected: $0.id) }
            document.layout = .split(axis: .vertical, ratios: [0.3, 0.3, 0.4], children: document.groups.map { .group($0.id) })
        }
        if target == .manual {
            document.mode = .manual; document.layout = nil
            document.floats = document.slots.enumerated().map { .init(slot: $1.id, rect: .init(x: Double($0) / 3, y: 0, width: 1 / 3, height: 1)) }
        }
        var sent = false
        world.system.onFrameWrite = { [unowned world] _, _ in
            guard !sent else { return }
            sent = true
            world.system.focusedID = notes
            world.send(.focused, notes)
        }
        let run = try await world.apply(document)
        await world.settle()
        #expect(sent && run.result.placed == 3 && run.presentation.issues.isEmpty, "\(run.presentation.message)")
        #expect(["Mail", "Notes", "Brave"].allSatisfy { world.frame(ids[$0]!)!.size.width < 450 }, "\(world.frames)")
        #expect(world.model.activeMode(for: world.screen.id) == target)
    }

    /// The user is in BetterTile Settings, or BetterTile applies the layout by itself.
    @Test(arguments: ["Settings", "automatic"]) func theKeyboardStaysWhereItIs(_ way: String) async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        let notes = world.add("Notes", on: 1), slides = world.add("Slides", on: 1)
        await world.tour()
        await world.click(slides)
        let applier = try #require(world.model.savedLayoutApplier)
        let document = try SavedLayoutQuickCapture.document(from: applier.captureSetup(displayID: world.screen.id), existingNames: [])
        await world.click(notes)
        if way == "Settings" { world.system.frontmostOverride = getpid() }
        world.system.focusRequests = []
        if way == "Settings" { _ = try await world.apply(document) }
        else { await applier.apply(document, displayID: world.screen.id, automatic: true) }
        await world.settle()
        #expect(world.system.focusRequests.isEmpty && world.system.focusedID == notes)
        if way == "Settings" { #expect(world.tabs(1)[0].contains(slides.rawValue + "*"), "\(world.tabs(1))") }
    }

    /// A window that was alone in Adaptive shares its desktop with a new one now. Nothing is to do there,
    /// also when an app keeps a size of its own, or when a window of another saved desktop is there too.
    @Test(arguments: ["", "rows", "one width", "guest"]) func aNewWindowBesideASavedOneStays(_ what: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2), slides = world.add("Slides", on: 3)
        world.add("Chat", on: 3)
        if what == "rows" { world.system.sizeGrids[brave] = (.init(width: 0, height: 15), .init(width: 0, height: 11)) }
        if what == "one width" {
            world.system.frameReadbackTransform = {
                $0 == brave ? .init(origin: $1.origin, size: .init(width: min($1.size.width, 440), height: $1.size.height)) : $1
            }
        }
        await world.tour()
        await world.go(to: 2)
        #expect(await world.save() == nil)
        let notes = world.add("Notes", on: 2)
        world.send(.created, notes)
        await world.settle()
        let places = [brave, notes].map { world.frame($0)! }
        try #require(!places[0].approximatelyEquals(places[1], tolerance: 100))
        if what == "guest" { await world.move(slides, to: 2) }
        for _ in 0..<2 {
            #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
            await world.tour()
            #expect([brave, notes].map { world.frame($0)! } == places, "\(places) → \(world.frames)")
            #expect(world.place(slides) == 3)
            await world.go(to: 1)
        }
    }

    /// An app needs more room than at the save. In Tabbed the window goes behind the tabs beside it, and Restore says why.
    /// In Adaptive the app shows its new limit only when Restore places it, so Restore plans once more.
    @Test(arguments: [LayoutMode.tabbed, .bento]) func anAppThatNeedsMoreRoomNowStopsNothing(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let ids = ["Notes", "Slides", "Brave"].map { world.add($0, on: 2) }
        await world.tour()
        if mode == .tabbed {
            await world.go(to: 2)
            _ = try await world.apply(DesktopWorld.panes(["Notes"], ["Slides"], ["Brave"]))
            await world.go(to: 1)
        }
        #expect(await world.save() == nil)
        world.system.enforcedMinimumWidths[ids[0]] = mode == .tabbed ? 900 : 700
        if mode == .tabbed { world.edit(ids[0]) { $0.constraints.minimumSize = .init(width: 900, height: 300) } } else { world.system.measuresOnWrite = true }
        world.shuffle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        let note = " Notes needs more room than its place has, so it is behind another tab."
        #expect(world.model.statusMessage == "Setup restored on 4 desktops." + (mode == .tabbed ? note : ""))
        await world.settle()
        let frames = ids.map { world.frame($0)! }
        #expect(frames.allSatisfy { $0.maxX <= world.screen.visibleFrame.maxX + 1 }, "\(frames)")
        if mode == .tabbed {
            #expect(world.tabs(2) == [[ids[1].rawValue + "*", ids[0].rawValue], [ids[2].rawValue + "*"]], "\(world.tabs(2))")
        } else {
            #expect(Set(world.session(2)?.bentoState.root?.windowIDs ?? []) == Set(ids))
            #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.insetBy(dx: 1, dy: 1).intersection($1.insetBy(dx: 1, dy: 1)) == nil }, "\(frames)")
        }
    }

    /// Two apps need more room, and not both fit beside each other now. One floats inside the display,
    /// nothing covers another pane, and Restore says why. With `known`, one limit is known before Restore starts.
    @Test(arguments: [false, true], [2, 3]) func windowsThatNoLongerFitBesideEachOther(_ known: Bool, count: Int) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let names = ["Notes", "Slides", "Brave"].prefix(count), ids = names.map { world.add($0, on: 2) }
        await world.tour()
        #expect(await world.save() == nil)
        let saved = ids.sorted { (world.frame($0)!.minX, world.frame($0)!.minY) < (world.frame($1)!.minX, world.frame($1)!.minY) }
        world.system.enforcedMinimumWidths[saved[0]] = 500
        world.system.enforcedMinimumWidths[saved[count - 1]] = 700
        if known {
            world.edit(saved[0]) { $0.constraints.minimumSize = .init(width: 500, height: 100) }
            world.system.reportedConstraints[saved[0]] = world.system.windows.first { $0.id == saved[0] }?.constraints
        }
        world.system.measuresOnWrite = true
        for _ in 0..<2 {
            world.shuffle()
            #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
            let panes = world.session(2)?.bentoState.root?.windowIDs ?? [], area = world.screen.visibleFrame
            let floating = try #require(Set(ids).subtracting(panes).first)
            #expect(panes.count == count - 1)
            #expect(world.model.statusMessage == "Setup restored on 4 desktops. \(names[ids.firstIndex(of: floating)!]) needs more room than its place has, so it floats.")
            await world.settle()
            for id in ids { let frame = world.frame(id)!; #expect(frame.minX >= area.minX && frame.maxX <= area.maxX + 1, "\(id) \(frame)") }
            let frames = panes.map { world.frame($0)!.insetBy(dx: 1, dy: 1) }
            #expect(frames.indices.allSatisfy { i in frames.indices.allSatisfy { i == $0 || frames[i].intersection(frames[$0]) == nil } }, "\(frames)")
        }
    }

    /// Adaptive floats a window that has no room, and the user floats another one. After Restore, also in a new start of
    /// BetterTile, the first one gets a pane when there is room. The other one stays as it is.
    @Test(arguments: [false, true], [false, true]) func aWindowThatHadNoRoomGetsAPaneLater(_ restarts: Bool, _ floatsOne: Bool) async throws {
        var world = try DesktopWorld(mode: .bento)
        let apps = [("Notes", 200.0), ("Brave", 200), ("Slides", 600), ("Paint", 700)].filter { floatsOne || $0.0 != "Brave" }
        func open(_ app: (String, Double)) -> WindowID {
            let id = world.add(app.0, on: 1, .init(x: 20, y: 40, width: max(app.1, 300), height: 500))
            (world.system.enforcedMinimumWidths[id], world.system.enforcedMinimumHeights[id]) = (app.1, 450)
            return id
        }
        func ids() -> [String: WindowID] {
            Dictionary(uniqueKeysWithValues: world.system.windows.map { ($0.bundleIdentifier!.replacingOccurrences(of: "com.example.", with: ""), $0.id) })
        }
        world.system.measuresOnWrite = true
        for app in apps.dropLast(2) { _ = open(app) }
        await world.tour()
        if floatsOne {
            var document = DesktopWorld.columns("Notes")
            document.layout = .slot("pane-0")
            document.slots.append(.init(id: "float", prefer: [.app("com.example.Brave")]))
            document.floats = [.init(slot: "float", rect: .init(x: 0.1, y: 0.25, width: 0.3, height: 0.5))]
            let run = try await world.apply(document)
            #expect(run.result.unplaced == 0, "\(run.presentation.message)")
        }
        for app in apps.suffix(2) { world.send(.created, open(app)); await world.settle() }
        try #require(world.session(1)?.automaticallyFloatingWindowIDs == [ids()["Paint"]!])
        #expect(await world.save() == nil)
        if restarts {
            world = try DesktopWorld(mode: .bento, after: world)
            world.system.measuresOnWrite = true
            for app in apps { _ = open(app) }
            await world.tour()
        }
        defer { world.close() }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.session(1)?.bentoState.floatingWindowIDs == Set(["Brave", "Paint"].compactMap { ids()[$0] }))
        world.remove(ids()["Slides"]!)
        await world.settle()
        await world.go(to: 2); await world.go(to: 1); await world.settle()
        #expect(world.session(1)?.bentoState.floatingWindowIDs == Set(["Brave"].compactMap { ids()[$0] }))
        #expect(Set(world.session(1)?.bentoState.root?.windowIDs ?? []) == Set(["Notes", "Paint"].compactMap { ids()[$0] }))
    }

    /// Mail and Notes do not fit beside each other on the small display. The user did not choose that one floats, so
    /// both have a pane as soon as the display is large again.
    @Test func aWindowWithoutRoomOnASmallDisplayGetsItsPaneBack() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        await world.resize(.init(width: 2000, height: 800))
        world.system.measuresOnWrite = true
        let ids = ["Mail", "Notes"].map { app in
            let id = world.add(app, on: 1, .init(x: 60, y: 60, width: 900, height: 700))
            (world.system.enforcedMinimumWidths[id], world.system.enforcedMinimumHeights[id]) = (700, 500)
            return id
        }
        await world.tour()
        try #require(Set(world.session(1)?.bentoState.root?.windowIDs ?? []) == Set(ids))
        #expect(await world.save() == nil)
        await world.go(to: 2)
        await world.resize(.init(width: 1200, height: 800))
        #expect(await world.restore() == nil)
        await world.go(to: 1); await world.settle()
        let small = world.session(1)
        #expect(small?.bentoState.floatingWindowIDs.count == 1 && small?.bentoState.floatingWindowIDs == small?.automaticallyFloatingWindowIDs)
        await world.resize(.init(width: 2000, height: 800))
        await world.go(to: 2); await world.go(to: 1); await world.settle()
        #expect(Set(world.session(1)?.bentoState.root?.windowIDs ?? []) == Set(ids))
    }

    /// Four apps that need more room than their panes have. Adaptive placed them one after another, the last one partly below the display.
    @Test(arguments: ["nothing", "windows", "a window in the Dock", "an app that quit"])
    func aCrowdedDesktopThatDidNotChangeStaysAsItIs(_ change: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        await world.resize(.init(width: 1440, height: 841))
        world.system.measuresOnWrite = true
        let apps: [(name: String, width: Double, height: Double)] = [("Slack", 640, 480), ("Figma", 800, 600), ("Notes", 300, 300), ("Mail", 660, 400)]
        var ids = [WindowID]()
        for app in apps {
            let start = Double(ids.count) * 30
            let id = world.add(app.name, on: 1, .init(x: start, y: start, width: max(700, app.width), height: max(520, app.height)))
            (world.system.enforcedMinimumWidths[id], world.system.enforcedMinimumHeights[id]) = (app.width, app.height)
            ids.append(id)
        }
        func places() -> [WindowID: BTRect] {
            world.system.windows.filter { ids.contains($0.id) }.reduce(into: [:]) { $0[$1.id] = $1.frame }
        }
        await world.tour()
        let saved = places(), panes = world.session(1)?.bentoState.root?.windowIDs
        try #require(panes?.count == 3)
        #expect(await world.save() == nil)
        switch change {
        case "windows":
            for id in ids { world.system.windows[world.system.windows.firstIndex { $0.id == id }!].frame.origin.x += 30 }
        case "a window in the Dock": world.minimize(ids[2])
        case "an app that quit": world.remove(ids[2])
        default: break
        }
        for _ in 0..<2 {
            #expect(await world.restore() == nil)
            await world.go(to: 1); await world.settle()
            let now = places()
            #expect(now.values.allSatisfy { $0.minX >= 0 && $0.maxX <= 1440 && $0.minY >= 0 && $0.maxY <= 841 })
            guard change == "nothing" else { continue }
            #expect(world.session(1)?.bentoState.root?.windowIDs == panes)
            for id in ids { #expect(now[id] == saved[id]?.moved(into: world.screen.visibleFrame)) }
        }
        if change == "nothing" { #expect(places().filter { saved[$0.key] != $0.value }.count == 1) }
    }

    /// A change that moves a window by only a few points, or not at all, is still a change. The next save has to be equal to the first.
    @Test(arguments: ["the gap", "the empty pane"]) func aSmallChangeIsNotOverlooked(_ change: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.model.configuration.singleWindowPlacement = nil
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2)
        let slides = world.add("Slides", on: change == "the gap" ? 2 : 3)
        await world.tour()
        await world.go(to: 2)
        if change == "the empty pane" { await world.click(brave); world.model.perform(.leftHalf); await world.settle() }
        #expect(await world.save() == nil)
        let saved = world.saved
        if change == "the gap" {
            for mode in [LayoutMode.tabbed, .bento] { world.model.setActiveMode(mode, on: world.screen.id); await world.settle() }
        } else { await world.move(slides, to: 2); await world.go(to: 2); await world.settle() }
        #expect(await world.restore() == nil)
        await world.go(to: 2); await world.settle()
        #expect(await world.save() == nil)
        #expect(world.saved == saved)
    }

    /// Adaptive, with one window on the desktop.
    @Test(arguments: ["snapped after the save", "closed", "minimized", "on another desktop"])
    func aWindowAloneGoesBackToItsPlace(_ change: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2)
        await world.tour()
        await world.go(to: 2)
        await world.click(brave)
        if change != "snapped after the save" { world.model.perform(.leftHalf); await world.settle() }
        let saved = try #require(world.frame(brave))
        #expect(await world.save() == nil)
        await world.go(to: 2)
        await world.click(brave)
        switch change {
        case "snapped after the save": world.model.perform(.leftHalf)
        case "closed": world.remove(brave)
        case "minimized": world.minimize(brave)
        default: await world.move(brave, to: 3)
        }
        await world.settle()
        #expect(await world.restore() == nil)
        await world.settle()
        let id = try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Brave" }?.id)
        #expect(world.place(id) == 2)
        #expect(world.frame(id) == saved)
    }

    /// Maximize shows one window and minimizes the others. Then the user closes the large one.
    @Test(arguments: ["closed", "on another desktop", "Manual", "Tabbed"], ["Save", "Restore"])
    func aLeftoverFocusModeStopsNothing(_ change: String, _ command: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 2)
        world.add("Notes", on: 2)
        world.add("Brave", on: 1)
        await world.tour()
        if command == "Restore" { #expect(await world.save() == nil) }
        await world.go(to: 2)
        await world.click(mail)
        world.model.perform(.maximize)
        await world.settle()
        switch change {
        case "closed": world.remove(mail)
        case "Manual": world.model.setActiveMode(.manual, on: world.screen.id)
        case "Tabbed": world.model.setActiveMode(.tabbed, on: world.screen.id)
        default: await world.move(mail, to: 3)
        }
        await world.settle()
        await world.go(to: 1)
        await world.settle()
        var pauses = 0
        world.onPause = { pauses += 1 }
        let problem = command == "Save" ? await world.save() : await world.restore()
        #expect(problem == nil)
        #expect(pauses < 200, "\(pauses) looks, \(world.visits.count) visits")
    }

    /// Both windows of the layout are on this desktop. Focus mode has one of them in the Dock.
    /// Another desktop is in Focus mode too. Apply has nothing to do there.
    @Test(arguments: [false, true]) func applyInFocusModeOpensNoSecondWindow(_ named: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), brave = world.add("Brave", on: 2)
        world.add("Notes", on: 1); world.add("Slides", on: 2)
        await world.tour()
        for (space, window) in [(UInt64(2), brave), (1, mail)] {
            await world.go(to: space)
            await world.click(window)
            world.model.perform(.maximize)
            await world.settle()
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"), named: named)
        await world.settle()
        #expect(run.result.placed == 2)
        #expect(world.newWindows + world.launcher.launches == [])
        #expect(world.system.windows.count == 4 && world.visits.isEmpty)
        #expect(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
    }

    /// Another desktop is in Focus mode, and a window opens while Apply gets its own desktop ready. Apply waits, and
    /// goes nowhere.
    @Test(arguments: [true, false]) func applyLeavesFocusModeOfAnotherDesktopOnWhileAWindowOpens(_ fullScreen: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), brave = world.add("Brave", on: 2)
        world.add("Notes", on: 1); world.add("Slides", on: 2)
        await world.tour()
        for (space, window) in [(UInt64(2), brave), (1, mail)] {
            await world.go(to: space)
            guard space == 2 || !fullScreen else { break }
            await world.click(window)
            world.model.perform(.maximize)
            await world.settle()
        }
        if fullScreen {
            world.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 9)]
            world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 9)
        }
        var opened = false
        world.onPause = { [unowned world] in
            guard !opened, world.current == 1, world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2] else { return }
            opened = true
            world.open("Preview")
        }
        #expect(try await world.apply(DesktopWorld.columns("Mail", "Notes")).result.placed == 2)
        await world.settle()
        #expect(opened && world.visits.isEmpty, "\(world.visits)")
        #expect(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
    }

    /// Apply opens an app or gets a window. Focus mode ends only on the desktop that gives a window.
    @Test(arguments: ["closed", "in the Dock", "on another desktop"]) func applyEndsFocusModeOnlyWhereAWindowComesFrom(_ missing: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Paint", on: 3)
        let brave = world.add("Brave", on: 2), slides = world.add("Slides", on: 2)
        await world.tour()
        await world.go(to: 2)
        await world.startFocusMode(brave)
        await world.go(to: 1); await world.settle()
        world.launcher.quit = ["com.example.Notes"]
        let app = ["closed": "Notes", "in the Dock": "Slides"][missing] ?? "Paint"
        #expect(try await world.apply(DesktopWorld.columns("Mail", app)).result.placed == 2)
        await world.settle()
        #expect(world.system.windows.filter { $0.bundleIdentifier == "com.example." + app }.count == 1 && world.current == 1)
        #expect(world.model.focusModeDesktops.map(\.spaceID.rawValue) == (app == "Slides" ? [] : [2]))
        #expect(world.system.windows.first { $0.id == slides }?.isMinimized == (app != "Slides") && world.place(brave) == 2)
    }

    /// The user goes to another desktop right after choosing the layout. Apply comes back and finishes.
    @Test(arguments: 1...4) func theUserLeavesWhileApplyBegins(_ pause: Int) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1)
        let brave = world.add("Brave", on: 3)
        await world.tour()
        var pauses = 0
        world.onPause = { [unowned world] in
            pauses += 1
            if pauses == pause { await world.go(to: 4) }
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes", "Brave"))
        await world.settle()
        #expect(run.result.placed == 3, "\(run.presentation.message)")
        #expect(world.current == 1 && world.place(brave) == 1)
    }

    /// The user is still busy, so Apply waits. Meanwhile the app opens its window itself.
    @Test(arguments: [LayoutMode.bento, .tabbed]) func aWindowThatOpensWhileApplyWaitsIsTheWindow(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Brave", on: 2)
        await world.tour()
        world.launcher.quit = ["com.example.Notes"]
        world.clicks = 4
        var looks = 0
        world.onPause = { [unowned world] in
            looks += 1
            guard looks == 2 else { return }
            world.launcher.quit = []
            world.open("Notes")
        }
        let document = mode == .bento ? DesktopWorld.columns("Mail", "Notes") : DesktopWorld.panes(["Mail"], ["Notes"])
        #expect(try await world.apply(document).result.placed == 2)
        #expect(looks > 2 && world.newWindows + world.launcher.launches == [] && world.system.windows.count == 3)
    }

    /// Manual puts the windows back where they were before the last Tabbed layout, not before an earlier one.
    @Test func manualAfterATabbedLayoutHasTheLastPlaces() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let ids = [world.add("Mail", on: 1), world.add("Notes", on: 1)]
        await world.tour()
        for mode in [LayoutMode.tabbed, .manual] { world.model.setActiveMode(mode, on: world.screen.id); await world.settle() }
        for (id, x) in zip(ids, [500.0, 30]) {
            world.edit(id) { $0.frame = .init(x: x, y: 200, width: 450, height: 380) }
            world.send(.moved, id); world.send(.resized, id)
        }
        await world.settle()
        let before = world.frames
        #expect(try await world.apply(DesktopWorld.panes(["Notes"], ["Mail"])).result.placed == 2)
        await world.settle()
        #expect(world.frames != before)
        world.model.setActiveMode(.manual, on: world.screen.id)
        await world.settle()
        #expect(world.frames == before, "\(before) \(world.frames)")
    }

    /// An app keeps its own shape in its pane. The desktop is in Tabbed also when it shows again.
    @Test(arguments: [false, true]) func aTabbedDesktopWithAnAppThatRefusesItsPaneStaysTabbed(_ restoring: Bool) async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        world.system.measuresOnWrite = true
        world.add("Mail", on: 2)
        let video = world.add("Video", on: 1, .init(x: 100, y: 80, width: 640, height: 360))
        world.add("Notes", on: 1)
        world.system.frameReadbackTransform = { window, frame in
            guard window == video else { return frame }
            return .init(x: frame.minX, y: frame.minY, width: frame.size.width, height: (frame.size.width * 9 / 16).rounded())
        }
        await world.tour()
        #expect(try await world.apply(DesktopWorld.panes(["Video"], ["Notes"])).result.placed == 2)
        await world.settle()
        if restoring {
            #expect(await world.save() == nil)
            #expect(await world.restore() == nil)
            await world.settle()
        }
        for _ in 0..<2 {
            await world.go(to: 2); await world.settle(1)
            await world.go(to: 1); await world.settle(1)
            #expect(world.session(1)?.mode == .tabbed && world.session(1)?.tabbedState?.panes.count == 2)
        }
    }

    /// Only one window of the layout comes. The other pane stays empty.
    @Test(arguments: [LayoutMode.tabbed, .manual, .bento])
    func anEmptyPaneOfALayoutStaysEmptyAfterAVisit(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        world.launcher.opens = { _ in }
        world.launcher.quit = ["com.example.Notes"]
        await world.tour()
        _ = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        await world.settle()
        let applied = try #require(world.frame(mail))
        #expect(applied.size.width < 600)
        await world.tour()
        #expect(world.frame(mail) == applied)
    }

    /// Two apps side by side need more than the display. macOS shows each limit only when the window is placed.
    @Test(arguments: [0.3, 0.4, 0.6, 0.7], [LayoutMode.tabbed, .manual]) func twoLargeAppsStayInsideTheDisplay(_ ratio: Double, _ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.system.measuresOnWrite = true
        for app in ["Mail", "Notes"] {
            let id = world.add(app, on: 1, .init(x: 60, y: 60, width: 620, height: 460))
            world.system.enforcedMinimumWidths[id] = 560
        }
        await world.tour()
        var document = DesktopWorld.panes(["Mail"], ["Notes"])
        document.layout = .split(axis: .vertical, ratios: [ratio, 1 - ratio], children: document.groups.map { .group($0.id) })
        if mode == .manual {
            (document.mode, document.layout, document.groups) = (.manual, nil, [])
            document.windows = zip(document.slots, [(0, ratio), (ratio, 1 - ratio)]).map { .init(slot: $0.id, rect: .init(x: $1.0, y: 0, width: $1.1, height: 1)) }
        }
        let run = try await world.apply(document)
        await world.settle()
        #expect(run.result.placed == (mode == .manual ? 2 : 1))
        for window in world.system.windows {
            #expect(window.frame.maxX <= world.screen.visibleFrame.maxX + (mode == .manual ? 0 : 24), "\(window.bundleIdentifier ?? "") \(window.frame) “\(run.presentation.message)”")
        }
    }

    /// A tab behind the front one is larger than its pane. No part of it is past the edge, and a second Apply changes nothing.
    @Test func aLargeHiddenTabStaysInsideTheDisplay() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.system.measuresOnWrite = true
        let ids = ["Mail", "Notes", "Slides"].map { world.add($0, on: 1, .init(x: 60, y: 60, width: 720, height: 460)) }
        world.system.enforcedMinimumWidths[ids[2]] = 700
        await world.tour()
        let before = world.frames, document = DesktopWorld.panes(["Mail"], ["Notes", "Slides"])
        #expect(try await world.apply(document).offersUndo)
        await world.settle()
        let once = world.frames
        #expect(world.tabs(1) == [[ids[0].rawValue + "*"], [ids[1].rawValue + "*", ids[2].rawValue]])
        #expect(once[ids[2]]?.size.width == 700 && once[ids[2]]?.maxX == world.screen.visibleFrame.maxX, "\(once)")
        var isDone = false
        Task { await world.model.savedLayoutApplier?.undoLastApply(); isDone = true }
        #expect(await world.system.waitFor { isDone })
        #expect(world.frames == before)
        for _ in 0..<2 {
            _ = try await world.apply(document)
            await world.settle()
            #expect(world.frames == once, "\(once) \(world.frames)")
        }
    }

    /// An app needs more height than its pane has, so it floats there. Only then it shows that it is wider too.
    @Test(arguments: [LayoutMode.manual, .bento, .tabbed]) func aWindowThatFloatsInsteadOfItsPaneStaysInsideTheDisplay(_ before: LayoutMode) async throws {
        let world = try DesktopWorld(mode: before)
        defer { world.close() }
        world.system.measuresOnWrite = true
        let ids = [("Mail", 200.0, 200.0), ("Brave", 450, 500), ("Paint", 600, 200), ("Notes", 300, 500)].map { app, width, height in
            let id = world.add(app, on: 1, .init(x: 20, y: 40, width: max(520, width), height: 520))
            (world.system.enforcedMinimumWidths[id], world.system.enforcedMinimumHeights[id]) = (width, height)
            return id
        }
        for id in [ids[1], ids[3]] {
            world.edit(id) { $0.constraints.minimumSize = .init(width: 100, height: 500) }
            world.system.reportedConstraints[id] = world.system.windows.first { $0.id == id }?.constraints
        }
        await world.tour()
        var document = DesktopWorld.columns("Mail", "Brave", "Paint", "Notes")
        document.layout = .split(axis: .vertical, ratios: [0.65, 0.35], children: [.slot("pane-0"),
            .split(axis: .horizontal, ratios: [0.6, 0.4], children: [.slot("pane-1"),
                .split(axis: .vertical, ratios: [0.6, 0.4], children: [.slot("pane-2"), .slot("pane-3")])])])
        let run = try await world.apply(document)
        #expect(run.presentation.pillDetail.contains("Notes is larger than its pane, so it floats."), "\(run.presentation.pillDetail)")
        await world.settle()
        let frame = try #require(world.frame(ids[3])), area = world.screen.visibleFrame
        #expect(frame.size.width == 300 && frame.maxX <= area.maxX + 1 && frame.maxY <= area.maxY + 1, "\(frame)")
    }

    /// A window that is not in the layout was in front. The second Apply has nothing to do.
    @Test func aRepeatedApplyKeepsTheTabInFront() async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        for app in ["Mail", "Notes", "Term"] { world.add(app, on: 1) }
        let safari = world.add("Safari", on: 1)
        await world.tour()
        await world.click(safari)
        let document = DesktopWorld.panes(["Mail", "Notes"], ["Term"])
        _ = try await world.apply(document)
        await world.settle()
        let once = world.tabs(1), keyboard = world.system.focusedID
        let again = try await world.apply(document)
        await world.settle()
        #expect(world.tabs(1) == once)
        #expect(world.system.focusedID == keyboard)
        #expect(!again.offersUndo)
    }

    /// Calculator keeps its size and gets no Adaptive pane. The app beside it is not alone, but it has no neighbor.
    @Test(arguments: ["fixed size", "guest"]) func aWindowWithoutANeighborGoesBackToItsPlace(_ beside: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2)
        func other(on space: UInt64) -> WindowID {
            let id = world.add("Calculator", on: space, .init(x: 300, y: 200, width: 230, height: 400))
            if beside == "fixed size" { world.edit(id) { $0.constraints = .init(isMovable: true, isResizable: false) } }
            return id
        }
        if beside == "fixed size" { _ = other(on: 2) }
        await world.tour()
        await world.go(to: 2)
        await world.click(brave)
        world.model.perform(.leftHalf)
        await world.settle()
        let saved = try #require(world.frame(brave))
        #expect(saved.size.width < 600)
        #expect(await world.save() == nil)
        if beside == "guest" { world.send(.created, other(on: 3)); await world.tour() }
        await world.go(to: 2)
        await world.click(brave)
        world.model.perform(.rightHalf)
        await world.settle()
        #expect(world.frame(brave) != saved)
        #expect(await world.restore() == nil)
        await world.tour()
        #expect(world.frame(brave) == saved)
    }

    /// The two windows covered each other before Apply. Undo puts them back that way.
    @Test(arguments: [LayoutMode.bento, .manual]) func undoBringsBackWindowsThatCoverEachOther(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        let mail = world.add("Mail", on: 1, .init(x: 60, y: 60, width: 620, height: 460))
        let notes = world.add("Notes", on: 1, .init(x: 200, y: 120, width: 620, height: 460))
        await world.tour()
        if mode == .bento {
            // An app made its window larger, and Adaptive has not answered yet.
            try #require(world.session(1)?.bentoState.root.map { Set($0.windowIDs) } == [mail, notes])
            let right = try #require(world.system.windows.max { $0.frame.minX < $1.frame.minX }).id
            world.edit(right) { $0.frame.origin.x -= 90; $0.frame.size.width += 90 }
        }
        let before = world.frames
        #expect(BentoLayoutVerifier.overlappingWindowIDs(before) == [mail, notes])
        let run = try await world.apply(DesktopWorld.columns("Notes", "Mail"))
        await world.settle()
        #expect(run.offersUndo)
        #expect(world.frames != before)
        var isDone = false
        Task { await world.model.savedLayoutApplier?.undoLastApply(); isDone = true }
        #expect(await world.system.waitFor { isDone })
        #expect(world.model.savedLayoutApplier?.lastRun?.result.issues.isEmpty != false)
        #expect(world.frame(mail) == before[mail] && world.frame(notes) == before[notes], "\(world.frames)")
    }

    /// Every saved tab of a pane was closed. The new tab that is left there stays, though the other pane has its app.
    @Test func aNewTabStaysWhenTheTabsOfItsPaneComeBack() async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        world.add("Mail", on: 2)
        let ids = ["Notes", "Slides", "Brave"].map { world.add($0, on: 1) }
        await world.tour()
        _ = try await world.apply(DesktopWorld.panes(["Notes", "Slides"], ["Brave"]))
        await world.settle()
        #expect(await world.save() == nil)
        let new = world.add("Notes", on: 1)
        world.send(.created, new)
        await world.settle()
        world.model.performTabbed(.move(new, pane: try #require(world.session(1)?.tabbedState?.panes.last).id, index: 1))
        await world.settle()
        world.launcher.quit = ["com.example.Brave"]
        world.remove(ids[2])
        await world.settle()
        try #require(world.session(1)?.tabbedState?.panes.map(\.tabs) == [[ids[0], ids[1]], [new]], "\(world.tabs(1))")
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        let brave = try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Brave" }?.id)
        let panes = world.session(1)?.tabbedState?.panes.map { Set($0.tabs) }
        #expect(panes == [[ids[0], ids[1]], [new, brave]], "\(world.tabs(1))")
    }

    /// An app that needs more than the display starts at its left edge. The next Restore changes nothing, and a later one
    /// brings the window back to its place when the app needs less.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual], [true, false]) func anAppWiderThanTheDisplayStaysOnIt(_ mode: LayoutMode, _ reported: Bool) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let slides = world.add("Slides", on: 2)
        world.add("Notes", on: 2)
        await world.tour()
        #expect(await world.save() == nil)
        let saved = world.frames
        world.system.enforcedMinimumWidths[slides] = world.screen.visibleFrame.size.width + 200
        world.system.measuresOnWrite = true
        if reported {
            await world.go(to: 2)
            world.edit(slides) { $0.frame = .init(x: 400, y: 0, width: world.screen.visibleFrame.size.width + 200, height: 600) }
            world.send(.resized, slides)
            await world.settle()
        } else { world.shuffle() }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.frame(slides)?.minX == world.screen.visibleFrame.minX, "\(world.frames)")
        if mode == .bento { #expect(world.model.statusMessage?.contains("Slides") == true, "\(world.model.statusMessage ?? "")") }
        let once = world.frames, panes = world.session(2)?.bentoState.root
        #expect(await world.restore() == nil)
        await world.settle()
        #expect(world.frames == once && world.session(2)?.bentoState.root == panes, "\(once) \(world.frames)")
        world.system.enforcedMinimumWidths[slides] = nil
        world.shuffle()
        #expect(await world.restore() == nil)
        await world.settle()
        #expect(saved.allSatisfy { world.frame($0.key)?.approximatelyEquals($0.value) == true }, "\(saved) \(world.frames)")
    }

    /// The only window of a desktop needs more than the display. No pane fits it, and it still starts at the left edge.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual]) func aLoneWindowWiderThanTheDisplayStaysOnIt(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let slides = world.add("Slides", on: 2), area = world.screen.visibleFrame
        await world.tour()
        #expect(await world.save() == nil)
        world.system.enforcedMinimumWidths[slides] = area.size.width + 200
        world.system.measuresOnWrite = true
        await world.go(to: 2)
        world.edit(slides) { $0.frame = .init(x: 400, y: 0, width: area.size.width + 200, height: 600) }
        world.send(.resized, slides)
        await world.settle()
        for _ in 0..<2 {
            await world.go(to: 1); await world.settle()
            #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
            await world.settle()
            #expect(world.frame(slides)?.minX == area.minX && world.frame(slides)?.size.width == area.size.width + 200, "\(world.frames)")
        }
    }

    /// Another window opened beside the saved one, and the user moved it a little. Restore covers neither.
    @Test func aNewWindowThatTheUserMovedStaysBesideTheSavedOne() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2)
        await world.tour()
        #expect(await world.save() == nil)
        await world.go(to: 2)
        let notes = world.add("Notes", on: 2)
        world.send(.created, notes)
        await world.settle()
        let pane = try #require(world.frame(notes))
        await world.click(notes)
        world.model.perform(pane.minX > 0 ? .moveLeft : .moveRight)
        await world.settle()
        let before = world.frames
        #expect(before[notes] != pane)
        try #require(world.session(2)?.bentoState.root.map { Set($0.windowIDs) } == [brave, notes])
        #expect(await world.restore() == nil)
        await world.settle()
        #expect(world.frames == before, "\(before) \(world.frames)")
    }

    /// Saved on a large display. The small one has no room for both apps beside each other, and macOS shows that only
    /// when the windows are placed. One Restore is enough.
    @Test(arguments: [(800.0, 800.0), (940, 800), (900, 600)]) func aSetupOfALargeDisplayFitsTheSmallOne(_ widths: (Double, Double)) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        await world.resize(.init(width: 2560, height: 1400))
        world.system.measuresOnWrite = true
        for (app, width) in [("Mail", widths.0), ("Notes", widths.1)] {
            world.system.enforcedMinimumWidths[world.add(app, on: 1, .init(x: 60, y: 60, width: 1000, height: 700))] = width
        }
        world.add("Brave", on: 2)
        await world.tour()
        var document = DesktopWorld.columns("Mail", "Notes")
        document.layout = .split(axis: .vertical, ratios: [0.4, 0.6], children: document.slots.map { .slot($0.id) })
        _ = try await world.apply(document)
        #expect(await world.save() == nil)
        let large = world.frames
        // On the second day the limits of the apps are known.
        for day in 1...2 {
            await world.go(to: 2)
            await world.resize(.init(width: 1440, height: 860))
            #expect(await world.restore() == nil)
            await world.settle()
            let once = world.frames
            for window in world.system.windows {
                #expect(window.frame.maxX <= 1441 && window.frame.maxY <= 861, "\(day) \(window.bundleIdentifier ?? "") \(window.frame)")
            }
            #expect(await world.restore() == nil)
            await world.settle()
            #expect(world.frames == once)
            await world.resize(.init(width: 2560, height: 1400))
            #expect(await world.restore() == nil)
            await world.settle()
            #expect(world.frames == large)
        }
    }

    /// A video player keeps the shape of its window and refuses its pane, so Adaptive tries again and again.
    @Test func anAppThatRefusesItsPaneDoesNotSlowRestore() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.system.measuresOnWrite = true
        world.add("Mail", on: 1)
        let video = world.add("Video", on: 2, .init(x: 100, y: 80, width: 640, height: 360))
        world.system.frameReadbackTransform = { window, frame in
            guard window == video else { return frame }
            return .init(x: frame.minX, y: frame.minY, width: (frame.size.height * 16 / 9).rounded(), height: frame.size.height)
        }
        world.add("Notes", on: 2, .init(x: 300, y: 200, width: 500, height: 420))
        await world.tour()
        #expect(await world.save() == nil)
        for _ in 0..<3 {
            var pauses = 0
            world.onPause = { pauses += 1 }
            #expect(await world.restore() == nil)
            #expect(pauses < 30, "\(pauses) looks")
            await world.settle()
        }
    }

    /// One window never comes along. The others do with one kind of shortcut.
    @Test(arguments: [false, true], [0, 1, 2, 3]) func everyWindowGetsBothKindsOfShortcut(_ working: Bool, stuck: Int) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let windows = (0..<(stuck < 2 ? 2 : 3)).map { _ in world.add("Brave", on: 2) }
        await world.tour()
        #expect(await world.save() == nil)
        for id in windows { world.system.desktopObservation?.windowMembership[id] = [.init(rawValue: 4)] }
        await world.tour()
        world.workingShortcuts = working
        world.stuck = [windows[stuck % 2]]
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        for id in windows { #expect(world.place(id) == (world.stuck.contains(id) ? 4 : 2), "\(world.carryTries)") }
        for id in windows {
            let kinds = world.carryTries.filter { $0.window == id }.map(\.usesOther)
            #expect(zip(kinds, kinds.dropFirst()).allSatisfy { $0 != $1 }, "\(world.carryTries)")
        }
    }

    /// Two windows of one app stand side by side, and the user swapped them.
    @Test(arguments: [LayoutMode.bento, .manual], [false, true])
    func swappedWindowsOfAnAppGoBack(_ mode: LayoutMode, areOpenedByRestore: Bool) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        var left = world.add("Brave", on: 2), right = world.add("Brave", on: 2)
        if mode == .manual {
            world.edit(left) { $0.frame = .init(x: 0, y: 0, width: 480, height: 700) }
            world.edit(right) { $0.frame = .init(x: 500, y: 0, width: 480, height: 700) }
        }
        await world.tour()
        #expect(await world.save() == nil)
        let first = try #require(world.frame(left)), second = try #require(world.frame(right))
        #expect(!first.approximatelyEquals(second, tolerance: 100))
        if areOpenedByRestore {
            world.remove(left)
            world.remove(right)
            world.launcher.quit = ["com.example.Brave"]
            world.launcher.opens = { [unowned world] _ in for _ in 0..<2 { world.send(.created, world.add("Brave", on: world.current)) } }
            await world.settle()
            #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
            await world.settle()
            let now = world.system.windows.filter { $0.bundleIdentifier == "com.example.Brave" }
            try #require(now.count == 2)
            left = try #require(now.first { $0.frame.approximatelyEquals(first, tolerance: 2) }).id
            right = try #require(now.first { $0.frame.approximatelyEquals(second, tolerance: 2) }).id
        }
        for _ in 0..<2 {
            await world.go(to: 2)
            world.edit(left) { $0.frame = second }
            world.edit(right) { $0.frame = first }
            world.send(.moved, left)
            world.send(.moved, right)
            await world.settle()
            await world.go(to: 1)
            #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
            await world.settle()
            #expect(world.frame(left)?.approximatelyEquals(first, tolerance: 2) == true && world.frame(right)?.approximatelyEquals(second, tolerance: 2) == true)
        }
    }

    /// Another app exchanged two windows, and Adaptive did not follow. A new save counts what the screen shows.
    @Test(arguments: [LayoutMode.bento, .manual]) func aNewSaveCountsTheNewPlaces(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let left = world.add("Brave", on: 2, .init(x: 20, y: 40, width: 460, height: 700))
        let right = world.add("Brave", on: 2, .init(x: 500, y: 40, width: 460, height: 700))
        await world.tour()
        #expect(await world.save() == nil)
        let places = world.frames
        await world.go(to: 2)
        world.edit(left) { $0.frame = places[right]! }
        world.edit(right) { $0.frame = places[left]! }
        #expect(await world.save() == nil)
        world.shuffle()
        await world.go(to: 1)
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.frame(left)?.approximatelyEquals(places[right]!, tolerance: 2) == true && world.frame(right)?.approximatelyEquals(places[left]!, tolerance: 2) == true)
    }

    /// Two windows of an app stand side by side, and the user closes one. The other keeps its place, and the new one gets
    /// the place that is free, wherever the app opens it. A second Restore changes nothing.
    @Test(arguments: [LayoutMode.bento, .manual], [("left", true), ("left", false), ("right", true), ("right", false)])
    func theOtherWindowOfAnAppKeepsItsPlace(_ mode: LayoutMode, _ way: (closed: String, opensBeside: Bool)) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let left = world.add("Brave", on: 2, .init(x: 20, y: 40, width: 460, height: 700))
        let right = world.add("Brave", on: 2, .init(x: 500, y: 40, width: 460, height: 700))
        await world.tour()
        #expect(await world.save() == nil)
        let (gone, kept) = way.closed == "left" ? (left, right) : (right, left)
        let free = try #require(world.frame(gone)), own = try #require(world.frame(kept))
        world.remove(gone)
        await world.settle()
        world.launcher.opens = { [unowned world] _ in
            let front = world.frame(kept)!
            let beside = BTRect(x: front.minX + 22, y: front.minY + 22, width: front.size.width, height: front.size.height)
            world.send(.created, world.add("Brave", on: world.current, way.opensBeside ? beside : .init(x: 200, y: 100, width: 600, height: 600)))
        }
        for _ in 0..<2 {
            #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
            await world.settle()
            let new = try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Brave" && $0.id != kept })
            #expect(world.frame(kept)?.approximatelyEquals(own, tolerance: 2) == true, "\(world.frame(kept)!) \(own)")
            #expect(new.frame.approximatelyEquals(free, tolerance: 2), "\(new.frame) \(free)")
        }
    }

    /// The user chooses another scale for the display and closes one of two windows. The other keeps its pane.
    @Test func savedPlacesFollowTheSizeOfTheDisplay() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let left = world.add("Brave", on: 2), right = world.add("Brave", on: 2)
        await world.tour()
        #expect(await world.save() == nil)
        let place = NormalizedRect(frame: world.frame(right)!, in: world.screen.visibleFrame)
        world.system.availableDisplays[0].frame = .init(x: 0, y: 0, width: 1800, height: 1170)
        world.system.availableDisplays[0].visibleFrame = world.screen.frame
        world.model.handleDisplayReconfiguration([.beginConfigurationFlag])
        world.model.handleDisplayReconfiguration([.setModeFlag])
        await world.settle()
        world.remove(left)
        await world.settle()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        let goal = place.frame(in: world.screen.visibleFrame)
        #expect(world.system.windows.count { $0.bundleIdentifier == "com.example.Brave" } == 2)
        #expect(world.frame(right)?.approximatelyEquals(goal, tolerance: 5) == true, "\(world.frame(right)!) \(goal)")
    }

    /// macOS gives the desktops new numbers, as after a display was away. Restore still knows the windows.
    @Test func windowsAreKnownWhenDesktopsGetNewNumbers() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let left = world.add("Brave", on: 2, .init(x: 20, y: 40, width: 460, height: 700))
        let right = world.add("Brave", on: 2, .init(x: 500, y: 40, width: 460, height: 700))
        await world.tour()
        #expect(await world.save() == nil)
        let places = world.frames
        world.renumberDesktops(by: 10)
        await world.go(to: 12)
        world.edit(left) { $0.frame = places[right]! }
        world.edit(right) { $0.frame = places[left]! }
        await world.settle()
        await world.go(to: 11)
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        #expect(world.runtime.homes[right]?.spaceID.rawValue == 12)
        #expect(world.frames == places, "\(places) → \(world.frames)")
    }

    /// The window of Desktop 2 was closed, and the one of Desktop 4 stands at its place. That one goes home, and the
    /// new one gets the place.
    @Test(arguments: [LayoutMode.bento, .manual]) func aWindowOfAnotherDesktopTakesNoPlace(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let first = world.add("Brave", on: 2, .init(x: 20, y: 20, width: 460, height: 700))
        world.add("Notes", on: 2, .init(x: 520, y: 60, width: 440, height: 600))
        let second = world.add("Brave", on: 4, .init(x: 200, y: 100, width: 700, height: 600))
        await world.tour()
        #expect(await world.save() == nil)
        let saved = try #require(world.frame(first)), other = try #require(world.frame(second))
        world.remove(first)
        await world.move(second, to: 2)
        await world.go(to: 2)
        world.edit(second) { $0.frame = saved }
        await world.settle()
        world.launcher.opens = { [unowned world] _ in
            world.send(.created, world.add("Brave", on: world.current, .init(x: 300, y: 140, width: 640, height: 480)))
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        let new = try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Brave" && $0.id != second })
        #expect(world.place(new.id) == 2 && new.frame.approximatelyEquals(saved, tolerance: 2), "\(new.frame) \(saved)")
        #expect(world.place(second) == 4 && world.frame(second)?.approximatelyEquals(other, tolerance: 2) == true, "\(world.frame(second)!) \(other)")
    }

    /// Two windows of an app changed desktops, and macOS takes none of them along. The result says so.
    @Test func exchangedWindowsThatStayAreNamed() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let first = world.add("Brave", on: 2), second = world.add("Brave", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        await world.move(first, to: 3)
        await world.move(second, to: 2)
        world.stuck = [first, second]
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.runtime.setup.outcome?.hasSuffix("BetterTile couldn’t move a window of Brave to its desktop.") == true, "\(world.runtime.setup.outcome ?? "")")
        #expect(world.newWindows.isEmpty)
    }

    /// One of the two windows is closed. The other one goes home, and the new one opens where the closed one was.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual]) func theWindowThatIsLeftGoesHome(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let closed = world.add("Brave", on: 2), left = world.add("Brave", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        world.remove(closed)
        await world.move(left, to: 4)
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.place(left) == 3 && world.newWindows == ["com.example.Brave"])
        #expect(world.system.windows.filter { $0.bundleIdentifier == "com.example.Brave" }.compactMap { world.place($0.id) }.sorted() == [2, 3])
    }

    /// Restore goes on with the next desktop while the user works on the one that is done.
    /// It stays so when an app of that desktop is no longer installed.
    @Test(arguments: ["closes", "minimizes", "moves"], [false, true])
    func whatTheUserDoesOnAFinishedDesktopStays(_ action: String, oneIsMissing: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Brave", on: 2)
        let notes = world.add("Notes", on: 2)
        world.add("Preview", on: 3)
        let gone = oneIsMissing ? world.add("Gone", on: 2) : nil
        await world.tour()
        #expect(await world.save() == nil)
        if let gone {
            world.remove(gone)
            let known = try #require(world.model.savedLayoutApplier?.application)
            world.model.savedLayoutApplier?.application = { $0 == "com.example.Gone" ? nil : known($0) }
        }
        var isDone = false
        world.onLook = { [world] in
            guard world.runtime.setup.progress == "Restoring Desktop 3…", !isDone else { return }
            (isDone, world.clicks) = (true, 3)
            switch action {
            case "closes": world.remove(notes)
            case "minimizes": world.minimize(notes)
            default: world.edit(notes) { $0.frame.origin.x += 90 }
            }
        }
        let place = try #require(world.frame(notes))
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(isDone && world.newWindows.isEmpty && (world.visits == [2, 3, 4, 1] || world.visits == [2, 3, 1]), "\(world.visits)")
        switch action {
        case "closes": #expect(world.frame(notes) == nil)
        case "minimizes": #expect(world.place(notes) == nil)
        default: #expect(world.frame(notes)?.origin.x == place.origin.x + 90)
        }
    }

    /// The only app of a desktop is slow, and the user clicks while it opens. Its window comes when Restore
    /// is somewhere else, and still gets its place.
    @Test(arguments: [LayoutMode.bento, .manual]) func aLateWindowIsPlacedAlsoAfterAClick(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2, .init(x: 100, y: 100, width: 500, height: 400))
        world.add("Preview", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        let place = try #require(world.frame(notes))
        world.remove(notes)
        world.launcher.opens = { _ in }
        await world.settle()
        var isClicked = false, late: WindowID?
        world.onLook = { [world] in
            if world.runtime.setup.progress == "Opening Notes…", !isClicked { (isClicked, world.clicks) = (true, 1) }
            guard world.runtime.setup.progress == "Restoring Desktop 3…", late == nil else { return }
            late = world.add("Notes", on: 2, .init(x: 300, y: 200, width: 600, height: 300))
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(isClicked && world.model.statusMessage == "Setup restored on 4 desktops.", "\(world.model.statusMessage ?? "")")
        #expect(late.flatMap(world.frame)?.approximatelyEquals(place, tolerance: 2) == true, "\(late.flatMap(world.frame) as Any)")
    }

    /// The window that never came opens late. It comes, and nothing else on that desktop is undone.
    @Test func aLateWindowUndoesNothing() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let brave = world.add("Brave", on: 2), notes = world.add("Notes", on: 2)
        world.add("Preview", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        world.remove(notes)
        world.launcher.opens = { _ in }
        await world.settle()
        var late: WindowID?
        world.onLook = { [world] in
            guard world.runtime.setup.progress == "Restoring Desktop 3…", late == nil else { return }
            world.clicks = 3
            world.minimize(brave)
            late = world.add("Notes", on: 4)
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(late.flatMap(world.place) == 2 && world.place(brave) == nil, "\(world.visits)")
    }

    /// A window of a later desktop stood on the finished one. Taking it away gives no reason to undo what the user did there.
    @Test func aWindowThatLeavesAFinishedDesktopUndoesNothing() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Brave", on: 2)
        let notes = world.add("Notes", on: 2), preview = world.add("Preview", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        await world.move(preview, to: 2)
        var isDone = false
        world.onLook = { [world] in
            guard world.runtime.setup.progress == "Restoring Desktop 3…", !isDone else { return }
            (isDone, world.clicks) = (true, 3)
            world.minimize(notes)
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(isDone && world.place(preview) == 3 && world.place(notes) == nil, "\(world.visits)")
    }

    /// A window moves after its desktop is done, and then macOS does not show that desktop again.
    @Test func aFinishedDesktopStaysFinished() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        world.add("Preview", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        world.onVisit = { [world] space in
            guard space == 3 else { return }
            world.edit(notes) { $0.frame.origin.x += 12 }
            world.closedDesktops = [2]
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.model.statusMessage?.hasPrefix("Setup restored on 4 desktops.") == true, "\(world.model.statusMessage ?? "")")
    }

    @Test func aSavedDesktopThatIsGoneIsNamedSo() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        world.add("Preview", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        let gone = NativeSpaceID(rawValue: 3), display = world.screen.id
        world.onVisit = { [world] space in
            guard space == 2 else { return }
            world.closedDesktops = [3]
            world.system.desktopObservation?.desktopOrder[display]?.removeAll { $0 == gone }
            world.system.desktopObservation?.knownSpacesByDisplay[display]?.remove(gone)
        }
        let problem = await world.restore()
        #expect(problem?.contains("A saved desktop no longer exists.") == true, "\(problem ?? "nil")")
        #expect(problem?.contains("macOS") == false, "\(problem ?? "nil")")
    }

    /// An app on screen has not answered. A complete window list can still establish which
    /// desktops it cannot occupy. An unresolved window or another unread app can prevent this.
    @Test(arguments: ["only here", "no proof", "unlocated", "second app", "excluded", "unknown", "unresolved"])
    func anUnreadAppOnlyOnScreenDoesNotBlockOtherVerifiedDesktops(_ evidence: String) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        await world.tour()
        try #require(await world.save() == nil)
        let file = world.root.appendingPathComponent("Workspaces.json")
        let saved = try Data(contentsOf: file)
        for space in [UInt64(6), 5, 2, 3, 4, 1] {
            await world.go(to: space)
            world.model.setActiveMode(.bento, on: world.display(of: space).id)
            await world.settle()
        }
        let radio = "com.example.Radio", notes = "com.example.Notes"
        world.system.unreadVisibleApplicationBundles = [radio]
        if evidence != "no proof" { world.system.unreadApplicationsOnlyOnScreen = [radio] }
        switch evidence {
        case "unlocated": world.system.unlocatedPickerBundles = [radio]
        case "second app", "excluded":
            world.system.unreadVisibleApplicationBundles.append(notes)
            if evidence == "excluded" { world.model.configuration.applicationRules.set(.ignoreEverywhere, for: notes) }
        case "unknown": world.system.unreadVisibleApplicationBundles.append("")
        case "unresolved": world.system.unresolvedPickerSpaces[.init(rawValue: "missing")] = .init(rawValue: 6)
        default: break
        }

        let problem = await world.restore()
        let remote = ["only here", "excluded", "unresolved"].contains(evidence)
        #expect((problem == nil) == remote)
        #expect(world.model.lastActionFeedback?.kind == (remote ? .warning : .failure))
        let namesApp = evidence != "unknown" && evidence != "second app"
        #expect(world.model.statusMessage?.contains("couldn’t read all windows of Radio.") == namesApp)
        #expect(world.model.statusMessage?.contains("com.example.") == false)
        if evidence == "unresolved" {
            let message = world.model.statusMessage ?? ""
            #expect(message.contains("It left the current modes on Display 1 — Desktop 1 and Display 2 — Desktop 1 unchanged."))
            #expect(message.contains("couldn’t confirm that Display 2 — Desktop 2 is empty, so it didn’t restore its mode."))
        }
        for space in UInt64(1)...6 {
            let verified = remote && space != 1 && space != 5 && !(evidence == "unresolved" && space == 6)
            #expect(world.session(space)?.mode == (verified ? .manual : .bento), "Desktop \(space)")
        }
        #expect(try Data(contentsOf: file) == saved)
        #expect(world.system.frameWriteCounts.isEmpty)
    }

    /// The user can remove an empty desktop while Restore works on another one.
    @Test(arguments: [false, true])
    func anEmptyDesktopThatGoesDuringRestoreIsNotRestored(twoDisplays: Bool) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: twoDisplays)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        #expect(await world.save() == nil)
        let gone = NativeSpaceID(rawValue: twoDisplays ? 6 : 4)
        let display = world.display(of: gone.rawValue).id
        world.onVisit = { [unowned world] space in
            guard space == 2 else { return }
            world.closedDesktops = [gone.rawValue]
            world.system.desktopObservation?.desktopOrder[display]?.removeAll { $0 == gone }
            world.system.desktopObservation?.knownSpacesByDisplay[display]?.remove(gone)
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.model.lastActionFeedback?.kind == .success)
        let missing = twoDisplays ? "Display 2 — Desktop 2" : "Desktop 4"
        let count = twoDisplays ? 5 : 3
        #expect(world.runtime.setup.outcome == "Setup restored on \(count) desktops. \(missing) stays saved. Its display or desktop isn’t here now.",
                "\(world.runtime.setup.outcome ?? "")")
    }

    /// An app crashes, or quits by itself, before it opens a window.
    @Test func anAppThatQuitsWhileItOpensCostsNoTime() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        #expect(await world.save() == nil)
        world.remove(world.system.windows[1].id)
        world.launcher.quit = ["com.example.Notes"]
        world.launcher.opens = { [world] in world.launcher.quit.insert($0) }
        var pauses = 0
        world.onPause = { pauses += 1 }
        #expect(await world.restore() == nil)
        #expect(world.runtime.setup.outcome?.hasSuffix("BetterTile couldn’t open a window of Notes.") == true, "\(world.runtime.setup.outcome ?? "")")
        #expect(pauses < 20 && world.newWindows.isEmpty, "\(pauses)")
    }

    /// Forget Setup leaves nothing of the last save or its result.
    @Test func forgettingTheSetupClearsTheLastResult() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        #expect(await world.save() == nil)
        await world.move(notes, to: 3)
        world.stuck = [notes]
        #expect(await world.restore() == nil)
        #expect(world.runtime.setup.outcome != nil && !world.runtime.homes.isEmpty)
        #expect(world.runtime.setPersistence(false))
        #expect(world.runtime.setup.outcome == nil && world.runtime.homes.isEmpty && world.model.statusMessage == nil)
    }

    /// Three desktops with the same problem give one sentence.
    @Test func desktopsWithTheSameReasonShareASentence() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        for desktop in UInt64(1)...4 { world.add("App\(desktop)", on: desktop) }
        await world.tour()
        #expect(await world.save() == nil)
        world.closedDesktops = [2, 3, 4]
        let names = ListFormatter.localizedString(byJoining: ["Desktop 2", "Desktop 3", "Desktop 4"])
        let restored = await world.restore()
        #expect(restored == "1 desktop restored. \(names) aren’t restored. macOS didn’t switch there.", "\(restored ?? "nil")")
        for desktop in UInt64(2)...4 { world.add("New", on: desktop) }
        await world.settle()
        let saved = await world.save()
        #expect(saved == "\(names) aren’t saved. macOS didn’t switch there.", "\(saved ?? "nil")")
        // The page shows the problem in its own banner, and the rest of the result below it.
        #expect(world.runtime.setup.pageOutcome == "Setup saved.", "\(world.runtime.setup.pageOutcome ?? "")")
        world.runtime.setup.problem = nil
        #expect(world.runtime.setup.pageOutcome == world.model.statusMessage)
    }

    /// With Use desktop shortcuts off, no window can come from another desktop. Restore does not go there for it.
    @Test func withoutDesktopShortcutsNoTripIsMadeForAWindow() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        world.add("Preview", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        await world.move(notes, to: 4)
        world.runtime.switching.desktopShortcuts = false
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.runtime.setup.outcome?.contains("because Use desktop shortcuts is off.") == true, "\(world.runtime.setup.outcome ?? "")")
        #expect(world.carryTries.isEmpty && !world.visits.contains(4), "\(world.visits)")
    }

    /// One desktop could not be saved. The windows of its earlier save are still known there.
    @Test func aDesktopThatKeepsItsSaveKeepsItsHomes() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let first = world.add("Brave", on: 2), second = world.add("Brave", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        world.closedDesktops = [2]
        world.add("New", on: 2)
        await world.settle()
        #expect(await world.save() != nil)
        world.closedDesktops = []
        #expect(world.runtime.homes[first]?.spaceID.rawValue == 2 && world.runtime.homes[second]?.spaceID.rawValue == 3, "\(world.runtime.homes)")
    }

    /// A sign-in page or a terminal with Secure Keyboard Entry has the keyboard as soon as its desktop shows.
    /// Nobody types there, so it is no reason to wait.
    @Test(arguments: [[UInt64(1)], [2], [1, 2, 3]]) func aPasswordFieldStopsNothing(_ desktops: [UInt64]) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Brave", on: 2)
        world.add("Notes", on: 3)
        await world.tour()
        world.passwords.desktops = Set(desktops)
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.saved.count == 3)
        await world.expectRoundTrip()
    }

    @Test(arguments: [true, false]) func aPasswordFieldThatStaysIsNamed(_ saving: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Brave", on: 2)
        await world.tour()
        #expect(await world.save() == nil)
        // Save visits only the desktops that changed.
        world.send(.created, world.add("Notes", on: 2))
        world.onVisit = { [world] _ in world.passwords.stay = true }
        let problem = saving ? await world.save() : await world.restore()
        #expect(problem?.contains(" stopped because a password field stayed active.") == true, "\(problem ?? "nil")")
        #expect(world.said.contains("Waiting because a password field is active…"))
    }

    /// macOS brings the only window of a desktop back long after Restore left there.
    @Test(arguments: [LayoutMode.bento, .manual]) func theOnlyWindowOfADesktopCanComeLate(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2, .init(x: 160, y: 80, width: 520, height: 460))
        world.add("Brave", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        let place = try #require(world.frame(notes))
        world.remove(notes)
        world.launcher.quit = ["com.example.Notes"]
        var late: WindowID?
        world.launcher.opens = { _ in }
        world.onVisit = { [world] space in
            guard space == 3, late == nil else { return }
            late = world.add("Notes", on: 2, .init(x: 250, y: 120, width: 400, height: 380))
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        let window = try #require(late)
        #expect(world.frame(window)?.approximatelyEquals(place, tolerance: 1) == true, "\(String(describing: world.frame(window)))")
        #expect(world.runtime.setup.outcome == "Setup restored on 4 desktops.", "\(world.runtime.setup.outcome ?? "")")
    }

    /// Five windows of one app that no title bar lets go cost a few tries, not ten trips.
    @Test func anAppThatNeverLetsGoIsLeftSoon() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let windows = (0..<5).map { _ in world.add("Notes", on: 2) }
        await world.tour()
        #expect(await world.save() == nil)
        for id in windows { world.system.desktopObservation?.windowMembership[id] = [.init(rawValue: 3)] }
        await world.tour()
        world.stuck = Set(windows)
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        // Each window gets both kinds of shortcut in turn. After six refusals macOS takes nothing along.
        let kinds = Dictionary(grouping: world.carryTries, by: \.window).mapValues { $0.map(\.usesOther) }
        #expect(world.carryTries.count == 6 && kinds.values.allSatisfy { $0 == Array([false, true, false].prefix($0.count)) }, "\(world.carryTries)")
        #expect(world.model.statusMessage?.hasSuffix("BetterTile couldn’t move a window of Notes to its desktop. "
            + "Desktop 3 was saved empty but has windows now, so BetterTile didn’t restore its mode.") == true, "\(world.model.statusMessage ?? "")")
    }

    @Test func aWindowThatStaysInTheDockIsNamed() async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        await world.go(to: 2); world.minimize(ids["Notes"]!); await world.tour()
        world.docked = [ids["Notes"]!]
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.model.statusMessage == "Setup restored on 4 desktops. A window of Notes stayed minimized.", "\(world.model.statusMessage ?? "")")
        #expect(world.current == 1 && world.launcher.launches.isEmpty)
    }

    // MARK: Apply brings its windows

    /// Three windows on the first desktop, and what a layout for them can find instead.
    private func applyWorld(_ mode: LayoutMode = .bento) async throws -> (DesktopWorld, [String: WindowID]) {
        let world = try DesktopWorld(mode: mode)
        var ids: [String: WindowID] = [:]
        for (app, space) in [("Mail", UInt64(1)), ("Notes", 1), ("Brave", 1), ("Slides", 2)] { ids[app] = world.add(app, on: space) }
        await world.tour()
        return (world, ids)
    }

    @Test(arguments: [LayoutMode.bento, .tabbed, .manual],
          ["nothing", "minimized", "minimized elsewhere", "hidden", "other desktop", "closed", "quit", "typing", "everything"])
    func applyBringsTheWindowsOfItsPanes(_ mode: LayoutMode, _ change: String) async throws {
        let (world, ids) = try await applyWorld(mode)
        defer { world.close() }
        func with(_ name: String) -> Bool { change == name || change == "everything" }
        if with("minimized") { world.minimize(ids["Notes"]!) }
        if change == "minimized elsewhere" { await world.move(ids["Notes"]!, to: 3); await world.go(to: 3); world.minimize(ids["Notes"]!); await world.tour() }
        if change == "hidden" { world.edit(ids["Notes"]!) { $0.isHidden = true } }
        if with("other desktop") { await world.move(ids["Brave"]!, to: 3) }
        if change == "closed" { world.remove(ids["Notes"]!) }
        if with("quit") { world.remove(ids["Mail"]!); world.launcher.quit = ["com.example.Mail"] }
        if with("typing") { world.clicks = 7 }
        await world.settle()
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes", "Brave"))
        await world.settle()
        #expect(run.result.placed == 3 && run.presentation.severity == .success, "\(run.presentation.message)")
        #expect(run.presentation.title == "Work · 3 arranged")
        #expect(run.presentation.issues.isEmpty, "\(run.presentation.issues)")
        let windows = ["Mail", "Notes", "Brave"].compactMap { app in world.system.windows.first { $0.bundleIdentifier == "com.example." + app } }
        #expect(windows.allSatisfy { world.place($0.id) == 1 } && windows.count == 3)
        #expect(windows.map(\.frame.minX) == windows.map(\.frame.minX).sorted(), "In the order of the panes")
        #expect(world.place(ids["Slides"]!) == 2 && world.current == 1 && world.prompts.isEmpty)
        #expect(world.launcher.launches == (with("quit") ? ["com.example.Mail"] : change == "closed" ? ["com.example.Notes"] : []))
        #expect(!world.runtime.setup.busy && !world.model.silencesStepResults)
        if ["nothing", "typing"].contains(change) { #expect(world.visits.isEmpty && world.clicks == (change == "typing" ? 7 : 0), "Nothing was missing") }
    }

    /// A layout has no place in a full-screen app. Apply goes to the desktop beside it.
    @Test(arguments: [true, false], [true, false]) func applyLeavesAFullScreenApp(_ missing: Bool, _ stays: Bool) async throws {
        let (world, ids) = try await applyWorld()
        defer { world.close() }
        if missing { await world.move(ids["Notes"]!, to: 3) }
        world.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 9)]
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 9)
        world.staysFullScreen = stays
        world.besideFullScreen = 4
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes", "Brave"))
        await world.settle()
        #expect(run.result.placed == (stays ? 0 : 3) && world.current == (stays ? 9 : 1), "\(run.presentation.message)")
        #expect(run.presentation.message.contains("macOS stayed in the full-screen app.") == stays, "\(run.presentation.message)")
        #expect(!world.runtime.setup.busy && !world.model.silencesStepResults)
    }

    /// Before Apply Here, the preview says what comes, what opens, and what stays empty.
    @Test func thePreviewSaysWhatApplyBrings() async throws {
        let (world, ids) = try await applyWorld()
        defer { world.close() }
        await world.move(ids["Notes"]!, to: 3)
        world.remove(ids["Brave"]!); world.launcher.quit = ["com.example.Brave"]
        world.runtime.applyLauncher = { world.launcher }
        await world.settle()
        let applier = try #require(world.model.savedLayoutApplier), desktop = try #require(world.model.workspaceDesktop()?.0)
        await applier.prepareAppGroups()
        let known = applier.application
        applier.application = { $0 == "com.example.Gone" ? nil : known($0) }
        world.identifyAllWindows(for: applier)
        let preview = try applier.preview(DesktopWorld.columns("Mail", "Notes", "Brave", "Gone"), displayID: desktop.displayID, reviewing: desktop)
        #expect(preview.coming.map(\.text) == ["Notes comes to this desktop", "Brave opens"])
        let prompt = try #require(preview.confirmation(screenName: { _ in "Studio" }))
        #expect(prompt.detail == "Arrange 3 windows on the current desktop of Studio. One position will stay empty.")
        #expect(preview.steps == ["Brings Notes to this desktop.", "Opens Brave."] && prompt.canSubmit && prompt.alternative == nil, "\(preview.steps)")
        #expect(world.launcher.launches.isEmpty && world.current == 1, "A preview changes nothing")
    }

    /// Two panes need one window each. Say how many without listing the app twice.
    @Test(arguments: [true, false]) func applyHereCountsRepeatedApps(_ open: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        if open {
            world.add("Notes", on: 2)
            world.add("Notes", on: 2)
        } else { world.launcher.quit = ["com.example.Notes"] }
        await world.tour()
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let document = DesktopWorld.columns("Mail", "Notes", "Notes")
        world.identifyAllWindows(for: applier)
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: world.model.shownDesktop(on: world.screen.id))
        #expect(preview.coming.map(\.name) == ["Notes", "Notes"])
        #expect(preview.steps == [open ? "Brings 2 Notes windows to this desktop." : "Opens 2 Notes windows."], "\(preview.steps)")
    }

    /// The proposal puts Mail on the second tab. The pane has one picture
    /// even when several tabs already have windows at the same position.
    @Test(arguments: [false, true]) func applyHereShowsEveryTabInOneLabel(_ extra: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        if extra { world.add("Music", on: 1) }
        world.launcher.quit = ["com.example.Notes"]
        await world.tour()
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        var document = DesktopWorld.panes(extra ? ["Mail", "Notes", "Music"] : ["Mail", "Notes"])
        document.slots[0].prefer.append(.app("com.example.Notes"))
        document.slots[1].prefer = [.app("com.example.Mail")]
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: world.model.shownDesktop(on: world.screen.id))
        let diagram = try #require(preview.confirmationDiagram)
        #expect(diagram.panes.map(\.names) == [extra ? ["Notes", "Mail", "Music"] : ["Notes", "Mail"]])
        #expect(diagram.count == document.slots.count && diagram.gaps.isEmpty)
        #expect(preview.steps.joined().contains("Mail") && preview.steps.joined().contains("Notes"))
    }

    /// Each pane shows the app that will be there. Only a pane that stays empty looks empty.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual]) func thePreviewShowsAppsWhereTheyWillBe(_ mode: LayoutMode) async throws {
        let (world, ids) = try await applyWorld()
        defer { world.close() }
        await world.move(ids["Notes"]!, to: 3)
        world.remove(ids["Brave"]!); world.launcher.quit = ["com.example.Brave"]
        world.runtime.applyLauncher = { world.launcher }
        await world.settle()
        let applier = try #require(world.model.savedLayoutApplier), desktop = try #require(world.model.workspaceDesktop()?.0)
        await applier.prepareAppGroups()
        let known = applier.application
        applier.application = { $0 == "com.example.Gone" ? nil : known($0) }
        var document = DesktopWorld.columns("Mail", "Notes", "Brave", "Gone")
        switch mode {
        case .manual:
            document.windows = document.slots.enumerated().map { .init(slot: $1.id, rect: .init(x: Double($0) / 4, y: 0, width: 0.25, height: 1)) }
            document.layout = nil
        case .tabbed:
            // Notes and Brave share the second pane.
            document.groups = [["pane-0"], ["pane-1", "pane-2"], ["pane-3"]].enumerated().map { .init(id: ["a", "b", "c"][$0], slots: $1, selected: $1[0]) }
            document.layout = .split(axis: .vertical, ratios: [0.25, 0.5, 0.25], children: ["a", "b", "c"].map { .group($0) })
        default: break
        }
        document.mode = mode
        let preview = try applier.preview(document, displayID: desktop.displayID, reviewing: desktop)
        let places = preview.openPlaces.sorted { $0.frame.minX < $1.frame.minX }
        #expect(places.map { $0.coming.map(\.name) } == (mode == .tabbed ? [["Notes", "Brave"], []] : [["Notes"], ["Brave"], []]))
        let mail = try #require(preview.reviewedWindows?.first)
        #expect(places.allSatisfy { $0.frame.minX >= mail.frame.maxX - 1 }, "Each place is free")
    }

    /// The other windows still get their places, and the result names the app.
    @Test(arguments: ["not installed", "no window", "stuck", "off", "full screen", "fixed size"]) func applyGoesOnWithoutAnAppThatDoesNotCome(_ cause: String) async throws {
        let (world, ids) = try await applyWorld()
        defer { world.close() }
        let notes = ids["Notes"]!
        switch cause {
        case "stuck": await world.move(notes, to: 4); world.stuck = [notes]
        case "full screen":
            world.edit(notes) { $0.isFullScreen = true }
            world.system.desktopObservation?.fullscreenSpaceIDs.insert(.init(rawValue: 9))
            world.system.desktopObservation?.windowMembership[notes] = [.init(rawValue: 9)]
        case "fixed size":
            world.edit(notes) { $0.isFloating = true }
            world.launcher.opens = { _ in }
        default: world.remove(notes)
        }
        switch cause {
        case "not installed":
            let known = try #require(world.model.savedLayoutApplier?.application)
            world.model.savedLayoutApplier?.application = { $0 == "com.example.Notes" ? nil : known($0) }
        case "no window": world.launcher.quit = ["com.example.Notes"]; world.launcher.opens = { _ in }
        case "off": world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Notes")
        default: break
        }
        await world.settle()
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes", "Brave"))
        let reason = ["not installed": "com.example.Notes isn’t installed.", "no window": "BetterTile couldn’t open a window of Notes.",
                      "stuck": "BetterTile couldn’t move a window of Notes to its desktop.", "off": "Notes is off in Per-App Rules.",
                      "full screen": "Notes stays in full screen.", "fixed size": "Notes has no window that fits a layout."][cause]!
        #expect(run.result.placed == 2 && run.presentation.severity == .success, "\(run.presentation.message)")
        #expect(run.presentation.pillDetail.contains(reason), "\(run.presentation.pillDetail)")
        #expect(world.model.lastActionFeedback?.detail?.hasSuffix(reason) == true && world.model.lastActionFeedback?.detail?.hasPrefix("·") != true,
                "\(world.model.lastActionFeedback?.detail ?? "")")
        #expect(world.current == 1 && world.place(ids["Mail"]!) == 1 && world.place(ids["Brave"]!) == 1)
    }

    /// Any app of a pane will do. One that is open comes before one that has to start.
    @Test func applyTakesAnOpenAppBeforeItOpensAnother() async throws {
        let (world, ids) = try await applyWorld()
        defer { world.close() }
        world.launcher.quit = ["com.example.Safari", "com.example.Paint"]
        await world.move(ids["Brave"]!, to: 3)
        let run = try await world.apply(DesktopWorld.columns("Mail", "Safari|Brave", "Paint|Sketch"))
        #expect(run.result.placed == 3 && world.carried == [ids["Brave"]!] && world.launcher.launches == ["com.example.Paint"])
        #expect(world.place(ids["Notes"]!) == 1, "A window without a pane stays")
    }

    /// Nobody asked for this one, so it only uses the windows that are here.
    @Test func anAutomaticApplyBringsNothing() async throws {
        let (world, ids) = try await applyWorld()
        defer { world.close() }
        world.remove(ids["Mail"]!); world.launcher.quit = ["com.example.Mail"]
        await world.move(ids["Brave"]!, to: 3)
        world.runtime.applyLauncher = { world.launcher }
        let applier = try #require(world.model.savedLayoutApplier), document = DesktopWorld.columns("Mail", "Notes", "Brave"), display = world.screen.id
        let result = await world.system.drive { await applier.apply(document, displayID: display, automatic: true) }
        #expect(result?.placed == 1 && world.launcher.launches.isEmpty && world.place(ids["Brave"]!) == 3)
    }

    /// Focus mode has a window of the layout in the Dock. It is on this desktop, so an automatic Apply places it too.
    @Test(arguments: [LayoutMode.bento, .tabbed], ["shortcut", "drag"]) func anAutomaticApplyEndsFocusMode(_ mode: LayoutMode, _ way: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let ids = ["Mail", "Notes", "Brave"].map { world.add($0, on: 1) }
        await world.tour()
        await world.startFocusMode(ids[0], by: way)
        try #require(world.system.windows.filter(\.isMinimized).count == 2)
        let applier = try #require(world.model.savedLayoutApplier), display = world.screen.id
        let document = mode == .bento ? DesktopWorld.columns("Brave", "Mail", "Notes") : DesktopWorld.panes(["Brave", "Notes"], ["Mail"])
        let result = await world.system.drive { await applier.apply(document, displayID: display, automatic: true) }
        await world.settle()
        #expect(result?.placed == 3 && !world.system.windows.contains { $0.isMinimized } && world.model.focusModeDesktops.isEmpty)
        #expect(world.session(1)?.mode == mode)
    }

    /// Save Current Layout holds every window of the desktop, not only the one that Focus mode shows.
    @Test(arguments: ["shortcut", "drag"]) func saveCurrentLayoutEndsFocusMode(_ way: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let ids = ["Mail", "Notes", "Brave"].map { world.add($0, on: 1) }
        await world.tour()
        await world.startFocusMode(ids[0], by: way)
        try #require(world.system.windows.filter(\.isMinimized).count == 2)
        // The second time, the windows are still on their way back.
        world.system.slowRestoreIDs = Set(ids)
        world.model.saveCurrentLayout(on: world.screen.id)
        #expect(await world.system.waitFor { !world.model.isInFocusMode(world.screen.id) })
        world.model.saveCurrentLayout(on: world.screen.id)
        await world.system.advance(by: .milliseconds(300))
        #expect(world.model.savedLayoutActions.entries.isEmpty)
        world.system.slowRestoreIDs = []
        for id in ids.dropFirst() { try world.system.setMinimized(false, for: id) }
        await world.settle()
        let layouts = world.model.savedLayoutActions.entries
        #expect(layouts.count == 2 && layouts.allSatisfy { $0.document.slots.count == 3 }, "\(layouts.map(\.document.slots.count))")
        #expect(!world.system.windows.contains { $0.isMinimized } && world.model.focusModeDesktops.isEmpty)
    }

    /// The user starts Focus mode and then leaves Adaptive. The other windows need a moment to leave the Dock.
    @Test(arguments: [LayoutMode.manual, .tabbed], ["save", "restore", "automatic", "layout", "layout twice", "too slow"])
    func outsideAdaptiveSlowWindowsAreWaitedFor(_ mode: LayoutMode, _ command: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let ids = ["Mail", "Notes", "Brave"].map { world.add($0, on: 1) }
        await world.tour()
        if command == "restore" { #expect(await world.save() == nil) }
        await world.startFocusMode(ids[0])
        world.model.setActiveMode(mode, on: world.screen.id)
        await world.settle()
        try #require(world.system.windows.filter(\.isMinimized).count == 2)
        world.leaveTheDockLate(Array(ids.dropFirst()), after: command == "too slow" ? .seconds(4) : .milliseconds(1200))
        switch command {
        case "save":
            #expect(await world.save() == nil)
            #expect(world.saved(with: "Mail")?.slots.count == 3)
        case "restore":
            #expect(await world.restore() == nil)
            #expect(world.newWindows.isEmpty && world.launcher.launches.isEmpty && world.session(1)?.mode == .bento)
        case "automatic":
            let applier = try #require(world.model.savedLayoutApplier), display = world.screen.id
            let result = await world.system.drive { await applier.apply(DesktopWorld.columns("Mail", "Notes", "Brave"), displayID: display, automatic: true) }
            #expect(result?.placed == 3)
        default:
            world.model.saveCurrentLayout(on: world.screen.id)
            await world.system.advance(by: .milliseconds(200))
            if command == "layout twice" { world.model.saveCurrentLayout(on: world.screen.id) }
            await world.settle(3)
            let slots = world.model.savedLayoutActions.entries.map(\.document.slots.count)
            #expect(slots == (command == "too slow" ? [1] : command == "layout" ? [3] : [3, 3]), "\(slots)")
            if command == "too slow" { #expect(world.model.statusMessage == "Brave and Notes stayed minimized, so they were left out.", "\(world.model.statusMessage ?? "")") }
        }
        #expect(world.model.focusModeDesktops.isEmpty)
        #expect(command == "too slow" || !world.system.windows.contains { $0.isMinimized })
    }

    /// Slides is wider than its place, and BetterTile learns that late. The second Apply moves nothing, so Undo is still about the first.
    @Test func aRepeatedApplyKeepsTheFirstUndo() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let ids = ["Mail", "Slides"].map { world.add($0, on: 1, .init(x: 60, y: 60, width: 720, height: 460)) }
        world.system.enforcedMinimumWidths[ids[1]] = 700
        await world.tour()
        let before = world.frames
        let document = DesktopWorld.halves("Mail", "Slides")
        #expect(try await world.apply(document).offersUndo)
        await world.settle()
        let once = world.frames
        #expect(once != before)
        _ = try await world.apply(document)
        await world.settle()
        #expect(world.frames == once)
        var isDone = false
        Task { await world.model.savedLayoutApplier?.undoLastApply(); isDone = true }
        #expect(await world.system.waitFor { isDone })
        #expect(world.frames == before, "\(world.frames)")
    }

    /// Slides is wider than its place. It takes the first write and refuses the one that brings it inside, once or always.
    @Test(arguments: [1, 60]) func aWindowThatRefusesToComeInsideStopsNothing(_ refusals: Int) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let ids = ["Mail", "Slides"].map { world.add($0, on: 1, .init(x: 60, y: 60, width: 720, height: 460)) }
        world.system.enforcedMinimumWidths[ids[1]] = 700
        await world.tour()
        let count = world.system.frameWriteCounts[ids[1], default: 0]
        world.system.failedFrameWriteNumbers[ids[1]] = Set((count + 2)..<(count + 2 + refusals))
        let document = DesktopWorld.halves("Mail", "Slides")
        let run = try await world.apply(document)
        #expect(run.result.placed == 2 && run.offersUndo, "\(run.presentation.message) \(run.presentation.pillDetail)")
        #expect(run.presentation.pillDetail.contains("Slides needs more room than its place has, so it stays larger."), "\(run.presentation.pillDetail)")
        #expect(world.frame(ids[0])?.size.width == 500 && world.frame(ids[1])?.minX == (refusals == 1 ? 300 : 500), "\(world.frames)")
    }

    @Test func escapeStopsAnApplyThatBringsWindows() async throws {
        let (world, ids) = try await applyWorld()
        defer { world.close() }
        await world.move(ids["Brave"]!, to: 3)
        let frames = world.frames
        var press: (@MainActor () -> Void)?
        world.model.savedLayoutApplier?.observesKeyboard = true
        world.runtime.observeEscape = { handler in press = handler; return { press = nil } }
        world.onVisit = { _ in press?() }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes", "Brave"))
        #expect(run.presentation.title == "Work not applied" && run.presentation.pillDetail.contains("Saved Layout cancelled."), "\(run.presentation.message)")
        #expect(world.carried.isEmpty && world.frames == frames && press == nil && !world.runtime.setup.busy)
        #expect(world.current == 1, "It ends where it began")
        world.onVisit = nil
        await world.settle()
        #expect(try await world.apply(DesktopWorld.columns("Mail", "Notes", "Brave")).result.placed == 3, "The next one works")
    }

    /// Focus mode minimizes the other windows. Save and Restore end it first, no matter how it began.
    @Test(arguments: [true, false], ["shortcut", "drag", "title bar"]) func focusModeEndsByItself(_ saving: Bool, _ way: String) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let first = world.saved
        await world.go(to: 2)
        await world.startFocusMode(ids["Brave"]!, by: way)
        #expect(world.system.windows.contains { $0.isMinimized } && world.model.focusModeDesktops.count == 1)
        await world.go(to: 1); await world.settle()
        #expect(await (saving ? world.save() : world.restore()) == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.model.focusModeDesktops.isEmpty && world.current == 1)
        #expect(world.saved == first)
    }

    /// An app does not open its minimized window. The save has the other ones, and says what is missing.
    @Test(arguments: [true, false]) func aWindowThatFocusModeCannotBringBackHasANote(_ saving: Bool) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let first = world.saved, places = ids.mapValues { world.frame($0)! }
        await world.go(to: 2)
        world.system.focusedID = ids["Brave"]!
        world.model.perform(.maximize)
        await world.settle()
        world.system.failedRestoreWindowIDs = [ids["Notes"]!]
        await world.go(to: 1); await world.settle()
        #expect(await (saving ? world.save() : world.restore()) == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.model.focusModeDesktops.isEmpty && world.current == 1)
        let status = world.model.statusMessage ?? ""
        if saving {
            #expect(status.hasSuffix(" A window of Notes stayed minimized, so it isn’t in the setup."), "\(status)")
            world.system.failedRestoreWindowIDs = []
            #expect(await world.save() == nil)
            #expect(world.model.statusMessage?.hasSuffix(" Notes is minimized, so it isn’t in the setup.") == true, "\(world.model.statusMessage ?? "")")
        } else {
            // Restore opens another window of the app.
            expectSaved(world, places)
            #expect(status == "Setup restored on 4 desktops." && world.saved == first, "\(status)")
        }
    }

    /// Save and Restore need an ordinary desktop. They go to one, and only say so when macOS does not follow.
    @Test(arguments: [true, false], [true, false]) func aFullScreenAppIsLeftFirst(_ saving: Bool, _ stays: Bool) async throws {
        let (world, _) = try await savedWorld()
        defer { world.close() }
        world.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 9)]
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 9)
        world.staysFullScreen = stays
        world.besideFullScreen = 4
        let problem = await (saving ? world.save() : world.restore())
        #expect(problem == (stays ? "macOS stayed in the full-screen app. Nothing was changed." : nil))
        #expect(world.current == (stays ? 9 : 1))
    }

    /// An earlier layout failed halfway, so BetterTile paused its own layout there. Save reads that desktop, and Restore ends the pause.
    @Test(arguments: [true, false]) func aPausedDesktopWorksAgain(_ saving: Bool) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        let first = world.saved, places = ids.mapValues { world.frame($0)! }, notes = ids["Notes"]!
        let applier = try #require(world.model.savedLayoutApplier), document = try #require(world.saved(with: "Notes"))
        await world.go(to: 2); await world.settle()
        world.edit(notes) { $0.frame.origin.x += 80 }
        world.system.onFrameWrite = { [unowned world] _, _ in
            world.system.onFrameWrite = nil
            Task { @MainActor in
                applier.cancel()
                world.system.failedFrameWriteNumbers[notes] = [world.system.frameWriteCounts[notes, default: 0] + 1]
            }
        }
        applier.start(document, displayID: world.screen.id)
        _ = await world.system.waitFor { !applier.isBusy }
        world.system.failedFrameWriteNumbers = [:]
        try #require(world.session(2)?.automaticWritesSuspended == true)
        if saving { world.edit(notes) { $0.frame = places["Notes"]! } }
        await world.go(to: 1); await world.settle()
        #expect(await (saving ? world.save() : world.restore()) == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        expectSaved(world, places)
        #expect(world.saved == first && world.session(2)?.automaticWritesSuspended == saving)
    }

    @Test(arguments: [true, false]) func escapeStopsSaveAndRestore(_ saving: Bool) async throws {
        let (world, _) = try await savedWorld()
        defer { world.close() }
        world.add("New", on: 3)
        world.shuffle()
        let first = world.saved, applier = try #require(world.model.savedLayoutApplier)
        var press: (@MainActor () -> Void)?
        applier.observesKeyboard = true
        world.runtime.observeEscape = { handler in press = handler; return { press = nil } }
        world.onVisit = { _ in press?() }
        let problem = await (saving ? world.save() : world.restore())
        #expect(problem?.hasPrefix(saving ? "Save cancelled." : "Restore cancelled.") == true, "\(problem ?? "")")
        #expect(world.visits.count == 1 && world.saved == first && press == nil)
        world.onVisit = nil
        #expect(await (saving ? world.save() : world.restore()) == nil, "The next one works")
    }

    // MARK: What the user does meanwhile

    /// Focus mode brings its windows back first. Meanwhile the user goes to another desktop, which is in Focus mode too.
    /// The layout still belongs to the desktop where the user started it.
    @Test(arguments: [true, false]) func applyKeepsTheDesktopWhereItBegan(_ named: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let ids = ["Mail", "Notes"].map { world.add($0, on: 1) }, other = ["Paint", "Slides"].map { world.add($0, on: 2) }
        await world.tour()
        await world.go(to: 2); await world.startFocusMode(other[0])
        await world.go(to: 1); await world.startFocusMode(ids[0])
        world.onPause = { [unowned world] in world.onPause = nil; await world.go(to: 2); await world.settle() }
        let run = try await world.apply(DesktopWorld.columns("Notes", "Mail"), named: named)
        await world.settle()
        #expect(run.result.placed == 2 && world.current == 1, "\(run.presentation.message)")
        #expect(ids.allSatisfy { world.place($0) == 1 } && world.place(other[0]) == 2)
        #expect(world.model.focusModeDesktops.map(\.spaceID.rawValue) == [2], "Nothing was needed from there")
    }

    /// Leaving a full-screen app presses a desktop shortcut too, so the switch in Settings counts there.
    @Test(arguments: ["save", "restore", "apply"]) func withoutDesktopShortcutsAFullScreenAppStays(_ command: String) async throws {
        let (world, _) = try await savedWorld()
        defer { world.close() }
        world.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 9)]
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 9)
        world.runtime.switching.desktopShortcuts = false
        let problem = switch command {
        case "save": await world.save()
        case "restore": await world.restore()
        default: try await world.apply(DesktopWorld.columns("Mail", "Notes")).presentation.message
        }
        #expect(problem?.contains("macOS stayed in the full-screen app. Use desktop shortcuts is off in Window Switcher settings.") == true, "\(problem ?? "")")
        #expect(world.fullScreenTries == 0 && world.current == 9)
    }

    /// The user changes their mind before BetterTile left the full-screen app. It stays in front.
    @Test func escapeInAFullScreenAppStaysThere() async throws {
        let (world, _) = try await applyWorld()
        defer { world.close() }
        world.system.desktopObservation?.fullscreenSpaceIDs = [.init(rawValue: 9)]
        world.system.desktopObservation?.currentSpaceByDisplay[world.screen.id] = .init(rawValue: 9)
        var press: (@MainActor () -> Void)?
        world.model.savedLayoutApplier?.observesKeyboard = true
        world.runtime.observeEscape = { handler in press = handler; return { press = nil } }
        world.onPause = { press?() }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        await world.settle()
        #expect(run.presentation.pillDetail.contains("Saved Layout cancelled."), "\(run.presentation.pillDetail)")
        #expect(world.fullScreenTries == 0 && world.current == 9 && !world.runtime.setup.busy)
    }

    /// Save first ends Focus mode on another desktop. Escape there also leads back to where the user was.
    @Test func escapeWhileFocusModeEndsElsewhereLeadsBack() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 2)
        world.add("Notes", on: 2); world.add("Slides", on: 1)
        await world.tour()
        await world.go(to: 2); await world.startFocusMode(mail)
        await world.go(to: 1); await world.settle()
        var press: (@MainActor () -> Void)?
        world.model.savedLayoutApplier?.observesKeyboard = true
        world.runtime.observeEscape = { handler in press = handler; return { press = nil } }
        world.onPause = { [unowned world] in if world.current == 2 { press?() } }
        #expect(await world.save() == nil && world.model.statusMessage == "Save cancelled.")
        #expect(world.current == 1 && world.saved.isEmpty, "\(world.visits)")
    }

    /// Save Current Layout waits for the Apply that runs. Escape stops both.
    @Test func escapeDropsTheSaveThatWaits() async throws {
        let (world, ids) = try await applyWorld()
        defer { world.close() }
        await world.move(ids["Brave"]!, to: 3)
        var press: (@MainActor () -> Void)?
        world.model.savedLayoutApplier?.observesKeyboard = true
        world.runtime.observeEscape = { handler in press = handler; return { press = nil } }
        world.onVisit = { [unowned world] _ in world.model.saveCurrentLayout(on: world.screen.id); press?() }
        _ = try await world.apply(DesktopWorld.columns("Mail", "Notes", "Brave"))
        await world.settle()
        #expect(world.model.savedLayoutActions.entries.isEmpty)
    }

    /// The Saved Layouts page with one open layout, on a desktop whose windows are on their way out of Focus mode.
    private func updateWorld() async throws -> (world: DesktopWorld, page: SavedLayoutSettings, work: URL, other: URL, comeBack: () async throws -> Void) {
        let world = try DesktopWorld(mode: .bento)
        let ids = ["Mail", "Notes", "Slides"].map { world.add($0, on: 1) }
        await world.tour()
        await world.startFocusMode(ids[0])
        let editor = SavedLayoutEditor(files: world.model.savedLayoutActions.files)
        let work = try editor.files.create(SavedLayoutValidator.encode(DesktopWorld.halves("Mail", "Notes")))
        var second = DesktopWorld.halves("Paint", "Brave")
        second.name = "Other"
        let other = try editor.files.create(SavedLayoutValidator.encode(second))
        editor.refreshLibrary()
        try #require(editor.load(work))
        let page = SavedLayoutSettings(editor: editor, model: world.model,
            targetOverride: .init(displayID: world.screen.id, spaceID: .init(rawValue: 1)), readTargetDisplays: { [] })
        page.refreshTarget()
        world.system.slowRestoreIDs = Set(ids)
        return (world, page, work, other, {
            await world.system.advance(by: .milliseconds(300))
            world.system.slowRestoreIDs = []
            for id in ids.dropFirst() { try world.system.setMinimized(false, for: id) }
            await world.settle()
        })
    }

    /// Update changes the layout that the user confirmed, and never one that the user opens or edits meanwhile.
    @Test(arguments: ["nothing", "opens another", "edits", "turns it off", "leaves"]) func updateChangesTheConfirmedLayout(_ meanwhile: String) async throws {
        let (world, page, work, other, comeBack) = try await updateWorld()
        defer { world.close() }
        let editor = page.editor, files = editor.files
        func document(_ url: URL) throws -> SavedLayoutDocument { try SavedLayoutValidator.decode(files.read(url)) }
        let first = try document(work), second = try document(other)
        page.request(.updateFromDesktop); page.confirmUpdate()
        await world.system.advance(by: .milliseconds(300))
        switch meanwhile {
        case "opens another": page.request(.open(other)); try #require(editor.url == other)
        case "edits": try #require(editor.edit { $0.name = "An edit" })
        case "turns it off": world.model.setSavedLayoutsEnabled(false)
        case "leaves": await world.go(to: 2)
        default: break
        }
        try await comeBack()
        let refused = ["turns it off", "leaves"].contains(meanwhile)
        #expect(try document(work).slots.count == (refused ? 2 : 3) && (try document(work) == first) == refused)
        #expect(try document(other) == second)
        #expect(editor.url == (meanwhile == "opens another" ? other : work))
        #expect(editor.document?.name == ["opens another": "Other", "edits": "An edit"][meanwhile, default: "Work"])
        #expect(editor.isDirty == (meanwhile == "edits"), "\(editor.message ?? "")")
        #expect(editor.message?.contains("No windows were changed") != true)
    }

    /// The page shows the capture, and the draft from before it is over.
    @Test func aCaptureEndsTheDraftInFocusMode() async throws {
        let (world, page, _, _, comeBack) = try await updateWorld()
        defer { world.close() }
        page.request(.new(.init()))
        try #require(page.editor.creation.isDraft)
        page.perform(.capture)
        try await comeBack()
        #expect(!page.editor.creation.isDraft && page.editor.document?.slots.count == 3)
    }

    @Test(arguments: ["edits", "turns it off"]) func saveCurrentLayoutKeepsWhatTheUserDoesMeanwhile(_ meanwhile: String) async throws {
        let (world, page, _, _, comeBack) = try await updateWorld()
        defer { world.close() }
        page.request(.capture)
        await world.system.advance(by: .milliseconds(300))
        if meanwhile == "edits" { try #require(page.editor.edit { $0.name = "An edit" }) } else { world.model.setSavedLayoutsEnabled(false) }
        try await comeBack()
        #expect(page.editor.document?.name == (meanwhile == "edits" ? "An edit" : "Work"))
        #expect(try page.editor.files.entries().count == 2 || meanwhile == "edits")
    }

    /// Notes stays in the Dock. The layout has the other windows, and the result names Notes.
    @Test(arguments: ["shortcut", "drag"]) func aSavedLayoutNamesTheWindowThatStayedInTheDock(_ way: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let ids = ["Mail", "Notes", "Slides"].map { world.add($0, on: 1) }
        await world.tour()
        await world.startFocusMode(ids[0], by: way)
        world.system.failedRestoreWindowIDs = [ids[1]]
        world.model.saveCurrentLayout(on: world.screen.id)
        await world.settle(5)
        #expect(world.model.savedLayoutActions.entries.map(\.document.slots.count) == [2])
        #expect(world.model.statusMessage == "Notes stayed minimized, so it was left out.", "\(world.model.statusMessage ?? "")")
    }

    /// An app keeps moving its window. A look that differs from the one before is no save.
    @Test func aDesktopThatNeverSettlesKeepsItsEarlierSave() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = world.saved(with: "Mail")
        world.onPause = { [unowned world] in if world.current == 1 { world.edit(mail) { $0.frame.origin.x += 9 } } }
        #expect(await world.save()?.contains("The windows kept changing.") == true)
        #expect(world.saved(with: "Mail") == earlier)
    }

    /// The window is on a desktop that does not show. Two looks without time between them would call it still.
    @Test func aHiddenWindowThatNeverRestsKeepsItsEarlierSave() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = try #require(world.saved(with: "Notes"))
        world.edit(notes) { $0.frame.origin.x += 80 }
        world.onPause = { [unowned world] in world.edit(notes) { $0.frame.origin.x += 9 } }
        #expect(await world.save()?.contains("The windows kept changing.") == true)
        #expect(world.saved(with: "Notes") == earlier)
    }

    // MARK: Which windows Apply takes

    /// Mail is the first choice of one pane and the only choice of the other. Notes is open too, so no app opens another window.
    /// When macOS does not take Notes along, the pane gets its other choice.
    @Test(arguments: [true, false]) func applySharesTheOpenWindowsBetweenItsPanes(_ stuck: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 3)
        await world.tour()
        if stuck { world.stuck = [notes] }
        world.runtime.applyLauncher = { world.launcher }
        let applier = try #require(world.model.savedLayoutApplier), document = DesktopWorld.columns("Mail|Notes", "Mail")
        world.identifyAllWindows(for: applier)
        await applier.prepareAppGroups()
        let preview = try applier.preview(document, displayID: world.screen.id)
        #expect(preview.rows.map { $0.coming?.text } == ["Notes comes to this desktop", "Mail is already here"])
        #expect(preview.steps == ["Brings Notes to this desktop.", "If needed, BetterTile may ask Mail for another window."])
        let run = try await world.apply(document)
        await world.settle()
        #expect(world.newWindows == (stuck ? ["com.example.Mail"] : []) && world.launcher.launches.isEmpty && world.carried == (stuck ? [] : [notes]), "\(world.newWindows)")
        #expect(run.result.placed == 2 && run.presentation.severity == .success, "\(run.presentation.message)")
        if !stuck { #expect(try #require(world.frame(notes)).minX < #require(world.frame(mail)).minX, "The second choice has the first pane") }
    }

    /// One window of Paint is too large for any pane. The layout has two panes for Paint, so the other window still comes.
    @Test func anOversizedWindowStandsForOnePane() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Paint", on: 1, minimum: .init(width: 1100, height: 780))
        world.add("Mail", on: 1)
        let paint = world.add("Paint", on: 2)
        await world.tour()
        let run = try await world.apply(DesktopWorld.columns("Paint", "Paint", "Mail"))
        #expect(world.place(paint) == 1 && world.newWindows.isEmpty, "\(run.presentation.message)")
    }

    /// Notes opens a window here while BetterTile is on its way to another one. The other one stays.
    @Test(arguments: [true, false]) func aWindowThatComesByItselfIsEnough(_ minimized: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        if minimized { world.minimize(notes) }
        world.onVisit = { [unowned world] space in
            guard space == 2 else { return }
            world.onVisit = nil
            world.add("Notes", on: 1)
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        #expect(run.result.placed == 2 && world.carried.isEmpty && world.place(notes) != 1, "\(run.presentation.message)")
        #expect(world.system.windows.first { $0.id == notes }?.isMinimized == minimized)
    }

    /// From another desktop, Notes seems to have a window here. Here, it has none. The search still ends.
    @Test func aWindowThatOnlyLooksOpenEndsTheSearch() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        var ghost: WindowID?
        world.onVisit = { [unowned world] space in
            if space == 2 { ghost = world.add("Notes", on: 1) } else if let id = ghost { world.remove(id); ghost = nil }
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        #expect(run.result.placed == 1 && world.place(notes) == 2 && world.visits.count <= 10, "\(world.visits)")
        #expect(run.presentation.pillDetail.contains("Notes"), "\(run.presentation.pillDetail)")
    }

    /// No app opened a window, so nothing was arranged. That is no success.
    @Test func applyWithoutAnyWindowWarns() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        await world.tour()
        world.launcher.quit = ["com.example.Mail", "com.example.Notes"]
        world.launcher.opens = { _ in }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        #expect(run.presentation.severity == .warning)
        #expect(["Mail", "Notes"].allSatisfy(run.presentation.pillDetail.contains), "\(run.presentation.pillDetail)")
    }

    /// Mail and Slides are both wider than their places at the right. Slides refuses to come inside, and Mail still does.
    @Test func eachWindowComesInsideOnItsOwn() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let ids = ["Mail", "Slides"].map { world.add($0, on: 1, .init(x: 60, y: 60, width: 720, height: 460)) }
        for id in ids { world.system.enforcedMinimumWidths[id] = 700 }
        await world.tour()
        let count = world.system.frameWriteCounts[ids[1], default: 0]
        world.system.failedFrameWriteNumbers[ids[1]] = Set((count + 2)..<(count + 62))
        var document = DesktopWorld.halves("Mail", "Slides")
        for index in [0, 1] { document.windows[index].rect = .init(x: 0.5, y: Double(index) / 2, width: 0.5, height: 0.5) }
        _ = try await world.apply(document)
        #expect(world.frame(ids[0])?.maxX == 1000 && world.frame(ids[1])?.minX == 500, "\(world.frames)")
    }

    // MARK: Undo

    private func undo(_ world: DesktopWorld) async {
        var isDone = false
        Task { await world.model.savedLayoutApplier?.undoLastApply(); isDone = true }
        #expect(await world.system.waitFor { isDone })
        await world.settle()
    }

    /// Tabbed remembers where the windows were before it. After Undo it still does.
    @Test func undoKeepsThePlacesFromBeforeTabbed() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1)
        await world.tour()
        let original = world.frames
        world.model.setActiveMode(.tabbed, on: world.screen.id); await world.settle()
        let tabbed = world.frames
        _ = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        await undo(world)
        #expect(world.session(1)?.mode == .tabbed && world.frames == tabbed)
        world.model.setActiveMode(.manual, on: world.screen.id); await world.settle()
        #expect(world.frames == original)
    }

    /// Paint floats only because it has no room. After Undo it still gets a pane as soon as there is some.
    @Test func undoKeepsWhyAWindowFloats() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        func open(_ app: String, _ width: Double) async -> WindowID {
            let id = world.add(app, on: 1, .init(x: 20, y: 40, width: max(width, 300), height: 500))
            (world.system.enforcedMinimumWidths[id], world.system.enforcedMinimumHeights[id]) = (width, 450)
            if app == "Notes" { await world.tour() } else { world.send(.created, id); await world.settle() }
            return id
        }
        world.system.measuresOnWrite = true
        let notes = await open("Notes", 200), slides = await open("Slides", 600), paint = await open("Paint", 700)
        try #require(world.session(1)?.automaticallyFloatingWindowIDs == [paint])
        let before = world.frames
        _ = try await world.apply(DesktopWorld.halves("Notes", "Slides"))
        await undo(world)
        #expect(world.frames == before)
        world.remove(slides); await world.settle()
        await world.go(to: 2); await world.go(to: 1); await world.settle()
        #expect(Set(world.session(1)?.bentoState.root?.windowIDs ?? []) == [paint, notes])
    }

    /// The user left Mail mostly past the edge. Its title bar shows, so Undo puts it back there.
    @Test(arguments: [BTPoint(x: -400, y: 100), .init(x: 860, y: 100), .init(x: 200, y: 640)])
    func undoBringsBackAWindowThatStoodMostlyOutside(_ place: BTPoint) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1, .init(x: place.x, y: place.y, width: 620, height: 460)); world.add("Notes", on: 1)
        await world.tour()
        let before = world.frames
        try #require(try await world.apply(DesktopWorld.halves("Mail", "Notes")).offersUndo)
        await undo(world)
        #expect(world.frames == before, "\(world.model.savedLayoutApplier?.message ?? "")")
    }

    /// The result of an Undo is about Undo, not about the layout.
    @Test func anUndoThatFailsSaysSo() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 1)
        await world.tour()
        try #require(try await world.apply(DesktopWorld.halves("Mail", "Notes")).offersUndo)
        world.remove(mail)
        await undo(world)
        #expect(world.model.savedLayoutApplier?.message == "A window of the layout is no longer on this desktop, so nothing was moved.")
        let feedback = String(describing: world.model.lastActionFeedback)
        #expect(feedback.contains("Couldn’t undo the layout") && !feedback.contains("not applied"), "\(feedback)")
    }

    // MARK: Save leaves out what it cannot keep

    /// One odd window or app does not stop the save of the others.
    @Test(arguments: ["every desktop", "outside", "silent app", "typing", "moves during the save", "moves away", "closes", "hidden app",
                      "small window", "dialog of a saved app"])
    func saveKeepsEveryOtherWindow(_ cause: String) async throws {
        let (world, ids) = try await savedWorld(cause == "outside" ? .manual : .bento)
        defer { world.close() }
        let brave = ids["Brave"]!
        var note: String?
        switch cause {
        case "every desktop":
            let widget = world.add("Widget", on: 1)
            world.system.desktopObservation?.windowMembership[widget] = Set((1...4).map { .init(rawValue: $0) })
        case "outside": world.edit(ids["Mail"]!) { $0.frame.origin.x = 5000 }
        case "silent app":
            world.system.unreadVisibleApplicationBundles = ["com.example.Radio"]
            note = "Radio didn’t answer, so its windows can be missing from the setup."
        case "small window":
            let vpn = world.add("Vpn", on: 3)
            world.edit(vpn) { $0.isFloating = true }
            note = "Vpn has no window that fits a layout, so it isn’t in the setup."
        case "dialog of a saved app":
            let dialog = world.add("Mail", on: 1)
            world.edit(dialog) { $0.isFloating = true }
        case "typing": world.clicks = 9
        case "moves during the save":
            // A new window makes BetterTile look at the third desktop.
            world.add("New", on: 3)
            world.onVisit = { [unowned world] space in
                guard space == 3 else { return }
                world.onVisit = nil
                world.system.desktopObservation?.windowMembership[brave] = [.init(rawValue: 3)]
            }
        case "moves away", "closes":
            // The user does it while Save looks at that desktop.
            world.add("New", on: 2)
            world.onVisit = { [unowned world] space in
                guard space == 2 else { return }
                world.onVisit = nil
                world.onPause = { [unowned world] in
                    world.onPause = nil
                    world.clicks = 1
                    if cause == "closes" { world.remove(brave) }
                    else { world.system.desktopObservation?.windowMembership[brave] = [.init(rawValue: 4)] }
                }
            }
        case "hidden app":
            world.edit(brave) { $0.isHidden = true }
            world.add("New", on: 2)
        default: break
        }
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        let status = try #require(world.model.statusMessage)
        #expect(status.hasPrefix("Setup saved."), "\(status)")
        if let note { #expect(status.hasSuffix(note), "\(status)") } else { #expect(!status.contains("isn’t"), "\(status)") }
        #expect(world.current == 1 && world.prompts.isEmpty)
        let apps = world.saved.flatMap(\.slots).flatMap(\.prefer)
        for app in ["Mail", "Notes", "Slides", "Preview", "Brave"] {
            let isGone = app == "Brave" && ["closes", "hidden app"].contains(cause)
            #expect(apps.filter { $0 == .app("com.example." + app) }.count == (isGone ? 0 : 1), "\(app)")
        }
        #expect(!apps.contains(.app("com.example.Widget")))
        if cause == "moves during the save" { #expect(world.saved(with: "Slides")?.slots.count == 4) }
    }

    /// A save that would drop saved windows asks first. Cancel keeps every byte, and so does a file that changed meanwhile.
    @Test(arguments: ["relaunched", "hidden", "minimized", "another desktop grows", "a desktop is gone", "the file changes", "the display changes"])
    func aSaveThatLosesWindowsAsksFirst(_ cause: String) async throws {
        var (world, ids) = try await savedWorld()
        defer { world.close() }
        let file = world.root.appendingPathComponent("Workspaces.json"), before = try Data(contentsOf: file)
        switch cause {
        case "relaunched", "the file changes", "the display changes":
            world = try DesktopWorld(mode: .bento, after: world)
            world.add("Mail", on: 1)
            await world.tour()
        case "hidden": world.edit(ids["Brave"]!) { $0.isHidden = true }
        case "minimized": await world.go(to: 2); world.minimize(ids["Brave"]!); await world.tour()
        case "another desktop grows":
            for app in ["Notes", "Brave"] { world.remove(ids[app]!) }
            for app in ["One", "Two", "Three"] { world.add(app, on: 1) }
            await world.tour()
        default:
            for app in ["Slides", "Preview"] { world.remove(ids[app]!) }
            world.system.desktopObservation?.desktopOrder[world.screen.id]?.remove(at: 2)
            world.system.desktopObservation?.knownSpacesByDisplay[world.screen.id]?.remove(.init(rawValue: 3))
        }
        let external = Data("{}".utf8)
        switch cause {
        case "the file changes": world.onPrompt = { try? external.write(to: file) }
        case "the display changes":
            world.onPrompt = { [system = world.system] in system.availableDisplays[0].persistentIdentifier = "another display" }
        default: world.answer = .cancel
        }
        let revision = world.runtime.setup.revision
        let problem = await world.save()
        #expect(world.prompts.map(\.action) == ["Replace Saved Setup"])
        #expect(world.runtime.setup.revision == revision && world.current == 1)
        #expect(try Data(contentsOf: file) == (cause == "the file changes" ? external : before))
        guard cause != "the file changes", cause != "the display changes" else { return #expect(problem != nil) }
        #expect(problem == "Save cancelled.", "\(problem ?? "")")
        world.answer = .alertFirstButtonReturn
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.prompts.count == 1 && world.saved(with: "Mail") != nil)
        #expect(world.saved.flatMap(\.slots).count == ["relaunched": 1, "another desktop grows": 6, "a desktop is gone": 3][cause, default: 4])
        #expect(await world.save() == nil && world.prompts.isEmpty, "The new save is the one to compare with")
    }

    /// Two desktops lose a Notes window. Only the first desktop has
    /// another app to take its place. Mail has to be the window it moved.
    @Test func aReplacementAndMovesShareARepeatedApp() {
        let a = WorkspaceID(), b = WorkspaceID(), c = WorkspaceID()
        func document(_ apps: [String]) -> SavedLayoutDocument {
            .init(name: "Desktop", mode: .manual, slots: apps.enumerated().map {
                SavedLayoutSlot(id: String($0.offset), bundleID: $0.element)
            })
        }
        for apps in [["Notes", "Mail"], ["Mail", "Notes"]] {
            let old = [a: document(apps), b: document(["Notes"])]
            let moved = [a: document(["Safari"]), c: document(["Notes", "Mail"])]
            for (before, after) in [(old, moved), (moved, old)] {
                let loss = WorkspaceSetupLoss(from: before, to: after, order: [a, b, c], counts: { _ in true })
                #expect(loss.desktops.isEmpty)
            }
        }
        // Per-App Rules exclude the app from loss matching, but the totals
        // in the question must still match the Workspaces page.
        let loss = WorkspaceSetupLoss(from: [a: document(["Mail", "Notes", "Off"])],
                                      to: [a: document(["Notes"])], order: [a], counts: { $0 != "Off" })
        #expect(loss.desktops == [.init(id: a, before: 3, now: 1, applications: ["Mail"])])
    }

    /// A window that moved or got a successor is not lost. The user turned the last app off.
    @Test(arguments: ["moved", "replaced", "off"]) func aSaveWithoutALossDoesNotAsk(_ cause: String) async throws {
        let (world, ids) = try await savedWorld()
        defer { world.close() }
        switch cause {
        case "moved": for app in ["Slides", "Preview"] { await world.move(ids[app]!, to: 4) }
        case "replaced": world.remove(ids["Brave"]!); world.add("New", on: 2)
        default: world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Brave")
        }
        await world.tour()
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.prompts.isEmpty)
    }

    /// A relaunch knows a desktop only by its display and position. During one session, a workspace follows its desktop.
    @Test(arguments: [false, true]) func reorderedDesktopsUseTheirPositionAfterARelaunch(_ relaunches: Bool) async throws {
        var (world, ids) = try await savedWorld()
        defer { world.close() }
        let first = world.saved
        if relaunches {
            world = try DesktopWorld(mode: .bento, after: world)
            for (app, space) in [("Mail", UInt64(1)), ("Notes", 2), ("Brave", 2), ("Slides", 3), ("Preview", 3)] { ids[app] = world.add(app, on: space) }
        }
        world.system.desktopObservation?.desktopOrder[world.screen.id]?.swapAt(1, 2)
        await world.tour()
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        await world.settle()
        // Desktop 2 shows the former third desktop now.
        for app in ["Notes", "Brave"] { #expect(world.place(ids[app]!) == (relaunches ? 3 : 2), "\(app)") }
        for app in ["Slides", "Preview"] { #expect(world.place(ids[app]!) == (relaunches ? 2 : 3), "\(app)") }
        #expect(world.place(ids["Mail"]!) == 1 && world.saved == first && world.launcher.launches.isEmpty)
    }

    /// The format has no place outside the display. A window over an edge comes inside and keeps its size.
    @Test(arguments: [BTPoint(x: 700, y: 100), .init(x: -220, y: 100), .init(x: 200, y: 600)])
    func aWindowOverTheEdgeKeepsItsSize(_ place: BTPoint) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let id = world.add("Notes", on: 1, .init(origin: place, size: .init(width: 520, height: 460)))
        world.add("Mail", on: 2)
        await world.tour()
        #expect(await world.save() == nil)
        #expect(await world.restore() == nil)
        await world.settle()
        let size = try #require(world.frame(id)).size
        #expect(abs(size.width - 520) <= 1 && abs(size.height - 460) <= 1, "\(size)")
    }

    /// Terminal takes whole rows. Alone on a desktop, it still fills the only pane.
    /// A window that the user made smaller does not, so it is saved as it is.
    @Test(arguments: ["any size", "rows", "smaller"]) func aLoneWindowIsSavedAsItLooks(_ kind: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let id = world.add("Term", on: 1)
        if kind == "rows" { world.system.sizeGrids[id] = (.init(width: 7, height: 15), .init(width: 5, height: 28)) }
        await world.tour()
        if kind == "smaller" {
            world.edit(id) { $0.frame.size.width /= 2 }
            world.send(.resized, id)
            await world.settle()
        }
        let frame = try #require(world.frame(id))
        let setup = try #require(world.model.savedLayoutApplier).captureSetup(displayID: world.screen.id)
        let document = try SavedLayoutQuickCapture.document(from: setup, existingNames: [], appNames: [:])
        #expect(document.mode == (kind == "smaller" ? .manual : .bento))
        if kind == "smaller" { #expect(abs(document.windows[0].rect.width * setup.workArea.size.width - frame.size.width) <= 1) }
    }

    /// macOS does not show one desktop. Its earlier save stays, and the others are up to date.
    @Test func aDesktopOutOfReachKeepsItsEarlierSave() async throws {
        let (world, _) = try await savedWorld()
        defer { world.close() }
        world.add("New", on: 2)
        world.add("Other", on: 3)
        await world.settle()
        world.closedDesktops = [2]
        let problem = try #require(await world.save())
        #expect(problem.hasPrefix("Desktop 2 isn’t saved."), "\(problem)")
        #expect(world.model.statusMessage?.hasPrefix("Setup saved.") == true)
        #expect(world.saved(with: "Notes")?.slots.count == 2 && world.saved(with: "Slides")?.slots.count == 3)
        #expect(world.current == 1)
        world.closedDesktops = []
        #expect(await world.save() == nil)
        #expect(world.saved(with: "Notes")?.slots.count == 3)
    }

    /// macOS is still on its way to a desktop, for example right after a cancelled Restore.
    @Test(arguments: ["before", "during", "forever"]) func restoreWaitsUntilMacOSShowsItsDesktops(_ time: String) async throws {
        let (world, _) = try await savedWorld()
        defer { world.close() }
        world.shuffle()
        if time == "during" {
            // The watch starts after the last look at the desktops and before the first step.
            world.model.savedLayoutApplier?.observesKeyboard = true
            world.runtime.observeEscape = { _ in world.hideDesktops(pauses: 3); return {} }
        } else {
            world.hideDesktops(pauses: time == "before" ? 3 : .max)
        }
        let problem = await world.restore()
        #expect(time == "forever" ? problem == "macOS didn’t show BetterTile the desktops." : problem == nil, "\(problem ?? "")")
    }

    /// A user who does not stop typing keeps the Mac. Restore says so, and nothing else.
    @Test func restoreGivesUpWhenTheMacIsInUse() async throws {
        let (world, _) = try await savedWorld()
        defer { world.close() }
        world.clicks = .max
        #expect(await world.restore() == "The Mac stayed in use. Nothing was changed.")
    }

    /// A desktop with nothing inside the display has nothing to save.
    @Test func saveCurrentLayoutSaysThatEveryWindowIsOutside() async throws {
        let id = WindowID(rawValue: "1:1")
        let setup = SavedLayoutCaptureSetup(displayID: .init(rawValue: "main"), session: .manual, windows: [
            .init(id: id, bundleID: "com.example.Mail", frame: .init(x: 3000, y: 0, width: 300, height: 300),
                  constraints: .init(), frontRank: 0)
        ], workArea: .init(x: 0, y: 0, width: 1000, height: 800), members: [], omitted: 0, checked: [id])
        let error = #expect(throws: (any Error).self) {
            try SavedLayoutQuickCapture.document(from: setup, existingNames: [], appNames: ["com.example.Mail": "Mail"])
        }
        #expect(error?.localizedDescription == "Every window of this desktop is outside this display, so there is nothing to save.")
    }
}

private extension SavedLayoutNode {
    var hasEmptyPane: Bool {
        switch self {
        case .empty: true
        case .slot, .group: false
        case let .split(_, _, children): children.contains(where: \.hasEmptyPane)
        }
    }
}
