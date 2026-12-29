import AppKit
import BetterTileCore
import BetterTileTestSupport
@testable import BetterTileMacOS
import Foundation
import Testing
@testable import BetterTileApp

/// Three desktops on the main display. `current` is the one the user sees.
@MainActor final class ApplyHarness {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SavedLayoutApply-" + UUID().uuidString)
    let system: FakeAppWindowSystem
    let coordinator: WindowCoordinator
    var applier: SavedLayoutApplier!
    var sessions: [DisplayID: SavedLayoutSession] = [:]
    var plans: [SavedLayoutApplyPlan] = []
    var commits: [UInt64] = []
    var commitWindowIDs: [Set<WindowID>] = []
    var commitAssignments: [[String: WindowID]] = []
    var lastUnmatched: [WindowID] = []
    var usesAllDisplays = false
    var stable = true
    var ready = true
    var generation = 0
    var elapsed: TimeInterval = 1000
    var refusedCommit = false
    var suspended = false
    var onCommit: (() -> Void)?
    var afterCommit: (() -> Void)?
    var current = 1

    init(system: FakeAppWindowSystem = FakeAppWindowSystem()) {
        self.system = system
        coordinator = WindowCoordinator(system: system, clock: system.clock)
        system.windows = []
        updateObservation()
        applier = SavedLayoutApplier(snapshot: { [unowned self] in self.snapshot() },
            commit: { [unowned self] plan, desktop, state, valid in
                self.plans.append(plan)
                self.commitWindowIDs.append(Set(state.windows.map(\.id)))
                self.commitAssignments.append(plan.assignments)
                self.onCommit?()
                guard !self.refusedCommit, valid() else { return false }
                let outcome: WindowMutationOutcome = plan.placements.isEmpty ? .applied : self.coordinator.applyPlacements(plan.placements,
                    displayDestinations: state.requestedTransfers.mapValues { $0.destination.displayID }, validating: valid)
                guard outcome.isApplied else { return false }
                self.lastUnmatched = plan.unmatchedWindowIDs
                self.sessions[desktop.displayID] = plan.targetSession
                self.commits.append(desktop.spaceID.rawValue)
                self.afterCommit?()
                return true
            })
        applier.observesKeyboard = false
        applier.pause = { _ in await Task.yield() }

        applier.uptime = { [unowned self] in self.elapsed }
        applier.application = { id in .init(bundleIdentifier: id, name: id == "com.apple.Safari" ? "Safari" : id,
                                            url: URL(fileURLWithPath: "/fixture/\(id).app")) }

    }

    func space(_ number: Int) -> NativeSpaceID { .init(rawValue: UInt64(number)) }

    func updateObservation() {
        system.desktopObservation = NativeDesktopObservation(
            currentSpaceByDisplay: [system.mainDisplay.id: space(current)],
            knownSpacesByDisplay: [system.mainDisplay.id: Set([space(1), space(2), space(3)])],
            windowMembership: system.desktopObservation?.windowMembership ?? [:])
    }
    func arrive(_ number: Int) { current = number; generation += 1; updateObservation() }
    func addWindow(_ bundleID: String = "com.example.Editor", id: String = "window", pid: Int32 = 42, desktop: Int? = nil) {
        system.windows.append(WindowSnapshot(id: .init(rawValue: id), processIdentifier: pid, bundleIdentifier: bundleID,
            frame: .init(x: 100, y: 100, width: 400, height: 300), displayID: system.mainDisplay.id))
        system.desktopObservation?.windowMembership[.init(rawValue: id)] = [space(desktop ?? current)]
    }
    func snapshot() -> SavedLayoutApplySnapshot {
        let observation = system.desktopObservation!
        let visible = usesAllDisplays ? observation.windowsOnCurrentSpaces(system.windows)
            : system.windows.filter { observation.windowMembership[$0.id] == [observation.currentSpace(on: system.mainDisplay.id)!] }
        return .init(observation: observation, displays: usesAllDisplays ? system.availableDisplays : [system.mainDisplay], windows: visible,
            knownWindows: system.windows, sessions: sessions, generation: generation, isStable: stable,
            readyDisplays: ready ? Set((usesAllDisplays ? system.availableDisplays : [system.mainDisplay]).map(\.id)) : [],
            suspendedDisplays: suspended ? [system.mainDisplay.id] : [],
            stackingOrder: system.stackingOrder(for: visible, excluding: []))
    }
    func document(_ bundleID: String = "com.example.Editor", mode: LayoutMode = .bento) -> SavedLayoutDocument {
        if mode == .tabbed {
            return .init(name: "Test", mode: .tabbed, layout: .group("group"), slots: [.init(id: "slot", bundleID: bundleID)],
                         groups: [.init(id: "group", slots: ["slot"], selected: "slot")])
        }
        return .init(name: "Test", mode: .bento, layout: .slot("slot"), slots: [.init(id: "slot", bundleID: bundleID)])
    }
    func model() -> BetterTileModel {
        let model = makeOffscreenModel(store: .init(fileURL: directory.appendingPathComponent("configuration.json")),
                        system: system, startRuntime: false)
        // The fake window system owns input state, independent of the user's pointer.
        model.primaryButtonIsPressed = { false }
        return model
    }
    func close() { applier.stop(); try? FileManager.default.removeItem(at: directory) }
}

@Test(.appTestApplication, arguments: [LayoutMode.bento, .tabbed]) @MainActor
func savedLayoutModelCommitsAndUndoesThroughCoordinator(mode: LayoutMode) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    let baseline = h.system.windows[0].frame
    let result = await applier.apply(h.document(mode: mode))
    #expect(result.issues.isEmpty)
    #expect(result.placed == 1)
    #expect(h.system.windows[0].frame != baseline)
    await applier.undoLastApply()
    #expect(h.system.windows[0].frame == baseline)
}

@Test(.appTestApplication) @MainActor func savedLayoutUnknownMembershipUsesPublicVisibleWindowsAndRejectsStickyWindows() async {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    h.system.desktopObservation?.windowMembership = [:]
    h.applier.snapshot = {
        var snapshot = h.snapshot()
        snapshot.windows = h.system.windows
        return snapshot
    }
    let unknown = await h.applier.apply(h.document())
    #expect(unknown.placed == 1)
    h.system.desktopObservation?.windowMembership[h.system.windows[0].id] = Set([h.space(1), h.space(2)])
    h.applier.application = { _ in nil }
    let sticky = await h.applier.apply(h.document())
    #expect(sticky.placed == 0)
}

@Test(.appTestApplication) @MainActor func savedLayoutModelTriesAgainAfterOneFailedWrite() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let baseline = h.system.windows[0].frame
    h.system.failedFrameWriteNumbers[h.system.windows[0].id] = [1]
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    let result = await applier.apply(h.document())
    #expect(result.placed == 1 && result.issues.isEmpty)
    #expect(model.activeMode(for: h.system.mainDisplay.id) == .bento)
    await applier.undoLastApply()
    #expect(h.system.windows[0].frame == baseline)
    #expect(model.activeMode(for: h.system.mainDisplay.id) == .manual)
}

@Test(.appTestApplication, arguments: [false, true]) @MainActor func savedLayoutUndoFromTabbedRestoresNewWindowFrame(refuseRestore: Bool) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    model.primaryButtonIsPressed = { false }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    applier.application = h.applier.application

    let initial = await applier.apply(h.document(mode: .tabbed))
    try #require(initial.issues.isEmpty)
    let document = SavedLayoutDocument(name: "Two apps", mode: .bento,
        layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("one"), .slot("two")]),
        slots: [.init(id: "one", bundleID: "com.example.Editor"), .init(id: "two", bundleID: "com.apple.Safari")])
    h.addWindow("com.apple.Safari", id: "additional-existing")
    let result = await applier.apply(document)
    try #require(result.placed == 2)
    if refuseRestore {
        let id = h.system.windows[1].id
        let frames = h.system.windows.map(\.frame)
        h.system.failedFrameWriteNumbers[id] = [h.system.frameWriteCounts[id, default: 0] + 1]
        await applier.undoLastApply()
        #expect(applier.canUndo)
        #expect(h.system.windows.map(\.frame) == frames)
        #expect(model.activeMode(for: h.system.mainDisplay.id) == .bento)
        h.system.failedFrameWriteNumbers = [:]
    }
    await applier.undoLastApply()
    #expect(h.system.windows[1].frame == BTRect(x: 100, y: 100, width: 400, height: 300))
    #expect(model.activeMode(for: h.system.mainDisplay.id) == .tabbed)
}

@Test(.appTestApplication, arguments: ["membership", "sticky", "display", "process", "rule"], [false, true]) @MainActor
func savedLayoutParticipantChangesRejectApplyAndUndo(change: String, undo: Bool) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    applier.pause = { _ in throw CancellationError() } // One try only.
    if undo { _ = await applier.apply(h.document()) }
    let id = h.system.windows[0].id
    let writes = h.system.frameWriteCounts
    h.system.onWindowSnapshots = {
        h.system.onWindowSnapshots = nil
        switch change {
        case "membership": h.system.desktopObservation?.windowMembership[id] = [h.space(2)]
        case "sticky": h.system.desktopObservation?.windowMembership[id] = Set([h.space(1), h.space(2)])
        case "display":
            let other = DisplayID(rawValue: "other")
            h.system.windows[0].displayID = other
            // A completed display move changes native membership too. Keeping
            // the old membership would classify this window on its old display.
            h.system.desktopObservation?.currentSpaceByDisplay[other] = h.space(99)
            h.system.desktopObservation?.windowMembership[id] = [h.space(99)]
        case "process": h.system.windows[0].processIdentifier = 999
        default: model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Editor")
        }
    }
    if undo { await applier.undoLastApply() } else { _ = await applier.apply(h.document()) }
    #expect(h.system.frameWriteCounts == writes)
    if undo { #expect(applier.canUndo) }
}

@Test(.appTestApplication, arguments: [false, true]) @MainActor
func savedLayoutCancelledSettlementRetainsRecoveryWhenRestoreIsUnsafe(switchDesktop: Bool) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    model.primaryButtonIsPressed = { false }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    let id = h.system.windows[0].id
    let baseline = h.system.windows[0].frame
    h.system.onFrameWrite = { _, _ in
        h.system.onFrameWrite = nil
        Task { @MainActor in
            applier.cancel()
            if switchDesktop { h.arrive(2); h.system.offscreenWindowIDs.insert(id) }
            else { h.system.failedFrameWriteNumbers[id] = [2] }
        }
    }
    _ = await applier.apply(h.document())
    #expect(applier.canUndo)
    let store = try #require(Mirror(reflecting: model).children.first { $0.label?.hasSuffix("sessionStore") == true }?.value as? LayoutSessionStore)
    #expect(store.allSessions(for: h.system.mainDisplay.id).first { $0.nativeSpaceID == h.space(1) }?.automaticWritesSuspended == true)
    if switchDesktop { #expect(h.system.frameWriteCounts[id] == 1) }
    h.arrive(1); h.system.offscreenWindowIDs.remove(id)
    h.system.failedFrameWriteNumbers = [:]
    await applier.undoLastApply()
    #expect(h.system.windows[0].frame == baseline)
    #expect(!applier.canUndo)
}

@Test(.appTestApplication) @MainActor func savedLayoutSettlementDoesNotRetryAWindowThatLeavesDesktop() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    let id = h.system.windows[0].id
    h.system.onWindowSnapshots = {
        guard h.system.frameWriteCounts[id, default: 0] > 0 else { return }
        h.system.onWindowSnapshots = nil
        h.system.desktopObservation?.windowMembership[id] = [h.space(2)]
        h.system.offscreenWindowIDs.insert(id)
    }
    _ = await applier.apply(h.document())
    #expect(h.system.frameWriteCounts[id] == 1)
    #expect(applier.canUndo)
}

@Test(.appTestApplication) @MainActor func savedLayoutCancelledSettlementPreservesANewerManualMove() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    let manual = BTRect(x: 30, y: 30, width: 800, height: 600)
    let id = h.system.windows[0].id
    h.system.onFrameWrite = { _, _ in
        h.system.onFrameWrite = nil
        Task { @MainActor in
            applier.cancel()
            h.system.windows[0].frame = manual // A user write does not allocate a coordinator generation.
        }
    }
    _ = await applier.apply(h.document())
    #expect(h.system.windows[0].frame == manual)
    #expect(h.system.frameWriteCounts[id] == 1)
    #expect(applier.canUndo)
}

