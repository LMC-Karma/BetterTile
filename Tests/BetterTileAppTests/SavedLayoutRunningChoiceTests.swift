// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct SavedLayoutRunningChoiceTests {
    private let other = DisplayID(rawValue: "other")

    private func file(_ document: SavedLayoutDocument, _ name: String, in world: DesktopWorld) throws -> String {
        var document = document
        document.name = name
        let url = try world.model.savedLayoutActions.files.create(SavedLayoutValidator.encode(document))
        world.model.savedLayoutActions.refresh()
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        return url.lastPathComponent
    }

    private func status(_ world: DesktopWorld) -> String { world.model.statusMessage ?? "-" }

    /// Everything that runs or waits is over.
    private func finish(_ world: DesktopWorld) async { await world.finishCommand() }

    /// While Code comes to desktop 1, the user goes on to desktop 2 and chooses something there.
    @Test(arguments: ["another layout", "the same layout", "Save Current Layout"])
    func aChoiceBelongsToTheDesktopWhereItWasMade(_ choice: String) async throws {
        var wrong = [String]()
        for look in 1...6 {
            let world = try DesktopWorld(mode: .bento)
            defer { world.close() }
            world.add("Preview", on: 1)
            let brave = world.add("Brave", on: 2)
            world.add("Chat", on: 3); world.add("Code", on: 4)
            await world.tour()
            let first = try file(DesktopWorld.columns("Preview", "Code"), "First", in: world)
            let second = try file(DesktopWorld.columns("Brave", "Chat"), "Second", in: world)
            let known = Set(try world.model.savedLayoutActions.files.entries())
            var looks = 0
            world.onPause = { [unowned world] in
                looks += 1
                guard looks == look else { return }
                world.clicks = 1
                await world.go(to: 2)
                switch choice {
                case "another layout": #expect(world.model.applySavedLayoutAction(second, display: world.screen.id))
                case "the same layout": #expect(world.model.applySavedLayoutAction(first, display: world.screen.id))
                default: world.model.saveCurrentLayout(on: world.screen.id)
                }
            }
            #expect(world.model.applySavedLayoutAction(first, display: world.screen.id))
            await finish(world)
            guard looks >= look else { continue }
            func apps(_ space: UInt64) -> [String] { world.system.windows.filter { world.place($0.id) == space }.map { String($0.bundleIdentifier!.dropFirst(12)) }.sorted() }
            switch choice {
            case "another layout": if world.place(brave) != 2 || !apps(2).contains("Chat") { wrong.append("look \(look): desktop 1 has \(apps(1)), desktop 2 has \(apps(2))") }
            case "the same layout": if !Set(apps(2)).isSuperset(of: ["Preview", "Code"]) { wrong.append("look \(look): desktop 2 has \(apps(2)) “\(world.model.lastActionFeedback?.message ?? "-")”") }
            default:
                let files = world.model.savedLayoutActions.files
                let new = try files.entries().filter { !known.contains($0) }.flatMap { try SavedLayoutValidator.decode(files.read($0)).slots }.map(\.prefer)
                if new != [[.app("com.example.Brave")]] { wrong.append("look \(look): saved \(new)") }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }

    /// The user goes to desktop 2 and chooses a moment later. In between the command can take the display to another desktop.
    @Test(arguments: 1...5) func aChoiceBelongsToTheDesktopThatTheUserSawLast(_ later: Int) async throws {
        var wrong = [String]()
        for look in 1...6 {
            let world = try DesktopWorld(mode: .bento)
            defer { world.close() }
            world.add("Preview", on: 1)
            let brave = world.add("Brave", on: 2)
            world.add("Code", on: 3); world.add("Video", on: 4); world.add("Chat", on: 4)
            await world.tour()
            let first = try file(DesktopWorld.columns("Preview", "Code", "Video"), "First", in: world)
            let second = try file(DesktopWorld.columns("Brave", "Chat"), "Second", in: world)
            var looks = 0, shown: UInt64 = 0
            world.onPause = { [unowned world] in
                looks += 1
                if looks == look { world.clicks = 1; await world.go(to: 2) }
                guard looks == look + later else { return }
                shown = world.current
                #expect(world.model.applySavedLayoutAction(second, display: world.screen.id))
            }
            #expect(world.model.applySavedLayoutAction(first, display: world.screen.id))
            await finish(world)
            guard shown > 0 else { continue }
            if world.place(brave) != 2 { wrong.append("look \(look), chosen on desktop \(shown): Brave is on \(world.place(brave) ?? 0), visits \(world.visits)") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }

    /// The user applies the wrong layout, presses Escape, and chooses the right one while BetterTile goes back.
    @Test func aLayoutChosenRightAfterEscapeRuns() async throws {
        var wrong = [String]()
        for look in 2...5 {
            let world = try DesktopWorld(mode: .bento)
            defer { world.close() }
            world.add("Preview", on: 1); world.add("Notes", on: 1); world.add("Chat", on: 3); world.add("Code", on: 4)
            await world.tour()
            let mistake = try file(DesktopWorld.columns("Preview", "Code", "Chat"), "Mistake", in: world)
            let right = try file(DesktopWorld.columns("Notes", "Preview"), "Right", in: world)
            let applier = try #require(world.model.savedLayoutApplier)
            var keys: ((UInt16) -> Void)?, escape: (@MainActor () -> Void)?
            applier.observesKeyboard = true
            applier.observeKeyDown = { keys = $0; return { keys = nil } }
            world.runtime.observeEscape = { escape = $0; return { escape = nil } }
            var looks = 0, accepted = false
            world.onPause = { [unowned world] in
                looks += 1
                if looks == look { keys?(53); escape?() }
                guard looks == look + 1, applier.mustWait else { return }
                accepted = world.model.applySavedLayoutAction(right, display: world.screen.id)
            }
            #expect(world.model.applySavedLayoutAction(mistake, display: world.screen.id))
            await finish(world)
            if accepted, applier.lastRun?.layoutName != "Right" { wrong.append("Escape at look \(look): “\(applier.lastRun?.presentation.message ?? "-")”") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }

    /// The user clicks while macOS slides to a desktop of the other display. The slide ends, but the visit counts as stopped.
    @Test(arguments: [LayoutMode.bento, .manual, .tabbed]) func theOtherDisplayGoesBackAfterAClickDuringTheSlide(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode, twoDisplays: true)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Music", on: 5)
        let mail = world.add("Mail", on: 6)
        await world.tour()
        var tries = 0
        var actions = world.actions
        let visit = actions.visit
        actions.visit = { from, space, since, allowed in
            tries += 1
            let arrival = await visit(from, space, since, allowed)
            return tries == 1 ? nil : arrival
        }
        actions.wasStopped = { tries == 1 }
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        world.runtime.applyActions = { actions }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(world.place(mail) == 1)
        #expect(world.shown(on: other) == 5, "The other display showed desktop 5. Now it shows \(world.shown(on: other)). Visits \(world.visits)")
    }

    /// While Apply works for the first display, the user goes to another desktop of the second one and stays there.
    @Test func theUserKeepsTheDesktopOfTheOtherDisplay() async throws {
        var wrong = [String]()
        for look in 1...8 {
            let world = try DesktopWorld(mode: .bento, twoDisplays: true)
            defer { world.close() }
            let third = NativeSpaceID(rawValue: 7)
            world.system.desktopObservation?.desktopOrder[other]?.append(third)
            world.system.desktopObservation?.knownSpacesByDisplay[other]?.insert(third)
            world.add("Notes", on: 1); world.add("Music", on: 5); world.add("Mail", on: 6); world.add("Term", on: 7)
            await world.tour(); await world.go(to: 7); await world.settle(); await world.go(to: 5); await world.go(to: 1)
            let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
            var looks = 0
            world.onPause = { [unowned world] in
                looks += 1
                guard looks == look else { return }
                world.clicks = 1
                await world.go(to: 7)
            }
            #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
            await finish(world)
            if looks >= look, world.shown(on: other) != 7 { wrong.append("look \(look): the other display shows \(world.shown(on: other)), visits \(world.visits)") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }

    /// The other display shows another desktop, and nobody clicked or typed. When an app opens, macOS can do that by itself.
    /// Otherwise the user swiped there and stays.
    @Test(arguments: [true, false]) func aDesktopThatShowsWithoutInput(_ anAppOpens: Bool) async throws {
        let world = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { world.close() }
        let third = NativeSpaceID(rawValue: 7)
        world.system.desktopObservation?.desktopOrder[other]?.append(third)
        world.system.desktopObservation?.knownSpacesByDisplay[other]?.insert(third)
        world.add("Notes", on: 1); world.add("Music", on: 5); world.add("Mail", on: 6); world.add("Term", on: 7)
        await world.tour(); await world.go(to: 7); await world.settle(); await world.go(to: 5); await world.go(to: 1)
        if anAppOpens { world.launcher.quit.insert("com.example.Safari") }
        let work = try file(anAppOpens ? DesktopWorld.columns("Notes", "Mail", "Safari") : DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        var hasJumped = false
        world.onPause = { [unowned world] in
            guard !hasJumped, anAppOpens ? !world.launcher.launches.isEmpty : world.shown(on: other) == 6 else { return }
            hasJumped = true
            await world.go(to: 7)
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(hasJumped && world.shown(on: other) == (anAppOpens ? 5 : 7), "The other display shows \(world.shown(on: other)), visits \(world.visits)")
    }

    /// W ran with its shortcut. Later X runs through Apply in the Last run row, and the user chooses W again.
    @Test func theLayoutOfBeforeRunsAgain() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1)
        await world.tour()
        let first = try file(DesktopWorld.columns("Mail", "Notes"), "W", in: world), next = try file(DesktopWorld.columns("Notes", "Mail"), "X", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        #expect(world.model.applySavedLayoutAction(first, display: world.screen.id))
        await finish(world)
        // As DisplayTriggerRuntime.applyNow does.
        applier.start(try world.model.savedLayoutActions.load(next), displayID: world.screen.id, layoutFileID: next)
        await world.system.advance(by: .milliseconds(50))
        try #require(applier.isApplying)
        #expect(world.model.applySavedLayoutAction(first, display: world.screen.id))
        await finish(world)
        #expect(applier.lastRun?.layoutName == "W", "“\(applier.lastRun?.presentation.message ?? "-")” is the last one")
    }

    /// An earlier save. Mail is off in Per-App Rules now, or its display is away.
    @Test(arguments: ["off", "display away"]) func theQuestionNamesOnlyAppsThatOpen(_ why: String) async throws {
        let world = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { world.close() }
        world.add("Notes", on: 1)
        let mail = world.add("Mail", on: 5)
        await world.tour()
        try #require(await world.save() == nil)
        world.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        world.remove(mail)
        world.launcher.quit = ["com.example.Mail"]
        if why == "off" { world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Mail") } else {
            world.system.availableDisplays.removeLast()
            world.system.desktopObservation?.currentSpaceByDisplay[other] = nil
            world.system.desktopObservation?.knownSpacesByDisplay[other] = nil
            world.system.desktopObservation?.desktopOrder[other] = nil
            world.model.handleDisplayReconfiguration([.removeFlag])
            await world.settle(6)
        }
        _ = await world.restore()
        let rows = try Self.rows(#require(world.prompts.first))
        #expect(world.launcher.launches.isEmpty && world.newWindows.isEmpty)
        #expect(!rows.contains { $0.hasPrefix("Opens") }, "\(rows)")
    }
    /// The lines in the question.
    private static func rows(_ prompt: WorkspacePrompt) -> [String] {
        var found = [String](), seen = 0
        func walk(_ value: Any, _ depth: Int) {
            guard depth < 24, seen < 4000 else { return }
            seen += 1
            if let rows = value as? [String] { found += rows; return }
            for child in Mirror(reflecting: value).children { walk(child.value, depth + 1) }
        }
        if let view = prompt.accessory { walk(view, 0) }
        return found
    }

    /// The user chooses Save Setup or Restore Setup with a shortcut while an Apply brings a window.
    /// - Parameter atOnce: Right after the Apply, before it looks for its windows.
    @Test(arguments: [true, false], [true, false]) func aSetupCommandWaitsForAnApply(_ saves: Bool, atOnce: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 3)
        await world.tour()
        try #require(await world.save() == nil)
        let work = try file(DesktopWorld.columns("Mail", "Notes"), "Work", in: world)
        var looks = 0, refusal: String?, issues: [SavedLayoutApplyIssue]?
        func choose() {
            refusal = world.runtime.beginSetup(saves ? .save(nil) : .restore, revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher)
        }
        world.onPause = { [unowned world] in
            looks += 1
            if looks == 2, !atOnce { choose() }
            if issues == nil, let run = world.model.savedLayoutApplier?.lastRun { issues = run.presentation.issues }
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        if atOnce { choose() }
        await finish(world)
        #expect(looks >= 2 && refusal == nil, "“\(refusal ?? "-")”")
        #expect(issues?.isEmpty == true, "The layout stopped: \(issues ?? [])")
        #expect(status(world).hasPrefix(saves ? "Setup saved." : "Setup restored"), "“\(status(world))”")
    }

    /// The user sees that a choice counts while another Apply runs.
    @Test func theProgressNamesWhatComesNext() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 3)
        await world.tour()
        let work = try file(DesktopWorld.columns("Mail", "Notes"), "Work", in: world), next = try file(DesktopWorld.columns("Notes", "Mail"), "Next", in: world)
        var looks = 0, details = [String]()
        world.onPause = { [unowned world] in
            looks += 1
            guard looks == 2 else { return }
            details.append(world.runtime.progressDetail)
            #expect(world.model.applySavedLayoutAction(next, display: world.screen.id))
            details.append(world.runtime.progressDetail)
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(details == ["Press Escape to stop.", "“Next” comes next. Press Escape to stop."])
    }

    /// The user applies a layout, goes to another desktop and chooses Undo Apply there.
    @Test(arguments: [LayoutMode.bento, .manual, .tabbed]) func undoGoesToItsDesktop(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        let mail = world.add("Mail", on: 1, .init(x: 40, y: 60, width: 500, height: 400)), notes = world.add("Notes", on: 1, .init(x: 600, y: 60, width: 500, height: 400))
        world.add("Music", on: 2)
        await world.tour()
        let before = [mail, notes].map(world.frame)
        var rows = DesktopWorld.columns("Notes", "Mail")
        rows.layout = .split(axis: .horizontal, ratios: [0.5, 0.5], children: rows.slots.map { .slot($0.id) })
        let work = try file(rows, "Work", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        try #require([mail, notes].map(world.frame) != before)
        await world.go(to: 2)
        await world.settle()
        #expect(applier.lastRun.map(applier.canUndo) == true)
        world.model.undoApply(on: world.screen.id)
        await finish(world)
        #expect(world.current == 1)
        #expect(zip([mail, notes].map(world.frame), before).allSatisfy { now, old in old.map { now?.approximatelyEquals($0, tolerance: 2) == true } == true },
                "“\(applier.message ?? "-")”")
    }

    /// The user chooses Undo Apply on another desktop and presses Escape while BetterTile goes there.
    @Test func aStoppedUndoGoesBack() async throws {
        var wrong = [String]()
        for look in 1...6 {
            let world = try DesktopWorld(mode: .manual)
            defer { world.close() }
            let mail = world.add("Mail", on: 1, .init(x: 40, y: 60, width: 500, height: 400))
            world.add("Notes", on: 1); world.add("Music", on: 2)
            await world.tour()
            let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world)
            let applier = try #require(world.model.savedLayoutApplier)
            applier.observesKeyboard = true
            applier.observeKeyDown = { _ in {} }
            var escape: (() -> Void)?
            world.runtime.observeEscape = { handler in escape = handler; return { escape = nil } }
            #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
            await finish(world)
            await world.go(to: 2)
            await world.settle()
            let arranged = world.frame(mail)
            var looks = 0, isStopped = false
            world.onPause = { looks += 1; if looks == look, let escape { isStopped = true; escape() } }
            world.model.undoApply(on: world.screen.id)
            await finish(world)
            guard isStopped else { continue }
            if world.current != 2 || world.frame(mail) != arranged || applier.lastRun.map(applier.canUndo) != true {
                wrong.append("look \(look): shows \(world.current), visits \(world.visits), “\(applier.message ?? "-")”")
            }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }

    /// Escape comes right after BetterTile pressed a desktop shortcut. macOS still ends its slide to the other desktop.
    /// On some displays that takes more than a second.
    @Test(arguments: ["Apply", "Undo Apply"], [300, 700, 1000, 1400, 2000]) func escapeDuringASlideGoesBack(_ command: String, milliseconds: Int) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1); world.add("Music", on: 2); world.add("Code", on: 3)
        await world.tour()
        let near = try file(DesktopWorld.halves("Notes", "Mail"), "Near", in: world), far = try file(DesktopWorld.halves("Music", "Code"), "Far", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        applier.observesKeyboard = true
        applier.observeKeyDown = { _ in {} }
        #expect(world.model.applySavedLayoutAction(near, display: world.screen.id))
        await finish(world)
        await world.go(to: 2)
        await world.settle()
        var escape: (() -> Void)?, slide: (to: UInt64, end: ContinuousClock.Instant)?, wasStopped = false
        let clock = try #require(world.system.manualClock)
        world.runtime.observeEscape = { handler in escape = handler; return { escape = nil } }
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            let visit = actions.visit
            actions.visit = { from, space, since, allowed in
                guard !wasStopped, let escape else { return await visit(from, space, since, allowed) }
                (wasStopped, slide) = (true, (space.rawValue, clock.now + .milliseconds(milliseconds)))
                world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: space)
                escape()
                return nil
            }
            return actions
        }
        world.onPause = { [unowned world] in
            guard let (to, end) = slide, clock.now >= end else { return }
            slide = nil
            await world.go(to: to)
        }
        if command == "Apply" { #expect(world.model.applySavedLayoutAction(far, display: world.screen.id)) } else { world.model.undoApply(on: world.screen.id) }
        // After Escape only the looks of the command pass the time.
        for _ in 0..<200_000 where applier.isBusy || world.runtime.setup.busy {
            if wasStopped { await Task.yield() } else { await world.system.advance(by: .milliseconds(50)) }
        }
        #expect(wasStopped && slide == nil && world.current == 2, "Shows \(world.current), visits \(world.visits), “\(applier.message ?? "-")”")
    }

    /// The desktop of the Apply is gone. Undo says so at once and goes nowhere.
    @Test func undoNamesADesktopThatIsGone() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1)
        await world.tour()
        let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        let goTo = try #require(applier.goTo), visits = world.visits
        await #expect(throws: (any Error).self) { try await goTo(.init(displayID: world.screen.id, spaceID: .init(rawValue: 99)), false) }
        await #expect(throws: (any Error).self) { try await goTo(.init(displayID: other, spaceID: .init(rawValue: 5)), false) }
        #expect(world.visits == visits && !world.runtime.setup.busy)
    }

    /// An app answers only every second look while Save reads its desktop from another one.
    @Test func saveVisitsADesktopWithAnAppThatAnswersNowAndThen() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1)
        let chat = world.add("Chat", on: 3)
        await world.tour()
        var looks = 0
        world.onPause = { [unowned world] in
            looks += 1
            guard world.current != 3 else { return world.edit(chat) { $0.isHidden = false } }
            world.edit(chat) { $0.isHidden = looks % 2 == 1 }
        }
        _ = await world.save()
        #expect(status(world).hasPrefix("Setup saved.") && !status(world).contains("kept changing"), "“\(status(world))”")
        #expect(world.saved.flatMap(\.slots).count == 3)
    }

    /// The display goes away while an Apply waits for it.
    @Test func aWaitingApplyNamesItsMissingDisplay() async throws {
        let world = try DesktopWorld(mode: .bento, twoDisplays: true)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 5)
        await world.tour()
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        applier.isHeld = { true }
        #expect(world.model.applySavedLayoutAction(work, display: other))
        world.system.availableDisplays.removeLast()
        applier.isHeld = { false }
        applier.runNextAction()
        #expect(world.model.statusMessage == "The display of this layout is no longer connected.")
    }

    /// A shortcut asks before Restore. An earlier save has its own question with the apps, so that one is enough.
    @Test func anEarlierSaveIsConfirmedOnce() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        var questions = 0, started = 0
        world.runtime.ask = { _ in questions += 1; return .alertFirstButtonReturn }
        world.runtime.runSetup = { _, _ in started += 1; return nil }
        world.runtime.startSetup(saving: false, revision: nil, asking: true)
        #expect(questions == 1 && started == 1)
        world.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        world.runtime.startSetup(saving: false, revision: nil, asking: true)
        #expect(questions == 1 && started == 2)
    }

    /// Shortcuts and menus allow the commands that wait for an Apply.
    @Test func theCommandsAreAvailableWhileAnApplyRuns() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Music", on: 1); world.add("Notes", on: 3)
        await world.tour()
        try #require(await world.save() == nil)
        _ = try await world.apply(DesktopWorld.halves("Mail", "Music"))
        let commands: [AppCommand] = [.action(.saveSetup), .action(.restoreSetup), .action(.undoApply), .action(.saveCurrentLayout)]
        var refusals = [String](), wasThere = false
        world.onVisit = { [unowned world] space in
            wasThere = wasThere || space == 3
            for command in commands {
                if let reason = world.model.commands.availability(command, .shortcut).reason { refusals.append("\(command): \(reason)") }
            }
        }
        _ = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        #expect(wasThere && refusals.isEmpty, "\(refusals)")
    }

    /// BetterTile passes Desktop 2 on its way from 1 to 4. A choice there belongs to Desktop 1.
    @Test func aDesktopOnTheWayIsNotTheChoiceOfTheUser() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Music", on: 2); world.add("Notes", on: 4)
        await world.tour()
        let work = try file(DesktopWorld.halves("Mail", "Notes"), "Work", in: world), known = Set(try world.model.savedLayoutActions.files.entries())
        var hasChosen = false
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            let visit = actions.visit
            actions.visit = { from, space, since, allowed in
                if from.spaceID.rawValue == 1, space.rawValue == 4, !hasChosen {
                    world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: .init(rawValue: 2))
                    await world.go(to: 2)
                    hasChosen = true
                    world.model.saveCurrentLayout(on: world.screen.id)
                }
                return await visit(from, space, since, allowed)
            }
            return actions
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        let files = world.model.savedLayoutActions.files
        let saved = try files.entries().filter { !known.contains($0) }.flatMap { try SavedLayoutValidator.decode(files.read($0)).slots }.map(\.prefer)
        #expect(hasChosen && saved.contains([.app("com.example.Mail")]) && !saved.contains([.app("com.example.Music")]), "\(saved)")
    }

    /// An interrupted Apply can have brought a window without having arranged any of them.
    @Test(arguments: ["snap", "escape", "refused before bringing", "uninterrupted"])
    func aStoppedApplyExplainsWhereItLeftWindows(_ interruption: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 2)
        world.add("Pages", on: 4)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        let refused = interruption == "refused before bringing", completed = interruption == "uninterrupted"
        var interrupted = false
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            let carry = actions.carry
            actions.carry = { window, from, space, since, other, allowed in
                let result = await carry(window, from, space, since, other, allowed)
                if !completed, !interrupted, world.place(notes) == 1, world.current == 1 {
                    interrupted = true
                    if interruption == "escape" { applier.cancel() }
                    else {
                        world.system.focusedID = mail
                        world.model.perform(.rightHalf)
                    }
                }
                return result
            }
            return actions
        }
        applier.start(DesktopWorld.columns("Mail", "Notes", "Pages"), displayID: world.screen.id)
        if refused {
            world.system.focusedID = mail
            world.model.perform(.previousDisplay)
        }
        await finish(world)
        let run = try #require(applier.lastRun)
        #expect(interrupted == (!completed && !refused))
        #expect(world.place(notes) == (refused ? 2 : 1))
        #expect(run.result.placed == (completed ? 3 : 0))
        let detail = run.presentation.pillDetail
        #expect(detail.contains("Windows brought to Desktop 1 stay there.") == interrupted, "\(detail)")
        if interruption == "escape" { #expect(detail.contains("cancelled")) }
        else if !completed { #expect(detail.contains("Another window action stopped the layout."), "\(detail)") }
    }

    /// Escape during placement leaves the windows on the desktop where Apply gathered them.
    @Test(arguments: ["brought", "local", "minimized"])
    func cancellingPlacementExplainsACompletedDesktopMove(_ origin: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: origin == "brought" ? 2 : 1)
        await world.tour()
        if origin == "minimized" { world.minimize(notes); await world.settle() }
        let applier = try #require(world.model.savedLayoutApplier)
        var stopped = false
        world.system.onFrameWrite = { [unowned world] _, _ in
            guard !stopped, !applier.isGathering, world.place(notes) == 1 else { return }
            stopped = true
            applier.cancel()
        }
        let run = try await world.apply(DesktopWorld.columns("Mail", "Notes"))
        let detail = run.presentation.pillDetail
        #expect(stopped && world.place(notes) == 1 && run.result.placed == 0, "\(detail)")
        #expect(detail.contains("Windows brought to Desktop 1 stay there.") == (origin == "brought"), "\(detail)")
    }

    /// Choosing the same layout after a snap is a new request, even before the interrupted Apply returns.
    @Test(arguments: ["start", "gathering", "duplicate"])
    func aNewApplyAfterASnapGetsItsTurn(_ moment: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.onPause = nil; world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 3)
        await world.tour()
        let work = try file(DesktopWorld.halves("Mail", "Notes"), "Work", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        var choseAgain = false
        func chooseAgain() {
            if moment != "duplicate" {
                world.system.focusedID = mail
                world.model.perform(.rightHalf)
                #expect((world.frame(mail)?.minX ?? 0) >= world.screen.visibleFrame.midX - 2)
            }
            choseAgain = world.model.applySavedLayoutAction(work, display: world.screen.id)
            #expect((applier.waitingRequest == .apply) == (moment != "duplicate"))
        }
        world.onPause = {
            if moment == "gathering", !choseAgain { chooseAgain() }
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        if moment != "gathering" { chooseAgain() }
        await finish(world)
        #expect(choseAgain && world.place(notes) == 1 && applier.lastRun?.result.placed == 2, "\(applier.message ?? "-")")
        #expect(world.frame(mail)?.minX == world.screen.visibleFrame.minX)
        #expect(world.launcher.launches.isEmpty)
    }

    /// Center & Resize keeps Focus mode on. An earlier Apply cannot bring the other windows back.
    @Test(arguments: ["start", "preparing", "uninterrupted"])
    func aNewFocusActionWinsDuringPreparation(_ moment: String) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.onPause = nil; world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        await world.startFocusMode(mail)
        let display = world.screen.id
        let applier = try #require(world.model.savedLayoutApplier)
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        func minimized() -> Bool { world.system.windows.first(where: { $0.id == notes })?.isMinimized == true }
        try #require(world.model.isInFocusMode(display) && minimized())
        var centered: BTRect?
        func center() {
            world.system.focusedID = mail
            world.model.perform(.centerResize)
            centered = world.frame(mail)
            #expect(world.model.isInFocusMode(display) && minimized() && centered != world.screen.visibleFrame)
        }
        world.onPause = {
            if moment == "preparing", centered == nil { center() }
        }
        #expect(world.model.applySavedLayoutAction(work, display: display))
        if moment == "start" { center() }
        await finish(world)
        if moment == "uninterrupted" {
            #expect(!world.model.isInFocusMode(display) && !minimized() && applier.lastRun?.result.placed == 2)
        } else {
            let expected = try #require(centered)
            #expect(world.model.isInFocusMode(display) && minimized())
            #expect(world.frame(mail) == expected)
            #expect(applier.lastRun?.result.placed == 0 && !applier.canUndo)
        }
    }

    /// Two fast tab choices can leave the second one queued. Apply was chosen last.
    @Test(arguments: ["keys", "clicks"], [false, true])
    func tabChoicesOnlyStopAnEarlierApply(_ input: String, _ applyFirst: Bool) async throws {
        let world = try DesktopWorld(mode: .tabbed)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1), music = world.add("Music", on: 1)
        await world.tour()
        let tabs = try await world.apply(DesktopWorld.panes(["Mail", "Notes", "Music"]))
        try #require(tabs.result.placed == 3)
        await finish(world)
        let applier = try #require(world.model.savedLayoutApplier)
        let work = DesktopWorld.columns("Mail", "Notes", "Music")
        world.system.focusedID = mail
        if applyFirst { applier.start(work, displayID: world.screen.id) }
        for id in [notes, music] {
            if input == "keys" { world.model.perform(.nextTab) }
            else { world.model.performTabbed(.select(id)) }
        }
        if !applyFirst { applier.start(work, displayID: world.screen.id) }
        await finish(world)
        let result = try #require(applier.lastRun?.result)
        if applyFirst {
            #expect(result.placed == 0 && world.session(1)?.tabbedState?.panes.first?.selected == music)
        } else {
            #expect(result.placed == 3 && result.issues.isEmpty)
            #expect(world.session(1)?.mode == .bento)
        }
    }

    /// Escape reached BetterTile only through its event tap. The user then chooses the same layout again.
    @Test func theSameLayoutRunsAgainAfterEscape() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 3)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier), work = try file(DesktopWorld.halves("Mail", "Notes"), "Work", in: world)
        var escape: (@MainActor () -> Void)?, isStopped = false, hasChosen = false
        applier.observesKeyboard = true
        applier.observeKeyDown = { _ in {} }
        world.runtime.observeEscape = { escape = $0; return { escape = nil } }
        world.onVisit = { if $0 == 3, !isStopped { isStopped = true; escape?() } }
        world.onPause = { [unowned world] in
            if isStopped, !hasChosen { hasChosen = world.model.applySavedLayoutAction(work, display: world.screen.id) }
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(isStopped && hasChosen && world.place(notes) == 1, "\(applier.lastRun?.presentation.pillDetail ?? "-")")
    }

    /// The user chooses a setup command, and then the layout that runs already. The setup command still follows.
    @Test func theRunningLayoutDoesNotReplaceASave() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 3)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier), work = try file(DesktopWorld.halves("Mail", "Notes"), "Work", in: world)
        var hasChosen = false
        world.onVisit = { [unowned world] space in
            guard space == 3, !hasChosen else { return }
            hasChosen = true
            #expect(world.runtime.beginSetup(.save(nil), revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher) == nil)
            #expect(world.model.applySavedLayoutAction(work, display: world.screen.id) && applier.waitingRequest == .setup)
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(hasChosen && world.saved(with: "Notes") != nil && status(world).hasPrefix("Setup saved."), "“\(status(world))”")
    }

    /// The user chooses Undo Apply while a second layout is on its way. Undo belongs to that one.
    @Test(arguments: [true, false]) func anUndoDuringAnApplyUndoesThatApply(_ changes: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), music = world.add("Music", on: 1), notes = world.add("Notes", on: 3)
        await world.tour()
        _ = try await world.apply(DesktopWorld.halves("Mail", "Music"))
        let before = [mail, music].map(world.frame), applier = try #require(world.model.savedLayoutApplier)
        let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world)
        var hasChosen = false, escape: (@MainActor () -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { _ in {} }
        world.runtime.observeEscape = { escape = $0; return { escape = nil } }
        world.onVisit = { [unowned world] space in
            guard space == 3, !hasChosen else { return }
            hasChosen = true
            // Escape ends the Apply before it moves a window.
            if !changes { escape?() }
            world.model.undoApply(on: nil)
            world.model.undoApply(on: nil)
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(hasChosen && [mail, music].map(world.frame) == before && (world.place(notes) == 1) == changes)
        #expect(applier.message == (changes ? "Notes stays on this desktop." : "The layout changed nothing, so there is nothing to undo."), "“\(applier.message ?? "-")”")
    }

    /// The new windows already fit when they arrive. Undo cannot put them back on a different desktop or close their apps.
    @Test(arguments: [LayoutMode.bento, .tabbed]) func undoWhenTheWindowsAlreadyFitOnArrival(_ mode: LayoutMode) async throws {
        let world = try DesktopWorld(mode: mode)
        defer { world.close() }
        world.model.hasAccessibilityPermission = true
        let calendar = world.add("Calendar", on: 3, BTRect(x: 40, y: 80, width: 460, height: 440))
        let notes = world.add("Notes", on: 3, BTRect(x: 520, y: 80, width: 460, height: 440))
        for window in world.system.windows { world.system.applicationBundles[window.id] = window.bundleIdentifier }
        await world.tour()
        await world.go(to: 3)
        await world.settle()
        world.model.saveCurrentLayout(on: world.screen.id)
        await finish(world)
        let layout = try #require(try world.model.savedLayoutActions.files.entries().first)
        world.remove(calendar)
        world.launcher.quit.insert("com.example.Calendar")
        await world.go(to: 2)
        await world.settle()
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let applier = try #require(world.model.savedLayoutApplier)
        var asked = false
        world.onVisit = { [unowned world] desktop in
            guard desktop == 3, !asked else { return }
            asked = true
            world.model.undoApply(on: world.screen.id)
        }
        try #require(world.model.applySavedLayoutAction(layout.lastPathComponent, display: world.screen.id))
        await finish(world)
        try #require(asked && world.place(notes) == 2 && applier.lastRun?.offersUndo == false)
        #expect(applier.message?.contains("stay on this desktop") == true)
        #expect(world.model.lastActionFeedback?.kind == .warning)
    }

    /// An earlier Apply on the second display, then one on the first. A new one on the second display stops at once. Undo belongs to that one.
    @Test func anUndoDuringAnApplyLeavesEarlierOnesAlone() async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), music = world.add("Music", on: 5), notes = world.add("Notes", on: 6)
        world.add("Term", on: 1); world.add("Chat", on: 5)
        await world.tour()
        let applier = try #require(world.model.savedLayoutApplier)
        for (app, second, display) in [("Music", "Chat", other), ("Mail", "Term", world.screen.id)] {
            #expect(world.model.applySavedLayoutAction(try file(DesktopWorld.columns(app, second), app, in: world), display: display))
            await finish(world)
        }
        let before = [mail, music].map(world.frame)
        let work = try file(DesktopWorld.columns("Music", "Notes"), "Work", in: world)
        var hasChosen = false
        world.onVisit = { [unowned world] _ in
            guard !hasChosen else { return }
            hasChosen = true
            world.runtime.cancelSetup()
            world.model.undoApply(on: nil)
        }
        #expect(world.model.applySavedLayoutAction(work, display: other))
        await finish(world)
        #expect(hasChosen && [mail, music].map(world.frame) == before && world.place(notes) == 6, "“\(applier.message ?? "-")”")
        #expect(applier.message == "The layout changed nothing, so there is nothing to undo.", "“\(applier.message ?? "-")”")
    }

    /// The user goes to another desktop while Apply works, looks around there and presses Escape. They stay there, also when Apply
    /// already left again.
    @Test(arguments: [true, false]) func escapeEndsOnTheDesktopWhereTheUserWentLast(_ clicks: Bool) async throws {
        var wrong = [String](), tried = 0
        for look in 1...9 {
            for wait in [1, 4, 8] {
                let world = try DesktopWorld(mode: .bento)
                defer { world.close() }
                world.add("Notes", on: 1); world.add("Mail", on: 4); world.add("Music", on: 2)
                await world.tour()
                let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
                var looks = 0, goes: Int?, isStopped = false
                world.onPause = { [unowned world] in
                    looks += 1
                    if goes == nil, looks >= look, ![2, 3].contains(world.current) {
                        goes = looks
                        if clicks { world.clicks = 1 }
                        await world.go(to: 3)
                    } else if let goes, looks == goes + wait, world.runtime.setup.busy { isStopped = true; world.runtime.cancelSetup() }
                }
                #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
                await finish(world)
                guard isStopped else { continue }
                tried += 1
                if world.current != 3 { wrong.append("look \(look), Escape \(wait) looks later: shows \(world.current), visits \(world.visits)") }
            }
        }
        #expect(tried > 2 && wrong.isEmpty, "\(tried) tries\n\(wrong.joined(separator: "\n"))")
    }

    /// The first layout belongs to desktop 1 and the second one to desktop 2, where the user chose it. Escape stops the second one.
    @Test func escapeInTheSecondApplyShowsItsDesktop() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Mail", on: 4); world.add("Music", on: 2); world.add("Code", on: 3)
        await world.tour()
        let first = try file(DesktopWorld.columns("Notes", "Mail"), "First", in: world), second = try file(DesktopWorld.columns("Music", "Code"), "Second", in: world)
        var hasChosen = false, isStopped = false
        world.onPause = { [unowned world] in
            let applier = world.model.savedLayoutApplier!
            if !hasChosen, world.runtime.setup.busy {
                hasChosen = true
                world.clicks = 1
                await world.go(to: 2)
                #expect(world.model.applySavedLayoutAction(second, display: world.screen.id))
            } else if hasChosen, !isStopped, applier.lastRun != nil, world.current == 3, world.runtime.setup.busy { isStopped = true; world.runtime.cancelSetup() }
        }
        #expect(world.model.applySavedLayoutAction(first, display: world.screen.id))
        await finish(world)
        #expect(isStopped && world.current == 2, "Shows \(world.current), visits \(world.visits), “\(status(world))”")
    }

    /// Escape comes while a window passes desktop 3 on its way. It must not stay there.
    @Test(arguments: [true, false]) func aWindowOnItsWayComesAlongAfterEscape(_ restores: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Music", on: 2)
        let mail = world.add("Mail", on: 4)
        await world.tour()
        #expect(await world.save() == nil)
        if restores { await world.move(mail, to: 1) }
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        var isStopped = false
        let actions: () -> WorkspaceRestoration.Actions = { [unowned world] in
            var actions = world.actions
            let carry = actions.carry
            actions.carry = { window, from, space, since, other, allowed in
                guard !isStopped else { return await carry(window, from, space, since, other, allowed) }
                isStopped = true
                world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: .init(rawValue: 3))
                world.system.desktopObservation?.windowMembership[window] = [.init(rawValue: 3)]
                await world.go(to: 3)
                world.runtime.cancelSetup()
                return .interrupted
            }
            return actions
        }
        if restores {
            #expect(world.runtime.beginSetup(.restore, revision: world.runtime.setup.revision, actions: actions, launcher: world.launcher) == nil)
        } else {
            world.runtime.applyActions = actions
            #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        }
        await finish(world)
        #expect(isStopped && world.place(mail) == 1 && world.current == 1, "Mail is on \(world.place(mail) ?? 0), shows \(world.current)")
    }

    /// The window cannot come along either. Then the result says where it is.
    @Test(arguments: [true, false]) func aWindowThatStaysOnTheWayIsNamed(_ restores: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Music", on: 2)
        let mail = world.add("Mail", on: 4)
        await world.tour()
        #expect(await world.save() == nil)
        if restores { await world.move(mail, to: 1); await world.move(mail, to: 2) }
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        var isStopped = false
        let actions: () -> WorkspaceRestoration.Actions = { [unowned world] in
            var actions = world.actions
            actions.carry = { window, from, _, _, _, _ in
                guard !isStopped else { return .interrupted }
                isStopped = true
                world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: .init(rawValue: 3))
                world.system.desktopObservation?.windowMembership[window] = [.init(rawValue: 3)]
                await world.go(to: 3)
                world.runtime.cancelSetup()
                return .interrupted
            }
            return actions
        }
        if restores {
            #expect(world.runtime.beginSetup(.restore, revision: world.runtime.setup.revision, actions: actions, launcher: world.launcher) == nil)
        } else {
            world.runtime.applyActions = actions
            #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        }
        await finish(world)
        #expect(isStopped && world.place(mail) == 3 && world.current == 1, "Mail is on \(world.place(mail) ?? 0), shows \(world.current)")
        #expect(world.model.statusMessage?.contains("Mail is on Desktop 3 now.") == true, "\(world.model.statusMessage ?? "-")")
        if restores { #expect(world.model.lastActionFeedback?.kind == .warning && world.model.lastActionFeedback?.detail == "Mail is on Desktop 3 now.") }
    }

    /// The first try left Mail on Desktop 3, and the next one starts there. Escape or a refusal then still names it.
    @Test(arguments: [true, false]) func aWindowLeftOnTheWayBeforeTheLastTryIsNamed(_ escapes: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1)
        let mail = world.add("Mail", on: 4)
        await world.tour()
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        var tries = 0
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            actions.carry = { window, from, _, _, _, _ in
                tries += 1
                if tries == 1 {
                    world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: .init(rawValue: 3))
                    world.system.desktopObservation?.windowMembership[window] = [.init(rawValue: 3)]
                    await world.go(to: 3)
                    world.clicks = 1
                    return .interrupted
                }
                if escapes { world.runtime.cancelSetup() }
                return escapes ? .interrupted : .refused
            }
            return actions
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(tries >= 2 && world.current == 1 && world.place(mail) == 3, "\(tries) tries, shows \(world.current)")
        #expect(world.model.statusMessage?.contains("Mail is on Desktop 3 now.") == true, "\(world.model.statusMessage ?? "-")")
    }

    /// Apply went to desktop 4 itself. A click there and a step that macOS refuses later do not make it the desktop of the user.
    @Test(arguments: [true, false]) func aRefusedStepAfterAClickKeepsTheHome(_ clicks: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Mail", on: 4)
        await world.tour()
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        var carries = 0, clicked = false
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            let carry = actions.carry
            actions.carry = { window, from, space, since, other, allowed in
                carries += 1
                if carries == 1 {
                    world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: .init(rawValue: 3))
                    await world.system.advance(by: .milliseconds(1500))
                    return .refused
                }
                if carries == 2 { world.runtime.cancelSetup(); return .interrupted }
                return await carry(window, from, space, since, other, allowed)
            }
            return actions
        }
        world.onPause = { [unowned world] in
            if clicks, world.current == 4, !clicked { (clicked, world.clicks) = (true, 1) }
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(clicked == clicks && carries >= 2 && world.current == 1, "Shows \(world.current), visits \(world.visits)")
    }

    /// The user presses Escape twice, or clicks while the command stops. It still goes back to their desktop.
    @Test(arguments: 1...4) func inputWhileTheCommandStopsDoesNotStrandTheUser(_ later: Int) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Mail", on: 4)
        await world.tour()
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        var looks: Int?
        world.onPause = { [unowned world] in
            if let now = looks { looks = now + 1; if now + 1 == later { world.clicks = 1 } } else if world.current == 4 { looks = 0; world.runtime.cancelSetup() }
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(looks != nil && world.current == 1, "Shows \(world.current), visits \(world.visits)")
    }

    /// Save Current Layout waited for an Apply and goes back to its desktop. Escape, also twice, ends it there, where the user chose it.
    @Test(arguments: [false, true]) func escapeOfAWaitingCaptureEndsOnItsDesktop(_ twice: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Mail", on: 4); world.add("Music", on: 2)
        await world.tour()
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world), known = try world.model.savedLayoutActions.files.entries()
        var hasChosen = false, isStopped = false
        world.onPause = { [unowned world] in
            if !hasChosen, world.runtime.setup.busy {
                hasChosen = true
                world.clicks = 1
                await world.go(to: 2)
                world.model.saveCurrentLayout(on: world.screen.id)
            } else if hasChosen, !isStopped, world.model.savedLayoutApplier?.isCapturing == true, world.runtime.setup.busy {
                isStopped = true
                world.runtime.cancelSetup()
                if twice { world.clicks = 1 }
            }
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(try isStopped && world.current == 2 && world.model.savedLayoutActions.files.entries() == known, "Shows \(world.current), visits \(world.visits)")
    }

    /// The user goes to desktop 3 during an Apply and chooses Save Current Setup or Restore Setup there. The Apply ends on its own desktop.
    /// The command waits for it, and for the Window Switcher, and then shows desktop 3 again.
    @Test(arguments: [true, false], [true, false]) func aSetupCommandEndsWhereItWasChosen(_ saves: Bool, withSwitcher: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 2); world.add("Music", on: 3)
        await world.tour()
        try #require(await world.save() == nil)
        let work = try file(DesktopWorld.columns("Mail", "Notes"), "Work", in: world), revision = world.runtime.setup.revision
        var hasChosen = false, isOpen = false
        world.onPause = { [unowned world] in
            guard !hasChosen else { return }
            hasChosen = true
            world.clicks = 1
            await world.go(to: 3)
            #expect(world.runtime.beginSetup(saves ? .save(nil) : .restore, revision: revision, actions: { world.actions }, launcher: world.launcher) == nil)
        }
        let applier = try #require(world.model.savedLayoutApplier), didFinish = applier.didFinish
        applier.didFinish = { [unowned world] in
            didFinish()
            if withSwitcher, !isOpen { world.runtime.beginPicker(); isOpen = world.runtime.picker != nil }
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        if withSwitcher {
            for _ in 0..<600 where !isOpen { await world.system.advance(by: .milliseconds(100)) }
            for _ in 0..<20 { await world.system.advance(by: .milliseconds(100)) }
            #expect(isOpen && applier.waitingRequest == .setup && !world.runtime.setup.busy)
            world.runtime.picker?.cancel()
        }
        await finish(world)
        #expect(hasChosen)
        #expect(status(world).hasPrefix(saves ? "Setup saved." : "Setup restored on"), "“\(status(world))”")
        #expect(world.current == 3 && !status(world).contains("return"), "The user chose it on desktop 3. Now desktop \(world.current) shows. “\(status(world))”")
    }

    /// The user put the windows back. Undo finds nothing to do on the desktop of the layout, and goes back.
    @Test func anUndoOfWindowsInTheirPlacesGoesBack() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1); world.add("Music", on: 2)
        await world.tour()
        let frames = world.frames
        try #require(await world.apply(DesktopWorld.halves("Mail", "Notes")).offersUndo && world.frames != frames)
        for (id, frame) in frames { world.edit(id) { $0.frame = frame } }
        await world.go(to: 2)
        await world.settle()
        world.model.undoApply(on: world.screen.id)
        await finish(world)
        #expect(world.current == 2 && world.model.lastActionFeedback?.message == "Windows already in place", "\(world.current) \(world.model.lastActionFeedback?.message ?? "-")")
    }

    /// A window of the layout was closed meanwhile. Undo finds that out on the desktop of the layout, and goes back.
    @Test func anUndoThatChangesNothingGoesBack() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1, .init(x: 40, y: 60, width: 500, height: 400))
        let notes = world.add("Notes", on: 1)
        world.add("Music", on: 2)
        await world.tour()
        let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world)
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        await world.go(to: 2)
        await world.settle()
        world.remove(notes)
        world.model.undoApply(on: world.screen.id)
        await finish(world)
        #expect(world.visits.contains(1) && world.current == 2, "Shows \(world.current), visits \(world.visits)")
        #expect(world.model.lastActionFeedback?.message.hasPrefix("Couldn’t undo the layout") == true, "\(world.model.lastActionFeedback?.message ?? "-")")
    }

    /// The user chooses another layout while such an Undo runs. It waits until the desktop of the user shows again.
    @Test func aLayoutChosenDuringAnUndoThatChangesNothingRuns() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 1)
        world.add("Music", on: 2); world.add("Code", on: 2)
        await world.tour()
        let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world), play = try file(DesktopWorld.halves("Music", "Code"), "Play", in: world)
        let applier = try #require(world.model.savedLayoutApplier), session = SavedLayoutApplySession(applier: applier)
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        await world.go(to: 2)
        await world.settle()
        world.remove(notes)
        let editor = SavedLayoutEditor(files: world.model.savedLayoutActions.files)
        try #require(editor.load(editor.files.directory.appendingPathComponent(work)))
        let page = SavedLayoutSettings(editor: editor, model: world.model, suppliedSession: session, readTargetDisplays: { [] }), document = try #require(editor.document)
        var texts = Set<String>()
        world.onPause = { if applier.isApplying, applier.isUndoing { texts.insert(page.applyingStatus(document)) } }
        world.model.undoApply(on: world.screen.id)
        await world.system.advance(by: .milliseconds(100))
        #expect(applier.isUndoing && world.model.applySavedLayoutAction(play, display: world.screen.id))
        await finish(world)
        #expect(world.current == 2 && applier.lastRun?.layoutName == "Play" && applier.lastRun?.result.placed == 2, "Shows \(world.current), “\(applier.lastRun?.presentation.message ?? "-")”")
        #expect(texts.isSubset(of: ["Undoing…", "Another layout comes next…"]) && !texts.isEmpty, "\(texts)")
    }

    /// The windows of the layout are gone, so Undo changes nothing. The desktop of the user has one maximized window, and keeps it.
    @Test func anUndoThatChangesNothingLeavesFocusModeOn() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 1), music = world.add("Music", on: 2)
        world.add("Code", on: 2)
        await world.tour()
        let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world)
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        await world.go(to: 2)
        await world.settle()
        await world.startFocusMode(music)
        try #require(world.model.isInFocusMode(world.screen.id))
        world.remove(notes)
        world.model.undoApply(on: world.screen.id)
        await finish(world)
        #expect(world.visits.contains(1) && world.current == 2 && world.model.isInFocusMode(world.screen.id), "Shows \(world.current)")
    }

    /// The user chooses Undo while Apply places the windows. It undoes this Apply.
    @Test func anUndoWhileTheWindowsArePlacedUndoesThem() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1, .init(x: 40, y: 60, width: 500, height: 400)); world.add("Notes", on: 1)
        await world.tour()
        let before = world.frames, applier = try #require(world.model.savedLayoutApplier), commit = applier.commit
        let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world)
        var hasChosen = false
        applier.commit = { [unowned world] plan, desktop, state, isCurrent in
            if !hasChosen { hasChosen = true; world.model.undoApply(on: nil) }
            return await commit(plan, desktop, state, isCurrent)
        }
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        #expect(hasChosen && world.frames == before, "\(world.model.lastActionFeedback?.message ?? "-")")
    }

    /// Two displays have an Undo. A layout that changes nothing runs on the first one, and Undo there never reaches the other.
    @Test(arguments: ["menu", "page"]) func undoStaysOnTheDisplayOfItsApply(_ place: String) async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        let mail = world.add("Mail", on: 1, .init(x: 40, y: 60, width: 500, height: 400))
        world.add("Notes", on: 1); world.add("Code", on: 5); world.add("Text", on: 5)
        await world.tour()
        let initial = world.frames, applier = try #require(world.model.savedLayoutApplier)
        let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world)
        let play = try file(DesktopWorld.halves("Code", "Text"), "Play", in: world)
        for (layout, display) in [(work, world.screen.id), (play, other)] {
            #expect(world.model.applySavedLayoutAction(layout, display: display))
            await finish(world)
        }
        let before = world.frames
        guard place == "page" else {
            #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
            world.model.undoApply(on: nil)
            #expect(applier.waitingRequest == .undo)
            await finish(world)
            #expect(world.frames == before, "\(world.model.lastActionFeedback?.message ?? "-")")
            return
        }
        let session = SavedLayoutApplySession(applier: applier, positions: { .init(file: work, store: .init(files: world.model.savedLayoutActions.files)) })
        session.apply(document: try world.model.savedLayoutActions.load(work), displayID: world.screen.id)
        await finish(world)
        session.undo()
        await finish(world)
        #expect(world.frames[mail] == initial[mail] && world.frames.filter { world.place($0.key) == 5 } == before.filter { world.place($0.key) == 5 })
    }

    /// Save waits for the Window Switcher, which opens as an Apply ends. The user then chooses a layout, and the newest request wins.
    /// Escape closes the switcher and drops the save. Without an Apply the save waits in the same way.
    @Test(arguments: ["closes it", "chooses", "Escape"], [true, false]) func aSaveWaitsForTheSwitcher(_ next: String, _ afterApply: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1); world.add("Music", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        world.add("Code", on: 1)
        await world.settle()
        let work = try file(DesktopWorld.columns("Mail", "Notes"), "Work", in: world)
        let other = try file(DesktopWorld.columns("Music", "Mail"), "Next", in: world)
        let applier = try #require(world.model.savedLayoutApplier), didFinish = applier.didFinish
        var isOpen = false, escape: (@MainActor () -> Void)?
        applier.observesKeyboard = true
        applier.observeKeyDown = { _ in {} }
        world.runtime.observeEscape = { escape = $0; return { escape = nil } }
        applier.didFinish = { [unowned world] in
            didFinish()
            if !isOpen { world.runtime.beginPicker(); isOpen = world.runtime.picker != nil }
        }
        if afterApply { #expect(world.model.applySavedLayoutAction(work, display: world.screen.id)) } else { world.runtime.beginPicker(); isOpen = world.runtime.picker != nil }
        #expect(world.runtime.beginSetup(.save(nil), revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher) == nil)
        // The switcher cannot open before the start of Apply is over.
        while applier.isStarting { await Task.yield() }
        for _ in 0..<20 { await world.system.advance(by: .milliseconds(100)) }
        #expect(isOpen && applier.waitingRequest == .setup && !world.runtime.setup.busy && world.saved(with: "Code") == nil)
        #expect(status(world) == WorkspaceRuntime.waitsForSwitcher)
        #expect(escape != nil)
        if next == "Escape" { escape?() }
        world.runtime.picker?.cancel()
        if next == "chooses" { #expect(world.model.applySavedLayoutAction(other, display: world.screen.id)) }
        for _ in 0..<5 { await world.system.advance(by: .milliseconds(100)) }
        await finish(world)
        #expect((world.saved(with: "Code") != nil) == (next == "closes it") && escape == nil, "\(status(world))")
        #expect(applier.lastRun?.layoutName == (next == "chooses" ? "Next" : afterApply ? "Work" : nil))
        if next == "Escape" { #expect(status(world) == "Save cancelled.") }
    }

    /// Escape comes while Undo places the windows, and perhaps once more before (3) or on (2) the way back. Undo ends where the user chose it.
    @Test(arguments: 0...3) func escapeWhileUndoPlacesTheWindowsSaysSo(_ stopsElsewhere: Int) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1, .init(x: 40, y: 60, width: 500, height: 400)); world.add("Notes", on: 1)
        await world.tour()
        let work = try file(DesktopWorld.halves("Notes", "Mail"), "Work", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        #expect(world.model.applySavedLayoutAction(work, display: world.screen.id))
        await finish(world)
        let commit = applier.commit, home: UInt64 = stopsElsewhere > 0 ? 2 : 1
        await world.go(to: home)
        world.onVisit = { [unowned world] in if stopsElsewhere == 2, $0 == home { world.runtime.cancelSetup(); world.onVisit = nil } }
        applier.commit = { plan, desktop, state, isCurrent in
            applier.cancel()
            if stopsElsewhere == 3 { world.clicks = 2 }
            return await commit(plan, desktop, state, isCurrent)
        }
        world.model.undoApply(on: world.screen.id)
        await finish(world)
        #expect(world.model.lastActionFeedback?.message.hasPrefix("Undo cancelled") == true, "\(world.model.lastActionFeedback?.message ?? "-")")
        #expect(world.current == home, "Shows \(world.current), visits \(world.visits)")
    }

    /// Escape leaves a window on another desktop. The Saved Layouts page says where, like the status message does.
    @Test func thePageSaysWhereACancelledApplyLeftAWindow() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Notes", on: 1)
        let mail = world.add("Mail", on: 4)
        await world.tour()
        let work = try file(DesktopWorld.columns("Notes", "Mail"), "Work", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        let editor = SavedLayoutEditor(files: world.model.savedLayoutActions.files)
        try #require(editor.load(editor.files.directory.appendingPathComponent(work)))
        let document = try #require(editor.document), session = SavedLayoutApplySession(applier: applier)
        let page = SavedLayoutSettings(editor: editor, model: world.model, suppliedSession: session,
            targetOverride: .init(displayID: world.screen.id, spaceID: .init(rawValue: 1)), readTargetDisplays: { [] })
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            actions.carry = { window, from, _, _, _, _ in
                world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: .init(rawValue: 3))
                world.system.desktopObservation?.windowMembership[window] = [.init(rawValue: 3)]
                await world.go(to: 3)
                world.runtime.cancelSetup()
                return .interrupted
            }
            return actions
        }
        session.apply(document: document, displayID: world.screen.id)
        await finish(world)
        #expect(world.place(mail) == 3 && status(world).contains("Mail is on Desktop 3 now."), "\(status(world))")
        let text = page.pageStatus(document, states: applier.slotStatuses) + " / " + page.pageDetail(document)
        #expect(text.contains("Desktop 3"), "\(text)")
    }

    /// Apply on the card of a layout that is not open yet opens it and applies it. Another card can be opened meanwhile.
    /// Neither gives a warning about a running Apply, and the page never calls the layout of the user another one.
    @Test(arguments: [false, true]) func applyOnAnotherCardWarnsOfNothing(_ opensAnotherCard: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 2); world.add("Slides", on: 3)
        await world.tour()
        let editor = SavedLayoutEditor(files: world.model.savedLayoutActions.files), folder = editor.files.directory
        let first = folder.appendingPathComponent(try file(DesktopWorld.columns("Mail", "Slides"), "First", in: world))
        let second = folder.appendingPathComponent(try file(DesktopWorld.columns("Mail", "Notes"), "Second", in: world))
        let applier = try #require(world.model.savedLayoutApplier), session = SavedLayoutApplySession(applier: applier)
        editor.refreshLibrary()
        try #require(editor.load(first))
        let page = SavedLayoutSettings(editor: editor, model: world.model, suppliedSession: session, readTargetDisplays: { [] })
        let host = try SettingsSnapshotHost(page, dark: true, width: 770, height: 900, fitHeight: false)
        defer { host.close() }
        host.settle()
        page.applyCard(second)
        var warnings = Set<String>(), texts = Set<String>()
        for look in 0..<200 where applier.mustWait || applier.lastRun == nil {
            if opensAnotherCard, look == 1 { page.request(.open(first)) }
            host.settle()
            if let problem = session.problem { warnings.insert(problem) }
            if applier.isApplying, let document = editor.document { texts.insert(document.name + ": " + page.applyingStatus(document)) }
            await world.system.advance(by: .milliseconds(100))
        }
        host.settle()
        #expect(applier.lastRun?.layoutName == "Second" && session.problem == nil && editor.document?.name == (opensAnotherCard ? "First" : "Second"))
        #expect(warnings.isEmpty, "\(warnings)")
        #expect(texts == (opensAnotherCard ? ["Second: Applying…", "First: Another layout is applying…"] : ["Second: Applying…"]), "\(texts)")
    }

    /// Apply on a card waits while a setup is restored. The page says that this layout comes next.
    @Test func aCardThatWaitsComesNext() async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Notes", on: 1)
        await world.tour()
        let editor = SavedLayoutEditor(files: world.model.savedLayoutActions.files), folder = editor.files.directory
        let first = folder.appendingPathComponent(try file(DesktopWorld.columns("Mail", "Notes"), "First", in: world))
        let second = folder.appendingPathComponent(try file(DesktopWorld.columns("Notes", "Mail"), "Second", in: world))
        let applier = try #require(world.model.savedLayoutApplier), session = SavedLayoutApplySession(applier: applier)
        editor.refreshLibrary()
        try #require(editor.load(first))
        let page = SavedLayoutSettings(editor: editor, model: world.model, suppliedSession: session, readTargetDisplays: { [] })
        let document = try #require(editor.document), other = try #require(editor.entryDocuments[second])
        world.runtime.setup.busy = true
        editor.message = "Saved “First”. Choose Apply to bring these windows back."
        page.apply(document)
        #expect(editor.message == nil, "The words about the save are over")
        #expect(applier.waitingRequest == .apply && page.applyingStatus(document) == "This layout comes next…" && page.applyingStatus(other) == "Another layout comes next…")
        world.runtime.setup.busy = false
        applier.runNextAction()
        #expect(page.applyingStatus(document) == "Applying…" && page.applyingStatus(other) == "Another layout is applying…")
        await finish(world)
        #expect(applier.lastRun?.layoutName == "First")
    }

    /// Save Current Setup or an Apply runs, and the user goes on to desktop 3. The choice comes during the slide, before macOS names that desktop.
    @Test(arguments: ["a layout", "a layout in Settings", "Save Current Layout", "Save Current Setup"], [true, false])
    func aChoiceOnTheWayWaitsForItsDesktop(_ choice: String, _ saves: Bool) async throws {
        // A setup command never waits for another one, and the page refuses a layout while another one is being applied.
        guard choice != (saves ? "Save Current Setup" : "a layout in Settings") else { return }
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Mail", on: 1)
        let chat = world.add("Chat", on: 3)
        world.add("Text", on: 3); world.add("Code", on: 4)
        await world.tour()
        let first = try file(DesktopWorld.columns("Notes", "Code"), "First", in: world), document = DesktopWorld.halves("Chat", "Text")
        let second = try file(document, "Second", in: world)
        let applier = try #require(world.model.savedLayoutApplier), known = Set(try world.model.savedLayoutActions.files.entries())
        let session = SavedLayoutApplySession(applier: applier)
        var hasChosen = false
        world.onPause = { [unowned world] in
            guard world.current == 1, world.runtime.setup.busy, !hasChosen else { return }
            hasChosen = true
            world.leave(for: 3)
            world.clicks = 1
            // The loop at the end moves the time. This pause only waits for it, so the slide is no longer than a real one.
            try? await world.model.clock.sleep(for: .milliseconds(250))
            switch choice {
            case "a layout": #expect(world.model.applySavedLayoutAction(second, display: world.screen.id))
            case "a layout in Settings": session.apply(document: document, displayID: world.screen.id)
            case "Save Current Layout": world.model.saveCurrentLayout(on: world.screen.id)
            default:
                #expect(world.runtime.beginSetup(.save(nil), revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher) == nil)
            }
            try? await world.model.clock.sleep(for: .milliseconds(350))
            await world.arrive(after: .zero)
        }
        if saves {
            #expect(world.runtime.beginSetup(.save(nil), revision: world.runtime.setup.revision, actions: { world.actions }, launcher: world.launcher) == nil)
        } else { #expect(world.model.applySavedLayoutAction(first, display: world.screen.id)) }
        await finish(world)
        try #require(hasChosen)
        switch choice {
        case "Save Current Layout":
            let added = try world.model.savedLayoutActions.files.entries().filter { !known.contains($0) }
                .flatMap { try SavedLayoutValidator.decode(world.model.savedLayoutActions.files.read($0)).slots.flatMap(\.prefer) }
            #expect(Set(added) == [.app("com.example.Chat"), .app("com.example.Text")], "\(added) \(status(world))")
        case "Save Current Setup": #expect(world.current == 3 && world.saved(with: "Chat") != nil, "desktop \(world.current) \(status(world))")
        default: #expect(world.place(chat) == 3 && applier.lastDesktop?.spaceID.rawValue == 3, "Chat on \(world.place(chat) ?? 0) \(status(world))")
        }
    }

    /// An Apply slides to desktop 2 for one of its windows. macOS shows desktop 3 when the user pressed its keys in that moment.
    /// A layout that they chose after the keys is for desktop 3. One that they chose before is for desktop 1.
    @Test(arguments: [true, false], ["the keys first", "the keys last", "no keys"])
    func theUserOvertakesTheCommand(_ applies: Bool, _ order: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Notes", on: 1); world.add("Mail", on: 1); world.add("Code", on: 2)
        let chat = world.add("Chat", on: 3)
        world.add("Text", on: 3)
        await world.tour()
        let first = try file(DesktopWorld.columns("Notes", "Code"), "First", in: world), second = try file(DesktopWorld.halves("Chat", "Text"), "Second", in: world)
        let applier = try #require(world.model.savedLayoutApplier)
        let known = Set(try world.model.savedLayoutActions.files.entries()), clock = world.model.clock
        world.runtime.visitInputIsQuiet = { _ in order != "the keys last" }
        var hasChosen = false, wasStopped = false
        world.runtime.applyActions = { [unowned world] in
            var actions = world.actions
            let visit = actions.visit, stopped = actions.wasStopped
            actions.wasStopped = { wasStopped || stopped() }
            actions.visit = { from, space, since, allowed in
                guard !hasChosen else { wasStopped = false; return await visit(from, space, since, allowed) }
                (hasChosen, wasStopped) = (true, order != "no keys")
                world.runtime.noteStep(on: from.displayID, from: from.spaceID, to: space)
                world.leave(for: space.rawValue)
                try? await clock.sleep(for: .milliseconds(250))
                if applies { #expect(world.model.applySavedLayoutAction(second, display: world.screen.id)) } else { world.model.saveCurrentLayout(on: world.screen.id) }
                try? await clock.sleep(for: .milliseconds(350))
                world.leave(for: wasStopped ? 3 : space.rawValue)
                if wasStopped { world.clicks = 1 }
                await world.arrive(after: .zero)
                return wasStopped ? nil : await visit(from, space, since, allowed)
            }
            return actions
        }
        #expect(world.model.applySavedLayoutAction(first, display: world.screen.id))
        await finish(world)
        try #require(hasChosen)
        let desktop: UInt64 = order == "the keys first" ? 3 : 1
        if applies {
            #expect(world.place(chat) == desktop && applier.lastDesktop?.spaceID.rawValue == desktop, "Chat on \(world.place(chat) ?? 0) \(status(world))")
        } else {
            let added = try world.model.savedLayoutActions.files.entries().filter { !known.contains($0) }
                .flatMap { try SavedLayoutValidator.decode(world.model.savedLayoutActions.files.read($0)).slots.flatMap(\.prefer) }
            #expect(Set(added) == Set((desktop == 3 ? ["Chat", "Text"] : ["Notes", "Mail", "Code"]).map { .app("com.example." + $0) }), "\(added) \(status(world))")
        }
    }
}

extension DesktopWorld {
    /// Lets the running command end, and the ones that wait for it.
    func finishCommand() async {
        guard let applier = model.savedLayoutApplier else { return }
        var calm = 0
        for _ in 0..<900 where calm < 15 {
            await system.advance(by: .milliseconds(100))
            calm = applier.mustWait || applier.waitingRequest != nil ? 0 : calm + 1
        }
        #expect(calm == 15, "It never ended")
    }
}
