// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Accessibility writes the size and the position of a window separately, and an app can answer late.
/// Until then, a window shows its old frame or only half of the new one.
@MainActor @Suite(.appTestApplication) struct SavedLayoutSplitFrameTests {
    /// Mail and Notes are a little wider than half of the display.
    private func desktop(acrossDisplays: Bool = false) async throws -> (DesktopWorld, SavedLayoutApplier, mail: WindowID, notes: WindowID) {
        let world = try DesktopWorld(mode: .manual, twoDisplays: acrossDisplays)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let applier = try #require(world.model.savedLayoutApplier)
        world.identifyAllWindows(for: applier)
        let mail = world.add("Mail", on: acrossDisplays ? 5 : 1), notes = world.add("Notes", on: 1)
        await world.tour()
        return (world, applier, mail, notes)
    }

    /// The whole first write lands after 80 milliseconds. One half of it can show at once.
    private func answerLate(_ ids: [WindowID], showing half: String, in world: DesktopWorld) {
        for id in ids { world.system.frameApplicationDelays[id] = .milliseconds(80) }
        world.system.onFrameWrite = { [unowned world] id, frame in
            guard ids.contains(id), world.system.frameWriteCounts[id] == 1 else { return }
            if half == "size" { world.edit(id) { $0.frame.size = frame.size } }
            if half == "position" { world.edit(id) { $0.frame.origin = frame.origin } }
        }
    }

