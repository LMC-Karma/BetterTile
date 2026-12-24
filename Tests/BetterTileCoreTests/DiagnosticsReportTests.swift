import Foundation
import Testing
@testable import BetterTileCore

@Suite struct DiagnosticsReportTests {
    private let environment = DiagnosticsReport.Environment(
        appVersion: "0.6.3", appBuild: "63", macOSVersion: "26.1", macOSBuild: "25B78", architecture: "arm64",
        accessibilityGranted: true, privateAPIsDisabled: false, automaticUpdateChecks: true)

    private let main = DisplaySnapshot(
        id: DisplayID(rawValue: "1"), frame: BTRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: BTRect(x: 0, y: 33, width: 1512, height: 949), scaleFactor: 2, isMain: true,
        persistentIdentifier: "37D8832A-2D66-02CA-B9F7-8F30A301B230")
    private let side = DisplaySnapshot(
        id: DisplayID(rawValue: "2"), frame: BTRect(x: -1920, y: -98.5, width: 1920, height: 1080),
        visibleFrame: BTRect(x: -1920, y: -73.5, width: 1920, height: 1055), scaleFactor: 1.5,
        persistentIdentifier: "9A1C0E44-SERIAL-UUID")

    private func configuration() -> BetterTileConfiguration {
        var c = BetterTileConfiguration()
        c.defaultLayoutMode = .bento
        c.snappingEnabled = true
        c.linkedResizeEnabled = false
        c.resizeFeedbackMode = .ghost
        c.bentoInnerGap = 8
        c.bentoNewWindowSide = .automatic
        c.bentoBalancesNewWindows = false
        c.defaultTabbedPreset = .columns
        c.tabbedEntryPlacement = .allInOnePane
        c.tabbedStripPresentation = .autoHide
        c.leavesSpaceForDock = true
        c.keepsDesktopLayoutsAcrossDisplays = true
        c.doubleClickTitleBarToMaximize = false
        c.keyboardShortcutsEnabled = true
        c.layoutWheel.isEnabled = true
        c.layoutWheel.style = .grouped
        c.layoutWheel.levelCount = .two
        c.layoutWheel.triggers = LayoutWheelTriggers(keyboardEnabled: true, keyboard: .modifiers,
                                                     modifiers: [.control, .option], mouse: .middleClick)
        c.overlayAppearance.useLiquidGlass = true
        c.enhancedUserInterfacePolicy = .disableAndRestore
        return c
    }

    private func sessions() -> [DisplayID: LayoutSession] {
        [main.id: LayoutSession(displayID: main.id, mode: .bento,
                                windowIDs: [WindowID(rawValue: "41"), WindowID(rawValue: "42"), WindowID(rawValue: "43")],
                                automaticallyFloatingWindowIDs: [WindowID(rawValue: "43")],
                                automaticWritesSuspended: true)]
    }

    /// Every identifying value that the inputs carry stays out of the text:
    /// window titles and app names in pill titles, bundle identifiers in app
    /// rules, Saved Layout names and files, shortcut labels and display UUIDs.
    @Test func leavesIdentifyingValuesOut() {
        let secrets = [
            "Quarterly Plan.docx", "Safari", "com.secret.Editor", "org.example.Private",
            "Board Meeting Layout", "/Users/alex/Library/Application Support/BetterTile/Layouts/board.json",
            "37D8832A-2D66-02CA-B9F7-8F30A301B230", "9A1C0E44-SERIAL-UUID", "alex",
        ]
        var c = configuration()
        c.applicationRules.set(.excludeFromBento, for: "com.secret.Editor")
        c.applicationRules.set(.excludeFromBento, for: "org.example.Private")
        c.layoutWheel.savedLayouts = [LayoutWheelSavedLayout(
            file: "/Users/alex/Library/Application Support/BetterTile/Layouts/board.json",
            name: "Board Meeting Layout")]
        var log = DiagnosticsResultLog()
        log.record(kind: .failure, title: "Quarterly Plan.docx is floating")
        log.record(kind: .success, title: "Board Meeting Layout applied")
        log.record(kind: .warning, title: "Displays look like the set for Board Meeting Layout")
        log.record(kind: .failure, title: "Safari doesn’t fit here")
        let report = DiagnosticsReport(environment: environment, displays: [main, side], sessions: sessions(),
                                       configuration: c, recentResults: log)
        for secret in secrets { #expect(!report.text.contains(secret), "\(secret)") }
        #expect(report.text.contains("App rules: 2\n"))
        #expect(report.recentResults.allSatisfy { $0.message == nil })
        #expect(report.text.contains("Failure: (title withheld because it can name a window)\n"))
    }
}

@Suite struct DiagnosticsResultLogTests {

    @Test(arguments: [
        ("1 window returned to a pane", true), ("12 windows returned to panes", true),
        ("Notes window returned to a pane", false), ("١ window returned to a pane", false),
        ("Pane added ", false), ("pane added", false), ("Report.pdf is floating", false), ("", false),
    ])
    func keepsOnlyFixedTitles(title: String, kept: Bool) {
        #expect((DiagnosticsResultLog.reportableTitle(title) != nil) == kept)
    }
}
