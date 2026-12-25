import AppKit
import BetterTileTestSupport
import IOKit.hidsystem
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor private final class SwapMouse: LayoutWheelMiddleClickMonitoring {
    var eventHandler: ((LayoutWheelMiddleClickEvent) -> Void)?
    var failureHandler: ((String?) -> Void)?
    var isRunning = false
    var trigger = LayoutWheelTriggers.Mouse.off
    var acceptsNewGesture = true
    func start() -> Bool { isRunning = true; return true }
    func stop() { isRunning = false }
}

@MainActor private final class SwapPresenter: LayoutWheelPresenting {
    var usesLiquidGeometry = true
    var latest: LayoutWheelPresentation?
    var swaps: [LayoutWheelPresentation] = []
    var acknowledgments: [LayoutWheelAcknowledgment] = []
    var opens = 0
    var isShown = false
    var placementsShown = false
    func open(_ presentation: LayoutWheelPresentation) { latest = presentation; opens += 1; isShown = true }
    func update(_ presentation: LayoutWheelPresentation) { latest = presentation }
    func swap(_ presentation: LayoutWheelPresentation) { latest = presentation; swaps.append(presentation) }
    func showPlacements(_ placements: [Placement]) { placementsShown = true }
    func hidePlacements() { placementsShown = false }
    func close() { isShown = false }
    func end(_ acknowledgment: LayoutWheelAcknowledgment) { acknowledgments.append(acknowledgment); isShown = false }
}

enum SwapTrigger: String, CaseIterable, Sendable {
    /// Control, Option and Shift swap with Command. Command, Option and Control swap with Shift,
    /// and so does a plain middle click.
    case chord, chordWithCommand, rightControl, middle, optionMiddle

    var isMouse: Bool { self == .middle || self == .optionMiddle }
    var swap: ShortcutModifiers { self == .chordWithCommand || self == .middle ? .shift : .command }
    var chord: ShortcutModifiers {
        switch self {
        case .chord: [.control, .option, .shift]
        case .chordWithCommand: [.control, .option, .command]
        case .rightControl: .control
        case .middle: []
        case .optionMiddle: .option
        }
    }
    var triggers: LayoutWheelTriggers {
        .init(keyboardEnabled: !isMouse, keyboard: self == .rightControl ? .rightControl : .modifiers,
              modifiers: self == .chordWithCommand ? chord : LayoutWheelTriggers.defaultModifiers,
              mouse: self == .middle ? .middleClick : self == .optionMiddle ? .optionMiddleClick : .off)
    }
}

/// Which contents the presets have. The top slot differs in each, so a commit names its preset.
enum SwapStyles: String, CaseIterable, Sendable { case custom, grouped, mixed }

/// Sends events through the monitors that the controller installed. No real input, no panel.
@MainActor private final class SwapHarness {
    static let actions: [WindowAction] = [.leftHalf, .rightHalf, .topHalf]
    /// The Grouped top parent runs these. They differ from the slots, so a commit names its layout too.
    static let groupActions: [WindowAction] = [.maximize, .center, .bottomHalf]
    let kind: SwapTrigger
    let usesGlobalMonitor: Bool
    let presenter = SwapPresenter()
    let mouse = SwapMouse()
    var controller: LayoutWheelController!
    var presets: [LayoutWheelPreset] = []
    var active: UUID?
    var changes: [UUID] = []
    var commits: [LayoutWheelCommand] = []
    /// What had happened, in order, when each callback ran.
    var log: [String] = []
    var pointer = BTPoint(x: 800, y: 500)
    var keyDowns: UInt32 = 7
    var time: TimeInterval = 100
    var failsModifierMonitors = false
    var visibleFrame = BTRect(x: 0, y: 0, width: 1600, height: 1000)
    private var installed: [ObjectIdentifier: (token: NSObject, mask: UInt64)] = [:]
    private var local: [UInt64: @MainActor (LayoutWheelInput) -> Bool] = [:]
    private var global: [UInt64: (NSEvent) -> Void] = [:]
    private let handled: AsyncStream<Void>

