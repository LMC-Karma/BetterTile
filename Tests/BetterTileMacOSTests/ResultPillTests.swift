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
final class ResultPillTestPanel: NSPanel {
    private(set) var isPresented = false
    private(set) var orders = 0
    private(set) var closes = 0
    override func close() { closes += 1; isPresented = false }

    override var isVisible: Bool { isPresented }
    override func orderFrontRegardless() { isPresented = true; orders += 1 }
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

/// The desktops change while a longer command runs. Its notice stays, below every title bar. A result belongs to one desktop.
@MainActor @Test(.macOSTestApplication) func aNoticeStaysWhileTheDesktopsChange() {
    let area = BTRect(x: 100, y: 30, width: 1400, height: 900)
    let progress = ResultPillFeedback.progress("Restoring Desktop 2…", detail: "Press Escape to stop.")
    #expect(ResultPillLayout.frame(for: progress, in: area).maxY == area.maxY - 24)
    #expect(ResultPillLayout.frame(for: .success("Setup restored"), in: area).minY == area.minY + 24)
    let panel = ResultPillTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    let controller = ResultPillController(panel: panel)
    defer { controller.hide() }
    controller.show(progress, in: area)
    #expect(panel.collectionBehavior.contains(.canJoinAllSpaces) && panel.ignoresMouseEvents)
    controller.show(.success("Setup restored"), in: area)
    #expect(panel.collectionBehavior.contains(.moveToActiveSpace) && !panel.collectionBehavior.contains(.canJoinAllSpaces))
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

// MARK: - Workspace Save and Restore progress

private func setupProgress(_ operation: SetupProgress.Operation, message: String? = nil,
                           detail: String = "Press Escape to stop.", desktop: Int? = 3,
                           total: Int? = 8) -> ResultPillFeedback {
    let step = message ?? "\(operation == .save ? "Checking" : "Restoring") Desktop \(desktop ?? 3)…"
    return .progress(step, detail: detail, setup: SetupProgress(operation: operation, desktop: desktop, total: total))
}

/// A result's pending dismissal must not end a later Save or Restore.
@MainActor @Test(.macOSTestApplication) func setupProgressStaysUntilItIsReplacedAndTheSmallCardLetsClicksThrough() async throws {
    let clock = ManualClock()
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, clock: clock.clock, reduceMotion: { true })
    defer { controller.hide() }
    let display = layoutPillDisplay()
    controller.overlayAppearance = OverlayAppearance(useLiquidGlass: false)
    controller.show(.layoutResult(title: "Desk applied", detail: "3 placed", kind: .success, actions: pillActions()),
                    on: display)
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))

    controller.show(setupProgress(.save), on: display)
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    #expect(clock.pendingSleepCount == 0)
    #expect(panel.contentView is SetupProgressView)
    #expect(panel.isPresented && panel.ignoresMouseEvents)
    #expect(panel.collectionBehavior.contains(.canJoinAllSpaces) && panel.collectionBehavior.contains(.stationary))
    #expect(!panel.collectionBehavior.contains(.moveToActiveSpace))

    // Apply and Undo progress keeps its safety deadline.
    controller.show(.progress("Applying Desk…", detail: "Press Escape to stop."), on: display)
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
    #expect(clock.nextSleepDeadline == clock.now.advanced(by: .seconds(120)))
}

@MainActor @Test(.macOSTestApplication) func setupProgressNamesTheCommandAndCountsOnlyKnownDesktops() throws {
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, reduceMotion: { true })
    defer { controller.hide() }
    controller.overlayAppearance = OverlayAppearance(useLiquidGlass: false)
    func shown(_ feedback: ResultPillFeedback) throws -> SetupProgressView {
        controller.show(feedback, on: layoutPillDisplay())
        return try #require(panel.contentView as? SetupProgressView)
    }
    var view = try shown(setupProgress(.save, desktop: 1))
    #expect(view.titleLabel.stringValue == "Saving your setup")
    #expect(!view.statusLabel.isHidden && view.statusLabel.stringValue == "Desktop 1 of 8")
    #expect(view.detailLabel.stringValue == "Press Escape to stop.")

    view = try shown(setupProgress(.restore, detail: "BetterTile goes on by itself."))
    #expect(view.titleLabel.stringValue == "Restoring your setup")
    #expect(view.statusLabel.stringValue == "Desktop 3 of 8")
    #expect(view.detailLabel.stringValue == "BetterTile goes on by itself.")

    // A workspace name or display adds context. The desktop number still appears only once.
    view = try shown(setupProgress(.restore, message: "Restoring Display 2 — Design · Desktop 3…"))
    #expect(view.statusLabel.stringValue == "Desktop 3 of 8\nDisplay 2 — Design")
    view = try shown(setupProgress(.save, message: "Checking Display 1 — Desktop 3…"))
    #expect(view.statusLabel.stringValue == "Desktop 3 of 8\nDisplay 1")

    // A step that is not the plain desktop announcement, such as a wait, still says why.
    let wait = "Waiting because a password field is active…"
    view = try shown(setupProgress(.restore, message: wait))
    #expect(view.statusLabel.stringValue.contains(wait))

    // An unknown position or total shows no count, also not the one from the step before.
    let unknown: [(desktop: Int?, total: Int?)] = [(nil, 8), (3, nil), (nil, nil)]
    for count in unknown {
        _ = try shown(setupProgress(.restore))
        view = try shown(setupProgress(.restore, message: "Checking the saved setup…",
                                       desktop: count.desktop, total: count.total))
        #expect(view.statusLabel.isHidden || !view.statusLabel.stringValue.contains(" of "),
                "\(view.statusLabel.stringValue)")
    }
}

