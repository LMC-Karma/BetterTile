import BetterTileCore
import BetterTileMacOS
import BetterTileTestSupport
import Testing
@testable import BetterTileApp

@MainActor final class RecordingFramePresenter: FocusFramePresenting {
    var effects = FocusEffects()
    var showsInScreenRecordings = false
    private(set) var target: FocusHaloTarget?
    private(set) var log: [String] = []
    var onScreen = true
    var isTargetOnScreen: Bool { target != nil && onScreen }
    func show(_ target: FocusHaloTarget) -> Bool {
        guard onScreen else { return false }
        self.target = target
        log.append("show \(target.windowID)")
        return true
    }
    func hide() { target = nil; log.append("hide") }
    func follow() { log.append("follow") }
    private(set) var isPaused = false
    func pauseBorder() { isPaused = true; log.append("pause") }
    func resumeBorder() { isPaused = false }
    func raiseBorder() { log.append("raise") }
    func restack() { log.append("restack") }
    func dimBriefly() { log.append("dim") }
}

@MainActor
@Suite struct FocusFrameHookupTests {
    @MainActor private final class Harness {
        let presenter = RecordingFramePresenter()
        let clock = ManualClock()
        var focused: WindowSnapshot?
        var confirmed = true
        var dragging = false
        var pressed = false
        var popups: Set<WindowID> = []
        var front: Int32?
        var onDesktop = false
        var reads = 0
        private(set) var hookup: FocusFrameHookup!

        init(_ effects: FocusEffects = FocusEffects(border: .thin)) {
            presenter.effects = effects
            hookup = FocusFrameHookup(presenter: presenter, environment: .init(
                focusedWindow: { [unowned self] in reads += 1; return focused },
                hasKeyboardFocus: { [unowned self] _ in confirmed },
                isWindowGestureActive: { [unowned self] in dragging },
                primaryButtonIsPressed: { [unowned self] in pressed },
                isTransientPopup: { [unowned self] in popups.contains($0.id) },
                frontProcess: { [unowned self] in front },
                hasNoFocusedWindow: { [unowned self] _ in onDesktop },
                windowNumber: { Int($0.id.rawValue.dropFirst()) }
            ), clock: clock.clock)
        }

        func window(_ number: Int) -> WindowSnapshot {
            WindowSnapshot(id: WindowID(rawValue: "w\(number)"), processIdentifier: 1,
                           frame: BTRect(x: 0, y: 0, width: 600, height: 400), displayID: DisplayID(rawValue: "d"))
        }

        func pointer(_ kind: GlobalGestureEventKind, _ x: Double, _ y: Double) {
            pressed = kind != .leftMouseUp
            hookup.pointer(GlobalGestureEvent(kind: kind, position: BTPoint(x: x, y: y), button: 0, modifiers: [], timestamp: 0))
        }

        func settle() async {
            for delay in FocusFrameHookup.settleDelays {
                await clock.waitForSleepers(count: 1)
                clock.advance(by: delay)
            }
            if let task = hookup.settling { await clock.drain(task) }
        }
    }

    @Test func withBothEffectsOffItReadsNothing() {
        for effects in [FocusEffects(), FocusEffects(isEnabled: false, border: .thick, dimming: .strong)] {
            let h = Harness(effects)
            h.focused = h.window(1)
            h.hookup.refresh()
            h.hookup.windowEvent(.init(kind: .focused, windowID: h.focused?.id, processIdentifier: 1))
            #expect(h.reads == 0 && h.hookup.settling == nil && h.presenter.log.isEmpty)
        }
    }

    @Test func aMomentWithoutFocusKeepsTheEffectsAndAnEmptyDesktopRemovesThem() async {
        let h = Harness()
        h.focused = h.window(1)
        h.hookup.refresh()
        h.confirmed = false
        h.hookup.refresh()
        #expect(h.presenter.target != nil)
        await h.settle()
        #expect(h.presenter.target == nil && h.presenter.log.last == "hide")
    }

    @Test func aClosedWindowLosesItsEffectsAtOnce() {
        let h = Harness()
        h.focused = h.window(1)
        h.hookup.refresh()
        h.focused = nil
        h.hookup.windowEvent(.init(kind: .destroyed, windowID: WindowID(rawValue: "w1"), processIdentifier: 1))
        #expect(h.presenter.log == ["show w1", "hide"])
    }