    init(_ kind: SwapTrigger, styles: SwapStyles = .custom, global usesGlobal: Bool = false, count: Int = 3) {
        self.kind = kind
        usesGlobalMonitor = usesGlobal
        let (events, markHandled) = AsyncStream.makeStream(of: Void.self)
        handled = events
        presets = (0..<count).map { index in
            LayoutWheelPreset(name: "Preset \(index)", contents: Self.contents(index, styles, kind.triggers))
        }
        active = presets.first?.id
        controller = LayoutWheelController(
            configuration: .init(layoutWheel: Self.contents(0, styles, kind.triggers)),
            presenter: presenter, activationDelay: .seconds(3600),
            now: { [unowned self] in time },
            pointerProvider: { [unowned self] in pointer },
            addGlobalMonitor: { [unowned self] mask, handler in
                guard let token = install(mask) else { return nil }
                self.global[mask.rawValue] = handler
                return token
            }, addLocalMonitor: { [unowned self] mask, handler in
                guard let token = install(mask) else { return nil }
                self.local[mask.rawValue] = handler
                return token
            }, removeMonitor: { [unowned self] token in
                installed.removeValue(forKey: ObjectIdentifier(token as AnyObject))
            }, keyDownCount: { [unowned self] in keyDowns }, middleClickMonitor: mouse)
        controller.captureHandler = { [unowned self] _ in
            .init(windowID: .init(rawValue: "fixture"), displayID: .init(rawValue: "display"), visibleFrame: visibleFrame)
        }
        controller.previewHandler = { _, _ in .ready(placements: []) }
        controller.commitHandler = { [unowned self] command, _ in commits.append(command); log.append("commit") }
        controller.gestureEndedHandler = { [unowned self] in log.append("ended") }
        controller.presets = { [unowned self] in (presets, active ?? UUID()) }
        controller.onPresetChange = { [unowned self] id in
            changes.append(id)
            log.append(controller.isOpen || presenter.isShown ? "changed while open" : "changed")
        }
        controller.globalInputHandledForTesting = { markHandled.yield() }
        controller.start()
    }

    static func contents(_ index: Int, _ styles: SwapStyles, _ triggers: LayoutWheelTriggers) -> LayoutWheelConfiguration {
        let command = LayoutWheelCommand.windowAction(actions[index % actions.count])
        let slots = Array(repeating: Optional(command), count: LayoutWheelConfiguration.slotCount)
        let grouped = styles == .grouped || (styles == .mixed && index % 2 == 1)
        var result = LayoutWheelConfiguration(style: grouped ? .grouped : .custom, levelCount: index % 2 == 0 ? .one : .two,
                                              innerSlots: slots, outerSlots: slots, groupedInnerSlots: slots, triggers: triggers)
        let parent = LayoutWheelCommand.windowAction(groupActions[index % groupActions.count])
        result.groupOverrides = Dictionary(uniqueKeysWithValues: LayoutWheelSector.allCases.map {
            ($0.rawValue, LayoutWheelGroupContents(quickAction: parent, options: [parent]))
        })
        return result
    }

    private func install(_ mask: NSEvent.EventTypeMask) -> NSObject? {
        if failsModifierMonitors, mask == .flagsChanged { return nil }
        let token = NSObject()
        installed[ObjectIdentifier(token)] = (token, mask.rawValue)
        return token
    }

    func monitors(_ mask: NSEvent.EventTypeMask) -> Int { installed.values.count { $0.mask == mask.rawValue } }
    var gestureMonitors: Int { installed.count - monitors(.flagsChanged) }