/// A layer off screen drops its animations at the next commit, so one outer transaction holds them.
@MainActor @Test(.macOSTestApplication) func setupArrowsTurnOnlyWhileSetupRunsAndMotionIsAllowed() throws {
    CATransaction.begin()
    defer { CATransaction.commit() }
    var reducesMotion = true
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, reduceMotion: { reducesMotion })
    defer { controller.hide() }
    func show(_ feedback: ResultPillFeedback) { controller.show(feedback, on: layoutPillDisplay()) }
    func arrows() throws -> CAShapeLayer { try #require(panel.contentView as? SetupProgressView).arrows }
    let key = "SetupProgressTurn"

    show(setupProgress(.save))
    #expect(try arrows().animation(forKey: key) == nil)
    controller.hide()

    reducesMotion = false
    show(setupProgress(.save, desktop: 1))
    let turn = try #require(try arrows().animation(forKey: key) as? CABasicAnimation)
    #expect(turn.keyPath?.hasPrefix("transform.rotation") == true)
    #expect(turn.repeatCount == .infinity || turn.repeatDuration == .infinity)
    // The next step must not start the turn again, which would make the arrows jump.
    show(setupProgress(.save, desktop: 2))
    #expect(try arrows().animation(forKey: key) === turn)

    let hidden = try arrows()
    controller.hide()
    #expect(hidden.animation(forKey: key) == nil)

    show(setupProgress(.restore))
    let replaced = try arrows()
    #expect(replaced.animation(forKey: key) != nil)
    show(.success("Setup restored"))
    #expect(replaced.animation(forKey: key) == nil)

    // The user can turn on Reduce Motion while the command runs.
    show(setupProgress(.restore))
    #expect(try arrows().animation(forKey: key) != nil)
    reducesMotion = true
    show(setupProgress(.restore, desktop: 4))
    #expect(try arrows().animation(forKey: key) == nil)
}

@MainActor @Test(.macOSTestApplication) func onlySetupProgressIsCentredAndOtherPillsReturnAfterIt() throws {
    let mainFrame = try #require(NSScreen.screens.first?.frame)
    let display = DisplaySnapshot(id: DisplayID(rawValue: "pill"), frame: BTRect(x: 0, y: 0, width: 1920, height: 1080),
                                  visibleFrame: BTRect(x: 100, y: 30, width: 1400, height: 900))
    let visible = CoordinateConverter.toAppKit(display.visibleFrame, mainScreenFrame: mainFrame)
    let panel = ResultPillTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: true)
    let controller = ResultPillController(panel: panel, reduceMotion: { true })
    defer { controller.hide() }
    let solid = OverlayAppearance(useLiquidGlass: false)
    controller.overlayAppearance = solid

    controller.show(setupProgress(.save), on: display)
    #expect((panel.contentView as? SetupProgressView)?.overlayAppearance == solid)
    #expect(abs(panel.frame.midX - visible.midX) <= 1)
    #expect(abs(panel.frame.midY - visible.midY) <= 1)

    controller.show(.progress("Applying Desk…", detail: "Press Escape to stop."), on: display)
    #expect(panel.contentView is ResultPillContentView)
    // AppKit counts up from the bottom. Apply stays below the windows' title bars.
    #expect(abs(panel.frame.minY - (visible.minY + 24)) <= 1)

    // A setting that changes during setup also reaches the pill that returns.
    controller.show(setupProgress(.restore), on: display)
    let changed = OverlayAppearance(strength: 1)
    controller.overlayAppearance = changed
    #expect((panel.contentView as? SetupProgressView)?.overlayAppearance == changed)
    controller.show(.layoutResult(title: "Setup restored", detail: "1 window left out", kind: .warning,
                                  actions: pillActions()), on: display)
    let pill = try #require(panel.contentView as? ResultPillContentView)
    #expect(pill.overlayAppearance == changed)
    #expect(!panel.ignoresMouseEvents)
    #expect(panel.collectionBehavior.contains(.moveToActiveSpace))
    func buttons(in view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
    }
    #expect(buttons(in: pill).map(\.title) == ["Undo", "Details"])
}

