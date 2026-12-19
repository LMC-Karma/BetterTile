// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Testing

@Suite struct WorkspaceCatalogTests {
    typealias Entry = WorkspaceCatalog.Entry

    private let desk = DisplayID(rawValue: "desk")
    private let laptop = DisplayID(rawValue: "laptop")
    private let first = NativeSpaceID(rawValue: 1)
    private let second = NativeSpaceID(rawValue: 2)
    private let third = NativeSpaceID(rawValue: 3)
    private let fourth = NativeSpaceID(rawValue: 4)

    private func observation(_ order: [NativeSpaceID]) -> NativeDesktopObservation {
        var live = NativeDesktopObservation(currentSpaceByDisplay: [desk: first],
            knownSpacesByDisplay: [desk: Set(order)])
        live.desktopOrder = [desk: order]
        return live
    }

    @Test func editingAndSharingALayoutPreservesIndependentIdentities() {
        var work = Entry(name: "Work")
        var home = Entry(name: "Home")
        var catalog = WorkspaceCatalog(entries: [work, home])
        #expect(!work.remindAtSignIn)
        #expect(work.defaultLayoutFile == nil)
        let original = work.id
        work.name = "Development"
        work.remindAtSignIn = true
        let files: Set<String> = ["Two panes.json"]
        let assigned = work.setDefaultLayoutFile("Two panes.json", in: files)
        let shared = home.setDefaultLayoutFile("Two panes.json", in: files)
        let missing = work.setDefaultLayoutFile("Absent.json", in: files)
        let invalid = work.setDefaultLayoutFile("../Other.json", in: ["../Other.json"])
        #expect(assigned && shared)
        #expect(!missing && !invalid)
        catalog.set(work)
        catalog.set(home)
        #expect(catalog.entries == [work, home])
        #expect(work.id == original)
        #expect(work.defaultLayoutFile == "Two panes.json")
        #expect(work.id != home.id)
        home.setDefaultLayoutFile(nil, in: [])
        #expect(home.defaultLayoutFile == nil)
        catalog.remove(original)
        let replacement = Entry(name: work.name)
        catalog.set(replacement)
        #expect(replacement.id != original)
        #expect(catalog.entries.map(\.id) == [home.id, replacement.id])
    }

    @Test func onlyNumberedReservationsCanAddMissingDesktops() throws {
        let writing = Entry(name: "Writing")
        let design = Entry(name: "Design")
        let reference = Entry(name: "Reference")
        let reminder = Entry(name: "Research", remindAtSignIn: true)
        var bindings = WorkspaceBindings(entries: [writing, design, reference, reminder])
        let before = observation([first, second])
        let baseline = try #require(DesktopNavigation(before, display: desk))
        let positions = [design.id: 8, writing.id: 2, reference.id: 4]
        let plan = try #require(WorkspacePreparation(baseline: baseline, positions: positions, bindings: bindings))
        #expect(plan.existing == [writing.id: second])
        #expect(plan.missing == [reference.id, design.id])
        #expect(bindings.desktop(for: writing.id) == nil)
        let after = observation([first, second, third, fourth])
        let finished = bindings.finishPreparation(plan, additions: [third, fourth], observation: after)
        #expect(finished)
        #expect(bindings.desktop(for: reference.id)?.spaceID == third)
        #expect(bindings.desktop(for: design.id)?.spaceID == fourth)
        #expect(bindings.desktop(for: reminder.id) == nil)
        let fresh = try #require(DesktopNavigation(after, display: desk))
        let repeated = try #require(WorkspacePreparation(baseline: fresh, positions: positions, bindings: bindings))
        #expect(repeated.missing.isEmpty)
    }

    @Test func reminderCannotAuthorizeAReservationEvenIfARequestIsStale() throws {
        let item = Entry(name: "Research", remindAtSignIn: true)
        let bindings = WorkspaceBindings(entries: [item])
        let baseline = try #require(DesktopNavigation(observation([first]), display: desk))
        for position in [1, 2] {
            #expect(WorkspacePreparation(baseline: baseline, positions: [item.id: position], bindings: bindings) == nil)
        }
    }

