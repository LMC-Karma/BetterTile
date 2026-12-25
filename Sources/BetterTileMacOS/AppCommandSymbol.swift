// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore

public extension AppCommand {
    /// The SF Symbol for menus and wheel slots.
    var symbolName: String {
        switch self {
        case let .window(action): action.layoutWheelSymbolName
        case .mode: "slider.horizontal.3"
        case .preset: "rectangle.split.2x2"
        case .savedLayout: "rectangle.split.2x2"
        case .desktop: "macwindow.on.rectangle"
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
            case .desktopBar: "menubar.dock.rectangle"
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
            case .desktopsMenu: "macwindow.on.rectangle"
            case .nextDesktop: "arrow.right.square"
            case .previousDesktop: "arrow.left.square"
            case .addDesktop: "plus.rectangle.on.rectangle"
            case .nameDesktop: "pencil"
            case .saveSetup: "square.and.arrow.down"
            case .restoreSetup: "clock.arrow.circlepath"
            case .windowSwitcher: "rectangle.on.rectangle"
            case .nextPreset: "circle.grid.3x3"
            case .openSettings: "gearshape"
            }
        }
    }
}
