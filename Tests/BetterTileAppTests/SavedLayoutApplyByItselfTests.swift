// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Apply does the work itself. One window, or a state that passes, never stops a whole layout.
@MainActor @Suite(.appTestApplication)
struct SavedLayoutApplyByItselfTests {
    /// Apps with one window each, on a 1000 × 800 display, and the model that applies to them.
    @MainActor private final class Desk {
        let h = ApplyHarness(system: FakeAppWindowSystem(manualClock: ManualClock()))
        let model: BetterTileModel
        let applier: SavedLayoutApplier
        var results: [SavedLayoutFeedback] = []
        private(set) var apps: [String] = []

        init(_ names: [String]) throws {
            h.system.drivesPolicyDeadlines = true
            model = h.model()
            applier = try #require(model.savedLayoutApplier)
            applier.observesKeyboard = false
            applier.application = { .init(bundleIdentifier: $0, name: String($0.split(separator: ".").last!),
                                          url: URL(fileURLWithPath: "/fixture/\($0).app")) }
            for (index, name) in names.enumerated() {
                h.addWindow("com.example." + name, id: name, pid: Int32(50 + index))
                h.system.windows[index].frame.origin.x += Double(index * 30)
                apps.append(name)
            }
            let show = applier.feedback
            applier.feedback = { [unowned self] in results.append($0); show($0) }
        }
        func close() { model.shutdown(); h.close() }

        /// Every app in its own column.
        func columns(_ mode: LayoutMode) -> SavedLayoutDocument {
            let share = 1 / Double(apps.count)
            let slots = apps.map { SavedLayoutSlot(id: $0, bundleID: "com.example." + $0) }
            guard mode != .manual else {
                return .init(name: "Columns", mode: .manual, slots: slots, windows: apps.enumerated().map {
                    .init(slot: $0.element, rect: .init(x: Double($0.offset) * share, y: 0, width: share, height: 1))
                })
            }
            let panes = apps.map { mode == .tabbed ? SavedLayoutNode.group("pane-" + $0) : .slot($0) }
            return .init(name: "Columns", mode: mode,
                layout: panes.count == 1 ? panes[0] : .split(axis: .vertical, ratios: panes.map { _ in share }, children: panes),
                slots: slots, groups: mode == .tabbed ? apps.map { .init(id: "pane-" + $0, slots: [$0], selected: $0) } : [])
        }
        func apply(_ document: SavedLayoutDocument) async throws -> SavedLayoutApplyResult {
            let display = h.system.mainDisplay.id
            let result = await h.system.drive { [applier] in await applier.apply(document, displayID: display) }
            return try #require(result)
        }
        func frame(_ app: String) -> BTRect { h.system.windows.first { $0.id.rawValue == app }!.frame }
        func limit(_ app: String, _ size: BTSize) {
            let index = h.system.windows.firstIndex { $0.id.rawValue == app }!
            h.system.windows[index].constraints.minimumSize = size
            h.system.windows[index].frame.size = size
        }
        var session: LayoutSession? { model.desktopBarSessions(on: h.system.mainDisplay.id).first { $0.nativeSpaceID == h.space(1) } }
        var pill: String { [results.last?.title, results.last?.detail].compactMap { $0 }.joined(separator: " ") }
    }

