// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor
struct WorkspacePanelsTests {
    private let controlFrame = OffscreenTestWindows.frame(NSRect(x: -55, y: 3, width: 44, height: 44))
    private let drawerFrame = OffscreenTestWindows.frame(NSRect(x: -300, y: 60, width: 300, height: 240))
    private let content = AnyView(Text("Window"))

    @Test func switcherFollowsThePointerByDefault() {
        let left = DisplayID(rawValue: "left")
        let right = DisplayID(rawValue: "right")
        let primary = NSRect(x: 0, y: 0, width: 1210, height: 834)
        let secondary = NSRect(x: -1800, y: -300, width: 1800, height: 1300)
        let work = secondary.insetBy(dx: 40, dy: 30)
        let screens = [(right, primary, primary), (left, secondary, work)]
        let pointer = NSPoint(x: 16, y: 72)
        #expect(WorkspacePanels.preferredArea(focused: left, pointer: pointer, screens: screens) == primary)
        #expect(WorkspacePanels.preferredArea(focused: right, pointer: .init(x: -44, y: 100), screens: screens) == work)
        #expect(WorkspacePanels.preferredArea(focused: nil, pointer: pointer, screens: screens) == primary)
        #expect(WorkspacePanels.preferredArea(focused: left, pointer: pointer, screens: [screens[0]]) == primary)
        #expect(WorkspacePanels.preferredArea(focused: right, pointer: pointer, screens: []) == nil)
        #expect(WorkspacePanels.preferredArea(focused: left, pointer: pointer, screens: screens,
                                             preference: .activeWindow) == work)
        #expect(WorkspacePanels.preferredArea(focused: nil, pointer: pointer, screens: screens,
                                             preference: .activeWindow) == primary)
        #expect(WorkspacePanels.preferredArea(focused: left, pointer: .init(x: -44, y: 100),
                                             screens: screens, preference: .main) == primary)
        #expect(WorkspacePanels.preferredArea(focused: left, pointer: .init(x: -9000, y: 1), screens: screens) == work)
    }

    @Test(arguments: [false, true])
    func secondTabShowsThePickerImmediatelyAndCommitsOneWindow(reverse: Bool) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let f = try SavedLayoutActionFixture(system: system)
        defer { f.close() }
        let first = system.windows[0]
        for sequence in 2...4 {
            var next = first
            next.id = .init(rawValue: "42:1:\(sequence)")
            system.windows.append(next)
            system.desktopObservation?.windowMembership[next.id] = [.init(rawValue: 2)]
        }
        system.focusedID = first.id
        let fixture = Fixture()
        let runtime = WorkspaceRuntime(model: f.model, panels: fixture.makePanels(), secureInputEnabled: { false })
        defer { runtime.stop() }
        runtime.visitInputIsQuiet = { _ in true }
        var installed: CommandTabTap?
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { installed = $0; return true },
                               uptime: { 1_100_000_000 })
        }
        runtime.chooseShortcut(.command)
        let tap = try #require(installed)
        let reads = system.completeSweepCount
        func step(_ flags: CGEventFlags) async {
            #expect(tap.consume(.keyDown, flags: flags, keyCode: 48))
            #expect(tap.consume(.keyUp, flags: flags, keyCode: 48))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        await step(.maskCommand)
        #expect(fixture.presented.isEmpty)
        await step(.maskCommand)
        #expect(fixture.presented.count == 1)
        if reverse { await step([.maskCommand, .maskShift]) }
        #expect(system.completeSweepCount == reads + 1 && system.raiseRequests.isEmpty)
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0, timestamp: 1_000_000_000))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(system.raiseRequests.map(\.0) == [system.windows[reverse ? 1 : 2].id])
        await system.advance(by: .milliseconds(250))
        #expect(fixture.presented.count == 1 && fixture.presented.first?.contentView == nil)
    }

    @MainActor private final class OptionInput: WindowSwitcherInput {
        var receive: (@MainActor (UInt32, Bool, TimeInterval) -> Void)?
        var tick: (@MainActor () -> Void)?
        var modifiers: NSEvent.ModifierFlags = [.option]
        var lastInput: TimeInterval?
        var timeSinceModifierChange: TimeInterval = 0
        func inputIsQuiet(since: TimeInterval) -> Bool { lastInput.map { $0 < since } ?? true }
        var now: TimeInterval = 0
        var readUptime: (() -> TimeInterval)?
        var uptime: TimeInterval { readUptime?() ?? now }
        let repeatDelay = 0.5
        let repeatInterval = 0.1
        var nextID: UInt32 = 0
        func install(_ receive: @escaping @MainActor (UInt32, Bool, TimeInterval) -> Void) -> Bool {
            self.receive = receive
            return true
        }
        func reserve(key: UInt32, modifiers: UInt32, options: UInt32) -> UInt32? {
            nextID += 1
            return nextID
        }
        func unregister(_ id: UInt32) {}
        func removeAll() { receive = nil }
        func pollModifiers(_ poll: @escaping @MainActor () -> Void) -> () -> Void {
            tick = poll
            return { [weak self] in self?.tick = nil }
        }
        func tab() {
            // The first two reservations are forward and reverse Tab.
            receive?(1, true, now)
            receive?(1, false, now)
            now += 0.04
        }
    }

    /// Exercise both shortcut adapters without physical keyboard input or
    /// wall-clock sleeps in the visit policy.
    @MainActor private final class Visit {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let home = NativeSpaceID(rawValue: 8), away = NativeSpaceID(rawValue: 9)
        let model: BetterTileModel
        let target: WindowSnapshot
        let local: WindowSnapshot
        let halo = RecordingHaloPresenter()
        let fixture = Fixture()
        let input = OptionInput()
        var secure = false
        var quiet = true
        var tap: CommandTabTap?
        var runtime: WorkspaceRuntime!
        var display: DisplayID { target.displayID }

        init() {
            target = system.windows[0]
            var local = target
            local.id = WindowID(rawValue: "here")
            local.processIdentifier = 87
            local.bundleIdentifier = "example.local"
            self.local = local
            let display = target.displayID
            system.windows = [local, target]
            system.focusedID = local.id
            system.desktopObservation = .init(currentSpaceByDisplay: [display: home],
                knownSpacesByDisplay: [display: [home, away]], windowMembership: [target.id: [away], local.id: [home]])
            system.desktopObservation?.desktopOrder[display] = [home, away]
            system.windowNumberMap = [target.id: 91, local.id: 92]
            model = makeModel(system: system)
            model.configuration.defaultLayoutMode = .manual
            model.configuration.focusHalo = .afterActions
            model.focusHaloPresenterFactory = { [halo] in halo }
            runtime = WorkspaceRuntime(model: model, panels: fixture.makePanels(),
                                       secureInputEnabled: { [weak self] in self?.secure ?? true })
            runtime.visitInputIsQuiet = { [weak self] _ in self?.quiet ?? false }
            runtime.makeCommandShortcut = { [weak self] notify in
                CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { self?.tap = $0; return true },
                                   uptime: { 1_100_000_000 })
            }
            runtime.makeOptionShortcut = { [input] notify in WindowSwitcherShortcut(input: input, onEvent: notify) }
        }

        func close() {
            runtime.stop()
            model.shutdown()
        }

        func pressAndRelease(command: Bool, valid: Bool = true, alreadyUp: Bool = false) async throws {
            if command {
                let tap = try #require(tap)
                #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
                #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: 48))
                #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0, timestamp: valid ? 1_000_000_000 : 0))
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
            } else {
                try #require(input.receive != nil)
                input.now = valid ? 1 : 0
                input.modifiers = alreadyUp ? [] : .option
                input.tab()
                input.modifiers = []
                if alreadyUp { input.now = 1.35 }
                input.tick?()
            }
        }

        func select(command: Bool = false) async throws {
            runtime.chooseShortcut(command ? .command : .option)
            try await pressAndRelease(command: command)
            try #require(system.applicationActivations == [target.processIdentifier])
            #expect(fixture.presented.isEmpty && halo.shown.isEmpty)
            let clock = try #require(system.manualClock)
            let first = clock.now + .milliseconds(50)
            try #require(await waitFor { clock.hasSleeper(until: first) })
        }

        func arrive(focused: Bool = true) async throws {
            system.desktopObservation?.currentSpaceByDisplay[display] = away
            system.frontmostOverride = target.processIdentifier
            if focused { system.focusedID = target.id }
            model.beginActiveSpaceStabilization()
            await system.advance(by: .milliseconds(76))
            try #require(!model.isStabilizingSpace)
        }

        func notify(_ kind: WindowSystemEvent.Kind) {
            system.eventHandler?(.init(kind: kind, windowID: target.id, processIdentifier: target.processIdentifier))
        }

        /// Let Space stabilization, Tabbed placements and the Tabbed focus
        /// refresh finish on the manual clock.
        func settleTabbed() async throws {
            await system.advance(by: .milliseconds(350))
            try #require(await system.waitFor {
                !model.isStabilizingSpace && !model.hasPendingTabbedPlacement && model.windowEventTask == nil
            })
            await system.join(model.tabbedFocusTask)
        }

        private var haloTakeover: (raises: Int, revision: UInt64)?
        private var tabRevision: UInt64? {
            model.desktopBarSessions(on: display).first { $0.nativeSpaceID == away }?.revision
        }

        func typeDuringHaloLookup() {
            // This fixture has no tab strip. The halo looks up the window
            // number after reading the selected window's snapshot.
            system.onWindowNumbers = { [weak self] in
                guard let self, !model.hasPendingTabbedPlacement, system.focusedID == target.id,
                      model.activeTabbedState?.selectedWindowIDs.contains(target.id) == true,
                      system.windowSnapshotRequests.last == [target.id], let revision = tabRevision else { return }
                system.onWindowNumbers = nil
                haloTakeover = (system.raiseRequests.count, revision)
                quiet = false
            }
        }

        func checkHaloTakeover() throws {
            let takeover = try #require(haloTakeover)
            #expect(system.raiseRequests.count == takeover.raises)
            #expect(tabRevision == takeover.revision)
            #expect(model.activeTabbedState?.selectedWindowIDs.contains(target.id) == true)
        }

        /// Make the away desktop current. One Tabbed pane there shows a
        /// focused sibling of the same application over the hidden `target`.
        func showHiddenTargetOnCurrentDesktop() async throws -> WindowSnapshot {
            var shown = target
            shown.id = .init(rawValue: "shown")
            system.windowNumberMap[shown.id] = 93
            system.desktopObservation?.windowMembership[shown.id] = [away]
            system.windows = [shown, target]
            system.focusedID = shown.id
            system.desktopObservation?.currentSpaceByDisplay[display] = away
            model.beginActiveSpaceStabilization()
            try await settleTabbed()
            model.setActiveMode(.tabbed)
            try await settleTabbed()
            try #require(model.activeTabbedState?.hiddenWindowIDs == [target.id])
            return shown
        }
    }

    @Test(arguments: [0.03, 0.35])
    func liftingOptionTypingAndPressingOptionAgainDoesNotCommit(_ delay: TimeInterval) throws {
        let f = Visit()
        defer { f.close() }
        f.runtime.visitInputIsQuiet = { [input = f.input] in input.inputIsQuiet(since: $0) }
        f.runtime.chooseShortcut(.option)
        let receive = try #require(f.input.receive)
        f.input.now = 1
        receive(1, true, 1)
        receive(1, false, 1)
        // The first and next poll both see Option held. In between, the
        // user released it, typed a key and pressed Option again.
        f.input.now += delay
        f.input.lastInput = 1 + delay / 2
        f.input.timeSinceModifierChange = delay / 4
        f.input.tick?()
        f.input.now += 0.01
        f.input.timeSinceModifierChange += 0.01
        f.input.tick?()
        f.input.modifiers = []
        f.input.now += 0.01
        f.input.tick?()
        #expect(f.system.applicationActivations.isEmpty && f.system.raiseRequests.isEmpty)
        #expect(f.halo.shown.isEmpty && f.system.frameWriteCounts.isEmpty)
    }

    @Test func typingDuringAStalledOptionReleaseCancelsThePick() throws {
        let v = Visit()
        defer { v.close() }
        let input = v.input
        var checked: TimeInterval?
        v.runtime.visitInputIsQuiet = { since in
            checked = since
            return input.inputIsQuiet(since: since)
        }
        v.runtime.chooseShortcut(.option)
        let receive = try #require(input.receive)
        input.now = 10
        receive(1, true, 10)
        receive(1, false, 10)
        input.modifiers = []
        input.now = 10.020
        // Uptime trails Carbon by 9 s. While the uptime read stalls for
        // 80 ms, the user types 10 ms after lifting Option.
        input.readUptime = { [unowned input] in
            input.now = 10.100
            input.lastInput = 1.030
            return 1.100
        }
        let tick = try #require(input.tick)
        tick()
        let boundary = try #require(checked)
        #expect(boundary <= 1.030)
        #expect(v.system.focusRequests.isEmpty && v.system.raiseRequests.isEmpty)
        #expect(v.system.applicationActivations.isEmpty && v.model.pendingWorkspaceVisit == nil)
        #expect(v.fixture.presented.isEmpty && v.halo.shown.isEmpty)
    }

    @Test(arguments: [false, true])
    func typingAfterModifierLiftCancelsAPickEvenWhenDeliveryIsLate(command: Bool) async throws {
        let f = Visit()
        defer { f.close() }
        var checked: [TimeInterval] = []
        // The release occurred at 1 s and the user typed 10 ms later.
        f.runtime.visitInputIsQuiet = { since in checked.append(since); return since > 1.01 }
        f.runtime.chooseShortcut(command ? .command : .option)
        try await f.pressAndRelease(command: command, alreadyUp: true)
        #expect(!checked.isEmpty && checked.allSatisfy { $0 <= 1.01 })
        #expect(f.system.applicationActivations.isEmpty && f.system.raiseRequests.isEmpty)
        #expect(f.fixture.presented.isEmpty && f.halo.shown.isEmpty)
    }

    @Test(arguments: [true, false])
    func aRemoteQuickTapObservesSettlementBeforeTheNextPoll(command: Bool) async throws {
        let v = Visit()
        defer { v.close() }
        try await v.select(command: command)
        await v.system.advance(by: .milliseconds(26))
        try await v.arrive()
        // The next automatic check would be at 150 ms. Hold time at 102 ms.
        #expect(await waitFor { v.halo.shown.map(\.windowID) == [v.target.id] })
        v.notify(.focused)
        await v.system.advance(by: .seconds(1))
        #expect(v.halo.shown.map(\.windowID) == [v.target.id])
        #expect(v.system.applicationActivations == [v.target.processIdentifier])
        #expect(v.system.raiseRequests.isEmpty && v.fixture.presented.isEmpty)
    }

    /// The local picker route selects a hidden tab on the current desktop.
    /// That pick owns focus only until input or a newer picker takes over.
    /// After the takeover, the placement, the Tabbed focus correction and
    /// the halo must not act for the old pick.
    @Test(arguments: [false, true],
          ["selected", "unverified", "unverified without halo", "stolen after raise", "stolen before confirmation",
           "late confirmation", "input before late confirmation", "new binding", "expired",
           "input after raise", "input on raise", "stop on raise", "secure field on raise",
           "input while settling", "new picker while settling", "input during halo lookup"])
    func localTabPickOwnsFocusUntilItSettles(command: Bool, scenario: String) async throws {
        let v = Visit()
        defer { v.close() }
        let system = v.system
        let target = v.target.id
        v.model.tabbedClock = system.clock
        let shown = try await v.showHiddenTargetOnCurrentDesktop()
        func targetRaises() -> Int { system.raiseRequests.filter { $0.0 == target }.count }

        system.raiseRequests = []
        let halos = v.halo.shown.count
        let settling = scenario.hasSuffix("while settling")
        // Without keyboard focus on the target, the placement keeps sampling
        // focus on the manual clock. That is the settlement window.
        let delayed = scenario.hasSuffix("late confirmation")
        let unverified = scenario.hasPrefix("unverified") || scenario == "stolen before confirmation" || delayed
        if unverified || settling { system.acceptsFocusRequests = false }
        if scenario == "unverified without halo" { v.model.configuration.focusHalo = .off }
        let warning = "Couldn’t confirm keyboard focus. Select the window before typing."
        var raised = false
        var takenAt: Int?
        system.onRaise = {
            guard !raised, system.raiseRequests.last?.0 == target else { return }
            raised = true
            // The selection raises its tab before the placement. No halo yet.
            #expect(v.halo.shown.count == halos)
            switch scenario {
            case "input on raise": v.quiet = false
            case "stop on raise": v.runtime.stop()
            case "secure field on raise": v.secure = true
            default: return
            }
            takenAt = 1
        }
        defer { system.onRaise = nil }

        if scenario == "input during halo lookup" { v.typeDuringHaloLookup() }
        v.runtime.chooseShortcut(command ? .command : .option)
        try await v.pressAndRelease(command: command)
        try #require(await system.waitFor(timeout: .seconds(3)) { raised })
        if settling {
            // The early raise and the placement's raise have run. The
            // placement now waits for focus that has not arrived.
            try #require(await system.waitFor { v.model.hasPendingTabbedPlacement && targetRaises() == 2 })
            takenAt = targetRaises()
            if scenario == "input while settling" {
                // The user types and clicks the shown tab, which keeps focus.
                v.quiet = false
                system.eventHandler?(.init(kind: .focused, windowID: shown.id,
                                           processIdentifier: shown.processIdentifier))
            } else {
                // A newer picker opens. The application then activates late
                // and gives the old choice keyboard focus.
                v.runtime.beginPicker(held: true)
                system.acceptsFocusRequests = true
                system.focusedID = target
                v.notify(.focused)
            }
        }
        try await v.settleTabbed()
        if delayed {
            try #require(await system.waitFor(timeout: .milliseconds(150)) { v.model.statusMessage == warning })
            let count = targetRaises()
            if scenario == "input before late confirmation" { v.quiet = false }
            system.focusedID = target
            v.notify(.focused)
            try await v.settleTabbed()
            #expect(targetRaises() == count)
        }
        if scenario.hasPrefix("stolen") || ["input after raise", "new binding", "expired"].contains(scenario) {
            // Activating the app can put its main window over the chosen
            // tab. A new click on that same window takes priority instead.
            try #require(await system.waitFor(timeout: .milliseconds(150)) {
                unverified ? v.model.statusMessage == warning : v.halo.shown.count > halos
            })
            try #require(v.model.activeTabbedState?.selectedWindowIDs.contains(target) == true)
            try #require(system.focusedID == (unverified ? shown.id : target))
            let prior = targetRaises()
            system.acceptsFocusRequests = true
            system.focusedID = shown.id
            takenAt = prior
            if scenario == "input after raise" { v.quiet = false }
            if scenario == "new binding" {
                system.pickerBindingRevision += 1
                system.pickerReboundAt[target] = system.pickerBindingRevision
            }
            if scenario == "expired" { await system.advance(by: .seconds(2)) }
            system.eventHandler?(.init(kind: .focused, windowID: shown.id, processIdentifier: shown.processIdentifier))
            try await v.settleTabbed()
            if scenario.hasPrefix("stolen") {
                #expect(targetRaises() == prior + 1)
                #expect(v.model.statusMessage != warning)
            }
        }
        // Pass the Tabbed focus-correction window and any late halo task.
        await system.advance(by: .seconds(2))
        try await v.settleTabbed()

        let late = v.halo.shown.dropFirst(halos).map(\.windowID)
        #expect(system.applicationActivations.isEmpty)
        switch scenario {
        case "selected", "stolen after raise", "stolen before confirmation":
            #expect(v.model.activeTabbedState?.selectedWindowIDs.contains(target) == true)
            #expect(system.focusedID == target)
            #expect(system.frontmostProcessIdentifier == v.target.processIdentifier)
            #expect(late == [target])
        case "input during halo lookup":
            try v.checkHaloTakeover()
            #expect(late.isEmpty)
        case "late confirmation":
            #expect(v.model.statusMessage != warning)
            #expect(late == [target])
        case "input before late confirmation":
            #expect(late.isEmpty)
        case "input after raise", "new binding", "expired":
            #expect(targetRaises() == takenAt)
            #expect(system.focusedID == shown.id)
            #expect(late == [target])
        case "unverified", "unverified without halo":
            #expect(v.model.statusMessage == warning)
            #expect(v.model.activeTabbedState?.selectedWindowIDs.contains(target) == true)
            #expect(system.focusedID == shown.id)
            #expect(late.isEmpty, "A halo needs verified keyboard focus")
        default:
            let taken = try #require(takenAt)
            #expect(targetRaises() == taken, "No placement raise or focus correction may follow the takeover")
            #expect(late.isEmpty, "No halo may follow the takeover")
            #expect(v.model.statusMessage != warning)
        }
    }

    /// The warning is about one window. It ends when that window gets focus
    /// later, or when the user moves to a different window.
    @Test(arguments: ["target", "other window", "same window again"])
    func aFocusWarningEndsWithLaterFocus(_ later: String) async throws {
        let v = Visit()
        defer { v.close() }
        let warning = "Couldn’t confirm keyboard focus. Select the window before typing."
        var other = v.local
        other.id = .init(rawValue: "other")
        v.system.windows.append(other)
        v.system.desktopObservation?.windowMembership[other.id] = [v.away]
        v.system.windowNumberMap[other.id] = 94
        try await v.select()
        v.system.focusedWindowIsUnknown = true
        try await v.arrive()
        await v.system.advance(by: .milliseconds(380))
        await v.system.advance(by: .seconds(3))
        try #require(await waitFor { v.model.pendingWorkspaceVisit == nil })
        try #require(v.model.statusMessage == warning)
        #expect(v.model.lastActionFeedback?.kind == .warning)
        let raises = v.system.raiseRequests.count, halos = v.halo.shown.count
        if later != "same window again" { v.system.focusedWindowIsUnknown = false }
        let focused = later == "other window" ? other : v.target
        v.system.focusedID = focused.id
        v.system.frontmostOverride = focused.processIdentifier
        v.system.eventHandler?(.init(kind: .focused, windowID: focused.id, processIdentifier: focused.processIdentifier))
        #expect((v.model.statusMessage == warning) == (later == "same window again"))
        #expect(v.system.raiseRequests.count == raises && v.halo.shown.count == halos)
    }

    @Test(arguments: ["input", "secure", "rebound", "new picker", "stopped", "shutdown"])
    func interruptedRemotePicksIgnoreLateEvents(_ reason: String) async throws {
        let v = Visit()
        defer { v.close() }
        try await v.select()
        let system = v.system
        switch reason {
        case "input": v.quiet = false
        case "secure": v.secure = true
        case "rebound": system.pickerReboundAt[v.target.id] = 1
        case "new picker": v.runtime.beginPicker(held: true)
        case "stopped": v.runtime.stop()
        default: v.model.shutdown()
        }
        if reason != "shutdown" { try await v.arrive(focused: false) }
        v.notify(.focused)
        await system.advance(by: .seconds(3))
        #expect(v.halo.shown.isEmpty && system.raiseRequests.isEmpty)
        #expect(system.applicationActivations == [v.target.processIdentifier])
        // The desktop arrived without the chosen window. New input stays silent.
        if reason != "shutdown" {
            let reported = v.model.statusMessage?.hasPrefix("Couldn’t reach that window") == true
            #expect(reported == (reason == "rebound"))
        }
    }

    @Test func aReleasedOptionTapNeverShowsTheOverduePanel() async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let first = system.windows[0]
        system.focusedID = first.id
        var next = first
        next.id = .init(rawValue: "picked")
        system.windows.append(next)
        let model = makeOffscreenModel(system: system)
        defer { model.shutdown() }
        let fixture = Fixture()
        let runtime = WorkspaceRuntime(model: model, panels: fixture.makePanels(), secureInputEnabled: { false })
        defer { runtime.stop() }
        runtime.visitInputIsQuiet = { _ in true }
        let input = OptionInput()
        input.now = 1
        runtime.makeOptionShortcut = { notify in WindowSwitcherShortcut(input: input, onEvent: notify) }
        runtime.chooseShortcut(.option)
        try #require(input.receive != nil)
        let access = WindowPreviewAccess(preflight: { true })
        access.enable()
        var pictures: WindowThumbnails?
        runtime.makeThumbnails = { _, _, _ in
            pictures = WindowThumbnails(access: access, targets: [:], verify: { _, _ in true })
            return pictures
        }
        input.modifiers = []
        input.tab()
        #expect(pictures?.closed == false)
        // A slow inventory can put the reveal ahead of the next modifier poll.
        await system.advance(by: .milliseconds(100))
        #expect(fixture.presented.isEmpty)
        input.tick?()
        #expect(system.raiseRequests.map(\.0) == [next.id])
        #expect(fixture.presented.isEmpty && pictures?.closed == true)
    }

    enum PickerPath: CaseIterable { case held, menu, escape }

    @Test(arguments: [true, false], PickerPath.allCases)
    func tabAfterTypingCyclesTheSearchResultsAndLeavesThePickerOpen(command: Bool, path: PickerPath) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        system.windows[0].title = "Inbox"
        let first = system.windows[0]
        system.focusedID = first.id
        for title in ["Notes", "Draft", "Design"] {
            var next = first
            next.id = .init(rawValue: title)
            next.title = title
            system.windows.append(next)
        }
        let model = makeOffscreenModel(system: system)
        defer { model.shutdown() }
        let fixture = Fixture()
        let panels = fixture.makePanels()
        let runtime = WorkspaceRuntime(model: model, panels: panels, secureInputEnabled: { false })
        defer { runtime.stop() }
        var installed: CommandTabTap?
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { installed = $0; return true })
        }
        let option = OptionInput()
        runtime.makeOptionShortcut = { notify in WindowSwitcherShortcut(input: option, onEvent: notify) }
        runtime.chooseShortcut(command ? .command : .option)
        let tap = installed
        try #require(command ? tap != nil : option.receive != nil)
        func drainTap() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        func tab() async {
            if let tap {
                #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
                #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: 48))
            } else { option.tab() }
            await drainTap()
        }
        let reads = system.completeSweepCount
        if path == .menu { runtime.beginPicker() }
        else {
            await tab()
            await tab()
        }
        let panel = try #require(fixture.presented.last)
        let content = try #require(panel.contentView)
        try await waitForSettingsUI("the browsing responder", in: content) {
            panel.firstResponder is WindowSwitcherSearchHost
        }
        let host = try #require(panel.firstResponder as? WindowSwitcherSearchHost)
        let session = host.session

        // Let the tap hand the letter off before the panel receives it.
        if let tap, path != .menu {
            #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: 2))
            #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: 2))
            await drainTap()
        }
        let flags: NSEvent.ModifierFlags = path == .menu ? [] : command ? .command : .option
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "d",
            charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2))
        try withNativeEventLoop {
            if path == .menu { #expect(host.beginTyping(key)) }
            else if command { #expect(panel.performKeyEquivalent(with: key)) }
            else { panel.sendEvent(key) }
        }
        try #require(session.query == "d")
        try #require(session.selectedID == WindowID(rawValue: "Draft"))

        // Carbon can consume Tab without sending keyDown to the panel.
        var actions = 0
        if !command { panels.afterOptionRelease(flags: .option) { actions += 1 } }
        await tab()
        // Pass both the reveal deadline and the unclaimed shortcut timeout.
        await system.advance(by: .milliseconds(300))
        #expect(system.completeSweepCount == reads + 1)
        #expect(fixture.presented.count == 1)
        let current = fixture.presented.last?.initialFirstResponder as? WindowSwitcherSearchHost
        #expect(current?.session.query == "d")
        #expect(current?.session.selectedID == WindowID(rawValue: "Design"))

        if path == .escape {
            if let tap {
                #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: 53))
                #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: 53))
            } else {
                option.receive?(option.nextID - 1, true, option.now)
            }
            await drainTap()
            #expect(session.isFinished && panel.contentView == nil)
            #expect(system.raiseRequests.isEmpty && actions == 0)
            return
        }
        if let tap { #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0)) }
        else {
            option.modifiers = []
            option.tick?()
            let up = try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [],
                timestamp: 2, windowNumber: panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58))
            panel.sendEvent(up)
            #expect(actions == 0)
        }
        await drainTap()
        #expect(system.raiseRequests.isEmpty)
        #expect(panel.contentView === content)
        #expect(!session.isFinished)
        #expect(session.query == "d" && host.field.stringValue == "d")
        #expect(session.selectedID == WindowID(rawValue: "Design"))
    }

    @Test func switcherKeepsItsHostAndCancelsOnceOnFocusLoss() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var cancellations = 0
        panels.showSwitcher(content: content) { Issue.record("Replaced cancellation") }
        let panel = try #require(fixture.presented.last)
        let host = try #require(panel.contentView)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.frame.midX == fixture.area.midX && panel.frame.midY == fixture.area.midY)
        panels.showSwitcher(content: AnyView(Text("New window"))) { cancellations += 1 }
        #expect(fixture.presented.last === panel)
        #expect(panel.contentView === host)
        #expect(fixture.mouseDown == nil)
        let loss = Notification(name: NSWindow.didResignKeyNotification, object: panel)
        panel.delegate?.windowDidResignKey?(loss)
        panel.delegate?.windowDidResignKey?(loss)
        #expect(cancellations == 1)
        #expect(panel.contentView == nil)
    }

    @Test func browsingAcrossTheSaveDeadlineDefersTheCheckpointUntilDismissal() async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let f = try SavedLayoutActionFixture(system: system)
        defer { f.close() }
        let fixture = Fixture()
        let url = f.root.appendingPathComponent("Workspaces.json")
        let runtime = WorkspaceRuntime(model: f.model, store: WorkspaceStore(url: url), panels: fixture.makePanels(), secureInputEnabled: { false })
        defer { runtime.stop() }
        let settings = try #require(runtime.continuitySettings(on: f.other.id))
        settings.keep = true
        settings.follow = true
        try #require(runtime.saveContinuity(settings, name: "Writing", defaultFile: nil) == nil)
        system.windows[0].frame.size.width = 500
        f.model.workspaceGeometryChanged?(system.windows[0].id)
        runtime.beginPicker()
        let panel = try #require(fixture.presented.last)
        let reads = system.completeSweepCount
        await system.advance(by: .seconds(2))
        #expect(system.completeSweepCount == reads)
        #expect(WorkspaceStore(url: url).load().first?.checkpoint?.windows.first?.rect.width == 0.6)

        panel.delegate?.windowDidResignKey?(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        await system.advance(by: .seconds(1))
        #expect(system.completeSweepCount == reads + 1)
        #expect(WorkspaceStore(url: url).load().first?.checkpoint?.windows.first?.rect.width == 0.5)
        #expect(system.frameWriteCounts.isEmpty && system.raiseRequests.isEmpty)
    }

    @Test func findTransfersTheHeldShortcutToSearchOnlyOnce() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var searches = 0
        var cancelled = false
        panels.showSwitcher(content: content, onTakeover: { searches += 1 }) { cancelled = true }
        let panel = try #require(fixture.presented.last)
        let field = PickerSearchField(text: "", prompt: "Search windows")
        panel.contentView?.addSubview(field)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
            timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "f",
            charactersIgnoringModifiers: "φ", isARepeat: false, keyCode: 3))
        for _ in 0..<2 {
            #expect(panel.performKeyEquivalent(with: event))
            #expect(searches == 1 && !cancelled)
        }
        panel.cancelOperation(nil)
        #expect(cancelled)
    }

    @Test func globalShortcutClosesThePickerUnlessFindTakesOver() async throws {
        let fixture = Fixture()
        let system = makeManualWindowSystem()
        let model = makeOffscreenModel(system: system)
        defer { model.shutdown() }
        let runtime = WorkspaceRuntime(model: model, panels: fixture.makePanels(), secureInputEnabled: { false })
        defer { runtime.stop() }
        var installed: CommandTabTap?
        runtime.makeCommandShortcut = { notify in
            CommandTabShortcut(onEvent: notify, isTrusted: { true }, install: { installed = $0; return true })
        }
        runtime.chooseShortcut(.command)
        let tap = try #require(installed)
        #expect(tap.consume(.keyDown, flags: .maskCommand, keyCode: 48))
        #expect(tap.consume(.keyUp, flags: .maskCommand, keyCode: 48))
        try #require(await system.waitFor { !fixture.presented.isEmpty })
        let panel = try #require(fixture.presented.last)
        // A global shortcut can consume this event before AppKit sees it.
        #expect(!tap.consume(.keyDown, flags: .maskCommand, keyCode: 3))
        #expect(!tap.consume(.keyUp, flags: .maskCommand, keyCode: 3))
        #expect(!tap.consume(.flagsChanged, flags: [], keyCode: 0))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        await system.advance(by: .milliseconds(100))
        try #require(panel.contentView != nil)
        await system.advance(by: .milliseconds(400))
        #expect(panel.contentView == nil)
        #expect(system.raiseRequests.isEmpty)
    }

    @Test func mouseDownTakesOverTheHeldShortcutBeforeAnyRowCanCommit() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        defer { panels.hideAll() }
        var transfers = 0
        panels.showSwitcher(content: content, onTakeover: { transfers += 1 }) {}
        let panel = try #require(fixture.presented.last)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: .init(x: 100, y: 120), modifierFlags: .command,
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        for _ in 0..<2 {
            try panel.sendEvent(mouse(.leftMouseDown))
            #expect(transfers == 1)
            try panel.sendEvent(mouse(.leftMouseUp))
        }
    }

    @Test func switcherFailureAndExplicitCloseReleaseCallbacks() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        fixture.presentationSucceeds = false
        var cancellations = 0
        panels.showSwitcher(content: content) { cancellations += 1 }
        #expect(cancellations == 1)
        #expect(fixture.presented.last?.contentView == nil)

        fixture.presentationSucceeds = true
        weak var held: NSObject?
        do {
            let token = NSObject()
            held = token
            panels.showSwitcher(content: content) { _ = token; cancellations += 1 }
        }
        #expect(held != nil)
        let panel = try #require(fixture.presented.last)
        panels.hideSwitcher()
        panels.hideSwitcher()
        panel.cancelOperation(nil)
        #expect(held == nil)
        #expect(cancellations == 1)
    }

    @Test func previewAndControlTakeFirstClickWithoutRequestingFocusOrMonitoring() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        panels.showControl(frame: controlFrame, content: content)
        let control = try #require(fixture.presented.last)
        panels.showDrawer(frame: drawerFrame, content: content)
        let drawer = try #require(fixture.presented.last)
        #expect(control !== drawer)
        #expect(!control.hasShadow && drawer.hasShadow)
        #expect(control.frame == controlFrame && drawer.frame == drawerFrame)
        #expect(fixture.installs == 0)
        for panel in [control, drawer] {
            #expect(panel.styleMask.contains(.nonactivatingPanel))
            #expect(!panel.canBecomeKey && !panel.canBecomeMain)
            #expect(panel.contentView?.acceptsFirstMouse(for: nil) == true)
        }
        panels.hideDrawer()
        #expect(drawer.contentView == nil && control.contentView != nil)
        panels.hideDock()
        #expect(control.contentView == nil)
    }

    @Test(arguments: [true, false])
    func previewOnlyBorrowsKeyboardFocusOnAnExplicitRequest(succeeds: Bool) throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var cancelled = 0
        #expect(!panels.requestDrawerKeyboard { cancelled += 1 })
        panels.showDrawer(frame: drawerFrame, content: content)
        let preview = try #require(fixture.presented.last)
        #expect(!preview.canBecomeKey && !panels.drawerHasKeyboard)
        fixture.presentationSucceeds = succeeds
        let focused = panels.requestDrawerKeyboard { cancelled += 1 }
        #expect(focused == succeeds && panels.drawerHasKeyboard == succeeds)
        #expect(preview.canBecomeKey == succeeds)
        preview.cancelOperation(nil)
        #expect(cancelled == (succeeds ? 1 : 0))
        panels.hideDrawer()
        #expect(!panels.drawerHasKeyboard)
    }

    @Test func outsideClickDismissesOnlyTheCurrentDrawerAndLeavesTheToggleAlone() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        var dismissals = 0
        panels.showControl(frame: controlFrame, content: content)
        panels.showDrawer(frame: drawerFrame, content: content) { Issue.record("Replaced callback") }
        let click = try #require(fixture.mouseDown)
        let moved = drawerFrame.offsetBy(dx: 450, dy: 0)
        panels.showDrawer(frame: moved, content: content) { dismissals += 1 }
        #expect(fixture.installs == 1)
        click(.zero, .leastNonzeroMagnitude)
        click(NSPoint(x: moved.midX, y: moved.midY), .greatestFiniteMagnitude)
        click(NSPoint(x: controlFrame.midX, y: controlFrame.midY), .greatestFiniteMagnitude)
        #expect(dismissals == 0)
        click(NSPoint(x: drawerFrame.midX, y: drawerFrame.midY), .greatestFiniteMagnitude)
        #expect(dismissals == 1 && fixture.removals == 1)
        #expect(fixture.presented.last?.contentView == nil)

        panels.showDrawer(frame: drawerFrame, content: content) { dismissals += 1 }
        click(.zero, .greatestFiniteMagnitude)
        panels.hideAll()
        panels.hideAll()
        #expect(dismissals == 1 && fixture.removals == 2)
        #expect(fixture.presented.allSatisfy { $0.contentView == nil })
    }

    @Test func revertingToPreviewAndTeardownReleaseTheDrawerObserverAndCallback() {
        let fixture = Fixture()
        weak var held: NSObject?
        do {
            let panels = fixture.makePanels()
            do {
                let token = NSObject()
                held = token
                panels.showDrawer(frame: drawerFrame, content: content) { _ = token }
            }
            #expect(held != nil)
            panels.showDrawer(frame: drawerFrame, content: content)
            #expect(held == nil && fixture.removals == 1)
            panels.showDrawer(frame: drawerFrame, content: content) { Issue.record("Owner teardown") }
        }
        #expect(fixture.removals == 2 && fixture.mouseDown == nil)
        #expect(fixture.presented.last?.contentView == nil)
    }

    @Test func windowMenuDismissalAndQuitDiscardPendingActions() async throws {
        let fixture = Fixture()
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model, panels: fixture.makePanels(), secureInputEnabled: { false })
        defer { runtime.stop() }
        f.system.windows[0].isMinimized = true
        f.system.windows[0].title = "Outline"
        let source = try #require(f.model.observeWorkspace())
        var menus = 0
        runtime.presentWindowMenu = { [weak runtime] menu, _ in
            menus += 1
            guard let index = menu.items.firstIndex(where: { $0.title.contains("Outline") }) else {
                Issue.record("The minimized window is missing")
                return
            }
            #expect(menu.items[index].title.contains("Restore"))
            if menus == 2 {
                runtime?.finishBeforeQuit()
                menu.performActionForItem(at: index)
            }
        }
        for _ in 0..<2 {
            runtime.showPanelMenu(.preview(app: f.system.windows[0].bundleIdentifier!), from: source)
        }
        await Task.yield()
        #expect(menus == 2 && fixture.presented.isEmpty)
        #expect(f.system.restoreRequests.isEmpty && f.system.raiseRequests.isEmpty)
    }

    /// Configure real, unordered AppKit panels. Never request focus or observe live input.
    @MainActor private final class Fixture {
        let area = OffscreenTestWindows.frame(NSRect(x: -800, y: 20, width: 800, height: 600))
        var presented: [NSPanel] = []
        var presentationSucceeds = true
        var mouseDown: (@MainActor (NSPoint, TimeInterval) -> Void)?
        var installs = 0
        var removals = 0

        func makePanels() -> WorkspacePanels {
            WorkspacePanels(present: { [self] panel in
                OffscreenTestWindows.check(panel)
                presented.append(panel)
                return presentationSucceeds
            }, switcherArea: { _ in self.area }, observeClicks: { [self] handler in
                installs += 1
                mouseDown = handler
                return { [self] in
                    removals += 1
                    mouseDown = nil
                }
            })
        }
    }
}

