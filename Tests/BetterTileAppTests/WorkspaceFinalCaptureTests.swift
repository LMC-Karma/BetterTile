// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// What Save does with a change that comes after its last look at a desktop.
@MainActor @Suite(.appTestApplication) struct WorkspaceFinalCaptureTests {
    /// Notes needs another read. By then Save has accepted Mail on the starting desktop.
    @Test(arguments: [false, true])
    func immediateRestoreUsesTheAcceptedAdaptiveFrames(moved: Bool) async throws {
        let world = try DesktopWorld(mode: .bento)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 2)
        await world.tour()
        let original = BTRect(x: 100, y: 90, width: 480, height: 420)
        world.edit(mail) { $0.frame = original }
        world.edit(notes) { $0.frame = original }
        var reread = false
        world.onPause = { [unowned world] in
            world.edit(notes) { $0.frame.origin.x += 60 }
            world.onPause = { [unowned world] in
                world.onPause = nil
                reread = true
                if moved { world.edit(mail) { $0.frame.origin.x += 110 } }
            }
        }
        try #require(await world.save() == nil)
        try #require(reread && world.visits.isEmpty)
        let saved = try #require(world.saved(with: "Mail"))
        let place = try #require(saved.floats.first).rect.frame(in: world.screen.visibleFrame)
        try #require(saved.mode == .bento && place.approximatelyEquals(original, tolerance: 1))
        let updated = try #require(world.saved(with: "Notes")?.floats.first).rect.frame(in: world.screen.visibleFrame)
        try #require(updated.approximatelyEquals(original.offsetBy(dx: 60, dy: 0), tolerance: 1))
        try #require(world.frame(notes)?.approximatelyEquals(updated, tolerance: 1) == true)
        try #require((world.frame(mail) != original) == moved)
        let writes = world.system.frameWriteCounts
        try #require(await world.restore() == nil)
        let restored = try #require(world.frame(mail))
        #expect(restored.approximatelyEquals(place, tolerance: 1), "Saved \(place), restored \(restored)")
        if !moved { #expect(world.system.frameWriteCounts[mail] == writes[mail]) }
        #expect(world.system.frameWriteCounts[notes] == writes[notes])
    }

