import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .settingsUI) @MainActor struct SavedLayoutPageBehaviorTests {
}

extension SavedLayoutPageBehaviorTests {
    @Test func layoutCardsCountWindowsInManualAndPanesForTabs() {
        let fixture = SavedLayoutDisplayPickerFixture()
        defer { fixture.close() }
        let page = fixture.page
        var manual = DesktopWorld.halves("Mail", "Notes")
        #expect(page.cardSummary(manual, unsaved: false) == "Manual · 2 windows")
        manual.windows.removeLast()
        manual.slots.removeLast()
        #expect(page.cardSummary(manual, unsaved: false) == "Manual · 1 window")
        var panes = DesktopWorld.panes(["Mail", "Notes"], ["Calendar"])
        #expect(page.cardSummary(panes, unsaved: false) == "Tabbed · 2 panes")
        panes.floats = [.init(slot: "chat", rect: .init(x: 0.1, y: 0.1, width: 0.4, height: 0.4))]
        panes.slots.append(.init(id: "chat", prefer: [.app("com.example.Chat")]))
        #expect(page.cardSummary(panes, unsaved: false) == "Tabbed · 4 windows")
        #expect(page.cardSummary(DesktopWorld.columns("Mail", "Notes"), unsaved: false) == "Adaptive · 2 panes")
    }

    @Test func aMissingDesktopDoesNotShowReadyUntilThePreviewRecovers() throws {
        let fixture = SavedLayoutDisplayPickerFixture()
        defer { fixture.close() }
        let page = fixture.page
        fixture.system.desktopObservation = nil
        page.refreshTarget()
        try #require(page.pagePlan.problem != nil)
        #expect(page.pageStatus(fixture.document, states: [:]) == "Preview unavailable")

        fixture.sync()
        page.refreshTarget()
        try #require(page.pagePlan.problem == nil)
        #expect(page.pageStatus(fixture.document, states: [:]) == "Ready to apply")
    }

    @Test func planReadsOnlyOnEventsAndDisconnectedPickKeepsItsOwnWorkArea() throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        f.refresh(); f.page.pickDisplay(SavedLayoutDisplayPickerFixture.b.id)
        let page = f.page
        var reads = 0
        let applier = try #require(f.model.savedLayoutApplier)
        let original = applier.snapshot
        applier.snapshot = { reads += 1; return try original() }
        page.refreshPagePlan()
        #expect(reads == 1)
        let area = page.pagePlan.workArea
        for _ in 0..<20 { _ = page.body }
        #expect(reads == 1)
        f.live.removeAll { $0.id == SavedLayoutDisplayPickerFixture.b.id }; f.sync(); page.refreshTarget()
        #expect(f.target.unavailableReason != nil)
        #expect(page.pagePlan.workArea == area)
        #expect(page.pagePlan.preview == nil)
        #expect(reads == 1)
        let reopened = f.page
        reopened.refreshPagePlan()
        #expect(reopened.pagePlan.workArea == area)
        #expect(reads == 1)
        #expect(f.system.frameWriteCounts.isEmpty)
    }
    @Test func sidecarIsBoundedOptionalAndAbsentFromExportAndLayoutEnumeration() throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        #expect(f.editor.save(as: "Writing"))
        let url = try #require(f.editor.url), store = f.editor.positions
        let frame = NormalizedRect(x: 0.1, y: 0.1, width: 0.4, height: 0.7)
        store.set(["editor": frame], for: url.lastPathComponent)
        #expect(SavedLayoutPositions(files: f.editor.files).frames(for: url.lastPathComponent) == ["editor": frame])
        #expect(try f.editor.files.entries() == [url])
        let exported = f.directory.appending(path: "export.json"); f.editor.export(to: exported)
        #expect(try Data(contentsOf: exported) == f.editor.baseline)
        let data = try Data(contentsOf: store.url)
        let text = try #require(String(data: data, encoding: .utf8))
        for key in ["windowID", "pid", "bundleID", "title", "displayID", "spaceID"] { #expect(!text.contains(key)) }
        try Data("corrupt".utf8).write(to: store.url)
        #expect(store.frames(for: url.lastPathComponent).isEmpty)
        store.set(["editor": frame], for: url.lastPathComponent)
        #expect(try Data(contentsOf: store.url) == Data("corrupt".utf8))
        try Data(repeating: 32, count: SavedLayoutPositions.maximumBytes + 1).write(to: store.url)
        #expect(store.frames(for: url.lastPathComponent).isEmpty)
        try FileManager.default.removeItem(at: store.url)
        store.set(["editor": frame, "gone": frame], for: url.lastPathComponent)
        let original = try #require(f.editor.document)
        #expect(f.editor.updateFromCurrentDesktop(original))
        #expect(store.frames(for: url.lastPathComponent) == ["editor": frame])
        #expect(f.editor.delete())
        #expect(store.frames(for: url.lastPathComponent).isEmpty)
    }
}