extension WorkspacePanelsTests {
}

extension WorkspacePanelsTests {
}

extension WorkspacePanelsTests {
    /// The held switch modifier must not turn Backspace into a word or line
    /// delete, or Up and Down into caret moves, once the search field edits.
    @Test(arguments: [false, true])
    func editingKeysIgnoreTheHeldShortcutModifierAfterTypingStarts(command: Bool) async throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        defer { panels.hideAll() }
        let rows = ["Inbox", "Draft", "Todo"].map {
            WindowSwitcherRow(id: .init(rawValue: $0), appName: "Mail", title: $0, workspaceLabel: "")
        }
        var transfers = 0
        var completions = 0
        let session = WindowSwitcherSession(rows: rows, focusedID: nil) { _ in completions += 1 }
        session.beginBrowsing()
        let view = WindowSwitcherView(session: session, style: .list)
        let modifier: NSEvent.ModifierFlags = command ? .command : .option
        panels.showSwitcher(content: AnyView(view), preferredSize: view.layout.size, heldModifier: modifier,
                            onTakeover: { transfers += 1 }, onCancel: { session.cancel() })
        let panel = try #require(fixture.presented.last)
        let host = try #require(panel.contentView)
        try await waitForSettingsUI("the unfocused window search field", in: host) {
            panel.firstResponder is WindowSwitcherSearchHost
        }
        let field = try #require(panelViews(host, PickerSearchField.self).first)
        func press(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union(modifier),
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            try withNativeEventLoop {
                if !panel.performKeyEquivalent(with: event) { panel.sendEvent(event) }
            }
        }
        let arrow: NSEvent.ModifierFlags = [.numericPad, .function]
        try press("d", code: 2)
        try press("r", code: 15)
        #expect(session.query == "dr" && field.currentEditor() != nil)
        try press("\u{7F}", code: 51)
        #expect(session.query == "d" && field.stringValue == "d")
        #expect(session.results.map(\.id) == [rows[1].id, rows[2].id])
        #expect(session.selectedID == rows[1].id)
        try press("\u{F701}", code: 125, flags: arrow)
        #expect(session.selectedID == rows[2].id)
        try press("\u{F700}", code: 126, flags: arrow)
        #expect(session.selectedID == rows[1].id)
        #expect(session.query == "d")
        #expect(transfers == 1 && completions == 0)
    }
}

