import BetterTileCore
import BetterTileMacOS
import Foundation
import Testing
@testable import BetterTileApp

/// What people type, and the setting they want. The index has to hold up on words it does not list, so the
/// second table is wider than the settings' own names.
@MainActor @Suite struct SettingsSearchQueryTests {
    /// Queries and answers. "Page:" names a page; "Group:" a group.
    static let given: [(String, [String])] = [
        ("dim", ["Dim other windows"]), ("halo", ["Halo"]), ("blur", ["Glass transparency", "Use Liquid Glass"]),
        ("gaps", ["Pane gap"]), ("cmd tab", ["Switch windows"]), ("dark mode", ["BetterTile appearance"]),
        ("switch desktop", ["Page:Desktop Bar"]), ("start at login", ["Launch at login"]),
        ("open on startup", ["Launch at login"]), ("auto update", ["Automatically check for updates"]),
        ("hide icon", ["Show menu bar icon", "Show Dock icon"]), ("dock icon", ["Show Dock icon"]),
        ("change icon", ["App icon"]), ("transparent", ["Glass transparency"]), ("liquid glass", ["Use Liquid Glass"]),
        ("spacing", ["Pane gap"]), ("thumbnails", ["Pictures from other desktops", "Page:Window Previews"]),
        ("screen recording", ["Screen Recording"]), ("hot corner", ["Group:Screen edge actions"]),
        ("edges", ["Group:Screen edge actions"]), ("snap", ["Drag snapping", "Page:Snap Zones"]), ("magnet", ["Drag snapping"]),
        ("double click title bar", ["Double-click the top of a window to maximize or restore"]),
        ("left half", ["Left Half"]), ("maximise", ["Maximize"]), ("keybinding", ["Page:Shortcuts"]),
        ("hotkeys off", ["BetterTile keyboard shortcuts"]), ("radial menu", ["Page:Layout Wheel"]),
        ("wheel trigger", ["Mouse trigger", "Modifier keys"]), ("middle click", ["Mouse trigger"]),
        ("how long to hold", ["Hold delay"]), ("exclude app", ["Page:Per-App Rules"]), ("ignore zoom", ["Page:Per-App Rules"]),
        ("tabs", ["Tab bar presentation"]),
        // Window Layout names the same setting "Default mode".
        ("tiling", ["Default window mode", "Default mode"]),
        ("border colour", ["Color", "Border"]), ("outline", ["Border"]),
        ("animation", ["Group:Focus effects", "Window motion"]),
        ("second monitor", ["Show on", "Display", "Keep desktop modes when displays change"]),
        ("save layout", ["Page:Saved Layouts"]), ("restore windows", ["Ask to Restore on Launch", "Page:Saved Layouts"]),
        ("tutorial", ["Setup Assistant"]), ("version", ["Version"]), ("privacy", ["Group:Privacy"]),
        ("tranparency", ["Glass transparency"]), ("shortcts", ["Page:Shortcuts"]),
    ]

