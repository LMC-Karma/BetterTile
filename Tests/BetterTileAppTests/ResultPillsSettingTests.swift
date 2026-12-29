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
    override var isVisible: Bool { presented }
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
    @Test(arguments: ResultPillVisibility.allCases, [SetupProgress.Operation.save, .restore])
    func setupIsIndependentOfResultPills(_ preference: ResultPillVisibility, _ operation: SetupProgress.Operation) throws {
        let system = FakeAppWindowSystem()
        let display = system.mainDisplay.id
        let (model, recorder) = model(preference, system: system)
        defer { model.shutdown() }
        model.presentProgress("Checking Desktop 1…", detail: "Press Escape to stop.", displayID: display,
                              setup: .init(operation: operation, desktop: 1, total: 4))
        let panel = try #require(recorder.pills.first?.panel)
        let view = try #require(panel.contentView as? SetupProgressView)
        #expect(panel.presented)
        model.updateConfiguration { $0.resultPills = .never }
        #expect(panel.presented && panel.contentView === view)
        model.presentActionResult(succeeded: true, successMessage: "Done", displayID: display, finishingSetup: operation)
        #expect(view.completed && panel.presented && panel.contentView === view)
        #expect(model.lastActionFeedback?.message == "Done")
        model.updateConfiguration { $0.resultPills = .problemsOnly }
        #expect(panel.presented && panel.contentView === view)
        model.presentActionResult(succeeded: true, displayID: display)
        #expect(!panel.presented)
    }

    @Test(arguments: ResultPillVisibility.allCases)
    func anIncompleteRestoreShowsItsOwnResult(_ preference: ResultPillVisibility) throws {
        let system = FakeAppWindowSystem()
        let (model, recorder) = model(preference, system: system)
        defer { model.shutdown() }
        let display = system.mainDisplay.id
        model.presentProgress("Opening Mail…", detail: "Press Escape to stop.", displayID: display,
                              setup: .init(operation: .restore))
        let panel = try #require(recorder.pills.first?.panel)
        let view = try #require(panel.contentView as? SetupProgressView)
        let details = ResultPillAction(title: "Details", accessibilityLabel: "Show details") {}
        let issue = SetupIssue(operation: .restore, reason: "A window is missing.",
                               missedApplications: [("com.example.Mail", "Mail")], details: details)
        let result = ResultPillFeedback.layoutResult(title: "Restore incomplete", detail: nil, kind: .warning, actions: [])
        model.presentActionResult(succeeded: true, feedback: result, displayID: display, setupIssue: issue)
        model.updateConfiguration { $0.resultPills = .never }
        #expect(panel.presented && panel.contentView === view && !view.completed)
        #expect(view.issueView?.summary.stringValue == "Mail")
        #expect(model.lastActionFeedback == result)
    }

    @Test func aFastSaveCanConfirmEvenWhenResultPillsAreOff() throws {
        let system = FakeAppWindowSystem()
        let (model, recorder) = model(.never, system: system)
        defer { model.shutdown() }
        model.presentActionResult(succeeded: true, successMessage: "Setup saved. 2 desktops.",
                                  displayID: system.mainDisplay.id, finishingSetup: .save)
        let panel = try #require(recorder.pills.first?.panel)
        let view = try #require(panel.contentView as? SetupProgressView)
        #expect(panel.presented && view.completed)
        #expect(view.titleLabel.stringValue == "Setup saved")
    }

    private func model(_ value: ResultPillVisibility, system: FakeAppWindowSystem = FakeAppWindowSystem())
        -> (BetterTileModel, PillRecorder) {
        _ = NSApplication.shared
        let model = makeModel(system: system)
        let recorder = PillRecorder(model)
        model.updateConfiguration { $0.resultPills = value }
        return (model, recorder)
    }

    @Test func stepsOfALongerCommandShowNoResult() {
        let (model, recorder) = model(.always)
        defer { model.shutdown() }
        model.silencesStepResults = true
        model.presentActionResult(succeeded: true, displayID: nil)
        #expect(recorder.visibleKinds.isEmpty)
        model.silencesStepResults = false
        model.presentActionResult(succeeded: true, displayID: nil)
        #expect(recorder.visibleKinds == [.success])
    }

    /// The user unplugs the display during a Save.
    @Test func aResultForADisplayThatIsGoneEndsTheNotice() {
        let system = FakeAppWindowSystem()
        let side = DisplaySnapshot(id: DisplayID(rawValue: "side"),
            frame: BTRect(x: -1000, y: 0, width: 1000, height: 800),
            visibleFrame: BTRect(x: -1000, y: 0, width: 960, height: 800))
        system.availableDisplays.append(side)
        let (model, recorder) = model(.always, system: system)
        defer { model.shutdown() }
        model.presentProgress("Checking Desktop 1…", detail: "Press Escape to stop.", displayID: side.id,
                              setup: SetupProgress(operation: .save))
        #expect(recorder.visibleKinds == [.success])
        system.availableDisplays.removeLast()
        model.presentActionResult(succeeded: false, error: "A display was disconnected.", displayID: side.id)
        #expect(recorder.visibleKinds.isEmpty)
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

}