extension WorkspacePanelsTests {
    @Test(arguments: [false, true])
    func drawerSearchAcceptsTheFirstKeyKeepsResultsAndReturnsFocusToBrowsing(grid: Bool) async throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        let search = DockDrawerSearch()
        defer { panels.hideAll(); search.reset() }
        let rows = ["Inbox", "Draft", "Design"].map {
            DockCompanionDrawer.Window(id: .init(rawValue: $0), appName: "Mail", title: $0)
        }
        var selected: WindowID?
        var view = DockCompanionDrawer(windows: rows, grid: grid, search: search) { selected = $0 }
        let toggle = {
            if search.showsField { search.collapse() }
            else if panels.beginDrawerSearch() { search.showsField = true }
        }
        view.toggleSearch = toggle
        view.prepareSearch()
        let surface = DockDrawerSurface(drawer: view, search: search, size: drawerFrame.size,
            appearance: .init(), finish: .clear) { panels.endDrawerSearch() }
        panels.showDrawer(frame: drawerFrame, content: AnyView(surface)) { panels.hideDrawer() }
        let panel = try #require(fixture.presented.last)
        let host = try #require(panel.contentView)
        #expect(panelViews(host, PickerSearchField.self).isEmpty)
        toggle()
        try await waitForSettingsUI("the detached field editor", in: host) {
            panelViews(host, PickerSearchField.self).first?.currentEditor() != nil
        }
        let field = try #require(panelViews(host, PickerSearchField.self).first)
        let fieldRect = field.convert(field.bounds, to: nil)
        #expect(fieldRect.minY >= drawerFrame.height && fieldRect.maxY <= panel.frame.height)
        func type(_ character: String, _ code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
            try withNativeEventLoop { panel.sendEvent(event) }
        }
        try type("d", 2)
        #expect(search.query == "d" && search.selection == rows[1].id)
        try type("\u{f701}", 125)
        try type("\r", 36)
        #expect(selected == rows[2].id)
        try type("\u{1b}", 53)
        try await waitForSettingsUI("the search to retract", in: host) {
            !search.showsField && panel.frame == drawerFrame && panelViews(host, PickerSearchField.self).isEmpty
        }
        #expect(search.query.isEmpty && search.selection == nil)
        #expect(panel.contentView != nil)
    }

    @Test func aPanelKeepsClicksOnItsClearGlass() {
        final class Panel: WorkspacePanel {
            static var choices: [Bool] = []
            override var ignoresMouseEvents: Bool {
                get { super.ignoresMouseEvents }
                set { Self.choices.append(newValue); super.ignoresMouseEvents = newValue }
            }
        }
        Panel.choices = []
        let panel = Panel(keyboard: true)
        defer { panel.close() }
        #expect(Panel.choices == [false], "macOS sends clicks on clear pixels to the window below until this is set")
    }

}

