// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// The notice of Save and Restore, which says what they do and on which desktop.
@MainActor @Suite(.appTestApplication)
struct WorkspaceSetupNoticeTests {
    /// Knows whether a notice or a result is on screen, without drawing it.
    private final class PillPanel: NSPanel {
        var isShown = false
        override var isVisible: Bool { isShown }
        override func orderFrontRegardless() { isShown = true }
        override func orderOut(_ sender: Any?) { isShown = false }
        override func setFrame(_ frameRect: NSRect, display flag: Bool) {
            super.setFrame(OffscreenTestWindows.windowFrame(frameRect), display: false)
        }
    }

    private func pill(of world: DesktopWorld) -> PillPanel {
        let panel = PillPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        world.model.resultPillFactory = { [clock = world.model.clock] in
            ResultPillController(panel: panel, clock: clock, reduceMotion: { true })
        }
        return panel
    }

    /// Run through the model and the panel. A Save and a Restore can follow each other before either
    /// result has timed out. A missing saved desktop must end the arrows with a warning instead.
    @Test func onlyACompleteSetupFinishesWithTheCheck() async throws {
        let world = try DesktopWorld(mode: .manual)
        let panel = pill(of: world)
        defer { world.close() }
        world.add("Notes", on: 1)
        let mail = world.add("Mail", on: 4)
        await world.tour()
        try #require(await world.save() == nil)
        let view = try #require(panel.contentView as? SetupProgressView)
        #expect(panel.isShown && view.completed && view.titleLabel.stringValue == "Setup saved")
        #expect(view.statusLabel.stringValue == "1 display\n4 desktops · 2 windows.")
        try #require(await world.restore() == nil)
        let restored = try #require(panel.contentView as? SetupProgressView)
        #expect(panel.isShown && restored.completed && restored.titleLabel.stringValue == "Setup restored")
        #expect(restored.statusLabel.stringValue == "4 desktops.")

        world.remove(mail)
        let display = world.screen.id, gone = NativeSpaceID(rawValue: 4)
        world.system.desktopObservation?.desktopOrder[display]?.removeAll { $0 == gone }
        world.system.desktopObservation?.knownSpacesByDisplay[display]?.remove(gone)
        await world.settle()
        try #require(await world.restore() == nil)
        #expect(world.model.lastActionFeedback?.kind == .warning)
        let issue = try #require((panel.contentView as? SetupProgressView)?.issueView)
        #expect(panel.isShown && issue.titleLabel.stringValue == "Restore incomplete")
        #expect(!restored.completed && issue.strip.identifiers.isEmpty)
        #expect(issue.summary.stringValue.contains("desktop"))
        issue.done.performClick(nil)
        #expect(!panel.isShown)
    }

    /// Notes has a saved window on two desktops. The names come from the final result, so a window
    /// that comes late counts, and an app that the user turned off is not blamed.
    @Test(arguments: ["no window comes", "one comes late", "both come late", "off in Per-App Rules"])
    func restoreNamesEachAppWithAMissingWindowOnce(_ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        let panel = pill(of: world)
        defer { world.onVisit = nil; world.close() }
        world.add("Mail", on: 1)
        let first = world.add("Notes", on: 2), second = world.add("Notes", on: 3)
        await world.tour()
        #expect(await world.save() == nil)
        world.remove(first)
        world.remove(second)
        world.launcher.opens = { _ in }
        if change == "off in Per-App Rules" {
            world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Notes")
        }
        var late = change == "both come late" ? 2 : change == "one comes late" ? 1 : 0
        // The desktop where Restore began comes last, after both Notes desktops had their first turn.
        world.onVisit = { [unowned world] space in
            guard space == 1 else { return }
            while late > 0 {
                late -= 1
                world.add("Notes", on: 4)
            }
        }
        await world.settle()
        _ = await world.restore()
        let result = try #require(panel.contentView as? SetupProgressView)
        let missing = change == "no window comes" || change == "one comes late"
        #expect((result.issueView?.strip.identifiers ?? []) == (missing ? ["com.example.notes"] : []))
        #expect(result.completed != missing)
        #expect(late == 0)
    }

    /// The number is the one in the text, counted on the display with the notice. A full-screen app has none.
    @Test func theNoticeCountsTheDesktopsOfItsDisplay() async throws {
        let world = try DesktopWorld(mode: .bento, twoDisplays: true)
        let panel = pill(of: world)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 3); world.add("Chat", on: 6)
        await world.tour()
        let first = world.screen.id, other = world.system.availableDisplays[1].id, movie = NativeSpaceID(rawValue: 9)
        world.system.desktopObservation?.desktopOrder[first]?.insert(movie, at: 1)
        world.system.desktopObservation?.knownSpacesByDisplay[first]?.insert(movie)
        world.system.desktopObservation?.fullscreenSpaceIDs = [movie]
        try #require(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")

