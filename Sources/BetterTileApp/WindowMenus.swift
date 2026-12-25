// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// What the user picked for one window in the switcher or a Dock preview.
enum WindowMenuChoice: Equatable {
    case focus
    case place(WindowAction)
    case window(WindowSwitcherAction)
    case application(WindowApplicationAction)
}

enum WindowApplicationAction: Equatable, Sendable {
    case hide, quit

    /// The Dock does not offer Quit for Finder either.
    func isAllowed(for bundle: String?) -> Bool { self != .quit || bundle != "com.apple.finder" }
}

@MainActor final class WorkspaceMenuItem: NSMenuItem {
    private let performAction: () -> Void
    init(title: String, symbol: String? = nil, action: @escaping () -> Void) {
        performAction = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        showIcon(symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) })
    }
    required init(coder: NSCoder) { fatalError("Workspace controls are created in code") }
    @objc private func run() { performAction() }
}

extension NSMenuItem {
    /// For the menus of the panel and of the menu bar icon. macOS 27 hides the
    /// images of menu items, unless an item asks for its image.
    func showIcon(_ icon: NSImage?) {
        image = icon
        #if compiler(>=6.4)
        if #available(macOS 27, *), icon != nil { preferredImageVisibility = .visible }
        #endif
    }
}

/// The menu of one window. The card's More button and a secondary click both open it.
@MainActor struct WindowMenu {
    let app: String
    let title: String
    /// Close and Minimize need a window that BetterTile verified.
    var canCloseOrMinimize = false
    /// A placement needs the window on a desktop that is on screen now.
    var canPlace = false
    var hasOtherDisplay = false
    /// False for BetterTile's own windows.
    var canControlApplication = true
    var canQuit = true

    /// Common placements only. The menu bar panel and shortcuts keep the complete list.
    static let placements: [[(WindowAction, String, String)]] = [
        [(.maximize, "Maximize", "rectangle.fill"), (.center, "Center", "rectangle.center.inset.filled")],
        [(.leftHalf, "Left Half", "rectangle.lefthalf.filled"), (.rightHalf, "Right Half", "rectangle.righthalf.filled"),
         (.topHalf, "Top Half", "rectangle.tophalf.filled"), (.bottomHalf, "Bottom Half", "rectangle.bottomhalf.filled")],
        [(.topLeftQuarter, "Top Left", "rectangle.inset.topleft.filled"),
         (.topRightQuarter, "Top Right", "rectangle.inset.topright.filled"),
         (.bottomLeftQuarter, "Bottom Left", "rectangle.inset.bottomleft.filled"),
         (.bottomRightQuarter, "Bottom Right", "rectangle.inset.bottomright.filled")],
        [(.nextDisplay, "Next Display", "display.2"), (.restore, "Restore Size", "arrow.uturn.backward")],
    ]

    func make(choose: @escaping (WindowMenuChoice) -> Void) -> NSMenu {
        let menu = NSMenu(title: "Window")
        func item(_ title: String, _ symbol: String, _ choice: WindowMenuChoice) -> NSMenuItem {
            let item = WorkspaceMenuItem(title: title) { choose(choice) }
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        menu.addItem(.sectionHeader(title: Self.shortened(name.isEmpty ? app : name)))
        menu.addItem(item("Switch to Window", "macwindow", .focus))
        if canPlace {
            let place = NSMenuItem(title: "Move & Resize", action: nil, keyEquivalent: "")
            place.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
            let choices = NSMenu(title: place.title)
            for group in Self.placements {
                if !choices.items.isEmpty { choices.addItem(.separator()) }
                for (action, title, symbol) in group where action != .nextDisplay || hasOtherDisplay {
                    choices.addItem(item(title, symbol, .place(action)))
                }
            }
            place.submenu = choices
            menu.addItem(place)
        }
        if canCloseOrMinimize {
            menu.addItem(.separator())
            menu.addItem(item("Minimize", "minus", .window(.minimize)))
            menu.addItem(item("Close", "xmark", .window(.close)))
        }
        if canControlApplication {
            menu.addItem(.separator())
            menu.addItem(item("Hide \(app)", "eye.slash", .application(.hide)))
            if canQuit { menu.addItem(item("Quit \(app)", "power", .application(.quit))) }
        }
        return menu
    }

    /// A long document or page title must not stretch the menu.
    static func shortened(_ title: String, limit: Int = 38) -> String {
        FloatingPanelStyle.menuTitle(title, limit: limit)
    }
}

/// The menu of the whole panel: windows the panel does not list, its view options, and its own Settings page.
@MainActor enum WindowPanelMenu {
    static func addOther(_ labels: [OtherWindow.MenuLabel], to menu: NSMenu, choose: @escaping (Int) -> Void) {
        guard !labels.isEmpty else { return }
        menu.addItem(.sectionHeader(title: "Minimized, Hidden and Full Screen"))
        for (index, label) in labels.enumerated() {
            let item = WorkspaceMenuItem(title: WindowMenu.shortened(label.title, limit: 48)) { choose(index) }
            item.subtitle = label.detail
            item.image = label.image?.copy() as? NSImage
            item.image?.size = .init(width: 20, height: 20)
            menu.addItem(item)
        }
    }

    static func option(_ title: String, symbol: String? = nil, on: Bool, action: @escaping () -> Void) -> NSMenuItem {
        let item = WorkspaceMenuItem(title: title, action: action)
        item.state = on ? .on : .off
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return item
    }

    static func sizes(_ title: String, current: SwitchingSize, choose: @escaping (SwitchingSize) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        for size in SwitchingSize.allCases {
            menu.addItem(option(size.title, on: size == current) { choose(size) })
        }
        item.submenu = menu
        return item
    }
}

/// Takes only a secondary click. Every other event goes to the card below.
struct SecondaryClickCatcher: NSViewRepresentable {
    let perform: () -> Void

    final class Catcher: NSView {
        var perform: () -> Void = {}
        var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

        private static func isSecondary(_ event: NSEvent?) -> Bool {
            event?.type == .rightMouseDown || event?.type == .leftMouseDown && event?.modifierFlags.contains(.control) == true
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            Self.isSecondary(currentEvent()) ? super.hitTest(point) : nil
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func rightMouseDown(with event: NSEvent) { perform() }
        override func mouseDown(with event: NSEvent) { perform() }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.perform = perform }
}

/// Three dots in the same circle as Close and Minimize. Over a picture it sits on its own material.
struct WindowMenuMark: View {
    let overPicture: Bool

    var body: some View {
        let side: CGFloat = overPicture ? 22 : 15
        Image(systemName: "ellipsis").font(.system(size: overPicture ? 11 : 8, weight: .bold))
            .foregroundStyle(overPicture ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
            .frame(width: side, height: side)
            .background {
                if overPicture { Circle().fill(.regularMaterial) } else { Circle().fill(Color(white: 0.24)) }
            }
            .overlay(Circle().strokeBorder(.white.opacity(overPicture ? 0.25 : 0.66), lineWidth: overPicture ? 0.5 : 0.85))
            .accessibilityHidden(true)
    }
}