extension WorkspacePanelsTests {
    struct ControlSeam: Sendable, CustomStringConvertible {
        let name: String
        let visible: NSRect
        let content: NSRect
        var description: String { name }
    }

    /// Each seam cuts the 44-point control at a display edge. Screen
    /// coordinates stay offscreen; AppKit's origin is at the bottom left.
    /// The offset matches `OffscreenTestWindows.frame`, which is main-actor
    /// isolated and can't build test arguments.
    nonisolated static let seams: [ControlSeam] = {
        let full = NSRect(x: -55, y: 3, width: 44, height: 44).offsetBy(dx: 1_000_000, dy: 0)
        let below = full.offsetBy(dx: 0, dy: -30)
        let above = full.offsetBy(dx: 0, dy: 30)
        let left = full.offsetBy(dx: -30, dy: 0)
        let right = full.offsetBy(dx: 30, dy: 0)
        return [
            ControlSeam(name: "bottom", visible: NSRect(x: below.minX, y: full.minY, width: 44, height: 14), content: below),
            ControlSeam(name: "top", visible: NSRect(x: above.minX, y: above.minY, width: 44, height: 14), content: above),
            ControlSeam(name: "left", visible: NSRect(x: full.minX, y: left.minY, width: 14, height: 44), content: left),
            ControlSeam(name: "right", visible: NSRect(x: right.minX, y: right.minY, width: 14, height: 44), content: right),
            ControlSeam(name: "corner", visible: NSRect(x: full.minX, y: full.minY, width: 14, height: 14),
                 content: full.offsetBy(dx: -30, dy: -30)),
        ]
    }()

}

