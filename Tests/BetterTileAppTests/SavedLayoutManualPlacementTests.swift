// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct SavedLayoutManualPlacementTests {
    private func desktop() throws -> (DesktopWorld, SavedLayoutApplier) {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let applier = try #require(world.model.savedLayoutApplier)
        world.identifyAllWindows(for: applier)
        return (world, applier)
    }

    /// Pages reports success but keeps its old frame. Notes still takes its place, and Undo puts it back.
    @Test(arguments: [LayoutMode.manual, .bento])
    func aWindowThatIgnoredItsPlaceIsLeftOut(_ mode: LayoutMode) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let pages = world.add("Pages", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        var document = DesktopWorld.halves("Pages", "Notes")
        if mode != .manual {
            document.mode = mode
            document.floats = [document.windows[0]]
            document.windows = []
            document.layout = .slot("pane-1")
        }
        let before = world.frames
        world.system.ignoredFrameWriteWindowIDs = [pages]
        let run = try await world.apply(document)
        #expect(run.result.placed == 1 && run.result.placedSlots == ["pane-1"], "\(run.presentation.message)")
        #expect(run.result.issues.map(\.slotID) == ["pane-0"])
        #expect(applier.lastPlan?.assignments == ["pane-1": notes])
        #expect(world.frame(pages) == before[pages] && world.frame(notes) != before[notes])
        try #require(applier.canUndo)
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(world.frames == before)
    }

    /// Notes can resize in steps. Without them the repeat has nothing to write.
    @Test(arguments: [(true, true), (false, true), (false, false)])
    func aChosenWindowCountsOnlyWhenItChangesDisplay(_ refuses: Bool, _ steps: Bool) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let pages = world.add("Pages", on: 5), other = world.add("Pages", on: 5)
        let notes = world.add("Notes", on: 1, .init(x: 100, y: 100, width: 512, height: 480))
        if steps { world.system.widthSteps[notes] = 16 }
        await world.tour()
        await applier.prepareAppGroups()
        let document = DesktopWorld.halves("Pages", "Notes")
        let session = SavedLayoutApplySession(applier: applier)
        session.review(document: document, displayID: world.screen.id)
        try #require(session.choose(window: pages, forSlot: "pane-0"))
        let before = world.frames
        if refuses { world.system.ignoredFrameWriteWindowIDs = [pages] }
        session.apply(document: document, displayID: world.screen.id)
        await world.finishCommand()
        let run = try #require(applier.lastRun)
        #expect(world.place(pages) == (refuses ? 5 : 1) && (world.frame(pages) == before[pages]) == refuses)
        #expect(run.result.movedSlots == (refuses ? [] : ["pane-0"]), "\(run.presentation.message)")
        #expect(run.result.placed == (refuses ? 1 : 2) && run.result.issues.map(\.slotID) == (refuses ? ["pane-0"] : []))
        #expect(applier.lastPlan?.assignments == (refuses ? ["pane-1": notes] : ["pane-0": pages, "pane-1": notes]))
        #expect(world.frame(other) == before[other] && world.frame(notes) != before[notes])
        if !refuses && !steps {
            #expect(applier.slotStatuses == ["pane-0": .moved, "pane-1": .placed])
            // A repeat moves nothing from the other display, and the first Apply's Undo still works.
            let applied = world.frames, writes = world.system.frameWriteCounts
            let repeated = try await world.apply(document)
            #expect(world.system.frameWriteCounts == writes && world.frames == applied)
            #expect(repeated.result.movedSlots.isEmpty, "\(repeated.presentation.message)")
            #expect(repeated.result.placedSlots == ["pane-0", "pane-1"])
            #expect(applier.slotStatuses == ["pane-0": .placed, "pane-1": .placed])
        }
        try #require(applier.canUndo)
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(world.frames == before && world.place(pages) == 5)
    }

    /// The first try moves Pages from the other display and cannot put it back. The try that succeeds still counts that
    /// move, and its Undo still belongs to the desktop that Pages came from.
    @Test(arguments: ["stays there", "switches away", "changes its mode"])
    func aMoveOfAnEarlierTryStillCounts(_ source: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let pages = world.add("Pages", on: 5), notes = world.add("Notes", on: 1)
        await world.tour()
        let before = world.frames
        world.system.failedFrameWriteNumbers = [notes: [1], pages: [2]]
        let other = world.system.availableDisplays[1].id
        let run = try await world.apply(DesktopWorld.halves("Pages", "Notes"))
        #expect(run.result.placed == 2 && run.result.movedSlots == ["pane-0"], "\(run.presentation.message)")
        #expect(applier.slotStatuses == ["pane-0": .moved, "pane-1": .placed])
        try #require(applier.canUndo)
        if source == "switches away" { await world.go(to: 6) }
        if source == "changes its mode" { world.model.setActiveMode(.tabbed, on: other) }
        await world.settle()
        let applied = world.frames
        _ = await world.system.drive { await applier.undoLastApply() }
        if source == "changes its mode" {
            #expect(world.frames == applied && !applier.canUndo, "\(applier.message ?? "-")")
        } else {
            #expect(world.frames == before && world.place(pages) == 5, "\(applier.message ?? "-")")
        }
    }

    /// A window disappears or its reference changes after a peer moved. The result and Undo must agree.
    @Test(arguments: ["closed", "rebound"], ["applying", "cancelled", "automatic", "inactive"])
    func aLostWindowCannotOfferUndo(_ change: String, _ stage: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let pages = world.add("Pages", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        let before = world.frames
        var feedback: SavedLayoutFeedback?
        applier.feedback = { feedback = $0 }
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = stage == "cancelled"
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        var changed = false, writesAfterChange = [WindowID]()
        func changeWindow(in world: DesktopWorld) {
            changed = true
            if change == "closed" { world.remove(notes) }
            else {
                world.system.pickerBindingRevision += 1
                world.system.pickerReboundAt[notes] = world.system.pickerBindingRevision
            }
        }
        world.system.onFrameWrite = { [unowned world] id, _ in
            if changed { writesAfterChange.append(id) }
            else if stage != "cancelled", id == pages { changeWindow(in: world) }
        }
        world.model.savedLayoutInputCheckpoint = { [unowned world] in
            if stage == "cancelled", !changed, let escape {
                changeWindow(in: world)
                escape(53)
            }
            return true
        }
        let document = DesktopWorld.halves("Pages", "Notes")
        let deferred = stage == "inactive"
        _ = await world.system.drive {
            await applier.apply(document, displayID: world.screen.id, automatic: stage == "automatic" || deferred,
                                sessionIsAvailable: { !deferred || !changed })
        }
        if deferred {
            #expect(feedback == nil)
            applier.presentDeferredAutomaticResults(whileAvailable: { true })
        }
        let run = try #require(applier.lastRun)
        let pill = try #require(feedback)
        try #require(changed && world.frame(pages) != before[pages])
        #expect(run.result.placed == 0 && (run.result.issues.first?.kind == .stopped) == (stage == "cancelled" || deferred))
        #expect(!run.offersUndo && !pill.offersUndo && !applier.canUndo && !applier.canUndo(run))
        #expect(!run.presentation.message.contains("Automatic Apply") && !run.presentation.message.contains("Undo puts them back"),
                "\(run.presentation.message)")
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(writesAfterChange.isEmpty)
    }

    /// Equal frames after a failed write cannot establish that the earlier Undo still has its windows.
    @Test(arguments: [false, true]) func aReplacementCannotInheritAnEarlierUndo(_ wasInEarlierApply: Bool) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let pages = world.add("Pages", on: 1)
        let notes = world.add("Notes", on: 1)
        await world.tour()
        let original = world.frames
        try #require(try await world.apply(DesktopWorld.halves("Pages", "Notes")).result.placed == 2)
        let other = wasInEarlierApply ? notes : world.add("Mail", on: 1, .init(x: 90, y: 80, width: 400, height: 500))
        let document = DesktopWorld.halves(wasInEarlierApply ? "Notes" : "Mail", "Pages")
        let before = world.frames
        world.system.ignoredFrameWriteWindowIDs = [pages]
        var changed = false
        world.system.onFrameWrite = { [unowned world] id, _ in
            guard !changed, id == pages else { return }
            changed = true
            world.system.pickerBindingRevision += 1
            world.system.pickerReboundAt[other] = world.system.pickerBindingRevision
        }
        _ = await world.system.drive { await applier.apply(document, displayID: world.screen.id) }
        try #require(changed && world.frames == before && applier.lastRun?.result.placed == 0, "\(world.frames)")
        #expect(applier.lastRun?.offersUndo == false && applier.canUndo == !wasInEarlierApply)
        world.system.ignoredFrameWriteWindowIDs = []
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(world.frame(other) == before[other])
        #expect(world.frame(pages) == (wasInEarlierApply ? before[pages] : original[pages]))
    }

    /// Escape arrives before the coordinator can report the settled frames.
    @Test(arguments: [LayoutMode.bento, .tabbed],
          ["unchanged", "resized", "moved", "peer moved", "peer ignored", "rebound", "hold", "hold and resize", "hold with earlier Apply"])
    func escapeDuringSteppedSettlement(_ mode: LayoutMode, _ change: String) async throws {
        try await checkInterruptedSettlement(mode, change, secondPass: false)
    }

    /// The selected tab rounds up to 512, then accepts 496. Escape must unwind both passes.
    @Test(arguments: ["unchanged", "background", "resized", "peer moved", "rebound", "hold", "hold and resize"])
    func escapeDuringSecondTabbedPass(_ change: String) async throws {
        try await checkInterruptedSettlement(.tabbed, change, secondPass: true)
    }

    private func roundUp(_ id: WindowID, in world: DesktopWorld) {
        world.system.sizeGrids[id] = (.init(width: 16, height: 0), .zero)
        world.system.sizeGridsRoundUp.insert(id)
    }

    private func checkInterruptedSettlement(_ mode: LayoutMode, _ change: String, secondPass: Bool) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let shell = world.add("Shell", on: 1, .init(x: 100, y: 100, width: 512, height: 480))
        let peer = change.hasPrefix("peer")
        let header = mode == .tabbed ? TabbedLayoutState.headerHeight : 0
        let notes = world.add("Notes", on: 1, change == "peer moved" && !secondPass ? .init(x: 500, y: header, width: 500, height: 800 - header) : nil)
        if secondPass { roundUp(shell, in: world) }
        else { world.system.widthSteps[shell] = 16 }
        if change == "background" {
            let mail = world.add("Mail", on: 1, .init(x: 50, y: 50, width: 512, height: 480))
            world.system.widthSteps[mail] = 16
        }
        await world.tour()
        let original = world.frames
        let earlier = change == "hold with earlier Apply"
        if earlier {
            let first = try await world.apply(DesktopWorld.halves("Notes", "Shell"))
            try #require(first.result.placed == 2 && applier.canUndo)
        }
        let before = world.frames
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        var settled = false
        world.model.savedLayoutInputCheckpoint = { settled = true; return true }
        let firstPane = change == "background" ? ["Shell", "Mail"] : ["Shell"]
        let document = mode == .bento ? DesktopWorld.columns("Shell", "Notes") : DesktopWorld.panes(firstPane, ["Notes"])
        if change == "peer ignored" { world.system.ignoredFrameWriteWindowIDs.insert(notes) }
        applier.start(document, displayID: world.screen.id)
        try #require(await world.system.waitFor { world.frame(shell)?.size.width == 496 && world.frame(shell) != before[shell] })
        try #require(!settled && escape != nil && (world.frame(notes) == before[notes]) == (peer && !secondPass))
        if secondPass { try #require(world.system.requestedFrames[shell]?.count == 2) }
        let hold = change.hasPrefix("hold")
        if hold { world.model.handleDisplayChange(.displayReconfigurationBegan) }
        if change == "resized" { world.edit(shell) { $0.frame.size.width = 480 } }
        if change == "moved" { world.edit(shell) { $0.frame.origin.x += 40 } }
        if peer {
            world.system.ignoredFrameWriteWindowIDs.remove(notes)
            world.edit(notes) { $0.frame.origin.y += 40 }
        }
        if change == "rebound" {
            world.system.pickerBindingRevision += 1
            world.system.pickerReboundAt[shell] = world.system.pickerBindingRevision
        }
        let writes = world.system.frameWriteCounts
        let interrupted = world.frames
        escape?(53)
        try #require(await world.system.waitFor { !applier.isBusy })
        #expect(applier.lastRun?.result.issues.first?.kind == .stopped && !settled)
        if hold {
            try #require(world.model.isHoldingDisplayChange && world.system.frameWriteCounts == writes)
            if change == "hold and resize" { world.edit(shell) { $0.frame.size.width = 480 } }
            world.model.handleDisplayChange(.displayReconfigurationEnded)
            await world.settle(5)
        }
        if change == "unchanged" || change == "background" || change == "hold" || earlier {
            #expect(world.frames == before)
            #expect(world.session(1)?.automaticWritesSuspended == false)
            #expect(applier.canUndo == earlier && applier.lastRun?.offersUndo == false)
            if earlier {
                _ = await world.system.drive { await applier.undoLastApply() }
                #expect(world.frames == original && !applier.canUndo)
            }
        } else if change == "hold and resize" {
            #expect(world.frame(shell)?.size.width == 480)
        } else {
            #expect(world.frames == interrupted && world.system.frameWriteCounts == writes)
            if change == "rebound" { #expect(!applier.canUndo) }
        }
    }

    /// The first pass is still settling. Neither the correction nor another Apply attempt
    /// may overwrite a newer action, even one that left the same stepped frame.
    @Test(arguments: ["resized", "moved back", "written again", "selected moved"])
    func aNewerMoveStopsTheTabbedRetry(_ change: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let shell = world.add("Shell", on: 1)
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 1)
        roundUp(shell, in: world)
        world.system.widthSteps[mail] = 16
        await world.tour()
        let original = try #require(world.frame(mail))
        applier.start(DesktopWorld.panes(["Shell", "Mail"], ["Notes"]), displayID: world.screen.id)
        try #require(await world.system.waitFor { world.frame(mail)?.size.width == 496 })
        try #require(applier.isBusy && world.system.frameWriteCounts[shell] == 1)
        switch change {
        case "resized": world.edit(mail) { $0.frame.size.width = 480 }
        case "moved back": world.edit(mail) { $0.frame = original }
        case "selected moved": world.edit(shell) { $0.frame.origin.y += 40 }
        default:
            let coordinator = try #require(Mirror(reflecting: world.model).children.first {
                $0.label?.hasSuffix("coordinator") == true
            }?.value as? WindowCoordinator)
            let frame = try #require(world.frame(mail))
            let generation = coordinator.mutationGeneration(for: mail)
            try #require(coordinator.applyPlacements([Placement(windowID: mail, frame: frame)], recordHistory: false).isApplied)
            try #require(coordinator.mutationGeneration(for: mail) != generation)
        }
        let kept = world.frames, writes = world.system.frameWriteCounts
        try #require(await world.system.waitFor { !applier.isBusy })
        #expect(world.frames == kept && world.system.frameWriteCounts == writes)
        #expect(applier.lastRun?.result.placed == 0)
    }

    /// A retry gets the exact size. A user resize back to the first width belongs to the user.
    @Test func anEarlierStepCannotAuthorizeRollbackAfterSettlement() async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let shell = world.add("Shell", on: 1, .init(x: 100, y: 100, width: 512, height: 480))
        world.add("Notes", on: 1)
        world.system.widthSteps[shell] = 16
        await world.tour()
        applier.observesKeyboard = false
        var reachedCommit = false
        world.model.savedLayoutInputCheckpoint = { [unowned world] in
            #expect(world.frame(shell)?.size.width == 500)
            world.edit(shell) { $0.frame.size.width = 496 }
            reachedCommit = true
            applier.cancel()
            return true
        }
        applier.start(DesktopWorld.columns("Shell", "Notes"), displayID: world.screen.id)
        try #require(await world.system.waitFor { world.frame(shell)?.size.width == 496 })
        world.system.widthSteps[shell] = nil
        try #require(await world.system.waitFor { !applier.isBusy })
        #expect(reachedCommit && world.frame(shell)?.size.width == 496)
    }

    /// A background tab has its own size even when the window in front gets a second request.
    @Test(arguments: ["unchanged", "moved", "rebound", "hold", "hold and move", "second pass"])
    func escapeAfterASteppedBackgroundTab(_ change: String) async throws {
        try await checkSteppedEscape(.tabbed, change, background: true)
    }

    /// Escape reaches Apply after both writes. A newer move, binding or rule still takes precedence.
    @Test(arguments: [LayoutMode.manual, .bento, .tabbed],
          ["unchanged", "moved", "rebound", "hold", "hold and rule", "hold and rebound", "hold and move", "hold and refuse", "hold with earlier Apply"])
    func escapeAfterASteppedWrite(_ mode: LayoutMode, _ change: String) async throws {
        try await checkSteppedEscape(mode, change, background: false)
    }

    private func checkSteppedEscape(_ mode: LayoutMode, _ change: String, background: Bool) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        if background {
            let mail = world.add("Mail", on: 1, .init(x: 50, y: 50, width: 512, height: 480))
            if change == "second pass" { roundUp(mail, in: world) }
        }
        let shell = world.add("Shell", on: 1, .init(x: 100, y: 100, width: 512, height: 480))
        let notes = world.add("Notes", on: 1)
        world.system.widthSteps[shell] = 16
        await world.tour()
        let original = world.frames
        let earlier = change == "hold with earlier Apply"
        if earlier {
            let first = try await world.apply(DesktopWorld.halves("Notes", "Shell"))
            try #require(first.result.placed == 2 && applier.canUndo)
        }
        let before = world.frames
        let newer = BTRect(x: 50, y: 80, width: 496, height: 640)
        let hold = change.hasPrefix("hold")
        func rebind(_ world: DesktopWorld) {
            world.system.pickerBindingRevision += 1
            world.system.pickerReboundAt[shell] = world.system.pickerBindingRevision
        }
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        var queued = false, delivered = false
        world.system.onFrameWrite = { _, _ in queued = true }
        world.model.savedLayoutInputCheckpoint = { [unowned world] in
            guard queued, !delivered, let escape else { return true }
            #expect(world.frame(shell)?.size.width == 496 && world.frame(notes) != before[notes])
            if change == "moved" { world.edit(shell) { $0.frame = newer } }
            if change == "rebound" { rebind(world) }
            if hold { world.model.handleDisplayChange(.displayReconfigurationBegan) }
            escape(53)
            delivered = true
            return true
        }
        let document = switch mode {
        case .manual, .linked: DesktopWorld.halves("Shell", "Notes")
        case .bento: DesktopWorld.columns("Shell", "Notes")
        case .tabbed: DesktopWorld.panes(background ? ["Mail", "Shell"] : ["Shell"], ["Notes"])
        }
        let result = await world.system.drive { await applier.apply(document, displayID: world.screen.id) }
        #expect(delivered && result?.placed == 0 && result?.issues.first?.kind == .stopped)
        if hold {
            try #require(world.model.isHoldingDisplayChange && world.frame(shell)?.size.width == 496)
            if change == "hold and rule" { world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Shell") }
            if change == "hold and rebound" { rebind(world) }
            if change == "hold and move" { world.edit(shell) { $0.frame = newer } }
            if change == "hold and refuse" { world.system.ignoredFrameWriteWindowIDs.insert(shell) }
            world.model.handleDisplayChange(.displayReconfigurationEnded)
            await world.settle(5)
            #expect(!world.model.isHoldingDisplayChange)
        }
        if change == "moved" || change == "hold and move" {
            #expect(world.frame(shell) == newer)
        } else if change == "rebound" || change.hasPrefix("hold and") {
            #expect(world.frame(shell)?.size.width == 496)
            if change == "hold and refuse" { #expect(applier.canUndo) }
            if change.contains("rebound") {
                #expect(applier.lastRun?.offersUndo == false && applier.lastRun?.presentation.message.contains("Undo puts them back") == false)
                let writes = world.system.frameWriteCounts
                _ = await world.system.drive { await applier.undoLastApply() }
                #expect(world.system.frameWriteCounts == writes)
            }
        } else {
            #expect(world.frames == before)
            #expect(world.session(1)?.automaticWritesSuspended == false)
            #expect(applier.canUndo == earlier)
            #expect(applier.lastRun?.offersUndo == false)
            #expect(applier.lastRun?.presentation.message.contains("Undo puts them back") == false)
            for status in applier.slotStatuses.values {
                if case let .failed(reason) = status { #expect(!reason.contains("Undo puts them back")) }
            }
            if earlier {
                _ = await world.system.drive { await applier.undoLastApply() }
                #expect(world.frames == original && !applier.canUndo)
            }
        }
    }

    @Test func aSteppedWindowAndAWindowThatGrowsInsideTheDisplayBothCount() async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let shell = world.add("Shell", on: 1, .init(x: 100, y: 100, width: 512, height: 480))
        let pages = world.add("Pages", on: 1, .init(x: 60, y: 80, width: 720, height: 460))
        world.system.widthSteps[shell] = 16
        world.system.enforcedMinimumWidths[pages] = 700
        await world.tour()
        let before = world.frames
        let run = try await world.apply(DesktopWorld.halves("Shell", "Pages"))
        #expect(run.result.placed == 2 && run.result.issues.map(\.kind) == [.couldNotFit])
        #expect(world.frame(shell)?.minX == 0 && world.frame(shell)?.size.width == 496)
        #expect(world.frame(pages)?.maxX == world.screen.visibleFrame.maxX && world.frame(pages)?.size.width == 700)
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(world.frames == before)
    }
}