@Test(.appTestApplication) @MainActor func savedLayoutSettlementMustValidateAnInitiallyUnchangedParticipant() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow(id: "already-fitted")
    h.addWindow("com.apple.Safari", id: "needs-placement", pid: 43)
    let id = h.system.windows[0].id
    h.system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    model.primaryButtonIsPressed = { false }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    let offDesktopFrame = BTRect(x: 100, y: 100, width: 400, height: 300)
    h.system.onFrameWrite = { written, _ in
        guard written != id else { return }
        h.system.onFrameWrite = nil
        h.system.desktopObservation?.windowMembership[id] = [h.space(2)]
        h.system.offscreenWindowIDs.insert(id)
        h.system.windows[0].frame = offDesktopFrame
    }
    let document = SavedLayoutDocument(name: "Two apps", mode: .bento,
        layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("one"), .slot("two")]),
        slots: [.init(id: "one", bundleID: "com.example.Editor"), .init(id: "two", bundleID: "com.apple.Safari")])
    _ = await applier.apply(document)
    #expect(h.system.frameWriteCounts[id, default: 0] == 0)
    #expect(h.system.windows[0].frame == offDesktopFrame)
}

/// Mail already fills its pane, so Apply writes only Notes. Another app changes Mail during that write or before the
/// first check. BetterTile never wrote Mail, so no retry can explain the change.
///
/// - Parameter late: Notes answers after the first check, and Mail starts one point off, which Apply accepts.
@Test(.appTestApplication, arguments: ["moved", "narrower", "unchanged"],
      [("with the write", false), ("with the write", true), ("before the check", false), ("before the check", true), ("before Escape", false), ("before Escape", true)])
@MainActor func savedLayoutSettlementLeavesAChangedPaneThatItDidNotWrite(change: String, when: (moment: String, late: Bool)) async throws {
    let moment = when.moment
    let world = try DesktopWorld(mode: .manual), system = world.system
    defer { world.close() }
    world.model.configuration.resultPills = .never
    let applier = try #require(world.model.savedLayoutApplier)
    world.identifyAllWindows(for: applier)
    let fitted = when.late ? BTRect(x: 0, y: 1, width: 499, height: 799) : .init(x: 0, y: 0, width: 500, height: 800)
    let mail = world.add("Mail", on: 1, fitted), notes = world.add("Notes", on: 1)
    await world.tour()
    let before = world.frames, right = BTRect(x: 500, y: 0, width: 500, height: 800)
    if when.late { system.frameApplicationDelays[notes] = .milliseconds(150) }
    func changeMail() {
        if change == "moved" { world.edit(mail) { $0.frame.origin.y += 40 } }
        if change == "narrower" { world.edit(mail) { $0.frame.size.width -= 16 } }
    }
    system.onFrameWrite = { id, _ in
        guard moment == "with the write", id == notes, system.frameWriteCounts[notes] == 1 else { return }
        changeMail()
    }
    var escape: (@MainActor (UInt16) -> Void)?
    applier.observesKeyboard = true
    applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
    applier.start(DesktopWorld.columns("Mail", "Notes"), displayID: world.screen.id)
    try #require(await system.waitFor { system.frameWriteCounts[notes] == 1 })
    try #require(applier.isBusy)
    if moment != "with the write" { changeMail() }
    let chosen = world.frame(mail)
    if moment == "before Escape" { escape?(53) }
    await world.finishCommand()
    await world.settle()

    #expect(world.frame(mail) == chosen && system.frameWriteCounts[mail, default: 0] == 0)
    let result = try #require(applier.lastRun?.result)
    if change != "unchanged" {
        #expect(result.placed == 0 && applier.canUndo)
        #expect(system.frameWriteCounts[notes] == 1 && world.frame(notes) == right)
    } else if moment == "before Escape" {
        #expect(result.issues.first?.kind == .stopped && world.frames == before && !applier.canUndo)
    } else {
        #expect(result.placed == 2 && result.issues.isEmpty && world.frame(notes) == right)
    }
}

/// Notes needs more room, so the second try gives Mail its old frame. Mail still shows that frame and gets no write, but it
/// has not answered the first try yet. That answer is no change by the user.
@Test(.appTestApplication) @MainActor func savedLayoutSettlementWaitsForAPaneThatAnEarlierTryWrote() async throws {
    let world = try DesktopWorld(mode: .manual), system = world.system
    defer { world.close() }
    world.model.configuration.resultPills = .never
    world.identifyAllWindows(for: try #require(world.model.savedLayoutApplier))
    let mail = world.add("Mail", on: 1, .init(x: 0, y: 0, width: 400, height: 800)), notes = world.add("Notes", on: 1)
    system.enforcedMinimumWidths[notes] = 600
    system.frameApplicationDelays[mail] = .milliseconds(525)
    await world.tour()
    let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
    await world.settle()
    #expect(system.requestedFrames[mail]?.first?.size.width == 500 && run.result.placed == 2, "\(run.presentation.message)")
    #expect(world.frame(mail)?.size.width == 400 && world.frame(notes) == .init(x: 400, y: 0, width: 600, height: 800))
}

/// The first try asks Mail for 500 points. Notes needs more space, so on the second
/// try Mail already fits at 400. Only an answer to the 500-point request can explain
/// a new frame before the first check. A separate edit must survive.
@Test(.appTestApplication, arguments: ["moved", "narrower", "wider", "rounded reply", "unchanged"])
@MainActor func savedLayoutSettlementChecksTheEarlierRequestBeforeRetrying(_ change: String) async throws {
    let world = try DesktopWorld(mode: .manual), system = world.system
    defer { world.close() }
    world.model.configuration.resultPills = .never
    world.identifyAllWindows(for: try #require(world.model.savedLayoutApplier))
    let left = BTRect(x: 0, y: 0, width: 400, height: 800), right = BTRect(x: 400, y: 0, width: 600, height: 800)
    let mail = world.add("Mail", on: 1, left), notes = world.add("Notes", on: 1)
    system.enforcedMinimumWidths[notes] = 600
    system.ignoredFrameWriteWindowIDs.insert(mail)
    await world.tour()
    var writes: Int?, chosen = left
    system.onFrameWrite = { [unowned world] id, frame in
        guard id == notes, frame == right else { return }
        world.system.onFrameWrite = nil
        writes = world.system.frameWriteCounts[mail]
        world.system.ignoredFrameWriteWindowIDs.remove(mail)
        switch change {
        case "moved": chosen.origin.y += 40
        case "narrower": chosen.size.width -= 16
        case "wider": chosen.size.width += 15
        case "rounded reply": chosen.size.width = 486
        default: break
        }
        world.edit(mail) { $0.frame = chosen }
    }
    let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
    await world.settle()
    try #require(writes != nil && system.requestedFrames[mail]?.first?.size.width == 500)
    if change == "rounded reply" || change == "unchanged" {
        #expect(world.frame(mail) == left && world.frame(notes) == right && run.result.placed == 2)
    } else {
        #expect(world.frame(mail) == chosen && system.frameWriteCounts[mail] == writes)
        #expect(run.result.placed != 2)
    }
}

/// The layout names only Mail. Notes is an extra window that already fills its added pane, so Apply writes only Mail.
/// A window that needs no placement can move before the first write to another one.
/// A retry would treat that move as the starting position and write over it.
@Test(.appTestApplication, arguments: ["slot", "extra", "needs placement"], ["move", "resize", "rounding"])
@MainActor func savedLayoutProtectsAFittedPaneBeforeTheFirstWrite(pane: String, change: String) async throws {
    let world = try DesktopWorld(mode: .manual)
    defer { world.close() }
    world.model.configuration.resultPills = .never
    let applier = try #require(world.model.savedLayoutApplier)
    world.identifyAllWindows(for: applier)
    let mail = world.add("Mail", on: 1)
    let right = BTRect(x: 500, y: 1, width: 500, height: 799)
    let notes = world.add("Notes", on: 1, pane == "needs placement" ? nil : right)
    await world.tour()
    let commit = applier.commit
    defer { applier.commit = commit }
    var attempts = 0, moved: BTRect?
    applier.commit = { [unowned world] plan, desktop, state, valid in
        attempts += 1
        if attempts == 1 {
            #expect(plan.placements.contains { $0.windowID == notes } == (pane == "needs placement"))
            world.edit(notes) {
                switch change {
                case "move": $0.frame.origin.y += 44
                case "resize": $0.frame.size.width -= 16
                default: $0.frame.origin.x += 1
                }
            }
            moved = world.frame(notes)
        }
        return await commit(plan, desktop, state, valid)
    }
    var document = SavedLayoutDocument(name: "Work", mode: .bento)
    document.slots = [.init(id: "mail", prefer: [.app("com.example.Mail")])]
    document.layout = .slot("mail")
    document.extraWindows = .addAsPanes
    if pane == "slot" {
        document.slots.append(.init(id: "notes", prefer: [.app("com.example.Notes")]))
        document.layout = .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("mail"), .slot("notes")])
    }
    let run = try await world.apply(document)
    await world.settle()

    if pane == "needs placement" || change == "rounding" {
        #expect(attempts == (change == "rounding" ? 1 : 2))
        #expect(run.result.placed > 0 && world.session(1)?.mode == .bento)
    } else {
        #expect(attempts == 1 && run.result.placed == 0 && world.frame(notes) == moved)
        #expect(world.system.frameWriteCounts[mail, default: 0] == 0 && world.system.frameWriteCounts[notes, default: 0] == 0)
        #expect(world.session(1)?.mode == .manual && world.session(1)?.automaticWritesSuspended == false)
        #expect(!applier.canUndo)
    }
}

/// An already fitted pane does not get a write. If another app's write fails,
/// Apply must not take a change to the fitted pane as the starting point for a retry.
@Test(.appTestApplication, arguments: ["added", "slot", "floating"], ["failed write", "retry", "resize", "rounding", "unchanged"])
@MainActor func savedLayoutPreservesAFittedPaneAcrossAFailedWrite(pane: String, change: String) async throws {
    let world = try DesktopWorld(mode: .manual), system = world.system
    defer { world.close() }
    world.model.configuration.resultPills = .never
    let applier = try #require(world.model.savedLayoutApplier)
    world.identifyAllWindows(for: applier)
    let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1, .init(x: 500, y: 0, width: 500, height: 800))
    await world.tour()
    system.failedFrameWriteNumbers[mail] = [1]
    var chosen: BTRect?
    func moveNotes() {
        guard chosen == nil else { return }
        world.edit(notes) {
            switch change {
            case "rounding": $0.frame.origin.x += 1
            case "resize": $0.frame.size.width -= 16
            case "unchanged": break
            default: $0.frame.origin.y += 40
            }
        }
        chosen = world.frame(notes)
    }
    system.onFrameWrite = { [unowned system] id, _ in
        if change != "retry", id == mail, system.frameWriteCounts[mail] == 1 { moveNotes() }
    }
    let pause = applier.pause
    applier.pause = { duration in
        try await pause(duration)
        if change == "retry", duration == .milliseconds(150) { moveNotes() }
    }
    defer { system.onFrameWrite = nil; applier.pause = pause }
    var document = SavedLayoutDocument(name: "Work", mode: .bento)
    document.slots = [.init(id: "mail", prefer: [.app("com.example.Mail")])]
    document.layout = .slot("mail")
    document.extraWindows = pane == "floating" ? .float : .addAsPanes
    if pane == "slot" { document = DesktopWorld.columns("Mail", "Notes") }
    let run = try await world.apply(document)
    await world.settle()
    try #require(chosen != nil)
    #expect(world.frame(notes) == chosen)
    #expect(system.frameWriteCounts[notes, default: 0] == 0)
    if pane == "floating" || change == "unchanged" || change == "rounding" {
        #expect(run.result.placed > 0 && world.session(1)?.mode == .bento)
    } else {
        #expect(run.result.placed == 0 && world.session(1)?.mode == .manual)
        #expect(!run.offersUndo && !applier.canUndo)
        // Choosing Apply again gives permission to use the new frames.
        let next = try await world.apply(document)
        #expect(next.result.placed > 0 && world.session(1)?.mode == .bento)
    }
}

