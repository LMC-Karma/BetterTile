// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import Observation
import SwiftUI

enum SwitchingPage: String, CaseIterable, Identifiable {
    case switcher = "Window Switcher"
    case previews = "Window Previews"
    case desktopBar = "Desktop Bar"
    var id: Self { self }
}

enum SwitchingSize: String, CaseIterable {
    case small, medium, large

    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }

    /// The scale of Window Switcher cards and Dock preview pictures.
    var scale: CGFloat {
        switch self {
        case .small: 0.90
        case .medium: 1
        case .large: 1.10
        }
    }

    /// Desktop Bar keeps its own thicknesses. They never follow `scale`.
    var barThickness: Double {
        switch self {
        case .small: 38
        case .medium: 52
        case .large: 68
        }
    }
}

enum DesktopBarPlacement: String, CaseIterable {
    /// `dock` is right of the Dock and keeps its stored name.
    case beforeDock, dock, left, right

    var title: String {
        switch self {
        case .beforeDock: "Left of Dock"
        case .dock: "Right of Dock"
        case .left: "Left Edge"
        case .right: "Right Edge"
        }
    }
    var isBesideDock: Bool { edge == nil }
    var dockEnd: DockCompanionPlacement.Anchor { self == .beforeDock ? .beforeDock : .afterDock }

    var edge: DockCompanionPlacement.Edge? {
        switch self {
        case .beforeDock, .dock: nil
        case .left: .left
        case .right: .right
        }
    }
}

enum DesktopBarDisplay: String, CaseIterable {
    case main, pointer

    func resolve(in displays: [DisplaySnapshot], pointer: BTPoint) -> DisplaySnapshot? {
        let candidates = displays.filter {
            switch self {
            case .main: $0.isMain || displays.count == 1
            case .pointer: $0.frame.contains(pointer)
            }
        }
        return candidates.count == 1 ? candidates.first : nil
    }
}

/// The display that shows Window Switcher. The raw values are stored.
enum SwitcherDisplay: String, CaseIterable {
    case pointer, activeWindow, main

    var title: String {
        switch self {
        case .pointer: "Pointer display"
        case .activeWindow: "Active window’s display"
        case .main: "Main display"
        }
    }
}

/// Reflect registration separately from the saved choice. A suspended event tap
/// or a collision must never look like an active shortcut in Settings.
@MainActor @Observable final class SwitchingPreferences {
    var activeTrigger = WorkspaceRuntime.Trigger.off
    var shortcut = WorkspaceRuntime.Trigger.off
    var switcherStyle: WindowSwitcherStyle = .grid
    var switcherSize = SwitchingSize.medium
    var switcherDisplay = SwitcherDisplay.pointer
    var previewSize = SwitchingSize.medium
    var previewStyle = DockWindowPreviewLayout.Style.regular
    var matchDockSize = true
    /// Folding leaves a single handle with the current number when known.
    var showsChevron = false
    var barFolded = false
    var barSize = SwitchingSize.medium
    var barOverflow = DesktopBarOverflow.pages
    var barPlacement = DesktopBarPlacement.dock
    var barDisplay = DesktopBarDisplay.main
    var stayVisible = false
    var barFinish = DesktopBarFinish.clear
    var followsDockSize: Bool { barPlacement.isBesideDock && matchDockSize }
    var customThickness: Double? { followsDockSize ? nil : barSize.barThickness }
    var remote = true
    var desktopShortcuts = true
    /// Desktops that the shortcuts of macOS cannot reach directly.
    var missingDesktopShortcuts: [Int] = []
    /// Whether macOS has its shortcuts for the next and the previous desktop on.
    var desktopStepsAreOn = true
    var dock = false
    var hoverApps = true
    var previewAxis: DockWindowPreviewLayout.Axis = .horizontal
    var style = DesktopBarStyle.numbers
    /// The answer to the last control the user changed. It goes when the
    /// user leaves the page.
    var problem: String?
    /// Why the chosen shortcut could not start or was taken over. It stays
    /// until the shortcut works again.
    var shortcutFailure: String?
    var barNotice: String?

    /// Each page's own choices. The shortcut, window pictures and saved
    /// workspaces are not part of Reset to Default.
    var switcherIsAtDefault: Bool {
        switcherDisplay == .pointer && remote && switcherStyle == .grid && switcherSize == .medium
            && desktopShortcuts
    }

    var previewsAreAtDefault: Bool {
        !hoverApps && previewAxis == .horizontal && previewStyle == .regular && previewSize == .medium
    }

    var barIsAtDefault: Bool {
        !dock && barPlacement == .dock && barDisplay == .main && !stayVisible && style == .numbers
            && barOverflow == .pages && barFinish == .clear && matchDockSize && barSize == .medium && !showsChevron
    }
}

/// Live layouts supply the geometry for the actual-size samples.
enum SwitchingSizeSample {
    /// Enough windows to fill one grid row.
    static let sampleCount = 5
    /// A large display with a bottom Dock, so the preview layout keeps its ideal size.
    static let previewArea = DockPreviewArea(
        dock: BTRect(x: 900, y: 1520, width: 600, height: 80),
        display: DisplaySnapshot(id: .init(rawValue: "sample"), frame: BTRect(x: 0, y: 0, width: 2400, height: 1600),
                                 visibleFrame: BTRect(x: 0, y: 25, width: 2400, height: 1495), scaleFactor: 2))
    static let previewAnchor = BTPoint(x: 1200, y: 1520)

    /// The live switcher layout before it fits a display.
    static func switcherLayout(_ style: WindowSwitcherStyle, size: SwitchingSize, pictures: Bool) -> WindowSwitcherLayout {
        WindowSwitcherLayout(style: style, count: sampleCount, pictures: pictures, sizing: size)
    }

    /// One grid card, or the list panel's width and one row's height.
    static func switcherCard(_ style: WindowSwitcherStyle, size: SwitchingSize, pictures: Bool) -> CGSize {
        let layout = switcherLayout(style, size: size, pictures: pictures)
        return CGSize(width: style == .list ? layout.size.width : layout.cardWidth, height: layout.rowHeight)
    }

    /// The actual-size sample shows one grid row of two cards, or three list rows.
    static func switcherSampleCount(_ style: WindowSwitcherStyle) -> Int { style == .grid ? 2 : 3 }

    /// The live panel for the sample's windows, before it fits a display. Its
    /// size is the panel that the switcher draws for the same windows.
    static func switcherPanel(_ style: WindowSwitcherStyle, size: SwitchingSize, pictures: Bool) -> WindowSwitcherLayout {
        WindowSwitcherLayout(style: style, count: switcherSampleCount(style), pictures: pictures, sizing: size)
    }

    /// Grid cards keep their size with or without pictures. List rows grow for pictures.
    static func switcherNote(_ style: WindowSwitcherStyle, pictures: Bool) -> String {
        switch (style, pictures) {
        case (.grid, true): "Card size. On a narrow display, cards can be smaller."
        case (.grid, false): "Card size. Without window pictures, cards show app icons at the same size."
        case (.list, true): "Row size. On a narrow display, rows can be narrower."
        case (.list, false):
            "List rows grow to make room for window pictures."
        }
    }

    /// How the chosen shortcut works. Typing while the key is held searches
    /// and keeps the panel open after the key is released.
    static func switcherTips(_ shortcut: WorkspaceRuntime.Trigger) -> String {
        let key = switch shortcut {
        case .command: "Command"
        case .option: "Option"
        case .off: "Command or Option"
        }
        let start = switch shortcut {
        case .command: "Tap Command-Tab to switch back. "
        case .option: "Tap Option-Tab to switch back. "
        case .off: "Choose a shortcut to use Window Switcher. "
        }
        return start + "Hold \(key) and press Tab to cycle windows. Add Shift to go back. Release \(key) to switch, "
            + "or press Esc to cancel. Type while you hold \(key) to search. The switcher stays open. "
            + "Press Return to switch or Esc to cancel."
    }

    /// The Dock preview for sample windows with pictures.
    static func previewLayout(axis: DockWindowPreviewLayout.Axis, style: DockWindowPreviewLayout.Style,
                              size: SwitchingSize, windows: Int = 2) -> DockWindowPreviewLayout? {
        guard let previewArea else { return nil }
        return DockWindowPreviewLayout(in: previewArea, anchor: previewAnchor, windowCount: windows, pictures: true,
                                       axis: axis, scale: size.scale, style: style)
    }

    static func previewNote(pictures: Bool) -> String {
        pictures ? "Card size. When the space beside the Dock is small, cards can be smaller."
            : "Card size with window pictures. Without pictures, previews show app icons and titles."
    }

    static func previewCard(axis: DockWindowPreviewLayout.Axis, style: DockWindowPreviewLayout.Style,
                            size: SwitchingSize) -> CGSize? {
        previewLayout(axis: axis, style: style, size: size).map { CGSize(width: $0.cardWidth, height: $0.cardHeight) }
    }

}

/// Which windows the switching tools list, and which of them can show a picture.
/// Settings shows both in one place. A narrower picture choice stays narrower.
struct SwitchingScope: Equatable {
    let includeOtherDesktops: Bool
    let picturesRequested: Bool
    let picturesEnabled: Bool
    let picturesFromOtherDesktops: Bool

    init(includeOtherDesktops: Bool, picturesRequested: Bool, picturesEnabled: Bool, picturesFromOtherDesktops: Bool) {
        self.includeOtherDesktops = includeOtherDesktops
        self.picturesRequested = picturesRequested
        self.picturesEnabled = picturesEnabled
        self.picturesFromOtherDesktops = picturesFromOtherDesktops
    }

    @MainActor init(remote: Bool, access: WindowPreviewAccess) {
        self.init(includeOtherDesktops: remote, picturesRequested: access.requested,
                  picturesEnabled: access.enabled, picturesFromOtherDesktops: access.includeOtherDesktops)
    }

    var showsPictures: Bool { picturesEnabled }

    var windows: String {
        includeOtherDesktops ? "Windows on every desktop" : "Windows on the current desktops"
    }

    var pictures: String {
        guard picturesEnabled else {
            return picturesRequested
                ? "Icons and titles until macOS allows Screen Recording for \(BetterTileVariant.displayName)."
                : "Icons and titles only. Turn on Window Previews to add pictures."
        }
        guard includeOtherDesktops else { return "Pictures for windows on the current desktops." }
        return picturesFromOtherDesktops
            ? "Pictures for windows on every desktop. If macOS withholds one, the window keeps its title and desktop."
            : "Pictures for windows on the current desktops. Other desktops show titles and desktop names."
    }
}