    private func send(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags, keyCode: UInt16) async throws -> Bool {
        let mask: NSEvent.EventTypeMask = type == .flagsChanged ? .flagsChanged : .keyDown
        guard monitors(mask) > 0 else { return false }
        if !usesGlobalMonitor {
            let handler = try #require(local[mask.rawValue])
            return handler(.init(keyCode: keyCode, flags: flags))
        }
        let event = try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
        let handler = try #require(global[mask.rawValue])
        handler(event)
        var events = handled.makeAsyncIterator()
        await events.next()
        return false
    }

    /// Sends the state of the keyboard after a change: the held modifiers with their device bits.
    func modifiers(_ held: ShortcutModifiers, function: Bool = false, keyCode: UInt16 = 55) async throws {
        var raw: UInt = 0
        if held.contains(.control) {
            raw |= NSEvent.ModifierFlags.control.rawValue
                | UInt(kind == .rightControl ? NX_DEVICERCTLKEYMASK : NX_DEVICELCTLKEYMASK)
        }
        if held.contains(.option) { raw |= NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICELALTKEYMASK) }
        if held.contains(.shift) { raw |= NSEvent.ModifierFlags.shift.rawValue | UInt(NX_DEVICELSHIFTKEYMASK) }
        if held.contains(.command) { raw |= NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICELCMDKEYMASK) }
        if function { raw |= NSEvent.ModifierFlags.function.rawValue }
        _ = try await send(.flagsChanged, flags: .init(rawValue: raw), keyCode: keyCode)
    }

    @discardableResult func key(_ code: UInt16, held: ShortcutModifiers? = nil) async throws -> Bool {
        keyDowns += 1
        return try await send(.keyDown, flags: TriggerFlags.flags(held ?? kind.chord), keyCode: code)
    }

    func click(_ event: LayoutWheelMiddleClickEventKind, held: ShortcutModifiers? = nil) {
        mouse.eventHandler?(.init(kind: event, position: pointer, button: 2, modifiers: held ?? kind.chord,
                                  timestamp: UInt64(time * 1e9)))
    }

    func open() async throws {
        if kind.isMouse {
            click(.down)
        } else {
            try await modifiers(kind.chord, keyCode: 0x3E)
            controller.handleActivationDeadline(generation: 1)
        }
        try #require(controller.isOpen)
    }

    func pressSwap() async throws { try await modifiers(kind.chord.union(kind.swap)) }
    func releaseSwap() async throws { try await modifiers(kind.chord) }
    /// Swaps, then waits until the pointer can select again.
    func swap(rests: Bool = true) async throws {
        try await pressSwap()
        try await releaseSwap()
        if rests { time += LayoutWheelController.swapRest }
    }

    func move(by offset: Double) {
        pointer.y += offset
        time += 0.01
        if kind.isMouse { click(.dragged) } else { controller.handlePointer(pointer) }
    }

    /// Moves to the top slot of the inner ring, wherever the pointer is.
    func pointAtTop() {
        pointer = BTPoint(x: 800, y: 500)
        move(by: -52)
    }

    func releaseTrigger(held: ShortcutModifiers = []) async throws {
        if kind.isMouse { click(.up) } else { try await modifiers(held, keyCode: 0x3E) }
    }

    var command: LayoutWheelCommand? { commits.last }
    static func command(_ index: Int) -> LayoutWheelCommand { .windowAction(actions[index]) }
    /// What the shown wheel runs at its selection.
    var shownCommand: LayoutWheelCommand? {
        guard let shown = presenter.latest, let selection = shown.selection else { return nil }
        let wheel = shown.configuration
        return wheel.style == .grouped && selection.ring == wheel.groupRing
            ? wheel.group(at: selection.sector).quickAction : wheel.command(at: selection)
    }

    func expectNothingLeft(_ location: SourceLocation = #_sourceLocation) {
        #expect(!controller.isOpen, sourceLocation: location)
        #expect(!presenter.isShown && !presenter.placementsShown, sourceLocation: location)
        #expect(gestureMonitors == 0, sourceLocation: location)
        #expect(monitors(.flagsChanged) == (kind.isMouse ? 0 : 2), sourceLocation: location)
    }
}