extension SavedLayoutPageBehaviorTests {
    @Test func updateDropsUnmappedSlotsAndAnOlderRestoreCannotOverwriteNewerHints() throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        f.editor.newLayout(mode: .manual)
        f.editor.assign(bundleID: "com.apple.Safari", pane: nil)
        f.editor.assign(bundleID: "com.apple.Notes", pane: nil)
        #expect(f.editor.edit { document in
            document.windows[0].rect = .init(x: 0, y: 0, width: 0.5, height: 1)
            document.windows[1].rect = .init(x: 0.5, y: 0, width: 0.5, height: 1)
        })
        #expect(f.editor.save(as: "Two apps"))
        let file = try #require(f.editor.url).lastPathComponent
        let before = try #require(f.editor.document)
        let first = before.slots[0].id, second = before.slots[1].id
        let store = f.editor.positions
        let rect = NormalizedRect(x: 0, y: 0, width: 0.5, height: 0.5)
        store.set([first: rect, second: rect], for: file)
        var replacement = before
        replacement.slots.removeLast(); replacement.windows.removeAll { $0.slot == second }
        #expect(f.editor.updateFromCurrentDesktop(replacement))
        #expect(store.frames(for: file) == [first: rect])
        let newer = [first: NormalizedRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)]
        store.set(newer, for: file)
        store.restore([:], for: file, ifCurrent: [first: rect])
        #expect(store.frames(for: file) == newer)
        #expect(f.editor.delete())
        #expect(store.frames(for: file).isEmpty)
    }
}

extension SavedLayoutPageBehaviorTests {
    /// Manual loses the pane of an app that is not here. Tabbed keeps the lists of its panes.
    @Test(arguments: [LayoutMode.manual, .tabbed]) func updateNamesTheAppsThatItLeavesOut(_ mode: LayoutMode) throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        func layout(_ apps: String...) -> SavedLayoutDocument {
            var value = SavedLayoutDocument(name: "Work", mode: mode, slots: apps.map { .init(id: $0, prefer: [.app("com.example." + $0)]) })
            if mode == .manual {
                value.windows = apps.enumerated().map { .init(slot: $1, rect: .init(x: Double($0) / 3, y: 0, width: 1.0 / 3, height: 1)) }
            } else {
                value.layout = .group("tabs")
                value.groups = [.init(id: "tabs", slots: apps, selected: apps.first)]
            }
            return value
        }
        #expect(f.editor.edit { $0 = layout("Mail", "Notes", "Zoom") })
        #expect(f.editor.save(as: "Work"))
        #expect(f.editor.updateFromCurrentDesktop(mode == .manual ? layout("Mail", "Notes") : layout("Mail", "Notes", "Zoom", "Chat"),
                                                    appName: { String($0.dropFirst(12)) }))
        #expect(f.editor.message == "Updated from the current desktop. " + (mode == .manual ? "Zoom isn’t open here, so its pane is gone."
            : "Chat was not added, because each pane keeps its apps."))
    }

    @Test func aLayoutThatOpensDuringItsUpdateShowsTheUpdate() throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        #expect(f.editor.save(as: "First")); let first = try #require(f.editor.url)
        #expect(f.editor.save(as: "Second"))
        let capture = SavedLayoutDocument(name: "Capture", mode: .manual, slots: [.init(id: "a", prefer: [.app("com.apple.Notes")])],
                                          windows: [.init(slot: "a", rect: .init(x: 0, y: 0, width: 0.5, height: 1))])
        let chosen = f.editor.moment(updating: first)
        #expect(f.editor.load(first))
        #expect(f.editor.updateFromCurrentDesktop(capture, chosen: chosen))
        #expect(f.editor.url == first && !f.editor.isDirty)
        #expect(f.editor.document?.mode == .manual && f.editor.document?.name == "First")
        #expect(f.editor.message == "Updated from the current desktop.")
    }
}

