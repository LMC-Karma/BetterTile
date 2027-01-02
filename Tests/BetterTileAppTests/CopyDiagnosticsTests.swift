import AppKit
@testable import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .serialized) @MainActor
struct CopyDiagnosticsTests {
    /// "mac" and "user" occur in the report's own wording. Check the allowed
    /// output for this fixture without reading or printing anyone's identity.
    private func unexpectedLines(in text: String, configuration: BetterTileConfiguration) -> [Int] {
        var allowed: Set<String> = [
            "", "BetterTile diagnostics", "Settings", "Recent results, newest first", "None",
            "Contains no window titles, app names, file paths, user or computer names, or hardware identifiers.",
            "Architecture: arm64", "Architecture: x86_64", "Architecture: x86_64 (under Rosetta)",
            "Accessibility permission: Granted", "Private APIs: On", "Private APIs: Off (disablePrivateAPIs is set)",
            "Displays: 1", "Display 1 (primary, keyboard focus): 1000 × 800 pt, scale 2x, origin 0, 0",
            "  Mode: Adaptive", "  Windows: 2, floating automatically: 0",
            "  Follows a Saved Layout: No", "  Automatic placement paused: No",
        ]
        // Check that a new default cannot include user text before accepting it here.
        let choices: Set<String> = [
            "On", "Off", "Manual", "Adaptive", "Resize Preview", "After BetterTile actions", "Blue",
            "Instant", "1 pt", "Automatic", "Single Pane", "All in one pane", "Always visible",
            "On, Custom, One Level", "Control + Option + Shift", "Only problems", "Restore After Moving", "1",
        ]
        for setting in DiagnosticsReport.settings(configuration: configuration, automaticUpdateChecks: false)
            where choices.contains(setting.value) {
            allowed.insert("\(setting.name): \(setting.value)")
        }
        return text.components(separatedBy: "\n").enumerated().compactMap { index, line in
            if allowed.contains(line) { return nil }
            if line.wholeMatch(of: /(?:BetterTile|macOS): (?:[0-9]+(?:\.[0-9]+)*|unknown) \((?:[0-9][0-9A-Za-z.]*|unknown)\)/) != nil {
                return nil
            }
            if let match = line.wholeMatch(of: /(?:Success|Warning|Failure): (.+)/),
               DiagnosticsResultLog.reportableTitle(String(match.1)) != nil { return nil }
            return index + 1
        }
    }

    /// Window titles, app identities, Saved Layout names, paths and display
    /// UUIDs reach the model through the fake window system and the
    /// configuration. Copy Diagnostics puts a report on the pasteboard that
    /// has none of them.
    @Test func copiesAReportWithoutIdentifyingValues() async throws {
        _ = NSApplication.shared
        let system = FakeAppWindowSystem()
        system.availableDisplays = [DisplaySnapshot(
            id: system.mainDisplay.id, frame: system.mainDisplay.frame, visibleFrame: system.mainDisplay.visibleFrame,
            scaleFactor: 2, isMain: true, persistentIdentifier: "37D8832A-2D66-02CA-B9F7-8F30A301B230")]
        system.windows[0].title = "Quarterly Plan.docx — /Users/alex/Documents"
        system.windows[0].bundleIdentifier = "com.secret.Editor"
        system.windows.append(WindowSnapshot(
            id: WindowID(rawValue: "peer"), processIdentifier: 43, bundleIdentifier: "org.example.Private",
            title: "Board Meeting Notes", frame: BTRect(x: 500, y: 0, width: 500, height: 800),
            displayID: system.mainDisplay.id))
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.updateConfiguration {
            $0.applicationRules.set(.excludeFromBento, for: "com.example.Ignored")
            $0.layoutWheel.savedLayouts = [LayoutWheelSavedLayout(file: "/Users/alex/Layouts/board.json",
                                                                   name: "Board Meeting Layout")]
        }
        model.setActiveMode(.bento)
        try #require(await system.waitFor { model.settlementTasks.isEmpty })

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("earlier", forType: .string)

        #expect(CopyDiagnosticsCommand.perform(model: model, automaticUpdateChecks: false, pasteboard: pasteboard))

        let text = try #require(pasteboard.string(forType: .string))
        let unexpected = unexpectedLines(in: text, configuration: model.configuration)
        try #require(unexpected.isEmpty)
        let injected = "Computer: mac\nUser: user\nmacOS: 27.3 (mac)"
        #expect(unexpectedLines(in: injected, configuration: model.configuration) == [1, 2, 3])
        #expect(text.hasPrefix("BetterTile diagnostics\n"))
        #expect(text.contains("Display 1 (primary, keyboard focus): 1000 × 800 pt, scale 2x, origin 0, 0\n"))
        #expect(text.contains("  Mode: Adaptive\n"))
        #expect(text.contains("  Windows: 2, floating automatically: 0\n"))
        #expect(text.contains("Accessibility permission: Granted\n"))
        #expect(text.contains("Update checks: Manual\n"))
        #expect(text.contains("App rules: 1\n"))
        for secret in ["Quarterly Plan", "/Users/alex", "Documents", "com.secret.Editor", "org.example.Private",
                       "com.example.Ignored", "Board Meeting", "board.json", "37D8832A-2D66-02CA-B9F7-8F30A301B230",
                       "focused", "peer"] {
            #expect(!text.contains(secret), "\(secret)")
        }

        // The confirmation is a Result pill, and it is not itself a recent result.
        #expect(model.lastActionFeedback?.message == "Diagnostics copied")
        #expect(model.lastActionFeedback?.kind == .success)
        #expect(!model.diagnosticsResults.entries.contains { $0.message == "Diagnostics copied" })
        #expect(CopyDiagnosticsCommand.menuTitle == "Copy Diagnostics")
    }

}

