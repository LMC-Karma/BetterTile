import AppKit
import BetterTileCore
import BetterTileMacOS
import Observation

/// Copy Diagnostics: the user asks for a plain-text report, and BetterTile
/// puts it on the pasteboard and confirms with a Result pill under every Result
/// pills setting. Nothing is sent, saved or logged. The user decides whether to
/// paste it into a bug report.
@MainActor enum CopyDiagnosticsCommand {
    /// The menu item's title, next to Send Feedback….
    static let menuTitle = "Copy Diagnostics"

    @discardableResult
    static func perform(model: BetterTileModel, automaticUpdateChecks: Bool?,
                        pasteboard: NSPasteboard = .general, bundle: Bundle = .main) -> Bool {
        let environment = DiagnosticsEnvironmentReader.current(
            accessibilityGranted: model.hasAccessibilityPermission,
            automaticUpdateChecks: automaticUpdateChecks,
            bundle: bundle
        )
        let copied = DiagnosticsPasteboard.write(model.diagnosticsReport(environment: environment).text,
                                                 to: pasteboard)
        confirmation?.hide()
        confirmation = nil
        model.presentDiagnosticsCopyResult(copied: copied)
        if !model.configuration.resultPills.shows(isProblem: !copied) { confirm(model) }
        return copied
    }

    private static var confirmation: ResultPillController?

    /// A copy changes nothing else that the user can see, so the outcome shows
    /// here when the setting hides it, like the checkmark of Save Current Setup.
    /// The next result takes its place.
    private static func confirm(_ model: BetterTileModel) {
        guard let feedback = model.lastActionFeedback, let screen = NSScreen.screens.first else { return }
        let pill = model.resultPillFactory()
        confirmation = pill
        pill.overlayAppearance = model.configuration.overlayAppearance
        pill.show(feedback, in: CoordinateConverter.toTopLeft(screen.visibleFrame, mainScreenFrame: screen.frame))
        withObservationTracking { _ = model.lastActionFeedback } onChange: {
            Task { @MainActor in pill.hide() }
        }
    }
}

