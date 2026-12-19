import AppKit
import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// A pill panel that records whether it is on screen, without drawing.
@MainActor private final class RecordingPillPanel: NSPanel {
    var presented = false
    private(set) var orderedFrame = NSRect.zero
    override func orderFrontRegardless() {
        orderedFrame = frame
        presented = true
    }
    override func orderOut(_ sender: Any?) { presented = false }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) { super.setFrame(frameRect, display: false) }
}

/// The fake `resultPillFactory`: every controller the model makes, with its panel.
@MainActor private final class PillRecorder {
    private(set) var pills: [(controller: ResultPillController, panel: RecordingPillPanel)] = []

    init(_ model: BetterTileModel) {
        model.resultPillFactory = { [unowned self] in
            let panel = RecordingPillPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: true)
            let controller = ResultPillController(panel: panel)
            pills.append((controller, panel))
            return controller
        }
    }

    /// The kinds of the pills on screen now.
    var visibleKinds: [ResultPillFeedback.Kind] {
        pills.filter(\.panel.presented).compactMap(\.controller.visibleKind)
    }

    func hideAll() { pills.forEach { $0.controller.hide() } }
}

private let allKinds: [ResultPillFeedback.Kind] = [.success, .warning, .failure]

private func feedback(_ kind: ResultPillFeedback.Kind) -> ResultPillFeedback {
    switch kind {
    case .success: .success("Pane added")
    case .warning: .layoutResult(title: "Layout partly applied", detail: "1 window stayed", kind: .warning, actions: [])
    case .failure: .failure(title: "Couldn’t apply layout", detail: "The window refused this size.")
    }
}

private func expectedToShow(_ value: ResultPillVisibility, _ kind: ResultPillFeedback.Kind) -> Bool {
    switch value {
    case .always: true
    case .problemsOnly: kind != .success
    case .never: false
    }
}

@Suite(.appTestApplication, .serialized) @MainActor
struct ResultPillsSettingTests {
    private func model(_ value: ResultPillVisibility, system: FakeAppWindowSystem = FakeAppWindowSystem())
        -> (BetterTileModel, PillRecorder) {
        _ = NSApplication.shared
        let model = makeModel(system: system)
        let recorder = PillRecorder(model)
        model.updateConfiguration { $0.resultPills = value }
        return (model, recorder)
    }

    @Test(arguments: ResultPillVisibility.allCases, allKinds)
    func actionResultsFollowTheSetting(value: ResultPillVisibility, kind: ResultPillFeedback.Kind) {
        let (model, recorder) = model(value)
        defer { model.shutdown() }
        model.statusMessage = "Set by the caller"
        let shown = feedback(kind)
        model.presentActionResult(succeeded: kind == .success, feedback: shown, displayID: nil)
        #expect(model.lastActionFeedback == shown, "The outcome is recorded under every value")
        #expect(model.diagnosticsResults.entries.last?.kind.rawValue == "\(kind)")
        #expect(model.statusMessage == "Set by the caller", "The gate never changes statusMessage")
        #expect(recorder.visibleKinds == (expectedToShow(value, kind) ? [kind] : []))
        recorder.hideAll()
    }

    @Test(arguments: ResultPillVisibility.allCases, allKinds)
    func automaticNoticesFollowTheSetting(value: ResultPillVisibility, kind: ResultPillFeedback.Kind) throws {
        let system = FakeAppWindowSystem()
        let (model, recorder) = model(value, system: system)
        defer { model.shutdown() }
        let runtime = try #require(model.displayTriggerRuntime)
        runtime.notice(.init(title: "Desk applied", detail: "2 placed", kind: kind,
                             displayID: system.mainDisplay.id, actions: []))
        #expect(model.lastActionFeedback?.message == "Desk applied")
        #expect(model.lastActionFeedback?.kind == kind)
        // The notice's own caller sets statusMessage the same way under every value.
        #expect(model.statusMessage == "2 placed")
        #expect(recorder.visibleKinds == (expectedToShow(value, kind) ? [kind] : []))
        recorder.hideAll()
    }

