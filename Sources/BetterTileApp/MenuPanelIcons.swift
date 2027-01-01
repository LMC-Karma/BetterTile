// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// The rows of the menu bar panel that name a part of BetterTile. A part has
/// the same icon here as its command and its Settings page. A line that only
/// explains, a count, and a button inside a row that has an icon stay plain.
enum MenuPanelRow: String, CaseIterable {
    case windowMode, activeDisplay, dragSnapping, desktops, wheelPreset, following, savedLayouts, openSavedLayouts
    case windowActions, actions, settings, help, quit
    case needsAccess, applying, update

    var symbolName: String {
        switch self {
        case .windowMode: AppCommand.mode(.manual).symbolName
        case .activeDisplay: "display"
        case .dragSnapping: AppCommand.toggle(.dragSnapping).symbolName
        case .desktops: AppCommand.action(.desktopsMenu).symbolName
        case .wheelPreset: AppCommand.action(.nextPreset).symbolName
        case .following: "pin"
        case .savedLayouts: AppCommand.action(.savedLayoutsMenu).symbolName
        case .openSavedLayouts, .settings: AppCommand.action(.openSettings).symbolName
        case .windowActions: "macwindow"
        case .actions: "cursorarrow.click"
        case .help: "questionmark.circle"
        case .quit: "power"
        case .needsAccess: "hand.raised.fill"
        case .applying: "hourglass"
        case .update: "arrow.down.circle.fill"
        }
    }

    /// The mark of the Layout Wheel is drawn. Everything else has a symbol.
    @MainActor var icon: Image {
        guard self == .wheelPreset else { return Image(systemName: symbolName) }
        return LayoutGlyph.wheel.templateSwiftUIImage(canvasSize: LayoutGlyph.canvasSize(besideSymbolSize: MenuPanelLabelStyle.symbolSize))
    }
}

/// The icon and the title of a panel row. Every icon has the same box, so all
/// names start on one line and no row gets taller.
struct MenuPanelLabelStyle: LabelStyle {
    static let iconWidth: CGFloat = 18
    static let symbolSize: CGFloat = 12
    static let spacing: CGFloat = 8
    /// From the edge of a card or of the panel's content to the icons.
    static let inset: CGFloat = 10
    static let textInset = inset + iconWidth + spacing
    /// A message can have several lines, and its icon belongs to the first.
    var alignment = VerticalAlignment.center

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: alignment, spacing: Self.spacing) {
            configuration.icon
                .font(.system(size: Self.symbolSize))
                .symbolRenderingMode(.monochrome)
                .frame(width: Self.iconWidth, height: 14)
                .accessibilityHidden(true)
            configuration.title
        }
    }
}

extension LabelStyle where Self == MenuPanelLabelStyle {
    static var menuPanel: Self { .init() }
}

extension Label where Title == Text, Icon == Image {
    @MainActor init(_ title: String, row: MenuPanelRow) { self.init { Text(title) } icon: { row.icon } }
}

/// What happened, with a mark that needs no color to read.
struct MenuPanelResult: View {
    let message: String
    /// `checkmark`, `exclamationmark` or `xmark`, as in the Result pill.
    let mark: String

    var body: some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "\(mark).circle.fill").foregroundStyle(mark == "checkmark" ? Color.green : Color.orange)
        }
        .labelStyle(MenuPanelLabelStyle(alignment: .top))
    }
}

extension SettingsDestination {
    /// For a native menu. Two pages have a drawn icon instead.
    var symbolName: String? { if case let .symbol(name) = icon { name } else { nil } }
}