extension WorkspacePanelsTests {
    @Test func clearCornersAndTheDetachedGapCloseTheDrawerWithoutCatchingTheClick() throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        defer { panels.hideAll() }
        let base = drawerFrame
        let outside = [
            NSPoint(x: base.minX + 1, y: base.minY + 1),
            NSPoint(x: base.maxX - 1, y: base.maxY - 1),
            NSPoint(x: base.midX, y: base.maxY + 5),
            NSPoint(x: base.minX + 1, y: base.maxY + 11),
            NSPoint(x: base.maxX - 1, y: base.maxY + 49)
        ]
        var calls = 0
        for (index, point) in outside.enumerated() {
            panels.showDrawer(frame: base, content: content) { calls += 1 }
            let panel = try #require(fixture.presented.last)
            #expect(panel.hasShadow)
            #expect(panels.beginDrawerSearch())
            let view = try #require(panel.contentView)
            #expect(view.hitTest(panel.convertPoint(fromScreen: point)) == nil)
            let picker = try #require(panel as? WorkspacePanel)
            picker.updatePointer(at: point)
            #expect(panel.ignoresMouseEvents)
            picker.updatePointer(at: .init(x: base.midX, y: base.maxY + 29))
            #expect(!panel.ignoresMouseEvents)
            fixture.mouseDown?(.init(x: base.midX, y: base.maxY + 29), 0)
            fixture.mouseDown?(.init(x: base.midX, y: base.midY), 0)
            #expect(calls == index)
            let click = fixture.mouseDown
            click?(point, 0)
            click?(point, 0)
            #expect(calls == index + 1)
            #expect(panel.contentView == nil)
        }
    }

}

