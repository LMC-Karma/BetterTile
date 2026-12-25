// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore

public extension AppCommand {
    /// The SF Symbol for menus and wheel slots. One command has one icon on
    /// every surface. A wheel shows its icons without names, so no two
    /// commands of a preset look alike, also not like the drawn mode icons.
    var symbolName: String {
        switch self {
        case let .window(action): action.layoutWheelSymbolName
        case .mode: "slider.horizontal.3"
        case .preset: "rectangle.split.2x2"
        case .savedLayout: "rectangle.split.2x2"
        // The numbers that SF Symbols draws in a square.
        case let .desktop(number): 1...50 ~= number ? "\(number).square" : "rectangle.3.group"
        case .workspace: "square.stack.3d.up"
        case .unknown: "questionmark.circle"
        case let .toggle(value):
            switch value {
            case .dragSnapping: "square.grid.3x3.fill"
            case .linkedResize: "arrow.left.and.right.square"
            case .windowPreviews: "photo.on.rectangle"
            case .halo: "sparkles.rectangle.stack"
            case .border: "square.dashed"
            case .dimming: "circle.lefthalf.filled"
            case .glide: "wind"
            case .desktopBar: "dock.rectangle"
            case .desktopBarFold: "rectangle.compress.vertical"
            }
        case let .action(action):
            switch action {
            case .repairLayout: "arrow.triangle.2.circlepath"
            case .chooseLayout: "rectangle.split.2x2"
            case .undoApply: "arrow.uturn.backward.circle"
            case .stopFollowing: "pin.slash"
            case .saveCurrentLayout: "viewfinder"
            case .savedLayoutsMenu: "rectangle.stack"
            case .desktopsMenu: "rectangle.3.group"
            case .nextDesktop: "chevron.right.2"
            case .previousDesktop: "chevron.left.2"
            case .addDesktop: "plus.rectangle"
            case .nameDesktop: "pencil"
            case .saveSetup: "square.and.arrow.down"
            case .restoreSetup: "clock.arrow.circlepath"
            case .windowSwitcher: "macwindow.and.cursorarrow"
            case .nextPreset: "circle.hexagongrid"
            case .openSettings: "gearshape"
            }
        }
    }

    /// The drawn icon that replaces the symbol, for a command that is about a layout, a mode or the wheel.
    var layoutGlyph: LayoutGlyph? {
        switch self {
        case let .mode(mode): .mode(mode)
        case let .preset(preset): .layout(preset)
        case .action(.chooseLayout): .layouts
        case .action(.nextPreset): .wheel
        default: nil
        }
    }
}
