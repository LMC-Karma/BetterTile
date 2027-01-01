import AppKit
import BetterTileCore
import os

/// A button on a Result pill. The pill hides after the button runs.
public struct ResultPillAction: Equatable, Sendable {
    public let title: String
    public let accessibilityLabel: String
    public let handler: @MainActor @Sendable () -> Void

    public init(title: String, accessibilityLabel: String, handler: @escaping @MainActor @Sendable () -> Void) {
        self.title = title; self.accessibilityLabel = accessibilityLabel; self.handler = handler
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.accessibilityLabel == rhs.accessibilityLabel
    }
}

public struct ResultPillFeedback: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case success
        /// Finished, with something the user should read.
        case warning
        case failure
    }

    public let kind: Kind
    public let message: String
    /// The specific reason under a short failure title, so a generic title
    /// such as "Couldn't apply layout" always says why.
    public let detail: String?
    public let symbolName: String
    public let dismissDelay: TimeInterval
    /// Only Save Current Setup and Restore Setup use the centered progress view.
    public let setup: SetupProgress?
    /// Buttons under the text. A pill with buttons accepts the pointer and stays while it is over it.
    public let actions: [ResultPillAction]

    init(kind: Kind, message: String, detail: String? = nil, symbolName: String, dismissDelay: TimeInterval,
         actions: [ResultPillAction] = [], setup: SetupProgress? = nil) {
        self.kind = kind
        self.message = message
        self.detail = detail
        self.symbolName = symbolName
        self.dismissDelay = dismissDelay
        self.setup = setup
        self.actions = actions
    }

    /// The outcome of a Saved Layout Apply or Undo, with Undo and Details buttons when given.
    public static func layoutResult(title: String, detail: String?, kind: Kind, actions: [ResultPillAction]) -> Self {
        Self(kind: kind, message: title, detail: detail,
             symbolName: kind == .success ? "checkmark" : kind == .warning ? "exclamationmark" : "xmark",
             dismissDelay: actions.isEmpty ? 3 : 8, actions: actions)
    }

    public static func success(_ message: String = "Layout applied") -> Self {
        Self(kind: .success, message: message, symbolName: "checkmark", dismissDelay: 0.9)
    }

    /// A failure whose title already says what went wrong, such as which
    /// window does not fit. The detail is the second line.
    /// A button can start the fix, so the pill then stays longer.
    public static func failure(title: String, detail: String?, actions: [ResultPillAction] = []) -> Self {
        Self(kind: .failure, message: title, detail: detail, symbolName: "xmark",
             dismissDelay: !actions.isEmpty ? 8 : detail == nil ? 1.6 : 3, actions: actions)
    }

    /// What a longer command does now. It stays until the command ends and the result replaces it.
    public static func progress(_ title: String, detail: String, setup: SetupProgress? = nil) -> Self {
        Self(kind: .success, message: title, detail: detail, symbolName: progressSymbol, dismissDelay: 120, setup: setup)
    }
    static let progressSymbol = "arrow.triangle.2.circlepath"
    var isProgress: Bool { symbolName == Self.progressSymbol }

    /// Steps to follow in System Settings. They stay beside its window until
    /// the user is done.
    public static func guide(title: String, detail: String) -> Self {
        Self(kind: .warning, message: title, detail: detail, symbolName: "command", dismissDelay: 45,
             actions: [ResultPillAction(title: "Done", accessibilityLabel: "Close these steps") {}])
    }

    public static func failure(_ error: String?) -> Self {
        // An app name can itself contain one of the phrases classified below.
        if let error, error.hasPrefix(FocusAccess.refusalPrefix) {
            return .failure(title: "Accessibility required", detail: error)
        }
        let value = (error ?? "").replacingOccurrences(of: repairLayoutRecoverySuffix, with: "").lowercased()
        let message: String
        if value.contains("accessibility") || value.contains("permission") {
            message = "Accessibility required"
        } else if value.contains("ignore this app") {
            message = "App is ignored"
        } else if value.contains("tab commands work on tabbed desktops") {
            message = "Tabbed not active"
        } else if value.contains("focus a tab to use tab commands") {
            message = "Focus a tab to use tab commands."
        } else if value.contains("repair layout is available only on an adaptive desktop") {
            message = "Adaptive not active"
        } else if value.contains("no window on this desktop") {
            message = "No window on this desktop"
        } else if value.contains("eligible") || value.contains("focused window") {
            message = "No eligible window"
        } else if value.contains("up to six") {
            message = "Adaptive is full"
        } else if value.contains("cannot fit") || value.contains("can't fit") || value.contains("minimum size") {
            message = "Can’t fit this layout"
        } else if value.contains("tabbed size") {
            message = "Window refused this size"
        } else if value.contains("single pane in layout gallery") {
            message = "Choose Single Pane"
        } else if value.contains("use tabbed undo") {
            message = "Use Tabbed Undo"
        } else if value.contains("float the window to use this action") {
            message = "Float this window first"
        } else if value.contains("repair layout") || (value.contains("tabbed") && value.contains("restore")) {
            message = "Use Repair Layout"
        } else if value.contains("desktop changed") {
            message = "Desktop changed"
        } else if value.contains("no longer matches")
            || value.contains("window changed")
            || value.contains("captured window")
            || value.contains("no longer available") {
            message = "Window changed"
        } else {
            message = "Couldn’t apply layout"
        }
        // Titles that do not say why carry the reason as a second line.
        let reason = error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explains = ["Couldn’t apply layout", "Can’t fit this layout", "Window refused this size", "Adaptive is full", "Tabbed not active", "Use Repair Layout"].contains(message)
        let detail = explains && !reason.isEmpty ? reason : nil
        return Self(kind: .failure, message: message, detail: detail, symbolName: "xmark",
                    dismissDelay: detail == nil ? 1.6 : 3)
    }
}

