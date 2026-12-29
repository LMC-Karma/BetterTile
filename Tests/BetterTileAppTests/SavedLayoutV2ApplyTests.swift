import BetterTileCore
@testable import BetterTileMacOS
@testable import BetterTileApp
import Foundation
import Testing

@Suite(.appTestApplication) @MainActor struct SavedLayoutV2ApplyTests {

    @Test(arguments: ["undo", "other-layout", "desktop", "other-file"])
    func settledRepeatKeepsEarlierUndoReachableUntilItsOwnerChanges(ending: String) async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow()
        let before = h.system.windows.map(\.frame)
        let model = h.model(); defer { model.shutdown() }
        let applier = try #require(model.savedLayoutApplier)
        applier.observesKeyboard = false
        let editor = SavedLayoutEditor(files: .init(directory: h.directory.appending(path: "Saved Layouts")))
        editor.newLayout(); #expect(editor.edit { $0 = h.document() }); #expect(editor.save())
        let document = try #require(editor.document)
        let context = SavedLayoutPositionContext(file: try #require(editor.url).lastPathComponent, store: .init(files: editor.files))
        let session = SavedLayoutApplySession(applier: applier)
        let page = SavedLayoutSettings(editor: editor, model: model, suppliedSession: session,
            targetOverride: .init(displayID: h.system.mainDisplay.id, spaceID: h.space(1)))
        _ = await applier.apply(document, displayID: h.system.mainDisplay.id, positions: context)
        let first = try #require(applier.lastRun)
        #expect(applier.canUndo(first))
        _ = await applier.apply(document, displayID: h.system.mainDisplay.id, positions: context)
        let repeated = try #require(applier.lastRun)
        #expect(repeated.presentation.title == document.name + " · already arranged")
        #expect(!repeated.offersUndo)
        #expect(applier.canUndo(repeated)) // This is the panel button's condition.
        #expect(session.adoptRun(document: document))
        #expect(page.showsUndoApply(document))
        #expect(page.pageStatus(document, states: [:]) == document.name + " · already arranged")
        #expect(session.canUndo)
        switch ending {
        case "undo":
            // The panel dispatches Undo with the result display, not the newest global checkpoint.
            await applier.undoLastApply(displayID: repeated.displayID)
            #expect(h.system.windows.map(\.frame) == before)
        case "other-layout":
            var other = document; other.name = "Other"; other.paneGap = 10
            _ = await applier.apply(other, displayID: repeated.displayID)
        case "other-file":
            let other = SavedLayoutPositionContext(file: "another.json", store: context.store)
            _ = await applier.apply(document, displayID: repeated.displayID, positions: other)
        default:
            h.arrive(2)
            model.beginActiveSpaceStabilization()
        }
        #expect(!applier.canUndo(repeated))
        #expect(!page.showsUndoApply(document))
        #expect(!session.canUndo || ending == "other-layout")
    }

    private func ordered(_ h: ApplyHarness) {
        h.system.stack = h.system.windows.reversed().map { .init(windowID: $0.id, frame: $0.frame) }
    }