    /// The layout is placed with a note, and nothing asks the user to do something.
    private func expectDone(_ desk: Desk, _ result: SavedLayoutApplyResult, placed: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(result.placed == placed, "\(result.issues.map(\.message))", sourceLocation: sourceLocation)
        #expect(desk.results.last?.kind == .success, "\(desk.pill)", sourceLocation: sourceLocation)
        #expect(desk.results.last?.offersUndo == true, sourceLocation: sourceLocation)
        #expect(desk.session?.automaticWritesSuspended == false, sourceLocation: sourceLocation)
        for text in ["Repair", "ry again", "Use Undo", "not applied"] {
            #expect(!desk.pill.contains(text), "\(desk.pill)", sourceLocation: sourceLocation)
        }
        let screen = desk.h.system.mainDisplay.visibleFrame
        for window in desk.h.system.windows {
            #expect(window.frame.minX >= screen.minX - 1 && window.frame.maxX <= screen.maxX + 1
                && window.frame.minY >= screen.minY - 1 && window.frame.maxY <= screen.maxY + 1,
                "\(window.id.rawValue) \(window.frame)", sourceLocation: sourceLocation)
        }
    }

    @Test(arguments: [LayoutMode.bento, .tabbed, .manual], [2, 3])
    func windowsThatAreTooLargeTogetherKeepAsManyPanesAsFit(_ mode: LayoutMode, _ count: Int) async throws {
        let desk = try Desk(["Discord", "Notes", "Music"].prefix(count) + []); defer { desk.close() }
        desk.limit("Discord", .init(width: 700, height: 400))
        desk.limit("Notes", .init(width: 600, height: 400))
        if count == 3 { desk.limit("Music", .init(width: 250, height: 400)) }
        let before = desk.h.system.windows.map(\.frame)
        let result = try await desk.apply(desk.columns(mode))
        expectDone(desk, result, placed: mode == .manual ? count : count - 1)
        #expect(desk.model.activeMode(for: desk.h.system.mainDisplay.id) == mode)
        if mode != .manual {
            #expect(desk.pill.contains("Discord is larger than its pane, so it floats."), "\(desk.pill)")
            #expect(desk.session?.windowIDs == Set(["Notes", "Music"].prefix(count - 1).map(WindowID.init(rawValue:))))
        }
        // One Undo step puts everything back.
        _ = await desk.h.system.drive { await desk.applier.undoLastApply() }
        #expect(desk.h.system.windows.map(\.frame) == before)
    }

    @Test(arguments: [LayoutMode.bento, .tabbed, .manual])
    func aWindowThatIsLargerThanTheDisplayDoesNotStopTheOthers(_ mode: LayoutMode) async throws {
        let desk = try Desk(["Discord", "Notes"]); defer { desk.close() }
        desk.limit("Discord", .init(width: 1200, height: 500))
        let result = try await desk.apply(desk.columns(mode))
        #expect(result.placed == (mode == .manual ? 2 : 1), "\(result.issues.map(\.message))")
        #expect(desk.results.last?.kind == .success && desk.pill.contains("Discord is larger than"), "\(desk.pill)")
        #expect(abs(desk.frame("Notes").minX - 500) < 2 || mode != .manual)
        #expect(desk.frame("Notes").maxX <= 1001 && desk.frame("Notes").size.height > 700)
    }

    /// System Settings has one width, some apps show their minimum only in use, and a terminal takes whole cells.
    @Test(arguments: [LayoutMode.bento, .tabbed], ["widest", "smallest", "refuses", "cells"])
    func anAppThatChoosesItsOwnSizeKeepsItsPane(_ mode: LayoutMode, _ limit: String) async throws {
        let desk = try Desk(["Special", "Notes"]); defer { desk.close() }
        let id = WindowID(rawValue: "Special")
        switch limit {
        case "widest": desk.h.system.frameReadbackTransform = {
            $0 == id ? .init(origin: $1.origin, size: .init(width: min($1.size.width, 340), height: $1.size.height)) : $1 }
        case "smallest": desk.h.system.enforcedMinimumWidths[id] = 640
        case "refuses":
            // Its size follows no minimum that a new plan could use.
            desk.h.system.frameReadbackTransform = {
                $0 == id ? .init(origin: $1.origin, size: .init(width: $1.size.width + 60, height: $1.size.height)) : $1 }
        default: desk.h.system.sizeGrids[id] = (.init(width: 9, height: 17), .init(width: 11, height: 13))
        }
        let result = try await desk.apply(desk.columns(mode))
        #expect(result.placed == 2 && desk.results.last?.kind == .success, "\(desk.pill)")
        #expect(desk.session?.windowIDs == [id, .init(rawValue: "Notes")])
        #expect(desk.frame("Special").minX < 2 && abs(desk.frame("Notes").maxX - 1000) < 2)
        if limit == "smallest" { #expect(desk.frame("Special").maxX <= desk.frame("Notes").minX + 1, "The panes make room") }
    }

    /// Both apps show only during the write that they need more room than there is.
    @Test(arguments: [LayoutMode.bento, .tabbed])
    func twoUnreportedMinimumsThatDoNotFitTogetherFloatOneWindow(_ mode: LayoutMode) async throws {
        let desk = try Desk(["Discord", "Notes"]); defer { desk.close() }
        desk.h.system.enforcedMinimumWidths = [.init(rawValue: "Discord"): 700, .init(rawValue: "Notes"): 600]
        let result = try await desk.apply(desk.columns(mode))
        expectDone(desk, result, placed: 1)
        #expect(desk.pill.contains("Discord is larger than its pane, so it floats."), "\(desk.pill)")
    }

    /// An app that keeps its window where it is does not undo the others.
    @Test(arguments: [LayoutMode.bento, .tabbed, .manual], [true, false])
    func aWindowThatDoesNotMoveIsLeftOut(_ mode: LayoutMode, _ reportsFailure: Bool) async throws {
        let desk = try Desk(["Stuck", "Notes"]); defer { desk.close() }
        let id = WindowID(rawValue: "Stuck"), before = desk.frame("Stuck")
        if reportsFailure { desk.h.system.failedFrameWriteNumbers[id] = Set(1...50) } else { desk.h.system.ignoredFrameWriteWindowIDs = [id] }
        let result = try await desk.apply(desk.columns(mode))
        expectDone(desk, result, placed: 1)
        #expect(desk.frame("Stuck") == before && abs(desk.frame("Notes").maxX - 1000) < 2)
        #expect(desk.pill.contains("Stuck did not move, so it stays where it is."), "\(desk.pill)")
    }

    @Test(arguments: [LayoutMode.bento, .tabbed, .manual])
    func aWindowThatMovesOnceDuringApplyIsPlacedOnTheNextTry(_ mode: LayoutMode) async throws {
        let desk = try Desk(["Mail", "Notes"]); defer { desk.close() }
        let commit = desk.applier.commit
        var moved = false
        desk.applier.commit = { plan, desktop, snapshot, valid in
            if !moved { moved = true; desk.h.system.windows[0].frame.origin.x += 40 }
            return await commit(plan, desktop, snapshot, valid)
        }
        expectDone(desk, try await desk.apply(desk.columns(mode)), placed: 2)
    }

    @Test func aFailedWriteIsTriedAgain() async throws {
        let desk = try Desk(["Mail", "Notes"]); defer { desk.close() }
        desk.h.system.failedFrameWriteNumbers[.init(rawValue: "Mail")] = [1]
        expectDone(desk, try await desk.apply(desk.columns(.bento)), placed: 2)
    }

    /// The user takes a window, or presses a shortcut, while Apply runs. That wins, and Apply does not try again.
    @Test(arguments: [false, true]) func aNewerUserActionStopsTheTries(shortcut: Bool) async throws {
        let desk = try Desk(["Mail", "Notes"]); defer { desk.close() }
        let commit = desk.applier.commit
        var tries = 0
        desk.applier.commit = { plan, desktop, snapshot, valid in
            tries += 1
            if shortcut { desk.model.perform(.leftHalf) } else {
                desk.model.primaryButtonIsPressed = { true }
                desk.h.system.windows[0].frame.origin.x += 40
            }
            return await commit(plan, desktop, snapshot, valid)
        }
        let result = try await desk.apply(desk.columns(.manual))
        #expect(tries == 1 && result.placed == 0 && desk.results.last?.kind != .success, "\(desk.pill)")
    }

    /// The first Notes write fails. The next plan must not absorb a newer move into its baseline.
    @Test(arguments: [LayoutMode.bento, .manual, .tabbed], ["retry", "settling", "held", "other display"])
    func aNewActionWhileApplyWaitsForAnotherTry(_ mode: LayoutMode, _ when: String) async throws {
        let desk = try Desk(["Mail", "Notes"])
        defer { desk.close() }
        desk.h.system.focusedID = .init(rawValue: "Mail")
        desk.h.system.failedFrameWriteNumbers[.init(rawValue: "Notes")] = [1]
        var settling = false
        let destination = desk.applier.destinationSnapshot
        desk.applier.destinationSnapshot = {
            var state = try destination()
            if settling { state.isStable = false }
            return state
        }
        var moved: BTRect?
        let pause = desk.applier.pause
        desk.applier.pause = { [unowned desk] duration in
            try await pause(duration)
            guard moved == nil, duration == .milliseconds(150) || settling else { return }
            if when == "settling" && !settling { settling = true; return }
            settling = false
            switch when {
            case "other display": desk.applier.userActed(on: .init(rawValue: "other"))
            case "held":
                desk.model.primaryButtonIsPressed = { true }
                desk.h.system.windows[0].frame.origin.x = 510
            default: desk.model.perform(.rightHalf)
            }
            moved = desk.frame("Mail")
        }
        let result = try await desk.apply(desk.columns(mode))
        let afterAction = try #require(moved)
        if when == "other display" {
            #expect(result.placed == 2 && desk.frame("Mail").minX < 2)
        } else {
            #expect(afterAction.minX >= 490 && desk.frame("Mail") == afterAction)
            #expect(result.placed == 0 && desk.results.last?.kind != .success)
        }
    }

    @Test(arguments: ["app groups", "desktop", "stability", "chosen window"])
    func aShortcutWhileApplyPreparesItsFirstPlan(_ step: String) async throws {
        let desk = try Desk(["Mail", "Notes"])
        defer { desk.close() }
        let mail = WindowID(rawValue: "Mail")
        desk.h.system.focusedID = mail
        var moved: BTRect?
        let snap = { @MainActor [unowned desk] in
            desk.model.perform(.rightHalf)
            moved = desk.frame("Mail")
        }
        if step == "app groups" { desk.applier.prepareAppGroups = { await Task.yield(); snap() } }
        let snapshot = desk.applier.snapshot, destination = desk.applier.destinationSnapshot
        desk.applier.snapshot = {
            var state = try snapshot()
            if moved == nil, step == "desktop" { state.observation.currentSpaceByDisplay = [:] }
            if moved == nil, step == "chosen window" { state.windows.removeAll { $0.id == mail } }
            return state
        }
        desk.applier.destinationSnapshot = {
            var state = try destination()
            if moved == nil, step == "stability" { state.isStable = false }
            return state
        }
        let pause = desk.applier.pause
        desk.applier.pause = { duration in
            try await pause(duration)
            if moved == nil { snap() }
        }
        let document = desk.columns(.bento)
        let result = await desk.h.system.drive {
            await desk.applier.apply(document, displayID: desk.h.system.mainDisplay.id, choices: ["Mail": mail])
        }
        let afterAction = try #require(moved)
        #expect(afterAction.minX >= 490 && desk.frame("Mail") == afterAction)
        #expect(result?.placed == 0 && desk.results.last?.kind != .success)
        #expect(desk.h.system.frameWriteCounts[.init(rawValue: "Notes"), default: 0] == 0)
    }

    @Test func aDesktopThatIsStillSettlingIsAppliedWhenItIsReady() async throws {
        let desk = try Desk(["Mail", "Notes"]); defer { desk.close() }
        desk.model.beginActiveSpaceStabilization()
        try #require(desk.model.isStabilizingSpace)
        expectDone(desk, try await desk.apply(desk.columns(.bento)), placed: 2)
    }

    /// An earlier rollback paused this desktop. Apply replaces its layout anyway, and ends the pause.
    @Test(arguments: [false, true]) func aPausedDesktopIsAppliedAndGoesOn(alreadyArranged: Bool) async throws {
        let desk = try Desk(["Mail", "Notes"]); defer { desk.close() }
        let document = desk.columns(.bento), id = WindowID(rawValue: "Mail")
        _ = try await desk.apply(document)
        let arranged = desk.h.system.windows.map(\.frame)
        // The user stops the next Apply, and Mail does not take its old frame back.
        desk.h.system.windows[0].frame.origin.x += 80
        desk.h.system.onFrameWrite = { [unowned desk] _, _ in
            desk.h.system.onFrameWrite = nil
            Task { @MainActor in
                desk.applier.cancel()
                desk.h.system.failedFrameWriteNumbers[id] = [desk.h.system.frameWriteCounts[id, default: 0] + 1]
            }
        }
        _ = try await desk.apply(document)
        try #require(desk.session?.automaticWritesSuspended == true)
        desk.h.system.failedFrameWriteNumbers = [:]
        for index in arranged.indices { desk.h.system.windows[index].frame = arranged[index] }
        if !alreadyArranged { desk.h.system.windows[0].frame.origin.x += 80 }
        #expect(try desk.applier.preview(document).problem == nil)
        #expect(try await desk.apply(document).placed == 2)
        #expect(desk.results.last?.kind == .success && desk.session?.automaticWritesSuspended == false, "\(desk.pill)")
    }

    @Test func aWindowOutsideTheDisplayDoesNotStopSaveCurrentLayout() async throws {
        let desk = try Desk(["Mail", "Notes", "Music"]); defer { desk.close() }
        desk.h.system.windows[1].frame.origin = .init(x: 5000, y: 100)
        desk.h.system.windows[2].frame.origin = .init(x: 900, y: 700)
        desk.h.system.windows.append(.init(id: .init(rawValue: "unknown"), processIdentifier: 77, bundleIdentifier: nil,
            frame: .init(x: 10, y: 10, width: 200, height: 200), displayID: desk.h.system.mainDisplay.id))
        desk.h.system.desktopObservation?.windowMembership[.init(rawValue: "unknown")] = [desk.h.space(1)]
        let editor = SavedLayoutEditor(files: .init(directory: desk.h.directory))
        let message = SavedLayoutQuickCapture.save(applier: desk.applier, editor: editor, displayID: desk.h.system.mainDisplay.id)
        let saved = try #require(editor.document, "\(message)")
        #expect(saved.slots.flatMap(\.prefer) == [.app("com.example.Mail"), .app("com.example.Music")])
        #expect(message.hasPrefix("Saved “") && message.contains("Notes is outside this display, so it was left out."), "\(message)")
        #expect(message.contains("was not ready, so it was left out."), "\(message)")
    }
}
