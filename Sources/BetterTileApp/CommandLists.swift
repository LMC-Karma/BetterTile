// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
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
    /// The panes of a Saved Layout. Without them it shows the symbol for any layout.
    var panes: [NormalizedRect]?

    var body: some View {
        if case let .window(action) = command {
            WindowActionGlyph(action: action)
        } else {
            // An image, as in the mode picker. A `Canvas` can stay empty for a
            // moment the first time that a panel shows it.
            (command.drawnImage(canvasSize: 20, weight: .semibold, panes: panes).map(Image.init(nsImage:)) ?? Image(systemName: command.symbolName))
                // The weight of the window actions, which stand beside these.
                .font(.system(size: 15, weight: .semibold))
                .symbolRenderingMode(.monochrome)
                .frame(width: 30, height: 26)
                .accessibilityHidden(true)
        }
    }
}

@MainActor extension AppCommand {
    /// The picture of a command that has one of its own. Everything else has a symbol.
    func drawnImage(canvasSize: CGFloat, weight: LayoutGlyphWeight = .regular, panes: [NormalizedRect]?) -> NSImage? {
        layoutGlyph?.templateImage(canvasSize: canvasSize, weight: weight)
            ?? panes.map { SavedLayoutGlyph.image(of: $0, canvasSize: canvasSize, weight: weight) }
    }

    /// The same icon for a native menu, at the size of the symbols that a menu shows.
    func menuImage(panes: [NormalizedRect]? = nil) -> NSImage? {
        drawnImage(canvasSize: CGFloat(LayoutGlyph.canvasSize(besideSymbolSize: 13)), panes: panes)
            ?? NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
    }
}

extension BetterTileModel {
    /// The panes of the Saved Layout that a command applies. The library is already in memory.
    func savedLayoutPanes(_ command: AppCommand) -> [NormalizedRect]? {
        guard case let .savedLayout(file) = command, savedLayoutsEnabled else { return nil }
        return savedLayoutActions.entries.first { $0.file == file }.map { SavedLayoutGlyph.panes(of: $0.document) }
    }
}

/// A Saved Layout as an icon: a display with its panes, in the lines of
/// `LayoutGlyph`. The panes are lightly filled, as in the picture of the
/// layout, so that it does not look like a starting layout of Tabbed.
@MainActor enum SavedLayoutGlyph {
    /// A floating window can cover every pane of a layout, and an icon is too
    /// small to show both. So the windows count only in a layout without panes.
    static func panes(of document: SavedLayoutDocument) -> [NormalizedRect] {
        if let layout = document.layout { return SavedLayoutCanvas.leaves(layout).map(\.rect) }
        return SavedLayoutMenuThumbnailMetrics.frames(of: document).map(\.rect)
    }

    /// AppKit can draw the image on any thread.
    nonisolated static func image(of panes: [NormalizedRect], canvasSize: CGFloat, weight: LayoutGlyphWeight) -> NSImage {
        let unit = canvasSize / LayoutGlyph.canvasUnits, line = CGFloat(weight.strokeAtReferenceSize) * unit
        let display = NSRect(x: 1.75 * unit, y: 4.25 * unit, width: 20.5 * unit, height: 15.5 * unit)
        let image = NSImage(size: NSSize(width: canvasSize, height: canvasSize), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let radius = CGFloat(LayoutGlyph.paneRadius) * unit
            let outline = CGPath(roundedRect: display, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.setLineWidth(line)
            context.setFillColor(gray: 0, alpha: 0.25)
            context.saveGState()
            context.addPath(outline)
            context.clip()
            for pane in panes {
                let rect = CGRect(x: display.minX + pane.x * display.width, y: display.minY + pane.y * display.height,
                                  width: pane.width * display.width, height: pane.height * display.height)
                // A later window lies over the earlier ones.
                context.clear(rect)
                context.fill(rect)
                context.stroke(rect)
            }
            context.restoreGState()
            context.addPath(outline)
            context.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }
}
