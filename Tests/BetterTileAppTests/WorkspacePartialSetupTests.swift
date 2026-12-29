// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Save Setup and Restore Setup do what is possible, and say what is not.
@MainActor @Suite(.appTestApplication) struct WorkspacePartialSetupTests {
    /// Desktop 2 needs a visit. Notes closes on the way back.
    @Test func aWindowThatClosesAfterAVisitIsNotSaved() async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        w.add("Mail", on: 1)
        await w.tour()
        let notes = w.add("Notes", on: 2)
        let ghost = WindowID(rawValue: "999:88")
        w.system.desktopObservation?.windowMembership[ghost] = [.init(rawValue: 2)]
        var changed = false
        w.onVisit = { [unowned w] space in
            if space == 2 { w.system.desktopObservation?.windowMembership[ghost] = nil }
            if space == 1 { changed = true; w.remove(notes) }
        }
        let result = await w.save()
        try #require(changed && w.visits.contains(2), "\(w.said) \(w.visits)")
        #expect(w.saved(with: "Notes") == nil, "\(w.visits) \(result ?? w.model.statusMessage ?? "-")")
    }

    /// Mail was closed, and Desktop 2 does not show.
    @Test func saveAsksBeforeItRemovesTheLastWindows() async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        let mail = w.add("Mail", on: 1)
        await w.tour()
        try #require(await w.save() == nil && w.saved(with: "Mail") != nil)
        w.remove(mail)
        w.system.desktopObservation?.windowMembership[WindowID(rawValue: "999:88")] = [.init(rawValue: 2)]
        w.closedDesktops = [2]
        let result = await w.save()
        try #require(result?.contains("Desktop 2") == true, "\(result ?? w.model.statusMessage ?? "-")")
        #expect(w.prompts.count == 1, "\(result ?? "-")")
    }

    /// The display with all saved windows is not connected.
    @Test func onlyEmptyDesktopsAreNoSuccess() async throws {
        let old = try DesktopWorld(mode: .manual, twoDisplays: true)
        old.add("Notes", on: 5)
        await old.tour()
        try #require(await old.save() == nil && old.saved(with: "Notes") != nil)
        let w = try DesktopWorld(mode: .manual, after: old)
        defer { w.close() }
        await w.tour()
        let result = await w.restore()
        #expect(w.model.lastActionFeedback?.kind != .success && result != nil, "\(w.model.statusMessage ?? "-")")
    }

    /// macOS never tells the desktop of one window.
    @Test(arguments: [LayoutMode.manual, .bento, .tabbed]) func aWindowWithoutADesktopStopsNoOther(_ mode: LayoutMode) async throws {
        let w = try DesktopWorld(mode: mode)
        defer { w.close() }
        let mail = w.add("Mail", on: 1)
        await w.tour()
        try #require(await w.save() == nil)
        let before = w.frame(mail)
        w.shuffle()
        let extra = w.add("Other", on: 1)
        w.system.desktopObservation?.windowMembership[extra] = []
        await w.settle()
        let result = await w.restore()
        #expect(try #require(w.frame(mail)).approximatelyEquals(#require(before), tolerance: 1), "\(result ?? w.model.statusMessage ?? "-")")
        #expect(w.model.statusMessage?.contains("macOS didn’t tell the desktop of a window of Other") == true, "\(w.model.statusMessage ?? "-")")
    }

    /// Nobody uses the Mac.
    @Test func aDesktopThatNeverSettlesIsNotTheUsersFault() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        await w.tour()
        try #require(await w.save() == nil)
        w.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        var i = 0
        w.onPause = { [unowned w] in
            if w.runtime.setup.progress == "Checking the saved setup…" {
                i += 1
                w.model.beginActiveSpaceStabilization()
            }
        }
        let result = await w.restore()
        try #require(i > 0 && w.clicks == 0, "i \(i), \(result ?? "-")")
        #expect(result?.contains("Mac stayed in use") != true, "i \(i), \(result ?? "-")")
    }

    /// A film stays on the second display. The first one is saved and restored, and the second one keeps its save.
    @Test(arguments: [LayoutMode.manual, .bento, .tabbed]) func aDisplayThatStaysInFullScreenDoesNotStopTheOther(_ mode: LayoutMode) async throws {
        let w = try DesktopWorld(mode: mode, twoDisplays: true)
        defer { w.close() }
        let mail = w.add("Mail", on: 1), notes = w.add("Notes", on: 1), film = w.add("Film", on: 5), music = w.add("Music", on: 6)
        await w.tour()
        try #require(await w.save() == nil)
        let before = w.frames, film1 = w.saved(with: "Film"), music1 = w.saved(with: "Music")
        w.shuffle()
        let other = w.display(of: 5).id, space = NativeSpaceID(rawValue: 7)
        w.system.desktopObservation?.desktopOrder[other]?.insert(space, at: 1)
        w.system.desktopObservation?.knownSpacesByDisplay[other]?.insert(space)
        w.system.desktopObservation?.fullscreenSpaceIDs.insert(space)
        w.system.desktopObservation?.windowMembership[film] = [space]
        w.edit(film) { $0.isFullScreen = true }
        await w.go(to: 7)
        await w.settle()
        w.staysFullScreen = true
        let musicFrame = w.frame(music)
        let restored = await w.restore()
        #expect(restored?.hasPrefix("4 desktops restored.") == true && restored?.contains("Display 2 isn’t restored. macOS stayed in the full-screen app.") == true, "\(restored ?? "-")")
        for window in [mail, notes] {
            #expect(try #require(w.frame(window)).approximatelyEquals(#require(before[window]), tolerance: 1))
        }
        #expect(w.frame(music) == musicFrame && w.shown(on: other) == 7 && w.current == 1)
        w.remove(notes)
        await w.settle()
        let saved = await w.save()
        #expect(saved?.contains("Display 2 isn’t saved. macOS stayed in the full-screen app.") == true, "\(saved ?? "-")")
        #expect(w.saved(with: "Notes") == nil && w.saved(with: "Mail") != nil)
        #expect(w.saved(with: "Film") == film1 && w.saved(with: "Music") == music1 && film1 != nil && music1 != nil)
        #expect(w.model.keptFocusModes.isEmpty && !w.runtime.setup.busy)
    }

    /// macOS shows Desktop 2 and then does not go back. What the first save read still counts.
    @Test func aFirstSaveKeepsWhatItReadWithoutAWayBack() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1); w.add("Notes", on: 2)
        await w.tour()
        let ghost = WindowID(rawValue: "999:88")
        w.system.desktopObservation?.windowMembership[ghost] = [.init(rawValue: 2)]
        w.onVisit = { [unowned w] in if $0 == 2 { w.system.desktopObservation?.windowMembership[ghost] = nil } }
        w.closedDesktops = [1]
        let result = await w.save()
        try #require(w.visits.contains(2))
        #expect(w.saved(with: "Notes") != nil && w.current == 2, "\(result ?? w.model.statusMessage ?? "-")")
    }

    /// The user exchanged two desktops, and one of them cannot be read. It keeps its windows under its new number.
    @Test func aDesktopThatWasMovedKeepsItsEarlierSave() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1); w.add("Notes", on: 2)
        await w.tour()
        try #require(await w.save() == nil)
        w.system.desktopObservation?.desktopOrder[w.screen.id]?.swapAt(1, 2)
        let ghost = WindowID(rawValue: "999:88")
        w.system.desktopObservation?.windowMembership[ghost] = [.init(rawValue: 2)]
        w.closedDesktops = [2]
        w.add("Music", on: 3)
        #expect(await w.save() == "Desktop 3 isn’t saved. macOS didn’t switch there.")
        #expect(w.saved(with: "Music") != nil && w.saved(with: "Notes") != nil, "\(w.model.statusMessage ?? "-")")
        // The user approved these windows before. The new number asks no question.
        w.system.desktopObservation?.windowMembership[ghost] = nil
        w.closedDesktops = []
        #expect(await w.restore() == nil && w.prompts.isEmpty, "\(w.runtime.setup.problem ?? "-")")
    }

    /// Desktop 2 needs a visit. The user hides Notes, or puts it in the Dock, after it.
    @Test(arguments: [true, false]) func aWindowThatGoesAwayAfterAVisitIsNotSaved(_ hides: Bool) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        await w.tour()
        let notes = w.add("Notes", on: 2), ghost = WindowID(rawValue: "999:88")
        w.system.desktopObservation?.windowMembership[ghost] = [.init(rawValue: 2)]
        var changed = false
        w.onVisit = { [unowned w] space in
            if space == 2 { w.system.desktopObservation?.windowMembership[ghost] = nil }
            guard space == 1, !changed else { return }
            changed = true
            if hides { w.edit(notes) { $0.isHidden = true } } else { w.minimize(notes) }
        }
        #expect(await w.save() == nil)
        try #require(changed && w.visits.contains(2))
        #expect(w.saved(with: "Notes") == nil, "\(w.visits) \(w.model.statusMessage ?? "-")")
    }

    @Test func aNoteNamesAnAppThatIsOnlyInTheDock() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1); w.add("Notes", on: 1); w.add("Music", on: 1)
        let second = w.add("Mail", on: 1)
        await w.tour()
        for id in w.system.windows.filter({ $0.bundleIdentifier == "com.example.Notes" }).map(\.id) + [second] { w.minimize(id) }
        #expect(await w.save() == nil)
        // Mail has another window in the setup.
        #expect(w.model.statusMessage?.hasSuffix(" windows. Notes is minimized, so it isn’t in the setup.") == true, "\(w.model.statusMessage ?? "-")")
        #expect(w.model.lastActionFeedback?.kind == .success)
    }

    /// An earlier BetterTile saved the setup, so Restore asks first. A password field that nobody uses has the keyboard.
    @Test func anIdlePasswordFieldDoesNotHoldBackTheQuestion() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        await w.tour()
        try #require(await w.save() == nil)
        w.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        w.passwords.desktops = [1]
        #expect(await w.restore() == nil, "\(w.runtime.setup.problem ?? "-")")
        #expect(w.prompts.count == 1)
    }

    /// The desktops never settle. One click at the end is not the reason, and neither is a key of BetterTile.
    @Test(arguments: [true, false]) func theReasonOfAWaitIsWhatHappenedMostOfTheTime(_ clicks: Bool) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        await w.tour()
        try #require(await w.save() == nil)
        w.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        var looks = 0
        w.onPause = { [unowned w] in
            guard w.runtime.setup.progress == "Checking the saved setup…" else { return }
            looks += 1
            w.model.beginActiveSpaceStabilization()
            if !clicks || looks == 90 { w.clicks = 1 }
        }
        let result = await w.restore()
        try #require(looks >= 90)
        #expect(result == (clicks ? "The desktops didn’t settle. Nothing was changed." : "The Mac stayed in use. Nothing was changed."))
    }

    /// macOS refuses the way to the desktop with Focus mode. The keys of that try are not the user's.
    @Test func aRefusedStepDoesNotCountAsTheUser() async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        w.add("Mail", on: 1)
        let notes = w.add("Notes", on: 2)
        w.add("Music", on: 2)
        await w.tour()
        try #require(await w.save() == nil)
        await w.go(to: 2); await w.startFocusMode(notes)
        await w.go(to: 1); await w.settle()
        try #require(w.model.focusModeDesktops.map(\.spaceID.rawValue) == [2])
        var looks = 0
        w.closedDesktops = [2]
        w.onPause = { [unowned w] in
            guard w.runtime.setup.progress == "Waiting for your windows to settle…" else { return }
            looks += 1
            if looks <= 88 { w.model.beginActiveSpaceStabilization() }
            if looks == 89 { await w.settle() }
        }
        let result = await w.restore()
        try #require(looks >= 90 && w.visitTries > 0 && w.clicks == 0)
        #expect(result?.contains("in use") != true, "\(result ?? "-")")
    }

    /// An app has an identifier that no layout file can hold. The other windows are saved, and the result names the app.
    @Test(arguments: ["OddViewer", "com.example.Image_Capture"]) func anUnusualIdentifierCostsNoOtherWindow(_ bundle: String) async throws {
        let w = try DesktopWorld(mode: .bento)
        defer { w.close() }
        w.add("Mail", on: 1)
        let odd = w.add("Odd", on: 1), canBeSaved = bundle.contains(".")
        w.edit(odd) { $0.bundleIdentifier = bundle }
        await w.tour()
        let saved = await w.save()
        #expect(saved == nil && w.saved(with: "Mail")?.slots.count == (canBeSaved ? 2 : 1), "\(w.said)")
        #expect(w.model.statusMessage?.contains("so it isn’t in the setup.") != canBeSaved, "\(w.model.statusMessage ?? "-")")
        w.model.saveCurrentLayout(on: w.screen.id)
        for _ in 0..<10 { await w.system.advance(by: .milliseconds(100)) }
        #expect(w.model.savedLayoutActions.entries.first?.document.slots.count == (canBeSaved ? 2 : 1), "\(w.model.statusMessage ?? "-")")
    }

    /// An earlier version saved two desktops one by one. The first save of this version cannot read Desktop 2, which stays in the setup.
    @Test func anEarlierDesktopStaysInTheSetup() async throws {
        let old = try DesktopWorld(mode: .manual)
        old.add("Mail", on: 1); old.add("Notes", on: 2)
        await old.tour()
        try #require(await old.save() == nil)
        let store = WorkspaceStore(url: old.root.appendingPathComponent("Workspaces.json"))
        #expect(store.save(store.load().filter { $0.checkpoint != nil }.map { var record = $0; record.setupMode = nil; return record }))
        old.defaults.removeObject(forKey: "BetterTileSavedSetupApprovals")
        let w = try DesktopWorld(mode: .manual, after: old)
        defer { w.close() }
        w.add("Music", on: 1)
        await w.tour()
        let ghost = WindowID(rawValue: "999:88")
        w.system.desktopObservation?.windowMembership[ghost] = [.init(rawValue: 2)]
        w.closedDesktops = [2]
        try #require(await w.save()?.contains("Desktop 2") == true && w.saved(with: "Music") != nil && w.saved(with: "Notes") != nil)
        w.system.desktopObservation?.windowMembership[ghost] = nil
        w.closedDesktops = []
        let result = await w.restore()
        #expect(result == nil && w.prompts.count == 1 && w.system.windows.contains { $0.bundleIdentifier == "com.example.Notes" }, "\(result ?? w.model.statusMessage ?? "-")")
    }

    /// Three windows of one app do not come along, with two tries each. The window of another app still gets its try.
    /// With `other`, the window comes only with the second kind of shortcut.
    @Test(arguments: [true, false], [true, false]) func anAppThatStaysDoesNotHoldBackOthers(_ restores: Bool, _ other: Bool) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        let stuck = restores ? (0..<3).map { _ in w.add("Notes", on: 2) } : [w.add("Notes", on: 2), w.add("Code", on: 3)]
        let text = w.add("Text", on: restores ? 3 : 4)
        await w.tour()
        if restores {
            try #require(await w.save() == nil)
            for id in stuck + [text] { w.system.desktopObservation?.windowMembership[id] = [.init(rawValue: 4)] }
            await w.tour()
        }
        w.stuck = Set(stuck)
        w.workingShortcuts = other
        if restores { _ = await w.restore() } else { _ = try await w.apply(DesktopWorld.columns("Notes", "Code", "Text")) }
        #expect(w.place(text) == (restores ? 3 : 1), "Text is on \(w.place(text) ?? 0) after \(w.carryTries)")
    }

    /// macOS lists a window without its desktop. The desktop where it was saved keeps its save, also when another one shows.
    @Test(arguments: [UInt64(1), 2], [LayoutMode.manual, .bento]) func aWindowWithoutADesktopKeepsItsSave(_ desktop: UInt64, _ mode: LayoutMode) async throws {
        let w = try DesktopWorld(mode: mode)
        defer { w.close() }
        w.add("Notes", on: desktop == 2 ? 1 : 2)
        let mail = w.add("Mail", on: desktop)
        await w.tour()
        try #require(await w.save() == nil && w.saved(with: "Mail") != nil)
        w.system.desktopObservation?.windowMembership[mail] = nil
        #expect(await w.save()?.contains("Mail") == true && w.saved(with: "Mail") != nil && w.saved(with: "Notes") != nil, "\(w.said)")
    }

    /// One of two saved windows is closed. Its app opens another one, and macOS does not tell the desktop of it. No round asks for a third. Apply can place it.
    @Test(arguments: [true, false]) func aNewWindowWithoutADesktopCounts(_ restores: Bool) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1, process: 101)
        let other = w.add("Mail", on: 1, process: 101)
        await w.tour()
        try #require(await w.save() == nil)
        w.remove(other)
        await w.settle()
        w.launcher.opens = { [unowned w] _ in
            let id = w.add("Mail", on: 1, process: 101)
            w.system.desktopObservation?.windowMembership[id] = nil
            w.send(.created, id)
        }
        if restores { #expect(await w.restore() == nil) }
        let result = restores ? w.model.statusMessage ?? "-" : try await w.apply(DesktopWorld.halves("Mail", "Mail")).presentation.pillDetail
        #expect(w.newWindows.count == 1 && result.contains(restores ? "macOS didn’t tell the desktop of a window of Mail" : "2 arranged"), "\(w.newWindows) “\(result)”")
    }

    /// The user types a name for Desktop 2 and removes that desktop. The page says that the name is lost, and Save goes on.
    @Test(arguments: [true, false]) func aNameForARemovedDesktopStopsNoSave(_ pageIsOpen: Bool) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1)
        await w.tour()
        let editor = WorkspaceSettingsEditor(), gone = NativeSpaceID(rawValue: 2)
        editor.replace(with: w.runtime.continuitySettings(on: w.screen.id, selecting: gone))
        editor.draft?.name = "Writing"
        w.system.desktopObservation?.desktopOrder[w.screen.id]?.removeAll { $0 == gone }
        w.system.desktopObservation?.knownSpacesByDisplay[w.screen.id]?.remove(gone)
        await w.settle()
        if pageIsOpen {
            editor.refreshDraft { w.runtime.continuitySettings(on: w.screen.id) }
            #expect(editor.error?.contains("“Writing” wasn’t kept") == true && editor.draft?.hasChanges == false)
        }
        editor.saveSetup(revision: w.runtime.setup.revision) { w.runtime.beginSetup(.save($1), revision: $0, actions: { w.actions }, launcher: w.launcher) }
        for _ in 0..<200 where w.runtime.setup.busy { await w.system.advance(by: .milliseconds(100)) }
        #expect(w.saved(with: "Mail") != nil && editor.error == nil && w.runtime.setup.problem == nil, "\(w.said)")
        #expect(w.model.statusMessage?.contains("“Writing” wasn’t kept") == !pageIsOpen, "\(w.model.statusMessage ?? "-")")
    }

    /// The only window has an identifier that no layout file can hold. The result names its app.
    @Test func aLoneWindowThatNoLayoutCanHoldIsNamed() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        let odd = w.add("Odd", on: 1)
        w.edit(odd) { $0.bundleIdentifier = "OddViewer" }
        await w.tour()
        let applier = try #require(w.model.savedLayoutApplier), name = try #require(try applier.captureSetup(displayID: w.screen.id).unnamed.first)
        let result = SavedLayoutQuickCapture.save(applier: applier, editor: SavedLayoutEditor(files: w.model.savedLayoutActions.files), displayID: w.screen.id)
        #expect(result.contains("couldn’t identify \(name), so there is nothing to save"), "\(result)")
    }

    /// After a login, all saved apps are closed. macOS never tells the desktop of the first window, and no other window is open.
    @Test(arguments: [LayoutMode.manual, .bento], [true, false]) func aWindowWithoutADesktopStopsNoOtherApp(_ mode: LayoutMode, _ restores: Bool) async throws {
        let w = try DesktopWorld(mode: mode)
        defer { w.close() }
        let ids = [w.add("Mail", on: 1), w.add("Notes", on: 2), w.add("Chat", on: 3)]
        await w.tour()
        try #require(await w.save() == nil)
        for id in ids { w.remove(id) }
        await w.settle()
        w.launcher.quit = ["com.example.Mail", "com.example.Notes", "com.example.Chat"]
        w.launcher.opens = { [unowned w] app in
            let id = w.add(String(app.dropFirst(12)), on: w.current)
            if w.launcher.launches.count == 1 { w.unplace(id) }
            w.send(.created, id)
        }
        if restores { #expect(await w.restore() == nil) } else { _ = try await w.apply(DesktopWorld.columns("Mail", "Notes", "Chat")) }
        let placed = w.system.windows.filter { w.place($0.id) != nil }.count
        #expect(w.launcher.launches.count == 3 && placed == 2, "\(w.launcher.launches), \(placed) placed, \(w.model.statusMessage ?? "-")")
        #expect(!restores || w.model.lastActionFeedback?.kind == .warning && w.model.statusMessage?.contains("macOS didn’t tell the desktop of a window of") == true)
    }

    /// Three desktops need a window of Mail, and macOS does not tell the desktop of one. It counts where it shows, and only there.
    @Test(arguments: ["new", "open", "none"]) func aWindowWithoutADesktopCountsWhereItShows(_ which: String) async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Mail", on: 1, process: 404)
        let second = w.add("Mail", on: 2, process: 404), third = w.add("Mail", on: 3, process: 404)
        await w.tour()
        try #require(await w.save() == nil)
        switch which {
        case "new": w.remove(second); w.remove(third)
        case "open": w.unplace(second); w.remove(third)
        // macOS tells no desktop at all. The windows are somewhere, so no new one opens.
        default: for window in w.system.windows { w.unplace(window.id) }
        }
        await w.settle()
        w.launcher.opens = { [unowned w] _ in
            let id = w.add("Mail", on: w.current, process: 404)
            if which == "new", w.newWindows.count == 1 { w.unplace(id) }
            w.send(.created, id)
        }
        _ = await w.restore()
        #expect(w.newWindows.count == ["new": 2, "open": 1, "none": 0][which], "\(w.newWindows) \(w.model.statusMessage ?? "-")")
    }

    /// A desktop with saved windows was removed. Its windows did not come back, so the result is a warning.
    @Test func aRemovedDesktopIsAWarning() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Notes", on: 1)
        let mail = w.add("Mail", on: 4), gone = NativeSpaceID(rawValue: 4)
        await w.tour()
        let old = try #require(w.runtime.continuitySettings(on: w.screen.id, selecting: gone))
        try #require(w.runtime.saveContinuity(old, name: "Play", defaultFile: nil) == nil)
        try #require(await w.save() == nil)
        w.remove(mail)
        w.system.desktopObservation?.desktopOrder[w.screen.id]?.removeAll { $0 == gone }
        w.system.desktopObservation?.knownSpacesByDisplay[w.screen.id]?.remove(gone)
        await w.settle()
        #expect(await w.restore() == nil && w.model.lastActionFeedback?.kind == .warning, "\(w.model.statusMessage ?? "-")")
        // Its name is free. Save Current Setup takes it together with the edit.
        let editor = WorkspaceSettingsEditor()
        editor.replace(with: w.runtime.continuitySettings(on: w.screen.id, selecting: .init(rawValue: 2)))
        editor.draft?.name = "play"
        w.add("Calendar", on: 1)
        await w.settle()
        editor.saveSetup(revision: w.runtime.setup.revision) { w.runtime.beginSetup(.save($1), revision: $0, actions: { w.actions }, launcher: w.launcher) }
        await w.finishCommand()
        #expect(w.saved(with: "Calendar") != nil && w.runtime.bindings.entry(for: .init(displayID: w.screen.id, spaceID: .init(rawValue: 2)))?.customName == "play",
                "\(editor.error ?? "-") \(w.model.statusMessage ?? "-")")
    }

    /// Desktop 3 is gone since the save, and a new one came. It has a number that belonged to another desktop, and still takes a name or a mode.
    @Test func aNewDesktopTakesAChoice() async throws {
        let w = try DesktopWorld(mode: .manual)
        defer { w.close() }
        w.add("Notes", on: 1); w.add("Mail", on: 4)
        await w.tour()
        try #require(await w.save() == nil)
        let gone = NativeSpaceID(rawValue: 3), new = NativeSpaceID(rawValue: 9), last = w.system.desktopObservation?.desktopOrder[w.screen.id]?.last
        w.system.desktopObservation?.desktopOrder[w.screen.id]?.removeAll { $0 == gone }
        w.system.desktopObservation?.knownSpacesByDisplay[w.screen.id]?.remove(gone)
        w.system.desktopObservation?.desktopOrder[w.screen.id]?.append(new)
        w.system.desktopObservation?.knownSpacesByDisplay[w.screen.id]?.insert(new)
        await w.settle()
        let editor = WorkspaceSettingsEditor()
        editor.replace(with: w.runtime.continuitySettings(on: w.screen.id, selecting: new))
        editor.draft?.name = "Music"
        editor.save(in: w.runtime)
        #expect(editor.error == nil && w.runtime.bindings.entry(for: .init(displayID: w.screen.id, spaceID: new))?.customName == "Music", "\(editor.error ?? "-")")
        // The desktop that had this number keeps its place until the next save, and Restore still works.
        #expect(await w.restore() == nil && w.runtime.setup.problem == nil && last != new)
        #expect(await w.save() == nil && w.runtime.setup.problem == nil)
        #expect(w.runtime.bindings.entry(for: .init(displayID: w.screen.id, spaceID: new))?.customName == "Music")
    }
}