/// The user moves Notes, which already fits, while Apply places Mail. If Mail refuses, Apply changed nothing, and the
/// Undo of the Apply before it stays. If Mail can still answer, or nobody can read where it is, Apply keeps its own Undo.
/// That one returns Mail and leaves Notes alone.
@Test(.appTestApplication, arguments: ["slot", "added"], ["refused", "late", "unread"])
@MainActor func savedLayoutUndoLeavesAPaneThatApplyDidNotPlace(pane: String, reply: String) async throws {
    let world = try DesktopWorld(mode: .manual), system = world.system
    defer { world.close() }
    world.model.configuration.resultPills = .never
    let applier = try #require(world.model.savedLayoutApplier)
    world.identifyAllWindows(for: applier)
    let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
    await world.tour()
    let original = world.frames
    try #require(try await world.apply(DesktopWorld.halves("Mail", "Notes")).result.placed == 2)
    await world.settle()
    // Notes stays in its half, so the next layout writes only Mail.
    world.edit(mail) { $0.frame = .init(x: 40, y: 60, width: 400, height: 300) }
    let start = world.frame(mail), notesWrites = system.frameWriteCounts[notes], next = system.frameWriteCounts[mail, default: 0] + 1
    if reply == "late" { system.frameApplicationDelays[mail] = .milliseconds(400) } else { system.failedFrameWriteNumbers[mail] = [next] }
    var chosen: BTRect?, unread = reply == "unread"
    system.onFrameWrite = { [unowned system] id, _ in
        guard chosen == nil, id == mail, system.frameWriteCounts[mail] == next else { return }
        world.edit(notes) { $0.frame.origin.y += 40 }
        chosen = world.frame(notes)
    }
    let read = applier.snapshot
    applier.snapshot = {
        if unread, chosen != nil { unread = false; throw CancellationError() }
        return try read()
    }
    defer { system.onFrameWrite = nil; applier.snapshot = read }
    var document = DesktopWorld.columns("Mail", "Notes")
    if pane == "added" {
        document = SavedLayoutDocument(name: "Work", mode: .bento)
        document.slots = [.init(id: "mail", prefer: [.app("com.example.Mail")])]
        document.layout = .slot("mail")
        document.extraWindows = .addAsPanes
    }
    let run = try await world.apply(document)
    await world.settle()
    try #require(chosen != nil && run.result.placed == 0 && world.session(1)?.mode == .manual)
    #expect(world.frame(notes) == chosen && system.frameWriteCounts[notes] == notesWrites)
    #expect(run.offersUndo == (reply != "refused"))
    // The late reply comes after Apply has stopped.
    #expect((world.frame(mail) == start) == (reply != "late"))
    try #require(applier.canUndo)
    applier.startUndo(displayID: world.screen.id)
    await world.finishCommand()
    await world.settle()
    if reply == "refused" {
        #expect(world.frames == original)
    } else {
        #expect(world.frame(mail) == start && world.frame(notes) == chosen)
        #expect(system.frameWriteCounts[notes] == notesWrites)
    }
}

/// Notes is in the new tree, so a change to it stops Apply. A floating extra window is not, so it can move.
@Test(.appTestApplication, arguments: ["moved", "narrower", "unchanged", "floating"], ["with the write", "before the check", "while Mail settles", "before the commit"])
@MainActor func savedLayoutLeavesAChangedAddedPaneAlone(change: String, moment: String) async throws {
    let world = try DesktopWorld(mode: .manual), system = world.system
    defer { world.close() }
    world.model.configuration.resultPills = .never
    let applier = try #require(world.model.savedLayoutApplier)
    world.identifyAllWindows(for: applier)
    // One point off its pane, which Apply accepts.
    let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1, .init(x: 500, y: 1, width: 500, height: 799))
    await world.tour()
    let before = world.frames
    var mailWrites: Int?, chosen: BTRect?
    func changeNotes() {
        guard mailWrites == nil else { return }
        mailWrites = system.frameWriteCounts[mail]
        world.edit(notes) { if change == "narrower" { $0.frame.size.width -= 16 } else if change != "unchanged" { $0.frame.origin.y += 40 } }
        chosen = world.frame(notes)
    }
    if moment == "while Mail settles" { system.frameApplicationDelays[mail] = .milliseconds(150) }
    system.onFrameWrite = { [unowned system] id, _ in
        guard moment == "with the write", id == mail, system.frameWriteCounts[mail] == 1 else { return }
        changeNotes()
    }
    world.model.savedLayoutInputCheckpoint = { if moment == "before the commit" { changeNotes() }; return true }
    var document = SavedLayoutDocument(name: "Work", mode: .bento)
    document.slots = [.init(id: "mail", prefer: [.app("com.example.Mail")])]
    document.layout = .slot("mail")
    document.extraWindows = change == "floating" ? .float : .addAsPanes
    applier.start(document, displayID: world.screen.id)
    try #require(await system.waitFor { system.frameWriteCounts[mail] == 1 })
    if moment == "before the check" { changeNotes() }
    if moment == "while Mail settles" {
        await system.advance(by: .milliseconds(110))
        try #require(applier.isBusy)
        changeNotes()
    }
    await world.finishCommand()
    await world.settle()

    let result = try #require(applier.lastRun?.result), root = world.session(1)?.bentoState.root
    #expect(applier.lastPlan?.extras == [notes: change == "floating" ? .floating : .addedAsPane])
    #expect(system.frameWriteCounts[notes, default: 0] == 0)
    if change == "moved" || change == "narrower" {
        #expect(world.frame(notes) != before[notes] && result.placed == 0)
        #expect(world.session(1)?.mode == .manual && root == nil && system.frameWriteCounts[mail] == mailWrites)
        // Undo returns only the window that Apply placed.
        try #require(applier.canUndo)
        applier.startUndo(displayID: world.screen.id)
        await world.finishCommand()
        #expect(world.frame(mail) == before[mail] && world.frame(notes) == chosen)
    } else {
        #expect(result.placed == 1 && result.issues.allSatisfy { $0.kind != .other } && world.session(1)?.mode == .bento)
        #expect(root?.contains(windowID: notes) == (change == "unchanged"))
    }
}

/// Both windows already fill their panes, so Apply changes only the mode. It writes no window, so a change to one of them
/// keeps the earlier mode and the Undo of the Apply before it. BetterTile does not plan again over the change.
@Test(.appTestApplication, arguments: ["Notes", "Mail", "neither"])
@MainActor func savedLayoutWithoutWritesLeavesAChangedPaneAlone(changed: String) async throws {
    let world = try DesktopWorld(mode: .manual), system = world.system
    defer { world.close() }
    world.model.configuration.resultPills = .never
    let applier = try #require(world.model.savedLayoutApplier)
    world.identifyAllWindows(for: applier)
    let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
    await world.tour()
    let before = world.frames
    try #require(try await world.apply(DesktopWorld.halves("Mail", "Notes")).result.placed == 2)
    await world.settle()
    try #require(applier.canUndo)
    let writes = system.frameWriteCounts, chosen = changed == "Mail" ? mail : notes
    var checks = 0
    world.model.savedLayoutInputCheckpoint = {
        checks += 1
        if checks == 1, changed != "neither" { world.edit(chosen) { $0.frame.origin.y += 40 } }
        return true
    }
    var document = SavedLayoutDocument(name: "Work", mode: .bento)
    document.slots = [.init(id: "mail", prefer: [.app("com.example.Mail")])]
    document.layout = .slot("mail")
    document.extraWindows = .addAsPanes
    let run = try await world.apply(document)
    await world.settle()

    #expect(applier.lastPlan?.extras == [notes: .addedAsPane] && applier.lastPlan?.placements.isEmpty == true)
    #expect(checks == 1 && system.frameWriteCounts == writes && world.session(1)?.automaticWritesSuspended == false)
    if changed == "neither" {
        #expect(run.result.placed == 1 && world.session(1)?.mode == .bento)
    } else {
        #expect(world.frame(chosen)?.minY == 40 && run.result.placed == 0 && world.session(1)?.mode == .manual)
        #expect(!run.presentation.message.contains("Undo"), "\(run.presentation.message)")
        applier.startUndo(displayID: world.screen.id)
        await world.finishCommand()
        #expect(world.frames == before)
    }
}

@Test(.appTestApplication) @MainActor func savedLayoutUndoSettlementMustNotWriteAnUnvalidatedRestoredTile() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow(id: "a"); h.addWindow("com.apple.Safari", id: "b", pid: 43); h.addWindow("com.example.Notes", id: "c", pid: 44)
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                               system: h.system, startRuntime: false)
    defer { model.shutdown() }
    model.primaryButtonIsPressed = { false }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    func document(_ bundles: [String]) -> SavedLayoutDocument {
        let slots = bundles.enumerated().map { SavedLayoutSlot(id: "s\($0.offset)", bundleID: $0.element) }
        return .init(name: "Layout", mode: .bento,
            layout: .split(axis: .vertical, ratios: bundles.map { _ in 1 / Double(bundles.count) }, children: slots.map { .slot($0.id) }),
            slots: slots)
    }
    _ = await applier.apply(document(["com.example.Editor", "com.apple.Safari", "com.example.Notes"]))
    _ = await applier.apply(document(["com.example.Editor", "com.apple.Safari"]))
    try #require(applier.canUndo)
    let c = WindowID(rawValue: "c")
    let movedFrame = BTRect(x: 7, y: 7, width: 300, height: 200)
    let before = h.system.frameWriteCounts[c, default: 0]
    h.system.onFrameWrite = { _, _ in
        h.system.onFrameWrite = nil
        h.system.desktopObservation?.windowMembership[c] = [h.space(2)]
        h.system.offscreenWindowIDs.insert(c)
        h.system.windows.firstIndex { $0.id == c }.map { h.system.windows[$0].frame = movedFrame }
    }
    await applier.undoLastApply()
    #expect(h.system.frameWriteCounts[c, default: 0] == before)
    #expect(h.system.windows.first { $0.id == c }?.frame == movedFrame)
}

@Test(.appTestApplication) @MainActor func savedLayoutAChosenWindowOfSeveralIsTheOnePlaced() async {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow(id: "one"); h.addWindow(id: "two")
    let result = await h.applier.apply(h.document(), choices: ["slot": WindowID(rawValue: "two")])
    #expect(result.placed == 1)
    #expect(h.system.windows[1].frame == h.system.mainDisplay.visibleFrame)
    #expect(h.system.requestedFrames[WindowID(rawValue: "one"), default: []].isEmpty)
}

@Test(.appTestApplication) @MainActor func savedLayoutUndoOnAnotherDesktopMovesNothing() async {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    _ = await h.applier.apply(h.document())
    let writes = h.system.frameWriteCounts
    h.arrive(2)
    await h.applier.undoLastApply()
    #expect(h.system.frameWriteCounts == writes)
    #expect(h.applier.canUndo)
    #expect(h.applier.message == "The desktop of the last Apply doesn’t show, so nothing was moved.")
}

@Test(.appTestApplication) @MainActor func savedLayoutResultPillOffersUndoAndDetailsThroughTheModel() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let model = h.model()
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    var opened = 0
    model.openSettings = { opened += 1 }
    _ = await applier.apply(h.document())
    let actions = try #require(model.lastActionFeedback?.actions)
    #expect(actions.map(\.title) == ["Undo", "Details"])
    #expect(model.lastActionFeedback?.message == "Test · 1 arranged")
    actions[1].handler()
    #expect(model.requestedSettingsDestination == .savedLayouts)
    #expect(opened == 1)
    actions[0].handler()
    for _ in 0..<200 where applier.hasUndo { await Task.yield() }
    #expect(!applier.hasUndo)
    #expect(model.lastActionFeedback?.message == "Saved Layout undone")
    #expect(model.lastActionFeedback?.actions.isEmpty == true)
}

