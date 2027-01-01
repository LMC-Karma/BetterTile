// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Every feature and command of the menu bar panel and its menus has an icon,
/// and no two commands share a symbol.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct MenuPanelIconTests {
    /// The catalog, and one of each kind that the user's own data adds.
    private static let commands: [AppCommand] = AppCommand.catalog + (1...9).map(AppCommand.desktop)
        + [.savedLayout(file: "Writing.json"), .workspace(UUID()), .unknown("later")]

    /// The same symbol at two sizes has different pixels but looks the same to a person.
    @Test func noTwoCommandsShareASymbol() {
        let symbols = Dictionary(grouping: Self.commands.filter { $0.layoutGlyph == nil }, by: \.symbolName)
        for (name, commands) in symbols where commands.count > 1 {
            // Several window actions have one symbol and a drawing each.
            if commands.allSatisfy({ if case .window = $0 { true } else { false } }) { continue }
            Issue.record("\(name): \(commands.map(\.id).joined(separator: ", "))")
        }
    }

    @Test func everySymbolIsOnMacOS15() throws {
        let folder = URL(filePath: "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources")
        func read(_ file: String) throws -> [String: Any] {
            try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: folder.appending(path: file)), format: nil) as? [String: Any])
        }
        let list = try read("name_availability.plist")
        // An image knows a renamed symbol by its newest name only.
        let olderNames = Dictionary(grouping: try read("name_aliases.strings").compactMap { old, new in (new as? String).map { (new: $0, old: old) } }, by: \.new)
        let years = try #require(list["symbols"] as? [String: String]), releases = try #require(list["year_to_release"] as? [String: [String: String]])
        let world = try CommandWorld()
        defer { world.close() }
        var names = Set(Self.commands.map(\.symbolName) + MenuPanelRow.allCases.map(\.symbolName))
        names.formUnion(try menus(of: world).flatMap(items).compactMap { $0.image?.symbolName })
        #expect(names.count > 80)
        for name in names {
            let all = ([name] + (olderNames[name] ?? []).map(\.old)).compactMap { years[$0].flatMap { releases[$0]?["macOS"] } }
            #expect(all.contains { $0.compare("15.0", options: .numeric) != .orderedDescending }, "\(name) needs macOS \(all)")
        }
    }

    // MARK: The rows

    private func panel(_ world: CommandWorld, dark: Bool = false) throws -> SettingsSnapshotHost {
        let desktops = MenuPanelDesktops(model: world.model)
        desktops.willOpen()
        return try SettingsSnapshotHost(MenuPanelContent(model: world.model, desktops: desktops, availableHeight: 900, openSettings: {}, quit: {}, close: {}) {
            MenuPanelCommandGrid(model: world.model, desktops: desktops, close: {})
        } notice: { EmptyView() }.environment(\.accessibilityEnabled, true), dark: dark, width: MenuPanelMetrics.width)
    }

    /// A panel with everything that it can show at once.
    private func fill(_ world: CommandWorld) {
        for file in [world.file, world.kept] {
            var settings = world.model.savedLayoutActions.store.settings(for: file)
            settings.showInMenuBar = true
            #expect(world.model.setSavedLayoutActions(file, settings))
        }
        world.model.savedLayoutActions.message = "The layout file changed. Open it again, then choose the windows that belong to each of its panes."
        world.model.presentActionResult(succeeded: true, successMessage: "Left Half", displayID: world.display.id)
    }

    /// Text that has no icon on purpose: the name, a state or a count at the end
    /// of a row, and the lines that only explain.
    private static func isPlain(_ text: String) -> Bool {
        ["BetterTile", "Manual", "Choose an action for the focused window.", "Window actions use the focused window."].contains(text)
            || text.hasSuffix(" selected") || text.hasPrefix("On: ") || text.hasPrefix("Focus an app window")
    }

    /// One line of text in the panel, with what stands in the column of the icons before it.
    private struct Row {
        var text: String
        var hasIcon, isGreen, touchesText, startsOnLine: Bool
    }

    /// Each row of a drawn panel. `buttons` are the ones to look at, by name. The others are pictures or plain words.
    private func rows(in host: SettingsSnapshotHost, buttons: Set<String>) throws -> [Row] {
        let picture = try host.render(), scale = CGFloat(picture.pixelsWide) / host.view.bounds.width
        let paper = try #require(picture.colorAt(x: Int(150 * scale), y: Int(8 * scale))?.usingColorSpace(.sRGB))
        // The rows are on white or on a card, so ink is what is far from both.
        func ink(_ x: ClosedRange<CGFloat>, _ y: ClosedRange<CGFloat>) -> [NSColor] {
            (Int(y.lowerBound * scale)..<Int(y.upperBound * scale)).flatMap { row in
                (Int(x.lowerBound * scale)..<Int(x.upperBound * scale)).compactMap { column in
                    guard let color = picture.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return nil }
                    let apart = abs(color.redComponent - paper.redComponent) + abs(color.greenComponent - paper.greenComponent)
                        + abs(color.blueComponent - paper.blueComponent)
                    return apart > 0.6 ? color : nil
                }
            }
        }
        return AXProbe.all(under: host.view).compactMap { node in
            let role = AXProbe.role(node), isButton = role == NSAccessibility.Role.button.rawValue
            guard isButton || [.staticText, .checkBox].map(\NSAccessibility.Role.rawValue).contains(role) else { return nil }
            let text = role == NSAccessibility.Role.staticText.rawValue ? AXProbe.string(node, NSSelectorFromString("accessibilityValue")) ?? "" : AXProbe.label(node)
            if text.isEmpty || Self.isPlain(text) || (isButton && !buttons.contains(text)) { return nil }
            let frame = host.window.convertFromScreen(AXProbe.frame(node)), height = host.view.bounds.height
            // A message can have several lines, and its icon belongs to the first.
            let line = isButton ? (height - frame.midY - 8)...(height - frame.midY + 8) : (height - frame.maxY)...(height - frame.maxY + min(frame.height, 16))
            var box = MenuPanelMetrics.padding + MenuPanelLabelStyle.inset
            if isButton, text != "Open Saved Layouts…" { box = frame.minX + MenuPanelLabelStyle.inset }
            if ["Settings", "Help", "Quit"].contains(text) {
                // The icon and the name are in the middle together. A name alone would start after this box.
                let name = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width
                let icon = ink((frame.midX - name / 2 - 12)...(frame.midX - name / 2 - 3), line)
                return Row(text: text, hasIcon: !icon.isEmpty, isGreen: false, touchesText: false, startsOnLine: true)
            }
            let icon = ink(box...(box + MenuPanelLabelStyle.iconWidth), line), start = box + MenuPanelLabelStyle.iconWidth + MenuPanelLabelStyle.spacing
            return Row(text: text, hasIcon: !icon.isEmpty, isGreen: icon.contains { $0.greenComponent > $0.redComponent + 0.3 && $0.greenComponent > $0.blueComponent + 0.2 },
                       touchesText: !ink((box + MenuPanelLabelStyle.iconWidth + 1)...(start - 0.5), line).isEmpty,
                       startsOnLine: !ink(start...(start + 6), line).isEmpty)
        }
    }

    private func expectIcons(_ rows: [Row]) {
        for row in rows {
            #expect(row.hasIcon, "\(row.text) has no icon")
            #expect(!row.touchesText, "\(row.text) or its icon is off its line")
            #expect(row.startsOnLine, "\(row.text) does not start on the line of the names")
        }
    }

    @Test(arguments: [(true, true), (false, false)]) func everyRowHasAnIconOnTheSameLine(access: Bool, full: Bool) throws {
        let world = try CommandWorld()
        defer { world.close() }
        if full { fill(world) }
        #expect(world.model.setPanelCommands([.window(.leftHalf)]) == nil)
        world.model.hasAccessibilityPermission = access
        let host = try panel(world)
        defer { host.close() }
        let rows = try rows(in: host, buttons: ["Desktops", "Layout Wheel preset", "Open Saved Layouts…", "Settings", "Help", "Quit"])
        expectIcons(rows)
        // Without access nobody can read the desktops, so that row is not there.
        let always = ["Window mode", "Drag snapping", "Window actions", "Layout Wheel preset", "Settings", "Help", "Quit"]
        #expect(Set(rows.map(\.text)).isSuperset(of: always + [access ? "Desktops" : "Accessibility required"] + (full ? ["Saved Layouts", "Open Saved Layouts…", "Left Half"] : [])))
        // The line about the active display, and the message about a layout file.
        #expect(rows.count == always.count + 2 + (full ? 4 : 0), "\(rows.map(\.text))")
    }

    // MARK: The menus

    private func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }

    /// `linked` gives this desktop a workspace with a layout. `busy` is a setup that runs, with a workspace that has no desktop.
    private func menus(of world: CommandWorld, linked: Bool = false, busy: Bool = false) throws -> [NSMenu] {
        if busy {
            world.runtime.bindings.addUnbound(.init(name: "Later"))
            world.runtime.setup.busy = true
        }
        if linked {
            let draft = try #require(world.runtime.continuitySettings(on: world.display.id))
            draft.keep = true
            #expect(world.runtime.saveContinuity(draft, name: "Desk", defaultFile: world.file) == nil)
        }
        let panel = CommandTarget(surface: .panel, display: world.display.id)
        let delegate = BetterTileAppDelegate(model: world.model, closeMenuPanel: { _ in })
        let context = delegate.makeContextMenu()
        let workspaces = world.runtime.makeMenu()
        world.runtime.menuNeedsUpdate(workspaces)
        return [world.commands.desktopsMenu(panel), world.commands.savedLayoutsMenu(panel), context, delegate.makeHelpMenu(), workspaces]
    }

    @Test(arguments: [false, true]) func everyMenuItemHasAnIconOfItsOwn(busy: Bool) throws {
        let world = try CommandWorld()
        defer { world.close() }
        defer { world.runtime.setup.busy = false }
        let menus = try menus(of: world, linked: !busy, busy: busy)
        if busy {
            let titles = try #require(menus.last).items.map(\.title)
            #expect(Set(titles).isSuperset(of: ["Cancel", "Use This Desktop for “Later”", "Create Desktop for “Later”…"]), "\(titles)")
        }
        for menu in menus {
            var seen: [Data: String] = [:]
            #expect(!menu.items.isEmpty)
            // The Debug menu of timings is not for users.
            for item in items(menu) where !item.isSeparatorItem && !item.isSectionHeader && item.menu?.title != "Test Timings" {
                // Only a line that explains stays plain.
                guard item.title != "Focus an app on an available desktop" else { continue }
                let image = try #require(item.image, "\(menu.title): \(item.title) has no icon")
                #expect(image.isTemplate || image.symbolName != nil, "\(item.title)")
                #if compiler(>=6.4)
                // macOS 27 hides an image that does not ask.
                if #available(macOS 27, *) { #expect(item.preferredImageVisibility == .visible, "\(menu.title): \(item.title) hides its icon") }
                #endif
                // The items that open Settings share the gear, one in each menu.
                guard item.menu === menu, item.action != nil else { continue }
                // It adds a desktop, as Add a Desktop does.
                if item.title.hasPrefix("Create Desktop for") { continue }
                let picture = try #require(image.tiffRepresentation)
                #expect(seen[picture] == nil, "\(menu.title): \(item.title) looks like \(seen[picture] ?? "")")
                seen[picture] = item.title
            }
        }
    }

}

private extension NSImage {
    /// The name of an SF Symbol, which AppKit shows in the description only.
    var symbolName: String? {
        description.firstMatch(of: /symbol = ([A-Za-z0-9.]+)/).map { String($0.output.1) }
    }
}