extension WorkspacePanelsTests {
    @Test(arguments: [false, true])
    func findDoesNotInsertFAndCompositionSurvivesAReversal(command: Bool) async throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        defer { panels.hideAll() }
        let row = WindowSwitcherRow(id: .init(rawValue: "notes"), appName: "Notes", title: "Café", workspaceLabel: "")
        let session = WindowSwitcherSession(rows: [row], focusedID: nil) { _ in }
        session.beginBrowsing()
        let view = WindowSwitcherView(session: session)
        let held: NSEvent.ModifierFlags = command ? .command : .option
        var transfers = 0
        panels.showSwitcher(content: AnyView(view), preferredSize: view.layout.size, heldModifier: held,
                            onTakeover: { transfers += 1 }, onCancel: { session.cancel() })
        let panel = try #require(fixture.presented.last)
        let base = panel.frame
        let host = try #require(panel.contentView)
        try await waitForSettingsUI("the browsing responder", in: host) {
            panel.firstResponder is WindowSwitcherSearchHost
        }
        let search = try #require(panel.initialFirstResponder as? WindowSwitcherSearchHost)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, held],
            timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "f",
            charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        #expect(panel.performKeyEquivalent(with: event))
        #expect(session.query.isEmpty && search.presentation.isOpen && transfers == 1)
        search.collapse()
        #expect(!search.presentation.isOpen && panel.firstResponder === search)
        #expect(search.focusSearch())
        let editor = try #require(search.field.currentEditor() as? NSTextView)
        editor.setMarkedText("e", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        search.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: search.field))
        #expect(session.query.isEmpty)
        #expect(!search.control(search.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        editor.insertText("é", replacementRange: editor.markedRange())
        #expect(session.query == "é" && session.results == [row])
        #expect(search.presentation.isOpen && panel.frame.height == base.height + DetachedSearchGeometry.space)
        #expect(transfers == 1)
        search.collapse()
        try await waitForSettingsUI("return to browsing", in: host) { panel.frame == base }
        #expect(session.query.isEmpty && !session.isFinished && panel.firstResponder === search)
    }

}

