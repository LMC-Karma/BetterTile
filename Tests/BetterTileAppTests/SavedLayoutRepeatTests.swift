// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct SavedLayoutRepeatTests {
    @Test(arguments: [LayoutMode.manual, .bento, .tabbed], [LayoutMode.manual, .bento, .tabbed])
    func threeApplies(_ before: LayoutMode, _ mode: LayoutMode) async throws {
        for count in [2, 3] {
            let document: SavedLayoutDocument
            switch mode {
            case .manual, .linked:
                var manual = DesktopWorld.halves("Mail", "Slack")
                if count == 3 {
                    manual.slots.append(.init(id: "notes", prefer: [.app("com.example.Notes")]))
                    manual.windows = manual.slots.enumerated().map { i, slot in
                        .init(slot: slot.id, rect: .init(x: Double(i) / 3, y: 0, width: 1.0 / 3, height: 1))
                    }
                }
                document = manual
            case .bento:
                document = count == 2 ? DesktopWorld.columns("Mail", "Slack") : DesktopWorld.columns("Mail", "Slack", "Notes")
            case .tabbed:
                document = count == 2 ? DesktopWorld.panes(["Mail"], ["Slack", "Notes"]) : DesktopWorld.panes(["Mail"], ["Slack"], ["Notes"])
            }
            for widths in [[200.0, 640, 200], [450, 760, 200], [530, 640, 340], [640, 450, 520]] {
                for known in [true, false] {
                    let world = try DesktopWorld(mode: before)
                    defer { world.close() }
                    world.system.measuresOnWrite = true
                    let apps = ["Mail", "Slack", "Notes", "Music"]
                    let ids = zip(apps, widths + [200]).map { app, width in
                        let frame = BTRect(x: 100, y: 90, width: max(520, width), height: 500)
                        let id = world.add(app, on: 1, frame, minimum: known ? .init(width: width, height: 200) : nil)
                        world.system.enforcedMinimumWidths[id] = width
                        return id
                    }
                    await world.go(to: 1)
                    await world.click(ids[0])
                    var frames = [WindowID: BTRect](), tabs = [[String]]()
                    let example = "\(count) panes, \(widths), known \(known)"
                    for pass in 1...3 {
                        let run = try await world.apply(document)
                        await world.settle()
                        let session = try #require(world.session(1))
                        #expect(session.mode == mode)
                        let arranged: Set<WindowID>
                        switch mode {
                        case .manual, .linked: arranged = Set(ids.prefix(count))
                        case .bento: arranged = Set(session.bentoState.root?.windowIDs ?? [])
                        case .tabbed: arranged = session.tabbedState?.windowIDs ?? []
                        }
                        let floating = Set(ids.prefix(document.slots.count)).subtracting(arranged)
                        let placed = arranged.count
                        #expect(run.presentation.summary.hasPrefix("\(placed) arranged"), "\(example) \(run.presentation.pillDetail)")
                        for (app, id) in zip(apps, ids) {
                            #expect(run.presentation.pillDetail.contains("\(app) is larger than its pane") == floating.contains(id), "\(example)")
                        }
                        if pass == 1 { frames = world.frames; tabs = world.tabs(1) }
                        #expect(world.frames == frames, "\(example)")
                        #expect(world.tabs(1) == tabs, "\(example)")
                    }
                }
            }
        }
    }

    @Test func automaticApplyCountsMissingWindows() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1, minimum: .init(width: 300, height: 200))
        world.add("Notes", on: 2)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let document = DesktopWorld.columns("Mail", "Notes", "Slack")
        _ = await world.system.drive { await applier.apply(document, displayID: world.screen.id, automatic: true) }
        let result = try #require(applier.lastRun?.presentation)
        #expect(result.pillDetail.contains("2 windows missing"))
        #expect(result.message.contains("2 windows missing"))
        #expect(result.summary.contains("2 windows missing"))

        world.add("Slack", on: 1, minimum: .init(width: 850, height: 200))
        await world.settle()
        _ = await world.system.drive { await applier.apply(DesktopWorld.columns("Mail", "Slack"), displayID: world.screen.id, automatic: true) }
        let large = try #require(applier.lastRun?.presentation)
        #expect(large.pillDetail.contains("Slack is larger"))
        #expect(!large.pillDetail.contains("missing"))
        _ = await world.system.drive { await applier.apply(document, displayID: world.screen.id, automatic: true) }
        let mixed = try #require(applier.lastRun?.presentation)
        #expect(mixed.summary.contains("1 window missing"))
        #expect(mixed.pillDetail.contains("Slack is larger"))
    }

    @Test func undoAfterMovingBack() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 1)
        await world.tour()
        let before = world.frames
        let run = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        try #require(run.offersUndo)
        for (id, frame) in before { world.edit(id) { $0.frame = frame } }
        let applier = try #require(world.model.savedLayoutApplier)
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(world.frames == before)
        #expect(applier.message == "The windows were already in place.")
        _ = await world.system.drive { await applier.undoLastApply() }
        #expect(applier.message == "There is no Apply to undo.")
    }

    @Test(arguments: [true, false], [true, false]) func saveDuringFocusReturn(_ apply: Bool, _ slow: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let ids = ["Mail", "Notes", "Slides"].map { world.add($0, on: 1) }
        await world.tour()
        await world.startFocusMode(ids[0])
        if slow { world.leaveTheDockLate(Array(ids.dropFirst()), after: .milliseconds(900)) }
        world.model.saveCurrentLayout(on: world.screen.id)
        await world.system.advance(by: .milliseconds(50))
        if apply {
            _ = try await world.apply(DesktopWorld.halves("Slides", "Mail"))
        } else {
            world.remove(ids[0])
        }
        await world.settle(4)
        let saved = try #require(world.model.savedLayoutActions.entries.first?.document)
        #expect(saved.mode == .bento)
        #expect(saved.slots.count == (apply ? 3 : 2))
        if apply { #expect(world.session(1)?.mode == .manual) }
        else { #expect(world.model.lastActionFeedback?.detail == nil) }
    }
}