    /// The harness commits planned frames through WindowCoordinator and writes the target session.
    /// A settled repeat must not enter that commit seam, write frames, raise, or replace Undo.
    private func repeatAndUndo(_ h: ApplyHarness, _ document: SavedLayoutDocument,
                               before: [BTRect], previous: SavedLayoutSession = .manual,
                               choices: [String: WindowID] = [:], automatic: Bool = false) async throws {
        let writes = h.system.frameWriteCounts
        let raises = h.system.raiseRequests.count
        let commits = h.commits.count
        let session = h.sessions[h.system.mainDisplay.id]
        var feedback: [SavedLayoutFeedback] = []
        h.applier.feedback = { feedback.append($0) }
        _ = await h.applier.apply(document, choices: choices, automatic: automatic)
        #expect(h.applier.lastPlan?.isEmpty == true)
        #expect(h.system.frameWriteCounts == writes)
        #expect(h.system.raiseRequests.count == raises)
        #expect(h.commits.count == commits)
        #expect(h.sessions[h.system.mainDisplay.id] == session)
        #expect(h.applier.lastRun?.presentation.pillDetail == "Already arranged.")
        #expect(h.applier.lastRun?.offersUndo == false)
        #expect(h.applier.hasUndo)
        if automatic { #expect(feedback.isEmpty) }
        else {
            #expect(feedback.last?.title == document.name + " · already arranged")
            #expect(feedback.last?.offersUndo == false && feedback.last?.detail == nil)
        }
        await h.applier.undoLastApply()
        #expect(h.system.windows.map(\.frame) == before)
        #expect(h.sessions[h.system.mainDisplay.id] == previous)
        #expect(h.system.newWindowRequests.isEmpty && h.system.applicationActivations.isEmpty)
    }

    @Test(arguments: [false, true]) func extrasAndUndo(tabbed: Bool) async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow("com.example.Editor", id: "chosen")
        h.addWindow("com.example.Music", id: "extra", pid: 43)
        ordered(h)
        let before = h.system.windows.map(\.frame)
        let previous: SavedLayoutSession
        if tabbed {
            previous = .tabbed(try #require(TabbedLayoutState(adopting: .init(root: .leaf(h.system.windows[0].id)))))
            h.sessions[h.system.mainDisplay.id] = previous
        } else { previous = .manual }
        let document = h.document(mode: tabbed ? .tabbed : .bento)
        _ = await h.applier.apply(document)
        if tabbed {
            guard case let .tabbed(state) = h.sessions[h.system.mainDisplay.id] else { Issue.record("No Tabbed target"); return }
            #expect(state.selectedWindowIDs == [h.system.windows[1].id])
            #expect(h.applier.lastPlan?.extras[h.system.windows[1].id] == .tab(groupID: "group", reason: .nearestPane))
        } else {
            #expect(h.applier.lastPlan?.extras[h.system.windows[1].id] == .floating)
            #expect(h.system.windows[1].frame == before[1])
            #expect(h.applier.lastRun?.presentation.title == "Test · 1 arranged · com.example.Music not in layout")
            #expect(h.applier.lastRun?.planPresentation?.lines.last == "com.example.Music — floating, no pane left")
        }
        try await repeatAndUndo(h, document, before: before, previous: previous)
    }

}

extension SavedLayoutV2ApplyTests {
    @Test(arguments: [false, true]) func modelLoadsGroupsBeforeImmediateApplyAndUsesNonzeroOrigin(nilStack: Bool) async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow("com.example.Other", id: "a-other")
        h.addWindow("com.example.Pages", id: "z-pages", pid: 43)
        let area = BTRect(x: -1200, y: 40, width: 1200, height: 900)
        h.system.availableDisplays = [.init(id: h.system.mainDisplay.id, frame: area, visibleFrame: area, isMain: true)]
        for index in h.system.windows.indices { h.system.windows[index].frame.origin.x -= 1000 }
        let before = h.system.windows.map(\.frame)
        let groups = AppGroupsStore(directory: h.directory, catalog: {
            await Task.yield()
            return [.init(bundleIdentifier: "com.example.Pages", name: "Pages", url: URL(fileURLWithPath: "/fixture/Pages.app"))]
        }, defaultBrowserURL: { nil })
        try FileManager.default.createDirectory(at: h.directory, withIntermediateDirectories: true)
        try AppGroupsDocument(groups: [.init(name: "Documents", apps: [.init(name: "Pages")])]).encode().write(to: groups.fileURL)
        let model = makeOffscreenModel(store: .init(fileURL: h.directory.appendingPathComponent("configuration.json")),
            system: h.system, startRuntime: false, appGroupsStore: groups)
        defer { model.shutdown() }
        model.primaryButtonIsPressed = { false }
        let applier = try #require(model.savedLayoutApplier)
        applier.observesKeyboard = false
        applier.application = { id in id == "com.example.Pages" ? .init(bundleIdentifier: id, name: "Pages", url: URL(fileURLWithPath: "/fixture/Pages.app")) : nil }
        ordered(h)
        if nilStack { h.system.stack = nil }
        let document = SavedLayoutDocument(name: "Immediate", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.6, 0.4], children: [.slot("group"), .slot("any")]),
            slots: [.init(id: "group", prefer: [.group("Documents")]), .init(id: "any")], paneGap: 10)
        #expect(try applier.preview(document).plan == nil) // no plan with unresolved startup inputs
        _ = await applier.apply(document)
        #expect(applier.lastPlan?.assignments["group"] == h.system.windows[1].id)
        // Independent work-area arithmetic: (1200 - 10) × 0.6 = 714, origin (-1200, 40).
        #expect(h.system.windows[1].frame == BTRect(x: -1200, y: 40, width: 714, height: 900))
        #expect(h.system.windows[0].frame == BTRect(x: -476, y: 40, width: 476, height: 900))
        #expect(try applier.preview(document).rows.first?.appName == "Pages")
        let writes = h.system.frameWriteCounts, raises = h.system.raiseRequests.count
        let session = model.savedLayoutSessions()
        _ = await applier.apply(document)
        #expect(applier.lastPlan?.isEmpty == true && h.system.frameWriteCounts == writes)
        #expect(h.system.raiseRequests.count == raises && model.savedLayoutSessions() == session)
        #expect(applier.lastRun?.presentation.title == "Immediate · already arranged")
        #expect(applier.lastRun?.presentation.pillDetail == "Already arranged." && applier.lastRun?.offersUndo == false)
        await applier.undoLastApply()
        #expect(h.system.windows.map(\.frame) == before)
        #expect(model.activeMode(for: h.system.mainDisplay.id) == .manual)
        #expect(h.system.newWindowRequests.isEmpty)
    }

    @Test(arguments: [false, true]) func foreignGroupPreferenceAndAutomaticScope(automatic: Bool) async throws {
        let h = ApplyHarness(); defer { h.close() }
        let other = DisplaySnapshot(id: .init(rawValue: "other"), frame: .init(x: 1000, y: 0, width: 1000, height: 800),
            visibleFrame: .init(x: 1000, y: 0, width: 1000, height: 800), isMain: false)
        h.system.availableDisplays.append(other)
        h.usesAllDisplays = true
        h.addWindow("com.example.Pages", id: "preferred")
        h.addWindow("com.example.Unlisted", id: "unlisted", pid: 43)
        h.system.desktopObservation?.currentSpaceByDisplay[other.id] = h.space(2)
        for index in h.system.windows.indices {
            h.system.windows[index].displayID = other.id
            h.system.windows[index].frame.origin.x += 1000
            h.system.desktopObservation?.windowMembership[h.system.windows[index].id] = [h.space(2)]
        }
        ordered(h)
        let before = h.system.windows.map(\.frame)
        let groups = AppGroupsStore(directory: h.directory, catalog: {
            [.init(bundleIdentifier: "COM.EXAMPLE.PAGES", name: "Pages", url: URL(fileURLWithPath: "/fixture/Pages.app"))]
        }, defaultBrowserURL: { nil })
        try FileManager.default.createDirectory(at: h.directory, withIntermediateDirectories: true)
        try AppGroupsDocument(groups: [.init(name: "Documents", apps: [.init(name: "Pages")])]).encode().write(to: groups.fileURL)
        await groups.load(); h.applier.appGroupsStore = groups
        h.applier.displayName = { id, _ in id == other.id ? "Studio Display" : "Main Display" }
        let document = SavedLayoutDocument(name: "Foreign", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("group"), .slot("any")]),
            slots: [.init(id: "group", prefer: [.group("Documents")]), .init(id: "any")])
        h.system.onFrameWrite = { id, frame in
            h.system.desktopObservation?.windowMembership[id] = [frame.midX >= 1000 ? h.space(2) : h.space(1)]
        }
        var feedback: [SavedLayoutFeedback] = []
        h.applier.feedback = { feedback.append($0) }
        // Automatic Apply must discard even caller-supplied foreign explicit choices.
        _ = await h.applier.apply(document, choices: automatic ? ["group": h.system.windows[0].id] : [:], automatic: automatic)
        #expect(h.applier.lastPlan?.assignments.count == (automatic ? 0 : 1))
        #expect(h.system.windows[1].frame == before[1] && h.system.windows[1].displayID == other.id)
        if !automatic {
            #expect(h.system.windows[0].frame == BTRect(x: 0, y: 0, width: 500, height: 800))
            #expect(h.applier.lastRun?.planPresentation?.lines.first?.contains("moved from Studio Display") == true)
        }
        if automatic {
            #expect(h.commits.isEmpty && !h.applier.hasUndo)
            let writes = h.system.frameWriteCounts
            _ = await h.applier.apply(document, automatic: true)
            #expect(h.commits.isEmpty && h.system.frameWriteCounts == writes)
            #expect(h.sessions.isEmpty && !h.applier.hasUndo)
            #expect(feedback.isEmpty)
        } else { try await repeatAndUndo(h, document, before: before) }
        #expect(h.system.windows.allSatisfy { $0.displayID == other.id })
    }

}

