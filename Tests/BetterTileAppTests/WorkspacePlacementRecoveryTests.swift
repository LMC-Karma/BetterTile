// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct WorkspacePlacementRecoveryTests {
    private func desktop() throws -> DesktopWorld {
        let world = try DesktopWorld(mode: .manual)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        return world
    }

    /// Pages and Notes traded places. Pages acknowledges the write but stays on the wrong side.
    @Test(arguments: [LayoutMode.manual, .bento])
    func restoreNamesAWindowThatIgnoredItsPlace(_ mode: LayoutMode) async throws {
        let world = try desktop()
        defer { world.close() }
        let pages = world.add("Pages", on: 1), notes = world.add("Notes", on: 1)
        if mode == .bento { world.add("Mail", on: 1) }
        await world.tour()
        var document = DesktopWorld.halves("Pages", "Notes")
        if mode == .bento {
            document = DesktopWorld.columns("Notes", "Mail")
            document.slots.append(.init(id: "pages", bundleID: "com.example.Pages"))
            document.floats = [.init(slot: "pages", rect: .init(x: 0.5, y: 0, width: 0.5, height: 1))]
        }
        try #require(try await world.apply(document).result.placed == document.slots.count)
        try #require(await world.save() == nil)
        let saved = world.saved, first = try #require(world.frame(pages)), second = try #require(world.frame(notes))
        try #require(world.saved(with: "Pages")?.mode == mode && first.minX != second.minX)
        world.edit(pages) { $0.frame = second }
        world.edit(notes) { $0.frame = first }
        world.system.ignoredFrameWriteWindowIDs = [pages]
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "-")")
        await world.settle()
        #expect(world.frame(pages) == second && world.frame(notes) == second, "\(world.frames)")
        #expect(world.model.statusMessage?.contains("Pages keeps its own size or place") == true, "\(world.model.statusMessage ?? "-")")
        #expect(world.model.lastActionFeedback?.kind == .warning)
        #expect(world.model.savedLayoutApplier?.lastRun?.result.placed == document.slots.count - 1)
        #expect(world.saved == saved)
    }

    private func outsideFloat(_ edge: String, in world: DesktopWorld) async throws -> (WindowID, BTRect, BTRect) {
        let pages = world.add("Pages", on: 1)
        world.add("Notes", on: 1)
        world.add("Mail", on: 1)
        await world.tour()
        var document = DesktopWorld.columns("Notes", "Mail")
        document.slots.append(.init(id: "pages", bundleID: "com.example.Pages"))
        document.floats = [.init(slot: "pages", rect: .init(x: 0.2, y: 0.2, width: 0.5, height: 0.5))]
        try #require(try await world.apply(document).result.placed == 3)
        let area = world.screen.visibleFrame
        world.edit(pages) { window in
            switch edge {
            case "left": window.frame.origin.x = area.minX - 80
            case "right": window.frame.origin.x = area.maxX - window.frame.size.width + 80
            default: window.frame.origin.y = area.maxY - window.frame.size.height + 80
            }
        }
        try #require(await world.save() == nil)
        let outside = try #require(world.frame(pages))
        try #require(world.saved(with: "Pages")?.mode == .bento)
        let inside = outside.moved(into: area)
        try #require(inside != outside)
        return (pages, outside, inside)
    }

    /// Adaptive can keep the split exactly as saved and still need to bring a float inside the display.
    @Test(arguments: [false, true], ["left", "right", "bottom"])
    func restoreChecksTheEdgeOfAnUnchangedFloat(_ refuses: Bool, edge: String) async throws {
        let world = try desktop()
        defer { world.close() }
        let (pages, outside, inside) = try await outsideFloat(edge, in: world)
        let saved = world.saved, before = world.frames
        if refuses { world.system.ignoredFrameWriteWindowIDs.insert(pages) }
        #expect(await world.restore() == nil)
        await world.settle()
        let message = world.model.statusMessage ?? "-"
        #expect(world.frame(pages) == (refuses ? outside : inside))
        #expect(world.frames.filter { $0.key != pages } == before.filter { $0.key != pages })
        #expect(message.contains("Pages keeps its own size or place") == refuses, "\(message)")
        #expect((world.model.lastActionFeedback?.kind == .warning) == refuses)
        #expect(world.saved == saved)
    }

    /// A click during the last correction can cancel the write or only its readback.
    @Test(arguments: ["click", "moved", "replaced", "off"])
    func aClickCanInterruptTheLastCorrection(_ change: String) async throws {
        let world = try desktop()
        defer { world.onPause = nil; world.onLook = nil; world.close() }
        let (pages, _, inside) = try await outsideFloat("left", in: world)
        let saved = world.saved, before = world.frames
        let count = world.system.frameWriteCounts[pages, default: 0]
        var clicked = false, reviewed: BTRect?, writes: Int?
        world.onLook = { [unowned world] in
            guard !clicked, world.system.frameWriteCounts[pages, default: 0] > count else { return }
            clicked = true
            world.clicks = 5
        }
        world.onPause = { [unowned world] in
            guard clicked, reviewed == nil, world.runtime.setup.progress?.contains("Waiting while") == true else { return }
            switch change {
            case "moved": world.edit(pages) { $0.frame = inside.offsetBy(dx: 57, dy: 18) }
            case "replaced":
                world.system.pickerBindingRevision += 1
                world.system.pickerReboundAt[pages] = world.system.pickerBindingRevision
            case "off": world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Pages")
            default: break
            }
            reviewed = world.frame(pages)
            writes = world.system.frameWriteCounts[pages]
        }
        #expect(await world.restore() == nil)
        await world.settle()
        let message = world.model.statusMessage ?? "-"
        #expect(clicked && reviewed != nil, "\(message)")
        if change == "click" {
            #expect(world.frame(pages) == inside)
            #expect(world.model.lastActionFeedback?.kind != .warning, "\(message)")
        } else {
            #expect(world.frame(pages) == reviewed)
            #expect(world.system.frameWriteCounts[pages] == writes)
        }
        #expect(world.frames.filter { $0.key != pages } == before.filter { $0.key != pages })
        #expect(world.saved == saved)
    }

    /// A refusal leaves only that window out, even when it shares an app with the others.
    @Test(arguments: [false, true], [[0], [1], [2], [0, 1], [0, 2], [1, 2], [0, 1, 2]])
    func restoreNamesEveryAppThatKeptAWindow(_ sameApp: Bool, refusing: [Int]) async throws {
        let world = try desktop()
        defer { world.close() }
        let names = sameApp ? ["Mail", "Mail", "Mail"] : ["Mail", "Notes", "Pages"]
        let ids = names.enumerated().map { index, name in
            world.add(name, on: 1, .init(x: Double(index) * 320, y: 80, width: 300, height: 480))
        }
        await world.tour()
        try #require(await world.save() == nil)
        let saved = world.saved, frames = world.frames
        for (index, id) in ids.enumerated() {
            let next = try #require(frames[ids[(index + 1) % ids.count]])
            world.edit(id) { $0.frame = next }
        }
        let swapped = world.frames
        world.system.ignoredFrameWriteWindowIDs = Set(refusing.map { ids[$0] })
        let failure = await world.restore()
        let message = failure ?? world.model.statusMessage ?? "-"
        #expect((failure != nil) == (refusing.count == ids.count), "\(message)")
        #expect(Set(names.filter { message.contains($0) }) == Set(refusing.map { names[$0] }), "\(message)")
        for (index, id) in ids.enumerated() {
            let expected = try #require((refusing.contains(index) ? swapped : frames)[id])
            #expect(world.frame(id)?.approximatelyEquals(expected, tolerance: 2) == true, "\(message) \(world.frames)")
        }
        #expect(world.saved == saved)
    }

    /// After two failed batches the first probe moves Pages. Notes changes during the pause.
    /// Only a new review may authorize the next write.
    @Test(arguments: ["rule", "binding", "process", "membership", "floating", "frame"])
    func aStaleProbeCannotMoveTheNextWindow(_ change: String) async throws {
        let world = try desktop()
        defer { world.close() }
        let pages = world.add("Pages", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        let saved = try #require(world.frame(pages))
        world.shuffle()
        let before = world.frames
        let initial = world.system.frameWriteCounts[pages, default: 0]
        world.system.failedFrameWriteNumbers[pages] = [initial + 1, initial + 2]
        var changed = false, nextPause = false, wroteDuringProbe = false
        world.onPause = { [unowned world] in
            if changed { nextPause = true; return }
            guard world.system.frameWriteCounts[pages] == initial + 3, world.frame(notes) == before[notes] else { return }
            changed = true
            switch change {
            case "rule": world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Notes")
            case "binding":
                world.system.pickerBindingRevision += 1
                world.system.pickerReboundAt[notes] = world.system.pickerBindingRevision
            case "process": world.edit(notes) { $0.processIdentifier += 500 }
            case "membership": world.system.desktopObservation?.windowMembership[notes] = [.init(rawValue: 2)]
            case "floating": world.edit(notes) { $0.isFloating = true }
            default: world.edit(notes) { $0.frame.origin.y += 70 }
            }
        }
        world.system.onFrameWrite = { id, _ in if changed && !nextPause && id == notes { wroteDuringProbe = true } }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "-")")
        try #require(changed)
        #expect(!wroteDuringProbe)
        if change == "rule" { #expect(world.frame(notes) == before[notes]) }
        if change == "frame" { #expect(world.frame(notes) == before[notes]?.offsetBy(dx: 0, dy: 70)) }
        #expect(world.frame(pages)?.approximatelyEquals(saved) == true)
    }
}