@MainActor @Test(.macOSTestApplication, arguments: [SetupProgress.Operation.save, .restore], [false, true])
func setupSuccessStraightensBothArrowsIntoACheck(_ operation: SetupProgress.Operation, _ reduced: Bool) throws {
    CATransaction.begin()
    defer { CATransaction.commit() }
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, reduceMotion: { reduced })
    defer { controller.hide() }
    let area = layoutPillDisplay().visibleFrame
    controller.show(setupProgress(operation), in: area)
    let view = try #require(panel.contentView as? SetupProgressView)
    let ignoresClicks = panel.ignoresMouseEvents
    let symbol = try #require(view.arrows.path)
    let startInk = try #require(view.arrows.strokeColor)
    let frame = panel.frame
    let saved = operation == .save
    controller.show(.success(saved ? "Setup saved. 8 desktops." : "Setup restored on 8 desktops."),
                    in: area, finishingSetup: operation)
    #expect(panel.contentView === view && panel.frame == frame && panel.ignoresMouseEvents == ignoresClicks)
    #expect(view.completed && view.detailLabel.isHidden)
    #expect(view.titleLabel.stringValue == (saved ? "Setup saved" : "Setup restored"))
    #expect(view.statusLabel.stringValue == "8 desktops.")
    #expect(view.arrows.animation(forKey: "SetupProgressTurn") == nil)
    let mark = try #require(view.arrows.path)
    #expect(symbol != mark)
    #expect(mark.boundingBoxOfPath == CGRect(x: 8, y: 13, width: 32, height: 22))
    let finish = view.arrows.animation(forKey: "SetupProgressFinish") as? CAAnimationGroup
    if reduced {
        #expect(finish == nil)
    } else {
        let tint = try #require(finish?.animations?.compactMap { $0 as? CABasicAnimation }
            .first { $0.keyPath == "strokeColor" })
        #expect(tint.fromValue != nil && tint.toValue != nil)
        #expect((view.arrows.strokeColor == startInk) == saved)
        let path = try #require(finish?.animations?.compactMap { $0 as? CAKeyframeAnimation }
            .first { $0.keyPath == "path" })
        let shapes = try #require(path.values as? [CGPath])
        #expect(shapes.first == symbol && shapes.last == mark)
        var types: [[CGPathElementType]] = []
        for shape in shapes {
            var elements: [CGPathElementType] = []
            shape.applyWithBlock { elements.append($0.pointee.type) }
            types.append(elements)
        }
        #expect(types.allSatisfy { $0 == types.first })
    }
    let finishOldDismissal = controller.dismissalCompletion()
    controller.show(setupProgress(saved ? .restore : .save), in: area)
    finishOldDismissal()
    #expect(panel.isPresented && !view.completed && !view.detailLabel.isHidden)
    #expect(view.arrows.path == symbol)
    #expect(view.arrows.animation(forKey: "SetupProgressFinish") == nil)
    #expect((view.arrows.animation(forKey: "SetupProgressTurn") == nil) == reduced)
}

@MainActor @Test(.macOSTestApplication, arguments: ["warning", "failed", "other command", "cancelled"])
func anIncompleteSetupNeverShowsTheCheckmark(_ reason: String) throws {
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, reduceMotion: { true })
    defer { controller.hide() }
    let area = layoutPillDisplay().visibleFrame
    controller.show(setupProgress(.restore), in: area)
    let view = try #require(panel.contentView as? SetupProgressView)
    switch reason {
    case "warning":
        controller.show(.layoutResult(title: "Setup restored", detail: "One window stayed put.",
                                      kind: .warning, actions: pillActions()), in: area, finishingSetup: .restore)
        #expect(!panel.ignoresMouseEvents)
    case "failed": controller.show(.failure("Nothing was restored."), in: area, finishingSetup: .restore)
    case "other command": controller.show(.success("Setup saved."), in: area, finishingSetup: .save)
    default: controller.hide()
    }
    #expect(!view.completed && view.arrows.animationKeys()?.isEmpty != false)
    #expect(panel.contentView is ResultPillContentView)
}

/// A shape can have the right path and animations yet sit behind the opaque backing plate.
@MainActor @Test(.macOSTestApplication, .macOSUI)
func setupSymbolsAreVisibleAboveTheBackingPlate() throws {
    let panel = ResultPillTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: true)
    panel.appearance = NSAppearance(named: .darkAqua)
    let controller = ResultPillController(panel: panel, reduceMotion: { true })
    defer { controller.hide() }
    controller.overlayAppearance = OverlayAppearance(useLiquidGlass: false)
    let area = layoutPillDisplay().visibleFrame
    controller.show(setupProgress(.restore), in: area)
    let view = try #require(panel.contentView as? SetupProgressView)
    func visibleInk() throws -> Int {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let rect = view.arrows.frame
        let width = Int(rect.width), height = Int(rect.height)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: -rect.minX, y: -rect.minY)
        view.layer?.render(in: context)
        let rgba = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Both the blue arrows and the green check have more green and blue than red.
        return stride(from: 0, to: width * height * 4, by: 4).count { i in
            Int(rgba[i + 1]) - Int(rgba[i]) > 40 && Int(rgba[i + 2]) - Int(rgba[i]) > 40
        }
    }
    #expect(try visibleInk() > 50)
    controller.show(.success("Setup restored on 8 desktops."), in: area, finishingSetup: .restore)
    #expect(try visibleInk() > 50)
}

@MainActor @Test(.macOSTestApplication, arguments: [false, true])
func theCheckPreservesTheResultUnlessAnotherCommandStarts(_ replaced: Bool) async throws {
    let clock = ManualClock()
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, clock: clock.clock, reduceMotion: { true })
    defer { controller.hide() }
    controller.overlayAppearance = OverlayAppearance(useLiquidGlass: false)
    let area = layoutPillDisplay().visibleFrame
    controller.show(setupProgress(.save), in: area)
    let result = ResultPillFeedback.layoutResult(title: "Setup saved.", detail: "2 displays", kind: .success,
                                                  actions: pillActions())
    controller.show(result, in: area, finishingSetup: .save)
    let view = try #require(panel.contentView as? SetupProgressView)
    #expect(view.completed && panel.ignoresMouseEvents)
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
    if replaced { controller.show(setupProgress(.restore), in: area) }
    clock.advance(by: .milliseconds(1_160))
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    if replaced {
        #expect(panel.contentView === view && panel.ignoresMouseEvents && !view.completed)
        #expect(view.titleLabel.stringValue == "Restoring your setup")
    } else {
        try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(20)))
        #expect(panel.contentView is ResultPillContentView && !panel.ignoresMouseEvents)
    }
}

private func appsProgress(_ operation: SetupProgress.Operation = .restore,
                          desktop: Int = 1, apps: [String] = ["mail", "notes"],
                          active: String? = nil, opening: Bool = false, waiting: Bool = false) -> ResultPillFeedback {
    let setup = SetupProgress(operation: operation, desktop: desktop, total: 4, applications: apps,
                              activeApplication: active, isOpeningApplication: opening, isWaitingForUser: waiting)
    let step = waiting ? "Waiting while you type or click…" : "\(operation == .save ? "Checking" : "Restoring") Desktop \(desktop)…"
    return .progress(step, detail: "Press Escape to stop.", setup: setup)
}