    static let more: [(String, [String])] = [
        ("padding", ["Pane gap"]), ("space between windows", ["Pane gap"]), ("margins", ["Pane gap"]),
        ("glow", ["Halo"]), ("darken background", ["Dim other windows"]), ("highlight active window", ["Group:Focus effects", "Show focus effects"]),
        ("thick border", ["Border"]), ("gradient", ["Border style"]), ("alt tab", ["Switch windows", "Page:Window Switcher"]),
        ("⌘tab", ["Switch windows", "Page:Window Switcher"]), ("app switcher", ["Switch windows", "Page:Window Switcher"]),
        ("grid view", ["Group:View"]), ("bigger switcher", ["Group:Switcher size"]), ("dark theme", ["BetterTile appearance"]),
        ("light mode", ["BetterTile appearance"]), ("full screen", ["Maximize"]), ("fullscreen", ["Maximize"]),
        ("centre window", ["Center"]), ("center", ["Center"]), ("next monitor", ["Next Display"]), ("move to other screen", ["Next Display", "Previous Display"]),
        ("top left quarter", ["Top Left Quarter"]), ("two thirds", ["Left Two Thirds", "Right Two Thirds"]), ("next tab", ["Next Tab"]),
        ("make wider", ["Grow Width"]), ("undo", ["Restore", "Group:Last Apply"]), ("autostart", ["Launch at login"]),
        ("boot", ["Launch at login"]), ("login", ["Launch at login"]), ("check for updates", ["BetterTile updates", "Automatically check for updates"]),
        ("menubar", ["Page:Menu Bar"]), ("menu bar icon", ["Show menu bar icon", "Group:Menu bar icons"]), ("status bar", ["Page:Menu Bar"]),
        ("blue dot", ["Update mark"]), ("reorder menu", ["Group:Your menu"]), ("notifications", ["Result pills"]),
        ("toast", ["Result pills"]), ("onboarding", ["Setup Assistant"]), ("electron", ["Enhanced accessibility"]),
        ("chrome", ["Enhanced accessibility"]), ("permissions", ["Accessibility", "Screen Recording"]), ("open source", ["License"]),
        ("telemetry", ["Group:Privacy"]), ("equal size", ["Balance on new window"]), ("swap windows", ["Swap delay"]),
        ("columns", ["Starting layout"]), ("auto hide tab bar", ["Tab bar presentation"]), ("resize preview", ["Window feedback"]),
        ("live resize", ["Window feedback"]), ("smooth", ["Window motion"]), ("disable animations", ["Window motion"]),
        ("divider", ["Divider width"]), ("handle size", ["Divider width"]), ("opacity", ["Glass transparency"]),
        ("snap distance", ["Group:Activation area"]), ("corner size", ["Corner reach"]), ("disable snapping", ["Drag snapping"]),
        ("pie menu", ["Page:Layout Wheel", "Layout Wheel"]), ("wheel size", ["Size"]), ("wheel colour", ["Style", "Highlight color"]),
        ("wobble", ["Wobble speed", "Wobble length"]), ("long press", ["Hold delay"]), ("mouse button", ["Mouse trigger"]),
        ("float app", ["Page:Per-App Rules"]), ("blacklist", ["Page:Per-App Rules"]), ("dont tile app", ["Page:Per-App Rules"]),
        ("plug in monitor", ["Apply when these displays connect", "Keep desktop modes when displays change"]), ("wake", ["Also after wake"]),
        ("import json", ["Group:Create your first layout"]), ("app groups", ["Group:App Groups"]), ("reopen windows after restart", ["Ask to Restore on Launch", "Page:Workspaces"]),
        ("name desktop", ["Desktop name"]), ("rename space", ["Desktop name"]), ("mission control", ["Page:Workspaces"]),
        ("forget setup", ["Saved data"]), ("dock preview", ["Page:Window Previews", "Show windows on hover"]),
        ("hover dock", ["Show windows on hover", "Group:Dock hover"]), ("preview size", ["Preview Size", "Group:Picture size"]),
        ("desktop numbers", ["Show Desktop Bar", "Group:Desktop style"]), ("collapse bar", ["Show chevron"]), ("match dock", ["Match Dock size"]),
        ("always visible", ["Stay visible"]), ("bar position", ["Placement"]), ("one window", ["When a desktop has one window"]),
        ("dock space", ["Leave space for Dock"]), ("new window position", ["New window side"]), ("new windows go left", ["New window side"]), ("appearence", ["BetterTile appearance", "Appearance"]),
        ("maximze", ["Maximize"]), ("bordr", ["Border"]), ("dimmng", ["Dim other windows"]), ("switchr", ["Page:Window Switcher", "Switch windows"]),
        ("lauch at login", ["Launch at login"]), ("colour", ["Color"]), ("grey out other windows", ["Dim other windows"]),
        ("screenshots", ["Show overlays in screen recordings"]), ("ripple", ["Ripples"]), ("reset shortcuts", ["Group:Shortcuts"]),
        ("workspace", ["Page:Workspaces", "Group:Workspace"]), ("license", ["License"]), ("title bar", ["Double-click the top of a window to maximize or restore"]),
        ("tile left", ["Left Half"]), ("minimized windows", ["Switch windows"]), ("windows on other desktops", ["Include windows on other desktops"]),
    ]