extension SavedLayoutV2ApplyTests {

    @Test func automaticPartialApplyCommitsTheFullShapeIncludingEmptySlots() async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow(id: "only")
        ordered(h)
        let before = h.system.windows.map(\.frame)
        let document = SavedLayoutDocument(name: "Partial", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.6, 0.4], children: [.slot("left"), .slot("right")]),
            slots: [.init(id: "left"), .init(id: "right", prefer: [.app("com.example.NotRunning")])])
        _ = await h.applier.apply(document, automatic: true)
        #expect(h.commits.count == 1)
        #expect(h.applier.lastPlan?.emptySlots == ["right"])
        #expect(h.system.windows[0].frame == BTRect(x: 0, y: 0, width: 600, height: 800))
        guard case let .bento(state) = h.sessions[h.system.mainDisplay.id] else { Issue.record("Missing full Adaptive shape"); return }
        #expect(state.vacantFrames(in: h.system.mainDisplay.visibleFrame).count == 1)
        try await repeatAndUndo(h, document, before: before, automatic: true)
    }
}

extension SavedLayoutV2ApplyTests {
}

extension SavedLayoutV2ApplyTests {
}

extension SavedLayoutV2ApplyTests {
}

extension SavedLayoutV2ApplyTests {

    @Test func sixSlotTwelveWindowApplyRepeatAndUndo() async throws {
        let benchmark = ProcessInfo.processInfo.environment["BETTERTILE_PLAN_BENCH"] == "1"
        var samples: [Double] = []
        for _ in 0..<(benchmark ? 20 : 1) {
            let h = ApplyHarness(); defer { h.close() }
            for index in 0..<12 { h.addWindow("com.example.App\(index % 6)", id: "window\(index)", pid: Int32(40 + index)) }
            ordered(h)
            h.applier.uptime = { ProcessInfo.processInfo.systemUptime } // real-time: measures actual planner duration for the benchmark report
            h.applier.timing = { _, _, phase, seconds in if phase == .plan { samples.append(seconds * 1000) } }
            let document = SavedLayoutDocument(name: "Timing", mode: .bento,
                layout: .split(axis: .vertical, ratios: Array(repeating: 1.0 / 6, count: 6), children: (0..<6).map { .slot("slot\($0)") }),
                slots: (0..<6).map { .init(id: "slot\($0)", prefer: [.app("com.example.App\($0)")]) })
            let before = h.system.windows.map(\.frame)
            _ = await h.applier.apply(document)
            h.applier.timing = { _, _, _, _ in }
            #expect(h.applier.lastPlan?.assignments.count == 6 && h.applier.lastPlan?.extras.count == 6)
            try await repeatAndUndo(h, document, before: before)
        }
        guard benchmark else {
            #expect(samples.count == 1)
            return
        }
        try #require(samples.count == 20)
        let sorted = samples.sorted()
        print("SavedLayoutPlanner_6x12 median_ms=\((sorted[9] + sorted[10]) / 2) runs=20 fakeWindowSystem")
    }
}

