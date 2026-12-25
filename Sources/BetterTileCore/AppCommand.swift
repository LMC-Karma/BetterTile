// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// A place where the user can put a command.
public enum AppCommandSurface: String, CaseIterable, Sendable {
    case wheel, panel, shortcut, desktopBar
}

public enum AppCommandGroup: String, CaseIterable, Sendable {
    case window, tabs, layouts, savedLayouts, desktops, setup, switches, application
}

/// One named action that every surface runs and explains in the same way.
/// It is stored as its ID, so never change an ID that has shipped.
public enum AppCommand: Hashable, Sendable, Identifiable {
    case window(WindowAction)
    case mode(LayoutMode)
    case preset(TabbedPreset)
    case toggle(Switch)
    case action(Action)
    case savedLayout(file: String)
    /// Counts from one, as the Desktop Bar does.
    case desktop(Int)
    case workspace(UUID)
    /// From a newer version. It is kept on save and never runs.
    case unknown(String)

    public enum Switch: String, CaseIterable, Sendable {
        case dragSnapping, linkedResize, windowPreviews, halo, border, dimming, glide
        case desktopBar, desktopBarFold
    }

    public enum Action: String, CaseIterable, Sendable {
        case repairLayout = "layout.repair"
        case chooseLayout = "layout.choose"
        case undoApply = "savedLayout.undo"
        case stopFollowing = "savedLayout.stopFollowing"
        case saveCurrentLayout = "savedLayout.save"
        case savedLayoutsMenu = "savedLayout.menu"
        case desktopsMenu = "desktop.menu"
        case nextDesktop = "desktop.next"
        case previousDesktop = "desktop.previous"
        case addDesktop = "desktop.add"
        case nameDesktop = "desktop.name"
        case saveSetup = "setup.save"
        case restoreSetup = "setup.restore"
        case windowSwitcher = "switcher.open"
        case nextPreset = "wheel.nextPreset"
        case openSettings = "settings.open"
    }

    /// Every command that needs no value from the user's own data. Saved
    /// Layouts, numbered desktops and workspaces are listed by the app.
    /// Linked mode still decodes, but nothing offers it.
    public static let catalog: [AppCommand] = WindowAction.allCases.map(Self.window)
        + LayoutMode.availableModes.map(Self.mode) + TabbedPreset.allCases.map(Self.preset)
        + Action.allCases.map(Self.action) + Switch.allCases.map(Self.toggle)

    public var id: String {
        switch self {
        case let .window(action): "window." + action.rawValue
        case let .mode(mode): "mode." + mode.rawValue
        case let .preset(preset): "tabbed." + preset.rawValue
        case let .toggle(value): "switch." + value.rawValue
        case let .action(action): action.rawValue
        case let .savedLayout(file): Self.savedLayoutPrefix + file
        case let .desktop(number): Self.desktopPrefix + String(number)
        case let .workspace(id): Self.workspacePrefix + id.uuidString
        case let .unknown(id): id
        }
    }

    private static let savedLayoutPrefix = "savedLayout.apply:"
    private static let desktopPrefix = "desktop.number:"
    private static let workspacePrefix = "workspace.open:"
    private static let fixed = Dictionary(uniqueKeysWithValues: (catalog + [.mode(.linked)]).map { ($0.id, $0) })

    public init(id: String) {
        func value(_ prefix: String) -> String? {
            id.hasPrefix(prefix) && id.count > prefix.count ? String(id.dropFirst(prefix.count)) : nil
        }
        if let command = Self.fixed[id] {
            self = command
        } else if let file = value(Self.savedLayoutPrefix) {
            self = .savedLayout(file: file)
        } else if let number = value(Self.desktopPrefix).flatMap(Int.init), number > 0, id == Self.desktopPrefix + String(number) {
            self = .desktop(number)
        } else if let uuid = value(Self.workspacePrefix).flatMap(UUID.init(uuidString:)) {
            self = .workspace(uuid)
        } else {
            self = .unknown(id)
        }
    }

    public static let unknownReason = "Not available in this version."

    /// The name without the user's own data. The app replaces it for a Saved
    /// Layout, a workspace and a desktop that has a name.
    public var title: String {
        switch self {
        case let .window(action): action.title
        case let .mode(mode): mode.title
        case let .preset(preset): preset.title
        case let .toggle(value): value.title
        case let .action(action): action.title
        case .savedLayout: "Saved Layout"
        case let .desktop(number): "Desktop \(number)"
        case .workspace: "Workspace"
        case .unknown: "Unknown Command"
        }
    }

    /// The command asks for something first, so a list shows three dots.
    public var opensPrompt: Bool { self == .action(.addDesktop) || self == .action(.nameDesktop) }

    /// Other words that find the command. The title is always searched.
    public var searchWords: String {
        switch self {
        case let .window(action):
            action.isTabCommand || action == .showTabBar ? "tab, tabbed" : "window, move, resize, snap, tile"
        case .mode: "mode, layout, tiling"
        case .preset: "tabbed, panes, split, layout"
        case let .toggle(value): value.searchWords
        case let .action(action): action.searchWords
        case .savedLayout: "apply, saved layout, arrangement"
        case .desktop: "space, switch desktop, go to"
        case .workspace: "space, switch desktop, go to, named desktop"
        case .unknown: ""
        }
    }