private enum TriggerFlags {
    static func flags(_ modifiers: ShortcutModifiers) -> NSEvent.ModifierFlags {
        var flags = NSEvent.ModifierFlags()
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }
}

@MainActor @Suite(.macOSTestApplication) struct LayoutWheelSwapTests {
    // MARK: Swapping

    @Test(arguments: SwapTrigger.allCases, [false, true])
    func swapShowsTheNextPresetOverTheSameWindow(kind: SwapTrigger, global: Bool) async throws {
        let h = SwapHarness(kind, styles: .mixed, global: global); defer { h.controller.stop() }
        try await h.open()
        let opened = try #require(h.presenter.latest)
        #expect(opened.presetName == nil)
        try await h.pressSwap()
        // The key must come up first: Command can still become a shortcut.
        #expect(h.presenter.swaps.isEmpty)
        try await h.releaseSwap()
        let swapped = try #require(h.presenter.swaps.first)
        #expect(h.presenter.swaps.count == 1 && h.presenter.opens == 1)
        #expect(swapped.presetName == "Preset 1")
        #expect(swapped.configuration.style == .grouped && swapped.configuration.levelCount == .two)
        #expect(swapped.configuration.triggers == kind.triggers)
        #expect(swapped.placement.center == opened.placement.center)
        #expect(swapped.placement.diameter > opened.placement.diameter)
        #expect(swapped.selection == nil && swapped.pointer == nil)
        // Nothing is reported while the wheel is open.
        #expect(h.changes.isEmpty)
        try await h.releaseTrigger()
        #expect(h.changes == [h.presets[1].id] && h.commits.isEmpty)
        h.expectNothingLeft()
    }

    @Test(arguments: SwapTrigger.allCases, [false, true])
    func swapTwiceThenAllTheWayRound(kind: SwapTrigger, global: Bool) async throws {
        let h = SwapHarness(kind, global: global); defer { h.controller.stop() }
        try await h.open()
        try await h.swap()
        try await h.swap()
        #expect(h.presenter.latest?.presetName == "Preset 2")
        try await h.swap()
        #expect(h.presenter.latest?.presetName == "Preset 0")
        #expect(h.presenter.latest?.configuration.levelCount == .one)
        h.pointAtTop()
        try await h.releaseTrigger()
        // The wheel ended on the preset that opened, so there is nothing to save.
        #expect(h.commits == [SwapHarness.command(0)] && h.changes.isEmpty)
        h.expectNothingLeft()
    }

    @Test(arguments: SwapTrigger.allCases, SwapStyles.allCases)
    func swapThenReleaseWithoutMovingRunsNothing(kind: SwapTrigger, styles: SwapStyles) async throws {
        for selectsFirst in [false, true] {
            let h = SwapHarness(kind, styles: styles); defer { h.controller.stop() }
            try await h.open()
            if selectsFirst {
                h.pointAtTop()
                #expect(h.presenter.latest?.selection != nil)
            }
            try await h.swap()
            #expect(h.presenter.latest?.selection == nil && h.presenter.latest?.fan == .init())
            #expect(!h.presenter.placementsShown)
            // A hand that lets go moves a little. The release reads the pointer itself.
            h.time += 1
            h.pointer.x += 3; h.pointer.y -= 3
            try await h.releaseTrigger()
            #expect(h.commits.isEmpty, "\(kind) \(styles) selected first: \(selectsFirst)")
            #expect(h.presenter.acknowledgments == [.cancel])
            #expect(h.changes == [h.presets[1].id])
            h.expectNothingLeft()
        }
    }