extension SavedLayoutV2ApplyTests {
    private func tabbedPair(_ preferences: [AppPreference] = []) -> SavedLayoutDocument {
        .init(name: "Two panes", mode: .tabbed,
            layout: .split(axis: .vertical, ratios: [0.7, 0.3], children: [.group("left"), .group("right")]),
            slots: [.init(id: "one", prefer: preferences), .init(id: "two", prefer: preferences)],
            groups: [.init(id: "left", slots: ["one"], selected: "one"), .init(id: "right", slots: ["two"], selected: "two")])
    }

    @Test(arguments: [false, true]) func protectedForegroundDuringSavedLayoutApply(automatic: Bool) async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow("com.example.Editor", id: "editor")
        h.addWindow("com.example.Music", id: "music", pid: 43)
        let model = h.model(); defer { model.shutdown() }
        let applier = try #require(model.savedLayoutApplier)
        applier.observesKeyboard = false
        h.system.frontmostOverride = ProcessInfo.processInfo.processIdentifier
        model.ownWindowFrames = { [h.system.mainDisplay.visibleFrame] }
        let before = h.system.windows.map(\.frame)
        let result = await applier.apply(tabbedPair(), automatic: automatic)
        #expect(result.issues.isEmpty)
        #expect(h.system.windows.map(\.frame) != before)
        #expect(h.system.raiseRequests.isEmpty == automatic)
    }

    @Test(arguments: [false, true]) func tabbedSettledRepeatWithRealRaiseOrder(automatic: Bool) async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow("com.example.Editor", id: "editor")
        h.addWindow("com.example.Music", id: "music", pid: 43)
        h.system.stack = h.system.windows.map { .init(windowID: $0.id, frame: $0.frame) }
        h.system.updatesStackOnRaise = true
        let model = h.model(); defer { model.shutdown() }
        let applier = try #require(model.savedLayoutApplier)
        applier.observesKeyboard = false
        let before = h.system.windows.map(\.frame)
        let document = tabbedPair(automatic ? [] : [.app("com.example.NotRunning")])
        let first = await applier.apply(document, automatic: automatic)
        try #require(first.issues.isEmpty)
        #expect(applier.lastPlan?.assignments == ["one": h.system.windows[0].id, "two": h.system.windows[1].id])
        // 70/30 of 1000; the 34-point Tabbed strip leaves 766 points of content.
        #expect(h.system.windows.map(\.frame) == [.init(x: 0, y: 34, width: 700, height: 766), .init(x: 700, y: 34, width: 300, height: 766)])
        #expect(h.system.stack?.first?.windowID == h.system.windows[1].id)
        let assignments = applier.lastPlan?.assignments, writes = h.system.frameWriteCounts
        let raises = h.system.raiseRequests.count, sessions = model.savedLayoutSessions()
        var feedback: [SavedLayoutFeedback] = []
        applier.feedback = { feedback.append($0) }
        _ = await applier.apply(document, automatic: automatic)
        #expect(applier.lastPlan?.isEmpty == true && applier.lastPlan?.assignments == assignments)
        #expect(h.system.frameWriteCounts == writes && h.system.raiseRequests.count == raises)
        #expect(model.savedLayoutSessions() == sessions)
        #expect(applier.lastRun?.offersUndo == false && applier.hasUndo)
        if automatic { #expect(feedback.isEmpty) }
        else { #expect(feedback.last?.title == "Two panes · already arranged" && feedback.last?.offersUndo == false) }
        await applier.undoLastApply()
        #expect(h.system.windows.map(\.frame) == before)
        #expect(model.activeMode(for: h.system.mainDisplay.id) == .manual)
    }

    private func addingOutsideFloat(_ id: WindowID, to sessions: [DisplayID: SavedLayoutSession], on display: DisplayID) -> [DisplayID: SavedLayoutSession] {
        var sessions = sessions
        if case var .tabbed(state) = sessions[display] {
            var layout = state.layout
            layout.floatingWindowIDs.insert(id)
            state.synchronize(with: layout)
            sessions[display] = .tabbed(state)
        }
        return sessions
    }

    @Test func hiddenTabUndoMustBeExact() async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow("com.example.Editor", id: "editor")
        h.addWindow("com.example.Music", id: "music", pid: 43)
        h.system.stack = h.system.windows.map { .init(windowID: $0.id, frame: $0.frame) }
        let model = h.model(); defer { model.shutdown() }
        let applier = try #require(model.savedLayoutApplier)
        applier.observesKeyboard = false
        applier.application = { _ in nil }
        applier.runningApplicationName = { $0 == 43 ? "Music" : "Editor" }
        let initial = await applier.apply(h.document(mode: .tabbed))
        try #require(initial.issues.isEmpty)
        let before = h.system.windows.map(\.frame), previous = model.savedLayoutSessions()
        var document = tabbedPair()
        document.slots = [.init(id: "one", prefer: [.app("com.example.Editor")]), .init(id: "two", prefer: [.app("com.example.Music")])]
        let changed = await applier.apply(document)
        try #require(changed.issues.isEmpty)
        let writes = h.system.frameWriteCounts, raises = h.system.raiseRequests.count
        _ = await applier.apply(document)
        #expect(applier.lastPlan?.isEmpty == true && h.system.frameWriteCounts == writes && h.system.raiseRequests.count == raises)
        let hidden = h.system.windows[1].id
        h.system.failedFrameWriteNumbers[hidden] = [h.system.frameWriteCounts[hidden, default: 0] + 1]
        await applier.undoLastApply()
        #expect(h.system.windows.map(\.frame) != before)
        #expect(applier.hasUndo && applier.canUndo)
        #expect(applier.message == "Music didn’t go back to its place.")
        #expect(applier.message != "Previous window frames restored.")
        #expect(applier.message?.contains("not installed") == false)
        h.system.failedFrameWriteNumbers = [:]
        await applier.undoLastApply()
        #expect(h.system.windows.map(\.frame) == before)
        #expect(model.savedLayoutSessions() == previous)
        #expect(!applier.hasUndo && applier.message == "Previous window frames restored.")
    }

    @Test func precommitFrameMoveMustInvalidatePlan() async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow()
        let original = h.system.windows[0].frame
        let model = h.model(); defer { model.shutdown() }
        let applier = try #require(model.savedLayoutApplier)
        applier.observesKeyboard = false
        _ = await applier.apply(h.document())
        let previous = model.savedLayoutSessions(), writes = h.system.frameWriteCounts, raises = h.system.raiseRequests.count
        let manual = BTRect(x: 25, y: 30, width: 600, height: 400)
        let commit = applier.commit, pause = applier.pause
        applier.pause = { _ in throw CancellationError() } // One try only.
        applier.commit = { plan, desktop, snapshot, valid in
            h.system.windows[0].frame = manual
            return await commit(plan, desktop, snapshot, valid)
        }
        var document = h.document(); document.name = "Different"; document.mode = .manual
        document.layout = nil; document.windows = [.init(slot: "slot", rect: .init(x: 0, y: 0, width: 0.5, height: 1))]
        let result = await applier.apply(document)
        #expect(result.placed == 0 && result.issues.map(\.message) == ["A window kept moving, so nothing was changed."])
        #expect(h.system.windows[0].frame == manual)
        #expect(h.system.frameWriteCounts == writes && h.system.raiseRequests.count == raises)
        #expect(model.savedLayoutSessions() == previous && applier.hasUndo)
        applier.commit = commit; applier.pause = pause
        await applier.undoLastApply()
        #expect(h.system.windows[0].frame == original)
        #expect(model.activeMode(for: h.system.mainDisplay.id) == .manual)
        // The rejected plan can subsequently apply normally, settle, and undo its own baseline.
        _ = await applier.apply(document)
        let acceptedWrites = h.system.frameWriteCounts, acceptedRaises = h.system.raiseRequests.count
        _ = await applier.apply(document)
        #expect(applier.lastPlan?.isEmpty == true && h.system.frameWriteCounts == acceptedWrites && h.system.raiseRequests.count == acceptedRaises)
        await applier.undoLastApply()
        #expect(h.system.windows[0].frame == original)
    }
}