/// Activation can move to another app as a desktop comes into view. No icon, a busy app,
/// the next desktop and the trip home must keep the same panel and the same turn.
@MainActor @Test(.macOSTestApplication, arguments: [SetupProgress.Operation.save, .restore])
func theSetupBackdropKeepsItsPlaceAndMotionThroughoutASwitch(_ operation: SetupProgress.Operation) throws {
    CATransaction.begin()
    defer { CATransaction.commit() }
    let panel = ResultPillTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: true)
    let controller = ResultPillController(panel: panel, reduceMotion: { false }, displayOptions: { (false, false) })
    defer { controller.hide() }
    let area = layoutPillDisplay().visibleFrame
    let travel = ResultPillFeedback.progress("Checking desktops…", detail: "Press Escape to stop.",
                                            setup: .init(operation: operation))
    controller.show(travel, in: area)
    let view = try #require(panel.contentView as? SetupProgressView)
    view.layoutSubtreeIfNeeded()
    let frame = panel.frame, point = view.arrows.position
    let turn = try #require(view.arrows.animation(forKey: "SetupProgressTurn"))
    #expect(!panel.hidesOnDeactivate && !panel.hasShadow)
    #expect(view.detailLabel.stringValue == "Press Escape to stop.")
    #expect(panel.animationBehavior == .none)
    for next in [appsProgress(operation), appsProgress(operation, active: "mail"),
                 appsProgress(operation, desktop: 2, apps: []), appsProgress(operation, desktop: 3),
                 travel, appsProgress(operation, desktop: 4, apps: ["mail"]), travel] {
        controller.show(next, in: area)
        view.layoutSubtreeIfNeeded()
        #expect(panel.frame == frame && frame.width == area.size.width && frame.height == area.size.height)
        #expect(view.arrows.position == point && view.arrows.animation(forKey: "SetupProgressTurn") === turn)
        #expect(panel.contentView === view && !panel.ignoresMouseEvents && panel.orders == 1)
    }
}

@MainActor @Test(.macOSTestApplication)
func setupRevealsWindowsWithoutClickingAnythingBehindTheBackdrop() throws {
    let panel = ResultPillTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    let controller = ResultPillController(panel: panel, reduceMotion: { false }, displayOptions: { (false, false) })
    defer { controller.hide() }
    let area = layoutPillDisplay().visibleFrame
    controller.show(appsProgress(), in: area)
    let view = try #require(panel.contentView as? SetupProgressView)
    view.layoutSubtreeIfNeeded()
    let turn = try #require(view.arrows.animation(forKey: "SetupProgressTurn"))
    #expect(!panel.ignoresMouseEvents && view.hitTest(CGPoint(x: 20, y: 40)) === view)
    let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    view.mouseDown(with: click)
    controller.show(appsProgress(desktop: 2), in: area)
    #expect(panel.ignoresMouseEvents && view.hitTest(.zero) == nil && panel.hasShadow)
    #expect(panel.frame.size == SetupProgress.cardSize && !view.detailLabel.stringValue.contains("Click"))
    #expect(view.arrows.animation(forKey: "SetupProgressTurn") === turn)
    controller.show(.success("Setup restored on 4 desktops."), in: area, finishingSetup: .restore)
    #expect(panel.frame.size == SetupProgress.cardSize && view.completed)
    controller.show(appsProgress(.save), in: area)
    #expect(panel.frame.width == area.size.width && !panel.ignoresMouseEvents)
    controller.hide()
    #expect(panel.ignoresMouseEvents && !panel.isPresented)
}

@MainActor @Test(.macOSTestApplication)
func setupKeepsTheActiveAppInABoundedRow() throws {
    let ids = ["A", "b", "A", "", "a", "C", "d", "E", "F", "g", "H", "I"]
    let item = try #require(appsProgress(apps: ids, active: "h").setup)
    #expect(item.applications == ["A", "b", "C", "d", "E", "F", "g", "H", "I"])
    #expect(item.activeApplication == "H")
    #expect(SetupApplicationStrip.visible(item) == ["A", "b", "C", "d", "E", "H"])
    let row = SetupApplicationStrip(load: nil)
    row.update(item, newDesktop: false, animated: false)
    #expect(row.overflow == 3 && row.current.sublayers?.count == 7)
    #expect(row.current.sublayers?[5].borderWidth == 1.8)
    let unknown = try #require(appsProgress(apps: ids, active: "other").setup)
    #expect(unknown.activeApplication == nil)
    #expect(SetupApplicationStrip.visible(unknown).last == "F")
}