    public var group: AppCommandGroup {
        switch self {
        case let .window(action): action.isTabCommand || action == .showTabBar ? .tabs : .window
        case .mode, .preset: .layouts
        case .savedLayout: .savedLayouts
        case .desktop, .workspace: .desktops
        case .toggle(.desktopBar), .toggle(.desktopBarFold): .desktops
        case .toggle: .switches
        case .unknown: .application
        case let .action(action):
            switch action {
            case .repairLayout, .chooseLayout: .layouts
            case .undoApply, .stopFollowing, .saveCurrentLayout, .savedLayoutsMenu: .savedLayouts
            case .desktopsMenu, .nextDesktop, .previousDesktop, .addDesktop, .nameDesktop: .desktops
            case .saveSetup, .restoreSetup: .setup
            case .windowSwitcher, .nextPreset, .openSettings: .application
            }
        }
    }

    /// Why the user cannot put this command there, or nil when it is allowed.
    public func exclusion(on surface: AppCommandSurface) -> String? {
        if case .unknown = self { return Self.unknownReason }
        if self == .action(.savedLayoutsMenu) || self == .action(.desktopsMenu) {
            return surface == .wheel ? nil : "This menu opens from the Layout Wheel only."
        }
        guard surface == .desktopBar else { return nil }
        switch self {
        case .window: return "The Desktop Bar has no target window."
        case .mode, .savedLayout, .desktop, .workspace, .toggle(.desktopBarFold), .unknown: return nil
        case .preset, .toggle(.desktopBar), .action(.repairLayout), .action(.chooseLayout), .action(.undoApply),
             .action(.stopFollowing), .action(.saveCurrentLayout), .action(.windowSwitcher), .action(.openSettings):
            return "The Desktop Bar shows desktops, modes and Saved Layouts only."
        case .toggle: return "This is a setting, not a desktop."
        case let .action(action):
            switch action {
            case .nextDesktop, .previousDesktop, .addDesktop, .nameDesktop: return nil
            case .saveSetup, .restoreSetup: return "A setup covers every display, not one Desktop Bar."
            default: return "The Desktop Bar does not change the Layout Wheel."
            }
        }
    }

    public var surfaces: Set<AppCommandSurface> { Set(AppCommandSurface.allCases.filter { exclusion(on: $0) == nil }) }
}

extension AppCommand: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(id: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }
}

extension AppCommand.Switch {
    public var title: String {
        switch self {
        case .dragSnapping: "Drag Snapping"
        case .linkedResize: "Linked Resize"
        case .windowPreviews: "Window Previews"
        case .halo: "Focus Halo"
        case .border: "Border"
        case .dimming: "Dim Other Windows"
        case .glide: "Glide"
        case .desktopBar: "Show Desktop Bar"
        case .desktopBarFold: "Fold Desktop Bar"
        }
    }

    var searchWords: String {
        switch self {
        case .dragSnapping: "snap, drag to edge, turn on, turn off"
        case .linkedResize: "resize neighbors, turn on, turn off"
        case .windowPreviews: "thumbnails, pictures, screenshots, turn on, turn off"
        case .halo: "glow, focus, highlight, turn on, turn off"
        case .border: "outline, frame, focus, turn on, turn off"
        case .dimming: "darken, focus, spotlight, turn on, turn off"
        case .glide: "animation, motion, spring, smooth, turn on, turn off"
        case .desktopBar: "dock, hide, spaces"
        case .desktopBarFold: "collapse, unfold, expand, hide"
        }
    }
}

extension AppCommand.Action {
    public var title: String {
        switch self {
        case .repairLayout: "Repair Layout"
        case .chooseLayout: "Choose Layout"
        case .undoApply: "Undo Apply"
        case .stopFollowing: "Stop Following"
        case .saveCurrentLayout: "Save Current Layout"
        case .savedLayoutsMenu: "Saved Layouts"
        case .desktopsMenu: "Desktops"
        case .nextDesktop: "Next Desktop"
        case .previousDesktop: "Previous Desktop"
        case .addDesktop: "Add a Desktop"
        case .nameDesktop: "Name This Desktop"
        case .saveSetup: "Save Current Setup"
        case .restoreSetup: "Restore Setup"
        case .windowSwitcher: "Window Switcher"
        case .nextPreset: "Next Preset"
        case .openSettings: "Open Settings"
        }
    }

    var searchWords: String {
        switch self {
        case .repairLayout: "fix, tidy, arrange, retile"
        case .chooseLayout: "layout gallery, tabbed, panes"
        case .undoApply: "revert, saved layout, back"
        case .stopFollowing: "saved layout, detach"
        case .saveCurrentLayout: "capture, new saved layout"
        case .savedLayoutsMenu: "menu, list, apply"
        case .desktopsMenu: "menu, list, spaces, workspaces"
        case .nextDesktop: "space, right, switch desktop"
        case .previousDesktop: "space, left, switch desktop"
        case .addDesktop: "new space, create desktop"
        case .nameDesktop: "workspace, rename, edit workspace"
        case .saveSetup: "remember windows, all desktops, workspace"
        case .restoreSetup: "reopen windows, all desktops, workspace"
        case .windowSwitcher: "alt tab, command tab, switch windows"
        case .nextPreset: "layout wheel, change wheel"
        case .openSettings: "preferences, options"
        }
    }
}
