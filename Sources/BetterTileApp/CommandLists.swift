// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// The groups in which Settings lists every command: the window actions as
/// before, then the rest of the catalog.
enum CommandSection: String, CaseIterable, Identifiable, Sendable {
    case halves, thirds, quarters, sixths, positionAndSize, move, resize, displaysAndRestore, tabs
    case layouts, savedLayouts, desktops, setup, switches, application

    var id: Self { self }
    private var windowGroup: WindowActionGroup? { .init(rawValue: rawValue) }

    var title: String {
        switch self {
        case .layouts: "Modes & Layouts"
        case .savedLayouts: "Saved Layouts"
        case .desktops: "Desktops"
        case .setup: "Setup"
        case .switches: "Turn On or Off"
        case .application: "BetterTile"
        default: windowGroup?.title ?? ""
        }
    }

    /// The commands that need no value from the user's own data.
    func catalog(on surface: AppCommandSurface) -> [AppCommand] {
        if let windowGroup { return windowGroup.actions.map(AppCommand.window) }
        return AppCommand.catalog.filter { $0.group.rawValue == rawValue && $0.exclusion(on: surface) == nil }
    }
}

extension BetterTileModel {
    /// The sections with the user's own Saved Layouts, desktops and workspaces.
    /// A command that is in use stays listed after its layout or desktop is
    /// gone, so that the user can remove it.
    func commandSections(on surface: AppCommandSurface) -> [(section: CommandSection, commands: [AppCommand])] {
        var used = surface == .panel ? panelCommands : commandSettings.settings.shortcuts.keys.map(AppCommand.init(id:))
        // While Saved Layouts is off, its library is not read. A layout with a shortcut stays listed.
        if surface == .shortcut, !savedLayoutsEnabled {
            used += savedLayoutActions.store.values.filter { $0.value.shortcut != nil }.keys.sorted().map { .savedLayout(file: $0) }
        }
        return CommandSection.allCases.compactMap { section in
            var commands = section.catalog(on: surface)
            switch section {
            case .savedLayouts:
                let files = savedLayoutActions.entries.map { AppCommand.savedLayout(file: $0.file) }
                commands = files + used.filter { if case .savedLayout = $0 { !files.contains($0) } else { false } } + commands
            case .desktops:
                let stored = used.compactMap { if case let .desktop(number) = $0 { number } else { nil } }
                let highest = max(1, highestDesktopNumber)
                // A stored number has no limit, so only the number itself gets a row.
                let numbers = (Array(1...highest) + stored.filter { $0 > highest }.sorted()).map(AppCommand.desktop)
                let named = workspaceRuntime?.bindings.catalog.entries.filter { $0.customName != nil }.map { AppCommand.workspace($0.id.rawValue) } ?? []
                let gone = used.filter { if case .workspace = $0 { !named.contains($0) } else { false } }
                let steps: [AppCommand] = [.action(.previousDesktop), .action(.nextDesktop)]
                commands = steps + numbers + named + gone + commands.filter { !steps.contains($0) }
            default: break
            }
            return commands.isEmpty ? nil : (section, commands)
        }
    }

    /// The sections and commands that a list shows for a search. Window actions
    /// share their search words, so for them only the title and group count.
    /// A page that already has all sections passes them, because building them reads the desktops.
    func commandSections(on surface: AppCommandSurface, matching search: String,
                         in known: [(section: CommandSection, commands: [AppCommand])]? = nil) -> [(section: CommandSection, commands: [AppCommand])] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines), all = known ?? commandSections(on: surface)
        guard !query.isEmpty else { return all }
        return all.compactMap { section, commands in
            if section.title.localizedStandardContains(query) { return (section, commands) }
            let found = commands.filter { command in
                if self.commands.title(command).localizedStandardContains(query) { return true }
                if case .window = command { return false }
                return command.searchWords.localizedStandardContains(query)
            }
            return found.isEmpty ? nil : (section, found)
        }
    }

    // MARK: Shortcuts of every command

    /// The shortcut that the user set, from the file that holds it.
    func shortcut(for command: AppCommand) -> BetterTileCore.KeyboardShortcut? {
        switch command {
        case let .window(action): configuration.shortcuts.first { $0.action == action }?.shortcut
        case let .savedLayout(file): savedLayoutActions.store.settings(for: file).shortcut
        default: commandSettings.settings.shortcuts[command.id]
        }
    }

    /// Returns the reason when nothing changed.
    @discardableResult func setShortcut(_ key: BetterTileCore.KeyboardShortcut?, for command: AppCommand) -> String? {
        switch command {
        case let .window(action):
            assign(shortcut: key, to: action)
            return shortcut(for: command) == key ? nil : statusMessage
        case let .savedLayout(file):
            var settings = savedLayoutActions.store.settings(for: file)
            settings.shortcut = key
            return setSavedLayoutActions(file, settings) ? nil : savedLayoutActions.message
        default: return setCommandShortcut(command, key)
        }
    }

    func shortcutProblem(for command: AppCommand) -> String? {
        switch command {
        case let .window(action): shortcutProblem(action)
        case let .savedLayout(file): savedLayoutShortcutProblem(file)
        default: commandShortcutProblem(command)
        }
    }
}

/// The picture of a command in the panel, in its editor and in Shortcuts.
struct CommandGlyph: View {
    let command: AppCommand

    var body: some View {
        switch command {
        case let .window(action): WindowActionGlyph(action: action)
        case let .mode(mode): layout(.mode(mode))
        case let .preset(preset): layout(.layout(preset))
        default:
            Image(systemName: command.symbolName)
                .font(.system(size: 15))
                .frame(width: 30, height: 26)
                .accessibilityHidden(true)
        }
    }

    /// An image, as in the mode picker. A `Canvas` can stay empty for a moment
    /// the first time that a panel shows it.
    private func layout(_ glyph: LayoutGlyph) -> some View {
        Image(nsImage: glyph.templateImage(canvasSize: 20))
            .frame(width: 30, height: 26)
            .accessibilityHidden(true)
    }
}
