// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Apply brings the windows of a layout while things change.
@MainActor @Suite(.appTestApplication) struct SavedLayoutGatheringTests {
    /// Calendar supplies a window while Apply waits for Notes. It is
    /// already a choice of the empty pane, so no request is necessary.
    @Test(arguments: [false, true], ["waiting for Notes", "before Pages"])
    func anAlternativeThatArrivesFillsThePane(_ explicit: Bool, _ when: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let mail = world.add("Mail", on: 1)
        let calendar = "com.example.Calendar", needsNotes = when == "before Pages"
        world.launcher.quit = [calendar, "com.example.Pages"]
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let layout = needsNotes ? DesktopWorld.columns("Mail", "Notes", "Pages|Calendar") : DesktopWorld.columns("Mail", "Notes|Calendar")
        world.launcher.started["com.example.Notes"] = world.model.clock.now - .seconds(7)
        world.onPause = { [unowned world] in
            guard world.runtime.setup.progress?.contains("Notes") == true, world.launcher.quit.remove(calendar) != nil else { return }
            if needsNotes { world.open("Notes") }
            world.open("Calendar")
        }
        let choices = explicit ? [layout.slots[0].id: mail] : [:]
        applier.start(layout, displayID: world.screen.id, choices: choices)
        await world.finishCommand()
        #expect(!world.launcher.quit.contains(calendar))
        #expect(applier.lastRun?.result.placed == layout.slots.count && world.system.windows.count == layout.slots.count)
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
    }

    /// The user snaps Mail while Apply starts or gets its windows. The snap wins, and Apply opens nothing more.
    /// Another start is a new choice, so the snap from before does not stop it.
    @Test(arguments: [LayoutMode.manual, .bento], ["start", "first look", "waiting for Notes", "Notes opened"])
    func aSnapBeforeTheFirstPlanWins(_ mode: LayoutMode, _ when: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let mail = world.add("Mail", on: 1), notes = "com.example.Notes", pages = "com.example.Pages"
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        world.launcher.quit = [notes, pages]
        var layout = DesktopWorld.columns("Mail", "Notes", "Pages")
        if mode == .manual {
            (layout.mode, layout.layout) = (.manual, nil)
            layout.windows = (0..<3).map { .init(slot: "pane-\($0)", rect: .init(x: Double($0) / 3, y: 0, width: 1.0 / 3, height: 1)) }
        }
        // Notes needs a moment for its first window. Every other app has one at once.
        let opens = world.launcher.opens
        var pauses = 0
        world.launcher.opens = { if $0 != notes { opens($0) } }
        var snapped: BTRect?, writes = 0
        func snap() {
            world.system.focusedID = mail
            world.model.perform(.rightHalf)
            snapped = world.frame(mail)
            writes = world.system.frameWriteCounts[mail, default: 0]
        }
        world.onPause = { [unowned world] in
            if snapped == nil, when == "first look" { snap() }
            guard world.launcher.launches.first == notes else { return }
            pauses += 1
            if pauses == 3, snapped == nil, when == "waiting for Notes" { snap() }
            if pauses == 6 { opens(notes) }
            if pauses == 7, snapped == nil { snap() }
        }
        applier.start(layout, displayID: world.screen.id)
        if when == "start" { snap() }
        await world.finishCommand()
        let kept = try #require(snapped)
        #expect(kept.minX > world.screen.visibleFrame.midX - 2 && world.frame(mail) == kept, "\(applier.message ?? "-")")
        #expect(world.system.frameWriteCounts[mail, default: 0] == writes && applier.lastRun?.result.placed == 0)
        #expect(applier.lastRun?.result.issues.map(\.message) == [SavedLayoutCommitRefusal.mutationChanged.message])
        // Notes can get a second request, because it has no window yet.
        #expect(world.launcher.launches.isEmpty == ["start", "first look"].contains(when) && !world.launcher.launches.contains(pages))
        #expect(!applier.canUndo)

        world.launcher.opens = opens
        applier.start(layout, displayID: world.screen.id)
        await world.finishCommand()
        #expect(applier.lastRun?.result.placed == 3 && world.frame(mail) != kept, "\(applier.message ?? "-")")
    }

