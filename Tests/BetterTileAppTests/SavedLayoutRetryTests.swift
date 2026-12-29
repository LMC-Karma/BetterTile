// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// A window can refuse its place. Apply then tries again, and keeps to what the user agreed to or chose.
@MainActor @Suite(.appTestApplication) struct SavedLayoutRetryTests {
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

    struct Refusal: CustomTestStringConvertible, Sendable {
        /// The first pane, and where the windows of each app are: 1 is this desktop, 5 is the other display.
        var pane = "Pages|Mail", pages: [UInt64] = [1], mail: UInt64 = 5, notes: UInt64 = 1
        /// The first window of Pages keeps its place, or it takes the place and stays wider than the display.
        var isTooWide = false
        /// Mail opens between two tries.
        var mailIsLate = false
        /// Mail gets the first pane then.
        var usesMail = false
        var testDescription: String { "\(pane): Pages \(pages), Mail \(mail), Notes \(notes)\(isTooWide ? ", too wide" : "")\(mailIsLate ? ", late" : "")" }
    }

    /// The confirmation showed Pages and Notes, and nothing about Mail. Pages refuses its pane. Another window of this
    /// desktop can take the pane. One of the other display stays there, because the user never agreed to move it. One
    /// that opens meanwhile stays too.
    @Test(arguments: [
        .init(),
        .init(isTooWide: true),
        .init(pane: "Pages", pages: [1, 5]),
        .init(pages: [5]),
        .init(notes: 5),
        .init(mail: 1, usesMail: true),
        .init(mail: 1, mailIsLate: true)
    ] as [Refusal])
    func aRetryMovesOnlyWindowsOfTheConfirmation(_ refusal: Refusal) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let pages = refusal.pages.map { world.add("Pages", on: $0) }
        var mail = refusal.mailIsLate ? nil : world.add("Mail", on: refusal.mail)
        let notes = world.add("Notes", on: refusal.notes)
        await world.tour()
        await applier.prepareAppGroups()
        let document = DesktopWorld.columns(refusal.pane, "Notes")
        let shown = try #require(world.model.shownDesktop(on: world.screen.id))
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: shown)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        try #require(approval.gatheringApps == nil && approval.plan.assignments == ["pane-0": pages[0], "pane-1": notes])
        try #require(preview.steps.isEmpty && preview.confirmationDiagram?.moves.contains { $0.name == "Mail" } == false)
        if refusal.isTooWide { world.system.enforcedMinimumWidths[pages[0]] = world.screen.visibleFrame.size.width * 2 }
        else { world.system.ignoredFrameWriteWindowIDs = [pages[0]] }
        var before = world.frames
        let pause = applier.pause
        applier.pause = { [unowned world] in
            if mail == nil { mail = world.add("Mail", on: refusal.mail); before = before.merging(world.frames) { old, _ in old } }
            try await pause($0)
        }
        applier.start(document, displayID: world.screen.id, requiring: shown, reviewed: approval)
        await world.finishCommand()
        let message = applier.message ?? "-", late = try #require(mail)
        #expect(world.place(late) == refusal.mail && pages.map { world.place($0) } == refusal.pages, "\(message)")
        #expect((refusal.usesMail ? pages.dropFirst() : [late] + pages.dropFirst()).allSatisfy { world.frame($0) == before[$0] }, "\(message)")
        #expect(world.place(notes) == 1 && applier.lastPlan?.assignments == (refusal.usesMail ? ["pane-0": late, "pane-1": notes] : ["pane-1": notes]), "\(message)")
        #expect(applier.lastRun?.result.placed == (refusal.usesMail ? 2 : 1) && world.launcher.launches + world.newWindows == [], "\(message)")
        // The window that refused is the reason, and not a window that did not come.
        #expect(applier.lastRun?.result.issues.map(\.message) == [refusal.isTooWide ? "Pages is larger than its pane, so it floats." : "Pages did not move, so it stays where it is."])
    }

    /// The user chose one of two windows of Mail, and it refuses its place. Its pane stays empty: the other window
    /// is not the one that the user chose. Notes still gets its place.
    @Test(arguments: [(.bento, 1, 1), (.bento, 5, 5), (.tabbed, 1, 5), (.manual, 1, 1)] as [(LayoutMode, UInt64, UInt64)])
    func aChosenWindowThatRefusesIsNotReplaced(_ mode: LayoutMode, space: UInt64, otherSpace: UInt64) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        let chosen = world.add("Mail", on: space), other = world.add("Mail", on: otherSpace), notes = world.add("Notes", on: 1)
        await world.tour()
        await applier.prepareAppGroups()
        var document = mode == .manual ? DesktopWorld.halves("Mail", "Notes") : DesktopWorld.columns("Mail", "Notes")
        if mode == .tabbed {
            document.mode = .tabbed
            document.groups = document.slots.map { .init(id: "group-" + $0.id, slots: [$0.id], selected: $0.id) }
            document.layout = .split(axis: .vertical, ratios: [0.5, 0.5], children: document.groups.map { .group($0.id) })
        }
        let session = SavedLayoutApplySession(applier: applier)
        session.review(document: document, displayID: world.screen.id)
        try #require(session.choose(window: chosen, forSlot: "pane-0"), "\(session.problem ?? "-")")
        // A Manual layout accepts a window that stays larger, so there the app reports an error.
        if mode == .manual { world.system.failedFrameWriteNumbers[chosen] = Set(1...50) } else { world.system.ignoredFrameWriteWindowIDs = [chosen] }
        let before = world.frames
        session.apply(document: document, displayID: world.screen.id)
        await world.finishCommand()
        let message = applier.message ?? "-"
        #expect(world.place(other) == otherSpace && world.frame(other) == before[other], "\(message)")
        #expect(world.place(chosen) == space && world.frame(chosen) == before[chosen], "\(message)")
        #expect(applier.lastPlan?.assignments == ["pane-1": notes] && applier.lastPlan?.emptySlots == ["pane-0"], "\(message)")
        #expect(applier.lastRun?.result.placed == 1 && world.frame(notes) != before[notes], "\(message)")
        #expect(applier.lastRun?.result.issues.map(\.message) == ["Mail did not move, so it stays where it is."] && world.launcher.launches + world.newWindows == [])
    }

    /// macOS lists one window that BetterTile could not read yet. It belongs to Calendar, but the confirmation cannot
    /// know that, so it promises a new window for neither running app. It counts once for the two panes of Notes.
    @Test(arguments: [false, true]) func anUnreadWindowCanBelongToEveryRunningApp(_ notesHasWindow: Bool) async throws {
        let (world, applier) = try desktop()
        defer { world.close() }
        world.add("Mail", on: 1)
        let calendar = world.add("Calendar", on: 2), notes = notesHasWindow ? world.add("Notes", on: 3) : nil
        world.launcher.quit = ["com.example.Pages"]
        await world.tour()
        let read = applier.snapshot
        applier.snapshot = { var state = try read(); state.knownWindows.removeAll { $0.id == calendar }; return state }
        await applier.prepareAppGroups()
        let document = DesktopWorld.columns("Notes", "Notes", "Calendar", "Pages")
        let shown = try #require(world.model.shownDesktop(on: world.screen.id))
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: shown)
        #expect(preview.coming.map(\.source) == (notesHasWindow ? [.elsewhere, .unconfirmed, .unconfirmed, .newWindow] : [.unconfirmed, .newWindow, .unconfirmed, .newWindow]))
        #expect(preview.steps == ["Opens Pages.", "Looks for 2 Notes windows and opens any that are missing.",
                                  "Brings a window from Calendar or opens one if needed."])
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        #expect(approval.gatheringApps == ["com.example.notes", "com.example.calendar", "com.example.pages"])
        applier.start(document, displayID: world.screen.id, requiring: shown, reviewed: approval)
        await world.finishCommand()
        #expect(world.place(calendar) == 1 && notes.map { world.place($0) == 1 } != false && applier.lastRun?.result.placed == 4, "\(applier.message ?? "-")")
        #expect((world.launcher.launches + world.newWindows).sorted() == (notesHasWindow ? [] : ["com.example.Notes"]) + ["com.example.Notes", "com.example.Pages"])
    }
}