public enum ResultPillLayout {
    static let maximumDetailWidth: Double = 520
    static let minimumDetailWidth: Double = 240
    /// The height of the button row, with its spacing.
    static let actionRowHeight: Double = 30
    static let minimumActionWidth: Double = 300
    /// Horizontal space beside the detail label: insets, icon, and spacing.
    static let detailChrome: Double = 55
    /// The label draws its text 2 pt inside each side.
    static let labelTextInset: Double = 4
    /// Spare width, so a small difference between this measurement and the
    /// label's own layout cannot push text onto a third line.
    static let measurementMargin: Double = 6
    /// The detail label shows at most this many lines.
    public static let detailLineLimit = 2
    /// The width the detail text can use on the widest pill.
    public static let maximumDetailTextWidth = maximumDetailWidth - detailChrome - labelTextInset - measurementMargin
    static var detailFont: NSFont { .systemFont(ofSize: 11) }
    static var titleFont: NSFont { .systemFont(ofSize: 13, weight: .semibold) }

    /// The number of lines `text` takes in the detail font, wrapped by word
    /// at `width`. It measures rendered glyphs, so wide characters such as
    /// CJK text and emoji count at their real width.
    public static func detailLineCount(_ text: String, width: Double) -> Int {
        let storage = NSTextStorage(string: text, attributes: [.font: detailFont])
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        var lines = 0
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { _, _, _, _, _ in
            lines += 1
        }
        return lines
    }

    /// True when all of `text` shows within the detail's lines on the widest pill.
    public static func detailFits(_ text: String) -> Bool {
        detailLineCount(text, width: maximumDetailTextWidth) <= detailLineLimit
    }

    /// Builds a detail that names windows. When the full detail does not fit,
    /// it shortens the titles, not the sentence around them, so the
    /// instruction always stays visible.
    public static func detail(naming titles: [String], _ compose: ([String]) -> String) -> String {
        shortening(titles, fits: detailFits, compose)
    }

    /// True when `text` shows on the title's one line on the widest pill.
    public static func titleFits(_ text: String) -> Bool {
        NSAttributedString(string: text, attributes: [.font: titleFont]).size().width <= maximumDetailTextWidth
    }

    /// Builds a title that names a window, shortening the name, not the
    /// words around it, so "is floating" always shows.
    public static func title(naming name: String, _ compose: (String) -> String) -> String {
        shortening([name], fits: titleFits) { compose($0[0]) }
    }

    private static func shortening(
        _ titles: [String], fits: (String) -> Bool, _ compose: ([String]) -> String
    ) -> String {
        let full = compose(titles)
        guard !fits(full) else { return full }
        func shortened(to length: Int) -> String {
            compose(titles.map { title in
                guard title.count > length else { return title }
                return title.prefix(length).trimmingCharacters(in: .whitespaces) + "…"
            })
        }
        // Find the longest title length that fits. `fitting` always fits,
        // or is the shortest form when even that does not fit.
        var fitting = 0
        var tooLong = titles.map(\.count).max() ?? 0
        while tooLong - fitting > 1 {
            let middle = (fitting + tooLong) / 2
            if fits(shortened(to: middle)) { fitting = middle } else { tooLong = middle }
        }
        return shortened(to: fitting)
    }