extension SavedLayoutV2ApplyTests {
    @Test(arguments: ["selection", "membership"]) func tabbedRepeatCommitsChangedSelectionOrMembership(change: String) async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow("com.example.Editor", id: "editor")
        h.addWindow("com.example.Music", id: "music", pid: 43)
        h.addWindow("com.example.Pages", id: "pages", pid: 44)
        h.system.stack = h.system.windows.map { .init(windowID: $0.id, frame: $0.frame) }
        h.system.updatesStackOnRaise = true
        let model = h.model(); defer { model.shutdown() }
        let applier = try #require(model.savedLayoutApplier)
        applier.observesKeyboard = false
        var document = tabbedPair()
        document.slots = [.init(id: "one", prefer: [.app("com.example.Editor")]), .init(id: "two", prefer: [.app("com.example.Music")])]
        _ = await applier.apply(document)
        let previous = model.savedLayoutSessions()
        if change == "selection" {
            // An external focus change makes the existing hidden Pages tab frontmost.
            h.system.stack = [h.system.windows[2], h.system.windows[0], h.system.windows[1]].map { .init(windowID: $0.id, frame: $0.frame) }
        } else {
            h.addWindow("com.example.New", id: "new", pid: 45)
            h.system.stack?.append(.init(windowID: h.system.windows[3].id, frame: h.system.windows[3].frame))
        }
        let before = h.system.windows.map(\.frame), raises = h.system.raiseRequests.count
        _ = await applier.apply(document)
        #expect(applier.lastPlan?.isEmpty == false && applier.lastRun?.offersUndo == true)
        #expect(model.savedLayoutSessions() != previous && h.system.raiseRequests.count > raises)
        guard case let .tabbed(state) = model.savedLayoutSessions()[h.system.mainDisplay.id] else { Issue.record("No Tabbed target"); return }
        if change == "selection" { #expect(state.selectedWindowIDs.contains(h.system.windows[2].id)) }
        else { #expect(state.windowIDs.contains(h.system.windows[3].id)) }
        if change == "membership" {
            let writes = h.system.frameWriteCounts, raises = h.system.raiseRequests.count, sessions = model.savedLayoutSessions()
            _ = await applier.apply(document)
            #expect(applier.lastPlan?.isEmpty == true && h.system.frameWriteCounts == writes && h.system.raiseRequests.count == raises)
            #expect(model.savedLayoutSessions() == sessions)
        }
        await applier.undoLastApply()
        let restored = change == "membership" ? addingOutsideFloat(h.system.windows[3].id, to: previous, on: h.system.mainDisplay.id) : previous
        #expect(h.system.windows.map(\.frame) == before && model.savedLayoutSessions() == restored)
        if change == "selection" {
            // Undo restores the previous selection; its now-settled arrangement must stay put.
            let writes = h.system.frameWriteCounts, raises = h.system.raiseRequests.count
            _ = await applier.apply(document)
            #expect(applier.lastPlan?.isEmpty == true && h.system.frameWriteCounts == writes && h.system.raiseRequests.count == raises)
            #expect(model.savedLayoutSessions() == previous && !applier.hasUndo)
        }
    }
}

extension SavedLayoutV2ApplyTests {
    @Test(arguments: [false, true]) func firstChoiceArrivalReplacesRememberedSecondChoice(automatic: Bool) async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow("com.example.Chrome", id: "chrome")
        let document = SavedLayoutDocument(name: "Browser", mode: .manual,
            slots: [.init(id: "browser", prefer: [.app("com.example.Safari"), .app("com.example.Chrome")])],
            windows: [.init(slot: "browser", rect: .init(x: 0, y: 0, width: 1, height: 1))])
        _ = await h.applier.apply(document, automatic: automatic)
        h.addWindow("com.example.Safari", id: "safari", pid: 43)
        #expect(try h.applier.preview(document).plan?.assignments["browser"] == h.system.windows[1].id)
        _ = await h.applier.apply(document, automatic: automatic)
        #expect(h.applier.lastPlan?.assignments["browser"] == h.system.windows[1].id)
        #expect(h.applier.lastPlan?.slotReasons["browser"] == .preferred(rank: 0))
        let writes = h.system.frameWriteCounts
        _ = await h.applier.apply(document, automatic: automatic)
        #expect(h.applier.lastPlan?.isEmpty == true && h.system.frameWriteCounts == writes)
    }

