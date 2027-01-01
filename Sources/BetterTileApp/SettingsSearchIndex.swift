// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileMacOS

/// Names one thing on a Settings page that the search can point at. Two pages can use the same title, and a
/// group can share its title with a row.
struct SettingsSearchKey: Hashable, Sendable {
    enum Kind: Sendable { case page, group, setting }

    var page: SettingsDestination
    var kind: Kind
    var title: String

    static func page(_ page: SettingsDestination) -> Self { .init(page: page, kind: .page, title: page.rawValue) }
}

/// What a page opens before a hidden setting shows.
enum SettingsSearchReveal: Hashable, Sendable {
    /// Window Layout's "Show settings for" choice.
    case mode(LayoutMode)
    case shortcutGroup(CommandSection)
    /// Snap Zones' Custom activation area.
    case customActivation
    case privacyDetails
    case displayBinding
    case layoutFileDetails
    case fineTuning(LayoutWheelFineTuningTab)
    case newLayout

    /// A sheet opens only when the person chooses the result, never while they type.
    var isSheet: Bool {
        switch self {
        case .fineTuning, .newLayout: true
        default: false
        }
    }
}

struct SettingsSearchEntry: Sendable {
    var key: SettingsSearchKey
    var group: String?
    var keywords: [String]
    /// The name of the same setting on the Features page. It opens this one first.
    var names: [String] = []
    var reveal: SettingsSearchReveal?
    /// Where to land, in order, while the setting is hidden: the switch that hides it, then its group.
    var parents: [SettingsSearchKey]
    var priority: Double

    var title: String { key.title }
    var page: SettingsDestination { key.page }
    /// The group on the page that holds this entry.
    var groupKey: SettingsSearchKey? {
        key.kind == .group ? key : group.map { SettingsSearchKey(page: page, kind: .group, title: $0) }
    }
}