    /// Phrases that once found nothing useful. Each must stay found.
    nonisolated static let fixed: [(String, [String])] = [
        ("gap too big", ["Pane gap"]), ("wheel too small", ["Size"]), ("grow window", ["Grow Width", "Grow Height"]),
        ("make window bigger", ["Grow Width", "Grow Height"]), ("make window smaller", ["Shrink Width", "Shrink Height"]), ("remove shortcut", ["Group:Shortcuts", "Page:Shortcuts"]),
        ("delete shortcut", ["Group:Shortcuts", "Page:Shortcuts"]),
        ("diagnostics", ["Group:Your menu"]), ("report a bug", ["Group:Your menu"]), ("troubleshooting", ["Group:Your menu"]),
    ]

    /// A command leads to its shortcut. A setting or a page with the same title comes first.
    @Test(arguments: AppCommand.catalog.filter { $0.exclusion(on: .shortcut) == nil } + [.desktop(1), .desktop(3)])
    func aCommandIsFoundByItsTitle(_ command: AppCommand) throws {
        let hits = SettingsSearchIndex.index.results(for: command.title).hits.map { SettingsSearchIndex.entries[$0.entry] }
        let title = command == .desktop(3) ? "Desktop 1" : command.title
        let place = try #require(hits.firstIndex { $0.page == .shortcuts && $0.title == title }, "\(command.title) is not found")
        let namesakes = SettingsSearchIndex.entries.filter { $0.page != .shortcuts && $0.title.lowercased() == command.title.lowercased() }
        let shown = hits.prefix(4).map { "\($0.page.rawValue): \($0.title)" }
        if namesakes.isEmpty {
            #expect(place == 0, "\(command.title): \(shown)")
        } else {
            #expect(place < 3 && namesakes.contains { $0.key == hits[0].key }, "\(command.title): \(shown)")
        }
        #expect(hits[place].reveal == .shortcutGroup(try #require(CommandSection.allCases.first {
            $0.catalog(on: .shortcut).contains(command) || ($0 == .desktops && command.title.hasPrefix("Desktop "))
        })))
    }

    static func name(_ entry: SettingsSearchEntry) -> String {
        switch entry.key.kind {
        case .page: "Page:" + entry.title
        case .group: "Group:" + entry.title
        case .setting: entry.title
        }
    }

    static func top(_ query: String, _ count: Int = 3) -> [String] {
        SettingsSearchIndex.index.results(for: query).hits.prefix(count).map { name(SettingsSearchIndex.entries[$0.entry]) }
    }

    /// The share of `queries` whose answer is first, and in the first three.
    static func share(_ queries: [(String, [String])]) -> (first: Double, three: Double, misses: String) {
        var first = 0, three = 0, misses: [String] = []
        for (query, wanted) in queries {
            let top = top(query)
            if let best = top.first, wanted.contains(best) { first += 1 } else { misses.append("\(query): \(top)") }
            if top.contains(where: wanted.contains) { three += 1 } else { misses.append("NOT IN THREE \(query): \(top)") }
        }
        let count = Double(queries.count)
        return (Double(first) / count, Double(three) / count, misses.joined(separator: "\n"))
    }

    @Test(arguments: [true, false]) func peopleFindTheSettingTheyMean(given: Bool) {
        let result = Self.share(given ? Self.given : Self.more + Self.fixed)
        let report = Comment(rawValue: "first \(result.first), three \(result.three)\n\(result.misses)")
        #expect(result.first >= 0.8, report)
        #expect(result.three >= 0.95, report)
    }
}

extension SettingsSearchQueryTests {
}