    @Test(arguments: SwapTrigger.allCases, SwapStyles.allCases)
    func swapThenMoveAndReleaseRunsTheNewSlot(kind: SwapTrigger, styles: SwapStyles) async throws {
        let h = SwapHarness(kind, styles: styles); defer { h.controller.stop() }
        try await h.open()
        h.pointAtTop()
        try await h.swap()
        h.move(by: -5)
        #expect(h.presenter.latest?.selection == nil)
        h.move(by: -1)
        #expect(h.presenter.latest?.selection?.sector == .top)
        #expect(h.presenter.latest?.presetName == nil)
        // Preset 1 has two levels. The pointer is on the inner ring, whose slots belong to that preset.
        let shown = h.shownCommand
        try await h.releaseTrigger()
        #expect(h.commits == [SwapHarness.command(1)] && shown == h.command)
        #expect(h.log == ["ended", "changed", "commit"])
        h.expectNothingLeft()
    }

    /// The new icons need a moment to appear, so a flick right after the swap must not run one.
    @Test(arguments: SwapTrigger.allCases, SwapStyles.allCases)
    func aFlickBeforeTheNewIconsAreVisibleRunsNothing(kind: SwapTrigger, styles: SwapStyles) async throws {
        for (milliseconds, runs) in [(0.0, false), (99, false), (101, true)] {
            for seen in [false, true] {
                let h = SwapHarness(kind, styles: styles); defer { h.controller.stop() }
                try await h.open()
                h.pointAtTop()
                try await h.swap(rests: false)
                h.time += milliseconds / 1000
                h.pointer.y -= 8
                if seen { if kind.isMouse { h.click(.dragged) } else { h.controller.handlePointer(h.pointer) } }
                #expect((h.presenter.latest?.selection != nil) == (seen && runs))
                try await h.releaseTrigger()
                #expect(h.commits.count == (runs ? 1 : 0), "\(kind) \(styles) \(milliseconds) ms, seen: \(seen)")
                h.expectNothingLeft()
            }
        }
    }

    /// The deadline above also comes without a call from a test.
    @Test func theRestEndsByItself() async throws {
        let h = SwapHarness(.chord); defer { h.controller.stop() }
        try await h.open()
        try await h.swap(rests: false)
        h.move(by: -60)
        h.time += LayoutWheelController.swapRest
        #expect(await waitUntil { h.presenter.latest?.selection != nil })
        #expect(h.presenter.latest?.selection?.sector == .top)
    }

    // MARK: Cancelling

    @Test(arguments: SwapTrigger.allCases, [false, true])
    func anyKeyWhileTheSwapModifierIsDownCancels(kind: SwapTrigger, global: Bool) async throws {
        // C, Space, Tab, an arrow, Return and Escape.
        for code: UInt16 in [8, 49, 48, 124, 36, 53] {
            let h = SwapHarness(kind, global: global); defer { h.controller.stop() }
            try await h.open()
            h.pointAtTop()
            try await h.pressSwap()
            try await h.key(code, held: kind.chord.union(kind.swap))
            h.expectNothingLeft()
            try await h.releaseSwap()
            try await h.releaseTrigger()
            #expect(h.commits.isEmpty && h.presenter.swaps.isEmpty && h.changes.isEmpty)
            #expect(h.presenter.opens == 1)
        }
    }

    /// Carbon hot keys, and keys that another app takes, never reach the key monitors.
    @Test(arguments: SwapTrigger.allCases)
    func aKeyThatOnlyTheSystemSawCancels(kind: SwapTrigger) async throws {
        let h = SwapHarness(kind); defer { h.controller.stop() }
        try await h.open()
        h.pointAtTop()
        try await h.pressSwap()
        h.keyDowns += 1
        try await h.releaseSwap()
        #expect(h.presenter.swaps.isEmpty && h.presenter.acknowledgments == [.cancel])
        try await h.releaseTrigger()
        #expect(h.commits.isEmpty)
        h.expectNothingLeft()
    }