extension WorkspacePanelsTests {
    @Test(arguments: [false, true])
    func onlyTheVisibleFoldedCapsuleTakesClicks(vertical: Bool) throws {
        let fixture = Fixture()
        let panels = fixture.makePanels()
        defer { panels.hideAll() }
        let full = OffscreenTestWindows.frame(NSRect(x: -350, y: 0, width: vertical ? 58 : 330,
                                                       height: vertical ? 330 : 58))
        let button = NSRect(x: full.minX + (vertical ? 8 : 0), y: full.minY + (vertical ? 0 : 8),
                            width: vertical ? 42 : 58, height: vertical ? 58 : 42)
        panels.showControl(frame: full, content: content)
        let panel = try #require(fixture.presented.last as? WorkspacePanel)
        #expect(panels.moveControl(frame: button, contentFrame: full, interactive: true))
        let clip = try #require(panel.contentView as? WorkspaceControlClipView)
        for x in [button.minX + 1, button.maxX - 1] {
            for y in [button.minY + 1, button.maxY - 1] {
                let corner = NSPoint(x: x, y: y)
                #expect(!panel.containsSurface(at: corner))
                #expect(clip.hitTest(panel.convertPoint(fromScreen: corner)) == nil)
                panel.updatePointer(at: corner)
                #expect(panel.ignoresMouseEvents)
            }
        }
        let center = NSPoint(x: button.midX, y: button.midY)
        panel.updatePointer(at: center)
        #expect(!panel.ignoresMouseEvents && panel.containsSurface(at: center))
        #expect(clip.hitTest(panel.convertPoint(fromScreen: center)) != nil)
        #expect(!panel.containsSurface(at: NSPoint(x: full.midX, y: full.midY)))
        panels.parkControl()
        panel.updatePointer(at: center)
        #expect(panel.ignoresMouseEvents && clip.hitTest(panel.convertPoint(fromScreen: center)) == nil)
    }
}

extension WorkspacePanelsTests {
}

extension WorkspacePanelsTests {

}

extension WorkspacePanelsTests {

}