extension SavedLayoutPageBehaviorTests {
    @Test func pageKeepsOneSectionAndRealBridgeSavesRenamesAndReloadsLibrary() async throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        let store = f.model.appGroupsStore
        await store.load()
        try store.save(.init(groups: [.init(name: "Old", apps: [])]))
        let editor = SavedLayoutEditor(files: store.layouts)
        editor.newLayout()
        #expect(editor.edit { $0 = .init(name: "Work", mode: .bento, layout: .slot("a"),
            slots: [.init(id: "a", prefer: [.group("Old")])]) })
        #expect(editor.save())
        let other = try store.layouts.create(SavedLayoutValidator.encode(.init(name: "Other", mode: .bento,
            layout: .slot("b"), slots: [.init(id: "b", prefer: [.group("Old")])])))
        editor.refreshLibrary()
        let page = SavedLayoutSettings(editor: editor, model: f.model, suppliedSession: f.session)
        page.initializePage()
        let section = try #require(page.groupsIntegration.section)
        #expect(section.store === store)
        #expect(editor.edit { $0.name = "Edited" })
        section.requestRename("New")
        #expect(section.pendingRename == "New")
        page.initializePage(); page.refreshPagePlan()
        #expect(page.groupsIntegration.section === section)
        #expect(section.selectedName == "Old" && section.pendingRename == "New")
        let revision = try #require(f.model.savedLayoutApplier).planRevision
        section.resolvePendingRename(saveChanges: true)
        #expect(section.pendingRename == nil && section.message == nil)
        #expect(editor.document?.name == "Edited")
        #expect(editor.document?.slots[0].prefer == [.group("New")])
        #expect(!editor.hasUnsavedChanges)
        #expect(editor.entryDocuments[other]?.slots[0].prefer == [.group("New")])
        #expect(f.model.savedLayoutApplier!.planRevision > revision)
        let before = try Data(contentsOf: store.fileURL)
        #expect(editor.edit { $0.name = "Unsaved change" })
        try Data("external edit".utf8).write(to: #require(editor.url))
        section.requestRename("Stopped")
        #expect(section.pendingRename == "Stopped")
        section.resolvePendingRename(saveChanges: true)
        #expect(section.message != nil)
        #expect(try Data(contentsOf: store.fileURL) == before)
        #expect(store.document.groups[0].name == "New")
    }

    @Test(arguments: [false, true]) func pageImportRefreshesSectionAndPlanRevision(map: Bool) async throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        let store = f.model.appGroupsStore
        await store.load()
        try store.save(.init(groups: [.init(name: "Existing", apps: [])]))
        let page = f.page; page.initializePage()
        let section = try #require(page.groupsIntegration.section)
        let doc = SavedLayoutDocument(name: "Imported", mode: .bento, layout: .slot("a"),
            slots: [.init(id: "a", prefer: [.group("Imported")])])
        let source = f.directory.appending(path: "import.json")
        try SavedLayoutTransfer.encode(doc, groups: .init(groups: [.init(name: "Imported", apps: [])])).write(to: source)
        #expect(!f.editor.beginImport(source, groups: store))
        if map { f.editor.pendingImport?.choices["Imported"] = .existing("Existing") }
        let revision = try #require(f.model.savedLayoutApplier).planRevision
        let sectionRevision = section.revision
        #expect(page.completeImport())
        #expect(f.model.savedLayoutApplier!.planRevision > revision)
        #expect(section.revision > sectionRevision)
        #expect(page.groupsIntegration.section === section)
        #expect(section.store.document.groups.map(\.name) == (map ? ["Existing"] : ["Existing", "Imported"]))
        #expect(f.editor.document?.slots[0].prefer == [.group(map ? "Existing" : "Imported")])
    }

}