    @Test(arguments: SwapTrigger.allCases, [false, true])
    func anotherModifierAloneCancels(kind: SwapTrigger, global: Bool) async throws {
        let all: [ShortcutModifiers] = [.command, .shift, .option, .control]
        let used = kind == .optionMiddle ? .option : kind.chord
        for other in all where !used.contains(other) && other != kind.swap {
            let h = SwapHarness(kind, global: global); defer { h.controller.stop() }
            try await h.open()
            h.pointAtTop()
            try await h.modifiers(kind.chord.union(other))
            h.expectNothingLeft()
            try await h.releaseTrigger()
            #expect(h.commits.isEmpty)
        }
    }

    @Test(arguments: SwapTrigger.allCases, [false, true])
    func fnCancelsBeforeAndDuringTheSwapKey(kind: SwapTrigger, global: Bool) async throws {
        for during in [false, true] {
            let h = SwapHarness(kind, global: global); defer { h.controller.stop() }
            try await h.open()
            h.pointAtTop()
            if during { try await h.pressSwap() }
            try await h.modifiers(during ? kind.chord.union(kind.swap) : kind.chord, function: true, keyCode: 63)
            h.expectNothingLeft()
            try await h.releaseSwap()
            try await h.releaseTrigger()
            #expect(h.commits.isEmpty && h.presenter.swaps.isEmpty)
        }
    }

    @Test(arguments: [SwapTrigger.chord, .chordWithCommand, .rightControl], [false, true])
    func aTriggerKeyThatComesUpWhileTheSwapKeyIsDownCancels(kind: SwapTrigger, global: Bool) async throws {
        for key in [ShortcutModifiers.control, .option, .shift, .command] where kind.chord.contains(key) {
            let h = SwapHarness(kind, global: global); defer { h.controller.stop() }
            try await h.open()
            h.pointAtTop()
            try await h.pressSwap()
            try await h.modifiers(kind.chord.subtracting(key).union(kind.swap), keyCode: 0x3E)
            h.expectNothingLeft()
            try await h.modifiers([], keyCode: 55)
            #expect(h.commits.isEmpty && h.presenter.swaps.isEmpty && h.changes.isEmpty)
        }
        // Both keys can come up between two samples.
        let h = SwapHarness(kind, global: global); defer { h.controller.stop() }
        try await h.open()
        h.pointAtTop()
        try await h.pressSwap()
        try await h.modifiers([], keyCode: 0x3E)
        #expect(h.commits.isEmpty && h.presenter.swaps.isEmpty)
        h.expectNothingLeft()
    }

    @Test(arguments: [SwapTrigger.middle, .optionMiddle], [false, true])
    func theButtonThatComesUpWhileTheSwapKeyIsDownCancels(kind: SwapTrigger, seen: Bool) async throws {
        let h = SwapHarness(kind); defer { h.controller.stop() }
        try await h.open()
        h.pointAtTop()
        // The button can come up before the monitor has delivered the key.
        if seen { try await h.pressSwap() }
        h.click(.up, held: kind.chord.union(kind.swap))
        #expect(h.commits.isEmpty && h.presenter.swaps.isEmpty)
        h.expectNothingLeft()
        // The next click opens again.
        try await h.open()
        #expect(h.presenter.opens == 2)
    }

    // MARK: Reporting

    @Test(arguments: SwapTrigger.allCases)
    func aCancelKeepsTheNewPreset(kind: SwapTrigger) async throws {
        let h = SwapHarness(kind); defer { h.controller.stop() }
        try await h.open()
        try await h.swap()
        try await h.key(53)
        #expect(h.changes == [h.presets[1].id] && h.commits.isEmpty)
        #expect(h.log == ["ended", "changed"])
        h.expectNothingLeft()
    }