    @Test func quickCapturePreservesMalformedNeighbor() throws {
        let h = ApplyHarness(); defer { h.close() }; h.addWindow()
        let editor = SavedLayoutEditor(files: .init(directory: h.directory))
        try FileManager.default.createDirectory(at: h.directory, withIntermediateDirectories: true)
        let bad = h.directory.appending(path: "bad.json"), bytes = Data("invalid".utf8)
        try bytes.write(to: bad)
        let message = SavedLayoutQuickCapture.save(applier: h.applier, editor: editor, displayID: h.system.mainDisplay.id)
        #expect(message.hasPrefix("Saved"))
        #expect(editor.document != nil && editor.entries.count == 2)
        #expect(try Data(contentsOf: bad) == bytes)
        #expect(editor.entryDocuments[bad] == nil)
    }
}

extension SavedLayoutV2ApplyTests {

}

extension SavedLayoutV2ApplyTests {
}

extension SavedLayoutV2ApplyTests {

    @Test func rememberedOccupantMovesToTheLargestPaneAfterItsWindowCloses() async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow(id: "first"); h.addWindow(id: "remaining", pid: 43)
        let document = SavedLayoutDocument(name: "Unequal panes", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.75, 0.25], children: [.slot("large"), .slot("small")]),
            slots: [.init(id: "large", prefer: []), .init(id: "small", prefer: [])])
        _ = await h.applier.apply(document)
        let first = try #require(h.applier.lastPlan?.assignments["large"])
        let remaining = try #require(h.applier.lastPlan?.assignments["small"])
        h.system.windows.removeAll { $0.id == first }
        #expect(try h.applier.preview(document).plan?.assignments == ["large": remaining])
        _ = await h.applier.apply(document)
        #expect(h.applier.lastPlan?.assignments == ["large": remaining])
        #expect(h.applier.lastPlan?.emptySlots == ["small"])
        let writes = h.system.frameWriteCounts
        let commits = h.commits
        _ = await h.applier.apply(document)
        #expect(h.system.frameWriteCounts == writes && h.commits == commits)
        #expect(h.applier.hasUndo)
    }

}