    public static func frame(for feedback: ResultPillFeedback, on display: DisplaySnapshot) -> BTRect {
        frame(for: feedback, in: display.visibleFrame)
    }

    static func frame(for feedback: ResultPillFeedback, in workArea: BTRect) -> BTRect {
        if let setup = feedback.setup {
            return setup.frame(in: workArea)
        }
        var width: Double
        var height: Double
        if let detail = feedback.detail {
            let spare = detailChrome + labelTextInset + measurementMargin
            // The pill is wide enough for its one-line title as well.
            let textWidth = max(NSAttributedString(string: detail, attributes: [.font: detailFont]).size().width,
                                NSAttributedString(string: feedback.message, attributes: [.font: titleFont]).size().width)
            width = min(maximumDetailWidth, max(minimumDetailWidth, (textWidth + spare).rounded(.up)))
            // A detail wider than the widest pill wraps to a second line.
            height = detailLineCount(detail, width: width - spare) > 1 ? 72 : 58
        } else {
            let estimatedWidth = 72 + Double(feedback.message.count) * 7
            width = min(240, max(172, estimatedWidth))
            height = 40
        }
        if !feedback.actions.isEmpty { width = max(width, minimumActionWidth); height += actionRowHeight }
        return BTRect(
            x: workArea.midX - width / 2,
            // A title bar can be at the top. The windows below a notice of a longer command still move.
            y: feedback.isProgress ? workArea.maxY - 24 - height : workArea.minY + 24,
            width: width,
            height: height
        ).clamped(to: workArea)
    }
}

@MainActor
public final class ResultPillController {
    private static let signposter = OSSignposter(
        subsystem: "com.lmckarma.BetterTile",
        category: "Overlay"
    )

    public var overlayAppearance = OverlayAppearance() {
        didSet {
            pillContent.overlayAppearance = overlayAppearance
            (panel.contentView as? SetupProgressView)?.overlayAppearance = overlayAppearance
        }
    }
    private let clock: BetterTileClock
    private let ordinaryPanel: NSPanel
    private var setupSession: SetupPanelSession?
    private var panel: NSPanel { setupSession?.panel ?? ordinaryPanel }
    var makeSetupSession: ((CGRect) -> SetupPanelSession?)?
    private let reduceMotion: () -> Bool
    private let displayOptions: () -> PopupGlass.DisplayOptions
    private let loadApplicationIcon: SetupApplicationStrip.LoadIcon?
    private lazy var pillContent = makeContentView()
    private let stack = NSStackView()
    private let icon = NSImageView()
    private var displayedSymbol: String?
    private let label = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let actionRow = NSStackView()
    private let hover = HoverTracker()
    private var actionHandlers: [ObjectIdentifier: ResultPillAction] = [:]
    private var dismissalTask: Task<Void, Never>?
    private var presentationID = UUID()
    private var hoveredPresentation: UUID?
    /// The kind of the pill on screen, or nil when no pill shows. A change to
    /// the Result pills setting hides the pill only when it suppresses this kind.
    public private(set) var visibleKind: ResultPillFeedback.Kind?
    /// Setup progress and its checkmark are independent of the Result pills setting.
    public var isShowingSetup: Bool { panel.contentView is SetupProgressView }
    private var showsProgress = false
    private var carryShielded = false
    var coversDesktop: Bool { showsProgress && (panel.contentView as? SetupProgressView)?.showsBackdrop == true }

    /// The existing carry shield blocks physical clicks until the drag
    /// ends. Leave the cover visible while the title bar receives the drag.
    func setCarryShielded(_ shielded: Bool) {
        carryShielded = shielded
        if coversDesktop { panel.ignoresMouseEvents = shielded }
    }

