// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication)
struct DesktopLayoutRoutesTests {
    @Test func multipleOwnersFollowDesktopOrderAndRejectStaleSessionsAndUnverifiedClaims() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let display = f.other.id
        let here = NativeSpaceID(rawValue: 2)
        let first = NativeSpaceID(rawValue: 40)
        let last = NativeSpaceID(rawValue: 3)
        let file = f.url.lastPathComponent
        var observation = try #require(f.system.desktopObservation)
        observation.knownSpacesByDisplay[display] = [first, here, last]
        observation.desktopOrder[display] = [first, here, last]
        var catalog = WorkspaceBindings()
        observation.currentSpaceByDisplay[display] = first
        let writing = SavedLayoutDesktop(displayID: display, spaceID: first)
        let assigned = catalog.assign(name: "Writing", to: writing, observation: observation)
        let id = try #require(assigned)
        let linked = catalog.setDefault(file, for: id, library: [file])
        try #require(linked)
        observation.currentSpaceByDisplay[display] = here
        let work = LayoutSession(displayID: display, nativeSpaceID: first, mode: .bento)
        let study = LayoutSession(displayID: display, nativeSpaceID: last, mode: .bento)
        let sessions = [study, LayoutSession(displayID: display, nativeSpaceID: here, mode: .bento), work]
        func routes(_ sessions: [LayoutSession], owns: Bool = true) throws -> DesktopLayoutRoutes {
            try #require(DesktopLayoutRoutes(display: display, observation: observation, bindings: catalog,
                                              sessions: sessions) { owns && $0.nativeSpaceID != here ? file : nil })
        }
        let none = try routes(sessions, owns: false)
        #expect(none.destinations.isEmpty)
        let original = try routes(sessions)
        let choices = try #require(original.destinations[file])
        #expect(choices.map(\.label) == ["Writing", "Desktop 3"])
        #expect(choices.map(\.number) == [1, 3])
        let prompt = try #require(original.prompt(for: .init(file: file, document: f.document)))
        #expect(prompt.choices.map(\.detail) == ["Desktop 1", "Desktop 3"])
        #expect(prompt.alternative == "Apply Here…")
        let replacement = LayoutSession(displayID: display, nativeSpaceID: first, mode: .bento)
        #expect(try !original.stillMatches(file, routes([replacement, study])))
        #expect(try routes(sessions + [replacement]).destinations[file]?.count == 1)
        observation.desktopOrder[display] = [last, here, first]
        #expect(try !original.stillMatches(file, routes(sessions)))
        observation.desktopOrder[display] = []
        #expect(try routes(sessions).destinations.isEmpty)
        #expect(f.system.raiseRequests.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test func aLayoutOnTwoVisibleDisplaysOffersResumeAndRejectsAChangedOrigin() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let main = f.system.mainDisplay.id
        let second = f.other.id
        var desktop = try #require(f.system.desktopObservation)
        let a = try #require(desktop.currentSpace(on: main))
        let b = try #require(desktop.currentSpace(on: second))
        let c = NativeSpaceID(rawValue: 30)
        desktop.knownSpacesByDisplay[second] = [b, c]
        desktop.desktopOrder = [main: [a], second: [b, c]]
        let here = LayoutSession(displayID: main, nativeSpaceID: a, mode: .manual)
        let there = LayoutSession(displayID: second, nativeSpaceID: b, mode: .bento)
        let layout = SavedLayoutActionEntry(file: f.url.lastPathComponent, document: f.document)
        func routes(_ sessions: [LayoutSession]) throws -> DesktopLayoutRoutes {
            try #require(DesktopLayoutRoutes(display: main, observation: desktop, bindings: .init(),
                                              sessions: sessions) { _ in layout.file })
        }
        let names = [main: "Built-in", second: "Studio"]
        let onlyHere = try routes([here])
        let local = onlyHere.prompt(for: layout, screenName: { _ in
            Issue.record("Resuming here needs no display label")
            return nil
        })
        #expect(local?.action == "Keep Windows")
        #expect(onlyHere.prompt(for: layout)?.alternative == "Reapply Here…")
        let onlyThere = try routes([there])
        #expect(onlyThere.prompt(for: layout, screenName: { names[$0] })?.action == "Focus Window")
        let both = try routes([there, here])
        let resume = try #require(both.prompt(for: layout, screenName: { names[$0] }))
        #expect(resume.choices.map(\.detail) == ["Desktop 1  ·  Here", "Desktop 1  ·  Studio"])
        let sameName = try #require(both.prompt(for: layout, screenName: { _ in "Studio" }))
        let number = main < second ? 2 : 1
        #expect(sameName.choices.last?.detail == "Desktop 1  ·  Studio \(number)")
        #expect(resume.selection == 0)
        #expect(resume.action == "Resume")
        desktop.currentSpaceByDisplay[second] = c
        let changed = try routes([there, here])
        #expect(!both.stillMatches(layout.file, changed))
        #expect(changed.destinations[layout.file]?.last?.origin.spaceID == c)
        #expect(try routes([there]).prompt(for: layout, screenName: { names[$0] })?.action == "Go to Desktop")
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.raiseRequests.isEmpty)
    }

    @Test func aVisibleDestinationFocusesOnlyItsOriginalMemberAndNeverRearranges() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let target = try #require(f.model.workspaceDesktop(on: f.other.id)?.0)
        var second = f.system.windows[0]
        second.id = .init(rawValue: "42:1:9")
        f.system.desktopObservation?.windowMembership[second.id] = [target.spaceID]
        f.system.windows.append(second)
        let source = try #require(f.model.observeWorkspace())
        #expect(!runtime.focusVisibleDesktop(target, from: source, members: []))
        #expect(runtime.focusVisibleDesktop(target, from: source, members: [second.id]))
        f.system.windows.removeLast()
        #expect(!runtime.focusVisibleDesktop(target, from: source, members: [second.id]))
        #expect(f.system.raiseRequests.map(\.0) == [second.id])
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.model.savedLayoutApplier?.lastRun == nil)
    }

    @Test func reviewedApplyRechecksThePlanAcrossAnAsynchronousHandoff() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = try #require(f.model.workspaceDesktop()?.0)
        let applier = try #require(f.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let positions = SavedLayoutPositionContext(file: f.url.lastPathComponent, store: .init(files: f.files))
        let preview = try applier.preview(f.document, displayID: f.other.id, positions: positions, reviewing: target)
        let review = try #require(preview.review)
        #expect(review.desktop == target)
        #expect(review.plan.assignments == ["one": f.system.windows[0].id])
        let arranged = try #require(preview.reviewedWindows)
        #expect(arranged.map(\.id) == [f.system.windows[0].id])
        #expect(arranged.first?.frame == review.plan.placements.first?.frame)
        var missing = preview
        missing.windows = []
        #expect(missing.confirmation() == nil)
        var requested: [DisplayID] = []
        let prompt = preview.confirmation(screenName: { id in
            requested.append(id)
            return "Studio"
        })
        #expect(prompt?.detail.contains("Studio") == true)
        #expect(requested == [target.displayID])
        #expect(f.system.frameWriteCounts.isEmpty)
        applier.prepareAppGroups = {
            f.system.windows[0].id = .init(rawValue: "42:2:1")
            f.system.desktopObservation?.windowMembership = [f.system.windows[0].id: [target.spaceID]]
        }
        #expect(f.model.applySavedLayoutAction(f.url.lastPathComponent, on: target, reviewed: review))
        await f.finish()
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(f.system.raiseRequests.isEmpty)
    }

    @Test func reviewedApplyRejectsADisconnectedDockDisplayWithoutReadingFocusOrGeometry() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = try #require(f.model.workspaceDesktop(on: f.other.id)?.0)
        let applier = try #require(f.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let preview = try applier.preview(f.document, displayID: target.displayID, reviewing: target)
        let review = try #require(preview.review)

        // The Dock display disappears before confirmation. The Space observation is still stale.
        f.system.availableDisplays = [f.system.mainDisplay]
        let focusReads = f.system.focusedWindowReadCount
        let snapshots = f.system.fullDisplayReadCount
        #expect(!f.model.applySavedLayoutAction(f.url.lastPathComponent, on: target, reviewed: review))
        #expect(f.system.focusedWindowReadCount == focusReads)
        #expect(f.system.fullDisplayReadCount == snapshots)
        #expect(!applier.isBusy)
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test func confirmedApplyKeepsItsDisplayAndExpiresWhenUndone() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let desktop = try #require(f.model.workspaceDesktop()?.0)
        let applier = try #require(f.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let file = f.url.lastPathComponent
        let positions = SavedLayoutPositionContext(file: file, store: .init(files: f.files))
        let preview = try applier.preview(f.document, displayID: f.other.id, positions: positions, reviewing: desktop)
        let review = try #require(preview.review)
        let wrong = SavedLayoutDesktop(displayID: f.system.mainDisplay.id, spaceID: .init(rawValue: 1))
        #expect(!f.model.applySavedLayoutAction(file, on: wrong, reviewed: review))
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.model.applySavedLayoutAction(file, on: desktop, reviewed: review))
        await f.finish()
        #expect(applier.lastRun?.result.placed == 1)
        let observation = try #require(f.system.desktopObservation)
        let state = try applier.snapshot()
        let session = try #require(state.sessionOwners?[desktop.displayID])
        #expect(applier.activeLayoutFile(for: session, in: observation) == file)
        #expect(applier.activeLayoutWindows(for: session) == [f.system.windows[0].id])
        var moved = observation
        moved.windowMembership[f.system.windows[0].id] = [desktop.spaceID, .init(rawValue: 1)]
        #expect(applier.activeLayoutFile(for: session, in: moved) == nil)
        await applier.undoLastApply(displayID: desktop.displayID)
        #expect(applier.activeLayoutFile(for: session, in: observation) == nil)
        #expect(applier.activeLayoutWindows(for: session).isEmpty)
    }

    @Test func vacantSlotsShowTheirPositionsAndOfferOnlyVerifiedClosedApps() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = try #require(f.model.workspaceDesktop(on: f.other.id)?.0)
        let applier = try #require(f.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let app = ApplicationChoice(bundleIdentifier: "com.example.Second", name: "Second", url: f.root)
        var document = f.document
        let slot = SavedLayoutSlot(id: "second", bundleID: app.id)
        let rect = NormalizedRect(x: 0.65, y: 0.10, width: 0.3, height: 0.6)
        document.slots.append(slot)
        document.windows.append(.init(slot: slot.id, rect: rect))
        applier.application = { $0 == app.id ? app : nil }
        var preview = try applier.preview(document, displayID: target.displayID, reviewing: target)
        #expect(preview.slotsToOpen == [slot])
        #expect(preview.vacantFrames == [rect.frame(in: f.other.visibleFrame)])
        let candidates = applier.appsToOpen(for: preview.slotsToOpen + [slot], running: [])
        #expect(candidates == [app])
        #expect(applier.appsToOpen(for: [slot], running: [app.id.lowercased()]).isEmpty)
        #expect(preview.confirmation(canOpenApps: true)?.alternative == "Open Apps…")
        #expect(preview.confirmation()?.alternative == nil)
        preview.rows = [.init(slot: slot, appName: app.name, status: .onAnotherDesktop)]
        #expect(preview.slotsToOpen.isEmpty)
        preview.rows = [.init(slot: slot, appName: app.name, status: .notInstalled)]
        #expect(preview.slotsToOpen.isEmpty)
        applier.application = { _ in .init(bundleIdentifier: "wrong", name: "Unrelated", url: f.root) }
        #expect(applier.appsToOpen(for: [slot], running: []).isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(applier.lastRun == nil)
    }

    @Test func gapsFollowTheFittedPanesOnTheChosenDisplay() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let desktop = try #require(f.model.workspaceDesktop(on: f.other.id)?.0)
        let applier = try #require(f.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let doc = SavedLayoutDocument(name: "Two panes", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.6, 0.4], children: [.slot("one"), .slot("two")]),
            slots: f.document.slots + [.init(id: "two", bundleID: "com.example.Second")], paneGap: 12)
        let preview = try applier.preview(doc, displayID: desktop.displayID, reviewing: desktop)
        let plan = try #require(preview.review?.plan)
        guard case let .bento(layout) = plan.targetSession else { Issue.record("Expected Adaptive layout"); return }
        let frames = layout.vacantFrames(in: f.other.visibleFrame)
        #expect(frames.count == 1)
        #expect(preview.vacantFrames == Array(frames.values))
        #expect(f.system.frameWriteCounts.isEmpty)
    }

    @Test func sourceDisplayChangeInvalidatesReviewedTransfers() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let target = try #require(f.model.workspaceDesktop()?.0)
        let applier = try #require(f.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let preview = try applier.preview(f.document, displayID: f.other.id, reviewing: target)
        let review = try #require(preview.review)
        let transfer = SavedLayoutRequestedTransfer(source: .init(displayID: f.system.mainDisplay.id, spaceID: .init(rawValue: 1)),
                                                    destination: target, reusesExistingWindow: true)
        #expect(review.matches(review.plan, transfers: [:]))
        #expect(!review.matches(review.plan, transfers: [f.system.windows[0].id: transfer]))
    }
}
