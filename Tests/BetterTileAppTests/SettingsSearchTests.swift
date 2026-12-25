import BetterTileCore
import Testing
@testable import BetterTileApp

extension SettingsDestination {
    /// True when the Settings search lists this page or something on it.
    @MainActor func isFound(by text: String) -> Bool {
        let found = SettingsSearchIndex.index.results(for: text)
        return found.kind == .blank
            || found.kind == .matches && found.hits.contains { SettingsSearchIndex.entries[$0.entry].page == self }
    }
}

@MainActor @Test(.appTestApplication) func shortcutSearchRoutesToTheNewPage() {
    for term in ["left half", "shortcut", "keyboard", "master toggle",
                 "Show Tab Bar", "Next Tab", "Previous Tab", "Move Tab", "Reset All Shortcuts"] {
        #expect(SettingsDestination.shortcuts.isFound(by: term))
    }
    for term in ["left half", "shortcut", "master toggle"] {
        #expect(!SettingsDestination.general.isFound(by: term))
        #expect(!SettingsDestination.windowLayout.isFound(by: term))
    }
    #expect(SettingsDestination.layoutWheel.isFound(by: "shortcut"))
    #expect(SettingsDestination(rawValue: "Window Layout") == .windowLayout)
    #expect(SettingsDestination(rawValue: "Shortcuts") == .shortcuts)
}

