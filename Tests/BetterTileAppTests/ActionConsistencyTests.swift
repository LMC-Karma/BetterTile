import AppKit
import BetterTileCore
@testable import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

/// One action gives one result, whatever started it: the keyboard, the
/// Layout Wheel, the menu, a title-bar double click or a drag.
@MainActor private struct ActionBench {
    let system: FakeAppWindowSystem
    let model: BetterTileModel
    let motion = MotionLog()
    let halo = RecordingHaloPresenter()
    let tiled: [BTRect]
    private let setupHalos: Int

    /// Two peers beside the focused window on an Adaptive desktop.
    init(mode: LayoutMode = .bento) async throws {
        _ = NSApplication.shared
        system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        for index in 0..<2 {
            system.windows.append(WindowSnapshot(
                id: WindowID(rawValue: "peer-\(index)"), processIdentifier: 43 + Int32(index),
                frame: BTRect(x: 100 + Double(index) * 40, y: 60, width: 300, height: 300),
                displayID: system.mainDisplay.id))
        }
        system.focusedID = system.windows[0].id
        system.windowNumberMap = Dictionary(uniqueKeysWithValues: system.windows.enumerated().map { ($1.id, 71 + $0) })
        let model = makeModel(system: system)
        self.model = model
        model.applicationNameForProcess = { _ in nil }
        // The first placement builds the presenter, so replace it before that.
        let halo = halo
        model.focusHaloPresenterFactory = { halo }
        if mode == .bento {
            model.setActiveMode(.bento)
            let system = system
            try #require(await system.waitFor { system.frameWriteCounts.count == 3 && model.settlementTasks.isEmpty })
        }
        tiled = system.windows.map(\.frame)
        setupHalos = halo.shown.count
        model.windowMotionForTesting = motion
    }

    /// The halos since the desktop was arranged.
    var halos: [FocusHaloTarget] { Array(halo.shown.dropFirst(setupHalos)) }

    var focused: WindowSnapshot { system.windows[0] }
    var peersAreMinimized: Bool { system.windows.dropFirst().allSatisfy(\.isMinimized) }
    var isTiled: Bool {
        system.windows.allSatisfy { !$0.isMinimized }
            && zip(system.windows, tiled).allSatisfy { $0.frame.approximatelyEquals($1, tolerance: 1) }
    }

    func perform(_ action: WindowAction, wheel: Bool) throws {
        if wheel {
            let target = try #require(model.captureLayoutWheelTarget())
            model.performLayoutWheel(.windowAction(action), for: target)
        } else {
            model.perform(action)
        }
    }

    /// Double-clicks the focused window's title bar through the real controller.
    func doubleClickTitleBar(event number: Int) async throws {
        let controller = model.titleBarDoubleClickForTesting
        var callback: ((NSEvent) -> Void)?
        let frame = focused.frame
        controller.stop()
        controller.addGlobalMonitor = { _, handler in callback = handler; return NSObject() }
        controller.removeEventMonitor = { _ in }
        controller.systemDoubleClickActionIsDisabled = { true }
        controller.pointerLocation = { BTPoint(x: frame.midX, y: frame.minY + 10) }
        controller.start()
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0,
            context: nil, eventNumber: number, clickCount: 2, pressure: 0))
        try #require(callback != nil)
        callback?(event)
        for _ in 0..<20 { await Task.yield() }
    }
}

@Suite(.appTestApplication) @MainActor struct ActionConsistencyTests {
    // MARK: Title-bar double click

    @Test func aTitleBarDoubleClickEntersAndLeavesFocusModeLikeTheShortcut() async throws {
        let bench = try await ActionBench(); defer { bench.model.shutdown() }
        try await bench.doubleClickTitleBar(event: 7)
        #expect(bench.focused.frame == bench.system.mainDisplay.visibleFrame)
        #expect(bench.peersAreMinimized)
        #expect(bench.model.lastActionFeedback?.message == "Focus mode · 2 minimized")
        #expect(bench.halos.last?.windowID == bench.focused.id)
        #expect(bench.motion.kinds == [.keyboardSnap])

        try await bench.doubleClickTitleBar(event: 8)
        #expect(await bench.system.waitFor(timeout: .seconds(3)) { bench.isTiled }, "\(bench.system.windows.map(\.frame))")
        #expect(bench.model.lastActionFeedback?.message == "Layout restored")
    }

    // MARK: Focus actions

