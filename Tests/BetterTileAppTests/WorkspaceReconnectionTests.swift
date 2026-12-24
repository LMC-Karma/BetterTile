// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

/// Sign-in and Reconnect Desktops Now pair existing desktops only. They never
/// add a desktop, visit one, open an app or move a window.
@MainActor @Suite(.appTestApplication)
struct WorkspaceReconnectionTests {
    @MainActor private struct Setup {
        let fixture: SavedLayoutActionFixture
        let defaults = MemoryDefaults()
        let url: URL
        let uuid: UUID
        let current: NativeSpaceID
        let second = NativeSpaceID(rawValue: 65)

        init() throws {
            let fixture = try SavedLayoutActionFixture()
            let system = fixture.system, other = fixture.other.id, uuid = UUID()
            let index = try #require(system.availableDisplays.firstIndex(where: { $0.id == other }))
            system.availableDisplays[index].persistentIdentifier = uuid.uuidString
            current = try #require(system.desktopObservation?.currentSpace(on: other))
            self.fixture = fixture
            self.uuid = uuid
            url = fixture.root.appendingPathComponent("Workspaces.json")
            setDesktops([current, second])
        }

        func setDesktops(_ order: [NativeSpaceID]) {
            fixture.system.desktopObservation?.knownSpacesByDisplay[fixture.other.id] = Set(order)
            fixture.system.desktopObservation?.desktopOrder[fixture.other.id] = order
        }

        func launch() -> WorkspaceRuntime {
            WorkspaceRuntime(model: fixture.model, defaults: defaults, store: WorkspaceStore(url: url))
        }

        /// Save unbound workspaces with the given reserved positions, then relaunch.
        func reserve(_ positions: [(String, Int)]) throws -> (WorkspaceRuntime, [WorkspaceID]) {
            let original = launch()
            let entries = positions.map { WorkspaceCatalog.Entry(name: $0.0) }
            original.bindings = WorkspaceBindings(entries: entries)
            let kept = original.setPersistence(true)
            try #require(kept)
            for (entry, position) in zip(entries, positions.map(\.1)) {
                let reserved = original.setReservation(.init(display: uuid, position: position), for: entry.id)
                try #require(reserved)
            }
            return (launch(), entries.map(\.id))
        }

        func expectQuiet(order: [NativeSpaceID]) {
            let system = fixture.system
            #expect(system.desktopObservation?.desktopOrder[fixture.other.id] == order)
            #expect(system.desktopObservation?.currentSpace(on: fixture.other.id) == current)
            #expect(system.frameWriteCounts.isEmpty)
            #expect(system.applicationActivations.isEmpty)
            #expect(system.raiseRequests.isEmpty)
        }

        func savedReservations() -> [String: WorkspaceReservation] {
            Dictionary(uniqueKeysWithValues: WorkspaceStore(url: url).load().compactMap { record in
                record.reservation.map { (record.name, $0) }
            })
        }
    }

    /// Before this change, one missing desktop sent the whole display to
    /// Mission Control and left the existing desktop unpaired too.
    @Test func existingDesktopReconnectsWhileAMissingOneStaysReservedWithoutCreation() async throws {
        let s = try Setup()
        defer { s.fixture.close() }
        let (runtime, ids) = try s.reserve([("Mail", 2), ("Writing", 3)])
        let before = s.savedReservations()

        await runtime.prepareReservedWorkspaces()

        #expect(runtime.bindings.desktop(for: ids[0]) == .init(displayID: s.fixture.other.id, spaceID: s.second))
        #expect(runtime.bindings.desktop(for: ids[1]) == nil)
        #expect(s.savedReservations() == before)
        #expect(before["Writing"]?.position == 3)
        let message = try #require(s.fixture.model.statusMessage)
        #expect(message.contains("No desktop was added for “Writing”"))
        #expect(message.contains("Create Desktop"))
        #expect(!message.contains("Mail"))
        s.expectQuiet(order: [s.current, s.second])

        // The reserved position stays in effect. A desktop the user adds
        // later reconnects on the next request, still without any visit.
        let added = NativeSpaceID(rawValue: 66)
        s.setDesktops([s.current, s.second, added])
        await runtime.prepareReservedWorkspaces()
        #expect(runtime.bindings.desktop(for: ids[1]) == .init(displayID: s.fixture.other.id, spaceID: added))
        #expect(s.fixture.model.statusMessage == "Desktops reconnected.")
        s.expectQuiet(order: [s.current, s.second, added])

        let menu = runtime.makeMenu()
        runtime.menuNeedsUpdate(menu)
        #expect(menu.item(withTitle: "Create Desktop for “Writing”…") == nil)
    }

    @Test func explicitCreationRecordsWhereTheNewDesktopLanded() async throws {
        let s = try Setup()
        defer { s.fixture.close() }
        let (runtime, ids) = try s.reserve([("Writing", 4)])
        let added = NativeSpaceID(rawValue: 66)
        s.setDesktops([s.current, s.second, added])
        let observation = try #require(s.fixture.system.desktopObservation)

        runtime.keepReservation(ids[0], at: .init(displayID: s.fixture.other.id, spaceID: added),
                                observation: observation)

        #expect(s.savedReservations()["Writing"] == .init(display: s.uuid, position: 3))
        let relaunched = s.launch()
        await relaunched.prepareReservedWorkspaces()
        #expect(relaunched.bindings.desktop(for: ids[0]) == .init(displayID: s.fixture.other.id, spaceID: added))
        s.expectQuiet(order: [s.current, s.second, added])
    }

    @Test func aDisconnectedDisplayKeepsItsReservationWithoutCreation() async throws {
        let s = try Setup()
        defer { s.fixture.close() }
        let (runtime, ids) = try s.reserve([("Writing", 2)])
        let index = try #require(s.fixture.system.availableDisplays.firstIndex(where: { $0.id == s.fixture.other.id }))
        s.fixture.system.availableDisplays[index].persistentIdentifier = UUID().uuidString

        await runtime.prepareReservedWorkspaces()

        #expect(runtime.bindings.desktop(for: ids[0]) == nil)
        #expect(s.savedReservations()["Writing"]?.position == 2)
        #expect(s.fixture.model.statusMessage == "Reconnect the display to use its saved desktops.")
        s.expectQuiet(order: [s.current, s.second])
    }

}