    public convenience init() {
        self.init(panel: NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        ), loadApplicationIcon: SetupApplicationStrip.installedIcon)
        makeSetupSession = WindowCoordinator.makeSetupSession
    }

    init(panel: NSPanel, clock: BetterTileClock = .live,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         displayOptions: @escaping () -> PopupGlass.DisplayOptions = PopupGlass.systemDisplayOptions,
         loadApplicationIcon: SetupApplicationStrip.LoadIcon? = nil) {
        self.displayOptions = displayOptions
        self.loadApplicationIcon = loadApplicationIcon
        self.clock = clock
        ordinaryPanel = panel
        self.reduceMotion = reduceMotion
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = pillContent
        hover.onEnter = { [weak self] in
            guard let self else { return }
            self.hoveredPresentation = self.presentationID
            self.dismissalTask?.cancel()
        }
        // An exit from a pill that was replaced or hidden must not time out the newer one.
        hover.onExit = { [weak self] in
            guard let self, self.hoveredPresentation == self.presentationID else { return }
            self.scheduleDismissal(after: 1.5)
        }
    }

    public func show(_ feedback: ResultPillFeedback, on display: DisplaySnapshot) {
        show(feedback, in: display.visibleFrame, displayFrame: display.frame)
    }

    public func show(_ feedback: ResultPillFeedback, in workArea: BTRect,
                     displayFrame: BTRect? = nil, finishingSetup: SetupProgress.Operation? = nil,
                     setupIssue: SetupIssue? = nil,
                     allowsFollowUp: @escaping @MainActor () -> Bool = { true }) {
        let interval = Self.signposter.beginInterval("showResultPill")
        defer { Self.signposter.endInterval("showResultPill", interval) }
        guard let mainFrame = NSScreen.screens.first?.frame else { hide(); return }
        dismissalTask?.cancel()
        presentationID = UUID()
        visibleKind = feedback.kind
        if let setup = feedback.setup {
            presentSetup(setup, step: feedback.message, detail: feedback.detail ?? "",
                         work: workArea, main: mainFrame, display: displayFrame)
            return
        }

        if let session = setupSession, !session.isAttached() {
            restorePillContent()
            showsProgress = false
        }
        // A quick command can finish before its first progress update. Show
        // that result in the small card without flashing a full desktop.
        let finished = feedback.kind == .success ? finishingSetup : setupIssue?.operation
        if let finished, !feedback.isProgress, !isShowingSetup || !showsProgress {
            presentSetup(.init(operation: finished), step: "", detail: "", work: workArea, main: mainFrame)
        }
        if let setupIssue, feedback.kind != .success, let view = panel.contentView as? SetupProgressView,
           view.show(setupIssue, dismiss: dismissalCompletion()) {
            showsProgress = false
            panel.ignoresMouseEvents = false
            scheduleDismissal(after: 5)
            return
        }
        if let finishingSetup, feedback.kind == .success, !feedback.isProgress,
           let view = panel.contentView as? SetupProgressView,
           view.complete(finishingSetup, message: feedback.message) {
            showsProgress = false
            if feedback.detail == nil && feedback.actions.isEmpty || !allowsFollowUp() {
                scheduleDismissal(after: view.showsBackdrop ? 1.15 : 1.8)
            } else {
                // Keep the original result's explanation and buttons. Never
                // let this transition replace a command that has since begun.
                dismissalTask = Task { @MainActor [weak self, clock, presentationID] in
                    do { try await clock.sleep(for: .milliseconds(1_150)) } catch { return }
                    guard let self, !Task.isCancelled, self.presentationID == presentationID else { return }
                    guard allowsFollowUp() else { return self.hide() }
                    self.show(feedback, in: workArea)
                }
            }
            return
        }
        // The next step of the same command only changes the text.
        let continues = feedback.isProgress && showsProgress && panel.isVisible
            && (feedback.setup != nil) == (panel.contentView is SetupProgressView)
        restorePillContent()
        showsProgress = feedback.isProgress
        // A result belongs to the desktop that shows. The desktops change under a notice.
        let behavior: NSWindow.CollectionBehavior = feedback.isProgress ? [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            : [.moveToActiveSpace, .transient, .ignoresCycle, .fullScreenAuxiliary]
        if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }

        let frame = ResultPillLayout.frame(for: feedback, in: workArea)
        let target = CoordinateConverter.toAppKit(frame, mainScreenFrame: mainFrame)
        label.stringValue = feedback.message
        detailLabel.stringValue = feedback.detail ?? ""
        detailLabel.isHidden = feedback.detail == nil
        // The symbol image carries the title as its accessibility description.
        let description = icon.image?.accessibilityDescription
        if displayedSymbol != feedback.symbolName || description?.utf8.elementsEqual(feedback.message.utf8) != true {
            displayedSymbol = feedback.symbolName
            icon.image = NSImage(
                systemSymbolName: "\(feedback.symbolName).circle.fill",
                accessibilityDescription: feedback.message
            )
        }
        icon.contentTintColor = feedback.isProgress ? .controlAccentColor
            : feedback.kind == .success ? .systemGreen : feedback.kind == .warning ? .systemOrange : .systemRed
        // The system's secondary colour, and its Dark label colour, are too faint on glass.
        let onGlass = (panel.contentView as? OverlayGlassView)?.showsGlass == true
        label.textColor = PopupGlass.labelColor(onGlass: onGlass)
        detailLabel.textColor = onGlass ? PopupGlass.labelColor(onGlass: true) : .secondaryLabelColor
        showActions(feedback.actions)

        detailLabel.preferredMaxLayoutWidth = max(0, frame.size.width - ResultPillLayout.detailChrome)
        let reduceMotion = continues || self.reduceMotion()
        panel.alphaValue = reduceMotion ? 1 : 0
        panel.setFrame(reduceMotion ? target : target.offsetBy(dx: 0, dy: 10), display: true)
        panel.orderFrontRegardless()
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }
        }

        scheduleDismissal(after: feedback.dismissDelay)
    }

    private func presentSetup(_ setup: SetupProgress, step: String, detail: String,
                              work: BTRect, main: CGRect, display: BTRect? = nil) {
        // A Space may temporarily report the panel as offscreen. The command,
        // not this transient visibility, owns the panel and the turn.
        var continues = showsProgress && (panel.contentView as? SetupProgressView)?.operation == setup.operation
        let starting = !continues
        if let session = setupSession, starting || !session.isAttached() {
            restorePillContent()
            continues = false
        }
        let fullFrame = CoordinateConverter.toAppKit(display ?? work, mainScreenFrame: main)
        if starting, setup.maySwitchDesktops, !step.isEmpty, setup.canStopWithEscape, !setup.isWaitingForUser,
           SetupProgress.fitsAppCard(in: work), SetupProgress.fitsBackdrop(fullFrame.size),
           PopupGlass.showsGlass(overlayAppearance, options: displayOptions()),
           let session = makeSetupSession?(fullFrame) {
            ordinaryPanel.orderOut(nil)
            restorePillContent()
            setupSession = session
        }
        showsProgress = true
        let behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }
        let view: SetupProgressView
        if let existing = panel.contentView as? SetupProgressView {
            view = existing
        } else {
            showActions([])
            view = SetupProgressView(clock: clock, reduceMotion: reduceMotion,
                                     displayOptions: displayOptions, loadIcon: loadApplicationIcon)
            view.requestFrame = { [weak self, weak view] frame, coversDesktop in
                guard let self, let view, self.panel.contentView === view else { return }
                // A click, a prompt or a stall retires the layer. Keep the same
                // view so the next update cannot cover the user's windows again.
                let returning = !coversDesktop && self.setupSession != nil
                if returning, let session = self.setupSession {
                    self.setupSession = nil
                    view.fixedDuringTravel = false
                    session.close()
                    self.ordinaryPanel.collectionBehavior = behavior
                    self.ordinaryPanel.contentView = view
                }
                let panel = self.panel
                let passClicks = (!coversDesktop || self.carryShielded) && view.issueView == nil
                if panel.hasShadow == coversDesktop { panel.hasShadow = !coversDesktop }
                if panel.ignoresMouseEvents != passClicks { panel.ignoresMouseEvents = passClicks }
                if panel.frame != frame { panel.setFrame(frame, display: true) }
                if returning {
                    panel.alphaValue = 1
                    panel.orderFrontRegardless()
                }
            }
            view.overlayAppearance = overlayAppearance
            panel.contentView = view
        }
        view.fixedDuringTravel = setupSession != nil
        let previousFrame = panel.frame
        view.update(setup, step: step, detail: detail, work: work, main: main, display: display)
        if let session = setupSession, session.panel.frame != previousFrame, !session.isAttached() {
            view.revealWindows()
        }
        if !continues {
            panel.alphaValue = 1
            view.fadeInContents()
            if setupSession == nil { panel.orderFrontRegardless() }
        }
    }

    private func showActions(_ actions: [ResultPillAction]) {
        actionRow.arrangedSubviews.forEach { actionRow.removeArrangedSubview($0); $0.removeFromSuperview() }
        actionHandlers = [:]
        actionRow.isHidden = actions.isEmpty
        // Without buttons the pill ignores the pointer, as before.
        panel.ignoresMouseEvents = actions.isEmpty
        for action in actions {
            let button = ResultPillButton(title: action.title, target: self, action: #selector(performAction(_:)))
            button.controlSize = .small
            button.bezelStyle = .rounded
            button.setAccessibilityLabel(action.accessibilityLabel)
            actionHandlers[ObjectIdentifier(button)] = action
            actionRow.addArrangedSubview(button)
        }
    }

    @objc private func performAction(_ sender: NSButton) {
        let action = actionHandlers[ObjectIdentifier(sender)]
        hide()
        action?.handler()
    }

    /// An action pill stays while the pointer is over it; `HoverTracker` restarts the delay on exit.
    private func scheduleDismissal(after delay: TimeInterval) {
        dismissalTask?.cancel()
        dismissalTask = Task { @MainActor [clock, weak self] in
            try? await clock.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            if self.reduceMotion() { return self.hide() }
            let completion = self.dismissalCompletion()
            let exit = self.panel.contentView is SetupProgressView ? self.panel.frame : self.panel.frame.offsetBy(dx: 0, dy: 8)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = (self.panel.contentView as? SetupProgressView)?.showsBackdrop == true ? 0.32 : 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.panel.animator().alphaValue = 0
                self.panel.animator().setFrame(exit, display: true)
            } completionHandler: {
                Task { @MainActor in completion() }
            }
        }
    }

    func dismissalCompletion() -> @MainActor @Sendable () -> Void {
        let presentationID = presentationID
        return { [weak self] in
            guard let self, self.presentationID == presentationID else { return }
            self.hide()
        }
    }

    public func hide() {
        let interval = Self.signposter.beginInterval("hideResultPill")
        defer { Self.signposter.endInterval("hideResultPill", interval) }
        dismissalTask?.cancel()
        presentationID = UUID()
        visibleKind = nil
        panel.orderOut(nil)
        showsProgress = false
        restorePillContent()
    }

    private func restorePillContent() {
        let setup = panel.contentView as? SetupProgressView
        setup?.stop()
        if let session = setupSession {
            setupSession = nil
            session.close()
            return
        }
        guard setup != nil else { return }
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        panel.contentView = pillContent
        pillContent.overlayAppearance = overlayAppearance
    }

    /// The detail's wrapping must match what `ResultPillLayout` measures.
    static func configureDetailLabel(_ label: NSTextField) {
        label.font = ResultPillLayout.detailFont
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byWordWrapping
        label.usesSingleLineMode = false
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = true
        label.maximumNumberOfLines = ResultPillLayout.detailLineLimit
    }

    private func makeContentView() -> ResultPillContentView {
        let effect = ResultPillContentView()
        effect.cornerRadius = 20
        effect.overlayAppearance = overlayAppearance

        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        label.font = ResultPillLayout.titleFont
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 13, bottom: 8, right: 15)
        Self.configureDetailLabel(detailLabel)
        detailLabel.isHidden = true
        actionRow.orientation = .horizontal
        actionRow.spacing = 8
        actionRow.isHidden = true
        let text = NSStackView(views: [label, detailLabel, actionRow])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setCustomSpacing(6, after: detailLabel)
        // Otherwise the block keeps the height of an earlier pill with buttons.
        text.setHuggingPriority(.defaultHigh, for: .vertical)
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(text)
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 19),
            icon.heightAnchor.constraint(equalToConstant: 19),
        ])
        effect.buttonRow = actionRow
        effect.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                              owner: hover, userInfo: nil))
        return effect
    }
}

/// `OverlayGlassView` returns nil from `hitTest` so overlays never take clicks. The pill must let
/// its buttons through, or a pointer click never reaches them.
final class ResultPillContentView: OverlayGlassView {
    weak var buttonRow: NSView?
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let buttonRow, !buttonRow.isHidden, let container = buttonRow.superview else { return nil }
        // `hitTest` takes a point in the receiver's superview, so convert into the row's container.
        let hit = buttonRow.hitTest(container.convert(point, from: superview))
        return hit is NSButton ? hit : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The pill's panel is never key, so the first click must act, not just activate.
final class ResultPillButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class HoverTracker: NSResponder {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}