    /// A sheet or a bubble has the focus, and the window behind it is still
    /// the one in use.
    @Test(arguments: [true, false]) func aPopupOfTheSameApplicationKeepsTheEffects(_ isMovable: Bool) async {
        let h = Harness()
        h.front = 1
        h.focused = h.window(1)
        h.hookup.refresh()
        h.focused = h.window(2)
        if isMovable { h.popups = [WindowID(rawValue: "w2")] } else { h.focused?.constraints.isMovable = false }
        h.hookup.refresh()
        await h.settle()
        #expect(h.presenter.target?.windowID == WindowID(rawValue: "w1") && h.presenter.log.last == "restack")
        h.front = 2
        h.hookup.refresh()
        await h.settle()
        #expect(h.presenter.target == nil, "Another application is in front")
    }

    /// After a change to an empty desktop, the application in front can still
    /// report its window on the other desktop.
    @Test func aWindowOnAnotherDesktopGetsNoEffects() async {
        let h = Harness()
        h.front = 1
        h.focused = h.window(1)
        h.hookup.refresh()
        h.presenter.onScreen = false
        h.hookup.refresh()
        await h.settle()
        #expect(h.presenter.target == nil && h.presenter.log.last == "hide")
    }

    @Test func aBurstOfWindowEventsReadsFocusOnlyLater() async {
        let h = Harness()
        h.focused = h.window(1)
        for _ in 0..<20 { h.hookup.windowEvent(.init(kind: .created, windowID: WindowID(rawValue: "w9"), processIdentifier: 9)) }
        #expect(h.reads == 0)
        await h.settle()
        #expect(h.reads == 2 && h.presenter.target != nil)
    }

    @Test func aDragWaitsForItsEndEvenWithoutAnEndReport() async {
        let h = Harness()
        h.focused = h.window(1)
        h.hookup.refresh()
        h.dragging = true
        h.hookup.gestureBegan()
        #expect(h.presenter.log == ["show w1", "pause"])
        await h.clock.waitForSleepers(count: 1)
        h.clock.advance(by: FocusFrameHookup.settleDelays[0])
        await h.clock.waitForSleepers(count: 1)
        #expect(h.presenter.log.count == 2)
        h.dragging = false
        h.clock.advance(by: FocusFrameHookup.gesturePoll)
        await h.clock.waitForSleepers(count: 1)
        #expect(h.presenter.log == ["show w1", "pause", "show w1"])
        h.hookup.stop()
    }
}

/// A shortcut plays the halo and darkens the rest with it.
@Test(.appTestApplication) @MainActor func anActionDimsBrieflyWithItsHalo() throws {
    let (system, model, _) = motionModel()
    defer { model.shutdown() }
    let presenter = RecordingFramePresenter(), halo = RecordingHaloPresenter()
    model.focusFramePresenterFactory = { presenter }
    model.focusHaloPresenterFactory = { halo }
    system.focusedID = system.windows[0].id
    system.windowNumberMap = [system.windows[0].id: 71]
    model.updateConfiguration { $0.focusEffects = FocusEffects(dimming: .light, dimsBriefly: true) }
    #expect(!presenter.log.contains("dim") && !model.focusFrame.dimsOnFocusChange)
    model.perform(.leftHalf)
    #expect(!halo.shown.isEmpty && presenter.log.filter { $0 == "dim" }.count == 1)
    model.updateConfiguration { $0.focusHalo = .off }
    #expect(model.focusFrame.dimsOnFocusChange)
}

/// The application's own events reach the effects.
@Test(.appTestApplication) @MainActor func theModelKeepsTheFocusEffectsCurrent() throws {
    let (system, model, _) = motionModel(peers: 1)
    let presenter = RecordingFramePresenter()
    model.focusFramePresenterFactory = { presenter }
    let focused = system.windows[0], peer = system.windows[1]
    system.focusedID = focused.id
    system.windowNumberMap = [focused.id: 71, peer.id: 72]
    model.updateConfiguration { $0.focusEffects = FocusEffects(border: .thin, dimming: .light) }
    #expect(presenter.effects.border == .thin && presenter.target?.windowID == focused.id)
    #expect(model.dragSnapForTesting.observesChooserMouseDown, "Clicks are watched while a border is on")
    system.focusedID = peer.id
    system.eventHandler?(.init(kind: .focused, windowID: peer.id, processIdentifier: peer.processIdentifier))
    #expect(presenter.target?.windowID == peer.id)

    system.permission = false
    model.refreshPermission()
    #expect(presenter.target == nil)
    system.permission = true
    model.refreshPermission()
    #expect(presenter.target?.windowID == peer.id, "The effects return with Accessibility access")

    model.updateConfiguration { $0.focusEffects.isEnabled = false }
    #expect(presenter.target == nil && !model.dragSnapForTesting.observesChooserMouseDown)
    model.updateConfiguration { $0.focusEffects.isEnabled = true }
    #expect(presenter.target != nil)
    model.shutdown()
    #expect(presenter.target == nil && model.focusFrame.settling == nil, "Nothing starts the effects again at quit")
}