@MainActor @Test(.macOSTestApplication, arguments: [true, false])
func setupShowsMissedAppsAndDetailsInTheSamePanel(_ hasProgress: Bool) throws {
    let panel = ResultPillTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    let controller = ResultPillController(panel: panel, reduceMotion: { false }, displayOptions: { (false, false) })
    defer { controller.hide() }
    let display = layoutPillDisplay()
    let log = PillLog()
    let details = ResultPillAction(title: "Details", accessibilityLabel: "Show Details") { log.entries.append("details") }
    let issue = SetupIssue(operation: .restore, reason: "Some windows are missing.",
                           missedApplications: [("com.example.Notes", "Notes"), ("com.example.Mail", "Mail")], details: details)
    if hasProgress {
        controller.show(appsProgress(), on: display)
        #expect(abs(panel.frame.height - display.frame.size.height) < 0.5)
    }
    let first = panel.contentView
    controller.show(.failure(title: "Restore incomplete", detail: issue.reason), in: display.visibleFrame, setupIssue: issue)
    let view = try #require(panel.contentView as? SetupProgressView)
    view.layoutSubtreeIfNeeded()
    let result = try #require(view.issueView)
    #expect(!view.completed && !panel.ignoresMouseEvents)
    #expect(!hasProgress || view === first)
    #expect(!view.showsBackdrop && panel.orders == 1)
    #expect(panel.frame.size == SetupProgress.cardSize)
    #expect(view.arrows.animationKeys()?.isEmpty != false)
    #expect(result.summary.stringValue == "Notes · Mail")
    #expect(result.strip.identifiers == ["com.example.Notes", "com.example.Mail"])
    #expect(result.details.frame.maxY < result.summary.frame.minY)
    #expect(view.hitTest(.init(x: result.details.frame.midX, y: result.details.frame.midY)) === result.details)
    result.details.performClick(nil)
    #expect(log.entries == ["details"])
    #expect(!panel.isPresented && panel.ignoresMouseEvents && view.issueView == nil)
}

@MainActor @Test(.macOSTestApplication)
func setupKeepsTheFullDisplayThroughDockChangesAndClearsTheLastResult() throws {
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, reduceMotion: { true }, displayOptions: { (false, false) })
    defer { controller.hide() }
    let first = layoutPillDisplay()
    controller.show(appsProgress(), on: first)
    let view = try #require(panel.contentView as? SetupProgressView)
    let frame = panel.frame
    let next = DisplaySnapshot(id: first.id, frame: first.frame,
                               visibleFrame: BTRect(x: 96, y: 23, width: 1824, height: 1057))
    controller.show(appsProgress(desktop: 2, apps: []), on: next)
    #expect(panel.frame == frame && panel.orders == 1)
    let issue = SetupIssue(operation: .restore, reason: "Check your displays.", details: pillActions()[1])
    controller.show(.failure(title: "Incomplete", detail: issue.reason), in: next.visibleFrame, setupIssue: issue)
    #expect(view.issueView?.summary.stringValue == issue.reason && !view.completed)
    let oldDismissal = controller.dismissalCompletion()
    controller.show(appsProgress(.save), on: next)
    oldDismissal()
    #expect(panel.isPresented && view.issueView == nil && !view.titleLabel.isHidden && !view.completed)
    #expect(view.strip.identifiers == ["mail", "notes"])
}

@MainActor @Test(.macOSTestApplication, arguments: [SetupProgress.Operation.save, .restore], [false, true])
func setupShowsOnlyThisDesktopAndOneEarlierRow(_ operation: SetupProgress.Operation, _ reduceMotion: Bool) throws {
    CATransaction.begin()
    defer { CATransaction.commit() }
    let panel = ResultPillTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    let controller = ResultPillController(panel: panel, reduceMotion: { reduceMotion }, displayOptions: { (false, false) })
    defer { controller.hide() }
    let area = BTRect(x: -900, y: 42, width: 840, height: 690)
    controller.show(appsProgress(operation), in: area)
    let view = try #require(panel.contentView as? SetupProgressView)
    view.layoutSubtreeIfNeeded()
    #expect(view.showsAppCard && panel.frame.width == area.size.width)
    #expect(!panel.hasShadow && !panel.ignoresMouseEvents && view.hitTest(.zero) === view)
    #expect(view.statusLabel.stringValue == "Desktop 1 of 4\n2 apps")
    let strip = view.strip
    let first = strip.current
    #expect(strip.previous == nil && strip.identifiers == ["mail", "notes"])
    controller.show(appsProgress(operation, active: operation == .restore ? "mail" : nil), in: area)
    #expect(strip.current === first && strip.previous == nil)
    controller.show(appsProgress(operation, desktop: 2, apps: ["maps"]), in: area)
    view.layoutSubtreeIfNeeded()
    #expect(strip.previous === first && strip.identifiers == ["maps"])
    #expect((first.animation(forKey: "transform") == nil) == reduceMotion)
    #expect((strip.current.animation(forKey: "position.y") == nil) == reduceMotion)
    #expect(first.position.y > strip.current.position.y && first.transform.m11 < 1)
    #expect(first.sublayers?.allSatisfy { $0.borderWidth == 0 } == true)
    #expect(view.statusLabel.stringValue == "Desktop 2 of 4\n1 app")
    let second = strip.current
    controller.show(appsProgress(operation, desktop: 3, apps: ["photos"]), in: area)
    #expect(strip.previous === second && first.superlayer == nil)
    #expect(strip.layer.sublayers?.count == 2)
    // An empty desktop has no app icons from the previous desktop.
    controller.show(appsProgress(operation, desktop: 4, apps: []), in: area)
    view.layoutSubtreeIfNeeded()
    #expect(strip.previous == nil && strip.identifiers.isEmpty)
    #expect(view.statusLabel.stringValue == "Desktop 4 of 4")
    controller.show(appsProgress(operation, desktop: 3, apps: ["photos"]), in: area)
    // Desktop numbers on a second display have nothing to do with the first one.
    let other = BTRect(x: 0, y: 0, width: 1170, height: 775)
    controller.show(appsProgress(operation, desktop: 4, apps: ["mail"]), in: other)
    view.layoutSubtreeIfNeeded()
    #expect(strip.previous == nil && strip.identifiers == ["mail"])
    controller.show(.success("4 desktops"), in: other, finishingSetup: operation)
    view.layoutSubtreeIfNeeded()
    #expect(view.completed && view.showsAppCard && strip.layer.opacity == 0)
    #expect((view.arrows.animation(forKey: "SetupProgressFinish") == nil) == reduceMotion)
    controller.show(.failure("Stopped"), in: other)
    #expect(panel.hasShadow && panel.contentView is ResultPillContentView)
    #expect(strip.identifiers.isEmpty && strip.previous == nil)
}