@Test(.appTestApplication) @MainActor func savedLayoutCaptureSetupLeavesOutWindowsThatAreNotEligible() throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow(id: "kept")
    h.addWindow(id: "other-desktop", desktop: 2)
    h.addWindow(id: "minimized")
    h.system.windows[2].isMinimized = true
    let setup = try h.applier.captureSetup()
    #expect(setup.windows.map(\.id) == [WindowID(rawValue: "kept")])
}

@Test(.appTestApplication) @MainActor func savedLayoutApplyAndUndoNeverWriteTheConfigurationFile() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    try FileManager.default.createDirectory(at: h.directory, withIntermediateDirectories: true)
    let file = h.directory.appendingPathComponent("configuration.json")
    try ConfigurationStore(fileURL: file).save(BetterTileConfiguration())
    let original = try Data(contentsOf: file)
    h.addWindow()
    let model = h.model()
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    _ = await applier.apply(h.document())
    await applier.undoLastApply()
    #expect(try Data(contentsOf: file) == original)
}

@Test(.appTestApplication, arguments: [false, true]) @MainActor func savedLayoutSkipsADesktopThatIsNotReady(unstable: Bool) async {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    if unstable { h.stable = false } else { h.ready = false }
    let result = await h.applier.apply(h.document())
    #expect(result.placed == 0)
    #expect(result.issues.first?.message.contains("cannot be laid out now") == true)
    #expect(h.system.requestedFrames.isEmpty)
    #expect(!h.applier.hasUndo)
}

// MARK: - Cancellation and capture

/// A rollback after Escape is Not applied, with cancellation retained as its reason.
@Test(.appTestApplication, .settingsUI) @MainActor func savedLayoutEscapeThroughTheKeyMonitorDuringTheCommitShowsCancelled() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    h.applier.observesKeyboard = true
    // AppKit calls the process's local monitors in an unspecified order, so another monitor that consumes
    // Escape can starve the real one. Deliver the key straight to the handler the applier installs.
    var deliverKey: (@MainActor (UInt16) -> Void)?
    var monitorsRemoved = false
    h.applier.observeKeyDown = { handler in
        deliverKey = handler
        return { monitorsRemoved = true }
    }
    var received: [SavedLayoutFeedback] = []
    h.applier.feedback = { received.append($0) }
    h.onCommit = { deliverKey?(53) }
    let result = await h.applier.apply(h.document())
    #expect(deliverKey != nil)
    #expect(monitorsRemoved)
    #expect(result.placed == 0)
    #expect(received.first?.title == "Test not applied")
    #expect(received.first?.detail?.contains("cancelled") == true)
    #expect(received.first?.kind == .failure)
    #expect(h.applier.lastRun?.result.issues.first?.kind == .stopped)
    #expect(h.system.requestedFrames.isEmpty)
}

/// Live: Calculator (fixed size) opened and offered nothing. An alert, About box or Open panel floats too.
/// Neither may be offered as a choice; the user is told why instead.

@Test(.appTestApplication) @MainActor func savedLayoutAutomaticMatchingNeverTakesAPopupClassifiedWindow() async {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    h.system.windows[0].isFloating = true
    h.applier.application = { _ in nil }
    let result = await h.applier.apply(h.document())
    #expect(result.placed == 0)
    #expect(h.system.requestedFrames.isEmpty)
}

// MARK: - Undo and rollback feedback

@Test(.appTestApplication) @MainActor func savedLayoutARolledBackApplyDoesNotOfferTheUndoOfAnEarlierApply() async {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    var received: [SavedLayoutFeedback] = []
    h.applier.feedback = { received.append($0) }
    _ = await h.applier.apply(h.document())
    #expect(received.last?.offersUndo == true)
    h.system.windows[0].frame = BTRect(x: 100, y: 100, width: 400, height: 300)
    h.refusedCommit = true
    _ = await h.applier.apply(h.document())
    #expect(h.applier.hasUndo) // the first Apply can still be undone from Settings
    #expect(received.last?.title == "Test not applied")
    #expect(received.last?.offersUndo == false)
}

@Test(.appTestApplication) @MainActor func savedLayoutAnApplyThatChangesNothingKeepsTheOriginalUndo() async {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    var received: [SavedLayoutFeedback] = []
    h.applier.feedback = { received.append($0) }
    _ = await h.applier.apply(h.document())
    let count = received.count
    _ = await h.applier.apply(h.document()) // no writes or replacement checkpoint
    #expect(received.count == count + 1)
    #expect(received.last?.title == "Test · already arranged")
    #expect(received.last?.detail == nil)
    #expect(h.applier.lastRun?.offersUndo == false)
    #expect(h.applier.hasUndo)
}

@Test(.appTestApplication) @MainActor func savedLayoutSaysNothingWasMovedOnlyWhenTheRollbackSucceeded() async {
    for restored in [true, false] {
        let h = ApplyHarness()
        defer { h.close() }
        h.addWindow()
        h.refusedCommit = true
        h.onCommit = {
            h.system.windows[0].constraints.minimumSize = BTSize(width: 300, height: 900)
            if !restored { h.system.windows[0].frame = BTRect(x: 5, y: 5, width: 500, height: 500) }
        }
        let result = await h.applier.apply(h.document())
        let message = result.issues.first?.message ?? ""
        #expect(message.contains("Nothing was moved.") == restored)
        #expect(message.contains("Some windows stayed where the layout put them. Undo puts them back.") == !restored)
        #expect(h.applier.hasUndo == !restored)
    }
}

// MARK: - Minimum sizes

/// The window accepts the write but keeps a size that is larger than the display. It floats.
@Test(.appTestApplication) @MainActor func savedLayoutAWindowThatKeepsALargerSizeIsNamedAndFloats() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let id = h.system.windows[0].id
    h.system.enforcedMinimumHeights[id] = 900
    h.system.windows[0].frame = BTRect(x: 100, y: 0, width: 400, height: 900) // already at its minimum
    let model = h.model()
    defer { model.shutdown() }
    model.primaryButtonIsPressed = { false }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    applier.application = h.applier.application
    var received: [SavedLayoutFeedback] = []
    applier.feedback = { received.append($0) }
    // The offscreen model may not have a session until the first Apply.
    let previousMode = model.activeMode(for: h.system.mainDisplay.id) ?? model.configuration.defaultLayoutMode
    try #require(previousMode == .manual)
    let previousFrame = h.system.windows[0].frame
    let result = await applier.apply(h.document())
    let expected = "com.example.Editor is larger than its pane, so it floats."
    #expect(result.placed == 0)
    #expect(result.issues.map(\.message) == [expected])
    #expect(model.activeMode(for: h.system.mainDisplay.id) == .bento)
    #expect(received.first?.detail?.contains(expected) == true)
    #expect(received.first?.kind == .warning && received.first?.offersUndo == true)
    #expect(applier.lastRun?.status == .applied)
    #expect(applier.lastRun?.presentation.summary == "1 window floating")
    await applier.undoLastApply()
    #expect(!applier.hasUndo)
    #expect(model.activeMode(for: h.system.mainDisplay.id) == previousMode)
    #expect(h.system.windows[0].frame == previousFrame)
}

@Test(.appTestApplication) @MainActor func savedLayoutCaptureNeedsTheSessionOfTheVisibleDesktop() throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let display = h.system.mainDisplay.id
    var state = h.snapshot()
    var session = LayoutSession(displayID: display, mode: .manual)
    session.nativeSpaceID = h.space(2)
    state.sessionOwners = [display: session]
    #expect(throws: SavedLayoutFileError.self) {
        try h.applier.captureSetup(displayID: display, from: state)
    }
    session.nativeSpaceID = h.space(1)
    state.sessionOwners = [display: session]
    #expect(try h.applier.captureSetup(displayID: display, from: state).windows.count == 1)
}

@Test(.appTestApplication) @MainActor func savedLayoutQuickCaptureIncludesAllEligibleWindows() throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow(id: "member")
    h.addWindow("com.apple.Safari", id: "outside-tree")
    h.addWindow("com.apple.Notes", id: "other-desktop", desktop: 2)
    h.sessions[h.system.mainDisplay.id] = .bento(BentoLayoutState(root: .leaf(.init(rawValue: "member"))))
    let setup = try h.applier.captureSetup(displayID: nil)
    #expect(setup.checked == [WindowID(rawValue: "member")])
    let document = try SavedLayoutQuickCapture.document(from: setup, existingNames: [])
    #expect(Set(document.slots.flatMap(\.prefer)) == [.app("com.example.Editor"), .app("com.apple.Safari")])
    #expect(document.floats.count == 1)
    #expect(document.name == "This app")
    #expect(!String(decoding: try SavedLayoutValidator.encode(document), as: UTF8.self).contains("other-desktop"))
    let manual = SavedLayoutCaptureSetup(displayID: setup.displayID, session: .manual, windows: setup.windows,
        workArea: setup.workArea, members: [], omitted: 0, checked: [])
    let manualDocument = try SavedLayoutQuickCapture.document(from: manual, existingNames: [])
    #expect(manualDocument.slots.count == setup.windows.count)
    #expect(manualDocument.name == "This app")
}

/// An Adaptive or Tabbed desktop has no pane before its first window, and it can
/// show windows that have no pane.
@Test(.appTestApplication, arguments: [LayoutMode.manual, .bento, .tabbed], [true, false])
@MainActor func saveCurrentLayoutSavesWhatIsThereOrSaysWhatToDo(mode: LayoutMode, hasWindows: Bool) throws {
    let h = ApplyHarness()
    defer { h.close() }
    if hasWindows {
        h.addWindow(id: "first")
        h.addWindow("com.apple.Safari", id: "second")
    }
    h.sessions[h.system.mainDisplay.id] = switch mode {
    case .tabbed: .tabbed(TabbedLayoutState())
    case .bento: .bento(BentoLayoutState())
    default: .manual
    }
    let editor = SavedLayoutEditor(files: .init(directory: h.directory))
    let message = SavedLayoutQuickCapture.save(applier: h.applier, editor: editor, displayID: h.system.mainDisplay.id)
    let files = try editor.files.entries()
    if hasWindows {
        let saved = try SavedLayoutValidator.decode(editor.files.read(try #require(files.first)))
        #expect(files.count == 1 && saved.slots.count == 2)
        // Tabbed always has a pane, so its loose windows stay floating windows.
        #expect(mode == .tabbed ? saved.mode == .tabbed && saved.floats.count == 2
            : saved.mode == .manual && saved.windows.count == 2)
    } else {
        #expect(files.isEmpty && message.hasPrefix("There are no windows to save on this desktop."))
    }
    #expect(!message.contains("$"), "A path in a file that does not exist helps nobody")
    // An update replaces a layout that has panes. It never falls back to Manual.
    let setup = try h.applier.captureSetup(displayID: h.system.mainDisplay.id)
    let update = { try SavedLayoutQuickCapture.document(from: setup, existingNames: [], updating: true) }
    if hasWindows, mode != .bento {
        #expect(try update().mode == mode)
    } else {
        let error = #expect(throws: SavedLayoutQuickCapture.NothingToSave.self) { try update() }
        #expect(error?.errorDescription?.contains("Save Current Layout") == false)
    }
}

/// Adaptive fills the display with a window that is alone and makes no pane for it.
@Test(.appTestApplication, arguments: [true, false])
@MainActor func aLoneAdaptiveWindowIsSavedAsTheOnePaneThatTheUserSees(fills: Bool) throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow(id: "alone")
    h.sessions[h.system.mainDisplay.id] = .bento(BentoLayoutState())
    let area = try h.applier.captureSetup(displayID: h.system.mainDisplay.id).workArea
    let one = BentoLayoutState(root: .leaf(.init(rawValue: "alone"))).placements(in: area, constraints: [:])
    h.system.windows[0].frame = try fills ? #require(one.first).frame
        : BTRect(x: area.minX + 40, y: area.minY + 40, width: 300, height: 200)
    let editor = SavedLayoutEditor(files: .init(directory: h.directory))
    let message = SavedLayoutQuickCapture.save(applier: h.applier, editor: editor, displayID: h.system.mainDisplay.id)
    let saved = try #require(editor.document)
    #expect(saved.slots.count == 1)
    #expect(saved.mode == (fills ? .bento : .manual))
    #expect(message.contains("as a Manual layout") == !fills)
    let setup = try h.applier.captureSetup(displayID: h.system.mainDisplay.id)
    let update = try? SavedLayoutQuickCapture.document(from: setup, existingNames: [], updating: true)
    #expect(update?.mode == (fills ? .bento : nil))
}