    /// The owner of the presets saves the new one in the callback. The command still runs once.
    @Test func savingInTheCallbackDoesNotStopTheCommand() async throws {
        let h = SwapHarness(.chord); defer { h.controller.stop() }
        h.controller.onPresetChange = { id in
            h.changes.append(id)
            h.active = id
            h.controller.configuration.layoutWheel = h.presets[1].contents
        }
        try await h.open()
        try await h.swap()
        h.pointAtTop()
        try await h.releaseTrigger()
        #expect(h.commits == [SwapHarness.command(1)] && h.changes == [h.presets[1].id])
        h.expectNothingLeft()
    }

    // MARK: Place

    @Test func aLargerWheelMovesOnlyToStayOnTheScreen() async throws {
        let h = SwapHarness(.chord, styles: .mixed); defer { h.controller.stop() }
        h.pointer = BTPoint(x: 10, y: 10)
        try await h.open()
        let small = try #require(h.presenter.latest)
        try await h.swap()
        let large = try #require(h.presenter.latest)
        #expect(large.placement.center.x > small.placement.center.x && large.placement.center.y > small.placement.center.y)
        // The reserved area holds both, so the panel never moves or grows.
        let reserved = try #require(small.reservedFrame)
        #expect(large.reservedFrame == reserved)
        for frame in [small.placement.frame, large.placement.frame] {
            #expect(frame.minX >= reserved.minX && frame.minY >= reserved.minY)
            #expect(frame.maxX <= reserved.maxX && frame.maxY <= reserved.maxY)
        }
        // The move put another slot under the resting pointer. It selects nothing.
        try await h.releaseTrigger()
        #expect(h.commits.isEmpty)
    }

    /// A drag that was queued before the swap must not aim at the new preset.
    @Test func aDragFromBeforeTheSwapSelectsNothing() async throws {
        let h = SwapHarness(.middle); defer { h.controller.stop() }
        try await h.open()
        h.pointAtTop()
        let queued = LayoutWheelMiddleClickEvent(kind: .dragged, position: .init(x: 800, y: 420), button: 2,
                                                 modifiers: [], timestamp: UInt64(h.time * 1e9))
        h.time += 0.05
        try await h.swap()
        h.mouse.eventHandler?(queued)
        #expect(h.presenter.latest?.selection == nil)
        h.click(.up)
        #expect(h.commits.isEmpty)
    }

    // MARK: Monitors

    @Test(arguments: [SwapTrigger.middle, .optionMiddle])
    func aMouseOnlySetupWatchesModifiersOnlyWhileTheWheelIsOpen(kind: SwapTrigger) async throws {
        let h = SwapHarness(kind); defer { h.controller.stop() }
        #expect(h.monitors(.flagsChanged) == 0)
        try await h.open()
        #expect(h.monitors(.flagsChanged) == 2)
        try await h.swap()
        #expect(h.monitors(.flagsChanged) == 2)
        try await h.releaseTrigger()
        #expect(h.monitors(.flagsChanged) == 0)
        try await h.open()
        h.controller.suspend()
        #expect(h.monitors(.flagsChanged) == 0)
    }

    @Test func aMouseWheelWorksWithoutTheModifierMonitor() async throws {
        let h = SwapHarness(.middle); defer { h.controller.stop() }
        var failures: [String?] = []
        h.controller.monitoringFailureHandler = { failures.append($0) }
        h.failsModifierMonitors = true
        try await h.open()
        h.pointAtTop()
        try await h.releaseTrigger()
        #expect(h.commits == [SwapHarness.command(0)] && failures.allSatisfy { $0 == nil })
        h.expectNothingLeft()
    }

    // MARK: Without a second preset