/// Everything the Settings search can find. A `SettingsRow` or a titled `SettingsGroup` without an entry here
/// fails `SettingsSearchIndexTests`.
///
/// Keywords are words a person might type that the title does not hold. General synonyms, such as "monitor" for
/// "display", are in `SearchConcepts` and need no entry here.
@MainActor enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = general + features + windowLayout + shortcuts + snapZones + menuBar + layoutWheel
        + applicationRules + savedLayouts + workspaces + windowSwitcher + windowPreviews + desktopBar

    static let byKey: [SettingsSearchKey: SettingsSearchEntry] =
        Dictionary(entries.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    static let index = SearchIndex(entries.map {
        SearchEntry(title: $0.title, keywords: $0.keywords, names: $0.names, group: $0.group, page: $0.page.rawValue, priority: $0.priority)
    })

    // MARK: - Pages

    private static let general: [SettingsSearchEntry] =
        page(.general, "about, welcome, status, overview, main settings, basics")
        + group(.general, "Status", "permissions, setup status, ready", [
            row("Accessibility", "permissions, accessibility permission, accessibility access, grant access, allow accessibility, not working, windows do not move"),
            row("Screen Recording", "permissions, screen recording permission, screen capture access, allow screen recording", priority: -2),
        ])
        + group(.general, "Startup", "", [
            row("Launch at login", "start at login, open at login, open on startup, start automatically, launch at startup, login items, sign in, autostart, auto start, run at boot, start with mac"),
            row("Show Dock icon", "hide dock icon, dock icon, app in dock, cmd tab icon"),
            row("App icon", "change icon, icon color, dock icon style, dark icon, classic icon, tinted icon, clear icon, ice blue, alternate icon, logo"),
            row("Show overlays in screen recordings", "screenshots, screen sharing, record overlays, hide overlays, streaming, presentation, capture previews, snap previews, drop cues, zoom call, obs"),
            row("Result pills", "notifications, messages, toast, alerts, confirmation, feedback, banner, popup message, pill, only problems, errors only, faults, only faults, failures, warnings, success messages, always, never"),
        ])
        + group(.general, "Appearance", "", [
            row("BetterTile appearance", "dark mode, light mode, theme, night mode, system appearance, dark theme, color scheme"),
        ])
        + group(.general, "Keyboard", "", [
            row("Setup Assistant", "tutorial, onboarding, welcome, walkthrough, guide, getting started, first run, run setup again, intro, tour, help, learn"),
        ])
        + group(.general, "Updates", "software update, new version", updateRows)
        + group(.general, "Compatibility", "", [
            row("Enhanced accessibility", "enhanced user interface, electron, chromium, chrome, voiceover, app compatibility, slow apps, jitter, windows snap back, wrong position"),
        ])
        + group(.general, "Privacy", "data, security, tracking, analytics, telemetry", [
            row("Window Previews", "picture privacy, screen recording privacy", priority: -8),
            row("What BetterTile can see", "privacy details, input monitoring, mouse monitoring, what is collected, personal data, spying", reveal: .privacyDetails),
        ])
        + group(.general, "About", "", [
            row("Version", "build number, which version, installed version, about"),
            row("License", "gpl, open source, copyright, source code, legal, free, terms"),
            row("Third-Party Notices", "sparkle, acknowledgements, credits, licenses, legal, open source"),
        ])

#if DEBUG
    private static let updateRows = [
        // Development builds have no updater, so the search lands on the row that says so.
        row("Automatically check for updates", "auto update, automatic updates, background updates, stop updating", parents: ["BetterTile updates"]),
        row("BetterTile updates", "check for updates, view update, check now, latest version, update available, upgrade, install update, changelog, release notes"),
        row("Development details", "debug build, signing", priority: -10),
    ]
#else
    private static let updateRows = [
        row("Automatically check for updates", "auto update, automatic updates, background updates, stop updating"),
        row("BetterTile updates", "check for updates, view update, check now, latest version, update available, upgrade, install update, changelog, release notes"),
    ]
#endif

    /// Each switch is also on the feature's own page, which comes first for the feature's name.
    private static let features: [SettingsSearchEntry] =
        page(.features, "turn off, turn off features, turn features on or off, disable, disable features, enable features, switch off, memory, ram, memory use, less memory, lightweight, minimal, unused, modules")
        + group(.features, "Features", "", [
            row("Drag Snapping", "turn off snapping, disable snapping, turn off, disable", priority: -6),
            row("Linked Resizing", "turn off linked resizing, disable linked resize, turn off, disable", priority: -6),
            row("Layout Wheel", "turn off wheel, disable radial menu, turn off, disable", priority: -6),
            row("Window Switcher", "turn off switcher, disable alt tab, turn off, disable", priority: -6),
            row("Dock Window Previews", "turn off dock previews, disable dock hover, turn off, disable", priority: -6),
            row("Desktop Bar", "turn off desktop bar, disable bar, turn off, disable", priority: -6),
            row("Saved Layouts", "turn off saved layouts, disable layouts, turn off, disable", priority: -6),
            row("Focus Effects", "turn off effects, disable focus effects, turn off, disable", priority: -6),
        ])

    private static let adaptive = SettingsSearchReveal.mode(.bento)
    private static let tabbed = SettingsSearchReveal.mode(.tabbed)

    private static let windowLayout: [SettingsSearchEntry] =
        page(.windowLayout, "tiling, tile windows, arrange windows, window management, automatic layout, layout mode, panes")
        + group(.windowLayout, "Window mode", "manual, adaptive, tabbed, tiling mode, floating, bento, layout mode, switch mode, turn off tiling, automatic tiling", [
            row("Default mode", "default window mode, tiling by default, new desktops, start in adaptive, default tiling, default layout mode"),
            row("Keep desktop modes when displays change", "dock and undock, second monitor, external monitor, plug in monitor, unplug monitor, laptop, clamshell, disconnect display, multiple displays, move to another screen"),
            row("When a desktop has one window", "single window, only one window, one window size, lone window, center single window, first window"),
            row("Leave space for Dock", "dock area, reserve dock space, dock overlap, auto hide dock, autohide dock, windows behind dock, dock gap, bottom space"),
        ])
        + group(.windowLayout, "Mode settings", "show settings for, manual settings, adaptive settings, tabbed settings", [
            row("Resize adjacent windows together", "linked resize, resize neighbors, resize both windows, shared edge, side by side resize, split view resize",
                names: ["linked resizing"], reveal: .mode(.manual)),
            row("New window side", "where new windows open, new window position, insert side, open to the left, open to the right, spawn direction, split direction, new pane, second window", reveal: adaptive),
            row("Balance on new window", "equalize, equal sizes, even sizes, rebalance, distribute evenly, same size windows, reset pane sizes", reveal: adaptive),
            row("Pane gap", "gaps, spacing, inner gap, space between windows, margin between windows, window gap, distance between windows, breathing room", reveal: adaptive),
            row("Swap delay", "swap windows, trade places, drag to swap, exchange windows, drag delay, rearrange by dragging, hover delay", reveal: adaptive),
            row("Starting layout", "tabbed layout, tabbed preset, columns, rows, grid, main and stack, single pane, template, two columns, three columns, " + TabbedPreset.allCases.map(\.title).joined(separator: ", "), reveal: tabbed),
            row("Place windows", "all in one pane, one per pane, distribute windows, keep adaptive panes, initial placement", reveal: tabbed),
            row("Apply starting layout", "apply to this desktop, apply tabbed layout now", reveal: tabbed, parents: ["Starting layout"], priority: -4),
            row("Tab bar presentation", "tabs, tab bar, hide tab bar, auto hide tabs, always show tabs, compact tabs, tab strip, window tabs", reveal: tabbed),
            row("Restore pane size when switching tabs", "tab size, tab resize, remember pane size, pane grows", reveal: tabbed),
        ])
        + group(.windowLayout, "Focus effects", "animation, active window, highlight active window, focused window, current window indicator, focus ring, highlight focus", [
            row("Show focus effects", "highlight focused window, active window highlight, turn off effects, effects, which window is active"),
            row("Color", "border color, halo color, focus color, highlight color, accent color, ring color, outline color", parents: ["Halo"]),
            row("Halo", "glow, glow around window, focus flash, aura, ring, pulse, flash active window"),
            row("Border", "outline, window border, border width, border thickness, thick border, frame, stroke, active window border, ring"),
            row("Border style", "gradient border, solid border, dashed, outline style", parents: ["Border"]),
            row("Dim other windows", "darken background, darken other windows, fade inactive windows, inactive windows, focus mode, spotlight, background windows, dimming strength, distraction"),
            row("Keep dimmed", "dim duration, dimming time, briefly, how long to dim, dim always", parents: ["Dim other windows"]),
            row("Dim other displays", "darken other monitor, dim second screen, blackout display", parents: ["Dim other windows"]),
        ])
        + group(.windowLayout, "Resize", "resizing", [
            row("Window feedback", "resize preview, live resize, ghost, outline while resizing, resize while dragging, preview while resizing, real time resize"),
            row(WindowMotionText.title, "animation, animations, glide, spring, smooth, instant, animate windows, window animation, disable animations, reduce motion, movement speed, slide, transition"),
            row("Divider width", "divider thickness, handle size, resize handle, thin, wide, splitter, separator, grab area"),
            row("Try a divider", "divider preview, test divider, sample divider", priority: -6),
        ])
        + group(.windowLayout, "Appearance", "", [
            row("Use Liquid Glass", "liquid glass, blur, glass effect, solid background, frosted glass, disable glass, vibrancy, flat look"),
            row("Glass transparency", "transparent, transparency, translucent, opacity, opaque, see through, blur, how clear, alpha, glass strength"),
        ])

    private static let shortcuts: [SettingsSearchEntry] =
        page(.shortcuts, "keyboard shortcuts, hotkeys, keybindings, key bindings, keymap, key combinations, assign keys, bind key, remap keys, custom shortcuts")
        + group(.shortcuts, "Keyboard", "", [
            row("BetterTile keyboard shortcuts", "hotkeys off, turn off shortcuts, disable shortcuts, enable shortcuts, all shortcuts, master switch, hotkeys on, pause shortcuts"),
        ])
        + group(.shortcuts, "Shortcuts", "record shortcut, change shortcut, shortcut conflict, duplicate shortcut, clear shortcut, remove shortcut, delete shortcut, reset all shortcuts, default shortcuts, restore default shortcuts", [])
        + CommandSection.allCases.flatMap { section in
            (section.catalog(on: .shortcut) + (section == .desktops ? [.desktop(1)] : [])).map { command in
                SettingsSearchEntry(
                    key: .init(page: .shortcuts, kind: .setting, title: command.title), group: "Shortcuts",
                    keywords: [section.title, command.title + " shortcut"] + commandKeywords(command),
                    reveal: .shortcutGroup(section), parents: [.init(page: .shortcuts, kind: .group, title: "Shortcuts")],
                    priority: -3)
            }
        }

    private static func commandKeywords(_ command: AppCommand) -> [String] {
        switch command {
        case let .window(action): actionKeywords[action] ?? []
        // The page lists as many desktops as the Mac has. The first row stands for all of them.
        case .desktop: words(command.searchWords) + (2...16).map { "Desktop \($0)" }
        default: words(command.searchWords)
        }
    }

    /// Other names people use for a window action.
    private static let actionKeywords: [WindowAction: [String]] = [
        .leftHalf: ["snap left", "tile left", "left side", "half screen"],
        .rightHalf: ["snap right", "tile right", "right side", "half screen"],
        .topHalf: ["snap top", "upper half", "half screen"],
        .bottomHalf: ["snap bottom", "lower half", "half screen"],
        .maximize: ["full screen", "fill screen", "zoom window", "biggest", "fullscreen", "maximise window"],
        .center: ["center window", "middle of the screen", "centre window"],
        .restore: ["undo", "previous size", "original size", "put back", "unsnap"],
        .growWidth: ["grow window", "make window bigger", "bigger window", "make window wider", "enlarge window", "larger window"],
        .shrinkWidth: ["shrink window", "make window smaller", "smaller window", "make window narrower", "reduce window"],
        .growHeight: ["grow window", "make window bigger", "bigger window", "make window taller", "enlarge window", "larger window"],
        .shrinkHeight: ["shrink window", "make window smaller", "smaller window", "make window shorter", "reduce window"],
        .nextDisplay: ["move to other monitor", "move window to next screen", "send to second monitor", "other display"],
        .previousDisplay: ["move to other monitor", "move window to previous screen", "send to first monitor", "other display"],
    ]

    private static let snapZones: [SettingsSearchEntry] =
        page(.snapZones, "snap, window snapping, snap areas, drag to edge, drag window")
        + group(.snapZones, "Snapping", "", [
            row("Drag snapping", "snap, magnet, snap windows, drag to edge, aero snap, turn off snapping, disable snapping, drag windows, sticky edges, magnetic, rectangle, drag to top, option key"),
        ])
        + group(.snapZones, "Screen edge actions", "hot corner, hot corners, screen edges, edges, corners, edge action, corner action, quarter, drag to corner, top edge, snap area", [])
        + group(.snapZones, "Activation area", "snap sensitivity, trigger area, how close to the edge, edge size, narrow, standard, custom, snap distance, too sensitive, threshold", [
            row("Edge width", "edge distance, edge sensitivity, pixels from edge", reveal: .customActivation),
            row("Corner reach", "corner size, corner distance, corner sensitivity", reveal: .customActivation),
        ])
        + group(.snapZones, "Window top", "", [
            row("Double-click the top of a window to maximize or restore", "double click title bar, title bar, titlebar double click, maximize by double click, zoom window, header, full screen by double click"),
        ])

    private static let menuBar: [SettingsSearchEntry] =
        page(.menuBar, "menubar, status bar, top bar, menu, tray, status item")
        + group(.menuBar, "Menu bar icons", "status icon, tray icon, top right icon", [
            row("Show menu bar icon", "hide icon, hide menu bar icon, status item, remove icon from menu bar, invisible, tray icon"),
            row("Icon style", "change menu bar icon, icon shape, filled, outline icon, framed, small icon, classic, monochrome", parents: ["Show menu bar icon"]),
            row("Update mark", "blue dot, badge, update badge, update dot, notification dot, arrow", parents: ["Show menu bar icon"]),
            row("Show Repair Layout icon", "repair layout, fix layout, repair button, second menu bar icon, one click repair", parents: ["Show menu bar icon"]),
        ])
        + group(.menuBar, "Available actions", "menu actions, add action to menu, menu commands, choose actions, window actions, menu items", [])
        + group(.menuBar, "Your menu", "reorder menu, menu order, customize menu, edit menu, drag to reorder, remove from menu, menu preview, help menu, get help, support, troubleshooting, troubleshoot, faq, ask a question, contact, send feedback, report a bug, report a problem, bug report, copy diagnostics, diagnostic report", [])

    private static let triggers = ["Keyboard modifiers"]
    private static let fineTuning = "Fine-Tuning"

    private static let layoutWheel: [SettingsSearchEntry] =
        page(.layoutWheel, "radial menu, pie menu, circular menu, circle menu, wheel, ring menu, gesture menu")
        + group(.layoutWheel, "Wheel", "", [
            row("Layout Wheel", "turn on wheel, disable wheel, enable radial menu, radial menu, pie menu, hide wheel", priority: 2),
            row("Presets", "wheel preset, wheel presets, preset cards, swap wheel, next preset, second wheel, add wheel, rename preset, duplicate preset, delete preset, balanced"),
            row("Content", "custom wheel, grouped wheel, wheel groups, wheel actions, what is in the wheel"),
            row("Levels", "one level, two levels, inner ring, outer ring, second ring, number of rings"),
            row("Edit wheel", "assign action, wheel slots, change wheel action, slot, sector, customize wheel, wheel assignments, repair layout, add child, wheel icons"),
            row("Visible fans", "all fans, one fan, expand fans, fan", parents: ["Edit wheel"], priority: -6),
            row("Swap Inner and Outer Rings", "swap rings, exchange rings, invert rings", parents: ["Edit wheel"], priority: -6),
            row("Reset Layout Wheel", "wheel defaults, restore wheel, start over", priority: -4),
        ])
        + group(.layoutWheel, "Wheel appearance", "wheel look, wheel theme", [
            row("Style", "wheel style, ice, ember, mist, clear, wheel color"),
            row("Appearance", "dark wheel, light wheel, wheel dark mode, wheel theme", priority: -4),
            row("Size", "wheel size, bigger wheel, smaller wheel, small, medium, large"),
            row(fineTuning, "advanced wheel settings, look motion and feel, tweak wheel, more options"),
        ] + tuning(.look, [
            row("Highlight color", "wheel highlight, selection color, wheel accent", priority: -4),
            row("Names", "action names, labels, show labels, text in the wheel, wheel text", priority: -4),
            row("Action tint", "color by action, tinted actions, colored actions", priority: -4),
            row("Light translucency", "wheel transparency, wheel opacity, see through wheel", priority: -4),
            row("Dark translucency", "wheel transparency, wheel opacity, see through wheel", priority: -4),
        ]) + tuning(.motion, [
            row("Opening", "opening animation, wheel animation, zoom in, bounce in, ripple in, fade in, bloom, rise, wheel opens", priority: -4),
            row("Closing", "closing animation, wheel animation, fade out, zoom out, quick fade out, wheel closes", priority: -4),
            row("Pointer lean", "tilt, parallax, wheel follows pointer, wheel moves with mouse", priority: -4),
            row("Lean amount", "tilt amount, how far the wheel leans", priority: -4),
        ]) + tuning(.feel, [
            row("Wobble speed", "jiggle, jelly, spring, elasticity", priority: -4),
            row("Wobble length", "jiggle, jelly, spring, settle time", priority: -4),
            row("Hover swell", "bulge, grow on hover, magnify", priority: -4),
            row("Pointer pull", "edge reaches, magnetic edge, stretch", priority: -4),
            row("Ripples", "waves, water, liquid effect", priority: -4),
            row("Snap bounce", "overshoot, bouncy, bounce", priority: -4),
            row("Sub-menu speed", "bubble speed, submenu animation", priority: -4),
        ]) + tuning(.submenus, [
            row("Arrangement", "submenu layout, fan, bubbles, submenu arrangement", priority: -4),
            row("Keep sub-menu open", "submenu stays open, close submenu, submenu timeout", priority: -4),
        ]))
        + group(.layoutWheel, "Open the wheel", "wheel trigger, wheel shortcut, how to open the wheel, open radial menu", [
            row("Keyboard modifiers", "open wheel with keyboard, hold keys, wheel hotkey, wheel shortcut"),
            row("Modifier keys", "wheel trigger, control option, command, shift, option, control, wheel hotkey, wheel keys, right control"),
            row("Hold delay", "how long to hold, long press, press and hold, activation time, wheel delay, 220 ms, hold time"),
            row("Mouse trigger", "wheel trigger, middle click, middle mouse button, mouse button, scroll wheel click, option middle click, third button, open wheel with mouse"),
        ])

    private static let applicationRules: [SettingsSearchEntry] =
        page(.applicationRules, "exclude app, ignore app, app rules, application rules, exceptions, skip app, leave app alone, per app, float app, do not tile, don't move this app, blacklist, whitelist, apps to ignore, ignore zoom, unmanaged apps, floating windows")
        + group(.applicationRules, "Rules", "", [
            row("Add Rule", "new rule, add exception, choose app, exclude an app", priority: -2),
            row("Enabled", "rule on, rule off, pause rule", parents: ["Add Rule"], priority: -10),
            row("Participation", "exclude from tiling, ignore everywhere, exclude from adaptive, rule type, floating", parents: ["Add Rule"], priority: -4),
        ])
        + group(.applicationRules, "Matching live windows", "matched windows, windows of the rule", [], parents: ["Add Rule"], priority: -8)

    private static let noLayout = ["Create your first layout"]

    private static let savedLayouts: [SettingsSearchEntry] =
        page(.savedLayouts, "save layout, restore windows, layouts, window arrangement, saved arrangement, layout presets, save window positions, restore layout, reopen apps, snapshot, project setup, scenes")
        + group(.savedLayouts, "Create your first layout", "new layout, save current layout, import layout, import json, create layout, make layout", [], parents: ["Layouts"], priority: -4)
        + group(.savedLayouts, "Layouts", "find a layout, my layouts, layout list, open layout, new layout, save current layout, export layout, delete layout, rename layout, duplicate layout, edit layout, layout canvas, apply layout, link to workspace, connect layout to desktop, layout for this desktop", [
            row("Add extra windows as panes", "extra windows, more windows than panes, other windows, leftover windows", parents: noLayout),
            row("Keep this layout for new windows", "lock layout, stick to layout, new windows join, layout stays", parents: noLayout),
            row("Pane gap", "layout gap, layout spacing", parents: ["Layouts"] + noLayout, priority: -12),
            row("This pane", "pane share, proportions, pane percent, pane ratio, split ratio", parents: ["Layouts"] + noLayout, priority: -12),
            row("Position and size", "x, y, width, height, window frame, exact position, exact size, coordinates", parents: ["Layouts"] + noLayout, priority: -12),
            row("Layout name", "name a layout, new layout name", reveal: .newLayout, parents: noLayout, priority: -8),
            row("Mode", "new layout mode, layout type", reveal: .newLayout, parents: noLayout, priority: -14),
        ], parents: noLayout)
        + group(.savedLayouts, "Starting arrangement", "new layout preset, layout template, new layout shape", [], reveal: .newLayout, parents: noLayout, priority: -8)
        + group(.savedLayouts, "Last Apply", "apply result, last run result, undo apply, what happened", [], parents: ["Layouts"] + noLayout, priority: -10)
        + group(.savedLayouts, "Use from anywhere", "", [
            row("Shortcut", "layout shortcut, layout hotkey, hotkey for a layout, apply layout with keyboard", parents: noLayout, priority: -4),
            row("Show in the menu bar panel", "layout in menu, layout menu item", parents: noLayout, priority: -4),
            row("Show in the Layout Wheel", "layout in wheel, layout in radial menu", parents: noLayout, priority: -4),
        ], parents: noLayout)
        + group(.savedLayouts, "Automatic Apply", "display binding, bind layout to display, display trigger, monitor trigger, automatic layout, auto apply, apply on connect", [
            row("Use current displays", "bind to monitors, bind displays, display set", reveal: .displayBinding, parents: ["Automatic Apply"] + noLayout),
            row("Apply when these displays connect", "when monitor is connected, plug in monitor, docking, auto apply layout, dock laptop, automatic apply", reveal: .displayBinding, parents: ["Automatic Apply"] + noLayout),
            row("Also after wake", "after sleep, wake from sleep, wake up", reveal: .displayBinding, parents: ["Automatic Apply"] + noLayout),
            row("Last run", "last automatic apply, trigger history", reveal: .displayBinding, parents: ["Automatic Apply"] + noLayout, priority: -8),
        ], parents: noLayout)
        + group(.savedLayouts, "Display bindings without a layout", "missing layout, orphaned binding", [], reveal: .displayBinding, parents: ["Automatic Apply"] + noLayout, priority: -12)
        + group(.savedLayouts, "App Groups", "group of apps, app group, browser group, apps that share a slot, app aliases", [], priority: -2)
        + group(.savedLayouts, "File and privacy details", "layout file, where layouts are saved, layout json, file location, layout privacy", [], reveal: .layoutFileDetails, priority: -4)

    private static let workspaces: [SettingsSearchEntry] =
        page(.workspaces, "desktops, spaces, mission control, virtual desktops, save desktops, restore session, reopen windows after restart, session")
        + group(.workspaces, "Setup", "", [
            row("Your setup", "save current setup, restore setup, save session, restore session, save all windows, save desktops, bring back my windows, window positions, keep arrangement updated, update setup"),
            row("Choose a desktop", "desktop map, select desktop, edit desktop, go to desktop, current desktop, spaces, which monitor, choose monitor, in your saved setup, saved apps, saved windows", parents: ["Your setup"], priority: -4),
            row("Ask to Restore on Launch", "restore windows, restore prompt, reopen windows, restore after restart, restore last session, after reboot, remember windows, restore at login, restore at sign in"),
        ])
        + group(.workspaces, "Desktop", "", [
            row("Saved workspace", "connect workspace, reconnect workspace, link workspace", parents: ["Choose a desktop"], priority: -6),
            row("Desktop name", "workspace name, rename desktop, name desktop, name a space, rename space, label desktop, desktop title", parents: ["Choose a desktop"]),
            row("Default window mode", "tiling, tiling for this desktop, desktop mode, auto tile this desktop, mode per desktop, adaptive desktop, per desktop tiling, use mode now, current mode", parents: ["Choose a desktop"]),
            row("Saved Layout", "layout for desktop, default layout, desktop layout, layout per desktop, arrange windows now, preview linked layout, apply linked layout, apply layout", parents: ["Choose a desktop"], priority: -4),
        ])
        + group(.workspaces, "Storage", "", [
            row("Saved data", "forget setup, delete setup, erase workspaces, clear saved data, delete saved desktops, reset workspaces, stored on this mac", parents: ["Your setup"], priority: -2),
        ])

    private static let windowSwitcher: [SettingsSearchEntry] =
        page(.windowSwitcher, "alt tab, cmd tab, command tab, app switcher, task switcher, switch between windows, window list")
        + group(.windowSwitcher, "Shortcut", "", [
            row("Switch windows", "minimized windows, hidden windows, cmd tab, command tab, alt tab, option tab, switcher shortcut, replace app switcher, app switcher, cycle windows, turn off switcher, next window"),
            row("Shortcut paused", "switcher not working, switcher paused, shortcut conflict", parents: ["Switch windows"], priority: -8),
            row("Show on", "switcher display, which monitor, second monitor, switcher monitor, active display, pointer display, main display, switcher position"),
            row("Include windows on other desktops", "all desktops, windows from other spaces, other spaces, current desktop only, all windows, hidden windows"),
        ])
        + switchDesktops(.windowSwitcher)
        + group(.windowSwitcher, "View", "list, grid, switcher layout, switcher style, list view, grid view, cards, switcher look", [])
        + group(.windowSwitcher, "Switcher size", "small, medium, large, bigger switcher, thumbnail size, switcher scale", [
            row("Preview Size", "try switcher, sample switcher", priority: -8),
        ])

    private static func switchDesktops(_ destination: SettingsDestination) -> [SettingsSearchEntry] {
        group(destination, "Switch desktops", "empty desktop, desktop does not switch, change space", [
            row("Use desktop shortcuts", "switch desktop, switch space, control number, desktop hotkeys, jump to desktop, change desktop"),
            row("Missing desktop shortcuts", "desktop skips, passes desktops, slow desktop switch, keyboard settings, mission control shortcuts, "
                + "move left a space, control arrow, control 8", parents: ["Use desktop shortcuts"], priority: -8),
        ])
    }

    private static let windowPreviews: [SettingsSearchEntry] =
        page(.windowPreviews, "thumbnails, window pictures, live previews, dock previews, window thumbnails, hover previews")
        + group(.windowPreviews, "Window pictures", "thumbnails, pictures instead of icons, turn on previews, turn off previews", [
            row("Screen Recording", "screen recording access, screen recording permission, allow pictures, enable previews, disable previews, capture permission", priority: 2),
            row("Waiting for access", "permission pending, reopen app", parents: ["Screen Recording"], priority: -30),
            row("Pictures from other desktops", "thumbnails, thumbnails of other spaces, other desktops, remote pictures"),
        ])
        + group(.windowPreviews, "Dock hover", "dock, side by side, stacked, preview direction, preview layout, dock preview layout", [
            row("Show windows on hover", "dock previews, hover dock icon, point to dock app, dock peek, preview on hover, windows from dock, taskbar previews",
                names: ["dock window previews"]),
            row("Style", "preview style, regular, compact, preview titles, hide titles", priority: -4),
        ])
        + group(.windowPreviews, "Picture size", "preview size, thumbnail size, bigger previews, small, medium, large, larger thumbnails", [
            row("Preview Size", "try previews, sample preview", priority: -8),
        ])

    private static let desktopBar: [SettingsSearchEntry] =
        page(.desktopBar, "switch desktop, desktop switcher, switch space, spaces bar, desktop list, space indicator, desktop number, current space, desktop widget, workspace bar")
        + group(.desktopBar, "Bar", "", [
            row("Show Desktop Bar", "turn on desktop bar, hide desktop bar, spaces indicator, desktop numbers, switch desktop, enable bar", priority: 2),
            row("Placement", "bar position, left of dock, right of dock, screen edge, beside dock, left edge, right edge, move bar"),
            row("Display", "bar display, bar monitor, which monitor, second monitor, main display, pointer display", parents: ["Placement"]),
            row("Stay visible", "always visible, auto hide bar, autohide bar, hide bar, reveal bar", parents: ["Placement"]),
        ])
        + switchDesktops(.desktopBar)
        + group(.desktopBar, "Desktop style", "numbers, miniatures, thumbnails, buttons, bar style, bar look, desktop thumbnails", [
            row("Overflow", "too many desktops, scroll, pages, many desktops, paging", parents: ["@Desktop style"]),
            row("Appearance", "bar appearance, clear, regular, solid, bar background, bar glass, bar transparency", priority: -3),
            row("Match Dock size", "same size as dock, dock height, bar height, follow dock size", parents: ["Placement"]),
            row("Show chevron", "collapse bar, fold bar, expand bar, arrow, collapse button"),
        ])
        + group(.desktopBar, "Sample", "", [
            row("Sample desktops", "try bar, test desktops", parents: ["Desktop Bar beside a sample Dock", "@Bar size"], priority: -12),
        ])
        + group(.desktopBar, "Preview with the Dock", "bar preview", [
            row("Desktop Bar beside a sample Dock", "try desktop bar, sample bar, bar sample", parents: ["@Bar size"], priority: -8),
        ], parents: ["@Bar size"], priority: -8)
        + group(.desktopBar, "Bar size", "small, medium, large, bar scale, bigger bar, bar thickness, bar height", [
            row("Preview Size", "try bar size, sample bar", parents: ["Desktop Bar beside a sample Dock"], priority: -10),
        ], parents: ["Match Dock size"])

    // MARK: - Building

    private struct Row {
        var title: String
        var keywords: String
        var names: [String]
        var reveal: SettingsSearchReveal?
        var parents: [String]
        var priority: Double
    }

    private static func row(_ title: String, _ keywords: String = "", names: [String] = [], reveal: SettingsSearchReveal? = nil,
                            parents: [String] = [], priority: Double = 0) -> Row {
        Row(title: title, keywords: keywords, names: names, reveal: reveal, parents: parents, priority: priority)
    }

    private static func tuning(_ tab: LayoutWheelFineTuningTab, _ rows: [Row]) -> [Row] {
        rows.map { row in
            var row = row
            row.reveal = .fineTuning(tab)
            row.parents = [fineTuning]
            return row
        }
    }

    private static func words(_ list: String) -> [String] {
        list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func page(_ page: SettingsDestination, _ keywords: String) -> [SettingsSearchEntry] {
        [.init(key: .page(page), group: nil, keywords: words(keywords), reveal: nil, parents: [], priority: 4)]
    }

    /// The names of groups that show no title of their own. The search shows them as a result's place, but
    /// never as a result.
    static let untitledGroups: Set<SettingsSearchKey> = [
        .init(page: .general, kind: .group, title: "Status"),
        .init(page: .features, kind: .group, title: "Features"),
        .init(page: .snapZones, kind: .group, title: "Snapping"),
        .init(page: .layoutWheel, kind: .group, title: "Wheel"),
        .init(page: .applicationRules, kind: .group, title: "Rules"),
        .init(page: .workspaces, kind: .group, title: "Setup"),
        .init(page: .workspaces, kind: .group, title: "Desktop"),
        .init(page: .workspaces, kind: .group, title: "Storage"),
        .init(page: .desktopBar, kind: .group, title: "Bar"),
        .init(page: .desktopBar, kind: .group, title: "Sample"),
    ]

    /// A group and its settings. A parent that starts with "@" is a group; any other is a setting, or a group
    /// when the page has no such setting.
    private static func group(_ page: SettingsDestination, _ title: String, _ keywords: String, _ rows: [Row],
                              reveal: SettingsSearchReveal? = nil, parents: [String] = [],
                              priority: Double = 0) -> [SettingsSearchEntry] {
        let groupKey = SettingsSearchKey(page: page, kind: .group, title: title)
        func keys(_ parents: [String]) -> [SettingsSearchKey] {
            parents.flatMap { name -> [SettingsSearchKey] in
                if name.hasPrefix("@") { return [.init(page: page, kind: .group, title: String(name.dropFirst()))] }
                return [.init(page: page, kind: .setting, title: name), .init(page: page, kind: .group, title: name)]
            }
        }
        var entries: [SettingsSearchEntry] = []
        if !untitledGroups.contains(groupKey) {
            entries.append(.init(key: groupKey, group: nil, keywords: words(keywords), reveal: reveal,
                                 parents: keys(parents) + [.page(page)], priority: priority - 1))
        }
        return entries + rows.map { row in
            .init(key: .init(page: page, kind: .setting, title: row.title), group: title, keywords: words(row.keywords), names: row.names,
                  reveal: row.reveal, parents: keys(row.parents) + [groupKey] + keys(parents) + [.page(page)],
                  priority: row.priority)
        }
    }
}
