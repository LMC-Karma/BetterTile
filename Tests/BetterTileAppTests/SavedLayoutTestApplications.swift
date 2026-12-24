import Foundation
@testable import BetterTileApp

/// Installed apps that Saved Layout tests offer in their palettes.
enum SavedLayoutTestApplications {
    private static func app(_ id: String, _ name: String, _ path: String) -> ApplicationChoice {
        ApplicationChoice(bundleIdentifier: id, name: name, url: URL(filePath: path))
    }
    static let installed = [
        app("com.apple.Safari", "Safari", "/Applications/Safari.app"),
        app("com.apple.dt.Xcode", "Xcode", "/Applications/Xcode.app"),
        app("com.apple.Notes", "Notes", "/System/Applications/Notes.app"),
        app("com.apple.mail", "Mail", "/System/Applications/Mail.app"),
        app("com.apple.Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app"),
        app("com.apple.calculator", "Calculator", "/System/Applications/Calculator.app"),
        app("com.apple.iCal", "Calendar", "/System/Applications/Calendar.app"),
        app("com.apple.TextEdit", "TextEdit", "/System/Applications/TextEdit.app"),
    ]
}
