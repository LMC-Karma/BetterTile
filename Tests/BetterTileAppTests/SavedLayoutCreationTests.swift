import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication) @MainActor struct SavedLayoutCreationTests {
    func editor(_ directory: URL) -> SavedLayoutEditor { .init(files: .init(directory: directory)) }

    @Test(arguments: [false, true])
    func everyReplacementProtectsFreshAndAssignedDrafts(assigned: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = editor(directory), flow = SavedLayoutCreation()
        editor.newLayout(); #expect(editor.save(as: "Existing"))
        let url = try #require(editor.url)
        flow.begin(.init(), editor: editor)
        if assigned { editor.assign(bundleID: "com.apple.Safari", pane: SavedLayoutCanvasGeometry.panes(try #require(editor.document)).first) }
        let before = editor.document
        for action: SavedLayoutEditorAction in [.new(.init()), .open(url), .capture, .cancelDraft] {
            #expect(flow.request(action, editor: editor, isApplying: false) == nil)
            #expect(flow.pending != nil)
            flow.keepEditing()
            #expect(flow.pending == nil)
            #expect(editor.document == before)
            #expect(editor.url == nil)
        }
        #expect(flow.request(.open(url, applying: true), editor: editor, isApplying: false) == nil)
        guard case let .open(approved, applying)? = flow.discardDraft() else { Issue.record("Expected confirmed card selection"); return }
        #expect(applying, "The Apply of the card goes on after the answer")
        #expect(editor.load(approved))
        flow.finish()
        #expect(editor.url == url)
        #expect(editor.document?.name == "Existing")
    }

    @Test func runningApplyBlocksCreationCaptureAndDraftCancel() async throws {
        let editor = editor(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let flow = SavedLayoutCreation(), apply = ApplySessionFixture()
        apply.review(); try await apply.finish(); apply.runtime.isRunning = true
        let starts = apply.starts.count, owner = apply.session.owner
        for action: SavedLayoutEditorAction in [.new(.init()), .capture, .cancelDraft] {
            #expect(flow.request(action, editor: editor, isApplying: true) == nil)
            #expect(flow.pending == nil)
        }
        #expect(apply.starts.count == starts)
        #expect(!apply.cancelled)
        #expect(apply.session.owner == owner)
        #expect(apply.session.canUndo)
    }

    @Test func nameValidationAndDuplicateNamesReuseExistingRules() throws {
        #expect(SavedLayoutNewSetup().name == "Untitled Layout")
        #expect(SavedLayoutNewSetup(name: " \n ").nameIssue == "Give this layout a name.")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = editor(directory), flow = SavedLayoutCreation(), apply = ApplySessionFixture()
        editor.newLayout(); #expect(editor.save(as: "Writing"))
        let original = try #require(editor.url), bytes = try editor.files.read(original)
        flow.begin(.init(name: "Writing"), editor: editor)
        #expect(flow.save(editor: editor))
        #expect(editor.url != original)
        #expect(editor.entries.count == 2)
        #expect(try editor.files.read(original) == bytes)
        #expect(!flow.isDraft)
        #expect(!editor.isDirty)
        #expect(apply.starts.isEmpty)
    }

    @Test func failedSaveKeepsDraftAndRetrySucceeds() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("blocks directory creation".utf8).write(to: directory)
        let editor = editor(directory), flow = SavedLayoutCreation()
        flow.begin(.init(name: "Keep me"), editor: editor)
        let before = editor.document
        #expect(!flow.save(editor: editor))
        #expect(flow.isDraft)
        #expect(editor.document == before)
        #expect(editor.url == nil)
        #expect(editor.messageStatus?.kind == .bad)
        try FileManager.default.removeItem(at: directory)
        #expect(flow.save(editor: editor))
        #expect(editor.url != nil)
        #expect(!flow.isDraft)
    }

    @Test func cancelReturnsToPreviousSavedSelectionOrEmptyLibrary() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = editor(directory), flow = SavedLayoutCreation()
        flow.begin(.init(), editor: editor)
        #expect(flow.cancel(editor: editor))
        #expect(editor.document == nil)
        #expect(SavedLayoutSettings(editor: editor).isEmptyLibrary)
        editor.newLayout(); #expect(editor.save(as: "Existing"))
        let url = editor.url
        flow.begin(.init(), editor: editor)
        #expect(flow.cancel(editor: editor))
        #expect(editor.url == url)
        #expect(editor.document?.name == "Existing")
    }

    @Test func creationSurvivesPageRecreationAndAccessOnlyGatesLiveActions() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = editor(directory)
        editor.creation.begin(.init(), editor: editor)
        editor.assign(bundleID: "com.apple.Safari", pane: SavedLayoutCanvasGeometry.panes(try #require(editor.document)).first)
        let model = BetterTileModel(store: .init(fileURL: directory.appending(path: "config.json")), system: FakeAppWindowSystem(), startRuntime: false)
        defer { model.shutdown() }
        let apply = ApplySessionFixture()
        var page = SavedLayoutSettings(editor: editor, model: model, suppliedSession: apply.session)
        model.hasAccessibilityPermission = false
        #expect(page.canCreate)
        #expect(!page.canCapture)
        #expect(!page.canApply(try #require(editor.document)))
        page = SavedLayoutSettings(editor: editor, model: model, suppliedSession: apply.session)
        #expect(editor.creation.isDraft)
        #expect(page.canCreate)
        model.hasAccessibilityPermission = true
        #expect(editor.creation.save(editor: editor))
        #expect(page.canApply(try #require(editor.document)))
        #expect(apply.starts.isEmpty)
        apply.runtime.isRunning = true
        #expect(!page.canCreate)
        #expect(!page.canCapture)
        #expect(!page.canApply(try #require(editor.document)))
    }

}
