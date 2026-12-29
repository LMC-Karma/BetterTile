// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication)
struct WorkspaceEmptyModeTests {
    private func eightDesktops(_ world: DesktopWorld) {
        let spaces = (1...8).map { NativeSpaceID(rawValue: UInt64($0)) }
        let display = world.screen.id
        world.system.desktopObservation?.desktopOrder[display] = spaces
        world.system.desktopObservation?.knownSpacesByDisplay[display] = Set(spaces)
        world.system.showsEmptyDesktops = true
    }

    /// The only desktop saved empty already uses Adaptive. An unrelated app
    /// misses the final read. There is no mode change or window move to make.
    @Test(arguments: [false, true], ["unlocated", "missing snapshot", "unresolved desktop"])
    func adaptiveOnDesktopEightAlreadyMatches(afterRelaunch: Bool, evidence: String) async throws {
        let saved = try DesktopWorld(mode: .bento)
        defer { saved.close() }
        eightDesktops(saved)
        for space in UInt64(1)...7 { saved.add("App\(space)", on: space) }
        for space in [UInt64(8), 7, 6, 5, 4, 3, 2, 1] {
            try #require(await saved.go(to: space))
            await saved.settle()
        }
        try #require(await saved.save() == nil)
        let file = saved.root.appendingPathComponent("Workspaces.json")
        let records = WorkspaceStore(url: file).load()
        try #require(records.count == 8 && records.filter { $0.checkpoint == nil }.count == 1)
        let eighth = try #require(records.first { $0.reservation?.position == 8 })
        try #require(eighth.setupMode == .adaptive && eighth.defaultMode == nil && eighth.checkpoint == nil)
        let original = try Data(contentsOf: file)
        let world = afterRelaunch ? try DesktopWorld(mode: .bento, after: saved) : saved
        defer { if afterRelaunch { world.close() } }
        if afterRelaunch {
            eightDesktops(world)
            for space in UInt64(1)...7 { world.add("App\(space)", on: space) }
            try #require(await world.go(to: 1))
            await world.settle()
            try #require(world.session(8) == nil)
        }
        let missing = WindowID(rawValue: "missing")
        switch evidence {
        case "missing snapshot": world.system.desktopObservation?.windowMembership[missing] = [.init(rawValue: 8)]
        case "unresolved desktop": world.system.unresolvedPickerSpaces[missing] = .init(rawValue: 8)
        default: world.system.unlocatedPickerBundles = ["com.example.Unlocated"]
        }
        let before = world.session(8)
        let result = await world.restore()
        #expect(result == nil, "\(result ?? "")")
        #expect(world.runtime.setup.outcome == "Setup restored on 8 desktops.", "\(world.model.statusMessage ?? "")")
        #expect(world.model.lastActionFeedback?.kind == .success)
        #expect(world.session(8) == before && !world.visits.contains(8) && world.current == 1)
        #expect(try Data(contentsOf: file) == original)
    }

    /// The default is only a fallback. It cannot overrule an existing
    /// desktop session or stand in for a different mode after relaunch.
    @Test(arguments: [false, true])
    func aDifferentModeNeedsProofOfEmptiness(afterRelaunch: Bool) async throws {
        let saved = try DesktopWorld(mode: .bento)
        defer { saved.close() }
        saved.system.showsEmptyDesktops = true
        try #require(await saved.go(to: 4))
        await saved.settle()
        try #require(await saved.save() == nil)
        if !afterRelaunch {
            saved.model.setActiveMode(.manual, on: saved.screen.id)
            await saved.settle()
        }
        let world = afterRelaunch ? try DesktopWorld(mode: .manual, after: saved) : saved
        defer { if afterRelaunch { world.close() } }
        world.system.showsEmptyDesktops = true
        try #require(await world.go(to: 1))
        await world.settle()
        let target = SavedLayoutDesktop(displayID: world.screen.id, spaceID: .init(rawValue: 4))
        let before = world.session(4)
        try #require(before?.mode == (afterRelaunch ? nil : .manual))
        world.system.unlocatedPickerBundles = ["com.example.Unlocated"]
        let blocked = world.runtime.restoreEmptyDesktops([target: .adaptive])
        #expect(blocked.restored.isEmpty && blocked.occupied.isEmpty && blocked.gone.isEmpty)
        #expect(world.session(4) == before)
        world.system.unlocatedPickerBundles = []
        let checked = world.runtime.restoreEmptyDesktops([target: .adaptive])
        #expect(checked.restored == [target] && world.session(4)?.mode == .bento)
        #expect(world.current == 1 && world.system.frameWriteCounts.isEmpty)
    }
}