    /// Escape comes while Mail shows half of its new frame. Both windows go back, and nothing is left to undo.
    /// A window that the user moved before Escape keeps that place.
    @Test(arguments: [LayoutMode.manual, .bento], ["size", "position", "size and a move"])
    func escapeRestoresAWindowBetweenTwoFrames(_ mode: LayoutMode, _ state: String) async throws {
        let (world, applier, mail, notes) = try await desktop()
        defer { world.close() }
        let before = world.frames
        answerLate([mail], showing: state == "position" ? "position" : "size", in: world)
        var key: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in key = handler; return { key = nil } }
        var atEscape: [WindowID: BTRect]?, writes = [WindowID: Int]()
        func pressEscape() {
            guard atEscape == nil else { return }
            if state == "size and a move" { world.edit(notes) { $0.frame.origin.y += 40 } }
            (atEscape, writes) = (world.frames, world.system.frameWriteCounts)
            key?(53)
        }
        // Send Escape while the write is outstanding or at the last checkpoint, whichever comes first.
        world.model.savedLayoutInputCheckpoint = { pressEscape(); return false }
        applier.start(mode == .manual ? DesktopWorld.halves("Mail", "Notes") : DesktopWorld.columns("Mail", "Notes"),
                      displayID: world.screen.id)
        try #require(await world.system.waitFor { world.system.frameWriteCounts.count == 2 })
        pressEscape()
        try #require(await world.system.waitFor { !applier.isBusy })
        await world.settle(3)
        let between = try #require(atEscape?[mail]), first = try #require(world.system.requestedFrames[mail]?.first)
        try #require((between.size == first.size) != (between.origin == first.origin), "\(between)")
        #expect(applier.lastRun?.result.placed == 0 && applier.lastRun?.result.issues.first?.kind == .stopped)
        if state == "size and a move" {
            #expect(world.frame(notes) == atEscape?[notes] && world.system.frameWriteCounts[notes] == writes[notes])
        } else {
            #expect(world.frames == before)
            #expect(!applier.canUndo && applier.lastRun?.offersUndo == false)
            #expect(world.session(1)?.automaticWritesSuspended == false)
        }
    }

    /// Nobody presses Escape. A Manual Apply counts the windows that are still on their way, and its Undo puts them back.
    @Test(arguments: [false, true], ["nothing", "size"])
    func aManualApplyCountsWindowsThatAnswerLate(both: Bool, showing half: String) async throws {
        let (world, applier, mail, notes) = try await desktop()
        defer { world.close() }
        let before = world.frames, area = world.screen.visibleFrame
        answerLate(both ? [mail, notes] : [mail], showing: half, in: world)
        let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        await world.settle(3)
        #expect(run.result.placed == 2 && run.result.issues.isEmpty, "\(run.result.placed) placed, \(run.result.issues.map(\.message))")
        for (index, id) in [mail, notes].enumerated() {
            let pane = BTRect(x: area.minX + Double(index) * area.size.width / 2, y: area.minY,
                              width: area.size.width / 2, height: area.size.height)
            #expect(world.frame(id) == pane)
        }
        // Undo must wait for the same app to answer in the other direction.
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(world.frames == before && !applier.canUndo)
    }

    /// Escape arrives with both windows in place. The first app answers the
    /// return move in parts. Both windows must go back before Undo is decided.
    @Test(arguments: [LayoutMode.manual, .bento, .tabbed], ["size", "position", "neither"])
    func escapeAtTheLastCheckpointWaitsForTheReturn(_ mode: LayoutMode, _ half: String) async throws {
        try await cancelAtCheckpoint(mode, showing: half)
    }

    /// Adaptive asks a second time for 500 points. Mail briefly reports 500,
    /// then 496, then its original 512. Neither reply calls for an Undo.
    @Test func aRoundedReplyDuringTheReturnDoesNotKeepUndo() async throws {
        try await cancelAtCheckpoint(.bento, showing: "size", roundsWidth: true)
    }

    private func cancelAtCheckpoint(_ mode: LayoutMode, showing half: String, roundsWidth: Bool = false) async throws {
        let (world, applier, mail, notes) = try await desktop()
        defer { world.close() }
        if roundsWidth {
            world.edit(mail) { $0.frame = .init(x: 120, y: 90, width: 512, height: 480) }
            world.system.widthSteps[mail] = 16
        }
        let before = world.frames
        world.system.onFrameWrite = { [unowned world] id, frame in
            guard id == mail, world.system.frameWriteCounts[id] == 2 else { return }
            world.system.frameApplicationDelays[id] = .milliseconds(80)
            if half == "size" { world.edit(id) { $0.frame.size = frame.size } }
            if half == "position" { world.edit(id) { $0.frame.origin = frame.origin } }
        }
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        world.model.savedLayoutInputCheckpoint = { escape?(53); return true }
        let document = switch mode {
        case .manual, .linked: DesktopWorld.halves("Mail", "Notes")
        case .bento: DesktopWorld.columns("Mail", "Notes")
        case .tabbed: DesktopWorld.panes(["Mail"], ["Notes"])
        }
        applier.start(document, displayID: world.screen.id)
        try #require(await world.system.waitFor { !applier.isBusy })
        #expect(applier.lastRun?.result.issues.first?.kind == .stopped)
        #expect(world.frames == before && !applier.canUndo)
        #expect(world.system.frameWriteCounts[mail] == (roundsWidth ? 3 : 2))
        #expect(world.system.frameWriteCounts[notes] == 2)
        #expect(world.session(1)?.automaticWritesSuspended == false)
    }

    /// Waiting for a float must also accept the delayed reply of the Adaptive pane beside it.
    @Test(arguments: [20, 80, 120])
    func aPaneCanAnswerWhileApplyWaitsForAFloatingWindow(_ milliseconds: Int) async throws {
        let (world, applier, mail, notes) = try await desktop()
        defer { world.close() }
        let before = world.frames
        var document = DesktopWorld.halves("Mail", "Notes")
        document.mode = .bento
        document.floats = [document.windows[0]]
        document.windows = []
        document.layout = .slot("pane-1")
        answerLate([mail, notes], showing: "size", in: world)
        world.system.frameApplicationDelays[notes] = .milliseconds(milliseconds)
        let run = try await world.apply(document)
        #expect(run.result.placed == 2 && run.result.issues.isEmpty)
        for id in [mail, notes] {
            #expect(world.frame(id) == world.system.requestedFrames[id]?.first)
        }
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(world.frames == before && !applier.canUndo)
    }

    /// Mail's size changes while it is still on the source display. Both Escape
    /// and Undo need to recognize the reply from that display.
    @Test(arguments: [LayoutMode.manual, .bento], [false, true])
    func aDirectMoveCanAnswerFromEitherDisplay(_ mode: LayoutMode, cancel: Bool) async throws {
        let (world, applier, mail, notes) = try await desktop(acrossDisplays: true)
        defer { world.close() }
        let before = world.frames
        answerLate([mail], showing: "size", in: world)
        // The fake updates desktop membership on a synchronous move. For a
        // delayed move, update it when the window actually crosses the edge.
        world.system.frameReadbackTransform = { [unowned world] id, frame in
            if id == mail {
                let here = (world.screen.visibleFrame.intersection(frame)?.area ?? 0) > frame.area / 2
                world.system.desktopObservation?.windowMembership[id] = [.init(rawValue: here ? 1 : 5)]
            }
            return frame
        }
        let document = mode == .manual ? DesktopWorld.halves("Mail", "Notes") : DesktopWorld.columns("Mail", "Notes")
        if cancel {
            var key: (@MainActor (UInt16) -> Void)?
            applier.observesKeyboard = true
            applier.observeKeyDown = { handler in key = handler; return { key = nil } }
            applier.start(document, displayID: world.screen.id)
            try #require(await world.system.waitFor { world.system.frameWriteCounts[mail] == 1 && world.system.frameWriteCounts[notes] == 1 })
            try #require(applier.isBusy && world.place(mail) == 5 && world.frame(mail) != before[mail])
            key?(53)
            await world.finishCommand()
            #expect(applier.lastRun?.result.issues.first?.kind == .stopped)
        } else {
            let run = try await world.apply(document)
            try #require(run.result.placed == 2 && world.place(mail) == 1 && applier.canUndo)
            _ = await world.system.drive { await applier.undoLastApply() }
        }
        await world.settle()
        #expect(world.frames == before && world.place(mail) == 5 && !applier.canUndo)
    }

    /// The app still reports its original frame at the first check. Only
    /// part of the answer is visible when Escape arrives between checks.
    @Test(arguments: ["Manual", "Adaptive", "float"], ["size", "rounded size", "position"])
    func escapeAfterPartOfALateReply(_ layout: String, _ first: String) async throws {
        let (world, applier, mail, notes) = try await desktop()
        defer { world.close() }
        world.edit(mail) { $0.frame = .init(x: 88, y: 58, width: 624, height: 480) }
        let before = world.frames
        var document = DesktopWorld.halves("Mail", "Notes")
        if layout == "Adaptive" { document = DesktopWorld.columns("Mail", "Notes") }
        if layout == "float" {
            document.mode = .bento
            document.floats = [document.windows[0]]
            document.windows = []
            document.layout = .slot("pane-1")
        }
        world.system.frameApplicationDelays[mail] = .milliseconds(120)
        if first == "rounded size" { world.system.widthSteps[mail] = 16 }
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        applier.start(document, displayID: world.screen.id)
        try #require(await world.system.waitFor { world.system.frameWriteCounts[mail] == 1 && world.system.frameWriteCounts[notes] == 1 })
        let target = try #require(world.system.requestedFrames[mail]?.first)
        try #require(world.frame(mail) == before[mail] && world.frame(notes) != before[notes])
        await world.system.advance(by: .milliseconds(25))
        world.edit(mail) { window in
            if first == "position" { window.frame.origin = target.origin }
            else {
                window.frame.size = target.size
                if first == "rounded size" { window.frame.size.width = (target.size.width / 16).rounded(.down) * 16 }
            }
        }
        await world.system.advance(by: .milliseconds(40))
        try #require(applier.isBusy && world.frame(mail) != target)
        escape?(53)
        await world.finishCommand()
        await world.settle()
        #expect(applier.lastRun?.result.issues.first?.kind == .stopped)
        #expect(world.frames == before && !applier.canUndo)
    }

    /// Mail answers late. Once Adaptive confirms its exact or rounded size,
    /// retries of Notes must not let Escape replace a later resize of Mail.
    @Test(arguments: [false, true], ["unchanged", "button down", "narrower", "wider"])
    func escapeAfterOnePaneHasReachedItsFrame(rounded: Bool, change: String) async throws {
        let (world, applier, mail, notes) = try await desktop()
        defer { world.model.primaryButtonIsPressed = { false }; world.close() }
        world.edit(mail) { $0.frame.size.width = 544 }
        let before = world.frames
        world.system.frameApplicationDelays[mail] = .milliseconds(60)
        if rounded {
            world.system.widthSteps[mail] = 16
            world.system.onFrameWrite = { [unowned world] id, _ in
                guard id == mail, world.system.frameWriteCounts[id] == 2 else { return }
                world.system.frameApplicationDelays[id] = nil
            }
        }
        world.system.ignoredFrameWriteWindowIDs.insert(notes)
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        applier.start(DesktopWorld.columns("Mail", "Notes"), displayID: world.screen.id)
        try #require(await world.system.waitFor { world.system.frameWriteCounts[notes] == (rounded ? 3 : 2) })
        try #require(applier.isBusy && world.system.frameWriteCounts[mail] == (rounded ? 2 : 1))
        try #require(world.frame(mail)?.size.width == (rounded ? 496 : 500))
        world.system.ignoredFrameWriteWindowIDs.remove(notes)
        world.model.primaryButtonIsPressed = { change == "button down" }
        if change == "narrower" { world.edit(mail) { $0.frame.size.width -= 16 } }
        if change == "wider" { world.edit(mail) { $0.frame.size.width += 16 } }
        let atEscape = world.frames, writes = world.system.frameWriteCounts
        escape?(53)
        await world.finishCommand()
        await world.settle()
        #expect(applier.lastRun?.result.issues.first?.kind == .stopped)
        if change == "narrower" || change == "wider" {
            #expect(world.frames == atEscape && world.system.frameWriteCounts == writes)
        } else {
            #expect(world.frames == before && !applier.canUndo)
        }
    }

    /// The next check can run before the user presses Escape. The retry
    /// belongs to Notes. A new size or position of Mail must survive it.
    @Test(arguments: ["narrower", "moved", "unchanged"])
    func aPeerRetryRespectsAConfirmedPane(_ change: String) async throws {
        let (world, applier, mail, notes) = try await desktop()
        defer { world.close() }
        world.system.ignoredFrameWriteWindowIDs.insert(notes)
        applier.start(DesktopWorld.columns("Mail", "Notes"), displayID: world.screen.id)
        try #require(await world.system.waitFor { world.system.frameWriteCounts[notes] == 2 })
        try #require(applier.isBusy && world.system.frameWriteCounts[mail] == 1)
        world.system.ignoredFrameWriteWindowIDs.remove(notes)
        if change == "narrower" { world.edit(mail) { $0.frame.size.width -= 16 } }
        if change == "moved" { world.edit(mail) { $0.frame.origin.y += 40 } }
        let chosen = world.frame(mail)
        await world.finishCommand()
        await world.settle()
        #expect(world.frame(mail) == chosen && world.system.frameWriteCounts[mail] == 1)
        if change == "unchanged" {
            #expect(applier.lastRun?.result.placed == 2)
        } else {
            #expect(applier.lastRun?.result.placed == 0)
            #expect(world.system.frameWriteCounts[notes] == 2)
        }
    }

    /// The last input turn can move a window even after every pane settled.
    @Test func aMoveBeforeCommitStopsApply() async throws {
        let (world, applier, mail, _) = try await desktop()
        defer { world.close() }
        var chosen: BTRect?
        world.model.savedLayoutInputCheckpoint = { [unowned world] in
            world.edit(mail) { $0.frame.origin.y += 40 }
            chosen = world.frame(mail)
            return true
        }
        applier.start(DesktopWorld.columns("Mail", "Notes"), displayID: world.screen.id)
        await world.finishCommand()
        await world.settle()
        #expect(chosen != nil && world.frame(mail) == chosen && world.system.frameWriteCounts[mail] == 1)
        #expect(applier.lastRun?.result.placed == 0 && applier.canUndo)
    }

    /// Notes takes 80 ms. A click does not move a window. A small second
    /// adjustment can come from Mail, unless the user is dragging it.
    @Test(arguments: ["click", "second size", "drag", "large resize", "size before position"])
    func checkForAUserMoveWhileAnAppAnswers(_ change: String) async throws {
        let (world, applier, mail, notes) = try await desktop()
        defer { world.model.primaryButtonIsPressed = { false }; world.close() }
        world.edit(mail) { $0.frame = .init(x: 88, y: 58, width: 624, height: 480) }
        let before = world.frames
        let rounded = change == "size before position"
        if rounded {
            world.system.widthSteps[mail] = 16
            world.system.frameApplicationDelays[mail] = .milliseconds(80)
            world.system.onFrameWrite = { [unowned world] id, frame in
                guard id == mail, world.system.frameWriteCounts[id] == 1 else { return }
                world.edit(id) { $0.frame.size = .init(width: 496, height: frame.size.height) }
            }
        } else {
            world.system.frameApplicationDelays[notes] = .milliseconds(80)
            world.system.frameReadbackTransform = { [unowned world] id, frame in
                var frame = frame
                if id == mail, world.system.frameWriteCounts[id] == 1 { frame.size.width = 504 }
                return frame
            }
        }
        applier.start(DesktopWorld.halves("Mail", "Notes"), displayID: world.screen.id)
        try #require(await world.system.waitFor { world.system.frameWriteCounts[mail] == 1 && world.system.frameWriteCounts[notes] == 1 })
        world.model.primaryButtonIsPressed = { change == "click" || change == "drag" }
        if change == "second size" || change == "drag" { world.edit(mail) { $0.frame.size.width = 512 } }
        if change == "large resize" { world.edit(mail) { $0.frame.size.width = 432 } }
        let seen = world.frame(mail)
        await world.system.advance(by: .milliseconds(51))
        world.model.primaryButtonIsPressed = { false }
        await world.finishCommand()
        let result = try #require(applier.lastRun?.result)
        if change == "drag" || change == "large resize" {
            #expect(result.placed == 0 && world.frame(mail) == seen && world.system.frameWriteCounts[mail] == 1)
        } else {
            #expect(result.placed == 2 && result.issues.isEmpty)
            #expect(world.frame(mail)?.minX == 0 && world.frame(notes)?.minX == 500)
            _ = await world.system.drive { await applier.undoLastApply() }
            #expect(world.frames == before && !applier.canUndo)
        }
    }
}