    @Test(arguments: SwapTrigger.allCases, [0, 1])
    func withoutAnotherPresetTheExtraModifierRuleStays(kind: SwapTrigger, count: Int) async throws {
        let h = SwapHarness(kind, count: count); defer { h.controller.stop() }
        try await h.open()
        #expect(h.presenter.latest?.reservedFrame == nil)
        #expect(h.monitors(.flagsChanged) == (kind.isMouse ? 0 : 2))
        h.pointAtTop()
        try await h.pressSwap()
        if kind.isMouse {
            // Modifiers never mattered during a middle click, also not at its end.
            h.click(.up, held: kind.chord.union(kind.swap))
            #expect(h.commits.count == 1)
        } else {
            #expect(h.presenter.acknowledgments == [.cancel])
            try await h.releaseSwap()
            try await h.releaseTrigger()
            #expect(h.commits.isEmpty)
        }
        #expect(h.presenter.swaps.isEmpty && h.changes.isEmpty)
        h.expectNothingLeft()
    }

    // MARK: What the slots show

    /// Availability is checked after the wheel is on screen, for each preset that it shows.
    @Test func commandsThatCannotRunDimAfterTheWheelIsVisible() async throws {
        let harness = SwapHarness(.chord)
        let save = LayoutWheelCommand.app(.action(.saveSetup)), menu = LayoutWheelCommand.app(.action(.desktopsMenu))
        harness.controller.configuration.layoutWheel.innerSlots[2] = save
        harness.presets[1].contents.outerSlots[3] = menu
        harness.presets[1].contents.innerSlots[4] = .app(.action(.windowSwitcher))
        var asked: [LayoutWheelCommand] = []
        harness.controller.previewHandler = { command, _ in
            asked.append(command)
            #expect(harness.presenter.isShown)
            return [save, menu].contains(command) ? .unavailable(reason: "Not now.") : .ready(placements: [])
        }
        try await harness.open()
        for _ in 0..<50 where asked.isEmpty { await Task.yield() }
        #expect(asked == [save] && harness.presenter.latest?.unavailableCommands == [save])
        try await harness.swap()
        for _ in 0..<50 where asked.count < 3 { await Task.yield() }
        #expect(harness.presenter.latest?.unavailableCommands == [save, menu])
        try await harness.releaseTrigger()
    }

    /// The names are read before the wheel is drawn, also those of a preset that it can swap to.
    @Test(arguments: [SwapTrigger.chord, .middle]) func slotsShowTheUsersOwnNames(_ kind: SwapTrigger) async throws {
        let harness = SwapHarness(kind)
        let id = UUID()
        harness.controller.configuration.layoutWheel.innerSlots[1] = .app(.savedLayout(file: "a.json"))
        harness.presets[1].contents.outerSlots[2] = .app(.workspace(id))
        harness.controller.commandName = { command in
            switch command {
            case .savedLayout: "Writing"
            case .workspace(id): "Mail"
            default: "Wrong"
            }
        }
        try await harness.open()
        let opened = try #require(harness.presenter.latest)
        #expect(LayoutWheelLiquidScene.content(opened).rings[0].slots[1].label == "Writing")
        try await harness.swap()
        let swapped = try #require(harness.presenter.latest)
        #expect(LayoutWheelLiquidScene.content(swapped).rings[1].slots[2].label == "Mail")
        try await harness.releaseTrigger()
    }

    /// The mode that is on has a dot in both renderers' input. Nothing else has one.
    @Test func theCurrentModeIsMarked() throws {
        let wheel = LayoutWheelPreset.builtIns[1].contents
        for (mode, ring, slot) in [(LayoutMode.tabbed, 1, 0), (.manual, 1, 4), (.bento, 0, 7), (.linked, 1, 4)] {
            let content = LayoutWheelLiquidDefaults.content(configuration: wheel, currentMode: mode)
            #expect(content.rings[ring].slots.map(\.isCurrent) == (0..<8).map { $0 == slot }, "\(mode)")
            #expect(content.rings[1 - ring].slots.allSatisfy { !$0.isCurrent })
        }
        #expect(LayoutWheelLiquidDefaults.content(configuration: wheel).rings[1].slots.allSatisfy { !$0.isCurrent })
    }

}
