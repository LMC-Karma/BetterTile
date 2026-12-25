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
            case .dragSnapping: "rectangle.righthalf.inset.filled.arrow.right"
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
            case .undoApply: "arrow.uturn.backward"
            case .stopFollowing: "xmark.circle"
            case .saveCurrentLayout: "viewfinder"
            case .savedLayoutsMenu: "rectangle.stack"
            case .desktopsMenu: "rectangle.3.group"
            case .nextDesktop: "chevron.right.square"
            case .previousDesktop: "chevron.left.square"
            case .addDesktop: "plus.square"
            case .nameDesktop: "pencil"
            case .saveSetup: "square.and.arrow.down"
            case .restoreSetup: "clock.arrow.circlepath"
            case .windowSwitcher: "macwindow.and.cursorarrow"
            case .nextPreset: "circle.grid.3x3"
            case .openSettings: "gearshape"
            }
        }
    }
}