@MainActor @Test(.macOSTestApplication)
func theSetupCardUsesLessRoomDuringQuestionsAndOnNarrowDisplays() throws {
    let panel = ResultPillTestPanel()
    var options: PopupGlass.DisplayOptions = (false, false)
    let controller = ResultPillController(panel: panel, reduceMotion: { true }, displayOptions: { options })
    defer { controller.hide() }
    let area = layoutPillDisplay().visibleFrame
    controller.show(appsProgress(), in: area)
    let view = try #require(panel.contentView as? SetupProgressView)
    try #require(view.showsAppCard)
    controller.show(appsProgress(waiting: true), in: area)
    #expect(!view.showsAppCard && panel.hasShadow && panel.frame.width < SetupProgress.cardSize.width)
    #expect(view.strip.identifiers.isEmpty && view.statusLabel.stringValue.contains("type or click"))
    controller.show(appsProgress(), in: area)
    #expect(view.showsAppCard && !view.showsBackdrop)
    for value in [(true, false), (false, true)] {
        options = value
        controller.show(appsProgress(), in: area)
        #expect(view.showsAppCard && view.strip.identifiers == ["mail", "notes"])
    }
    options = (false, false)
    controller.show(appsProgress(), in: area)
    #expect(view.showsAppCard)
    controller.overlayAppearance = OverlayAppearance(useLiquidGlass: false)
    #expect(view.showsAppCard && panel.frame.size == SetupProgress.cardSize)
    controller.overlayAppearance = .init()
    #expect(view.showsAppCard)
    controller.show(appsProgress(), in: .init(x: 0, y: 0, width: 430, height: 340))
    #expect(!view.showsAppCard && view.strip.identifiers.isEmpty)
}

@MainActor @Test(.macOSTestApplication)
func setupPanelFactoryIsOnlyAttachedToTheAppController() {
    // Check the wiring without calling the factory or ordering a real window.
    let app = ResultPillController()
    let fake = ResultPillController(panel: ResultPillTestPanel())
    #expect(app.makeSetupSession != nil)
    #expect(fake.makeSetupSession == nil)
}

@MainActor @Test(.macOSTestApplication)
func setupPanelSkipsTheLayerWithoutAFullScreenCover() {
    let panel = ResultPillTestPanel()
    var options: PopupGlass.DisplayOptions = (false, false)
    let controller = ResultPillController(panel: panel, displayOptions: { options })
    defer { controller.hide() }
    var calls = 0
    controller.makeSetupSession = { _ in calls += 1; return nil }
    let area = layoutPillDisplay().visibleFrame
    func show(in work: BTRect, waiting: Bool = false, travel: Bool = true, escape: Bool = true) {
        let setup = SetupProgress(operation: .restore, isWaitingForUser: waiting,
                                  maySwitchDesktops: travel, canStopWithEscape: escape)
        controller.show(.progress("Checking desktops…", detail: "", setup: setup), in: work)
    }
    for travel in [true, false] {
        show(in: area, travel: travel, escape: false)
        #expect(!controller.coversDesktop && panel.ignoresMouseEvents)
        controller.hide()
    }
    show(in: area, waiting: true)
    controller.hide()
    show(in: area, travel: false)
    controller.hide()
    show(in: .init(x: 0, y: 0, width: 490, height: 390))
    controller.hide()
    options = (true, false)
    show(in: area)
    controller.hide()
    options = (false, true)
    show(in: area)
    controller.hide()
    #expect(calls == 0)
    options = (false, false)
    let prior = calls
    show(in: area)
    show(in: area)
    #expect(calls == prior + 1)
    #expect(panel.isPresented && panel.ignoresMouseEvents && !controller.coversDesktop)
}

@MainActor @Test(.macOSTestApplication, .timeLimit(.minutes(1)), arguments: [true, false])
func setupPanelReleasesAStalledCoverAndKeepsTheCommandVisible(_ opening: Bool) async throws {
    let panel = ResultPillTestPanel()
    let clock = ManualClock()
    let controller = ResultPillController(panel: panel, clock: clock.clock, reduceMotion: { true },
                                          displayOptions: { (false, false) })
    defer { controller.hide() }
    let fresh = ResultPillTestPanel()
    fresh.isReleasedWhenClosed = false
    var closed = 0, opened = 0
    controller.makeSetupSession = { _ in
        opened += 1
        fresh.orderFrontRegardless()
        return SetupPanelSession(panel: fresh, verify: { true }, release: { closed += 1 })
    }
    let work = layoutPillDisplay().visibleFrame
    let step = SetupProgress(operation: .restore, applications: ["com.example.Notes"], activeApplication: "com.example.Notes",
                             isOpeningApplication: opening, maySwitchDesktops: true)
    let travel = ResultPillFeedback.progress("Restoring…", detail: "", setup: step)
    controller.show(travel, in: work)
    try #require(controller.coversDesktop && !fresh.ignoresMouseEvents)
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(3)))
    clock.advance(by: .seconds(opening ? 1 : 7))
    controller.show(travel, in: work)
    #expect(controller.coversDesktop)
    clock.advance(by: .seconds(1))
    guard await waitUntil({ closed == 1 }) else { return }
    #expect(!fresh.isPresented && !controller.coversDesktop)
    #expect(panel.isPresented && panel.ignoresMouseEvents && controller.isShowingSetup)
    controller.show(travel, in: work)
    #expect(opened == 1 && !controller.coversDesktop)
    controller.show(.success("Setup restored."), in: work, finishingSetup: .restore)
    #expect((panel.contentView as? SetupProgressView)?.completed == true)
    #expect(!controller.coversDesktop && panel.ignoresMouseEvents)
}

