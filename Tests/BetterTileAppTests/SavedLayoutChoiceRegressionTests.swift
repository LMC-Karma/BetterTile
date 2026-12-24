import BetterTileCore
@testable import BetterTileMacOS
@testable import BetterTileApp
import Testing

@MainActor private func choicePage(_ h: ApplyHarness, _ document: SavedLayoutDocument) throws
    -> (SavedLayoutSettings, SavedLayoutApplySession) {
    let editor = SavedLayoutEditor(files: .init(directory: h.directory))
    editor.newLayout()
    #expect(editor.edit { $0 = document })
    #expect(editor.save())
    let session = SavedLayoutApplySession(applier: h.applier, positions: { editor.positionContext })
    let page = SavedLayoutSettings(editor: editor, suppliedSession: session,
        targetOverride: .init(displayID: h.system.mainDisplay.id, spaceID: h.space(1)))
    page.pagePlan.refresh(document: document, displayID: h.system.mainDisplay.id, identity: nil,
        displays: h.snapshot().displays, unavailable: nil) { doc, display in
            try h.applier.preview(doc, displayID: display, positions: editor.positionContext)
        }
    return (page, session)
}

@Suite(.appTestApplication) @MainActor struct SavedLayoutChoiceRegressionTests {

    @Test(arguments: ["closed", "minimized", "other-desktop", "foreign-owned", "unfittable-fallback"])
    func queuedApplyRefusesALostChoiceAndKeepsTheOtherSelection(ending: String) async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow(id: "fallback"); h.addWindow(id: "chosen")
        h.addWindow("com.example.Browser", id: "browser-default", pid: 43)
        h.addWindow("com.example.Browser", id: "browser-chosen", pid: 43)
        if ending == "foreign-owned" {
            let remote = DisplaySnapshot(id: .init(rawValue: "remote"), frame: .init(x: 1000, y: 0, width: 1000, height: 800),
                visibleFrame: .init(x: 1000, y: 0, width: 1000, height: 800), isMain: false)
            h.system.availableDisplays.append(remote); h.usesAllDisplays = true
            h.system.desktopObservation?.currentSpaceByDisplay[remote.id] = h.space(2)
            h.system.desktopObservation?.knownSpacesByDisplay[remote.id] = [h.space(2)]
        }
        let document = SavedLayoutDocument(name: "Two choices", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("a"), .slot("b")]),
            slots: [.init(id: "a", prefer: [.app("com.example.Editor")]),
                    .init(id: "b", prefer: [.app("com.example.Browser")])])
        let (page, session) = try choicePage(h, document)
        let lost = WindowID(rawValue: "chosen"), kept = WindowID(rawValue: "browser-chosen")
        page.chooseWindow(lost, forSlot: "a", document: document)
        page.chooseWindow(kept, forSlot: "b", document: document)
        #expect(session.choices == ["a": lost, "b": kept])
        page.apply(document) // The synchronous page preview has succeeded; the run is only queued.
        try #require(session.preview?.plan?.assignments["a"] == lost && h.applier.isApplying)
        #expect(h.commits.isEmpty && h.system.frameWriteCounts.isEmpty)
        let fallbackConstraints = h.system.windows[0].constraints
        if ending == "closed" || ending == "unfittable-fallback" {
            h.system.windows.removeAll { $0.id == lost }
            if ending == "unfittable-fallback" { h.system.windows[0].constraints.minimumSize = .init(width: 2000, height: 1000) }
        } else if ending == "minimized" {
            let index = try #require(h.system.windows.firstIndex { $0.id == lost })
            h.system.windows[index].isMinimized = true
        } else if ending == "foreign-owned" {
            let index = try #require(h.system.windows.firstIndex { $0.id == lost })
            h.system.windows[index].displayID = .init(rawValue: "remote")
            h.system.windows[index].frame.origin.x += 1000
            h.system.desktopObservation?.windowMembership[lost] = [h.space(2)]
            h.applier.reservesOtherOwnerWindow = { $0.id == lost }
        } else { h.system.desktopObservation?.windowMembership[lost] = [h.space(2)] }
        try await waitForSavedLayoutState("The queued Apply did not finish.") { h.applier.lastRun != nil && !h.applier.isApplying }
        #expect(h.commits.isEmpty && h.system.frameWriteCounts.isEmpty)
        #expect(h.applier.lastRun?.result.placed == 0)
        #expect(h.applier.lastRun?.result.issues.contains { $0.message == SavedLayoutApplySession.unavailableChoice } == true)
        #expect(session.problem == SavedLayoutApplySession.unavailableChoice)
        #expect(session.choices == ["b": kept])
        h.system.windows[0].constraints = fallbackConstraints
        // Preview refresh remains permissive, so a disappeared choice does not hide other candidates.
        let fresh = try h.applier.preview(document, choices: ["a": lost, "b": kept])
        #expect(fresh.problem == nil && fresh.plan?.assignments["a"] == WindowID(rawValue: "fallback"))
        let refused = h.applier.lastRun?.date
        page.apply(document)
        try await waitForSavedLayoutState("Retry did not finish.") { h.applier.lastRun?.date != refused && !h.applier.isApplying }
        #expect(h.applier.lastRun?.result.placed == 2)
        #expect(h.applier.lastPlan?.assignments["b"] == kept && h.applier.lastPlan?.slotReasons["b"] == .chosen)
        #expect(session.choices.isEmpty)
    }

    @Test func consumedChoiceIsNotReusedWhenAnotherPaneIsChosen() async throws {
        let h = ApplyHarness(); defer { h.close() }
        h.addWindow(id: "editor-one"); h.addWindow(id: "editor-two")
        h.addWindow("com.example.Browser", id: "browser-one", pid: 43)
        h.addWindow("com.example.Browser", id: "browser-two", pid: 43)
        let document = SavedLayoutDocument(name: "Two apps", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("a"), .slot("b")]),
            slots: [.init(id: "a", prefer: [.app("com.example.Editor")]),
                    .init(id: "b", prefer: [.app("com.example.Browser")])])
        let (page, session) = try choicePage(h, document)
        let w1 = WindowID(rawValue: "editor-two"), w2 = WindowID(rawValue: "browser-two")
        page.chooseWindow(w1, forSlot: "a", document: document)
        page.apply(document)
        try await waitForSavedLayoutState("The first choice did not finish.") { h.applier.lastRun != nil && !h.applier.isApplying }
        #expect(h.applier.lastPlan?.slotReasons["a"] == .chosen)
        #expect(session.choices.isEmpty)
        let first = h.applier.lastRun?.date
        page.chooseWindow(w2, forSlot: "b", document: document)
        #expect(session.choices == ["b": w2])
        page.apply(document)
        try await waitForSavedLayoutState("The second choice did not finish.") { h.applier.lastRun?.date != first && !h.applier.isApplying }
        #expect(h.applier.lastPlan?.slotReasons["a"] == .preferred(rank: 0))
        #expect(h.applier.lastPlan?.slotReasons["b"] == .chosen)
        #expect(session.choices.isEmpty)
    }

}