    @Test func changingToAReminderCancelsTheWholePendingAssignment() throws {
        let a = Entry(name: "Writing")
        let b = Entry(name: "Research")
        var bindings = WorkspaceBindings(entries: [a, b])
        let baseline = try #require(DesktopNavigation(observation([first]), display: desk))
        let plan = try #require(WorkspacePreparation(baseline: baseline, positions: [a.id: 1, b.id: 2], bindings: bindings))
        bindings.setSignInReminder(true, for: b.id)
        let finished = bindings.finishPreparation(plan, additions: [second], observation: observation([first, second]))
        #expect(!finished)
        #expect(bindings.desktop(for: a.id) == nil)
        #expect(bindings.desktop(for: b.id) == nil)
    }

    @Test func invalidDuplicateOrUnknownPositionsCannotAllocate() throws {
        let a = Entry(name: "Writing")
        let b = Entry(name: "Research")
        let bindings = WorkspaceBindings(entries: [a, b])
        let baseline = try #require(DesktopNavigation(observation([first]), display: desk))
        let invalid: [[WorkspaceID: Int]] = [[:], [a.id: 0], [b.id: 17], [a.id: 2, b.id: 2], [WorkspaceID(): 3]]
        for positions in invalid {
            #expect(WorkspacePreparation(baseline: baseline, positions: positions, bindings: bindings) == nil)
        }
    }

    @Test func aReservationCannotDisplaceAWorkspaceOutsideTheRequest() throws {
        let a = Entry(name: "Writing")
        let b = Entry(name: "Research")
        var bindings = WorkspaceBindings(entries: [a, b])
        let before = observation([first, second])
        let baseline = try #require(DesktopNavigation(before, display: desk))
        let owner = SavedLayoutDesktop(displayID: desk, spaceID: first)
        let bound = bindings.rebind(a.id, to: owner, observation: before)
        #expect(bound)
        #expect(WorkspacePreparation(baseline: baseline, positions: [b.id: 1], bindings: bindings) == nil)
        #expect(bindings.desktop(for: a.id) == owner)
        #expect(bindings.desktop(for: b.id) == nil)
    }

    @Test func unverifiedOrSharedSpacesCannotAuthorizeAPlan() throws {
        var live = observation([first, second])
        #expect(DesktopNavigation(live, display: laptop) == nil)
        live.knownSpacesByDisplay[laptop] = [second]
        #expect(DesktopNavigation(live, display: desk) == nil)
        live.knownSpacesByDisplay[laptop] = nil
        live.fullscreenSpaceIDs = [second]
        let mixed = try #require(DesktopNavigation(live, display: desk))
        #expect(mixed.order == [first] && mixed.missionControlOrder == [first, second])
        #expect(!mixed.canAdd)
        let entry = Entry(name: "Reading")
        let bindings = WorkspaceBindings(entries: [entry])
        #expect(WorkspacePreparation(baseline: mixed, positions: [entry.id: 1], bindings: bindings) == nil)
        live.fullscreenSpaceIDs = [first]
        #expect(DesktopNavigation(live, display: desk) == nil)
        live.fullscreenSpaceIDs = []
        live.desktopOrder[desk] = nil
        #expect(DesktopNavigation(live, display: desk) == nil)
    }

    @Test func changedOrderOrRemovedEntryCannotCommitPartialResults() throws {
        let a = Entry(name: "Writing")
        let b = Entry(name: "Research")
        var bindings = WorkspaceBindings(entries: [a, b])
        let baseline = try #require(DesktopNavigation(observation([first, second]), display: desk))
        let plan = try #require(WorkspacePreparation(baseline: baseline, positions: [a.id: 1, b.id: 3], bindings: bindings))
        let moved = bindings.finishPreparation(plan, additions: [third], observation: observation([first, third, second]))
        #expect(!moved)
        #expect(bindings.desktop(for: a.id) == nil)
        bindings.remove(b.id)
        let stale = bindings.finishPreparation(plan, additions: [third], observation: observation([first, second, third]))
        #expect(!stale)
        #expect(bindings.desktop(for: a.id) == nil)
    }
}