extension SavedLayoutPageBehaviorTests {
    @Test func groupChangeReplansHostedPageThroughRevisionObserver() async throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        let store = f.model.appGroupsStore
        await store.load()
        try store.save(.init(groups: [.init(name: "Browser", apps: [.init(bundleID: "com.apple.Safari")])]))
        let display = SavedLayoutDisplayPickerFixture.a.id
        f.system.windows = [.init(id: .init(rawValue: "safari"), processIdentifier: 42,
            bundleIdentifier: "com.apple.Safari", frame: .init(x: 50, y: 50, width: 300, height: 300), displayID: display)]
        f.system.windows.append(.init(id: .init(rawValue: "notes"), processIdentifier: 43,
            bundleIdentifier: "com.apple.Notes", frame: .init(x: 400, y: 50, width: 300, height: 300), displayID: display))
        f.system.desktopObservation?.windowMembership[.init(rawValue: "safari")] = [.init(rawValue: 1)]
        f.system.desktopObservation?.windowMembership[.init(rawValue: "notes")] = [.init(rawValue: 1)]
        let applier = try #require(f.model.savedLayoutApplier)
        let installed = SavedLayoutTestApplications.installed
        applier.application = { id in installed.first { $0.id == id } }
        #expect(f.editor.edit { $0.slots[0].prefer = [.group("Browser")] })
        #expect(f.editor.save())
        let page = f.page
        page.initializePage(); page.refreshTarget()
        let host = NSHostingView(rootView: page.frame(width: 860, height: 1500))
        host.frame.size = .init(width: 860, height: 1500)
        let window = OffscreenTestWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await waitForSavedLayoutSnapshot(in: host) {
            page.groupsIntegration.section != nil && page.pagePlan.preview?.rows.first?.appName == "Safari"
        }
        let initial = try #require(page.pagePlan.preview?.rows.first)
        #expect(initial.outcome(screenName: { _ in "Display" }) == "Uses its open window")
        let section = try #require(page.groupsIntegration.section)
        let revision = applier.planRevision
        section.updateApps { $0 = [.init(bundleID: "com.apple.Notes")] }
        try await waitForSavedLayoutSnapshot(in: host) {
            applier.planRevision > revision && page.pagePlan.preview?.rows.first?.appName == "Notes"
        }
        #expect(applier.planRevision > revision)
        let updated = try #require(page.pagePlan.preview?.rows.first)
        #expect(initial.appName == "Safari")
        #expect(updated.appName == "Notes")
        #expect(f.system.frameWriteCounts.isEmpty)
    }
}

extension SavedLayoutPageBehaviorTests {

    /// The desktop has one pane now, on the side of Mail. Notes is open, so the page does not call it closed.
    @Test func updateDoesNotCallAnOpenAppClosed() throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        var now = DesktopWorld.halves("Notes", "Mail")
        now.slots.removeLast(); now.windows.removeLast()
        #expect(f.editor.edit { $0 = DesktopWorld.halves("Mail", "Notes") })
        #expect(f.editor.save(as: "Work"))
        #expect(f.editor.updateFromCurrentDesktop(now, appName: { String($0.dropFirst(12)) }))
        #expect(f.editor.message == "Updated from the current desktop. Notes has no pane any more, because this desktop has fewer panes.")
    }

    /// A group hides only the note about its own apps.
    @Test(arguments: [true, false]) func updateNamesAnAppBesideAGroup(_ isInGroup: Bool) throws {
        var old = DesktopWorld.columns("Safari", "Mail")
        old.slots[0].prefer = [.group("Browsers")]
        let captured = DesktopWorld.columns("Safari", "Music")
        let changes = SavedLayoutUpdateMapping.changes(from: old, captured, to: try SavedLayoutUpdateMapping.updating(old, from: captured),
            groups: { $0.contains(.group("Browsers")) ? ["com.example.safari"] + (isInGroup ? ["com.example.music"] : []) : [] })
        #expect(changes.ignored == (isInGroup ? [] : ["com.example.Music"]))
    }
}

