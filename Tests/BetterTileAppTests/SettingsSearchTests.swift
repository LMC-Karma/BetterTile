import BetterTileCore
import Testing
@testable import BetterTileApp

@Test(.appTestApplication) func settingsSearchNormalizesQueriesAndPreservesDestinationMapping() {
    #expect(SettingsDestination.general.matchesSearch("  ACCESSIBILITY\n"))
    #expect(SettingsDestination.snapZones.matchesSearch("  DRAG SNAPPING  "))
    #expect(SettingsDestination.windowLayout.matchesSearch("Default mode"))
    #expect(SettingsDestination.windowLayout.matchesSearch("mode"))
    #expect(SettingsDestination.menuBar.matchesSearch("reorder"))
    #expect(SettingsDestination.layoutWheel.matchesSearch("middle click"))
    #expect(SettingsDestination.applicationRules.matchesSearch("exclude"))
    #expect(SettingsDestination.allCases.allSatisfy { $0.matchesSearch(" \n") })
    #expect(SettingsDestination.allCases.allSatisfy { !$0.matchesSearch("unmatched-setting-query") })
}

@Test(.appTestApplication, arguments: [
    (SettingsDestination.general, [
        "Startup", "Launch at login", "Show Dock icon", "App icon", "Show overlays in screen recordings",
        "Result pills", "Only problems",
        "Appearance", "BetterTile appearance", "Keyboard", "Setup Assistant",
        "Updates", "Automatically check for updates", "BetterTile updates", "Development details",
        "Compatibility", "Enhanced accessibility", "Privacy", "What BetterTile can see", "About", "Version",
    ]),
    (.windowLayout, [
        "Window mode", "Default mode", "When a desktop has one window", "New window side", "Balance on new window",
        "Swap delay", "Apply starting layout", "Tab bar presentation", "Restore pane size when switching tabs",
        "Keep desktop modes when displays change", "Leave space for Dock", "Resize", "Resize adjacent windows together", "Window feedback", "Window motion", "Divider width",
        "Appearance", "Use Liquid Glass", "Glass transparency", "Pane gap", "Starting layout",
    ]),
    (.snapZones, [
        "Drag snapping", "Zones", "Activation area", "Window top",
        "Double-click the top of a window to maximize or restore", "Edge", "Reach", "Custom",
    ]),
    (.layoutWheel, [
        "Layout Wheel", "Open the wheel", "Keyboard modifiers", "Modifier keys", "Hold delay", "Mouse trigger",
        "Middle click", "Option + Middle click", "Content", "Custom", "Grouped", "Levels", "One Level", "Two Levels",
        "Edit wheel", "Visible fans", "All fans", "One fan", "Swap Inner and Outer Rings", "Reset Layout Wheel",
        "Group contents", "Wheel appearance", "Style", "Appearance", "Size", "Fine-Tuning", "Look", "Motion", "Feel",
        "Sub-menus", "Reset appearance",
    ]),
    (.applicationRules, ["Enabled", "Participation", "Matching live windows"]),
    (.menuBar, ["Menu bar icons", "Show menu bar icon", "Icon style", "Update mark", "Show Repair Layout icon"]),
])
func everyVisibleRowLabelFindsItsPage(destination: SettingsDestination, labels: [String]) {
    for label in labels {
        #expect(destination.matchesSearch(label), "\(destination.rawValue) must match its row “\(label)”")
    }
}

@Test(.appTestApplication) func shortcutSearchRoutesToTheNewPage() {
    for term in ["left half", "shortcut", "keyboard", "enable", "disable", "master toggle",
                 "Show Tab Bar", "Next Tab", "Previous Tab", "Move Tab", "Reset All Shortcuts"] {
        #expect(SettingsDestination.shortcuts.matchesSearch(term))
    }
    for term in ["left half", "shortcut", "master toggle"] {
        #expect(!SettingsDestination.general.matchesSearch(term))
        #expect(!SettingsDestination.windowLayout.matchesSearch(term))
    }
    #expect(SettingsDestination.layoutWheel.matchesSearch("shortcut"))
    #expect(SettingsDestination(rawValue: "Window Layout") == .windowLayout)
    #expect(SettingsDestination(rawValue: "Shortcuts") == .shortcuts)
}

@Test(.appTestApplication) func settingsSearchReturnsAllMatchingPagesInCatalogueOrder() {
    #expect(SettingsDestination.matchingPages(for: "") == SettingsDestination.allCases)
    #expect(SettingsDestination.matchingPages(for: " \n") == SettingsDestination.allCases)
    #expect(SettingsDestination.matchingPages(for: "  SAVED\n") == [.snapZones, .savedLayouts])
    #expect(SettingsDestination.matchingPages(for: "left  half").isEmpty)
    #expect(SettingsDestination.matchingPages(for: "réorder").isEmpty)
    #expect(SettingsDestination.matchingPages(for: "unmatched-setting-query").isEmpty)
}