@Test(.appTestApplication) @MainActor func savedLayoutQuickCaptureSavesLoadsAndKeepsDirtyDraft() throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    h.sessions[h.system.mainDisplay.id] = .bento(BentoLayoutState(root: .leaf(.init(rawValue: "window"))))
    let editor = SavedLayoutEditor(files: .init(directory: h.directory))
    let message = SavedLayoutQuickCapture.save(applier: h.applier, editor: editor, displayID: h.system.mainDisplay.id)
    #expect(message == "Saved “This app”. Choose Apply to bring these windows back.")
    #expect(editor.document?.name == "This app")
    #expect(!editor.isDirty)
    #expect(editor.edit { $0.name = "My draft" })
    let source = editor.draft.source
    let dirtyMessage = SavedLayoutQuickCapture.save(applier: h.applier, editor: editor, displayID: h.system.mainDisplay.id)
    #expect(dirtyMessage.contains("Saved “This app 2” to the library. Your open draft was kept."))
    #expect(editor.draft.source == source)
    #expect(editor.entries.count == 2)
    #expect(h.commits.isEmpty)
}

@Test(.appTestApplication, arguments: [false, true]) @MainActor func savedLayoutConfirmedCaptureReplacesDraftOnlyAfterSuccess(saved: Bool) throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    h.sessions[h.system.mainDisplay.id] = .bento(BentoLayoutState(root: .leaf(.init(rawValue: "window"))))
    let editor = SavedLayoutEditor(files: .init(directory: h.directory))
    let flow = SavedLayoutCreation()
    flow.begin(.init(name: "Draft"), editor: editor)
    if saved {
        #expect(flow.save(editor: editor))
        #expect(editor.edit { $0.paneGap = 6 })
    }
    let previousURL = editor.url
    let previousBytes = try previousURL.map { try editor.files.read($0) }
    let entryCount = editor.entries.count
    #expect(flow.request(.capture, editor: editor, isApplying: false) == nil)
    flow.keepEditing()
    #expect(editor.document?.name == "Draft")
    #expect(editor.entries.count == entryCount)
    #expect(flow.request(.capture, editor: editor, isApplying: false) == nil)
    guard case .capture? = flow.discardDraft() else { Issue.record("Expected confirmed capture"); return }
    SavedLayoutQuickCapture.save(applier: h.applier, editor: editor, displayID: h.system.mainDisplay.id, replacingDraft: true)
    #expect(editor.document?.name == "This app")
    #expect(editor.url != nil)
    #expect(!editor.isDirty)
    if let previousURL { #expect(try editor.files.read(previousURL) == previousBytes) }
    #expect(h.commits.isEmpty)
}

@Test(.appTestApplication) @MainActor func savedLayoutQuickCaptureFailureKeepsDraftAndWritesNoFile() {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    h.system.windows[0].frame = .init(x: 100_000, y: 100_000, width: 100, height: 100)
    let editor = SavedLayoutEditor(files: .init(directory: h.directory))
    editor.newLayout()
    let source = editor.draft.source
    let message = SavedLayoutQuickCapture.save(applier: h.applier, editor: editor, displayID: h.system.mainDisplay.id)
    #expect(message.contains("outside this display"))
    #expect(editor.draft.source == source)
    #expect(editor.entries.isEmpty)
}

/// A rolled-back three-pane run must not count a pending click as skipped.

/// A pending candidate survives temporary placement blocks; its badge explains each one.

/// Seeded random Apply runs against the fake window system. Every run must keep its counts
/// consistent, place each window at most once, and leave frames unchanged when it reports a rollback.
@Test(.appTestApplication) @MainActor func savedLayoutRandomApplyKeepsCountsAndRestoresFramesOnRollback() async {
    struct Generator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
        mutating func chance(_ p: Double) -> Bool { Double(next() >> 11) / Double(1 << 53) < p }
        mutating func pick<T>(_ values: [T]) -> T { values[int(0...(values.count - 1))] }
    }
    let bundles = ["com.example.Editor", "com.apple.Safari", "com.example.Notes", "com.example.Missing"]
    for seed in 0..<250 {
        var g = Generator(state: UInt64(seed) &+ 77)
        let h = ApplyHarness()
        defer { h.close() }
        let slotCount = g.int(1...4)
        let slots = (0..<slotCount).map { SavedLayoutSlot(id: "s\($0)", bundleID: g.pick(bundles)) }
        let layout: SavedLayoutNode = slotCount == 1 ? .slot("s0")
            : .split(axis: g.pick([.vertical, .horizontal]), ratios: Array(repeating: 1 / Double(slotCount), count: slotCount - 1)
                + [1 - Double(slotCount - 1) / Double(slotCount)], children: slots.map { .slot($0.id) })
        let document = SavedLayoutDocument(name: "Stress", mode: .bento, layout: layout, slots: slots)
        var serial = 0
        for bundle in bundles.dropLast() {
            for _ in 0..<g.int(0...2) {
                serial += 1
                h.addWindow(bundle, id: "w\(serial)", pid: Int32(40 + serial), desktop: g.chance(0.2) ? 3 : nil)
                h.system.windows[h.system.windows.count - 1].frame = .init(x: Double(20 * serial), y: Double(30 + 10 * serial),
                                                                          width: 500, height: 400)
            }
        }
        h.applier.application = { id in id == "com.example.Missing" ? nil
            : .init(bundleIdentifier: id, name: id, url: URL(fileURLWithPath: "/fixture/\(id).app")) }
        if g.chance(0.3) { h.system.newWindowRequestResult = .requested }
        // Events during Apply: a refused commit, a refused frame, a window that closes, or a desktop change.
        let event = g.int(0...5)
        switch event {
        case 1: h.refusedCommit = true
        case 2: if let id = h.system.windows.first?.id { h.system.ignoredFrameWriteWindowIDs = [id] }
        case 3: h.onCommit = { if !h.system.windows.isEmpty { h.system.windows.removeFirst() } }
        case 4: h.onCommit = { h.arrive(2) }
        case 5: h.onCommit = { h.generation += 1 }
        default: break
        }
        let before = Dictionary(uniqueKeysWithValues: h.system.windows.map { ($0.id, $0.frame) })
        let result = await h.applier.apply(document)
        let context = "seed \(seed) event \(event) slots \(slots.map(\.prefer)) issues \(result.issues.map(\.message))"
        let threw = result.placed == 0 && result.unplaced == 0 && !result.issues.isEmpty
        if !threw {
            #expect(result.placed + result.unplaced == slotCount, "\(context): \(result.placed) + \(result.unplaced)")
            #expect(result.placedSlots.count == result.placed, "\(context)")
            #expect(result.slots.count == slotCount, "\(context)")
        }
        if case let .bento(state)? = h.sessions[h.system.mainDisplay.id] {
            let ids = state.root?.windowIDs ?? []
            #expect(Set(ids).count == ids.count, "\(context): a window holds two panes")
        }
        if result.issues.contains(where: { $0.message.contains("Nothing was moved") }) || threw && h.commits.isEmpty {
            for window in h.system.windows {
                guard let frame = before[window.id] else { continue }
                #expect(window.frame.approximatelyEquals(frame, tolerance: 2), "\(context): \(window.id) moved")
            }
        }
    }
}

@Test(.appTestApplication, arguments: [LayoutMode.bento, .tabbed]) @MainActor
func savedLayoutFlowRepeatedAppsAndFloatStayIdempotent(mode: LayoutMode) async {
    let h = ApplyHarness()
    defer { h.close() }
    let app = "com.example.Editor"
    h.addWindow(app, id: "z-existing", pid: 99)
    h.addWindow(app, id: "other-existing", pid: 99)
    h.addWindow(app, id: "float-existing", pid: 99)
    h.system.newWindowRequestResult = .requested
    var number = 0
    h.system.onNewWindowPreflight = { number += 1; h.addWindow(app, id: "arrival-\(number)", pid: 99) }
    let doc = SavedLayoutDocument(name: "Repeated and floating", mode: mode,
        layout: .split(axis: .vertical, ratios: [0.5, 0.5],
            children: mode == .bento ? [.slot("a"), .slot("b")] : [.group("left"), .group("right")]),
        slots: ["a", "b", "float"].map { .init(id: $0, bundleID: app) },
        groups: mode == .tabbed ? [.init(id: "left", slots: ["a"], selected: "a"), .init(id: "right", slots: ["b"], selected: "b")] : [],
        floats: [.init(slot: "float", rect: .init(x: 0.6, y: 0.6, width: 0.3, height: 0.3))])
    let first = await h.applier.apply(doc)
    #expect(first.placed == 3)
    let commits = h.commits.count
    var feedback = 0
    h.applier.feedback = { _ in feedback += 1 }
    let second = await h.applier.apply(doc)
    #expect(second.placed == 3)
    #expect(h.system.newWindowRequests.isEmpty)
    #expect(h.commits.count == commits)
    #expect(feedback == 1)
    _ = await h.applier.apply(doc, automatic: true)
    #expect(feedback == 1)
}

@Test(.appTestApplication, arguments: [LayoutMode.bento, .tabbed]) @MainActor
func savedLayoutFlowKeepsRuntimeGeometryAcrossRefresh(mode: LayoutMode) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow(id: "left")
    h.addWindow("com.example.Other", id: "right", pid: 43)
    let model = h.model()
    defer { model.shutdown() }
    model.configuration.tabbedStripPresentation = .autoHide
    model.configuration.bentoInnerGap = 0
    let applier = try #require(model.savedLayoutApplier)
    applier.feedback = { _ in }
    applier.observesKeyboard = false
    let doc = SavedLayoutDocument(name: "Runtime geometry", mode: mode,
        layout: .split(axis: .vertical, ratios: [0.5, 0.5],
            children: mode == .bento ? [.slot("a"), .slot("b")] : [.group("left"), .group("right")]),
        slots: [.init(id: "a", bundleID: "com.example.Editor"), .init(id: "b", bundleID: "com.example.Other")],
        groups: mode == .tabbed ? [.init(id: "left", slots: ["a"], selected: "a"), .init(id: "right", slots: ["b"], selected: "b")] : [],
        paneGap: 8)
    let result = await applier.apply(doc)
    #expect(result.placed == 2)
    if mode == .tabbed {
        #expect(h.system.windows[0].frame.minY == h.system.mainDisplay.visibleFrame.minY + 6)
    }
    let frames = h.system.windows.map(\.frame)
    model.watchdog()
    let eventHandler = try #require(h.system.eventHandler)
    eventHandler(.init(kind: .resized, windowID: h.system.windows[0].id, processIdentifier: 42))
    let eventTask = try #require(model.windowEventTask)
    await eventTask.value
    for task in Array(model.settlementTasks.values) { await task.value }
    try await waitForSavedLayoutState("The injected frame event did not finish settling.") {
        model.windowEventTask == nil && model.settlementTasks.isEmpty
    }
    #expect(model.windowEventTask == nil && model.settlementTasks.isEmpty)
    #expect(h.system.windows.map(\.frame) == frames)
    var feedback = 0
    applier.feedback = { _ in feedback += 1 }
    _ = await applier.apply(doc)
    #expect(h.system.windows.map(\.frame) == frames)
    #expect(feedback == 1)
    if mode == .bento {
        model.updateConfiguration { $0.bentoInnerGap = 4 }
        #expect(await waitFor {
            let frames = h.system.windows.map(\.frame).sorted { $0.minX < $1.minX }
            return abs(frames[1].minX - frames[0].maxX - 4) < 0.01
        })
    }
}