extension SavedLayoutV2ApplyTests {

}

extension SavedLayoutV2ApplyTests {
    @Test func bindingChangeDuringRealCoordinatorWritesKeepsUndoAfterAFailedRollback() async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow(id: "one"); h.addWindow("com.example.Other", id: "two", pid: 43)
        let model = h.model(); defer { model.shutdown() }
        let applier = try #require(model.savedLayoutApplier)
        applier.observesKeyboard = false
        let before = h.system.windows.map(\.frame)
        let document = SavedLayoutDocument(name: "Two rectangles", mode: .manual,
            slots: [.init(id: "a", prefer: [.app("com.example.Editor")]), .init(id: "b", prefer: [.app("com.example.Other")])],
            windows: [.init(slot: "a", rect: .init(x: 0, y: 0, width: 0.5, height: 1)),
                      .init(slot: "b", rect: .init(x: 0.5, y: 0, width: 0.5, height: 1))])
        var bindingCurrent = true
        var firstWrite: WindowID?
        h.system.onFrameWrite = { id, _ in
            guard firstWrite == nil else { return }
            firstWrite = id
            bindingCurrent = false
            // The model attempts recovery after noticing invalidation. Leave one changed frame
            // to exercise the actual coordinator failure path and the retained Undo instruction.
            h.system.failedFrameWriteNumbers[id] = [2]
        }
        let result = await applier.apply(document, automatic: true, validating: { bindingCurrent })
        #expect(firstWrite != nil && h.system.windows.map(\.frame) != before)
        #expect(result.issues.contains { $0.message.contains("display binding changed") && $0.message.contains("Undo") })
        #expect(!result.issues.contains { $0.kind == .couldNotFit })
        #expect(applier.hasUndo)
        h.system.onFrameWrite = nil; h.system.failedFrameWriteNumbers = [:]
        await applier.undoLastApply()
        #expect(h.system.windows.map(\.frame) == before)
    }
}