/// The examples use local artwork. Opening Settings must not register a
/// shortcut, start Dock observation or enumerate any windows.
struct SwitchingSettings: View {
    let runtime: WorkspaceRuntime
    let page: SettingsDestination
    let show: (SettingsDestination) -> Void
    /// Opens the actual-size sample when the page appears. Settings starts with it closed.
    var opensSample = false
    @State private var icons: [NSImage?] = []
    /// The page whose actual-size sample is open. Other pages start closed.
    @State private var samplePage: SettingsDestination?
    @State private var sampleDesktops = 3

    private var options: SwitchingPreferences { runtime.switching }
    private var access: WindowPreviewAccess { runtime.model.windowPreviews }
    private var appearance: OverlayAppearance { runtime.model.configuration.overlayAppearance }
    private var scope: SwitchingScope { SwitchingScope(remote: options.remote, access: access) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                switch page {
                case .windowSwitcher: switcher
                case .windowPreviews: previews
                case .desktopBar: desktopBar
                default: EmptyView()
                }
            }
            .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
        .onAppear {
            if icons.isEmpty { icons = switchingSampleIcons() }
            if opensSample { samplePage = page }
            runtime.refreshMissingDesktopShortcuts()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            runtime.refreshMissingDesktopShortcuts()
        }
        .onDisappear { options.problem = nil }
    }

    // MARK: Window Switcher

    static let desktopShortcutCaption = "BetterTile presses the macOS shortcuts for you to switch desktops. It does not change them."

    /// The key to set, or nothing while every desktop has one. A shortcut with
    /// other keys is missing too, so never say that it is off.
    static func missingShortcutCaption(_ numbers: [Int]) -> String? {
        guard let first = numbers.first else { return nil }
        let passes = "so BetterTile may pass the desktops between. "
        let place = "in Keyboard Settings › Keyboard Shortcuts › Mission Control."
        if numbers.count == 1 {
            let key = first > 10 ? "Control-Option-\(first - 10)" : "Control-\(first % 10)"
            return "macOS has no \(key) for Desktop \(first), " + passes + "Set it " + place
        }
        // Three or more in a row become "4 to 8".
        var runs: [ClosedRange<Int>] = []
        for number in numbers {
            if let last = runs.last, last.upperBound + 1 == number { runs[runs.count - 1] = last.lowerBound...number }
            else { runs.append(number...number) }
        }
        let parts = runs.flatMap { $0.count > 2 ? ["\($0.lowerBound) to \($0.upperBound)"] : $0.map(String.init) }
        let list = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        return "macOS has no standard shortcuts for Desktops \(list), " + passes + "Set them " + place
    }

    /// No public address opens the list of Mission Control shortcuts itself.
    static let keyboardSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!

    static let stepsOffCaption = "“Move left a space” and “Move right a space” are off in macOS, so BetterTile may not reach every desktop. "
        + "Turn them on in Keyboard Settings › Keyboard Shortcuts › Mission Control."

    /// The steps after Keyboard Settings opens. The arrows come first: with
    /// them BetterTile reaches every desktop.
    static func shortcutGuide(stepsAreOn: Bool, missing: [Int]) -> ResultPillFeedback? {
        let place = "Click Keyboard Shortcuts…, then Mission Control. "
        guard stepsAreOn else {
            return .guide(title: "Turn on two shortcuts", detail: place + "Turn on “Move left a space” and “Move right a space”.")
        }
        guard let first = missing.first else { return nil }
        return missing.count == 1
            ? .guide(title: "Turn on one shortcut", detail: place + "Turn on “Switch to Desktop \(first)”.")
            : .guide(title: "Turn on the desktop shortcuts", detail: place + "Turn on “Switch to Desktop \(first)” and the others you need.")
    }

    /// Window Switcher and Desktop Bar both switch desktops, so both pages have
    /// this. The second row shows only while macOS lacks a shortcut.
    private var desktopSwitching: some View {
        SettingsGroup("Switch desktops") {
            SettingsRow("Use desktop shortcuts", caption: Self.desktopShortcutCaption) {
                Toggle("Use desktop shortcuts",
                       isOn: Binding(get: { options.desktopShortcuts }, set: { runtime.setDesktopShortcuts($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
            if options.desktopShortcuts,
               let caption = options.desktopStepsAreOn ? Self.missingShortcutCaption(options.missingDesktopShortcuts) : Self.stepsOffCaption {
                SettingsRow("Missing desktop shortcuts", caption: caption) {
                    Button("Keyboard Settings…") { runtime.openDesktopShortcutSettings() }
                }
            }
        }
    }

    /// Settings and setup say this before the user gives up the macOS switcher.
    static let shortcutCaption = "Command-Tab replaces the macOS app switcher. "
        + "Minimized, hidden and full-screen windows are under •••."

    /// Without desktop shortcuts, only a window can take the user to its desktop.
    static func barCaption(shortcuts: Bool) -> String {
        "Hover to preview a desktop. " + (shortcuts ? "Click to switch to it." : "Click to switch to it if it has an open window.")
    }

    private func shortcutRow(compact: Bool) -> some View {
        SettingsRow("Switch windows", caption: Self.shortcutCaption) {
            SwitcherShortcutPicker(runtime: runtime, compact: compact).fixedSize()
        }
    }

    @ViewBuilder private var switcher: some View {
        FeatureOffBanner(model: runtime.model, feature: .windowSwitcher,
                         message: "Turn it on to use \(runtime.shortcutWhenTurnedOn.keyName), or choose another shortcut below.")
        SettingsGroup("Shortcut") {
            ViewThatFits(in: .horizontal) {
                shortcutRow(compact: false).frame(minWidth: 560)
                shortcutRow(compact: true)
            }
            if options.shortcut != .off && options.activeTrigger == .off {
                SettingsRow("Shortcut paused", caption: options.problem ?? runtime.shortcutPauseReason) {
                    Button("Try Again") { runtime.chooseShortcut(options.shortcut) }
                }
            } else {
                problem
            }
            SettingsRow("Show on", caption: "Center the panel on this display.") {
                Picker("Show on", selection: Binding(get: { options.switcherDisplay },
                                                     set: { runtime.setSwitcherDisplay($0) })) {
                    ForEach(SwitcherDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow("Include windows on other desktops", caption: "Also includes them in Desktop Bar and Dock previews. Turn off to limit pictures to the current desktops.") {
                Toggle("Include windows on other desktops",
                       isOn: Binding(get: { options.remote }, set: { runtime.setIncludeOtherDesktops($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
        desktopSwitching
        SettingsGroup("View") {
            HStack(spacing: SettingsSpacing.s2) {
                ForEach(WindowSwitcherStyle.allCases, id: \.self) { style in
                    PictureChoice(style == .list ? "List" : "Grid",
                                  detail: style == .list ? "Scan names and window titles." : "Browse windows in cards.",
                                  isSelected: options.switcherStyle == style, thumbnailHeight: 130,
                                  action: { runtime.setSwitcherStyle(style) }) {
                        sample(.switcher, style: style)
                    }
                }
            }
            .padding(SettingsRadius.group - SettingsRadius.tile)
        }
        sizeGroup("Switcher size", value: options.switcherSize,
                  note: SwitchingSizeSample.switcherNote(options.switcherStyle, pictures: access.enabled),
                  set: { runtime.setSwitcherSize($0) },
                  natural: { SwitcherSizeSample.natural(switcherPanel($0)) }) { size, live in
            switcherSample(size, live: live)
        } footer: {
            tips(SwitchingSizeSample.switcherTips(options.shortcut))
        }
        GroupFooter(help: "Reset to Default keeps your shortcut choice.", isAtDefault: options.switcherIsAtDefault) {
            runtime.resetSwitcherSettings()
        }
        .settingsRowTestHook("reset")
        .settingsSearchRecedes()
    }

    private func switcherPanel(_ size: SwitchingSize) -> WindowSwitcherLayout {
        SwitchingSizeSample.switcherPanel(options.switcherStyle, size: size, pictures: access.enabled)
    }

    private func switcherSample(_ size: SwitchingSize, live: Bool) -> some View {
        SwitcherSizeSample(style: options.switcherStyle, layout: switcherPanel(size), scale: size.scale,
                           pictures: access.enabled, icons: icons, appearance: appearance, remote: options.remote,
                           interactive: live)
            // A new style or size starts a fresh sample.
            .id("\(options.switcherStyle.rawValue)-\(size.rawValue)-\(access.enabled)-\(options.remote)")
    }

    // MARK: Window Previews

    @ViewBuilder private var previews: some View {
        FeatureOffBanner(model: runtime.model, feature: .dockWindowPreviews,
                         message: "Window pictures have their own switch below. Window Switcher uses them too.")
        SettingsGroup("Window pictures") {
            WindowPreviewControls(access: access, inSettings: true)
            SettingsRow("Pictures from other desktops", caption: options.remote
                ? "Turn off to keep using names and icons for windows on other desktops."
                : "Include windows on other desktops in Window Switcher to show their pictures.") {
                if options.remote {
                    Toggle("Pictures from other desktops", isOn: Binding(
                        get: { access.includeOtherDesktops }, set: { access.setOtherDesktops($0) }
                    )).labelsHidden().toggleStyle(.switch)
                } else {
                    Button("Window Switcher") { show(.windowSwitcher) }
                }
            }
        } footer: {
            tips("\(scope.windows). \(scope.pictures)")
        }
        SettingsGroup("Dock hover") {
            SettingsRow("Show windows on hover", caption: "Point to an app in the Dock to see its windows, even when Desktop Bar is off.") {
                Toggle("Show windows on hover", isOn: Binding(get: { options.hoverApps }, set: { runtime.setDockHover($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
            problem
            HStack(spacing: SettingsSpacing.s2) {
                ForEach([DockWindowPreviewLayout.Axis.horizontal, .vertical], id: \.self) { axis in
                    PictureChoice(axis == .horizontal ? "Side by Side" : "Stacked",
                                  detail: axis == .horizontal ? "Follow the Dock edge." : "One column.",
                                  isSelected: options.previewAxis == axis, thumbnailHeight: 130,
                                  action: { runtime.setDockPreviewAxis(axis) }) {
                        axisThumbnail(axis)
                    }
                }
            }
            .padding(SettingsRadius.group - SettingsRadius.tile)
            SettingsRow("Style", caption: "Regular shows the window title and desktop under each picture. Compact shows only the desktop.") {
                Picker("Style", selection: Binding(get: { options.previewStyle }, set: { runtime.setPreviewStyle($0) })) {
                    Text("Regular").tag(DockWindowPreviewLayout.Style.regular)
                    Text("Compact").tag(DockWindowPreviewLayout.Style.compact)
                }
                .settingsSegmented()
            }
        }
        sizeGroup("Picture size", value: options.previewSize,
                  note: SwitchingSizeSample.previewNote(pictures: access.enabled),
                  set: { runtime.setPreviewSize($0) },
                  natural: { size in
                      SwitchingSizeSample.previewLayout(axis: options.previewAxis, style: options.previewStyle, size: size)
                          .map(PreviewSizeSample.natural) ?? CGSize(width: 1, height: 1)
                  }) { size, live in
            previewSample(size, live: live)
        }
        GroupFooter(help: "Reset to Default keeps your window picture choices and Screen Recording access.",
                    isAtDefault: options.previewsAreAtDefault) {
            runtime.resetPreviewSettings()
        }
        .settingsRowTestHook("reset")
        .settingsSearchRecedes()
    }

    /// Both arrangements at Medium on one shared scale, drawn like the live preview.
    @ViewBuilder private func axisThumbnail(_ axis: DockWindowPreviewLayout.Axis) -> some View {
        let layouts = DockWindowPreviewLayout.Axis.allCases.compactMap {
            SwitchingSizeSample.previewLayout(axis: $0, style: options.previewStyle, size: .medium)
        }
        if let layout = layouts.first(where: { $0.axis == axis }) {
            let sizes = layouts.map(PreviewSizeSample.natural)
            SizeThumbnail(natural: PreviewSizeSample.natural(layout),
                          largest: CGSize(width: sizes.map(\.width).max() ?? 1, height: sizes.map(\.height).max() ?? 1),
                          teal: false) {
                PreviewSizeSample(axis: axis, style: options.previewStyle, size: .medium, icon: icons.first ?? nil,
                                  finish: options.barFinish, appearance: appearance, remote: options.remote,
                                  interactive: false)
            }
        }
    }

    private func previewSample(_ size: SwitchingSize, live: Bool) -> some View {
        PreviewSizeSample(axis: options.previewAxis, style: options.previewStyle, size: size, icon: icons.first ?? nil,
                          finish: options.barFinish, appearance: appearance, remote: options.remote, interactive: live)
            .id("\(options.previewAxis.rawValue)-\(options.previewStyle.rawValue)-\(size.rawValue)-\(options.remote)")
    }

    // MARK: Desktop Bar

    @ViewBuilder private var desktopBar: some View {
        FeatureOffBanner(model: runtime.model, feature: .desktopBar, message: "Your choices below stay saved.")
        SettingsGroup(searchTitle: "Bar") {
            SettingsRow("Show Desktop Bar", caption: Self.barCaption(shortcuts: options.desktopShortcuts)) {
                Toggle("Show Desktop Bar", isOn: Binding(get: { options.dock }, set: { runtime.setDesktopBarEnabled($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
            SettingsRow("Placement", caption: options.barPlacement.isBesideDock ? Self.placementCaption : nil, controlAlignment: .top) {
                Picker("Placement", selection: Binding(get: { options.barPlacement }, set: { runtime.setBarPlacement($0) })) {
                    ForEach(DesktopBarPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .settingsSegmented()
                .help("Beside a vertical Dock, left is above it and right is below it.")
            }
            if !options.barPlacement.isBesideDock {
                SettingsRow("Display") {
                    Picker("Display", selection: Binding(get: { options.barDisplay }, set: { runtime.setBarDisplay($0) })) {
                        Text("Main display").tag(DesktopBarDisplay.main)
                        Text("Pointer display").tag(DesktopBarDisplay.pointer)
                    }
                    .labelsHidden()
                }
                SettingsRow("Stay visible", caption: "When off, point to the middle of the chosen edge to reveal the bar.") {
                    Toggle("Stay visible", isOn: Binding(get: { options.stayVisible }, set: { runtime.setBarStayVisible($0) }))
                        .labelsHidden().toggleStyle(.switch)
                }
            }
            if options.dock, let notice = options.barNotice {
                Label(notice, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            }
            problem
        }
        desktopSwitching
        SettingsGroup("Desktop style") {
            HStack(alignment: .top, spacing: SettingsSpacing.s2) {
                barChoice(.numbers, title: "Numbers", detail: "Switch directly.")
                barChoice(.thumbnails, title: "Miniatures", detail: "See window positions.")
                barChoice(.compact, title: "Buttons", detail: "Open a drawer.")
            }
            .padding(SettingsRadius.group - SettingsRadius.tile)
            if options.style != .compact {
                SettingsRow("Overflow", caption: "When two rows fill up, move a page at a time or scroll through desktops.") {
                    Picker("Overflow", selection: Binding(get: { options.barOverflow }, set: { runtime.setBarOverflow($0) })) {
                        Text("Pages").tag(DesktopBarOverflow.pages)
                        Text("Scroll").tag(DesktopBarOverflow.scroll)
                    }
                    .settingsSegmented()
                }
            }
            SettingsRow("Appearance", caption: "Applies to Desktop Bar and Dock previews.") {
                Picker("Appearance", selection: Binding(get: { options.barFinish }, set: { runtime.setBarFinish($0) })) {
                    Text("Clear").tag(DesktopBarFinish.clear)
                    Text("Regular").tag(DesktopBarFinish.regular)
                    Text("Solid").tag(DesktopBarFinish.solid)
                }
                .settingsSegmented()
            }
            if options.barPlacement.isBesideDock {
                SettingsRow("Match Dock size", caption: "Follow the Dock size. Two rows can be taller.") {
                    Toggle("Match Dock size", isOn: Binding(get: { options.matchDockSize }, set: { runtime.setMatchDockSize($0) }))
                        .labelsHidden().toggleStyle(.switch)
                }
            }
            SettingsRow("Show chevron", caption: Self.chevronCaption) {
                Toggle("Show chevron", isOn: Binding(get: { options.showsChevron }, set: { runtime.setShowsChevron($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
        } footer: {
            if options.barPlacement.isBesideDock {
                tips("If the Dock fills the edge, click the side button for the list or Control-click for grid.")
            }
        }
        if samplePage == page, options.style != .compact {
            SettingsGroup(searchTitle: "Sample") {
                SettingsRow("Sample desktops", caption: "Try a crowded bar without changing your desktops.") {
                    Picker("Sample desktops", selection: $sampleDesktops) {
                        ForEach([3, 7, 18], id: \.self) { count in Text(String(count)).tag(count) }
                    }
                    .settingsSegmented()
                }
            }
        }
        if options.followsDockSize {
            SettingsGroup("Preview with the Dock") {
                SettingsRow("Desktop Bar beside a sample Dock", caption: barSampleNote) {
                    sampleButton(open: "Try Desktop Bar")
                }
                if samplePage == page, let scene = barScene(nil) {
                    sampleStage(width: scene.size.width) { barStage(scene) }
                }
            } footer: {
                tips("Turn off Match Dock size to compare Small, Medium and Large.")
            }
        } else {
            sizeGroup("Bar size", value: options.barSize,
                      note: barSampleNote,
                      set: { runtime.setBarSize($0) },
                      natural: { BarSizeSample.natural(style: options.style, thickness: $0.barThickness) },
                      stageWidth: {
                          barScene($0.barThickness)?.size.width ?? 1
                      }
            ) { size, live in
                if live, let scene = barScene(size.barThickness) {
                    barStage(scene)
                } else {
                    BarSizeSample(style: options.style, thickness: size.barThickness, finish: options.barFinish,
                                  appearance: appearance)
                }
            }
        }
        GroupFooter(help: "Reset to Default turns the bar off. Your workspaces stay.",
                    isAtDefault: options.barIsAtDefault) {
            runtime.resetDesktopBarSettings()
        }
        .settingsRowTestHook("reset")
        .settingsSearchRecedes()
    }

    static let barSampleCaption = "In the sample, point to a desktop to preview it, click to switch, or open the list or grid. "
        + "Its windows are invented. Nothing changes on your Mac."

    static let placementCaption = "Uses the other side when only that has room."

    static let chevronCaption = "Click the chevron to fold the bar. The current desktop number stays visible when available."

    /// The sample caption, with the fold when the chevron is on.
    private var barSampleNote: String {
        Self.barSampleCaption + (options.showsChevron ? " Click the chevron to fold the sample bar." : "")
    }

    private func barScene(_ thickness: Double?) -> DesktopBarSampleScene? {
        DesktopBarSampleScene(style: options.style, thickness: thickness, showsChevron: options.showsChevron,
                              count: options.style == .compact ? 3 : sampleDesktops,
                              placement: options.barPlacement, overflow: options.barOverflow)
    }

    private func barStage(_ scene: DesktopBarSampleScene) -> some View {
        DesktopBarStage(scene: scene, finish: options.barFinish, appearance: appearance, icons: icons, remote: options.remote)
            .id("\(options.style)-\(options.barPlacement)-\(options.barOverflow)-\(scene.placements.count)-"
                + "\(scene.size.width)-\(scene.size.height)-\(options.remote)-\(scene.showsChevron)")
    }

    private func barChoice(_ style: DesktopBarStyle, title: String, detail: String) -> some View {
        PictureChoice(title, detail: detail, isSelected: options.style == style, thumbnailHeight: 100,
                      action: { runtime.setDesktopBarStyle(style) }) {
            sample(.desktopBar, bar: style)
        }
    }

    // MARK: Shared parts

    /// Three picture choices drawn on one scale and
    /// an optional sample at actual size. The sample uses local artwork only.
    private func sizeGroup<Sample: View, Footer: View>(
        _ label: String, value: SwitchingSize, note: String,
        set: @escaping (SwitchingSize) -> Void, natural: @escaping (SwitchingSize) -> CGSize,
        stageWidth: ((SwitchingSize) -> CGFloat)? = nil,
        @ViewBuilder sample: @escaping (SwitchingSize, Bool) -> Sample,
        @ViewBuilder footer: () -> Footer
    ) -> some View {
        let sizes = SwitchingSize.allCases.map(natural)
        let largest = CGSize(width: sizes.map(\.width).max() ?? 1, height: sizes.map(\.height).max() ?? 1)
        return SettingsGroup(label) {
            HStack(alignment: .top, spacing: SettingsSpacing.s2) {
                ForEach(SwitchingSize.allCases, id: \.self) { size in
                    PictureChoice(size.title, isSelected: value == size, thumbnailHeight: 100,
                                  action: { set(size) }) {
                        SizeThumbnail(natural: natural(size), largest: largest, teal: page == .desktopBar) {
                            sample(size, false)
                        }
                    }
                    .settingsFrameProbe("size choice \(size.title)")
                }
            }
            .padding(SettingsRadius.group - SettingsRadius.tile)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .settingsRowTestHook(label)
            SettingsRow(value.title, searchTitle: "Preview Size", caption: note) {
                sampleButton(open: "Preview Size")
            }
            if samplePage == page {
                sampleStage(width: stageWidth?(value) ?? natural(value).width) { sample(value, true) }
            }
        } footer: {
            footer()
        }
    }

    private func sizeGroup<Sample: View>(
        _ label: String, value: SwitchingSize, note: String,
        set: @escaping (SwitchingSize) -> Void, natural: @escaping (SwitchingSize) -> CGSize,
        stageWidth: ((SwitchingSize) -> CGFloat)? = nil,
        @ViewBuilder sample: @escaping (SwitchingSize, Bool) -> Sample
    ) -> some View {
        sizeGroup(label, value: value, note: note, set: set, natural: natural,
                  stageWidth: stageWidth, sample: sample) { EmptyView() }
    }

    private func sampleButton(open title: String) -> some View {
        Button(samplePage == page ? "Hide Sample" : title) {
            samplePage = samplePage == page ? nil : page
        }
        .help(samplePage == page ? "Hide the sample" : "Show invented windows at actual size. Nothing on your Mac changes.")
    }


    private func sampleStage(width: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        SwitchingSampleStage(teal: page == .desktopBar, width: width, content: content)
    }

    private func sample(_ page: SwitchingPage, style: WindowSwitcherStyle = .list,
                        axis: DockWindowPreviewLayout.Axis = .horizontal, bar: DesktopBarStyle = .numbers) -> some View {
        SwitchingExample(page: page, style: bar, switcher: style, axis: axis, options: options,
                         appearance: appearance, sampleIcons: icons)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private var problem: some View {
        if let message = options.problem {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(SettingsColor.text1)
                .padding(SettingsMetrics.rowInset)
                .settingsRowTestHook("problem")
        }
    }

    private func tips(_ text: String) -> some View {
        Text(text).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
    }
}

// MARK: - Size samples

/// Shared sample content. Every name and picture is invented.
enum SwitchingSamples {
    static let titles = ["Research", "Writing", "Planning"]
    static let apps = ["Safari", "Notes", "Calendar"]
    static let desktops = ["Desktop 1", "Desktop 2", "Desktop 3"]
    static let tints: [Color] = [.blue, .orange, .red]
    static let screen = BTRect(x: 0, y: 0, width: 1200, height: 800)
    static let dock = BTRect(x: 300, y: 744, width: 600, height: 56)
    static let display = DisplaySnapshot(id: .init(rawValue: "sample"), frame: screen, visibleFrame: screen, scaleFactor: 2)

    /// One invented window. `app` indexes `apps` and the sample icons.
    struct Window: Identifiable {
        let id: WindowID
        let app: Int
        let title: String
        let desktop: Int
        let tint: Color

        var appName: String { SwitchingSamples.apps[app] }
    }

    /// The switcher and Dock samples: one window on the current desktop,
    /// then windows on other desktops when the switcher includes them.
    static func switcherWindows(remote: Bool) -> [Window] {
        titles.indices.map { index in
            Window(id: WindowID(rawValue: "sample-switcher-\(index)"), app: index, title: titles[index],
                   desktop: remote ? index : 0, tint: tints[index])
        }
    }

    /// The windows on each Desktop Bar sample desktop, matching `items(selected:)`.
    static let barWindows: [Window] = [
        Window(id: WindowID(rawValue: "sample-bar-0"), app: 0, title: "Field guide", desktop: 0, tint: .blue),
        Window(id: WindowID(rawValue: "sample-bar-1"), app: 1, title: "Draft", desktop: 1, tint: .orange),
        Window(id: WindowID(rawValue: "sample-bar-2"), app: 0, title: "Sources", desktop: 1, tint: .indigo),
        Window(id: WindowID(rawValue: "sample-bar-3"), app: 2, title: "This week", desktop: 2, tint: .red),
        Window(id: WindowID(rawValue: "sample-bar-4"), app: 1, title: "Agenda", desktop: 2, tint: .yellow),
        Window(id: WindowID(rawValue: "sample-bar-5"), app: 0, title: "Bookings", desktop: 2, tint: .teal),
    ]

    static func items(selected: Int, count: Int = 3) -> [DesktopBarItem] {
        let half = BTRect(x: 0, y: 0, width: 600, height: 800)
        let arrangements = [[screen], [half, BTRect(x: 600, y: 0, width: 600, height: 800)],
                            [half, BTRect(x: 600, y: 0, width: 600, height: 400),
                             BTRect(x: 600, y: 400, width: 600, height: 400)]]
        return (0..<count).map { index in
            DesktopBarItem(desktop: .init(displayID: .init(rawValue: "sample"), spaceID: .init(rawValue: UInt64(index + 1))),
                           number: index + 1, name: titles.indices.contains(index) ? titles[index] : nil,
                           current: index == selected, mode: nil, screen: screen,
                           frames: arrangements.indices.contains(index) ? arrangements[index] : [],
                           vacancy: arrangements.indices.contains(index) ? nil : .empty)
        }
    }

    /// The production bar geometry beside a sample Dock. Nil thickness follows the Dock.
    /// With the chevron, `control` also holds the chevron at the Dock-facing end.
    static func placement(style: DesktopBarStyle, selected: Int, thickness: Double?,
                          showsChevron: Bool = false) -> DockCompanionPlacement? {
        DockCompanionPlacement(dock: dock, edge: .bottom, display: display, desktopCount: 3, style: style,
                               namedIndex: selected, customThickness: thickness, showsChevron: showsChevron)
    }
}

/// The Desktop Bar sample in production geometry: the bar beside a sample
/// Dock, with room above it for the drawer, its search field and the
/// desktop preview. The stage keeps one size while the current desktop changes.
@MainActor struct DesktopBarSampleScene {
    static let margin = 12.0
    /// One placement for each current desktop. A named current desktop widens its cell.
    let placements: [DockCompanionPlacement]
    let origin: BTPoint
    let size: CGSize
    /// The sample bar has a chevron that folds it. The fold changes no setting.
    let showsChevron: Bool
    let dock: BTRect?

    init?(style: DesktopBarStyle, thickness: Double?, showsChevron: Bool = false, count: Int = 3,
          placement: DesktopBarPlacement = .dock, overflow: DesktopBarOverflow = .pages) {
        guard [3, 7, 18].contains(count) else { return nil }
        let sampleDock = count == 3 ? SwitchingSamples.dock : BTRect(x: 232, y: 744, width: 736, height: 56)
        dock = placement.isBesideDock ? sampleDock : nil
        let placements = (0..<count).compactMap { index -> DockCompanionPlacement? in
            if let edge = placement.edge {
                let frame = BTRect(x: 0, y: 0, width: 600, height: 422)
                let display = DisplaySnapshot(id: SwitchingSamples.display.id, frame: frame, visibleFrame: frame)
                return DockCompanionPlacement(side: edge, display: display, desktopCount: count, style: style,
                                              thickness: thickness ?? 52, showsChevron: showsChevron, overflow: overflow)
            }
            return DockCompanionPlacement(dock: sampleDock, edge: .bottom, display: SwitchingSamples.display,
                desktopCount: count, style: style, namedIndex: index < 3 ? index : nil,
                customThickness: thickness, showsChevron: showsChevron, preferred: placement.dockEnd, overflow: overflow)
        }
        guard placements.count == count else { return nil }
        var rects: [BTRect] = []
        for placement in placements {
            let room = placement.drawerBounds(reserving: DockDrawerSearch.space)
            rects += [placement.control, room,
                      BTRect(x: room.minX, y: room.minY - DockDrawerSearch.space, width: room.size.width,
                             height: DockDrawerSearch.space)]
            rects += placement.bar.cellLengths.indices.compactMap { Self.preview(at: $0, in: placement) }
        }
        let minX = rects.map(\.minX).min() ?? 0
        let minY = rects.map(\.minY).min() ?? 0
        let maxX = rects.map(\.maxX).max() ?? 1
        let maxY = rects.map(\.maxY).max() ?? 1
        origin = BTPoint(x: minX - Self.margin, y: minY - Self.margin)
        size = CGSize(width: maxX - minX + 2 * Self.margin, height: maxY - minY + Self.margin)
        self.placements = placements
        self.showsChevron = showsChevron
    }

    /// The desktop under a screen point. Only the expanded bar body has
    /// desktops, so the chevron and a folded bar never preview one.
    static func desktopIndex(at point: BTPoint, in placement: DockCompanionPlacement, collapsed: Bool,
                             viewport: DesktopBarViewport? = nil) -> Int? {
        collapsed ? nil : placement.desktopIndex(at: point, in: viewport)
    }

    /// The desktop preview that production centers on the hovered number.
    static func preview(at index: Int, in placement: DockCompanionPlacement,
                        viewport: DesktopBarViewport? = nil) -> BTRect? {
        guard let center = placement.desktopCenter(at: index, in: viewport) else { return nil }
        return placement.desktopPreview(at: center, size: BTSize(width: 288, height: DesktopPreviewCard.height))
    }

    /// The drawer frame that production fits to the drawer's own height.
    static func drawer(in placement: DockCompanionPlacement, contentHeight: CGFloat) -> BTRect {
        placement.fittedDrawer(in: placement.drawerBounds(reserving: DockDrawerSearch.space),
                               contentHeight: contentHeight, anchorY: placement.toolsCenter.y)
    }

    /// The production drawer for the sample desktops: windows on the current
    /// desktop first, then the others when the switching tools include other
    /// desktops, then one tile per desktop. Labels match the real rows.
    static func drawer(grid: Bool, selected: Int, remote: Bool, icons: [NSImage?], count: Int = 3,
                       visit: @escaping @MainActor (Int) -> Void) -> DockCompanionDrawer {
        let names = SwitchingSamples.items(selected: selected, count: count).map(\.title)
        let all = SwitchingSamples.barWindows
        let order = all.filter { $0.desktop == selected } + (remote ? all.filter { $0.desktop != selected } : [])
        let windows = order.map { window in
            let destination = window.desktop == selected
                ? nil : WindowDestination(desktop: names[window.desktop], display: nil)
            return DockCompanionDrawer.Window(
                id: window.id, appName: window.appName, title: window.title,
                workspace: destination?.label ?? names[window.desktop], destination: destination,
                icon: (icons.indices.contains(window.app) ? icons[window.app] : nil).map { Image(nsImage: $0) })
        }
        let workspaces = names.indices.map { index in
            let here = index == selected
            return DockCompanionDrawer.Action(id: "sample-desktop-\(index)", title: names[index] + (here ? " ✓" : " ↗"),
                                              verb: here ? "Current desktop" : "Visit desktop", number: index + 1,
                                              caption: names[index], current: here) { visit(index) }
        }
        return DockCompanionDrawer(windows: windows, workspaces: workspaces, grid: grid, focus: { id in
            if let window = all.first(where: { $0.id == id }) { visit(window.desktop) }
        })
    }

    /// A screen rectangle in stage coordinates.
    func local(_ rect: BTRect) -> CGRect {
        CGRect(x: rect.minX - origin.x, y: rect.minY - origin.y, width: rect.size.width, height: rect.size.height)
    }
}

/// Draws one size choice with the factor that fits the largest sample, so
/// Small, Medium and Large keep their true proportions to each other.
private struct SizeThumbnail<Content: View>: View {
    let natural: CGSize
    let largest: CGSize
    let teal: Bool
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            let factor = min(1, (proxy.size.width - 12) / max(largest.width, 1),
                             (proxy.size.height - 12) / max(largest.height, 1))
            content
                .frame(width: natural.width, height: natural.height)
                .scaleEffect(max(0.01, factor))
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background { SwitchingBackdrop(teal: teal) }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The open sample sits on the same artwork as the picture choices. A wider
/// sample than the column scrolls sideways, so its size never changes.
/// The panels follow the system appearance, like the real ones.
private struct SwitchingSampleStage<Content: View>: View {
    let teal: Bool
    /// The sample's own width. The stage is never narrower than the column.
    let width: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal) {
            content
                .padding(.vertical, SettingsSpacing.s5)
                .containerRelativeFrame(.horizontal) { length, _ in max(length, width + 2 * SettingsSpacing.s5) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .fixedSize(horizontal: false, vertical: true)
        .background { SwitchingBackdrop(teal: teal) }
        .clipShape(.settings(PictureChoiceMetrics.pictureRadius))
        .padding(SettingsRadius.group - SettingsRadius.tile)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sample at actual size")
        .settingsFrameProbe("size sample")
    }
}

/// Invented wallpaper. It stays dark in both appearances; the panels on it do not.
struct SwitchingBackdrop: View {
    let teal: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: teal ? [Color(red: 0.04, green: 0.13, blue: 0.15), .teal] :
                            [Color(red: 0.05, green: 0.06, blue: 0.17), .indigo],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Ellipse().stroke(.white.opacity(0.38), lineWidth: 2)
                .frame(width: 540, height: 238).rotationEffect(.degrees(-44)).offset(x: 28, y: -40)
            Ellipse().fill(.white.opacity(0.20))
                .frame(width: 500, height: 90).rotationEffect(.degrees(-42)).offset(x: 42, y: 64)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }
}

/// A drawn window, never a capture. It draws no window controls of its own,
/// so a card shows only the panel's close and minimize controls.
struct SampleWindowArt: View {
    let tint: Color
    var cornerRadius: CGFloat = 8

    var body: some View {
        SampleWindowFill(tint: tint, cornerRadius: cornerRadius)
            // Real pictures keep the window's shape inside the card.
            .aspectRatio(16 / 10, contentMode: .fit)
    }
}

/// The same drawn window at any size.
struct SampleWindowFill: View {
    let tint: Color
    let cornerRadius: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let unit = max(3, min(proxy.size.width, proxy.size.height) / 12)
            VStack(alignment: .leading, spacing: unit * 0.7) {
                Rectangle().fill(.white.opacity(0.22)).frame(height: unit * 1.7)
                VStack(alignment: .leading, spacing: unit * 0.7) {
                    Capsule().fill(.white.opacity(0.88)).frame(width: proxy.size.width * 0.5, height: unit * 0.9)
                    ForEach([0.78, 0.66, 0.42], id: \.self) { fraction in
                        Capsule().fill(.white.opacity(0.42)).frame(width: proxy.size.width * fraction, height: unit * 0.5)
                    }
                }
                .padding(.horizontal, unit)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .background(LinearGradient(colors: [tint, tint.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipShape(.rect(cornerRadius: cornerRadius))
        }
        .accessibilityHidden(true)
    }
}

/// The real panels' search field: the native field over the panel glass.
/// It filters only the sample's invented windows.
private struct SampleSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let cancel: () -> Void
    let move: (_ forward: Bool) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> PickerSearchField {
        let field = PickerSearchField(text: text, prompt: prompt)
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search sample windows")
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: PickerSearchField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? field.fittingSize.width, height: proposal.height ?? PickerMaterial.searchHeight)
    }

    func updateNSView(_ field: PickerSearchField, context: Context) {
        context.coordinator.owner = self
        field.fillOpacity = reduceTransparency || contrast == .increased ? 1 : 0
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: SampleSearchField
        init(_ owner: SampleSearchField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? PickerSearchField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            owner.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveRight(_:)),
                 #selector(NSResponder.insertTab(_:)): owner.move(true)
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveLeft(_:)),
                 #selector(NSResponder.insertBacktab(_:)): owner.move(false)
            case #selector(NSResponder.cancelOperation(_:)): owner.cancel()
            default: return false
            }
            return true
        }
    }
}

/// The More button of the real panels. In the sample it explains itself
/// instead of opening the window actions.
private struct SampleMoreButton: View {
    let interactive: Bool
    let panel: String
    @State private var explains = false

    var body: some View {
        let glyph = Image(systemName: "ellipsis.circle").font(.system(size: 16, weight: .medium))
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        if interactive {
            Button { explains.toggle() } label: { glyph }
                .buttonStyle(.plain)
                .accessibilityLabel("Hidden windows, view options and settings")
                .help("Hidden windows, view options and settings")
                .popover(isPresented: $explains, arrowEdge: .bottom) {
                    Text("In \(panel), this button lists hidden and minimized windows, view options and Settings.")
                        .font(SettingsFont.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 220)
                        .padding(SettingsSpacing.s3)
                }
        } else {
            glyph
        }
    }
}

/// The real panels close after one Close or Minimize, and the window is gone
/// the next time. A sample follows the same rule, and gets its windows back
/// after the last one.
struct SamplePanelState<ID: Hashable> {
    private(set) var removed = Set<ID>()
    private(set) var closed: WindowSwitcherAction?

    mutating func perform(_ action: WindowSwitcherAction, on id: ID) {
        removed.insert(id)
        closed = action
    }

    mutating func showAgain(windows: Int) {
        if removed.count >= windows { removed = [] }
        closed = nil
    }
}

/// Stands in for a closed sample panel on the sample wallpaper.
struct ClosedSample: View {
    let panel: String
    let action: WindowSwitcherAction
    let show: () -> Void

    var body: some View {
        VStack(spacing: SettingsSpacing.s3) {
            Text("\(panel) closes after you \(action == .close ? "close" : "minimize") a window.")
                .font(.callout.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Show Again", action: show)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .transition(.opacity)
        .settingsRowTestHook("closed sample")
    }
}

/// The Window Switcher panel at the live size: the search field and More
/// button, then two grid cards or three list rows. In the stage, pointing
/// or clicking moves the highlight and typing filters. Close or minimize
/// removes a sample window and closes the panel, as in the real switcher.
/// Nothing switches.
private struct SwitcherSizeSample: View {
    let style: WindowSwitcherStyle
    let layout: WindowSwitcherLayout
    let scale: CGFloat
    let pictures: Bool
    let icons: [NSImage?]
    let appearance: OverlayAppearance
    let remote: Bool
    let interactive: Bool
    @State private var selected: WindowID?
    @State private var state = SamplePanelState<WindowID>()
    @State private var query = ""
    @State private var presentation = DetachedSearchPresentation()

    static func natural(_ layout: WindowSwitcherLayout) -> CGSize {
        CGSize(width: layout.size.width, height: layout.size.height)
    }

    private var grid: Bool { style == .grid }

    private var all: [SwitchingSamples.Window] {
        Array(SwitchingSamples.switcherWindows(remote: remote).prefix(SwitchingSizeSample.switcherSampleCount(style)))
    }

    private var shown: [SwitchingSamples.Window] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.filter { window in
            !state.removed.contains(window.id) && (trimmed.isEmpty || window.appName.localizedStandardContains(trimmed)
                || window.title.localizedStandardContains(trimmed) || tag(window).localizedStandardContains(trimmed))
        }
    }

    /// The switcher highlights the previous window first. A search highlights its first match.
    private var highlighted: WindowID? {
        let shown = shown
        if let selected, shown.contains(where: { $0.id == selected }) { return selected }
        return query.isEmpty && shown.count > 1 ? shown[1].id : shown.first?.id
    }

    var body: some View {
        if let action = state.closed {
            ClosedSample(panel: "Window Switcher", action: action) { state.showAgain(windows: all.count) }
            .frame(width: layout.size.width, height: layout.size.height + DetachedSearchGeometry.space)
        } else { panel }
    }

    @ViewBuilder private var panel: some View {
        let windows = shown
        let chosen = highlighted
        VStack(spacing: grid ? layout.spacing : 8) {
            HStack(spacing: 6) {
                Text("Windows").font(.headline)
                Text(windows.count, format: .number).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                SampleMoreButton(interactive: interactive, panel: "Window Switcher")
                    .frame(width: PickerMaterial.searchHeight, height: PickerMaterial.searchHeight)
                DetachedSearchButton(showsField: presentation.isOpen, prompt: "Search sample windows") {
                    guard interactive else { return }
                    toggleSearch()
                }
            }
            .padding(.horizontal, grid ? 0 : 4)
            .padding(.top, grid ? 0 : 4)

            Group {
                if grid {
                    HStack(spacing: layout.spacing) {
                        ForEach(windows) { card($0, selected: $0.id == chosen).frame(width: layout.cardWidth) }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    VStack(spacing: 0) {
                        ForEach(windows) { card($0, selected: $0.id == chosen) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay {
                if windows.isEmpty { Text("No matching windows").font(.body) }
            }
            .padding(.bottom, grid ? 0 : 4)
        }
        .padding(layout.inset)
        .frame(width: layout.size.width, height: layout.size.height)
        .workspaceGlass(appearance)
        .modifier(DetachedSearch(presentation: presentation, width: layout.size.width, appearance: appearance,
                                 finish: .clear, didCollapse: {}) {
            if interactive && presentation.isOpen {
                SampleSearchField(text: $query, prompt: "Search sample windows", cancel: toggleSearch) { move($0) }
            }
        })
        .frame(height: layout.size.height + (interactive ? DetachedSearchGeometry.space : 0))
    }

    private func toggleSearch() {
        presentation.isOpen.toggle()
        if !presentation.isOpen { query = "" }
    }

    private func move(_ forward: Bool) {
        let shown = shown
        guard !shown.isEmpty else { return }
        let current = highlighted.flatMap { id in shown.firstIndex { $0.id == id } } ?? 0
        selected = shown[(current + (forward ? 1 : shown.count - 1)) % shown.count].id
    }

    /// The desktop tag of the real rows: a destination on another desktop, or nothing here.
    private func destination(_ window: SwitchingSamples.Window) -> WindowDestination? {
        window.desktop == 0 ? nil : WindowDestination(desktop: SwitchingSamples.desktops[window.desktop], display: nil)
    }

    private func tag(_ window: SwitchingSamples.Window) -> String {
        destination(window)?.label ?? ""
    }

    private func card(_ window: SwitchingSamples.Window, selected: Bool) -> some View {
        let row = WindowSwitcherRow(id: window.id, appName: window.appName, title: window.title,
                                    workspaceLabel: tag(window), destination: destination(window))
        let activate = { if interactive { self.selected = window.id } }
        let remove: (WindowSwitcherAction, WindowID) -> Void = { action, id in
            query = ""
            presentation = DetachedSearchPresentation()
            withAnimation(.easeOut(duration: 0.16)) { state.perform(action, on: id) }
        }
        return WindowSwitcherCard(row: row, image: icons.indices.contains(window.app) ? icons[window.app] : nil,
            grid: grid, width: layout.cardWidth, height: layout.rowHeight, scale: scale,
            pictures: pictures, loaded: pictures, highlight: .init(selected: selected),
            windowAction: interactive ? remove : nil, choose: activate, point: activate) { radius, _ in
                SampleWindowArt(tint: window.tint, cornerRadius: radius)
            }
            .allowsHitTesting(interactive)
    }
}

/// Two Safari windows in the live Dock preview layout: the app once in the
/// header, then each picture with its title and desktop. Close and minimize
/// are the shared `WindowHoverActions`. In the stage, a click marks the
/// chosen picture. Close or minimize removes one and closes the preview, as
/// over the real Dock. Nothing opens.
private struct PreviewSizeSample: View {
    let axis: DockWindowPreviewLayout.Axis
    let style: DockWindowPreviewLayout.Style
    let size: SwitchingSize
    let icon: NSImage?
    let finish: DesktopBarFinish
    let appearance: OverlayAppearance
    let remote: Bool
    let interactive: Bool
    @State private var selected: Int?
    @State private var state = SamplePanelState<Int>()
    private static let titles = ["Field guide", "Trip planner"]
    private static let tints: [Color] = [.indigo, .teal]

    static func natural(_ layout: DockWindowPreviewLayout) -> CGSize {
        CGSize(width: layout.frame.size.width, height: layout.frame.size.height)
    }

    private var shown: [Int] { Self.titles.indices.filter { !state.removed.contains($0) } }

    var body: some View {
        let full = SwitchingSizeSample.previewLayout(axis: axis, style: style, size: size)
        let windows = shown
        // A closed sample window leaves the preview the size it has for the rest.
        let layout = SwitchingSizeSample.previewLayout(axis: axis, style: style, size: size, windows: max(1, windows.count))
        if let full, let action = state.closed {
            ClosedSample(panel: "Dock preview", action: action) { state.showAgain(windows: Self.titles.count) }
            .frame(width: full.frame.size.width, height: full.frame.size.height)
        } else if let full, let layout {
            let stack = layout.axis == .horizontal
                ? AnyLayout(HStackLayout(spacing: layout.spacing))
                : AnyLayout(VStackLayout(spacing: layout.spacing))
            VStack(alignment: .leading, spacing: layout.spacing) {
                HStack(spacing: 4) {
                    HStack(spacing: 6) {
                        if let icon {
                            Image(nsImage: icon).resizable().scaledToFit().frame(width: 18, height: 18)
                                .accessibilityHidden(true)
                        }
                        Text("Safari").font(.callout.weight(.semibold)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    SampleMoreButton(interactive: interactive, panel: "a Dock preview")
                        .frame(width: 24, height: 24)
                        .background(.regularMaterial, in: Circle())
                }
                .frame(height: DockWindowPreviewLayout.headerHeight)
                stack {
                    ForEach(windows, id: \.self) { index in
                        card(index, layout: layout)
                    }
                }
            }
            .padding(layout.inset)
            .frame(width: layout.frame.size.width, height: layout.frame.size.height, alignment: .topLeading)
            .dockGlass(appearance, finish: finish)
            .frame(width: full.frame.size.width, height: full.frame.size.height)
        }
    }

    private func card(_ index: Int, layout: DockWindowPreviewLayout) -> some View {
        let destination = remote && index > 0 ? WindowDestination(desktop: SwitchingSamples.desktops[index], display: nil) : nil
        let window = DockCompanionDrawer.Window(id: .init(rawValue: "sample-preview-\(index)"),
            appName: "Safari", title: Self.titles[index], workspace: destination?.label ?? "Here", destination: destination)
        let remove: (WindowSwitcherAction, WindowID) -> Void = { action, _ in
            withAnimation(.easeOut(duration: 0.16)) { state.perform(action, on: index) }
        }
        return DockWindowCard(window: window, layout: layout, loaded: true,
            action: interactive ? remove : nil, focus: { _ in selected = index }) {
                SampleWindowArt(tint: Self.tints[index], cornerRadius: 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay {
                if interactive && selected == index {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .allowsHitTesting(interactive)
    }
}

/// The production Desktop Bar alone, as the size choices draw it.
private struct BarSizeSample: View {
    let style: DesktopBarStyle
    let thickness: Double?
    let finish: DesktopBarFinish
    let appearance: OverlayAppearance

    /// The bar control alone, as the size choices draw it.
    static func natural(style: DesktopBarStyle, thickness: Double?) -> CGSize {
        guard let placement = SwitchingSamples.placement(style: style, selected: 0, thickness: thickness) else {
            return CGSize(width: 1, height: 1)
        }
        return CGSize(width: placement.control.size.width, height: placement.control.size.height)
    }

    var body: some View {
        if let placement = SwitchingSamples.placement(style: style, selected: 0, thickness: thickness) {
            DesktopBar(placement: placement, items: SwitchingSamples.items(selected: 0), visit: { _ in }, open: { _ in })
                .frame(width: placement.control.size.width, height: placement.control.size.height)
                .desktopBarGlass(appearance, bar: placement.bar, finish: finish)
        }
    }
}

/// The production Desktop Bar, drawer and desktop preview beside a sample
/// Dock. Pointing to a desktop previews it. A number, a preview or a window
/// switches the sample desktop. The list and grid buttons open the real
/// drawer, and its search button pops out the real search field. Nothing
/// changes on the Mac.
struct DesktopBarStage: View {
    let scene: DesktopBarSampleScene
    let finish: DesktopBarFinish
    let appearance: OverlayAppearance
    let icons: [NSImage?]
    let remote: Bool
    @State private var selected = 0
    @State private var navigation: DesktopBarNavigation?
    @State private var hovered: Int?
    @State private var drawer: Bool?
    @State private var search = DockDrawerSearch()
    /// The sample fold. It starts expanded and never reaches the live bar.
    @State private var collapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `drawer` opens the list (false) or grid (true) at once. Settings starts with it closed.
    init(scene: DesktopBarSampleScene, finish: DesktopBarFinish, appearance: OverlayAppearance, icons: [NSImage?],
         remote: Bool, drawer: Bool? = nil) {
        self.scene = scene
        self.finish = finish
        self.appearance = appearance
        self.icons = icons
        self.remote = remote
        _drawer = State(initialValue: drawer)
        if let position = scene.placements.first, position.bar.overflows {
            _navigation = State(initialValue: DesktopBarNavigation(position, current: 0))
        }
    }

    private struct Inputs: Equatable {
        let selected: Int
        let drawer: Bool?
        let remote: Bool
    }

    var body: some View {
        let placement = scene.placements[selected]
        let items = SwitchingSamples.items(selected: selected, count: scene.placements.count)
        ZStack(alignment: .topLeading) {
            // The empty desktop closes the drawer, as a click outside it does.
            Color.clear.contentShape(Rectangle()).onTapGesture { dismiss() }
                .accessibilityHidden(true)
            if let dock = scene.dock { dockTail(dock) }
            if drawer == nil && hovered == nil {
                // The caption above the sample says the same for VoiceOver.
                let side = scene.dock == nil
                let room = scene.local(placement.drawer)
                Text(collapsed ? "Click the chevron to show the bar."
                     : placement.bar.cellLengths.isEmpty ? "Open the list or grid."
                     : "Point to a desktop, or open the list or grid.")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .frame(width: side ? room.width - 12 : max(1, scene.size.width - 48))
                    .position(x: side ? room.midX : scene.size.width / 2,
                              y: side ? room.midY : scene.local(placement.control).minY / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            bar(placement, items: items)
            .frame(width: placement.control.size.width, height: placement.control.size.height)
            .onContinuousHover { phase in
                guard drawer == nil, !collapsed else { return }
                switch phase {
                case let .active(point):
                    let screen = BTPoint(x: placement.control.minX + point.x, y: placement.control.minY + point.y)
                    if let index = DesktopBarSampleScene.desktopIndex(at: screen, in: placement,
                                                                        collapsed: collapsed, viewport: navigation?.viewport),
                       index != hovered { show(index) }
                case .ended: break
                }
            }
            .offset(x: scene.local(placement.control).minX, y: scene.local(placement.control).minY)
            if collapsed {
                // A folded sample has no drawer or preview to click.
            } else if let grid = drawer {
                drawerSurface(grid, placement: placement)
            } else if let hovered, let frame = DesktopBarSampleScene.preview(at: hovered, in: placement,
                                                                                          viewport: navigation?.viewport) {
                let ids = windows(on: hovered).map(\.id)
                DesktopPreviewCard(item: items[hovered], ids: ids, icons: windows(on: hovered).map { icon($0.app) },
                                   thumbnails: nil) { visit(hovered) }
                    .frame(width: frame.size.width, height: frame.size.height)
                    .dockGlass(appearance, finish: finish)
                    .offset(x: scene.local(frame).minX, y: scene.local(frame).minY)
                    .transition(.opacity)
                    .id(hovered)
            }
        }
        .frame(width: scene.size.width, height: scene.size.height, alignment: .topLeading)
        .onHover { inside in if !inside { show(nil) } }
        .onChange(of: Inputs(selected: selected, drawer: drawer, remote: remote), initial: true) { _, inputs in
            if let grid = inputs.drawer { makeDrawer(grid: grid).prepareSearch() } else { search.reset() }
        }
        .onChange(of: navigation?.viewport.position) { hovered = nil }
        .onDisappear { search.reset() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Desktop Bar sample")
    }

    /// The production bar. With a chevron, the foldable bar draws its own
    /// glass and fold, and the fold stays in this sample.
    @ViewBuilder private func bar(_ placement: DockCompanionPlacement, items: [DesktopBarItem]) -> some View {
        let visitItem: (NativeSpaceID) -> Void = { id in
            if let index = items.firstIndex(where: { $0.id == id }) { visit(index) }
        }
        if placement.chevronFrame != nil {
            FoldableDesktopBar(placement: placement, items: items, appearance: appearance, finish: finish,
                               collapsed: Binding(get: { collapsed }, set: { fold($0) }), visit: visitItem, open: open, navigation: navigation)
        } else {
            DesktopBar(placement: placement, items: items, visit: visitItem, open: open, navigation: navigation)
                .frame(width: placement.control.size.width, height: placement.control.size.height)
                .desktopBarGlass(appearance, bar: placement.bar, finish: finish)
        }
    }

    /// The end of a sample Dock. The stage edge crops the rest.
    private func dockTail(_ dock: BTRect) -> some View {
        let frame = scene.local(dock)
        return HStack(spacing: 8) {
            ForEach(0..<10, id: \.self) { index in
                Group {
                    if let image = icon(index % SwitchingSamples.apps.count) {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.3))
                    }
                }
                .frame(width: 42, height: 42)
            }
        }
        .padding(.horizontal, 7)
        .frame(width: frame.width, height: frame.height, alignment: scene.placements[selected].anchor == .beforeDock ? .leading : .trailing)
        .clipped()
        .sampleDockGlass(appearance, thickness: frame.height)
        .offset(x: frame.minX, y: frame.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawerSurface(_ grid: Bool, placement: DockCompanionPlacement) -> some View {
        let view = makeDrawer(grid: grid)
        let frame = DesktopBarSampleScene.drawer(in: placement, contentHeight: view.contentHeight)
        let size = CGSize(width: frame.size.width, height: frame.size.height)
        return DockDrawerSurface(drawer: view, search: search, size: size, appearance: appearance, finish: finish,
                                 didCollapse: {})
            .frame(width: size.width, height: size.height)
            .offset(x: scene.local(frame).minX, y: scene.local(frame).minY)
            .transition(.opacity)
    }

    private func icon(_ app: Int) -> NSImage? { icons.indices.contains(app) ? icons[app] : nil }

    private func windows(on desktop: Int) -> [SwitchingSamples.Window] {
        SwitchingSamples.barWindows.filter { $0.desktop == desktop }
    }

    private func makeDrawer(grid: Bool) -> DockCompanionDrawer {
        var view = DesktopBarSampleScene.drawer(grid: grid, selected: selected, remote: remote, icons: icons,
                                                count: scene.placements.count, visit: { visit($0) })
        view.search = search
        view.changePresentation = { open(!grid) }
        view.toggleSearch = {
            if search.showsField { search.collapse() } else { search.showsField = true }
        }
        return view
    }

    private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.12) }

    private func show(_ desktop: Int?) {
        withAnimation(motion) { hovered = desktop }
    }

    private func visit(_ desktop: Int) {
        guard scene.placements.indices.contains(desktop) else { return }
        navigation?.reset(current: desktop)
        withAnimation(motion) {
            selected = desktop
            drawer = nil
            hovered = nil
        }
    }

    private func open(_ grid: Bool) {
        guard !collapsed else { return }
        withAnimation(motion) {
            hovered = nil
            drawer = drawer == grid ? nil : grid
        }
    }

    /// Folding closes the drawer and the preview first, so no hidden
    /// surface keeps a hover or a click. Reduce Motion folds at once.
    private func fold(_ value: Bool) {
        guard value != collapsed else { return }
        navigation?.reset(current: selected)
        var transaction = Transaction(animation: reduceMotion ? nil : .easeInOut(duration: 0.2))
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) {
            if value {
                drawer = nil
                hovered = nil
                search.reset()
            }
            collapsed = value
        }
    }

    private func dismiss() {
        guard drawer != nil || hovered != nil else { return }
        withAnimation(motion) {
            drawer = nil
            hovered = nil
        }
    }
}


private struct SwitcherShortcutPicker: View {
    let runtime: WorkspaceRuntime
    var compact = false

    var body: some View {
        if compact { options.pickerStyle(.menu) }
        else { options.pickerStyle(.segmented) }
    }

    private var options: some View {
        Picker("Shortcut", selection: Binding(get: { runtime.switching.shortcut }, set: { runtime.chooseShortcut($0) })) {
            Text("Off").tag(WorkspaceRuntime.Trigger.off)
            Text("Option-Tab").tag(WorkspaceRuntime.Trigger.option)
            Text("Command-Tab").tag(WorkspaceRuntime.Trigger.command)
        }
        .labelsHidden()
    }
}

@MainActor func switchingSampleIcons() -> [NSImage?] {
    ["com.apple.Safari", "com.apple.Notes", "com.apple.iCal"].map { bundle in
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle).map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
    }
}

/// Setup shares the preferences and actions with the Settings pages.
/// The example never reads the desktop or asks for Screen Recording.
struct SwitchingGuide: View {
    let runtime: WorkspaceRuntime?
    @Binding var page: SwitchingPage
    @State private var exampleStyle = WindowSwitcherStyle.grid
    @State private var exampleAxis = DockWindowPreviewLayout.Axis.horizontal

    var body: some View {
        let style = runtime?.switching.switcherStyle ?? exampleStyle
        let axis = runtime?.switching.previewAxis ?? exampleAxis
        VStack(spacing: 20) {
            Picker("Switching & Dock", selection: $page) {
                ForEach(SwitchingPage.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.large)
            .frame(maxWidth: 492)

            HStack(alignment: .center, spacing: 26) {
                SwitchingExample(page: page, style: runtime?.barStyle ?? .numbers, switcher: style, axis: axis,
                    options: runtime?.switching, appearance: runtime?.model.configuration.overlayAppearance ?? .init())
                VStack(alignment: .leading, spacing: 11) {
                    switch page {
                    case .switcher:
                        Text("Switch between windows").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Text(switcherHint)
                        if let runtime {
                            switcher(runtime)
                        }
                        HStack(spacing: 8) {
                            choice("Grid", symbol: "square.grid.2x2", selected: style == .grid) { setStyle(.grid) }
                            choice("List", symbol: "list.bullet", selected: style == .list) { setStyle(.list) }
                        }
                        .accessibilityElement(children: .contain).accessibilityLabel("Window Switcher view")
                        Text("Hold Shift to go back. Type to search, then press Return. Esc cancels. Hover to close (×) or minimize (−).")
                            .font(.callout).foregroundStyle(.primary.opacity(0.86))
                    case .previews:
                        Text("Window previews").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        HStack(spacing: 6) {
                            Text("Dock hover").font(.headline)
                            if let runtime {
                                Toggle("Show windows on hover", isOn: Binding(get: { runtime.hoverApps }, set: { runtime.setDockHover($0) }))
                                    .labelsHidden().toggleStyle(.switch)
                            }
                        }
                        HStack(spacing: 8) {
                            choice("Side by Side", symbol: "rectangle.split.2x1",
                                   selected: axis == .horizontal) { setAxis(.horizontal) }
                            choice("Stacked", symbol: "rectangle.split.1x2",
                                   selected: axis == .vertical) { setAxis(.vertical) }
                        }
                        .accessibilityElement(children: .contain).accessibilityLabel("Dock preview layout")
                        if let runtime {
                            WindowPreviewControls(access: runtime.model.windowPreviews)
                        } else {
                            Text("Pictures are optional. macOS requires Screen Recording to show them. This example uses sample windows and never asks for access.")
                        }
                    case .desktopBar:
                        Text("Your desktops by the Dock").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Text(SwitchingSettings.barCaption(shortcuts: runtime?.switching.desktopShortcuts ?? true)
                             + " Use the list or grid for workspaces and Saved Layouts.")
                        if let runtime {
                            desktopBar(runtime)
                        }
                        Text("When space is tight, the bar wraps or moves inward.")
                            .foregroundStyle(.primary.opacity(0.86))
                    }
                    if let problem = runtime?.switching.problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                    }
                }
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 332)
        }
        .onChange(of: page) { runtime?.switching.problem = nil }
    }

    private func choice(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                Text(title).font(.callout.weight(selected ? .semibold : .regular))
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.caption.bold()) }
            }
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(SettingsChoiceButtonStyle(isSelected: selected))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var switcherHint: String {
        switch runtime?.switching.shortcut ?? .off {
        case .off: "Choose a shortcut. Tap it to switch back, or hold the first key to browse windows."
        case .command: "Tap ⌘Tab to switch back. Keep Command down and press Tab or point to a window. Release Command to switch."
        case .option: "Tap ⌥Tab to switch back. Keep Option down and press Tab or point to a window. Release Option to switch."
        }
    }

    private func setStyle(_ style: WindowSwitcherStyle) {
        if let runtime { runtime.setSwitcherStyle(style) } else { exampleStyle = style }
    }

    private func setAxis(_ axis: DockWindowPreviewLayout.Axis) {
        if let runtime { runtime.setDockPreviewAxis(axis) } else { exampleAxis = axis }
    }

    // Swift 6.3.3 can crash compiling a bound actor method as a Binding setter.
    // Keep the setter closures explicit in both sections.
    @ViewBuilder private func switcher(_ runtime: WorkspaceRuntime) -> some View {
        let options = runtime.switching
        VStack(alignment: .leading, spacing: 10) {
            SwitcherShortcutPicker(runtime: runtime).controlSize(.large)
            Text(SwitchingSettings.shortcutCaption)
                .font(.callout).foregroundStyle(.primary.opacity(0.86))
            if options.shortcut != .off && options.activeTrigger == .off {
                HStack {
                    Text("Shortcut paused").font(.callout.weight(.medium))
                    Button("Try Again") { runtime.chooseShortcut(options.shortcut) }
                }
                // The line under the page shows the answer to Try Again.
                if options.problem == nil, let reason = runtime.shortcutPauseReason {
                    Text(reason).font(.callout)
                }
            }
            Toggle("Include windows on other desktops",
                   isOn: Binding(get: { options.remote }, set: { runtime.setIncludeOtherDesktops($0) }))
                .help("Applies to Window Switcher and Dock previews.")
        }
    }

    private func desktopBar(_ runtime: WorkspaceRuntime) -> some View {
        let options = runtime.switching
        return VStack(alignment: .leading, spacing: 12) {
            Toggle("Show Desktop Bar", isOn: Binding(get: { options.dock }, set: { runtime.setDesktopBarEnabled($0) }))
                .toggleStyle(.switch)
            Picker("Desktop style", selection: Binding(get: { options.style }, set: { runtime.setDesktopBarStyle($0) })) {
                Text("Numbers").tag(DesktopBarStyle.numbers)
                Text("Miniatures").tag(DesktopBarStyle.thumbnails)
                Text("Buttons").tag(DesktopBarStyle.compact)
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.large)
        }
    }
}

/// The illustration uses the production bar with local sample actions only.
/// App icons are resolved when the example appears and released with the view.
struct SwitchingExample: View {
    let page: SwitchingPage
    let style: DesktopBarStyle
    let switcher: WindowSwitcherStyle
    let axis: DockWindowPreviewLayout.Axis
    let options: SwitchingPreferences?
    let appearance: OverlayAppearance
    var sampleIcons: [NSImage?]?
    /// The setup tour moves the mark itself and draws on its own backdrop.
    var highlight: Int?
    var tourScale: CGFloat?
    @State private var setupIcons: [NSImage?] = []
    private var icons: [NSImage?] { sampleIcons ?? setupIcons }
    @State private var choice = 1
    private var selected: Int { highlight ?? choice }
    @State private var grid: Bool?
    /// The setup sample fold. It starts expanded and changes no setting.
    @State private var collapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let titles = SwitchingSamples.titles
    private let apps = SwitchingSamples.apps
    private let screen = SwitchingSamples.screen

    @ViewBuilder var body: some View {
        if sampleIcons == nil {
            setup
        } else if let tourScale {
            thumbnail.fixedSize().scaleEffect(tourScale)
        } else {
            Color.clear
                .background { backdrop }
                .overlay {
                    GeometryReader { proxy in
                        let size = proxy.size
                        let limit = thumbnailScale
                        thumbnail
                            .fixedSize()
                            .visualEffect { content, geometry in
                                let fit = min((size.width - 12) / max(1, geometry.size.width),
                                              (size.height - 12) / max(1, geometry.size.height))
                                return content.scaleEffect(max(0.01, min(fit, limit)))
                            }
                            .frame(width: size.width, height: size.height)
                    }
                }
                .environment(\.colorScheme, .dark)
        }
    }

    /// Fixed sample content prevents thumbnail buttons from competing with
    /// the enclosing picture choice. Setup alone shows the interactive bar.
    @ViewBuilder private var thumbnail: some View {
        switch page {
        case .switcher:
            exampleList(grid: switcher == .grid, search: true)
        case .previews:
            examplePreviews
        case .desktopBar:
            // Style pictures stay expanded and without the chevron.
            exampleBar(chevron: false)
        }
    }

    private var thumbnailScale: CGFloat {
        switch page {
        case .switcher: (switcher == .grid ? 0.76 : 0.61) * sizeScale(options?.switcherSize)
        case .previews: (axis == .horizontal ? 0.87 : 0.46) * sizeScale(options?.previewSize)
        case .desktopBar: 0.78
        }
    }

    private func sizeScale(_ size: SwitchingSize?) -> CGFloat {
        switch size ?? .medium {
        case .small: 0.85
        case .medium: 1
        case .large: 1.06
        }
    }

    private var setup: some View {
        ZStack {
            backdrop
            switch page {
            case .switcher:
                exampleList(grid: switcher == .grid, search: true)
                    .scaleEffect(min(1.1, options?.switcherSize.scale ?? 1))
            case .previews:
                examplePreviews
                    .scaleEffect(min(1.1, options?.previewSize.scale ?? 1))
            case .desktopBar:
                VStack(spacing: 14) {
                    if let grid {
                        exampleList(grid: grid)
                    } else {
                        VStack(spacing: 10) {
                            Text(titles[selected]).font(.headline)
                            DesktopDiagram(screen: screen, frames: items[selected].frames, icons: icons)
                                .frame(width: 198, height: 132)
                        }
                        .padding(14).dockGlass(appearance, radius: 20, finish: options?.barFinish ?? .clear)
                    }
                    exampleBar(chevron: options?.showsChevron ?? false)
                }
            }
        }
        .frame(width: 288, height: 322)
        .clipShape(.rect(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Example of \(page.rawValue)")
        .onAppear {
            guard icons.isEmpty else { return }
            setupIcons = switchingSampleIcons()
        }
    }

    private var backdrop: some View {
        SwitchingBackdrop(teal: page == .desktopBar)
    }

    private var examplePreviews: some View {
        WindowPreviewExample(axis: axis, icon: icons.first ?? nil, style: options?.previewStyle ?? .regular,
                             finish: options?.barFinish ?? .clear, appearance: appearance)
    }

    @ViewBuilder private func exampleList(grid: Bool, search: Bool = false) -> some View {
        let layout = grid ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 1))
        let list = VStack(spacing: 8) {
            if search {
                HStack(spacing: 8) {
                    Text("Windows").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "ellipsis.circle")
                    Image(systemName: "magnifyingglass")
                }
                .font(.callout).padding(.horizontal, 8).frame(height: 28)
            }
            layout {
                ForEach(apps.indices, id: \.self) { index in
                    let stack = grid ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 7))
                    stack {
                        if icons.indices.contains(index), let icon = icons[index] {
                            Image(nsImage: icon).resizable().frame(width: grid ? 38 : 26, height: grid ? 38 : 26)
                        } else {
                            Image(systemName: "app").frame(width: 26, height: 26)
                        }
                        if grid {
                            if search {
                                HStack(spacing: 3) {
                                    Text(apps[index]).font(.caption.weight(.medium)).minimumScaleFactor(0.8)
                                    if index == selected { exampleActions }
                                }
                            }
                        } else {
                            Text(apps[index]).fontWeight(.medium)
                            Text(titles[index]).foregroundStyle(.primary.opacity(0.86))
                            Spacer(minLength: 0)
                            if search, index == selected { exampleActions }
                        }
                    }
                    .lineLimit(1).padding(.vertical, 8).padding(.horizontal, grid ? 2 : 8)
                    .frame(maxWidth: .infinity)
                    .modifier(SwitchingSelection(surface: search && grid ? .grid : .list,
                                                 selected: search && index == selected, radius: 11))
                }
            }
        }
        .padding(10)
        .frame(width: 244)
        if search {
            list.workspaceGlass(appearance, radius: 20)
        } else {
            list.dockGlass(appearance, radius: 20, finish: options?.barFinish ?? .clear)
        }
    }

    private var exampleActions: some View {
        HStack(spacing: 3) {
            ForEach(WindowSwitcherAction.allCases, id: \.self) { action in
                SwitcherActionMark(action: action).scaleEffect(0.74).frame(width: 11, height: 11)
            }
        }
        .fixedSize()
    }

    private var items: [DesktopBarItem] { SwitchingSamples.items(selected: selected) }

    @ViewBuilder private func exampleBar(chevron: Bool) -> some View {
        if let placement = SwitchingSamples.placement(style: style, selected: selected,
                                                      thickness: options?.customThickness, showsChevron: chevron) {
            let visit: (NativeSpaceID) -> Void = { id in
                if let index = items.firstIndex(where: { $0.id == id }) { choice = index }
                grid = nil
            }
            let open: (Bool) -> Void = { value in
                guard !collapsed else { return }
                grid = grid == value ? nil : value
            }
            if placement.chevronFrame != nil {
                FoldableDesktopBar(placement: placement, items: items, appearance: appearance,
                                   finish: options?.barFinish ?? .clear,
                                   collapsed: Binding(get: { collapsed }, set: { fold($0) }), visit: visit, open: open)
            } else {
                DesktopBar(placement: placement, items: items, visit: visit, open: open)
                    .frame(width: placement.control.size.width, height: placement.control.size.height)
                    .desktopBarGlass(appearance, bar: placement.bar, finish: options?.barFinish ?? .clear)
            }
        }
    }

    /// Folding closes the list or grid. Reduce Motion folds at once.
    private func fold(_ value: Bool) {
        guard value != collapsed else { return }
        var transaction = Transaction(animation: reduceMotion ? nil : .easeInOut(duration: 0.2))
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) {
            if value { grid = nil }
            collapsed = value
        }
    }
}