    @Test(arguments: [WindowAction.almostMaximize, .center, .centerResize], [false, true])
    func aFocusActionCoversItsPeersFromTheKeyboardAndTheWheel(_ action: WindowAction, wheel: Bool) async throws {
        let bench = try await ActionBench(); defer { bench.model.shutdown() }
        let expected = try #require(StandardActionEngine().targetFrame(
            for: action, window: bench.focused, display: bench.system.mainDisplay))
        try bench.perform(action, wheel: wheel)
        #expect(bench.focused.frame.approximatelyEquals(expected, tolerance: 1), "\(bench.focused.frame)")
        #expect(bench.peersAreMinimized)
        #expect(bench.model.lastActionFeedback?.message == "Focus mode · 2 minimized")

        // The same action again ends Focus mode, as Maximize does.
        try bench.perform(action, wheel: wheel)
        #expect(await bench.system.waitFor(timeout: .seconds(3)) { bench.isTiled }, "\(bench.system.windows.map(\.frame))")
    }

    @Test(arguments: [false, true])
    func anotherFocusActionResizesTheFocusWindowAndKeepsItsPeersAway(wheel: Bool) async throws {
        let bench = try await ActionBench(); defer { bench.model.shutdown() }
        try bench.perform(.centerResize, wheel: wheel)
        try #require(bench.peersAreMinimized)
        try bench.perform(.maximize, wheel: wheel)
        #expect(bench.focused.frame == bench.system.mainDisplay.visibleFrame)
        #expect(bench.peersAreMinimized)
        #expect(bench.model.lastActionFeedback?.kind == .success)
        // Maximize is now the action to repeat.
        try bench.perform(.maximize, wheel: wheel)
        #expect(await bench.system.waitFor(timeout: .seconds(3)) { bench.isTiled }, "\(bench.system.windows.map(\.frame))")
    }

    @Test(arguments: [false, true])
    func restoreNeverLeavesATiledWindowOverItsPeers(wheel: Bool) async throws {
        let bench = try await ActionBench(); defer { bench.model.shutdown() }
        // The window is in its pane: refuse and say so. Its history still
        // holds the frame from before the layout.
        try bench.perform(.restore, wheel: wheel)
        #expect(bench.isTiled, "\(bench.system.windows.map(\.frame))")
        #expect(bench.model.lastActionFeedback?.kind == .failure)
        #expect(bench.model.statusMessage == "This window is already in its pane.")

        // The application moved it away: Restore returns it to its pane.
        bench.system.windows[0].frame = BTRect(x: 200, y: 150, width: 350, height: 300)
        try bench.perform(.restore, wheel: wheel)
        #expect(bench.isTiled, "\(bench.system.windows.map(\.frame))")
        #expect(bench.model.lastActionFeedback?.kind == .success)
    }

    @Test func restoreStillUsesHistoryOnAManualDesktop() async throws {
        let bench = try await ActionBench(mode: .manual); defer { bench.model.shutdown() }
        let original = bench.focused.frame
        bench.model.perform(.leftHalf)
        try #require(bench.focused.frame != original)
        bench.model.perform(.restore)
        #expect(bench.focused.frame == original)
    }

    // MARK: Focus halo

    // MARK: Focus mode motion

    // MARK: Refusals

    @Test(arguments: [false, true])
    func aRefusedSavedLayoutShowsAFailurePill(wheel: Bool) throws {
        let f = try SavedLayoutActionFixture(); defer { f.close() }
        let file = f.url.lastPathComponent
        let key = KeyboardShortcut(keyCode: 18, modifiers: [.control, .option], keyLabel: "1")
        try #require(f.model.setSavedLayoutActions(file, .init(shortcut: key, showInWheel: true)))
        let target = try #require(f.model.captureLayoutWheelTarget())
        try Data("damaged".utf8).write(to: f.url)
        if wheel { f.model.performLayoutWheel(.savedLayout(file: file, name: "Writing"), for: target) }
        else { f.model.handleSavedLayoutShortcut(file) }
        #expect(f.model.statusMessage == "This Saved Layout could not be opened. Reload the library and try again.")
        #expect(f.model.lastActionFeedback?.kind == .failure)
        #expect(f.model.lastActionFeedback?.detail == f.model.statusMessage)
    }

    @Test func aRefusedWindowShortcutIsReported() throws {
        let hotKeys = FakeSavedLayoutHotKeys()
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeOffscreenModel(store: .init(fileURL: root.appendingPathComponent("config.json")), system: system,
                                       startRuntime: false, shortcutMonitor: hotKeys.monitor)
        defer { model.shutdown() }
        #expect(model.shortcutProblem(.leftHalf) == nil)
        hotKeys.monitor.registerHotKey = { _, _, _, _ in -9878 }
        model.updateConfiguration { configuration in
            for index in configuration.shortcuts.indices where configuration.shortcuts[index].action == .leftHalf {
                configuration.shortcuts[index].shortcut = KeyboardShortcut(keyCode: 40, modifiers: [.command], keyLabel: "K")
            }
        }
        #expect(model.shortcutProblem(.leftHalf)?.hasPrefix("macOS could not register this shortcut.") == true)
        #expect(model.shortcutProblem(.moveLeft) == nil || model.configuration.shortcuts.contains {
            $0.action == .moveLeft && $0.shortcut != nil
        })
    }

    // MARK: Settings text

}
