import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor final class ApplySessionFixture {
    let display = DisplayID(rawValue: "display")
    let defaults = MemoryDefaults()
    var runtime = SavedLayoutApplyRuntime()
    var starts: [(SavedLayoutDocument, DisplayID?, [String: WindowID])] = []
    var cancelled = false
    var undone = false
    var placed: WindowID?
    var problem: String?
    var rows: [SavedLayoutPreviewRow] = []
    private var runSequence: TimeInterval = 1000
    func nextRunDate() -> Date { runSequence += 1; return Date(timeIntervalSince1970: runSequence) }
    var session: SavedLayoutApplySession!
    var document: SavedLayoutDocument {
        .init(name: "Main + 2", mode: .bento, layout: .slot("ready"), slots: rows.map(\.slot))
    }
    func window(_ id: String, title: String = "Document") -> WindowSnapshot {
        .init(id: .init(rawValue: id), processIdentifier: 42, bundleIdentifier: "com.apple.TextEdit",
              title: title, frame: .init(x: 0, y: 0, width: 400, height: 300), displayID: display)
    }
    func row(_ id: String, _ status: SavedLayoutPreviewRow.Status) -> SavedLayoutPreviewRow {
        let applications = ["ready": ("com.apple.Safari", "Safari"), "choose": ("com.apple.TextEdit", "TextEdit"),
                            "open": ("com.apple.Notes", "Notes"), "new": ("com.apple.dt.Xcode", "Xcode"),
                            "missing": ("com.example.Missing", "Missing app"), "desktop": ("com.apple.Music", "Music")]
        let app = applications[id] ?? ("com.apple.TextEdit", "TextEdit")
        return .init(slot: .init(id: id, bundleID: app.0), appName: app.1, status: status)
    }
    init() {
        // A snapshot host can refresh the page after its test has released this fixture.
        session = SavedLayoutApplySession(
            preview: { [weak self] doc, target, _ in
                guard let self else { throw SavedLayoutFileError(message: "Preview closed.") }
                return .init(document: doc, displayID: target ?? display, rows: rows, problem: problem)
            },
            start: { [weak self] in
                guard let self else { return }
                starts.append(($0, $1, $2))
                runtime.isStarting = true
                Task { @MainActor [weak self] in
                    await Task.yield()
                    self?.runtime.isStarting = false
                }
            },
            runtime: { [weak self] in self?.runtime ?? .init() },
            undo: { [weak self] in self?.undone = true })
    }
    func review() {
        rows = [row("ready", .matched(window("one"))), row("choose", .severalWindows([window("two"), window("three", title: "") ])),
                row("open", .empty), row("new", .empty), row("missing", .notInstalled), row("desktop", .onAnotherDesktop)]
        session.apply(document: document)
    }
    func finish() async throws {
        session.confirm()
        try await waitForApplyStart(session)
        runtime.lastRun = .init(layoutName: document.name, offersUndo: true, date: nextRunDate(), displayID: display,
            result: .init(placed: 1, unplaced: 5,
                          placedSlots: ["ready"]))
        runtime.canUndo = true

    }
}

@Suite(.appTestApplication) @MainActor struct SavedLayoutApplySessionTests {

    @Test func aCreationPageCanRefreshAfterItsFixtureCloses() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = SavedLayoutEditor(files: .init(directory: folder))
        weak var owner: ApplySessionFixture?
        func detachedPage() -> SavedLayoutSettings {
            let fixture = ApplySessionFixture()
            owner = fixture
            let desktop = SavedLayoutDesktop(displayID: fixture.display, spaceID: .init(rawValue: 1))
            return SavedLayoutSettings(editor: editor, suppliedSession: fixture.session, targetOverride: desktop)
        }
        let page = detachedPage()
        try #require(owner == nil)
        page.refreshPagePlan()
        let session = try #require(page.suppliedSession)
        #expect(!session.isStarting && !session.canUndo)
        session.apply(document: .init(name: "Writing", mode: .bento, layout: .empty))
        #expect(session.problem == "Preview closed.")
    }

    @Test func previewProblemsAndErrorsNeverStart() {
        let f = ApplySessionFixture()
        f.rows = [f.row("ready", .matched(f.window("a")))]
        f.problem = "The layout cannot fit."
        f.session.apply(document: f.document)
        f.session.confirm()
        #expect(f.session.problem == f.problem && f.starts.isEmpty)
        let session = SavedLayoutApplySession(preview: { _, _, _ in throw SavedLayoutFileError(message: "Cannot read desktop.") }, start: { _, _, _ in Issue.record("Must not start") })
        session.apply(document: f.document)
        #expect(session.problem == "Cannot read desktop.")
    }

    @Test func reportsStartFailureWithoutInventingAResult() async throws {
        let f = ApplySessionFixture()
        f.rows = [f.row("ready", .matched(f.window("a")))]
        f.session.apply(document: f.document)
        f.runtime.message = "This desktop cannot be laid out now."
        try await waitForSavedLayoutState("The Apply failure was not published.") {
            f.session.problem == f.runtime.message
        }
        #expect(f.session.problem == f.runtime.message)
        #expect(f.session.run == nil)
        f.session.cancelReview()
        #expect(f.session.problem == nil)
    }
}

@Suite(.appTestApplication) @MainActor struct SavedLayoutPageStateTests {
    @Test func pageRequiresTheSameDocumentAndDesktopForResult() async throws {
        let f = ApplySessionFixture()
        f.review(); try await f.finish()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let editor = SavedLayoutEditor(files: .init(directory: folder))
        defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = SavedLayoutDesktop(displayID: f.display, spaceID: .init(rawValue: 1))
        f.runtime.owner = .init(document: f.document, desktop: desktop)
        let page = SavedLayoutSettings(editor: editor, suppliedSession: f.session, targetOverride: desktop)
        #expect(page.ownsSelection(f.document))
        var other = f.document
        other.name = "Other layout"
        #expect(!page.ownsSelection(other))
        f.runtime.owner?.desktop.spaceID = .init(rawValue: 2)
        #expect(!page.ownsSelection(f.document))
        #expect(page.pageStatus(f.document, states: ["ready": .failed(reason: "Old failure")]) == "Ready to apply")
    }

}