@MainActor @Test(.macOSTestApplication, arguments: ["click", "input", "appearance", "lost after move", "incomplete", "unavailable"])
func setupPanelHandsTheResultToTheCardWithoutCoveringAgain(_ reason: String) throws {
    let ordinary = ResultPillTestPanel(), temporary = ResultPillTestPanel()
    let controller = ResultPillController(panel: ordinary, reduceMotion: { true }, displayOptions: { (false, false) })
    defer { controller.hide() }
    var attempts = 0, closed = 0
    var attachedFrame: CGRect?
    controller.makeSetupSession = { _ in
        attempts += 1
        if reason == "unavailable" { return nil }
        temporary.orderFrontRegardless()
        return SetupPanelSession(panel: temporary, verify: {
            attachedFrame == nil || temporary.frame == attachedFrame
        }, release: { closed += 1 })
    }
    var area = layoutPillDisplay().visibleFrame
    func update(wait: Bool = false) {
        let step = SetupProgress(operation: .restore, isWaitingForUser: wait, maySwitchDesktops: true)
        controller.show(.progress("Checking desktops…", detail: "", setup: step), in: area)
    }
    update()
    if reason != "unavailable" { try #require(controller.coversDesktop && temporary.isPresented) }
    switch reason {
    case "click": (temporary.contentView as? SetupProgressView)?.revealWindows()
    case "input": update(wait: true)
    case "appearance": controller.overlayAppearance = OverlayAppearance(useLiquidGlass: false)
    case "lost after move":
        // AppKit can constrain a synthetic second display to the runner's screen.
        // Lose attachment only after the panel actually changes frame.
        attachedFrame = temporary.frame
        area.origin.x += 160
        area.size.width -= 320
        update()
    case "incomplete":
        let issue = SetupIssue(operation: .restore, reason: "Notes did not open.",
                               missedApplications: [("com.example.Notes", "Notes")], details: pillActions()[1])
        controller.show(.failure(title: "Restore incomplete", detail: issue.reason), in: area, setupIssue: issue)
    default: break
    }
    try #require(ordinary.isPresented && !temporary.isPresented && !controller.coversDesktop)
    let card = try #require(ordinary.contentView as? SetupProgressView)
    #expect(!card.fixedDuringTravel && !card.showsBackdrop)
    if reason == "incomplete" {
        #expect(!ordinary.ignoresMouseEvents && card.issueView?.summary.stringValue == "Notes")
    } else {
        #expect(ordinary.ignoresMouseEvents)
        update()
        controller.show(.success("Setup restored."), in: area, finishingSetup: .restore)
        #expect(card.completed && !card.showsBackdrop && ordinary.ignoresMouseEvents)
    }
    #expect(ordinary.frame.size == SetupProgress.cardSize)
    #expect(attempts == 1)
    #expect(closed == (reason == "unavailable" ? 0 : 1))
}

@MainActor @Test
func setupPanelRequiresAnApprovedSystemAndTwoEnabledSwitches() {
    for version in [25, 26, 27, 28] {
        for global in [true, false] {
            for local in [true, false] {
                let allowed = SetupLayerOperations.allowed(on: version, privateAPIsDisabled: global, panelLayerDisabled: local)
                #expect(allowed == ([26, 27].contains(version) && !global && !local))
            }
        }
    }
}

@MainActor @Test
func setupPanelProtectsEveryManagedSpaceAndRejectsPartialMaps() {
    let first: [String: Any] = ["Display Identifier": "Main", "Current Space": ["id64": 1],
                                "Spaces": [["id64": 1, "type": 0], ["id64": 2, "type": 4]]]
    var second: [String: Any] = ["Display Identifier": "External", "Current Space": ["id64": 3],
                                 "Spaces": [["id64": 3, "type": 0], ["id64": 9, "type": 7]]]
    #expect(SetupLayerOperations.managedIDs(from: [first, second]) == [1, 2, 3, 9])
    #expect(SetupLayerOperations.managedIDs(from: []) == nil)
    #expect(SetupLayerOperations.managedIDs(from: [first, first]) == nil)
    #expect(SetupLayerOperations.managedIDs(from: [first, [:]]) == nil)
    second["Current Space"] = ["id64": 7]
    #expect(SetupLayerOperations.managedIDs(from: [first, second]) == nil)
    second["Current Space"] = ["id64": true]
    #expect(SetupLayerOperations.managedIDs(from: [first, second]) == nil)
    second["Current Space"] = ["id64": 3]
    second["Spaces"] = [["id64": 3, "type": 0], ["id64": 3, "type": 0]]
    #expect(SetupLayerOperations.managedIDs(from: [first, second]) == nil)
}

@MainActor @Test(.macOSTestApplication, arguments: ["zero", "invalid", "missing map", "unowned", "changed"])
func setupPanelNeverAttachesAnUnverifiedWindow(_ reason: String) {
    let panel = ResultPillTestPanel()
    var events = [String]()
    let ops = SetupLayerOperations(
        ownsPanel: { _, _ in
            events.append("check")
            return reason == "changed" && events.count == 1
        },
        create: { events.append("create"); return 10 },
        show: { _ in events.append("show") },
        attach: { _, _ in events.append("attach") },
        verify: { _, _ in events.append("verify"); return true },
        destroy: { _ in events.append("destroy") }
    )
    let window: CGWindowID = reason == "zero" ? 0 : reason == "invalid" ? .max : 11
    let session = ops.open(panel: panel, number: window, desktops: reason == "missing map" ? [] : [1, 2])
    #expect(session == nil && panel.closes == 1)
    switch reason {
    case "unowned": #expect(events == ["check"])
    case "changed": #expect(events == ["check", "create", "show", "check", "destroy"])
    default: #expect(events.isEmpty)
    }
}

@MainActor @Test(.macOSTestApplication, arguments: [UInt64(0), .max, UInt64(UInt32.max), 45, 92, 93])
func setupPanelSessionOwnsOnlyANewLayer(_ reply: UInt64) {
    let panel = ResultPillTestPanel()
    panel.isReleasedWhenClosed = false
    let log = PillLog()
    let ops = SetupLayerOperations(
        ownsPanel: { $0 === panel && $1 == 19 },
        create: { reply },
        show: { log.entries.append("show \($0)") },
        attach: { log.entries.append("attach \($1) to \($0)") },
        verify: { log.entries.append("verify \($1) on \($0)"); return reply == 93 },
        destroy: { log.entries.append("destroy \($0)") }
    )
    let session = ops.open(panel: panel, number: 19, desktops: [45])
    #expect((session != nil) == (reply == 93))
    session?.close()
    session?.close()
    #expect(panel.closes == 1)
    #expect(session?.isAttached() != true)
    let expected = ["show \(reply)", "attach 19 to \(reply)", "verify 19 on \(reply)", "destroy \(reply)"]
    #expect(log.entries == ([92, 93].contains(reply) ? expected : []))
}

@MainActor @Test(.macOSTestApplication, arguments: ["hide", "lost", "finish", "lost at finish", "new command", "pill"])
func setupPanelSessionEndsOnceAndNeverOwnsAnotherNotice(_ reason: String) throws {
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, reduceMotion: { true }, displayOptions: { (false, false) })
    defer { controller.hide() }
    let area = layoutPillDisplay().visibleFrame
    var opened = [ResultPillTestPanel](), closed = 0, attached = true
    controller.makeSetupSession = { _ in
        let fresh = ResultPillTestPanel()
        fresh.isReleasedWhenClosed = false
        fresh.orderFrontRegardless()
        opened.append(fresh)
        return SetupPanelSession(panel: fresh, verify: { attached }, release: { closed += 1 })
    }
    let travel = ResultPillFeedback.progress("Checking desktops…", detail: "Press Escape to stop.",
                                            setup: .init(operation: .save, maySwitchDesktops: true))
    controller.show(travel, in: area)
    let first = try #require(opened.first)
    let view = try #require(first.contentView as? SetupProgressView)
    controller.show(travel, in: area)
    #expect(opened.count == 1 && first.orders == 1 && view.showsBackdrop && !panel.isPresented)
    #expect(first.contentView === view && closed == 0)
    switch reason {
    case "lost":
        attached = false
        controller.show(travel, in: area)
        controller.show(travel, in: area)
        #expect(panel.isPresented && panel.ignoresMouseEvents && !controller.coversDesktop && closed == 1)
    case "finish", "lost at finish", "new command":
        attached = reason != "lost at finish"
        controller.show(.success("Setup saved."), in: area, finishingSetup: .save)
        if attached {
            #expect(view.completed && first.isPresented && closed == 0)
        } else {
            #expect((panel.contentView as? SetupProgressView)?.completed == true && closed == 1)
        }
        if reason == "new command" {
            let previous = controller.dismissalCompletion()
            controller.show(travel, in: area)
            previous()
            #expect(opened.count == 2 && closed == 1 && controller.coversDesktop)
        }
    case "pill":
        controller.show(.failure("No window"), in: area)
        #expect(panel.contentView is ResultPillContentView && panel.isPresented && closed == 1)
    default: break
    }
    controller.hide()
    controller.hide()
    #expect(closed == opened.count && opened.count == (reason == "new command" ? 2 : 1))
    #expect(opened.allSatisfy { !$0.isPresented && $0.contentView == nil })
}