    @Test(arguments: ResultPillVisibility.allCases, [true, false])
    func copyDiagnosticsFeedbackFollowsTheSetting(value: ResultPillVisibility, copied: Bool) {
        let (model, recorder) = model(value)
        defer { model.shutdown() }
        model.statusMessage = "Set by the caller"
        let kind: ResultPillFeedback.Kind = copied ? .success : .failure
        if copied {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            #expect(CopyDiagnosticsCommand.perform(model: model, automaticUpdateChecks: nil, pasteboard: pasteboard))
            #expect(pasteboard.string(forType: .string)?.contains("Result pills: \(value.title)\n") == true)
        } else {
            model.presentDiagnosticsCopyResult(copied: false)
        }
        #expect(model.lastActionFeedback?.message
            == (copied ? DiagnosticsReport.copiedMessage : DiagnosticsReport.copyFailedMessage))
        #expect(model.lastActionFeedback?.kind == kind)
        #expect(model.statusMessage == "Set by the caller")
        #expect(recorder.visibleKinds == (expectedToShow(value, kind) ? [kind] : []))
        recorder.hideAll()
    }

    /// A real action through `perform`: Next Tab outside Tabbed fails.
    @Test(arguments: ResultPillVisibility.allCases)
    func aRealFailedActionIsRecordedUnderEveryValue(value: ResultPillVisibility) {
        let (model, recorder) = model(value)
        defer { model.shutdown() }
        model.setActiveMode(.manual)
        model.perform(.nextTab)
        #expect(model.lastActionFeedback?.kind == .failure)
        #expect(model.diagnosticsResults.entries.last?.kind == .failure)
        #expect(recorder.visibleKinds == (value == .never ? [] : [.failure]))
        recorder.hideAll()
    }

    @Test func actionPillReadsOnlyTheTargetWorkAreaAndFollowsChanges() throws {
        let system = FakeAppWindowSystem()
        let side = DisplaySnapshot(id: DisplayID(rawValue: "side"),
            frame: BTRect(x: -1000, y: 0, width: 1000, height: 800),
            visibleFrame: BTRect(x: -1000, y: 0, width: 960, height: 800))
        system.availableDisplays.insert(side, at: 0)
        let (model, recorder) = model(.always, system: system)
        defer { model.shutdown() }
        system.leavesSpaceForDock = true
        #expect(system.workArea(for: side.id) == system.displays().first?.visibleFrame)
        let lists = system.fullDisplayReadCount
        let areas = system.workAreaReadCount

        model.presentActionResult(succeeded: true, displayID: side.id)
        let pill = try #require(recorder.pills.first)
        #expect(Double(pill.panel.orderedFrame.midX) == side.visibleFrame.midX)
        let originalY = pill.panel.orderedFrame.minY
        system.onDisplays = {
            system.onDisplays = nil
            system.availableDisplays[0].visibleFrame.size = BTSize(width: 800, height: 130)
        }
        model.presentActionResult(succeeded: true, displayID: side.id)
        #expect(Double(pill.panel.orderedFrame.midX) == -600)

        // The Dock leaves 50 pt. The 40 pt pill moves from a 24 pt inset to 10 pt.
        #expect(pill.panel.orderedFrame.minY == originalY + 14)

        model.configuration.resultPills = .problemsOnly
        model.presentActionResult(succeeded: true, displayID: side.id)
        #expect(recorder.visibleKinds.isEmpty)
        #expect(model.lastActionFeedback?.kind == .success)
        model.configuration.resultPills = .always
        system.availableDisplays = [system.mainDisplay]
        model.presentActionResult(succeeded: false, displayID: side.id)
        #expect(model.lastActionFeedback?.kind == .failure)
        #expect(recorder.visibleKinds.isEmpty, "A disconnected target must not redirect feedback")
        #expect(system.fullDisplayReadCount == lists)
        #expect(system.workAreaReadCount == areas + 4)

        system.availableDisplays.insert(side, at: 0)
        model.presentActionResult(succeeded: true, displayID: nil)
        #expect(Double(pill.panel.orderedFrame.midX) == system.mainDisplay.visibleFrame.midX)
        system.availableDisplays = [side]
        model.presentActionResult(succeeded: true, displayID: nil)
        #expect(Double(pill.panel.orderedFrame.midX) == side.visibleFrame.midX)
        #expect(recorder.pills.count == 1)
        #expect(system.fullDisplayReadCount == lists + 2)
        #expect(system.workAreaReadCount == areas + 4)
    }

    /// Changing the setting hides only the pills it now suppresses, on every display.
    @Test func changingTheSettingHidesOnlySuppressedPillsOnEveryDisplay() throws {
        let system = FakeAppWindowSystem()
        let second = DisplaySnapshot(id: DisplayID(rawValue: "second"),
            frame: BTRect(x: 12000, y: 0, width: 1000, height: 800),
            visibleFrame: BTRect(x: 12000, y: 0, width: 1000, height: 800))
        system.availableDisplays.append(second)
        let (model, recorder) = model(.always, system: system)
        defer { model.shutdown() }
        let runtime = try #require(model.displayTriggerRuntime)
        runtime.notice(.init(title: "Desk applied", kind: .success, displayID: system.mainDisplay.id, actions: []))
        runtime.notice(.init(title: "Apply cancelled", kind: .warning, displayID: second.id, actions: []))
        model.presentActionResult(succeeded: true, feedback: feedback(.success), displayID: second.id)
        try #require(recorder.pills.count == 3)
        let (mainAutomatic, secondAutomatic, action) = (recorder.pills[0], recorder.pills[1], recorder.pills[2])
        #expect(mainAutomatic.panel.presented && secondAutomatic.panel.presented && action.panel.presented)

        model.updateConfiguration { $0.resultPills = .problemsOnly }
        #expect(!mainAutomatic.panel.presented, "A success pill on the main display hides")
        #expect(secondAutomatic.panel.presented, "A warning on the second display stays")
        #expect(!action.panel.presented, "A success action pill hides")
        #expect(recorder.visibleKinds == [.warning])

        // A failure shown under Only problems stays when the value returns to Always.
        model.presentActionResult(succeeded: false, feedback: feedback(.failure), displayID: nil)
        model.updateConfiguration { $0.resultPills = .always }
        #expect(recorder.visibleKinds.sorted { "\($0)" < "\($1)" } == [.failure, .warning])

        model.updateConfiguration { $0.resultPills = .never }
        #expect(recorder.visibleKinds.isEmpty)
        #expect(recorder.pills.allSatisfy { !$0.panel.presented })
        #expect(recorder.pills.count == 3, "Hiding reuses the controllers")
    }

    /// The pill's Undo and Details are a shortcut. Saved Layouts' Undo Apply works without the pill.
    @Test(arguments: [ResultPillVisibility.problemsOnly, .never])
    func savedLayoutUndoStaysInSettingsWithoutThePill(value: ResultPillVisibility) async throws {
        let f = try SavedLayoutActionFixture(); defer { f.close() }
        let recorder = PillRecorder(f.model)
        f.model.updateConfiguration { $0.resultPills = value }
        let original = f.system.windows[0].frame
        let applier = try #require(f.model.savedLayoutApplier); applier.observesKeyboard = false
        let session = SavedLayoutApplySession(applier: applier)
        session.apply(document: f.document, displayID: f.other.id)
        await f.finish()
        #expect(f.system.windows[0].frame != original, "The Apply moved the window")
        let recorded = try #require(f.model.lastActionFeedback)
        #expect(recorded.kind == .success)
        #expect(recorded.actions.map(\.title) == ["Undo", "Details"], "The outcome keeps its Undo")
        #expect(recorder.visibleKinds.isEmpty, "No success pill under \(value.rawValue)")
        #expect(session.canUndo, "Settings › Saved Layouts shows Undo Apply")
        // What this checks on the hosted page: Undo Apply is drawn for the layout it applied (found by a frame
        // probe, because SwiftUI does not expose a hosted scroll view's content to an offscreen accessibility
        // walk); the page says it shows Undo Apply; and the applier is idle, the only state that disables
        // the button. It does not read the button's enabled state directly. The session's Undo below then
        // restores the window's frame.
        let editor = SavedLayoutEditor(files: f.files)
        #expect(editor.load(f.url))
        let probe = SettingsFrameProbe()
        let page = SavedLayoutSettings(editor: editor, model: f.model, suppliedSession: session,
                                       targetOverride: .init(displayID: f.other.id, spaceID: .init(rawValue: 2)))
        let host = try SettingsSnapshotHost(page.defaultAppStorage(MemoryDefaults()).environment(\.settingsFrameProbe, probe),
                                            dark: false, width: 980, height: 1200, fitHeight: false)
        defer { host.close() }
        try await waitForSettingsUI("Undo Apply", in: host.view) { probe.frames["undo-apply"] != nil }
        let undo = try #require(probe.frames["undo-apply"])
        #expect(undo.width > 0 && undo.height > 0)
        #expect(page.showsUndoApply(try #require(editor.document)))
        #expect(f.model.savedLayoutApplier?.isBusy == false, "Undo Apply is disabled only while a layout applies")
        session.undo()
        await f.finish()
        #expect(f.system.windows[0].frame == original)
        #expect(recorder.visibleKinds.allSatisfy { $0 != .success })
    }

    /// The real Saved Layouts fallback: the Last run row's Apply for an automatic run calls
    /// `DisplayTriggerRuntime.applyNow` (DisplayTriggerCard). It works with no pill under Never.
    @Test func suppressedAutomaticOfferAppliesFromSavedLayoutsLastRun() async throws {
        let f = try SavedLayoutActionFixture(); defer { f.close() }
        let recorder = PillRecorder(f.model)
        f.model.updateConfiguration { $0.resultPills = .never }
        let applier = try #require(f.model.savedLayoutApplier); applier.observesKeyboard = false
        let runtime = try #require(f.model.displayTriggerRuntime)
        let file = f.url.lastPathComponent
        let fingerprint = DisplayFingerprint(uuid: "other", vendor: 2, model: 2, serial: 2, builtIn: false,
                                             name: "Studio", frame: f.other.frame)
        // Capture values, not the fixture: the runtime belongs to the fixture's model.
        let live = [LiveDisplay(id: f.other.id, fingerprint: fingerprint)]
        let document = f.document
        runtime.liveDisplays = { live }
        runtime.loadLayout = { _ in document }
        // The offer as the runtime publishes it: the run first, then the notice.
        runtime.runs[file] = SavedLayoutRun(layoutName: f.document.name, date: .distantPast, displayID: f.other.id,
                                            result: .init(), declared: .offered)
        runtime.notice(.init(title: "Writing · Apply?", kind: .warning, displayID: f.other.id,
                             actions: [.init(title: "Apply", accessibilityLabel: "Apply the Saved Layout now") {}]))
        #expect(recorder.visibleKinds.isEmpty)
        #expect(f.model.lastActionFeedback?.actions.map(\.title) == ["Apply"])
        #expect(runtime.runs[file]?.status == .offered, "Saved Layouts shows the offer in Last run")
        let original = f.system.windows[0].frame
        runtime.applyNow(file)
        try await waitForSavedLayoutState("Last run Apply did not finish.", timeout: .seconds(5)) {
            runtime.runs[file]?.status == .applied && !applier.isBusy
        }
        #expect(f.system.windows[0].frame != original, "Apply from Last run moved the window")
        #expect(recorder.visibleKinds.isEmpty, "Never shows no pill for the result")
    }

    /// Under Only problems, a suppressed success still replaces the problem pill it follows.
    @Test func suppressedSuccessHidesTheActionPillItReplaces() {
        let (model, recorder) = model(.problemsOnly)
        defer { model.shutdown() }
        model.presentActionResult(succeeded: false, feedback: feedback(.failure), displayID: nil)
        #expect(recorder.visibleKinds == [.failure])
        model.presentActionResult(succeeded: true, feedback: feedback(.success), displayID: nil)
        #expect(recorder.visibleKinds == [])
        #expect(model.lastActionFeedback == feedback(.success))
    }

    @Test func suppressedAutomaticSuccessHidesOnlyItsDisplaysPill() throws {
        let system = FakeAppWindowSystem()
        let second = DisplaySnapshot(id: DisplayID(rawValue: "second"),
            frame: BTRect(x: 12000, y: 0, width: 1000, height: 800),
            visibleFrame: BTRect(x: 12000, y: 0, width: 1000, height: 800))
        system.availableDisplays.append(second)
        let (model, recorder) = model(.problemsOnly, system: system)
        defer { model.shutdown() }
        let runtime = try #require(model.displayTriggerRuntime)
        runtime.notice(.init(title: "Apply cancelled", kind: .warning, displayID: system.mainDisplay.id, actions: []))
        runtime.notice(.init(title: "Couldn’t apply layout", kind: .failure, displayID: second.id, actions: []))
        #expect(recorder.visibleKinds.count == 2)
        runtime.notice(.init(title: "Desk applied", kind: .success, displayID: system.mainDisplay.id, actions: []))
        #expect(recorder.visibleKinds == [.failure], "Only the main display's pill is replaced")
        #expect(model.lastActionFeedback?.message == "Desk applied")
    }
}