    /// These do not replace the layout: a snap before the start, a snap on the other display, and a window that Apply brings.
    @Test(arguments: ["no command", "before the start", "other display", "brought window"])
    func applyGoesOnWithoutANewerCommandOnItsDisplay(_ command: String) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let mail = world.add("Mail", on: 1), music = world.add("Music", on: 5)
        let calendar = command == "brought window" ? world.add("Calendar", on: 2) : nil
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        world.launcher.quit = ["com.example.Notes"]
        var snapped: BTRect?
        world.onPause = { [unowned world] in
            guard command == "other display", snapped == nil, world.runtime.setup.progress?.contains("Notes") == true else { return }
            world.system.focusedID = music
            world.model.perform(.rightHalf)
            snapped = world.frame(music)
        }
        if command == "before the start" {
            world.system.focusedID = mail
            world.model.perform(.rightHalf)
        }
        let layout = calendar == nil ? DesktopWorld.columns("Mail", "Notes") : DesktopWorld.columns("Mail", "Calendar", "Notes")
        applier.start(layout, displayID: world.screen.id)
        await world.finishCommand()
        #expect(applier.lastRun?.result.placed == layout.slots.count && world.launcher.launches == ["com.example.Notes"], "\(applier.message ?? "-")")
        #expect(try #require(world.frame(mail)).minX < 20 && calendar.map { world.place($0) == 1 } != false)
        #expect((snapped != nil) == (command == "other display") && (snapped == nil || world.frame(music) == snapped))
    }

    /// A snap ends the second Apply while Notes opens. The Undo of the first one stays, also after Escape.
    @Test(arguments: [false, true]) func aSnapWhileAnAppOpensKeepsTheEarlierUndo(_ escape: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), music = world.add("Music", on: 1)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let original = [world.frame(mail), world.frame(music)]
        let first = try await world.apply(DesktopWorld.halves("Mail", "Music"))
        try #require(first.result.placed == 2 && applier.canUndo)
        world.launcher.quit = ["com.example.Notes"]
        var snapped = false
        world.onPause = { [unowned world] in
            guard !snapped, world.runtime.setup.progress?.contains("Notes") == true else { return }
            snapped = true
            world.system.focusedID = mail
            world.model.perform(.rightHalf)
            if escape { applier.cancel() }
        }
        let second = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        try #require(snapped)
        #expect(second.result.placed == 0 && applier.canUndo)
        #expect((second.result.issues.first?.kind == .stopped) == escape, "\(applier.message ?? "-")")
        applier.startUndo()
        await world.finishCommand()
        #expect([world.frame(mail), world.frame(music)] == original, "\(applier.message ?? "-")")
    }

    /// The one Notes window belongs to its own pane. The next pane can use Calendar.
    @Test(arguments: [false, true], [false, true])
    func aSpareWindowComesBeforeOpeningTheNextChoice(_ spare: Bool, explicit: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 1)
        if spare { world.add("Notes", on: 1) }
        let calendar = "com.example.Calendar"
        world.launcher.quit = [calendar]
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let layout = DesktopWorld.columns("Mail", "Notes", "Notes|Calendar")
        world.launcher.started["com.example.Notes"] = world.model.clock.now - .seconds(7)
        let choices = explicit ? [layout.slots[0].id: mail] : [:]
        applier.start(layout, displayID: world.screen.id, choices: choices)
        await world.finishCommand()
        #expect(applier.lastRun?.result.placed == 3)
        #expect(world.system.windows.count == 3 && world.newWindows.isEmpty)
        #expect(world.launcher.launches == (spare ? [] : [calendar]))
    }

    /// While Notes prepares its first or second window, the chosen Mail
    /// window can go away. A temporary failure to count is safe to retry.
    @Test(arguments: [("reopen", "closed"), ("new window", "closed"), ("new window", "closed during menu"),
                      ("new window", "hidden during menu"), ("new window", "minimized during menu"),
                      ("new window", "moved during menu"),
                      ("reopen", "missing count"), ("new window", "missing count"),
                      ("reopen", "arrived during count"), ("new window", "arrived during count")])
    func aPendingRequestStillNeedsTheChosenWindow(_ request: String, _ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let chosen = world.add("Mail", on: 1), notes = "com.example.Notes"
        world.add("Mail", on: 1)
        let another = request == "new window"
        if another { world.add("Notes", on: 1) }
        await world.tour()
        world.launcher.started[notes] = world.model.clock.now - .seconds(7)
        let doc = another ? DesktopWorld.columns("Mail", "Notes", "Notes") : DesktopWorld.columns("Mail", "Notes")
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let session = SavedLayoutApplySession(applier: applier)
        session.review(document: doc, displayID: world.screen.id)
        try #require(session.choose(window: chosen, forSlot: doc.slots[0].id))
        var changed = false
        let close = { [unowned world] in changed = true; world.remove(chosen) }
        if change == "missing count" || change == "arrived during count" {
            let gather = try #require(applier.gather)
            applier.gather = { [unowned world] target, count in
                var reads = 0
                return await gather(target) {
                    reads += 1
                    if change == "missing count", reads == 2 { changed = true; return nil }
                    if change == "arrived during count", !changed, world.runtime.setup.progress?.contains("Notes") == true {
                        changed = true
                        world.open("Notes")
                    }
                    return await count()
                }
            }
        } else if change.hasSuffix("during menu") {
            world.launcher.duringMenu = { [unowned world] in
                changed = true
                switch change {
                case "hidden during menu": world.edit(chosen) { $0.isHidden = true }
                case "minimized during menu": world.minimize(chosen)
                case "moved during menu": world.system.desktopObservation?.windowMembership[chosen] = [.init(rawValue: 2)]
                default: world.remove(chosen)
                }
            }
        } else {
            world.onPause = { [unowned world] in
                if !changed, world.runtime.setup.progress?.contains("Notes") == true { close() }
            }
        }
        session.apply(document: doc, displayID: world.screen.id)
        await world.finishCommand()
        #expect(changed)
        if change == "missing count" || change == "arrived during count" {
            #expect(world.launcher.launches + world.newWindows == (change == "missing count" ? [notes] : []))
            #expect(applier.lastRun?.result.placed == doc.slots.count && applier.lastPlan?.assignments["pane-0"] == chosen)
        } else {
            #expect(session.problem == SavedLayoutApplySession.unavailableChoice, "\(applier.message ?? "-")")
            #expect(world.launcher.launches + world.newWindows == [])
        }
    }

    /// The app's panel counts as a regular window on alternating reads.
    /// A new inventory must not restart gathering indefinitely.
    @Test(arguments: [1, 2, 20]) func inconsistentReadsCannotKeepGatheringBusy(_ changesUntilReady: Int) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let app = "com.example.Notes", other = "com.example.Pages"
        world.add("Mail", on: 1)
        let id = world.add("Notes", on: 1)
        await world.tour()
        world.launcher.quit.insert(other)
        let target = try #require(world.model.shownDesktop(on: world.screen.id))
        let tour = WorkspaceTour(runtime: world.runtime, actions: world.actions, command: "Apply", since: 0, usesSetup: false)
        let gathering = WindowGathering(tour: tour, model: world.model, actions: world.actions, launcher: world.launcher,
            apps: [app, other], needs: [target: [app.lowercased(): 1, other.lowercased(): 1]])
        var changes = 0
        world.onLook = { [unowned world] in
            world.edit(id) { $0.isFloating = changes < changesUntilReady }
        }
        world.launcher.onHiddenCheck = { [unowned world] key in
            guard key == app else { return }
            changes += 1
            world.edit(id) { $0.isFloating = false }
        }
        let left = try await gathering.fill(target)
        #expect(changes > 0 && changes <= 3)
        #expect(left == (changesUntilReady > 2 ? [app.lowercased()] : []))
        #expect(gathering.takeReasons().map(\.reason) == (changesUntilReady > 2 ? [.changingWindows] : []))
        #expect(world.newWindows.isEmpty && world.launcher.launches == [other])
    }

    /// An unread window on another desktop can belong to a different
    /// app. A hidden app can also have no window for this layout.
    @Test(arguments: ["Notes", "Calendar", "hidden"])
    func applyHereChecksForAWindowBeforeOpeningOne(_ source: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.add("Mail", on: 1)
        let other = source == "hidden" ? nil : world.add(source, on: 2)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let read = applier.snapshot
        applier.snapshot = {
            var state = try read()
            state.knownWindows.removeAll { $0.id == other }
            return state
        }
        if source == "hidden" { applier.isHiddenApplication = { $0.id == "com.example.Notes" } }
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns("Mail", "Notes")
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        #expect(preview.steps == ["Brings a window from Notes or opens one if needed."])
        #expect(approval.gatheringApps == ["com.example.notes"])
        #expect(world.newWindows.isEmpty && world.launcher.launches.isEmpty)
        applier.start(document, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(applier.lastRun?.result.placed == 2)
        #expect(world.launcher.launches == (source == "Notes" ? [] : ["com.example.Notes"]))
        #expect(world.newWindows.isEmpty)
        if let other { #expect(world.place(other) == (source == "Notes" ? 1 : 2)) }
    }

    private func preferenceWorld() async throws -> DesktopWorld {
        let world = try DesktopWorld(mode: .manual)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.add("Mail", on: 1)
        await world.tour()
        return world
    }

    private func previewWorld() throws -> DesktopWorld {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        world.launcher.quit = ["com.example.Notes", "com.example.Pages"]
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.runtime.applyActions = { [unowned world] in world.actions }
        let applier = try #require(world.model.savedLayoutApplier)
        world.identifyAllWindows(for: applier)
        return world
    }

    /// Mail can already be in the plan. Apply can use that window for either pane, but only once.
    @Test(arguments: [(5, "transfer"), (5, "two choices"), (5, "chosen window"), (2, "other desktop"), (1, "minimized"), (1, "local")])
    func thePreviewCountsEachMailWindowOnce(space: UInt64, source: String) async throws {
        let world = try previewWorld()
        defer { world.close() }
        let mail = world.add("Mail", on: space)
        if source == "minimized" { world.minimize(mail) }
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns(source == "two choices" ? "Pages|Mail" : "Mail", "Mail|Notes")
        let choices = source == "chosen window" ? [document.slots[0].id: mail] : [:]
        let preview = try applier.preview(document, displayID: world.screen.id, choices: choices, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        #expect(approval.transfers.keys.contains(mail) == (space == 5))
        let predicted = preview.rows.compactMap { row -> String? in
            if let app = row.coming { return app.bundleID }
            if case let .matched(window) = row.status { return window.bundleIdentifier }
            return nil
        }
        #expect(predicted == ["com.example.Mail", "com.example.Notes"])
        #expect(preview.coming.filter { !$0.isOpen }.map(\.bundleID) == ["com.example.Notes"], "\(preview.steps)")
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(world.place(mail) == (source == "minimized" ? nil : space))
        applier.start(document, displayID: world.screen.id, choices: choices, requiring: desktop, reviewed: choices.isEmpty ? approval : nil)
        await world.finishCommand()
        #expect(world.place(mail) == 1 && applier.lastRun?.result.placed == 2)
        #expect(world.newWindows.isEmpty && world.launcher.launches == ["com.example.Notes"])
    }

    struct Supply: Sendable, CustomTestStringConvertible {
        var panes = ["Notes", "Notes"]
        /// The desktop of each open window of Notes.
        var notes: [UInt64] = []
        var state = "open"
        let coming: [String]
        var testDescription: String { "\(panes) \(state) on \(notes)" }
    }
    nonisolated static let supplies: [Supply] = [
        .init(notes: [2], coming: ["Notes comes", "Notes opens"]),
        .init(notes: [2, 3], coming: ["Notes comes", "Notes comes"]),
        .init(notes: [1], coming: ["Notes opens"]),
        .init(panes: ["Notes", "Notes", "Notes"], notes: [1, 2], coming: ["Notes comes", "Notes opens"]),
        .init(notes: [1], state: "chosen", coming: ["Notes opens"]),
        // The window on the other display has its own line in the dialog.
        .init(notes: [5], coming: ["Notes opens"]),
        .init(notes: [5], state: "chosen", coming: ["Notes opens"]),
        .init(notes: [5, 2], state: "chosen", coming: ["Notes comes"]),
        .init(panes: ["Notes", "Notes", "Notes"], notes: [5], state: "chosen", coming: ["Notes opens", "Notes opens"]),
        .init(panes: ["Notes", "Notes", "Notes"], notes: [5, 2], state: "chosen", coming: ["Notes comes", "Notes opens"]),
        .init(notes: [1], state: "minimized", coming: ["Notes comes", "Notes opens"]),
        .init(notes: [1], state: "hidden", coming: ["Notes comes", "Notes opens"]),
        // A dialog is not a window for a pane.
        .init(notes: [1], state: "floating", coming: ["Notes opens", "Notes opens"]),
        // macOS lists the window, but BetterTile did not read it yet.
        .init(notes: [2], state: "unread", coming: ["Notes may open", "Notes opens"]),
        .init(state: "closed", coming: ["Notes opens", "Notes opens"]),
        // Mail comes for the first pane, so the window of Notes that is here goes to the second one.
        .init(panes: ["Notes|Mail", "Notes", "Notes"], notes: [1], coming: ["Mail comes", "Notes is here", "Notes opens"])
    ]

    /// Notes runs, and the layout has more panes for it than it has windows. The preview says which windows come
    /// and which ones Notes has to open, and Apply then does exactly that.
    @Test(arguments: supplies)
    func thePreviewCountsWindowsThatComeApartFromNewOnes(_ supply: Supply) async throws {
        let (panes, notes, state, coming) = (supply.panes, supply.notes, supply.state, supply.coming)
        let world = try previewWorld()
        defer { world.close() }
        world.launcher.quit = ["com.example.Pages"]
        world.add("Calendar", on: 1)
        if panes.count == 3, notes == [1] { world.add("Mail", on: 2) }
        let ids = notes.map { world.add("Notes", on: $0, .init(x: world.display(of: $0).frame.minX, y: 80, width: 300, height: 460), process: 200) }
        if state == "minimized" { world.minimize(ids[0]) }
        await world.tour()
        if state == "hidden" { world.edit(ids[0]) { $0.isHidden = true } }
        if state == "floating" { world.edit(ids[0]) { $0.isFloating = true } }
        let applier = try #require(world.model.savedLayoutApplier)
        let read = applier.snapshot
        if state == "unread" { applier.snapshot = { var state = try read(); state.knownWindows.removeAll { ids.contains($0.id) }; return state } }
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = panes.count == 3 ? DesktopWorld.columns(panes[0], panes[1], panes[2]) : DesktopWorld.columns(panes[0], panes[1])
        let choices = state == "chosen" ? [document.slots[0].id: ids[0]] : [:]
        let preview = try applier.preview(document, displayID: world.screen.id, choices: choices, reviewing: desktop)
        let predicted = preview.coming.map { app -> String in
            switch app.source {
            case .here: "\(app.name) is here"
            case .elsewhere: "\(app.name) comes"
            case .unconfirmed: "\(app.name) may open"
            case .newWindow: "\(app.name) opens"
            }
        }
        #expect(predicted == coming, "\(preview.steps)")
        if state == "unread" {
            #expect(preview.steps == ["Looks for 2 Notes windows and opens any that are missing."])
        }
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        // Here only "opens" lets Apply open an app. Mail only comes, so it stays closed if its window goes.
        #expect(approval.gatheringApps == (coming.contains("Notes opens") ? ["com.example.notes"] : []))
        applier.start(document, displayID: world.screen.id, choices: choices, requiring: desktop, reviewed: choices.isEmpty ? approval : nil)
        await world.finishCommand()
        #expect(world.launcher.launches + world.newWindows == coming.filter { $0 == "Notes opens" }.map { _ in "com.example.Notes" },
                "asked \(world.newWindows), launched \(world.launcher.launches), \(applier.message ?? "-")")
        #expect(ids.allSatisfy { world.place($0) == 1 } && applier.lastRun?.result.placed == panes.count, "\(applier.message ?? "-")")
        if let selected = choices[document.slots[0].id] {
            let left = try #require(world.frame(selected))
            let actual = world.system.windows.filter { $0.bundleIdentifier == "com.example.Notes" }
            #expect(actual.count == panes.count)
            #expect(actual.allSatisfy { $0.id == selected || $0.frame.midX > left.midX }, "\(selected) in \(world.frames)")
        }
    }

    /// An unrelated pane can start Notes. Moving Mail for the other pane does not authorize starting Mail,
    /// and bringing Pages does not authorize starting Pages.
    @Test(arguments: [false, true]) func aTransferDoesNotApproveOpeningTheApp(_ prefersPages: Bool) async throws {
        let world = try previewWorld()
        defer { world.close() }
        let mail = world.add("Mail", on: 5)
        let pages = prefersPages ? world.add("Pages", on: 2) : nil
        if prefersPages { world.launcher.quit.remove("com.example.Pages") }
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns(prefersPages ? "Pages|Mail" : "Mail|Pages", "Notes")
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        #expect(approval.gatheringApps == (prefersPages ? ["com.example.notes"] : ["com.example.notes", "com.example.pages"]))
        let diagram = try #require(preview.confirmationDiagram)
        #expect(diagram.moves.map(\.name) == (prefersPages ? [] : ["Mail"]))
        #expect(Set(diagram.panes.flatMap(\.names)) == [prefersPages ? "Pages" : "Mail", "Notes"])
        if let pages {
            world.remove(pages)
            world.launcher.quit.insert("com.example.Pages")
        }
        world.remove(mail)
        world.launcher.quit.insert("com.example.Mail")
        applier.start(document, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(Set(world.launcher.launches) == (prefersPages ? ["com.example.Notes"] : ["com.example.Notes", "com.example.Pages"]))
        #expect(world.newWindows.isEmpty && applier.lastRun?.result.placed == (prefersPages ? 1 : 2))
    }

    /// "Brings Mail" moves a window that exists. When that window goes away after the confirmation,
    /// Apply does not open Mail: it does not start it, reopen it or ask it for a window.
    @Test(arguments: [(UInt64(2), true), (2, false), (1, true), (1, false)])
    func aBroughtAppStaysClosedWhenItsWindowGoes(space: UInt64, quits: Bool) async throws {
        let world = try previewWorld()
        defer { world.close() }
        world.add("Notes", on: 1)
        let mail = world.add("Mail", on: space)
        if space == 1 { world.minimize(mail) }
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let document = DesktopWorld.columns("Mail", "Notes")
        let preview = try applier.preview(document, displayID: world.screen.id, reviewing: desktop)
        try #require(preview.steps == ["Brings Mail to this desktop."])
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        world.remove(mail)
        if quits { world.launcher.quit.insert("com.example.Mail") }
        applier.start(document, displayID: world.screen.id, requiring: desktop, reviewed: approval)
        await world.finishCommand()
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty,
                "asked \(world.newWindows), launched \(world.launcher.launches)")
        #expect(applier.lastRun?.result.placed == 1, "\(applier.message ?? "-")")
    }

    /// Mail comes for one pane. Only when Notes cannot come does the other pane need another Mail window.
    @Test(arguments: [(false, false), (true, false), (true, true)])
    func aWindowBroughtForOnePaneStillAllowsAnother(stuck: Bool, mailRefuses: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.model.configuration.resultPills = .never
        world.runtime.displayName = { _ in nil }
        world.runtime.readModifiers = { [] }
        let mail = world.add("Mail", on: 2), notes = world.add("Notes", on: 3)
        await world.tour()
        if stuck { world.stuck = [notes] }
        if mailRefuses { world.launcher.opens = { _ in } }
        let run = try await world.apply(DesktopWorld.columns("Mail|Notes", "Mail"))
        #expect(world.current == 1 && world.place(mail) == 1 && world.place(notes) == (stuck ? 3 : 1))
        #expect(world.launcher.launches.isEmpty)
        #expect(world.newWindows == (stuck ? ["com.example.Mail"] : []))
        if mailRefuses {
            #expect(run.result.placed == 1 && run.result.issues.contains { $0.kind == .notRunning })
        } else {
            #expect(run.result.placed == 2 && run.presentation.severity == .success, "\(run.presentation.pillDetail)")
        }
    }

    /// The first three apps quit before showing a window. The fourth can fill the pane.
    @Test func applyReachesTheFourthPreference() async throws {
        let world = try await preferenceWorld()
        defer { world.close() }
        let choices = ["Writer", "Editor", "Text", "Pages"]
        let apps = choices.map { "com.example." + $0 }
        world.launcher.quit = Set(apps)
        world.launcher.opens = { [unowned world] app in
            if app == "com.example.Pages" { world.open("Pages") }
            else { world.launcher.quit.insert(app) }
        }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let layout = DesktopWorld.columns("Mail", choices.joined(separator: "|"))
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        let preview = try applier.preview(layout, displayID: world.screen.id)
        #expect(preview.steps.contains { $0.contains("Editor") && $0.contains("Pages") })
        #expect(world.launcher.launches.isEmpty)
        let run = try await world.apply(layout)
        #expect(world.launcher.launches == apps)
        #expect(world.newWindows.isEmpty && run.result.placed == 2 && run.presentation.severity == .success)
    }

    /// An App Group can have more members than a pane can list directly.
    @Test func applyExhaustsAnAppGroupWithoutAskingTwice() async throws {
        let world = try await preferenceWorld()
        defer { world.close() }
        let apps = (1...17).map { "com.example.Editor\($0)" }
        let off = "com.example.Off"
        world.model.configuration.applicationRules.set(.ignoreEverywhere, for: off)
        await world.model.savedLayoutApplier?.prepareAppGroups()
        let group = AppGroup(name: "Editors", apps: ([off] + apps).map { .init(bundleID: $0) })
        try world.model.appGroupsStore.save(.init(groups: [group]))
        var layout = DesktopWorld.columns("Mail", "Editor1")
        layout.slots[1].prefer.append(.group("Editors"))
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.launcher.quit = Set(apps + [off])
        let applier = try #require(world.model.savedLayoutApplier)
        let preview = try applier.preview(layout, displayID: world.screen.id)
        #expect(preview.steps.contains { $0.contains("Editor17") })
        #expect(!preview.steps.contains { $0.contains("Off") })
        world.launcher.opens = { [unowned world] app in world.launcher.quit.insert(app) }
        let run = try await world.apply(layout)
        #expect(world.launcher.launches == apps)
        #expect(world.newWindows.isEmpty && run.result.placed == 1)
        #expect(run.result.issues.contains { $0.slotID == layout.slots[1].id && $0.kind == .notRunning })
    }

    /// App Group membership can change without changing the layout file.
    /// A confirmed fallback stays available, but a new member cannot start.
    @Test(arguments: [false, true]) func applyHereKeepsTheReviewedGroupMembers(_ keepFallback: Bool) async throws {
        let world = try await preferenceWorld()
        defer { world.close() }
        let applier = try #require(world.model.savedLayoutApplier)
        await applier.prepareAppGroups()
        func group(_ names: [String]) throws {
            let editors = AppGroup(name: "Editors", apps: names.map { .init(bundleID: "com.example." + $0) })
            try world.model.appGroupsStore.save(.init(groups: [editors]))
        }
        try group(["Notes", "Pages"])
        var doc = DesktopWorld.columns("Mail", "Notes")
        doc.slots[1].prefer = [.group("Editors")]
        let file = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(doc))
        world.model.savedLayoutActions.refresh()
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.launcher.quit = ["com.example.Notes", "com.example.Pages", "com.example.Music"]
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let preview = try applier.preview(doc, displayID: world.screen.id, reviewing: desktop)
        try #require(preview.steps.joined().contains("Pages") && !preview.steps.joined().contains("Music"))
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        try group(keepFallback ? ["Music", "Pages"] : ["Music"])
        try #require(world.model.applySavedLayoutAction(file.lastPathComponent, on: desktop, reviewed: approval))
        await world.finishCommand()
        #expect(world.launcher.launches == (keepFallback ? ["com.example.Pages"] : []))
        #expect(applier.lastRun?.result.placed == (keepFallback ? 2 : 1))
        #expect(world.newWindows.isEmpty)
    }

    @Test func applyHereCanBringBackTheOtherFocusWindows() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        await world.startFocusMode(mail)
        try #require(world.system.windows.first(where: { $0.id == notes })?.isMinimized == true)
        let applier = try #require(world.model.savedLayoutApplier)
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.runtime.applyActions = { [unowned world] in world.actions }
        let doc = DesktopWorld.columns("Mail", "Notes")
        let file = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(doc))
        world.model.savedLayoutActions.refresh()
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let preview = try applier.preview(doc, displayID: world.screen.id, reviewing: desktop)
        let approval = try #require(preview.reviewForApply(endingFocus: world.model.isInFocusMode(world.screen.id)))
        try #require(world.model.applySavedLayoutAction(file.lastPathComponent, on: desktop, reviewed: approval))
        await world.finishCommand()
        #expect(applier.lastRun?.result.placed == 2 && world.model.focusModeDesktops.isEmpty)
        #expect(world.system.windows.first(where: { $0.id == notes })?.isMinimized == false)
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
    }

    /// A previously verified desktop cannot stand in for a missing observation.
    @Test(arguments: ["capture", "apply", "undo"])
    func aCommandWithoutDesktopObservationLeavesWindowsAndFilesAlone(_ command: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.model.hasAccessibilityPermission = true
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.add("Mail", on: 1)
        world.add("Calendar", on: 1)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let layout = DesktopWorld.halves("Calendar", "Mail")
        if command == "undo" {
            _ = try await world.apply(layout)
            await world.finishCommand()
            try #require(applier.canUndo)
        }
        let before = world.frames
        world.model.statusMessage = nil
        world.system.desktopObservation = nil
        switch command {
        case "capture": world.model.saveCurrentLayout(on: world.screen.id)
        case "apply": applier.start(layout, displayID: world.screen.id)
        default: world.model.undoApply(on: world.screen.id)
        }
        await world.finishCommand()
        #expect(world.frames == before)
        #expect(world.visits.isEmpty && world.carryTries.isEmpty && world.launcher.launches.isEmpty)
        #expect(try world.model.savedLayoutActions.files.entries().isEmpty)
        #expect(world.model.statusMessage?.isEmpty == false)
    }

    /// macOS can refuse one read of the windows. Apply asks again, and does not put a window of another app into the pane.
    @Test(arguments: [1, 2]) func aReadThatFailsOnceDoesNotChooseAnotherWindow(_ n: Int) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        let music = w.add("Music", on: 1)
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 2)
        await w.tour()
        let a = try #require(w.model.savedLayoutApplier)
        let read = a.snapshot, original = w.frame(music)
        var i = 0
        a.snapshot = {
            i += 1
            if i == n { throw SavedLayoutFileError(message: "Desktop observations are unavailable. Saved Layouts are paused.") }
            return try read()
        }
        let run = try await w.apply(DesktopWorld.halves("Mail", "Notes"))
        #expect(w.place(notes) == 1 && w.frame(music) == original, "read \(n) of \(i), Notes on \(w.place(notes) ?? 0), Music moved \(w.frame(music) != original), \(run.presentation.message), pill \(run.presentation.pillDetail), issues \(run.presentation.issues)")
    }

    /// macOS can refuse some steps in a row. When it never goes back, the result says so.
    @Test(arguments: [false, true]) func theOtherDisplayShowsItsDesktopAgainAfterRefusals(_ permanent: Bool) async throws {
        let w = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { w.close() }
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 6)
        await w.tour()
        if permanent { w.closedDesktops = [5] } else { w.refusedVisits = [2, 3] }
        let run = try await w.apply(DesktopWorld.halves("Mail","Notes"))
        try #require(w.place(notes) == 1)
        let ended = w.shown(on: .init(rawValue: "other"))
        #expect(ended == 5 || permanent && run.presentation.severity == .warning && run.presentation.pillDetail.contains("return"), "ended \(ended), attempts \(w.visitTries), \(run.presentation.message), pill \(run.presentation.pillDetail), issues \(run.presentation.issues)")
    }

    /// Notes closes here while Mail opens. The other window of Notes comes.
    @Test func aWindowThatClosesWhileAnotherAppOpensIsReplaced() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        let music = w.add("Music", on: 1), notes = w.add("Notes", on: 1)
        let second = w.add("Notes", on: 2, process: 102)
        await w.tour()
        let original = w.frame(music)
        w.launcher.quit = ["com.example.Mail"]
        w.launcher.opens = { [unowned w] _ in w.remove(notes); w.open("Mail") }
        let run = try await w.apply(DesktopWorld.halves("Mail","Notes"))
        #expect(w.place(second) == 1 && w.frame(music) == original, "Notes on \(w.place(second) ?? 0), Music moved \(w.frame(music) != original), \(run.presentation.message), pill \(run.presentation.pillDetail), issues \(run.presentation.issues)")
    }

    /// The film goes on in full screen.
    @Test func anAppInFullScreenLeavesThePaneToTheNextChoice() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        let film = w.add("Film", on: 2)
        await w.tour()
        w.system.desktopObservation?.fullscreenSpaceIDs.insert(.init(rawValue: 2))
        w.edit(film) { $0.isFullScreen = true }
        w.launcher.quit = ["com.example.Notes"]
        let run = try await w.apply(DesktopWorld.columns("Mail","Film|Notes"))
        #expect(w.launcher.launches == ["com.example.Notes"], "\(run.presentation.message), pill \(run.presentation.pillDetail), issues \(run.presentation.issues)")
    }

    /// The window on the other desktop of this display cannot come.
    @Test func aWindowOnTheOtherDisplayComesWithoutDesktopShortcuts() async throws {
        let w = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { w.close() }
        w.add("Mail", on: 1); w.add("Notes", on: 2); w.add("Music", on: 5)
        let second = w.add("Notes", on: 5, process: 102)
        await w.tour()
        w.runtime.setDesktopShortcuts(false)
        let run = try await w.apply(DesktopWorld.columns("Mail","Notes"))
        #expect(w.place(second) == 1, "\(run.presentation.message), pill \(run.presentation.pillDetail), issues \(run.presentation.issues)")
    }

    /// Per-App Rules leave Film out.
    @Test func thePreviewNamesTheAppThatOpens() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        await w.tour()
        w.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Film")
        w.launcher.quit = ["com.example.Film", "com.example.Notes"]
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        let a = try #require(w.model.savedLayoutApplier)
        await a.prepareAppGroups()
        let doc = DesktopWorld.columns("Mail", "Film|Notes")
        let preview = try a.preview(doc, displayID: w.screen.id, reviewing: w.model.shownDesktop(on: w.screen.id))
        try #require(preview.review != nil && !preview.coming.isEmpty)
        #expect(!preview.steps.contains { $0.contains("Film") })
        let url = try w.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(doc))
        w.model.savedLayoutActions.refresh()
        w.runtime.applyActions = { [unowned w] in w.actions }
        let target = try #require(w.model.shownDesktop(on: w.screen.id))
        try #require(w.model.applySavedLayoutAction(url.lastPathComponent, on: target, reviewed: preview.coming.isEmpty && !w.model.isInFocusMode(w.screen.id) ? preview.review : nil))
        await w.settle(15)
        #expect(preview.coming.map(\.bundleID) == w.launcher.launches, "preview \(preview.steps), launched \(w.launcher.launches), result \(a.message ?? "-")")
    }

    /// macOS does not say which desktop shows when the user chooses the layout.
    @Test func anApplyThatWaitsKnowsItsDesktop() async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        let mail = w.add("Mail", on: 1), notes = w.add("Notes", on: 1)
        w.add("Music", on: 2)
        await w.tour()
        let a = try #require(w.model.savedLayoutApplier)
        _ = try await w.apply(DesktopWorld.columns("Mail","Notes"))
        let url = try w.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(DesktopWorld.halves("Mail","Notes")))
        w.model.savedLayoutActions.refresh()
        await w.startFocusMode(mail)
        w.leaveTheDockLate([notes], after: .milliseconds(900))
        w.model.saveCurrentLayout(on: w.screen.id)
        await w.system.advance(by: .milliseconds(50))
        try #require(a.isCapturing && w.current == 1)
        let desktop = w.system.desktopObservation
        w.system.desktopObservation = nil
        let accepted = w.model.applySavedLayoutAction(url.lastPathComponent, display: w.screen.id)
        w.system.desktopObservation = desktop
        await w.go(to: 2)
        await w.settle(12)
        #expect(w.place(mail) == 1, "accepted \(accepted), current \(w.current), Mail now on \(w.place(mail) ?? 0), \(a.message ?? "-")")
    }

    /// The user clicks where Notes is.
    @Test func aClickOnTheOtherDesktopDelaysTheMove() async throws {
        let w = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { w.close() }
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 6)
        await w.tour()
        var didClick = false, movedBeforeQuiet = false
        w.onVisit = { [unowned w] space in
            if space == 6 && !didClick { w.clicks = 2; didClick = true }
        }
        w.onLook = { [unowned w] in
            if w.clicks > 0 && w.place(notes) == 1 { movedBeforeQuiet = true }
        }
        let run = try await w.apply(DesktopWorld.halves("Mail","Notes"))
        try #require(didClick && w.place(notes) == 1, "\(run.presentation.message)")
        #expect(!movedBeforeQuiet)
    }

    /// Notes is the large window on Desktop 2 and does not come.
    @Test func focusModeStartsAgainWhenItsWindowStays() async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 2), extra = w.add("Music", on: 2)
        await w.tour()
        await w.go(to: 2); await w.startFocusMode(notes)
        await w.go(to: 1); await w.settle()
        try #require(w.model.focusModeDesktops.map(\.spaceID.rawValue) == [2] && w.place(extra) == nil)
        w.stuck = [notes]
        let run = try await w.apply(DesktopWorld.columns("Mail","Notes"))
        await w.settle()
        try #require(w.place(notes) == 2 && w.carried.isEmpty)
        #expect(w.model.focusModeDesktops.map(\.spaceID.rawValue) == [2] && w.place(extra) == nil, "Music on \(w.place(extra) ?? 0), \(run.presentation.message)")
    }

    /// Focus mode ends on the other display for a capture.
    @Test(arguments: [true, false]) func undoByShortcutWaitsForACapture(_ during: Bool) async throws {
        let w = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { w.close() }
        let mail = w.add("Mail", on: 1), notes = w.add("Notes", on: 1)
        let music = w.add("Music", on: 5), slides = w.add("Slides", on: 5)
        await w.tour()
        let a = try #require(w.model.savedLayoutApplier)
        let original = [w.frame(mail), w.frame(notes)]
        let doc = (original[0]?.minX ?? 0) < (original[1]?.minX ?? 0) ? DesktopWorld.halves("Notes","Mail") : DesktopWorld.halves("Mail","Notes")
        _ = try await w.apply(doc)
        try #require(a.canUndo && original != [w.frame(mail), w.frame(notes)])
        await w.go(to: 5)
        await w.settle()
        w.system.focusedID = music
        w.model.perform(.maximize)
        await w.settle()
        let other = w.display(of: 5).id
        try #require(w.model.isInFocusMode(other) && a.canUndo)
        w.leaveTheDockLate([slides], after: .milliseconds(900))
        w.model.saveCurrentLayout(on: other)
        await w.system.advance(by: .milliseconds(50))
        try #require(a.isCapturing)
        if !during { await w.settle(5) }
        let availability = w.model.commands.availability(.action(.undoApply), .shortcut)
        w.model.commands.perform(.action(.undoApply), .shortcut)
        await w.settle(6)
        #expect([w.frame(mail), w.frame(notes)] == original, "availability \(availability), message \(a.message ?? "-")")
    }

    /// The user goes to Desktop 2 while Notes leaves the Dock on the other display.
    @Test(arguments: [true, false]) func aWindowNeverGoesToADesktopThatTheUserChose(_ refuses: Bool) async throws {
        let w = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { w.close() }
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 5)
        await w.tour()
        w.minimize(notes)
        await w.settle()
        var changed = false, misplaced = false
        w.onPause = { [unowned w] in
            if w.place(notes) == 2 { misplaced = true }
            guard !changed, w.place(notes) == 5 && w.current == 1 else {return}
            changed = true
            await w.go(to: 2)
            w.clicks = 1
        }
        w.onLook = { [unowned w] in if w.place(notes) == 2 { misplaced = true } }
        if refuses { w.stuck = [notes] }
        let run = try await w.apply(DesktopWorld.halves("Mail","Notes"), named: true)
        try #require(changed, "\(w.visits), \(run.presentation.pillDetail)")
        #expect(!misplaced && w.place(notes) != 2, "ended \(w.place(notes) ?? 0), \(w.visits), \(run.presentation.pillDetail)")
    }

    /// Escape stops Apply while it takes Notes along, so Notes stays. Focus mode ended there for it and starts again.
    /// - Parameter later: Escape comes when Apply is on another desktop again.
    @Test(arguments: [false, true]) func focusModeStartsAgainAfterEscape(later: Bool) async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 2), extra = w.add("Music", on: 2)
        await w.tour()
        await w.go(to: 2); await w.startFocusMode(notes)
        await w.go(to: 1); await w.settle()
        try #require(w.model.focusModeDesktops.map(\.spaceID.rawValue) == [2] && w.place(extra) == nil)
        let applier = try #require(w.model.savedLayoutApplier)
        var escape: (@MainActor () -> Void)?, key: ((UInt16) -> Void)?, isStopped = false
        applier.observesKeyboard = true
        applier.observeKeyDown = { key = $0; return { key = nil } }
        w.runtime.observeEscape = { escape = $0; return { escape = nil } }
        func stop() { isStopped = true; key?(53); escape?() }
        if later { w.refusedCarries = 9 } else { w.carryClicks = 1; w.onCarry = stop }
        w.onVisit = { [unowned w] space in if later, space == 1, !w.carryTries.isEmpty, !isStopped { stop() } }
        _ = try await w.apply(DesktopWorld.columns("Mail", "Notes"))
        await w.settle()
        try #require(isStopped && w.place(notes) == 2 && w.carried.isEmpty)
        #expect(w.model.focusModeDesktops.map(\.spaceID.rawValue) == [2] && w.place(extra) == nil && w.current == 1,
                "Music on \(w.place(extra) ?? 0), shows \(w.current)")
    }

    /// The windows answer only after more than three seconds. Until then nobody knows that Notes is missing here.
    @Test func noAnswerDoesNotMeanThatNothingIsMissing() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        let music = w.add("Music", on: 1)
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 2)
        await w.tour()
        let applier = try #require(w.model.savedLayoutApplier)
        let read = applier.snapshot, original = w.frame(music)
        var reads = 0
        applier.snapshot = {
            reads += 1
            var state = try read()
            if reads <= 31 { state.isStable = false }
            return state
        }
        let run = try await w.apply(DesktopWorld.halves("Mail", "Notes"))
        #expect(w.place(notes) == 1 && w.frame(music) == original, "\(run.presentation.pillDetail)")
    }

    /// Music runs without a window, and Notes has one on another desktop. The preview names the one that comes.
    @Test func thePreviewDoesNotCountAnAppWithoutWindows() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 3)
        await w.tour()
        let applier = try #require(w.model.savedLayoutApplier)
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        let read = applier.snapshot
        applier.snapshot = { [unowned w] in var state = try read(); state.knownWindows = w.system.windows; return state }
        await applier.prepareAppGroups()
        let document = DesktopWorld.columns("Mail", "Music|Notes")
        let preview = try applier.preview(document, displayID: w.screen.id, reviewing: w.model.shownDesktop(on: w.screen.id))
        _ = try await w.apply(document)
        #expect(w.place(notes) == 1 && preview.coming.map(\.name) == ["Notes"], "\(preview.steps)")
    }

    /// A click stops the way of a window on Desktop 3. The result names that place, also when the way back or the placement ends early.
    @Test(arguments: ["no way back", "Escape while the windows are placed", "placed"]) func theResultNamesAWindowOnTheWay(_ end: String) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Notes", on: 1)
        let mail = w.add("Mail", on: 4)
        await w.tour()
        w.stopsOnDesktop3(mail, thenRefuses: true) { if end == "no way back" { w.closedDesktops = [1] } }
        let applier = try #require(w.model.savedLayoutApplier), commit = applier.commit
        if end.hasPrefix("Escape") { applier.commit = { [unowned applier] in applier.cancel(); return await commit($0, $1, $2, $3) } }
        applier.start(DesktopWorld.halves("Notes", "Mail"), displayID: w.screen.id)
        await w.finishCommand()
        #expect(w.place(mail) == 3 && w.model.statusMessage?.contains("Mail is on Desktop 3 now.") == true, "\(w.model.statusMessage ?? "-")")
    }

    /// A click stops a window on its way, and the second try brings it. Focus mode stays off on the desktop where it was first.
    @Test(arguments: [true, false]) func focusModeEndsWhereAWindowCameFrom(_ clicks: Bool) async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        w.add("Notes", on: 1)
        let brave = w.add("Brave", on: 4), mail = w.add("Mail", on: 4), slides = w.add("Slides", on: 4)
        await w.tour()
        await w.go(to: 4)
        await w.startFocusMode(brave)
        try #require(w.model.isInFocusMode(w.screen.id))
        await w.go(to: 1)
        await w.settle()
        if clicks { w.stopsOnDesktop3(mail, thenRefuses: false) } else { w.runtime.applyActions = { [unowned w] in w.actions } }
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        w.model.savedLayoutApplier?.start(DesktopWorld.columns("Notes", "Mail"), displayID: w.screen.id)
        await w.finishCommand()
        try #require(w.place(mail) == 1)
        await w.go(to: 4)
        await w.settle()
        #expect(!w.model.isInFocusMode(w.screen.id) && w.system.windows.first { $0.id == slides }?.isMinimized == false)
    }

    /// The user clicks in the moment when macOS has taken the window along. It came, although its trip counts as stopped.
    @Test func aClickAsTheWindowArrives() async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        w.add("Notes", on: 1)
        let brave = w.add("Brave", on: 2), mail = w.add("Mail", on: 2), slides = w.add("Slides", on: 2)
        await w.tour()
        await w.go(to: 2)
        await w.startFocusMode(brave)
        await w.go(to: 1); await w.settle()
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        w.runtime.applyActions = { [unowned w] in
            var actions = w.actions
            let carry = actions.carry
            actions.carry = {
                _ = await carry($0, $1, $2, $3, $4, $5)
                w.clicks = 1
                return .interrupted
            }
            return actions
        }
        let applier = try #require(w.model.savedLayoutApplier)
        applier.start(DesktopWorld.columns("Notes", "Mail"), displayID: w.screen.id)
        await w.finishCommand()
        // Focus mode ended there, and Undo knows the window.
        #expect(w.place(mail) == 1 && w.place(slides) == 2 && w.model.focusModeDesktops.isEmpty, "\(w.model.focusModeDesktops)")
        w.model.undoApply(on: w.screen.id)
        await w.finishCommand()
        #expect(w.model.statusMessage?.contains("Mail") == true, "\(w.model.statusMessage ?? "-")")
    }

    /// Mail stays on a desktop on the way, and then macOS refuses the layout. The result says where Mail is, and not that nothing moved.
    @Test(arguments: [true, false]) func aRefusedLayoutNamesTheWindowOnTheWay(_ early: Bool) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Notes", on: 1)
        let mail = w.add("Mail", on: 4)
        await w.tour()
        var tries = 0
        w.runtime.applyLauncher = { [unowned w] in w.launcher }
        w.runtime.applyActions = { [unowned w] in
            var actions = w.actions
            actions.carry = { id, from, _, _, _, _ in
                tries += 1
                guard tries == 1 else { return .refused }
                w.runtime.noteStep(on: from.displayID, from: from.spaceID, to: .init(rawValue: 3))
                w.system.desktopObservation?.windowMembership[id] = [.init(rawValue: 3)]
                await w.go(to: 3)
                w.clicks = 1
                return .interrupted
            }
            return actions
        }
        let applier = try #require(w.model.savedLayoutApplier)
        applier.commit = { [unowned applier] _, _, _, _ in
            if early { applier.precommitRefusal = .beforeWrite("Refused.") }
            return false
        }
        applier.start(DesktopWorld.halves("Notes", "Mail"), displayID: w.screen.id)
        await w.finishCommand()
        let detail = w.model.lastActionFeedback?.detail ?? w.model.statusMessage ?? "-"
        #expect(w.place(mail) == 3 && detail.contains("Mail is on Desktop 3") && !detail.contains("Nothing was moved"), "\(detail)")
    }
}

private extension DesktopWorld {
    /// The first carry of the window ends on Desktop 3, because the user clicks.
    func stopsOnDesktop3(_ stopped: WindowID, thenRefuses: Bool, then: @escaping () -> Void = {}) {
        var tries = 0
        runtime.applyLauncher = { [unowned self] in launcher }
        runtime.applyActions = { [unowned self] in
            var actions = actions
            let carry = actions.carry
            actions.carry = { [unowned self] window, from, goal, since, other, allowed in
                tries += 1
                guard tries == 1 else { return thenRefuses ? .refused : await carry(window, from, goal, since, other, allowed) }
                runtime.noteStep(on: from.displayID, from: from.spaceID, to: .init(rawValue: 3))
                system.desktopObservation?.windowMembership[stopped] = [.init(rawValue: 3)]
                await go(to: 3)
                then()
                clicks = 1
                return .interrupted
            }
            return actions
        }
    }
}