@MainActor @Test(.macOSTestApplication)
func aStalledAppUncoversTheDesktopWithoutEndingRestore() async throws {
    let clock = ManualClock()
    let panel = ResultPillTestPanel()
    let controller = ResultPillController(panel: panel, clock: clock.clock, reduceMotion: { true }, displayOptions: { (false, false) })
    defer { controller.hide() }
    let area = layoutPillDisplay().visibleFrame
    // Moving across several desktops can take longer than opening an app.
    // Only the latter may leave a question waiting behind the cover.
    controller.show(appsProgress(active: "mail"), in: area)
    let view = try #require(panel.contentView as? SetupProgressView)
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    clock.advance(by: .seconds(3))
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    #expect(view.showsBackdrop)
    controller.show(appsProgress(active: "notes", opening: true), in: area)
    try #require(await clock.waitForSleepers(count: 1, timeout: .seconds(10)))
    #expect(view.showsAppCard && clock.nextSleepDeadline == clock.now.advanced(by: .seconds(2)))
    clock.advance(by: .seconds(2))
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    #expect(!view.showsAppCard && panel.isPresented && !view.completed)
    controller.show(appsProgress(active: "notes", opening: true), in: area)
    #expect(!view.showsAppCard)
    controller.show(appsProgress(desktop: 2), in: area)
    #expect(view.showsAppCard && !view.showsBackdrop)
    controller.show(.failure("Cancelled"), in: area, finishingSetup: .restore)
    #expect(!view.completed && panel.contentView is ResultPillContentView)
}