@Test(.appTestApplication, .timeLimit(.minutes(1)), arguments: ["success", "failure", "timeout", "cancel", "expired"]) @MainActor
func savedLayoutReopenCompletionHasOneBoundedResult(ending: String) async {
    var reply: (@MainActor (NSRunningApplication?, (any Error)?) -> Void)?
    var dispatched = false
    var waited: [TimeInterval] = []
    let clock = ManualClock()
    let (dispatches, dispatchedSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    defer { dispatchedSignal.finish() }
    let request = Task { @MainActor in
        try await ApplicationReopenCompletion.open(timeout: ending == "expired" ? 0 : 0.04, wait: { seconds in
            waited.append(seconds)
            try await clock.sleep(for: .seconds(seconds))
        }) { callback in
            dispatched = true
            dispatchedSignal.yield()
            reply = callback
            if ending == "success" { callback(.current, nil) }
            if ending == "failure" { callback(nil, CocoaError(.executableNotLoadable)) }
        }
    }
    if ending != "expired" {
        var iterator = dispatches.makeAsyncIterator()
        _ = await iterator.next()
    }
    if ending == "timeout" {
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .milliseconds(40))
    }
    if ending == "cancel" { request.cancel() }
    do {
        let application = try await request.value
        #expect(ending == "success")
        #expect(application.processIdentifier == NSRunningApplication.current.processIdentifier)
    } catch { #expect(ending != "success") }
    if ending == "timeout" { #expect(waited == [0.04]) }
    #expect(dispatched == (ending != "expired"))
    // A late workspace reply cannot resume a finished or timed-out request twice.
    reply?(.current, nil)
    reply?(nil, CocoaError(.executableNotLoadable))
}

@Test(.appTestApplication, arguments: [LayoutMode.manual, .bento, .tabbed]) @MainActor
func savedLayoutVisibleExistingWindowMovesAndUndoRestoresItsExactSource(mode: LayoutMode) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    let source = DisplaySnapshot(id: .init(rawValue: "source"),
        frame: .init(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: .init(x: 1000, y: 0, width: 1000, height: 800), isMain: false)
    h.system.availableDisplays.append(source)
    h.system.desktopObservation?.currentSpaceByDisplay[source.id] = h.space(2)
    let id = WindowID(rawValue: "existing-on-source")
    let original = BTRect(x: 1137, y: 123, width: 451, height: 327)
    h.system.windows = [.init(id: id, processIdentifier: 42, bundleIdentifier: "com.example.Editor", frame: original, displayID: source.id)]
    h.system.desktopObservation?.windowMembership[id] = [h.space(2)]
    h.system.onFrameWrite = { _, frame in
        h.system.desktopObservation?.windowMembership[id] = [frame.midX >= 1000 ? h.space(2) : h.space(1)]
    }
    let model = h.model()
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false; applier.application = h.applier.application

    let document = mode == .manual
        ? SavedLayoutDocument(name: "Test", mode: .manual, slots: [.init(id: "slot", bundleID: "com.example.Editor")],
            windows: [.init(slot: "slot", rect: .init(x: 0.1, y: 0.1, width: 0.7, height: 0.7))])
        : h.document(mode: mode)
    let result = await applier.apply(document, displayID: h.system.mainDisplay.id)
    #expect(result.placed == 1)
    guard result.placed == 1 else { return }
    #expect(h.system.windows[0].displayID == h.system.mainDisplay.id)
    #expect(h.system.newWindowRequests.isEmpty)
    let writes = h.system.frameWriteCounts[id]
    _ = await applier.apply(document, displayID: h.system.mainDisplay.id)
    #expect(h.system.frameWriteCounts[id] == writes)
    #expect(h.system.newWindowRequests.isEmpty)
    h.system.desktopObservation?.currentSpaceByDisplay[source.id] = h.space(3)
    await applier.undoLastApply()
    #expect(applier.canUndo)
    #expect(h.system.frameWriteCounts[id] == writes)
    h.system.desktopObservation?.currentSpaceByDisplay[source.id] = h.space(2)
    await applier.undoLastApply()
    #expect(h.system.windows[0].displayID == source.id)
    #expect(h.system.windows[0].frame == original)
    #expect(!applier.canUndo)
}

@Test(.appTestApplication, arguments: ["unknown", "multiple", "hidden", "minimized", "fullscreen", "reserved", "pane", "tabs", "automatic", "busy", "suspended"])
@MainActor func savedLayoutVisibleReuseExcludesUnsafeSources(reason: String) async {
    let h = ApplyHarness()
    defer { h.close() }
    let source = DisplaySnapshot(id: .init(rawValue: "source"), frame: .init(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: .init(x: 1000, y: 0, width: 1000, height: 800), isMain: false)
    let id = WindowID(rawValue: "source-window")
    let original = BTRect(x: 1120, y: 80, width: 450, height: 330)
    h.system.availableDisplays.append(source)
    h.system.desktopObservation?.currentSpaceByDisplay[source.id] = h.space(2)
    h.system.windows = [.init(id: id, processIdentifier: 42, bundleIdentifier: "com.example.Editor", frame: original,
        displayID: source.id, isMinimized: reason == "minimized", isFullScreen: reason == "fullscreen")]
    h.system.desktopObservation?.windowMembership[id] = reason == "unknown" ? [] : reason == "multiple" ? [h.space(1), h.space(2)] : [h.space(reason == "hidden" ? 3 : 2)]
    h.applier.snapshot = {
        var state = h.snapshot()
        state.displays.append(source); state.windows = h.system.windows
        state.readyDisplays.insert(source.id)
        if reason == "busy" { state.readyDisplays.remove(source.id) }
        if reason == "suspended" { state.suspendedDisplays.insert(source.id) }
        if reason == "pane" { state.sessions[source.id] = .bento(.init(root: .leaf(id))) }
        if reason == "tabs" {
            state.sessions[source.id] = .tabbed(TabbedLayoutState(adopting: .init(root: .leaf(id)))!)
        }
        return state
    }
    h.applier.reservesOtherOwnerWindow = { _ in reason == "reserved" }
    let result = await h.applier.apply(h.document(), automatic: reason == "automatic")
    #expect(result.placed == 0)
    #expect(h.system.requestedFrames[id] == nil)
    #expect(h.system.windows[0].frame == original)
    #expect(h.system.newWindowRequests.isEmpty)
}

@Test(.appTestApplication) @MainActor func savedLayoutVisibleMoveAndLocalPlacementShareOneUndo() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    let source = DisplaySnapshot(id: .init(rawValue: "source"), frame: .init(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: .init(x: 1000, y: 0, width: 1000, height: 800), isMain: false)
    h.system.availableDisplays.append(source)
    h.system.desktopObservation?.currentSpaceByDisplay[source.id] = h.space(2)
    h.addWindow("com.example.Browser", id: "local", pid: 43)
    let localFrame = h.system.windows[0].frame
    let moved = WindowID(rawValue: "moved")
    let original = BTRect(x: 1123, y: 117, width: 450, height: 330)
    h.system.windows.append(.init(id: moved, processIdentifier: 42, bundleIdentifier: "com.example.Editor", frame: original, displayID: source.id))
    h.system.desktopObservation?.windowMembership[moved] = [h.space(2)]
    h.system.onFrameWrite = { id, frame in h.system.desktopObservation?.windowMembership[id] = [frame.midX >= 1000 ? h.space(2) : h.space(1)] }
    let model = h.model()
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false; applier.application = h.applier.application

    let doc = SavedLayoutDocument(name: "Mixed", mode: .manual,
        slots: [.init(id: "moved", bundleID: "com.example.Editor"), .init(id: "local", bundleID: "com.example.Browser"), .init(id: "later", bundleID: "com.example.Later")],
        windows: ["moved", "local", "later"].enumerated().map { .init(slot: $0.element,
            rect: .init(x: Double($0.offset) / 3, y: 0, width: 1.0 / 3, height: 1)) })
    let first = await applier.apply(doc, displayID: h.system.mainDisplay.id)
    #expect(first.placed == 2)
    #expect(applier.lastRun?.result.slots["moved"] == .placed)
    #expect(applier.canUndo)
    #expect(h.system.newWindowRequests.isEmpty)
    await applier.undoLastApply()
    #expect(h.system.windows.first { $0.id == moved }?.frame == original)
    #expect(h.system.windows.first { $0.id == moved }?.displayID == source.id)
    #expect(h.system.windows.first { $0.id.rawValue == "local" }?.frame == localFrame)
    #expect(!applier.canUndo)
}

@Test(.appTestApplication) @MainActor func savedLayoutTargetWindowsWinBeforeForeignRuntimeIDOrder() async {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow(id: "z-local")
    let source = DisplaySnapshot(id: .init(rawValue: "source"), frame: .init(x: 1000, y: 0, width: 1000, height: 800),
        visibleFrame: .init(x: 1000, y: 0, width: 1000, height: 800), isMain: false)
    h.system.desktopObservation?.currentSpaceByDisplay[source.id] = h.space(2)
    let id = WindowID(rawValue: "a-foreign")
    h.system.windows.append(.init(id: id, processIdentifier: 43, bundleIdentifier: "com.example.Editor",
        frame: .init(x: 1100, y: 100, width: 450, height: 330), displayID: source.id))
    h.system.desktopObservation?.windowMembership[id] = [h.space(2)]
    h.applier.snapshot = { var state = h.snapshot();state.displays.append(source);state.windows = h.system.windows;state.readyDisplays.insert(source.id);return state }
    let result = await h.applier.apply(h.document())
    #expect(result.placed == 1)
    #expect(h.system.requestedFrames[WindowID(rawValue: "z-local")] != nil)
    #expect(h.system.requestedFrames[id] == nil)
}

/// The request ends before the user supplies a document; the same run must keep collecting.

@Test(.appTestApplication, arguments: ["local", "several", "foreign", "hidden", "notInstalled", "foreignPane"])
@MainActor func savedLayoutPreviewAndApplyHaveTheSameOutcome(kind: String) async throws {
    let h = ApplyHarness(); defer { h.close() }
    let app = "com.example.Editor"
    let doc = h.document(app)
    h.applier.application = { id in kind == "notInstalled" ? nil : .init(bundleIdentifier: id, name: "Editor", url: URL(filePath: "/fixture/Editor.app")) }
    if ["local", "several"].contains(kind) { h.addWindow(app, id: "one") }
    if kind == "several" { h.addWindow(app, id: "two") }
    if kind == "hidden" { h.addWindow(app, id: "hidden", desktop: 2) }
    if kind == "foreign" || kind == "foreignPane" {
        let remote = DisplaySnapshot(id: .init(rawValue: "remote"), frame: .init(x: 2000, y: 0, width: 1000, height: 800),
            visibleFrame: .init(x: 2000, y: 0, width: 1000, height: 800))
        h.system.availableDisplays.append(remote)
        h.addWindow(app, id: "foreign", pid: 42)
        h.system.windows[0].displayID = remote.id
        h.system.windows[0].frame.origin.x = 2100
        h.applier.snapshot = {
            var state = h.snapshot(); state.displays.append(remote)
            state.observation.currentSpaceByDisplay[remote.id] = h.space(1)
            state.readyDisplays.insert(remote.id)
            if kind == "foreignPane" { state.sessions[remote.id] = .bento(.init(root: .leaf(.init(rawValue: "foreign")))) }
            return state
        }
    }
    let original = h.system.windows.map(\.frame)
    let preview = try h.applier.preview(doc)
    #expect(preview.problem == nil)
    let row = try #require(preview.rows.first)
    let line = row.outcome(screenName: { _ in "Studio Display" })
    #expect(h.system.frameWriteCounts.isEmpty && h.system.newWindowRequests.isEmpty)
    let result = await h.applier.apply(doc)
    switch kind {
    case "local": #expect(line == "Uses its open window"); #expect(result.placed == 1)
    case "several": #expect(line == "2 windows · nearest is used"); #expect(result.placed == 1)
    case "foreign": #expect(line == "Moves from Studio Display"); #expect(result.movedSlots == ["slot"])
    case "hidden", "foreignPane":
        #expect(line == "Only on another desktop"); #expect(result.placed == 0)
        #expect(h.system.windows.map(\.frame) == original)
    default: #expect(line == "Not installed"); #expect(result.placed == 0)
    }
    if case let .matched(window) = row.status, result.placed > 0 {
        #expect(h.system.frameWriteCounts[window.id, default: 0] > 0)
    }
}

@Test(.appTestApplication) @MainActor func savedLayoutRecordsCommittedFramesAndUndoRestoresThePreviousHints() async throws {
    let h = ApplyHarness(); defer { h.close() }
    h.addWindow(id: "original")
    let editor = SavedLayoutEditor(files: .init(directory: h.directory))
    editor.newLayout(); editor.edit { $0 = h.document() }; #expect(editor.save())
    let context = try #require(editor.positionContext)
    let previous = ["slot": NormalizedRect(x: 0.2, y: 0.1, width: 0.4, height: 0.5)]
    context.store.set(previous, for: context.file)
    _ = await h.applier.apply(h.document(), positions: context)
    #expect(context.store.frames(for: context.file)["slot"] == .init(x: 0, y: 0, width: 1, height: 1))
    #expect(h.applier.canUndo)
    await h.applier.undoLastApply()
    #expect(context.store.frames(for: context.file) == previous)
    let payload = try String(contentsOf: context.store.url, encoding: .utf8)
    #expect(!payload.contains("original"))
}

@Test(.appTestApplication) @MainActor func savedLayoutFreshApplierUsesPersistedPostCommitSizeInsteadOfSavedSize() async throws {
    let h = ApplyHarness(); defer { h.close() }
    h.addWindow(id: "original"); h.system.windows[0].frame = .init(x: 50, y: 0, width: 500, height: 300)
    h.system.windows[0].constraints.isResizable = false
    let doc = SavedLayoutDocument(name: "Sized", mode: .manual,
        slots: [.init(id: "slot", bundleID: "com.example.Editor")],
        windows: [.init(slot: "slot", rect: .init(x: 0, y: 0, width: 0.3, height: 0.375))])
    let editor = SavedLayoutEditor(files: .init(directory: h.directory))
    editor.newLayout(); editor.edit { $0 = doc }; #expect(editor.save())
    let context = try #require(editor.positionContext)
    _ = await h.applier.apply(doc, positions: context)
    #expect(context.store.frames(for: context.file)["slot"]?.width == 0.5)
    let next = ApplyHarness(); defer { next.close() }
    next.addWindow(id: "near-saved"); next.addWindow(id: "near-history")
    next.system.windows[0].frame = .init(x: 100, y: 0, width: 100, height: 300)
    next.system.windows[1].frame = .init(x: 200, y: 0, width: 100, height: 300)
    let without = try next.applier.preview(doc)
    let with = try next.applier.preview(doc, positions: .init(file: context.file, store: .init(files: editor.files)))
    guard case let .matched(saved)? = without.rows.first?.status, case let .matched(history)? = with.rows.first?.status else {
        Issue.record("Expected matching windows"); return
    }
    #expect(saved.id.rawValue == "near-saved")
    #expect(history.id.rawValue == "near-history")
    _ = await next.applier.apply(doc, positions: context)
    #expect(next.system.frameWriteCounts[history.id, default: 0] > 0)
    let newer = context.store.frames(for: context.file)
    await h.applier.undoLastApply()
    #expect(context.store.frames(for: context.file) == newer)
}

@Test(.appTestApplication) @MainActor func savedLayoutSettlementKeepsCapturedFrameEventsForItsKnownWindow() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let oldID = h.system.windows[0].id
    let delivery = CapturedFrameDelivery(system: h.system)
    let id = h.system.windows[0].id
    let membership = h.system.desktopObservation?.windowMembership.removeValue(forKey: oldID)
    h.system.desktopObservation?.windowMembership[id] = membership
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                                  system: h.system, startRuntime: false)
    defer { h.system.onFrameWrite = nil; delivery.onDelivery = nil; model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    var bufferedDuringApply = false
    delivery.onDelivery = { event in
        if applier.ownedDisplayID != nil { bufferedDuringApply = pendingCapturedFrameIDs(model).contains(id) }
    }
    h.system.onFrameWrite = { windowID, _ in delivery.send(.resized, for: windowID) }
    let result = await applier.apply(h.document())
    #expect(result.issues.isEmpty)
    #expect(result.placed == 1)
    #expect(delivery.delivered.contains(id))
    #expect(bufferedDuringApply)
}

@Test(.appTestApplication) @MainActor func savedLayoutStartingRefusesApplyAndResetAndKeepsExactUndo() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    let before = h.system.windows
    let document = h.document()
    let session = SavedLayoutApplySession(applier: h.applier)
    session.apply(document: document)
    // The production start callback reserves the run synchronously, before its task executes.
    #expect(h.applier.isApplying && h.applier.isBusy && !h.applier.isRunning)
    if case .applying = session.phase {} else { Issue.record("Expected Applying during the handoff") }
    #expect(session.run == nil)
    var other = document; other.name = "Other"
    session.apply(document: other)
    #expect(session.problem == SavedLayoutApplier.applyingBusy)
    session.reset()
    #expect(session.problem == SavedLayoutApplier.applyingBusy)
    #expect(session.preview?.document == document)
    try await waitForSavedLayoutState("The real Apply did not finish startup and publish its result.") {
        !h.applier.isBusy && session.run != nil
    }
    #expect(session.run?.layoutName == document.name)
    #expect(session.problem == nil)
    #expect(h.commits == [1])
    #expect(h.system.windows[0].frame != before[0].frame)
    #expect(session.canUndo)
    session.undo()
    try await waitForSavedLayoutState("Undo did not restore the starting frames.") {
        !h.applier.isBusy && !h.applier.canUndo
    }
    #expect(h.system.windows.map(\.id) == before.map(\.id))
    #expect(h.system.windows.map(\.frame) == before.map(\.frame))
    #expect(h.system.windows.map(\.displayID) == before.map(\.displayID))
    session.reset()
    if case .idle = session.phase {} else { Issue.record("Expected reset after startup") }
}

@Test(.appTestApplication, arguments: [LayoutMode.bento, .tabbed]) @MainActor
func savedLayoutV2ExtraMembershipSurvivesModelCommit(mode: LayoutMode) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow("com.example.Editor", id: "primary")
    h.addWindow("com.example.Extra", id: "extra")
    let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
                                   system: h.system, startRuntime: false)
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    var document = h.document(mode: mode)
    if mode == .bento { document.extraWindows = .addAsPanes }
    let result = await applier.apply(document)
    #expect(result.issues.isEmpty)
    let store = try #require(Mirror(reflecting: model).children.first {
        $0.label?.hasSuffix("sessionStore") == true
    }?.value as? LayoutSessionStore)
    let session = try #require(store.sessions.values.first { $0.displayID == h.system.mainDisplay.id })
    let extra = WindowID(rawValue: "extra")
    if mode == .tabbed {
        let state = try #require(session.tabbedState)
        #expect(state.pane(containing: extra)?.tabs.contains(WindowID(rawValue: "primary")) == true)
        #expect(!state.floatingWindowIDs.contains(extra))
    } else {
        #expect(session.bentoState.root?.windowIDs.contains(extra) == true)
        #expect(!session.bentoState.floatingWindowIDs.contains(extra))
    }
}

