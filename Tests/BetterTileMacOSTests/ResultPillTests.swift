import AppKit
import Testing
import BetterTileTestSupport
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor
@Test(.macOSTestApplication, arguments: [false, true])
func resultPillIgnoresPreviousDismissalCompletion(hideBetweenResults: Bool) {
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel)
    defer { controller.hide() }
    let display = DisplaySnapshot(
        id: DisplayID(rawValue: "main"),
        frame: BTRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: BTRect(x: 0, y: 24, width: 1440, height: 840)
    )

    controller.show(.success(), on: display)
    let finishPreviousDismissal = controller.dismissalCompletion()
    if hideBetweenResults { controller.hide() }
    controller.show(.failure("No eligible focused window."), on: display)
    #expect(panel.isPresented)

    // An AppKit completion can arrive after its dismissal task was cancelled.
    finishPreviousDismissal()
    #expect(panel.isPresented)

    controller.dismissalCompletion()()
    #expect(!panel.isPresented)
}

@MainActor
private final class ResultPillTestPanel: NSPanel {
    private(set) var isPresented = false

    override func orderFrontRegardless() { isPresented = true }
    override func orderOut(_ sender: Any?) { isPresented = false }
}

@Test(.macOSTestApplication) func genericFailureTitlesCarryTheReasonAsDetail() {
    let reason = "Brave and Preview cannot fit beside each other at their minimum sizes."
    let feedback = ResultPillFeedback.failure(reason)
    #expect(feedback.message == "Can’t fit this layout")
    #expect(feedback.detail == reason)
    #expect(feedback.dismissDelay >= 3)
    // A title that already says what to do needs no detail.
    #expect(ResultPillFeedback.failure("No eligible focused window.").detail == nil)
    let display = DisplaySnapshot(id: DisplayID(rawValue: "pill"), frame: BTRect(x: 0, y: 0, width: 1920, height: 1080),
                                  visibleFrame: BTRect(x: 0, y: 0, width: 1920, height: 1050))
    #expect(ResultPillLayout.frame(for: feedback, on: display).size.height > 40)
}

/// Titles absorb the shortening, so the sentence around them always stays
/// visible within the detail's two lines on the widest pill.
@MainActor
@Test(.macOSTestApplication, arguments: [
    "Quarterly planning notes and follow-up actions for the platform team – Google Docs – Brave",
    "四半期計画のメモとプラットフォームチームのフォローアップ項目一覧表と予算レビュー資料",
    "📊📈📉🗂️📁📂🗃️🗄️📋📌📍📎🖇️📏📐✂️🗒️🗓️📆📅📇🧾📑🔖🏷️💼📒📓📔📕📗📘📙📚",
    "Budget 2027 予算レビュー 📊 – 프로젝트 계획서 및 후속 조치 항목 – Numbers",
])
func resultPillDetailShortensTitlesToKeepItsSentence(title: String) {
    let ending = " stays floating: drop it on a pane to swap, or switch this desktop to Tabbed."
    let detail = ResultPillLayout.detail(naming: [title, title]) { titles in
        "Adaptive manages up to six windows. “\(titles.joined(separator: "” and “"))”\(ending)"
    }
    #expect(detail.hasSuffix(ending))
    #expect(detail.contains("“\(title.prefix(3))"), "\(detail)")
    #expect(detail.contains("…"))
    #expect(ResultPillLayout.detailFits(detail), "\(detail)")

    // The pill's own label shows the whole detail without truncating it.
    let label = NSTextField(labelWithString: detail)
    ResultPillController.configureDetailLabel(label)
    let bounds = NSRect(x: 0, y: 0, width: ResultPillLayout.maximumDetailWidth - ResultPillLayout.detailChrome,
                        height: 1000)
    let shown = label.cell?.cellSize(forBounds: bounds).height ?? 0
    label.maximumNumberOfLines = 0
    let needed = label.cell?.cellSize(forBounds: bounds).height ?? 0
    #expect(needed > 0)
    #expect(needed <= shown, "\(detail)")
}

// MARK: - Result pill buttons

@MainActor
private func layoutPillDisplay() -> DisplaySnapshot {
    DisplaySnapshot(id: DisplayID(rawValue: "pill"), frame: BTRect(x: 0, y: 0, width: 1920, height: 1080),
                    visibleFrame: BTRect(x: 0, y: 0, width: 1920, height: 1050))
}

@MainActor private final class PillLog { var entries: [String] = [] }

private func pillActions() -> [ResultPillAction] {
    [ResultPillAction(title: "Undo", accessibilityLabel: "Undo the last Saved Layout") {},
     ResultPillAction(title: "Details", accessibilityLabel: "Show Saved Layout details in Settings") {}]
}

@MainActor @Test(.macOSTestApplication) func pillAcceptsThePointerOnlyWhileItHasButtons() {
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel)
    defer { controller.hide() }
    let display = layoutPillDisplay()
    controller.show(.success(), on: display)
    #expect(panel.ignoresMouseEvents)
    controller.show(.layoutResult(title: "Desk applied", detail: "3 placed", kind: .success, actions: pillActions()), on: display)
    #expect(!panel.ignoresMouseEvents)
    controller.show(.failure("No eligible focused window."), on: display)
    #expect(panel.ignoresMouseEvents)
}

@MainActor @Test(.macOSTestApplication, .macOSUI) func pressingAPillButtonRunsItsActionAndHidesThePill() throws {
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel)
    defer { controller.hide() }
    let log = PillLog()
    let actions = [ResultPillAction(title: "Undo", accessibilityLabel: "Undo") { log.entries.append("undo") },
                   ResultPillAction(title: "Details", accessibilityLabel: "Details") { log.entries.append("details") }]
    controller.show(.layoutResult(title: "Desk applied", detail: "3 placed", kind: .success, actions: actions),
                    on: layoutPillDisplay())
    func buttons(in view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
    }
    let found = buttons(in: try #require(panel.contentView))
    #expect(found.map(\.title) == ["Undo", "Details"])
    #expect(found.map { $0.accessibilityLabel() } == ["Undo", "Details"])
    try performNativeClick(found[1])
    #expect(log.entries == ["details"])
    #expect(!panel.isPresented)
}

@MainActor @Test(.macOSTestApplication) func aPointerHitOnAPillButtonReachesTheButton() throws {
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel)
    defer { controller.hide() }
    controller.show(.layoutResult(title: "Desk applied", detail: "3 placed", kind: .success, actions: pillActions()),
                    on: layoutPillDisplay())
    let content = try #require(panel.contentView as? ResultPillContentView)
    content.layoutSubtreeIfNeeded()
    func buttons(in view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
    }
    let found = buttons(in: content)
    #expect(found.count == 2)
    #expect(!panel.ignoresMouseEvents)
    #expect(content.acceptsFirstMouse(for: nil))
    for button in found {
        #expect(button.acceptsFirstMouse(for: nil))
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: content)
        #expect(content.hitTest(content.convert(center, to: content.superview)) === button)
    }
    // Outside the buttons, and on a pill without buttons, the pill still lets clicks through.
    #expect(content.hitTest(NSPoint(x: -5, y: -5)) == nil)
    controller.show(.success(), on: layoutPillDisplay())
    #expect(content.hitTest(NSPoint(x: 5, y: 5)) == nil)
}