        var totals = [DisplayID: Set<Int>](), operations = [SetupProgress.Operation]()
        world.onVisit = { [unowned world] _ in
            guard let display = world.runtime.setupNoticeDisplay, let notice = world.runtime.setupProgress(on: display) else { return }
            operations.append(notice.operation)
            // An ordinary AppKit panel slides with the desktop even if
            // it joins every Space. It must not drag a full-screen cover.
            #expect((panel.contentView as? SetupProgressView)?.showsBackdrop == false)
            #expect(panel.ignoresMouseEvents)
            guard let desktop = notice.desktop, let total = notice.total, let text = world.runtime.setup.progress else { return }
            totals[display, default: []].insert(total)
            #expect(text.hasSuffix("Desktop \(desktop)…"), "\(text)")
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(!operations.isEmpty && operations.allSatisfy { $0 == .restore })
        #expect((panel.contentView as? SetupProgressView)?.completed == true)
        #expect(totals == [first: [4], other: [2]], "\(totals)")

        // An Apply also goes to another desktop. It keeps the plain notice.
        operations = []
        _ = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        #expect(!world.visits.isEmpty && operations.isEmpty, "\(world.visits)")
    }

    /// The second display already shows the destination. Restore will make no switch on it.
    @Test func theNoticeFollowsWorkOnAnAlreadyVisibleDesktop() async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.onLook = nil; world.close() }
        world.add("Notes", on: 3)
        world.add("Mail", on: 5)
        await world.tour()
        try #require(await world.save() == nil)
        let other = world.system.availableDisplays[1].id
        var seen: SetupProgress?
        world.onLook = { [unowned world] in
            guard world.runtime.setup.progress == "Restoring Display 2 — Desktop 1…",
                  let display = world.runtime.setupNoticeDisplay else { return }
            #expect(display == other)
            seen = world.runtime.setupProgress(on: display)
        }
        try #require(await world.restore() == nil)
        #expect(!world.visits.contains(5))
        // Notes belongs to the other display.
        #expect(seen == SetupProgress(operation: .restore, desktop: 1, total: 2, applications: ["com.example.Mail"],
                                      maySwitchDesktops: true, canStopWithEscape: false))
    }

    /// Each app shows once, only with its own desktop, and never by the title of a window. The notice tells which app opens.
    /// It also tells when the user has to see the desktop, and stops when the command goes on.
    @Test func theNoticeNamesTheAppsOfItsDesktop() async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.onPause = nil; world.onVisit = nil; world.onLook = nil; world.close() }
        let places: [(app: String, desktop: Int)] = [("Mail", 1), ("Notes", 2), ("Slides", 2), ("Slides", 2), ("Brave", 3), ("Chat", 5)]
        for place in places {
            let id = world.add(place.app, on: UInt64(place.desktop))
            world.edit(id) { $0.title = "A private title" }
        }
        await world.tour()
        var seen = Set<Set<String>>(), panel: WindowID?, panelWaited = false, inputWaited = false, launch: SetupProgress?
        world.onPause = { [unowned world] in
            guard let display = world.runtime.setupNoticeDisplay, let notice = world.runtime.setupProgress(on: display) else { return }
            // The second display begins with desktop 5.
            let desktop = (display == world.screen.id ? 0 : 4) + (notice.desktop ?? 0)
            let expected = Set(places.filter { $0.desktop == desktop }.map { "com.example." + $0.app }), apps = Set(notice.applications)
            #expect(apps.isSubset(of: expected) && apps.count == notice.applications.count, "\(notice)")
            seen.insert(apps)
            let text = world.runtime.setup.progress ?? ""
            if text == "Opening Notes…" {
                guard let id = panel, notice.isWaitingForUser else { return }
                // The user answers the panel of the app.
                (panel, panelWaited) = (nil, true)
                world.edit(id) { $0.isFloating = false }
                world.send(.resized, id)
            } else {
                let waits = text.hasPrefix("Waiting while")
                #expect(notice.isWaitingForUser == waits && notice.activeApplication == nil, "\(text) \(notice)")
                if waits { inputWaited = true }
            }
        }
        try #require(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(seen.contains(["com.example.Mail"]) && seen.contains(["com.example.Chat"]), "\(seen)")

        let notes = try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Notes" }?.id)
        world.remove(notes)
        await world.settle()
        world.launcher.quit = ["com.example.Notes"]
        var staleOpeningStep = false
        world.onLook = { [unowned world] in
            guard world.runtime.setup.progress == "Opening Notes…", let display = world.runtime.setupNoticeDisplay,
                  let notice = world.runtime.setupProgress(on: display) else { return }
            if notice.activeApplication != "com.example.Notes" { staleOpeningStep = true }
        }
        world.launcher.opens = { [unowned world] _ in
            launch = world.runtime.setupProgress(on: world.screen.id)
            let id = world.add("Notes", on: world.current)
            world.edit(id) { $0.isFloating = true }
            world.send(.created, id)
            panel = id
        }
        world.onVisit = { [unowned world] _ in
            world.onVisit = nil
            world.clicks = 2
        }
        #expect(await world.restore() == nil, "\(world.runtime.setup.problem ?? "")")
        let opening = try #require(launch)
        #expect(opening.isOpeningApplication)
        #expect(Set(opening.applications) == ["com.example.Notes", "com.example.Slides"] && opening.applications.count == 2, "\(opening)")
        #expect(opening.activeApplication == "com.example.Notes" && opening.desktop == 2 && !opening.isWaitingForUser, "\(opening)")
        #expect(panelWaited && inputWaited)
        #expect(!staleOpeningStep)
    }

    /// Escape comes while an app opens. The way back works on no app any more.
    @Test func aStoppedRestoreNamesNoApp() async throws {
        let world = try DesktopWorld(mode: .manual)
        let panel = pill(of: world)
        defer { world.onPause = nil; world.onVisit = nil; world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        world.remove(notes)
        await world.settle()
        world.launcher.quit = ["com.example.Notes"]
        var before: SetupProgress?, looks = 0
        let look = { [unowned world] in
            guard before != nil, let notice = world.runtime.setupProgress(on: world.screen.id) else { return }
            looks += 1
            #expect(!panel.isShown)
            #expect(notice.applications.isEmpty && notice.activeApplication == nil, "\(notice)")
        }
        world.onPause = { look() }
        world.onVisit = { _ in look() }
        world.launcher.opens = { [unowned world] _ in
            before = world.runtime.setupProgress(on: world.screen.id)
            #expect(panel.isShown)
            world.runtime.cancelSetup()
            look()
        }
        #expect(await world.restore()?.hasPrefix("Restore cancelled.") == true, "\(world.runtime.setup.problem ?? "")")
        #expect(before?.applications == ["com.example.Notes"] && before?.activeApplication == "com.example.Notes")
        #expect(looks > 1 && world.current == 1)
    }

    /// Nothing moves here. The notice comes a moment after the start, and it leaves the display to a question.
    @Test func aSaveWithoutAVisitShowsItsNotice() async throws {
        let world = try DesktopWorld(mode: .manual)
        let panel = pill(of: world)
        defer { world.onPause = nil; world.onLook = nil; world.close() }
        let display = world.screen.id, desktop = NativeSpaceID(rawValue: 1)
        world.system.desktopObservation?.desktopOrder[display] = [desktop]
        world.system.desktopObservation?.knownSpacesByDisplay[display] = [desktop]
        world.add("Mail", on: 1)
        try #require(await world.go(to: 1))
        await world.settle()
        var shownAtOnce: Bool?, shownBelowQuestion: Bool?
        world.onLook = { [unowned world] in
            if world.runtime.setup.busy, shownAtOnce == nil { shownAtOnce = panel.isShown }
        }
        world.runtime.presentDialog = { _ in shownBelowQuestion = panel.isShown; return .cancel }
        world.onPause = { [unowned world] in
            guard shownBelowQuestion == nil, panel.isShown else { return }
            let expected = SetupProgress(operation: .save, desktop: 1, total: 1, applications: ["com.example.Mail"],
                                         canStopWithEscape: false)
            #expect(world.runtime.setupProgress(on: display) == expected)
            world.runtime.present(WorkspacePrompt("A question", detail: "", icon: "rectangle.stack", action: "OK"))
            await world.system.advance(by: .milliseconds(250))
            #expect(panel.isShown, "The notice comes back after the answer")
        }
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.visits.isEmpty && shownAtOnce == false && shownBelowQuestion == false,
                "\(world.visits) \(String(describing: shownAtOnce)) \(String(describing: shownBelowQuestion))")
        #expect(world.model.lastActionFeedback?.kind == .success && world.runtime.setupProgress(on: display) == nil)
    }

    /// A denied keyboard listener must leave a usable way to stop.
    @Test(arguments: [SetupProgress.Operation.save, .restore])
    func anUnavailableEscapeKeyLeavesCancelVisible(_ operation: SetupProgress.Operation) async throws {
        let world = try DesktopWorld(mode: .manual)
        let panel = pill(of: world)
        defer { world.onPause = nil; world.onVisit = nil; world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        if operation == .restore { try #require(await world.save() == nil) }
        world.model.savedLayoutApplier?.observesKeyboard = true
        world.runtime.observeEscape = { _ in nil }
        var stopped = false
        let cancel = { [unowned world] in
            guard !stopped, panel.isShown, let view = panel.contentView as? SetupProgressView,
                  view.operation == operation, !view.completed else { return }
            stopped = true
            #expect(!view.showsBackdrop && panel.ignoresMouseEvents)
            #expect(view.detailLabel.stringValue == "Choose Cancel in Workspaces to stop.")
            world.runtime.cancelSetup()
            #expect(!panel.isShown)
        }
        world.onVisit = { _ in cancel() }
        world.onPause = { cancel() }
        let problem = operation == .save ? await world.save() : await world.restore()
        #expect(stopped)
        #expect(problem?.hasPrefix(operation == .save ? "Save cancelled." : "Restore cancelled.") == true)
    }

    /// Exercise the actual command's Escape handler with a disposable panel. A trip
    /// back to the starting desktop must never put the cover back on screen.
    @Test(arguments: [SetupProgress.Operation.save, .restore])
    func escapeRetiresTheSetupLayerBeforeReturning(_ operation: SetupProgress.Operation) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.onVisit = nil; world.close() }
        world.add("Mail", on: 1)
        world.add("Notes", on: 2)
        await world.tour()
        var opens = 0, closes = 0
        var press: (@MainActor () -> Void)?
        var cover: PillPanel?
        world.model.savedLayoutApplier?.observesKeyboard = true
        world.runtime.observeEscape = { handler in press = handler; return { press = nil } }
        world.model.resultPillFactory = { [clock = world.model.clock] in
            let ordinary = PillPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: true)
            let controller = ResultPillController(panel: ordinary, clock: clock, reduceMotion: { true },
                                                  displayOptions: { (false, false) })
            controller.makeSetupSession = { frame in
                let panel = PillPanel(contentRect: OffscreenTestWindows.windowFrame(frame),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
                panel.isReleasedWhenClosed = false
                panel.orderFrontRegardless()
                cover = panel
                opens += 1
                return SetupPanelSession(panel: panel, verify: { true }, release: { closes += 1 })
            }
            return controller
        }
        if operation == .restore { try #require(await world.save() == nil) }
        let previous = opens
        var stopped = false
        let stopOnDisplay = {
            guard !stopped, opens > previous, let cover, cover.isShown,
                  let view = cover.contentView as? SetupProgressView, view.showsBackdrop, !view.completed,
                  let escape = press else { return }
            stopped = true
            escape()
            #expect(!cover.isShown && cover.contentView == nil && closes == opens)
        }
        world.onVisit = { _ in stopOnDisplay() }
        world.onPause = { stopOnDisplay() }
        let result = operation == .save ? await world.save() : await world.restore()
        #expect(stopped && press == nil)
        #expect(result?.hasPrefix(operation == .save ? "Save cancelled." : "Restore cancelled.") == true)
        #expect(opens == previous + 1)
        #expect(closes == opens && cover?.isShown == false)
    }

    /// Escape comes before the notice. The way back takes longer than its delay, but nothing shows any more.
    @Test func aSaveThatStopsAtOnceShowsNoNotice() async throws {
        let world = try DesktopWorld(mode: .manual)
        let panel = pill(of: world)
        defer { world.onPause = nil; world.onLook = nil; world.close() }
        world.add("Mail", on: 1)
        await world.tour()
        var looks = 0, pauses = 0, hasShown = false
        world.onLook = { [unowned world] in
            guard world.runtime.setup.busy else { return }
            looks += 1
            if looks == 2 { world.runtime.cancelSetup() }
        }
        world.onPause = {
            pauses += 1
            if panel.isShown { hasShown = true }
        }
        #expect(await world.save() == "Save cancelled.")
        #expect(pauses > 0 && !hasShown && !panel.isShown, "\(pauses)")
    }
}