@Test(.appTestApplication) @MainActor func savedLayoutV2FrontmostFillThroughModel() async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow("com.example.Back", id: "a-back")
    h.addWindow("com.example.Front", id: "z-front", pid: 43)
    h.system.stack = h.system.windows.reversed().map { .init(windowID: $0.id, frame: $0.frame) }
    let before = h.system.windows.map(\.frame)
    let model = h.model()
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false

    let document = SavedLayoutDocument(name: "Shape", mode: .bento,
        layout: .split(axis: .vertical, ratios: [0.7, 0.3], children: [.slot("large"), .slot("small")]),
        slots: [.init(id: "large"), .init(id: "small")])
    await applier.prepareAppGroups()
    let preview = try applier.preview(document)
    let result = await applier.apply(document)
    #expect(preview.plan?.assignments == applier.lastPlan?.assignments)
    #expect(result.placed == 2)
    #expect(h.system.windows.first { $0.id.rawValue == "z-front" }?.frame.size.width == 700)
    let writes = h.system.frameWriteCounts
    _ = await applier.apply(document)
    #expect(h.system.frameWriteCounts == writes)
    await applier.undoLastApply()
    #expect(h.system.windows.map(\.frame) == before)
    #expect(h.system.newWindowRequests.isEmpty)
}

@Test(.appTestApplication, arguments: [LayoutMode.bento, .tabbed]) @MainActor
func savedLayoutApplyHereExplainsWhyTheOnlyWindowWillFloat(mode: LayoutMode) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    h.system.windows[0].constraints.minimumSize = BTSize(width: 300, height: 900)
    let target = SavedLayoutDesktop(displayID: h.system.mainDisplay.id, spaceID: h.space(1))
    let layout = h.document(mode: mode)
    let preview = try h.applier.preview(layout, displayID: target.displayID, reviewing: target)
    let prompt = try #require(preview.confirmation())
    #expect(prompt.canSubmit && prompt.detail.contains("float"))
    let row = try #require(preview.rows.first)
    #expect(row.outcome(screenName: { _ in "Display" }).contains("float"))
    let result = await h.applier.apply(layout, displayID: target.displayID, requiring: target, reviewed: preview.review)
    #expect(result.placed == 0 && result.issues.contains { $0.message.contains("floats") })
    #expect(h.sessions[target.displayID]?.mode == mode)
}

/// A waiting capture can visit its original desktop. Escape brings the user back unless they went on again.
@Test(.appTestApplication, arguments: [false, true]) @MainActor
func savedLayoutCancelledVisitReturnsOnlyWhileTheChosenDesktopShows(theUserMovedOn: Bool) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    let display = h.system.mainDisplay.id
    let target = SavedLayoutDesktop(displayID: display, spaceID: h.space(2))
    var key: ((UInt16) -> Void)?
    var captured = false, cancelled = false, endedFocus = false
    var returns: [NativeSpaceID] = []
    h.applier.observesKeyboard = true
    h.applier.observeKeyDown = { key = $0; return { key = nil } }
    h.applier.goTo = { [unowned h] owner, _ in
        #expect(owner == target)
        h.arrive(2)
        key?(53)
        if theUserMovedOn { h.arrive(3) }
    }
    h.applier.goBack = { [unowned h] owner in
        returns.append(owner.spaceID)
        h.arrive(1)
    }
    h.applier.endFocusMode = { _ in endedFocus = true }
    h.applier.captureAfterFocus(on: display, at: target, comesBack: true, refused: {
        cancelled = $0 is CancellationError
    }) { captured = true }
    try await waitForSavedLayoutState("A cancelled visit did not finish.") { !h.applier.isBusy }
    #expect(cancelled && !captured && !endedFocus && key == nil)
    #expect(returns == (theUserMovedOn ? [] : [h.space(1)]))
    #expect(h.current == (theUserMovedOn ? 3 : 1))
}

