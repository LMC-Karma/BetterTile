// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Tabbed Apply tells an app that answers late, or that picks its own frame, from the user.
@MainActor @Suite(.appTestApplication) struct TabbedPlacementOwnershipTests {
    private let header = TabbedLayoutState.headerHeight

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

    private func coordinator(of world: DesktopWorld) throws -> WindowCoordinator {
        try #require(Mirror(reflecting: world.model).children.first {
            $0.label?.hasSuffix("coordinator") == true
        }?.value as? WindowCoordinator)
    }

    /// The app answers one write of this window late. A part of the answer comes at once if the case names it.
    private func answerLate(_ id: WindowID, write: Int, _ change: String, in world: DesktopWorld) {
        world.system.onFrameWrite = { [unowned world] written, frame in
            guard written == id, world.system.frameWriteCounts[id] == write else { return }
            world.system.frameApplicationDelays[id] = .milliseconds(75)
            if change.hasPrefix("place first") { world.edit(id) { $0.frame.origin = frame.origin } }
            if change.hasPrefix("size first") {
                let step = world.system.widthSteps[id] ?? 1
                world.edit(id) { $0.frame.size = .init(width: (frame.size.width / step).rounded(.down) * step, height: frame.size.height) }
            }
        }
    }

    /// Pages keeps its place, so the others go back first. They report their old frames late.
    /// The next try leaves Pages out, unless something else changed a window in the meantime.
    @Test(arguments: ["unchanged", "place first", "size first", "place first in a drag", "moved", "resized", "written again"])
    func aLateRestoredFrameIsNotAUserChange(_ change: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1), pages = world.add("Pages", on: 1)
        world.system.ignoredFrameWriteWindowIDs = [pages]
        world.system.frameApplicationDelays = [mail: .milliseconds(20), notes: .milliseconds(80)]
        await world.tour()
        let before = world.frames
        let inParts = change.contains("first")
        if inParts { answerLate(mail, write: 2, change, in: world) }
        applier.start(DesktopWorld.panes(["Mail"], ["Notes"], ["Pages"]), displayID: world.screen.id)
        try #require(await world.system.waitFor {
            world.system.frameWriteCounts[mail] == 2 && (world.frame(mail) == before[mail]) != inParts
        })
        try #require(world.frame(notes) != before[notes] || change == "unchanged")
        switch change {
        case "place first in a drag":
            // The next check comes before Mail is back. The button is up again before a next try.
            world.model.primaryButtonIsPressed = { true }
            try #require(await world.system.waitFor { world.frame(mail) == before[mail] })
            world.model.primaryButtonIsPressed = { false }
        case "moved": world.edit(mail) { $0.frame.origin.x += 40 }
        case "resized": world.edit(mail) { $0.frame.size.width -= 40 }
        case "written again":
            let frame = try #require(world.frame(mail))
            try #require(try coordinator(of: world).applyPlacements([Placement(windowID: mail, frame: frame)], recordHistory: false).isApplied)
        default: break
        }
        let kept = world.frame(mail), writes = world.system.frameWriteCounts
        try #require(await world.system.waitFor { !applier.isBusy })
        let result = try #require(applier.lastRun?.result)
        if change == "unchanged" || change == "place first" || change == "size first" {
            #expect(result.placed == 2 && world.frame(pages) == before[pages], "\(result.issues.map(\.message))")
            for id in [mail, notes] {
                #expect(world.system.requestedFrames[id]?.count == 3 && world.frame(id) == world.system.requestedFrames[id]?.first)
            }
        } else {
            #expect(result.placed == 0 && world.system.frameWriteCounts == writes)
            #expect(world.frame(mail) == kept || inParts)
        }
    }

    /// Escape puts every window back, also when the first one still shows its place in the layout.
    /// A display change can come before Mail answers. Mail then goes back after it.
    @Test(arguments: ["in front", "in the background", "display change", "place first", "size first"])
    func escapeRestoresWindowsThatAnswerLate(_ mailIs: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let mail = world.add("Mail", on: 1, .init(x: 100, y: 100, width: 512, height: 480))
        let notes = world.add("Notes", on: 1), shell = world.add("Shell", on: 1)
        world.system.widthSteps[mail] = 16
        for id in [mail, notes, shell] { world.system.frameApplicationDelays[id] = .milliseconds(20) }
        await world.tour()
        let before = world.frames
        answerLate(mail, write: 2, mailIs, in: world)
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        applier.start(DesktopWorld.panes(mailIs == "in the background" ? ["Shell", "Mail"] : ["Mail", "Shell"], ["Notes"]),
                      displayID: world.screen.id)
        try #require(await world.system.waitFor { [mail, notes, shell].allSatisfy { world.frame($0) != before[$0] } })
        if mailIs == "display change" { world.system.ignoredFrameWriteWindowIDs = [mail] }
        escape?(53)
        if mailIs == "display change" {
            try #require(await world.system.waitFor { world.system.frameWriteCounts[mail] == 2 })
            world.model.handleDisplayChange(.displayReconfigurationBegan)
            try #require(await world.system.waitFor { !applier.isBusy })
            try #require(world.frame(mail)?.size.width == 496)
            world.system.ignoredFrameWriteWindowIDs = []
            world.system.frameApplicationDelays = [:]
            world.model.handleDisplayChange(.displayReconfigurationEnded)
            await world.settle(5)
        }
        try #require(await world.system.waitFor { !applier.isBusy })
        #expect(applier.lastRun?.result.issues.first?.kind == .stopped)
        #expect(world.frames == before && !applier.canUndo)
        #expect(world.session(1)?.automaticWritesSuspended == false)
    }

    /// Escape comes while an app still shows the old frame of its window, or only a part of the new one.
    /// The answer that comes later must not leave the window in the layout. Escape waits no longer than the recovery period.
    @Test(arguments: ["selected", "background", "all", "very late", "place first", "size first", "display change", "moved"])
    func escapeBeforeAWindowAnswersPutsItBack(_ late: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let mail = world.add("Mail", on: 1), shell = world.add("Shell", on: 1)
        let notes = world.add("Notes", on: 1, .init(x: 120, y: 90, width: 512, height: 480))
        world.system.widthSteps[notes] = 16
        await world.tour()
        let before = world.frames
        let slow = late == "background" ? [shell] : late == "all" ? [mail, notes, shell] : [notes]
        for id in slow { world.system.frameApplicationDelays[id] = .milliseconds(late == "very late" ? 400 : 80) }
        answerLate(notes, write: late.hasSuffix("first") ? 1 : 0, late, in: world)
        // Notes never answers. The user moves it.
        if late == "moved" { world.system.ignoredFrameWriteWindowIDs = [notes] }
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        applier.start(DesktopWorld.panes(["Mail", "Shell"], ["Notes"]), displayID: world.screen.id)
        try #require(await world.system.waitFor { [mail, notes, shell].allSatisfy { world.system.frameWriteCounts[$0] == 1 } })
        try #require(slow.allSatisfy { (world.frame($0) == before[$0]) != late.hasSuffix("first") })
        let limit = try #require(world.system.manualClock).now.advanced(by: .milliseconds(150))
        escape?(53)
        if late == "moved" || late == "display change" {
            try #require(await world.system.waitFor { world.system.frameWriteCounts[notes] == 2 })
            if late == "moved" { world.edit(notes) { $0.frame.origin.x += 40 } }
            else { world.model.handleDisplayChange(.displayReconfigurationBegan) }
        }
        let kept = world.frame(notes)
        try #require(await world.system.waitFor(stoppingTimeAt: late == "very late" ? limit : nil) { !applier.isBusy })
        if late == "display change" { world.model.handleDisplayChange(.displayReconfigurationEnded) }
        await world.settle(5)
        #expect(applier.lastRun?.result.issues.first?.kind == .stopped)
        if late == "moved" {
            #expect(world.frame(notes) == kept && world.system.frameWriteCounts[notes] == 2)
        } else {
            #expect(world.frames == before && !applier.canUndo)
            #expect(world.session(1)?.automaticWritesSuspended == false)
        }
    }

    /// The layout is in place when Escape comes. Mail goes back in two parts, and Notes must still follow.
    @Test(arguments: ["place first", "size first", "size first in a drag"])
    func escapeAfterSettlementPutsBackAWindowThatAnswersInParts(_ part: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        let before = world.frames
        answerLate(mail, write: 2, part, in: world)
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        world.model.savedLayoutInputCheckpoint = { [unowned world] in
            if part.hasSuffix("drag") { world.model.primaryButtonIsPressed = { true } }
            escape?(53)
            return true
        }
        applier.start(DesktopWorld.panes(["Mail"], ["Notes"]), displayID: world.screen.id)
        try #require(await world.system.waitFor { !applier.isBusy })
        world.model.primaryButtonIsPressed = { false }
        await world.settle(1)
        #expect(applier.lastRun?.result.issues.first?.kind == .stopped)
        if part.hasSuffix("drag") {
            #expect(world.system.frameWriteCounts[notes] == 1 && applier.canUndo)
        } else {
            #expect(world.frames == before)
            #expect(world.session(1)?.automaticWritesSuspended == false)
        }
    }

    /// Notes keeps a larger width than its pane. It moves left to stay on the display.
    private func staysOnScreen(_ notes: WindowID, in world: DesktopWorld) {
        world.system.enforcedMinimumWidths[notes] = 560
        world.system.frameReadbackTransform = { id, frame in
            var frame = frame
            if id == notes { frame.origin.x = min(frame.minX, 1000 - frame.size.width) }
            return frame
        }
    }

    /// The panes make room, also for an app that never tells its smallest width. A second Apply does the same.
    @Test(arguments: [true, false]) func aWindowThatMovesToStayOnScreenGetsRoom(reportsMinimum: Bool) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        world.system.measuresOnWrite = reportsMinimum
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1, .init(x: 100, y: 90, width: 600, height: 460))
        staysOnScreen(notes, in: world)
        await world.tour()
        for _ in 0..<2 {
            let run = try await world.apply(DesktopWorld.panes(["Mail"], ["Notes"]))
            #expect(run.result.placed == 2 && applier.canUndo, "\(run.result.issues.map(\.message))")
            #expect(world.frame(mail) == .init(x: 0, y: header, width: 440, height: 800 - header))
            #expect(world.frame(notes) == .init(x: 440, y: header, width: 560, height: 800 - header))
        }
    }

    @Test(arguments: ["unchanged", "moved", "resized"])
    func escapeRestoresAWindowThatMovedToStayOnScreen(_ change: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 1, .init(x: 100, y: 90, width: 600, height: 460))
        staysOnScreen(notes, in: world)
        await world.tour()
        let before = world.frames
        var escape: (@MainActor (UInt16) -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { handler in escape = handler; return { escape = nil } }
        applier.start(DesktopWorld.panes(["Mail"], ["Notes"]), displayID: world.screen.id)
        try #require(await world.system.waitFor { world.frame(notes)?.minX == 440 })
        if change == "moved" { world.edit(notes) { $0.frame.origin.x -= 40 } }
        if change == "resized" { world.edit(notes) { $0.frame.size.width -= 30 } }
        let interrupted = world.frames, writes = world.system.frameWriteCounts
        escape?(53)
        try #require(await world.system.waitFor { !applier.isBusy })
        #expect(applier.lastRun?.result.issues.first?.kind == .stopped)
        if change == "unchanged" { #expect(world.frames == before) }
        else { #expect(world.frames == interrupted && world.system.frameWriteCounts == writes) }
    }

    /// Shell first shows 6 points more than the size it settles at. Apply asks once more, for the next smaller step.
    /// A size that the user drags in the meantime stays, and so does one that is no rounding step.
    @Test(arguments: ["settles", "settles beside Pages", "dragged", "resized further"])
    func aSizeThatSettlesInTwoStepsIsNotAUserChange(_ change: String) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let shell = world.add("Shell", on: 1, .init(x: 100, y: 100, width: 512, height: 480))
        let notes = world.add("Notes", on: 1, .init(x: 120, y: 90, width: 512, height: 480))
        for id in [shell, notes] {
            world.system.sizeGrids[id] = (.init(width: 16, height: 0), .zero)
            world.system.sizeGridsRoundUp.insert(id)
        }
        world.system.frameReadbackTransform = { [unowned world] id, frame in
            var frame = frame
            if id == shell, world.system.frameWriteCounts[shell] == 1 { frame.size.width += 6 }
            return frame
        }
        // Pages keeps its place, so Shell goes back first.
        let pages = change == "settles beside Pages" ? world.add("Pages", on: 1) : nil
        if let pages { world.system.ignoredFrameWriteWindowIDs = [pages] }
        await world.tour()
        let before = world.frames
        applier.start(pages == nil ? DesktopWorld.panes(["Shell"], ["Notes"]) : DesktopWorld.panes(["Shell"], ["Notes"], ["Pages"]), displayID: world.screen.id)
        try #require(await world.system.waitFor { world.system.frameWriteCounts[shell] == 1 })
        await world.system.advance(by: .milliseconds(50))
        if change == "dragged" { world.model.primaryButtonIsPressed = { true } }
        world.edit(shell) { $0.frame.size.width -= change == "resized further" ? 100 : 6 }
        await world.system.advance(by: .milliseconds(50))
        world.model.primaryButtonIsPressed = { false }
        let writes = world.system.frameWriteCounts, kept = world.frame(shell)
        try #require(await world.system.waitFor { !applier.isBusy })
        let result = try #require(applier.lastRun?.result)
        if change.hasPrefix("settles") {
            #expect(result.placed == 2, "\(result.issues.map(\.message))")
            #expect(world.frame(shell)?.size.width == (pages == nil ? 496 : 320) && world.frame(shell)?.minX == 0)
            if let pages { #expect(world.frame(pages) == before[pages]) }
        } else {
            #expect(result.placed == 0 && world.frame(shell) == kept && world.system.frameWriteCounts == writes)
        }
    }
}