extension SavedLayoutPageBehaviorTests {
    enum Panes: CaseIterable { case manual, adaptive, adaptiveEmpty, tabbed, tabbedEmpty }

    /// Only a layout with a pane for a new window can keep new windows. The page and the editor offer that switch
    /// for no other layout, and the stored choice stays as it is.
    @Test(arguments: Panes.allCases, [false, true]) func keepForNewWindowsNeedsAPane(_ panes: Panes, editing: Bool) throws {
        let f = SavedLayoutDisplayPickerFixture(); defer { f.close() }
        var document = SavedLayoutDocument(name: "Work", mode: .bento, layout: .slot("a"),
            slots: [.init(id: "a", prefer: [.app("com.apple.Notes")])], keepForNewWindows: true)
        switch panes {
        case .manual:
            document.mode = .manual; document.layout = nil
            document.windows = [.init(slot: "a", rect: .init(x: 0, y: 0, width: 0.5, height: 1))]
        case .adaptive: break
        case .adaptiveEmpty:
            document.layout = .empty; document.slots = []
        case .tabbed, .tabbedEmpty:
            let apps = panes == .tabbed ? ["a"] : []
            document.mode = .tabbed; document.layout = .group("tabs")
            document.groups = [.init(id: "tabs", slots: apps, selected: apps.first)]
            if apps.isEmpty { document.slots = [] }
        }
        if editing { try #require(f.editor.creation.begin(.init(), editor: f.editor)) }
        try #require(f.editor.edit { $0 = document })
        let rows = SettingsRowProbe()
        let host = try SettingsSnapshotHost(f.page.environment(\.settingsRowProbe, rows),
                                            dark: false, width: 760, height: 1300, fitHeight: false)
        defer { host.close() }
        host.settle()
        #expect(rows.titles.contains("Keep this layout for new windows") == (panes == .adaptive || panes == .tabbed),
                "\(rows.titles.sorted())")
        #expect(rows.titles.contains("Add extra windows as panes") == (panes == .adaptive || panes == .adaptiveEmpty))
        #expect(f.editor.document?.keepForNewWindows == true)
    }
}

extension SavedLayoutPageBehaviorTests {
    @Test func narrowEditorShowsTheWholeSaveLayoutButton() throws {
        let fixture = SavedLayoutDisplayPickerFixture(); defer { fixture.close() }
        try #require(fixture.editor.creation.begin(.init(), editor: fixture.editor))
        try #require(fixture.editor.edit {
            $0 = DesktopWorld.columns("Notes", "Mail", "Calendar")
            $0.name = "Writing and research for the quarterly financial report"
        })
        func saveWidth(at width: CGFloat) throws -> CGFloat {
            let probe = SettingsFrameProbe()
            let host = try SettingsSnapshotHost(fixture.page.environment(\.settingsFrameProbe, probe),
                                                dark: false, width: width, height: 1300, fitHeight: false)
            defer { host.close() }
            host.settle()
            let save = try #require(probe.frames["draft-save-layout"])
            let menu = try #require(probe.frames["editor-file-menu"])
            #expect(menu.maxX <= width)
            #expect(save.maxX <= menu.minX)
            return save.width
        }
        let reference = try saveWidth(at: 1100)
        let narrow = try saveWidth(at: 740)
        #expect(narrow >= reference - 1)
    }
}