    /// A different process with the same bundle ID has Hide on. The listed copy is still visible.
    @Test func aHiddenCopyDoesNotDelaySavingAVisibleWindow() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        await world.tour()
        var pauses = 0
        world.onPause = { pauses += 1 }
        try #require(await world.save() == nil)
        let ordinary = pauses
        pauses = 0
        let hidden = world.add("Mail", on: 1)
        world.edit(hidden) { $0.isHidden = true }
        try #require(await world.save() == nil)
        #expect(world.visits.isEmpty && world.saved(with: "Mail")?.slots.count == 1)
        #expect(pauses == ordinary, "Ordinary Save paused \(ordinary) times, Save with another copy paused \(pauses) times")
    }

    /// Another process of Mail starts and hides. As in macOS, its window then belongs to no desktop.
    @discardableResult private func addHiddenCopy(of app: String, to world: DesktopWorld) -> WindowID {
        let copy = world.add(app, on: 1)
        world.edit(copy) { $0.isHidden = true }
        world.system.desktopObservation?.windowMembership[copy] = nil
        return copy
    }

    /// The app of this window does not answer any longer, or macOS does not tell the desktop of the window.
    /// Like the real window system, a read names an unread app only while its window is on the screen.
    private func lose(_ id: WindowID, in world: DesktopWorld, to evidence: String = "unread") throws -> WindowSnapshot {
        let window = try #require(world.system.windows.first { $0.id == id }), app = try #require(window.bundleIdentifier)
        let home = try #require(world.place(id))
        if evidence == "no desktop" { world.unplace(id) } else {
            world.system.windows.removeAll { $0.id == id }
            world.system.applicationBundles[id] = app
        }
        func name(on space: UInt64) {
            world.system.unreadVisibleApplicationBundles = evidence == "unread" && space == home ? [app] : []
            // The window itself shows on its own desktop. From another one, only its app is known.
            world.system.unlocatedPickerBundles = evidence == "unlocated" || evidence == "no desktop" && space != home ? [app] : []
        }
        name(on: world.current)
        world.onVisit = { name(on: $0) }
        return window
    }

    /// The visible Mail process does not answer, or macOS does not tell the desktop of its window. Hide on another
    /// Mail process explains neither, so the desktop keeps its earlier save. The other desktop is still saved.
    @Test(arguments: [UInt64(1), 2], [("unread", true), ("unlocated", true), ("no desktop", true),
                                      ("unread", false), ("unlocated", false), ("no desktop", false)])
    func aHiddenCopyDoesNotExcuseAVisibleAppThatDoesNotAnswer(on space: UInt64, _ state: (evidence: String, hasCopy: Bool)) async throws {
        let (evidence, hasCopy) = state
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: space), notes = world.add("Notes", on: space)
        let slides = world.add("Slides", on: 3 - space)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = try #require(world.saved(with: "Mail")), other = try #require(world.saved(with: "Slides"))
        if hasCopy { addHiddenCopy(of: "Mail", to: world) }
        _ = try lose(mail, in: world, to: evidence)
        // Both desktops have something new to save.
        for id in [notes, slides] { world.edit(id) { $0.frame.origin.x += 70 } }
        let problem = await world.save()
        #expect(problem?.contains("couldn’t read all windows of Mail.") == true, "\(problem ?? "saved"), \(world.model.statusMessage ?? "-")")
        #expect(world.saved(with: "Mail") == earlier, "The earlier save of the desktop has a window that this one did not read")
        #expect(world.saved(with: "Slides").map { $0 != other } == true)
        #expect(world.current == 1 && world.prompts.isEmpty)
    }

    /// A missing desktop number cannot keep an app that the user has since excluded.
    @Test(arguments: [ApplicationRule.excludeFromBento, .ignoreEverywhere], [false, true])
    func saveDropsAnExcludedAppEvenIfItsDesktopIsUnknown(_ rule: ApplicationRule, hasCopy: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1), notes = world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = try #require(world.saved(with: "Mail"))
        try #require(earlier.slots.count == 2)
        if hasCopy { addHiddenCopy(of: "Mail", to: world) }
        world.unplace(mail)
        world.model.configuration.applicationRules.set(rule, for: "com.example.Mail")
        world.edit(notes) { $0.frame.origin.x += 70 }
        #expect(await world.save() == nil)
        #expect(world.saved(with: "Notes")?.slots.count == 1 && world.saved(with: "Mail") == nil)
        #expect(world.visits.isEmpty && world.prompts.isEmpty)
    }

    /// The visible Mail process answers again while Save waits for it.
    @Test func aVisibleAppThatAnswersInTimeIsSavedBesideAHiddenCopy() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = try #require(world.saved(with: "Mail"))
        addHiddenCopy(of: "Mail", to: world)
        world.edit(mail) { $0.frame.origin.x += 70 }
        let window = try lose(mail, in: world)
        var pauses = 0
        world.onPause = { [unowned world] in
            pauses += 1
            guard pauses == 3 else { return }
            world.system.windows.append(window)
            world.system.unreadVisibleApplicationBundles = []
        }
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        let saved = try #require(world.saved(with: "Mail"))
        #expect(pauses >= 3 && saved != earlier && saved.slots.count == 2)
    }

    /// Nothing was saved before, so nothing can be lost. The result still names the app that did not answer.
    @Test func aFirstSaveNamesAVisibleAppThatDoesNotAnswerBesideAHiddenCopy() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 1)
        await world.tour()
        addHiddenCopy(of: "Mail", to: world)
        _ = try lose(mail, in: world)
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.saved(with: "Notes")?.slots.count == 1 && world.saved(with: "Mail") == nil)
        #expect(world.model.statusMessage?.hasSuffix("Mail didn’t answer, so its windows can be missing from the setup.") == true,
                "\(world.model.statusMessage ?? "-")")
    }

    /// Every process of Mail is hidden. Another app, or one without a name, does not answer. Mail leaves the setup
    /// as if every app had answered.
    @Test(arguments: ["com.example.Radio", ""], [false, true])
    func anotherAppThatDoesNotAnswerKeepsNoWindowsOfAHiddenApp(_ unread: String, hasCopy: Bool) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        world.add("Notes", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        try #require(world.saved(with: "Mail")?.slots.count == 2)
        world.edit(mail) { $0.isHidden = true }
        world.system.desktopObservation?.windowMembership[mail] = nil
        if hasCopy { addHiddenCopy(of: "Mail", to: world) }
        world.system.unreadVisibleApplicationBundles = [unread]
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.saved(with: "Notes")?.slots.count == 1 && world.saved(with: "Mail") == nil)
        #expect(world.model.statusMessage?.contains("didn’t answer") == true, "\(world.model.statusMessage ?? "-")")
        #expect(world.model.statusMessage?.contains("Mail") == false, "\(world.model.statusMessage ?? "-")")
    }

    /// A visible copy of Mail answers and keeps its place. The copy that the user hid leaves the setup.
    @Test func aCopyThatHidesLeavesTheSetupBesideAVisibleOne() async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1)
        let second = world.add("Mail", on: 1)
        await world.tour()
        try #require(await world.save() == nil)
        try #require(world.saved(with: "Mail")?.slots.count == 2)
        world.edit(second) { $0.isHidden = true }
        world.system.desktopObservation?.windowMembership[second] = nil
        #expect(await world.save() == nil, "\(world.runtime.setup.problem ?? "")")
        #expect(world.saved(with: "Mail")?.slots.count == 1 && world.visits.isEmpty)
        #expect(world.model.statusMessage?.contains("didn’t answer") == false, "\(world.model.statusMessage ?? "-")")
    }

    /// The starting desktop was already read. A final arrival can invalidate its draft too.
    @Test(arguments: ["moves here", "opens here", "on every desktop", "unknown", "unchanged"])
    func aLastArrivalProtectsTheDestinationSave(_ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        let mail = world.add("Mail", on: 1)
        let notes = world.add("Notes", on: 2)
        world.add("Slides", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let previous = try #require(world.saved(with: "Mail"))
        world.edit(mail) { $0.frame.origin.x += 90 }
        world.edit(notes) { $0.frame.origin.x += 70 }
        world.onPause = { [unowned world] in
            if world.current == 1 { world.edit(notes) { $0.frame.origin.x += 12 } }
        }
        var visited = false
        world.onVisit = { [unowned world] space in
            if space == 2 { visited = true }
            guard visited, space == 1 else { return }
            (world.onVisit, world.onPause) = (nil, nil)
            if change == "moves here" {
                world.system.desktopObservation?.windowMembership[notes] = [.init(rawValue: 1)]
            } else if change != "unchanged" {
                let id = world.add("Maps", on: 1)
                if change == "on every desktop" {
                    world.system.desktopObservation?.windowMembership[id] = Set((1...4).map { .init(rawValue: $0) })
                }
                if change == "unknown" { world.unplace(id) }
                world.send(.created, id)
            }
        }
        let problem = await world.save()
        try #require(world.visits == [2, 1])
        let changed = change == "moves here" || change == "opens here"
        #expect((world.saved(with: "Mail") == previous) == changed, "\(problem ?? "-")")
        if changed {
            #expect(problem?.contains("The windows kept changing.") == true, "\(problem ?? "-")")
            #expect(problem?.contains("couldn’t tell the desktop") == false)
        }
    }

    /// Notes keeps desktop 2 changing until the third round, which goes there. The user acts right after that visit.
    /// What Save read there is then wrong, unless macOS only names no desktop for the window, or the user hides
    /// another copy of the app.
    @Test(arguments: ["minimizes", "moves", "hides", "hides without a desktop", "goes full screen", "is ignored",
                      "loses its desktop", "hides another copy"])
    func aWindowThatLeavesAfterTheLastLookKeepsTheEarlierSave(_ change: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.add("Mail", on: 1); world.add("Slides", on: 2)
        let notes = world.add("Notes", on: 2)
        await world.tour()
        try #require(await world.save() == nil)
        let earlier = try #require(world.saved(with: "Slides"))
        world.edit(notes) { $0.frame.origin.x += 80 }
        world.onPause = { [unowned world] in if world.current == 1 { world.edit(notes) { $0.frame.origin.x += 9 } } }
        var wasThere = false
        world.onVisit = { [unowned world] space in
            wasThere = wasThere || space == 2
            guard wasThere, space == 1 else { return }
            (world.onVisit, world.onPause) = (nil, nil)
            switch change {
            case "minimizes": world.minimize(notes)
            case "moves": world.system.desktopObservation?.windowMembership[notes] = [.init(rawValue: 3)]
            case "hides": world.edit(notes) { $0.isHidden = true }
            case "hides without a desktop":
                world.edit(notes) { $0.isHidden = true }
                world.system.desktopObservation?.windowMembership[notes] = []
            case "goes full screen": world.edit(notes) { $0.isFullScreen = true }
            case "is ignored": world.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Notes")
            case "hides another copy": world.edit(world.add("Notes", on: 1)) { $0.isHidden = true }
            default: world.system.desktopObservation?.windowMembership[notes] = []
            }
        }
        let problem = await world.save()
        #expect(world.visits == [2, 1])
        if change == "loses its desktop" || change == "hides another copy" {
            #expect(problem == nil && world.saved(with: "Slides") != earlier && world.saved(with: "Notes")?.slots.count == 2)
        } else {
            #expect(problem?.contains("The windows kept changing.") == true, "\(problem ?? "saved")")
            #expect(world.saved(with: "Slides") == earlier)
        }
    }
}