extension SavedLayoutGatheringTests {
    /// The Desktop Bar only proposed opening Notes. Mail closes or the layout
    /// changes after the preview. Neither change permits launching another app.
    /// Changing tabs still needs the original window before Apply can ask for an extra one.
    @Test(arguments: ["closed during Apply", "changed file", "expected fallback", "moved tab closed during Apply"])
    func applyHereKeepsTheConfirmedApps(_ change: String) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        let mail = w.add("Mail", on: 1)
        await w.tour()
        w.launcher.quit = ["com.example.Notes", "com.example.Pages"]
        w.launcher.opens = { [unowned w] app in
            if app == "com.example.Notes" {
                w.launcher.quit.insert(app)
                if change == "moved tab closed during Apply" {
                    w.remove(mail)
                    w.launcher.quit.insert("com.example.Mail")
                    w.open("Notes")
                } else if change == "closed during Apply" {
                    w.remove(mail)
                    w.launcher.quit.insert("com.example.Mail")
                }
            } else { w.open(String(app.split(separator: ".").last!)) }
        }
        w.runtime.applyActions = { [unowned w] in w.actions }
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        var doc = DesktopWorld.columns("Mail|Pages", change == "expected fallback" ? "Notes|Mail" : "Notes")
        if change == "moved tab closed during Apply" {
            // Two tabs of one pane. The first prefers Mail then Notes, so the only Mail window goes to the second.
            doc = DesktopWorld.panes(["Mail", "Notes"])
            doc.slots[0].prefer.append(.app("com.example.Notes"))
            doc.slots[1].prefer = [.app("com.example.Mail")]
        }
        let files = w.model.savedLayoutActions.files, data = try SavedLayoutValidator.encode(doc)
        let file = try files.create(data)
        w.model.savedLayoutActions.refresh()
        let target = try #require(w.model.shownDesktop(on: w.screen.id))
        let applier = try #require(w.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let preview = try applier.preview(doc, displayID: w.screen.id, reviewing: target)
        try #require(preview.confirmation() != nil && preview.steps.joined().contains("Notes"))
        if change == "moved tab closed during Apply" {
            #expect(preview.steps.joined().contains("Mail for another window"))
            #expect(preview.reviewForApply(endingFocus: false)?.requiredOpenWindows["com.example.mail"] == 1)
        }
        #expect(preview.steps.joined().contains("Pages") == (change == "expected fallback"))
        if change == "changed file" {
            try files.save(SavedLayoutValidator.encode(DesktopWorld.columns("Mail", "Pages")), to: file, expected: data)
        }
        let accepted = w.model.applySavedLayoutAction(file.lastPathComponent, on: target, reviewed: preview.reviewForApply(endingFocus: false))
        await w.finishCommand()
        #expect(accepted == (change != "changed file"))
        let expected = change == "expected fallback" ? ["Notes", "Pages"] : change == "changed file" ? [] : ["Notes"]
        #expect(w.launcher.launches == expected.map { "com.example." + $0 })
        #expect(expected.allSatisfy(preview.steps.joined().contains), "\(preview.steps)")
        #expect(w.newWindows.isEmpty)
    }

    /// Notes quits without a window. A pane that already has a window can then give it up and open another of its
    /// apps, or its window on another display can fail to move. The confirmation names those apps too, and no app
    /// that cannot take part.
    @Test(arguments: [
        (panes: ["Mail|Pages", "Notes|Mail"], away: false, launches: ["Notes", "Pages"], named: ["Mail", "Notes", "Pages"]),
        (panes: ["Mail|Music", "Music|Film|Pages", "Notes|Mail"], away: false, launches: ["Notes", "Pages"],
         named: ["Mail", "Music", "Notes", "Pages"]),
        (panes: ["Mail|Pages", "Notes"], away: false, launches: ["Notes"], named: ["Notes"]),
        (panes: ["Mail|Pages", "Notes"], away: true, launches: ["Notes", "Pages"], named: ["Notes", "Pages"])
    ])
    func theConfirmationNamesEveryAppThatCanOpen(panes: [String], away: Bool, launches: [String],
                                                 named: [String]) async throws {
        let w = try DesktopWorld(mode: .manual, twoDisplays: away)
        defer { w.close() }
        let mail = w.add("Mail", on: away ? 5 : 1)
        if panes.count == 3 { w.add("Music", on: 1) }
        await w.tour()
        w.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Film")
        w.launcher.quit = ["com.example.Notes", "com.example.Pages", "com.example.Film"]
        w.launcher.opens = { [unowned w] app in
            if app == "com.example.Notes" { w.launcher.quit.insert(app) }
            else { w.open(String(app.split(separator: ".").last!)) }
        }
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        let applier = try #require(w.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let document = panes.count == 3 ? DesktopWorld.columns(panes[0], panes[1], panes[2]) : DesktopWorld.columns(panes[0], panes[1])
        let preview = try applier.preview(document, displayID: w.screen.id, reviewing: w.model.shownDesktop(on: w.screen.id))
        try #require(preview.confirmation() != nil && w.launcher.launches.isEmpty)
        // The window on the other display does not move when Apply asks.
        if away { w.system.ignoredFrameWriteWindowIDs = [mail] }
        let text = preview.steps.joined(separator: " ")
        #expect(["Film", "Mail", "Music", "Notes", "Pages"].filter(text.contains) == named, "\(preview.steps)")
        _ = try await w.apply(document, named: true)
        #expect(w.launcher.launches == launches.map { "com.example." + $0 })
    }
}

extension SavedLayoutGatheringTests {
    /// Mail is on the other display, and Pages is preferred for its pane. The dialog says that Mail may still move,
    /// and when it does, Apply only moves the window. It does not open Mail for that pane.
    @Test(arguments: [
        (second: "Notes", refuses: "Pages", says: "If Pages ", mailEnds: UInt64(1)),
        (second: "Notes", refuses: nil, says: "If Pages ", mailEnds: 5),
        // Either of two apps can leave Mail needed.
        (second: "Writer|Mail", refuses: "Writer", says: "If an app ", mailEnds: 1),
        // The dialog already brings Mail to the other pane.
        (second: "Notes|Mail", refuses: nil, says: "Brings Mail to this desktop, possibly from ", mailEnds: 1)
    ] as [(String, String?, String, UInt64)])
    func theConfirmationSaysWhenAWindowMayMove(second: String, refuses: String?, says: String, mailEnds: UInt64) async throws {
        let w = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { w.close() }
        let mail = w.add("Mail", on: 5), pages = w.add("Pages", on: 2), writer = w.add("Writer", on: 3)
        await w.tour()
        w.launcher.quit = ["com.example.Notes"]
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        w.runtime.applyActions = { [unowned w] in w.actions }
        let applier = try #require(w.model.savedLayoutApplier)
        let read = applier.snapshot
        applier.snapshot = { [unowned w] in var state = try read(); state.knownWindows = w.system.windows; return state }
        await applier.prepareAppGroups()
        let document = DesktopWorld.columns("Pages|Mail", second)
        let desktop = try #require(w.model.shownDesktop(on: w.screen.id))
        let preview = try applier.preview(document, displayID: w.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        try #require(approval.transfers[mail] != nil && preview.confirmationDiagram?.moves.isEmpty == true)
        // The first pane names Mail too. When the only Mail window goes to the second pane, or that pane
        // can ask Mail itself, the dialog says that Mail may be asked for a window.
        #expect(approval.gatheringApps?.contains("com.example.mail") == second.contains("Mail"))
        let moves = preview.steps.filter { $0.contains("may move") || $0.contains("possibly from") }
        #expect(moves.count == 1 && moves.allSatisfy { $0.hasPrefix(says) && $0.contains("Mail") }, "\(preview.steps)")

        w.stuck = refuses == "Pages" ? [pages] : refuses == "Writer" ? [writer] : []
        applier.start(document, displayID: w.screen.id, requiring: desktop, reviewed: approval)
        await w.finishCommand()
        #expect(w.place(mail) == mailEnds, "\(applier.message ?? "-")")
        #expect(w.launcher.launches == (second == "Notes" ? ["com.example.Notes"] : []) && w.newWindows.isEmpty)
    }
}

extension SavedLayoutGatheringTests {
    private func otherDisplayWorld() throws -> (DesktopWorld, SavedLayoutApplier) {
        let w = try DesktopWorld(mode: .manual, twoDisplays: true)
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        w.runtime.applyActions = { [unowned w] in w.actions }
        let applier = try #require(w.model.savedLayoutApplier)
        let read = applier.snapshot
        applier.snapshot = { [unowned w] in var state = try read(); state.knownWindows = w.system.windows; return state }
        return (w, applier)
    }

    /// Pages does not leave the other display, so Mail comes from there, although the preview never planned that.
    /// The dialog says that it may. It says nothing for a window that cannot come from another display.
    @Test(arguments: ["other display", "this display", "dialog window"])
    func theConfirmationNamesAWindowThatOnlyAFallbackMoves(_ mail: String) async throws {
        let (w, applier) = try otherDisplayWorld()
        defer { w.close() }
        let pages = w.add("Pages", on: 5), fallback = w.add("Mail", on: mail == "this display" ? 2 : 5)
        await w.tour()
        if mail == "dialog window" { w.edit(fallback) { $0.isFloating = true } }
        w.launcher.quit = ["com.example.Notes"]
        await applier.prepareAppGroups()
        let document = DesktopWorld.columns("Pages|Mail", "Notes")
        let desktop = try #require(w.model.shownDesktop(on: w.screen.id))
        let preview = try applier.preview(document, displayID: w.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        try #require(preview.confirmationDiagram?.moves.map(\.name) == ["Pages"] && !approval.transfers.keys.contains(fallback))
        let lines = preview.steps.filter { $0.contains("may move") }
        #expect(lines.count == (mail == "other display" ? 1 : 0) && lines.allSatisfy { $0.contains("Mail") }, "\(preview.steps)")

        w.system.ignoredFrameWriteWindowIDs = [pages]
        applier.start(document, displayID: w.screen.id, requiring: desktop, reviewed: approval)
        await w.finishCommand()
        #expect(w.place(fallback) == (mail == "other display" ? 1 : mail == "this display" ? 2 : 5), "\(applier.message ?? "-")")
        #expect(w.place(pages) == 5 && w.launcher.launches == ["com.example.Notes"])
    }

    /// One Notes window comes and Notes opens the next one. The words "another window" keep the two apart.
    @Test(arguments: [
        (UInt64(2), ["Brings Notes to this desktop.", "Opens another Notes window."]),
        (5, ["Opens another Notes window."]),
        (nil, ["Opens 2 Notes windows."])
    ] as [(UInt64?, [String])])
    func theConfirmationTellsANewWindowFromOneThatComes(notes: UInt64?, says: [String]) async throws {
        let (w, applier) = try otherDisplayWorld()
        defer { w.close() }
        let window = notes.map { w.add("Notes", on: $0, process: 200) }
        await w.tour()
        if notes == nil { w.launcher.quit = ["com.example.Notes"] }
        await applier.prepareAppGroups()
        let document = DesktopWorld.columns("Notes", "Notes")
        let desktop = try #require(w.model.shownDesktop(on: w.screen.id))
        let preview = try applier.preview(document, displayID: w.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        #expect(preview.steps == says)

        applier.start(document, displayID: w.screen.id, requiring: desktop, reviewed: approval)
        await w.finishCommand()
        #expect(window.map { w.place($0) == 1 } != false && applier.lastRun?.result.placed == 2, "\(applier.message ?? "-")")
        #expect((w.launcher.launches + w.newWindows).count == (notes == nil ? 2 : 1))
    }

    /// Ending Focus mode can change the plan even if the preview has every
    /// window. A fallback move still needs a warning, without a launch.
    @Test(arguments: [false, true]) func focusCanChangeWhichWindowMoves(mailCloses: Bool) async throws {
        let w = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { w.close() }
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        w.runtime.applyActions = { [unowned w] in w.actions }
        let applier = try #require(w.model.savedLayoutApplier)
        let read = applier.snapshot
        applier.snapshot = { [unowned w] in var state = try read(); state.knownWindows = w.system.windows; return state }
        let notes = w.add("Notes", on: 1)
        w.add("Calendar", on: 1)
        let pages = w.add("Pages", on: 5), mail = w.add("Mail", on: 5)
        await w.tour()
        w.model.setActiveMode(.manual, on: w.display(of: 5).id)
        await w.settle()
        await w.startFocusMode(notes)
        try #require(w.model.isInFocusMode(w.screen.id))
        await applier.prepareAppGroups()
        let document = DesktopWorld.columns("Pages|Mail", "Notes")
        let desktop = try #require(w.model.shownDesktop(on: w.screen.id))
        let preview = try applier.preview(document, displayID: w.screen.id, reviewing: desktop)
        try #require(preview.coming.isEmpty && preview.confirmationDiagram?.moves.map(\.name) == ["Pages"])
        let approval = try #require(preview.reviewForApply(endingFocus: true))
        #expect(approval.gatheringApps == [])
        #expect(preview.steps.isEmpty)
        #expect(preview.confirmation(endingFocus: true)?.detail.contains("Focus mode will end") == true)
        let lines = preview.steps(screenName: { _ in "Laptop" }, endingFocus: true)
        #expect(lines == ["If needed, Mail may move from Laptop."], "\(lines)")
        w.system.ignoredFrameWriteWindowIDs = [pages]
        if mailCloses {
            w.remove(mail)
            w.launcher.quit.insert("com.example.Mail")
        }
        applier.start(document, displayID: w.screen.id, requiring: desktop, reviewed: approval)
        await w.finishCommand()
        #expect(w.place(pages) == 5 && w.launcher.launches.isEmpty && w.newWindows.isEmpty)
        if !mailCloses { #expect(w.place(mail) == 1, "\(applier.message ?? "-")") }
    }
}
