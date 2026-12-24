// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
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

    var scale: CGFloat {
        switch self {
        case .small: 0.84
        case .medium: 1
        case .large: 1.24
        }
    }

    var barThickness: Double {
        switch self {
        case .small: 38
        case .medium: 52
        case .large: 68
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
    var previewSize = SwitchingSize.medium
    var previewStyle = DockWindowPreviewLayout.Style.regular
    var matchDockSize = true
    var barSize = SwitchingSize.medium
    var barFinish = DesktopBarFinish.clear
    var customThickness: Double? { matchDockSize ? nil : barSize.barThickness }
    var remote = true
    var dock = false
    var hoverApps = true
    var previewAxis: DockWindowPreviewLayout.Axis = .horizontal
    var style = DesktopBarStyle.numbers
    var problem: String?
    var barNotice: String?
}

/// The examples use local artwork. Opening Settings must not register a
/// shortcut, start Dock observation or enumerate any windows.
struct SwitchingSettings: View {
    let runtime: WorkspaceRuntime
    let page: SettingsDestination
    let show: (SettingsDestination) -> Void
    @State private var icons: [NSImage?] = []

    private var options: SwitchingPreferences { runtime.switching }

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
        }
        .onDisappear { options.problem = nil }
    }

    @ViewBuilder private var switcher: some View {
        SettingsGroup("Shortcut") {
            SettingsRow("Switch windows", caption: "Command-Tab replaces the macOS app switcher and cycles one window at a time.") {
                SwitcherShortcutPicker(runtime: runtime).fixedSize()
            }
            if options.shortcut != .off && options.activeTrigger == .off {
                SettingsRow("Shortcut paused", caption: options.problem) {
                    Button("Try Again") { runtime.chooseShortcut(options.shortcut) }
                }
            } else {
                problem
            }
            SettingsRow("Include windows on other desktops", caption: "Also shows them in Desktop Bar and Dock previews.") {
                Toggle("Include windows on other desktops",
                       isOn: Binding(get: { options.remote }, set: { runtime.setIncludeOtherDesktops($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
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
            sizePicker("Switcher size", value: options.switcherSize) { runtime.setSwitcherSize($0) }
        } footer: {
            tips("Tap to switch back. Hold Command or Option and press Tab to cycle windows. Add Shift to go back. Release to choose or press Esc to cancel.")
        }
        SettingsGroup {
            previewLink
        }
    }

    private var previewLink: some View {
        let access = runtime.model.windowPreviews
        return SettingsRow("Screen Recording · \(access.status)", caption: access.detail(motion: runtime.model.effectiveWindowMotion)) {
            Button("Window Previews") { show(.windowPreviews) }
        }
        .previewPermissionStatus(access)
    }

    @ViewBuilder private var previews: some View {
        SettingsGroup("Dock hover") {
            SettingsRow("Show windows on hover", caption: options.dock
                ? "Point to a Dock app to see its windows. Choose an open window or restore a minimized one."
                : "Turn on Desktop Bar to see windows when you hover over a Dock app.") {
                if options.dock {
                    Toggle("Show windows on hover", isOn: Binding(get: { options.hoverApps }, set: { runtime.setDockHover($0) }))
                        .labelsHidden().toggleStyle(.switch)
                } else {
                    Button("Desktop Bar") { show(.desktopBar) }
                }
            }
            HStack(spacing: SettingsSpacing.s2) {
                ForEach([DockWindowPreviewLayout.Axis.horizontal, .vertical], id: \.self) { axis in
                    PictureChoice(axis == .horizontal ? "Side by Side" : "Stacked",
                                  isSelected: options.previewAxis == axis, thumbnailHeight: 130,
                                  action: { runtime.setDockPreviewAxis(axis) }) {
                        sample(.previews, axis: axis)
                    }
                }
            }
            .padding(SettingsRadius.group - SettingsRadius.tile)
            SettingsRow("Style", caption: "Regular shows the app icon and name under each picture. Compact hides the label.") {
                Picker("Style", selection: Binding(get: { options.previewStyle }, set: { runtime.setPreviewStyle($0) })) {
                    Text("Regular").tag(DockWindowPreviewLayout.Style.regular)
                    Text("Compact").tag(DockWindowPreviewLayout.Style.compact)
                }
                .settingsSegmented()
            }
            sizePicker("Picture size", value: options.previewSize) { runtime.setPreviewSize($0) }
        }
        SettingsGroup("Window pictures") {
            let access = runtime.model.windowPreviews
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
        }
    }

    @ViewBuilder private var desktopBar: some View {
        SettingsGroup {
            SettingsRow("Show Desktop Bar", caption: "Hover to preview a desktop. Click to switch to it.") {
                Toggle("Show Desktop Bar", isOn: Binding(get: { options.dock }, set: { runtime.setDesktopBarEnabled($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
            if options.dock, let notice = options.barNotice {
                Label(notice, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            }
            problem
        }
        SettingsGroup("Desktop style") {
            HStack(alignment: .top, spacing: SettingsSpacing.s2) {
                barChoice(.numbers, title: "Numbers")
                barChoice(.thumbnails, title: "Miniatures")
                barChoice(.compact, title: "Buttons")
            }
            .padding(SettingsRadius.group - SettingsRadius.tile)
            SettingsRow("Appearance", caption: "Applies to Desktop Bar and Dock previews.") {
                Picker("Appearance", selection: Binding(get: { options.barFinish }, set: { runtime.setBarFinish($0) })) {
                    Text("Clear").tag(DesktopBarFinish.clear)
                    Text("Regular").tag(DesktopBarFinish.regular)
                    Text("Solid").tag(DesktopBarFinish.solid)
                }
                .settingsSegmented()
            }
            SettingsRow("Match Dock size", caption: "Follow the height or width of the Dock as it changes.") {
                Toggle("Match Dock size", isOn: Binding(get: { options.matchDockSize }, set: { runtime.setMatchDockSize($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
            if !options.matchDockSize {
                sizePicker("Bar size", value: options.barSize) { runtime.setBarSize($0) }
            }
        } footer: {
            tips("Use the list and grid buttons for windows, workspaces and Saved Layouts. If the Dock fills the edge, the bar moves inward.")
        }
        SettingsGroup {
            previewLink
        }
    }

    private func barChoice(_ style: DesktopBarStyle, title: String) -> some View {
        PictureChoice(title, isSelected: options.style == style, thumbnailHeight: 100,
                      action: { runtime.setDesktopBarStyle(style) }) {
            sample(.desktopBar, bar: style)
        }
    }

    private func sample(_ page: SwitchingPage, style: WindowSwitcherStyle = .list,
                        axis: DockWindowPreviewLayout.Axis = .horizontal, bar: DesktopBarStyle = .numbers) -> some View {
        SwitchingExample(page: page, style: bar, switcher: style, axis: axis, options: options,
                         appearance: runtime.model.configuration.overlayAppearance, sampleIcons: icons)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func sizePicker(_ label: String, value: SwitchingSize, set: @escaping (SwitchingSize) -> Void) -> some View {
        SettingsRow(label) {
            Picker(label, selection: Binding(get: { value }, set: { set($0) })) {
                Text("Small").tag(SwitchingSize.small)
                Text("Medium").tag(SwitchingSize.medium)
                Text("Large").tag(SwitchingSize.large)
            }
            .settingsSegmented()
        }
    }

    @ViewBuilder private var problem: some View {
        if let message = options.problem {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(SettingsColor.text1)
                .padding(SettingsMetrics.rowInset)
        }
    }

    private func tips(_ text: String) -> some View {
        Text(text).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
    }
}

private struct SwitcherShortcutPicker: View {
    let runtime: WorkspaceRuntime
    var body: some View {
        Picker("Shortcut", selection: Binding(get: { runtime.switching.shortcut }, set: { runtime.chooseShortcut($0) })) {
            Text("Off").tag(WorkspaceRuntime.Trigger.off)
            Text("Option-Tab").tag(WorkspaceRuntime.Trigger.option)
            Text("Command-Tab").tag(WorkspaceRuntime.Trigger.command)
        }
        .pickerStyle(.segmented).labelsHidden()
    }
}

@MainActor private func switchingSampleIcons() -> [NSImage?] {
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
                            choice("List", symbol: "list.bullet", selected: style == .list) { setStyle(.list) }
                            choice("Grid", symbol: "square.grid.2x2", selected: style == .grid) { setStyle(.grid) }
                        }
                        .accessibilityElement(children: .contain).accessibilityLabel("Window Switcher view")
                        Text("Hold Shift to go back. Type to search, then press Return. Esc cancels. Hover to close (×) or minimize (−).")
                            .font(.callout).foregroundStyle(.primary.opacity(0.86))
                    case .previews:
                        Text("Window previews").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        HStack(spacing: 6) {
                            Text("Dock hover").font(.headline)
                            if let runtime, !runtime.switching.dock || !runtime.hoverApps {
                                Button("Set Up in Desktop Bar…") { page = .desktopBar }
                                    .buttonStyle(.link).font(.callout)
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
                        Text("Hover to preview a desktop. Click to switch. Use the list or grid for workspaces and Saved Layouts.")
                        if let runtime {
                            desktopBar(runtime)
                        }
                        Text("When space is tight, the bar wraps or moves inward.")
                            .foregroundStyle(.primary.opacity(0.86))
                    }
                    if let problem = runtime?.switching.problem, page != .previews {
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
            Text("Command-Tab replaces the macOS app switcher.")
                .font(.callout).foregroundStyle(.primary.opacity(0.86))
            if options.shortcut != .off && options.activeTrigger == .off {
                HStack {
                    Text("Shortcut paused").font(.callout.weight(.medium))
                    Button("Try Again") { runtime.chooseShortcut(options.shortcut) }
                }
            }
            Toggle("Include windows on other desktops",
                   isOn: Binding(get: { options.remote }, set: { runtime.setIncludeOtherDesktops($0) }))
                .help("Applies to Window Switcher and the window list in Desktop Bar.")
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
            Toggle("Show windows when I hover over a Dock app",
                   isOn: Binding(get: { options.hoverApps }, set: { runtime.setDockHover($0) }))
        }
    }
}

/// The illustration uses the production bar with local sample actions only.
/// App icons are resolved when the example appears and released with the view.
private struct SwitchingExample: View {
    let page: SwitchingPage
    let style: DesktopBarStyle
    let switcher: WindowSwitcherStyle
    let axis: DockWindowPreviewLayout.Axis
    let options: SwitchingPreferences?
    let appearance: OverlayAppearance
    var sampleIcons: [NSImage?]?
    @State private var setupIcons: [NSImage?] = []
    private var icons: [NSImage?] { sampleIcons ?? setupIcons }
    @State private var selected = 1
    @State private var grid: Bool?
    private let titles = ["Research", "Writing", "Planning"]
    private let apps = ["Safari", "Notes", "Calendar"]
    private let screen = BTRect(x: 0, y: 0, width: 1200, height: 800)

    @ViewBuilder var body: some View {
        if sampleIcons == nil {
            setup
        } else {
            Color.clear
                .background { backdrop }
                .overlay { thumbnail }
                .environment(\.colorScheme, .dark)
        }
    }

    /// Fixed sample content prevents thumbnail buttons from competing with
    /// the enclosing picture choice. Setup alone shows the interactive bar.
    @ViewBuilder private var thumbnail: some View {
        switch page {
        case .switcher:
            exampleList(grid: switcher == .grid, search: true)
                .scaleEffect((switcher == .grid ? 0.76 : 0.61) * sizeScale(options?.switcherSize))
        case .previews:
            examplePreviews
                .scaleEffect((axis == .horizontal ? 0.87 : 0.46) * sizeScale(options?.previewSize))
        case .desktopBar:
            exampleBar.scaleEffect(0.78)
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
                    exampleBar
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
        let teal = page == .desktopBar
        return ZStack {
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
        .accessibilityHidden(true)
    }

    private var examplePreviews: some View {
        WindowPreviewExample(axis: axis, icon: icons.first ?? nil, style: options?.previewStyle ?? .regular,
                             finish: options?.barFinish ?? .clear, appearance: appearance)
    }

    @ViewBuilder private func exampleList(grid: Bool, search: Bool = false) -> some View {
        let layout = grid ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 1))
        let list = VStack(spacing: 8) {
            if search {
                Label("Search windows", systemImage: "magnifyingglass")
                    .font(.callout).foregroundStyle(.primary.opacity(0.80))
                    .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).frame(height: 28)
                    .background(.white.opacity(0.12), in: .rect(cornerRadius: 9))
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
                    .background(search && index == selected ? Color.accentColor : .clear,
                                in: .rect(cornerRadius: 11))
                }
            }
        }
        .padding(10)
        .frame(width: 244)
        if search {
            list.workspaceGlass(radius: 20)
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

    private var items: [DesktopBarItem] {
        let half = BTRect(x: 0, y: 0, width: 600, height: 800)
        let arrangements = [[screen], [half, BTRect(x: 600, y: 0, width: 600, height: 800)],
                            [half, BTRect(x: 600, y: 0, width: 600, height: 400),
                             BTRect(x: 600, y: 400, width: 600, height: 400)]]
        return titles.indices.map { index in
            DesktopBarItem(desktop: .init(displayID: .init(rawValue: "sample"), spaceID: .init(rawValue: UInt64(index + 1))),
                           number: index + 1, name: titles[index], current: index == selected,
                           mode: nil, screen: screen, frames: arrangements[index])
        }
    }

    @ViewBuilder private var exampleBar: some View {
        let display = DisplaySnapshot(id: .init(rawValue: "sample"), frame: screen, visibleFrame: screen, scaleFactor: 2)
        if let placement = DockCompanionPlacement(dock: .init(x: 300, y: 744, width: 600, height: 56),
                                                   edge: .bottom, display: display, desktopCount: 3,
                                                   style: style, namedIndex: selected, customThickness: options?.customThickness) {
            DesktopBar(placement: placement, items: items, visit: { id in
                if let index = items.firstIndex(where: { $0.id == id }) { selected = index }
                grid = nil
            }, open: { value in grid = grid == value ? nil : value })
            .frame(width: placement.control.size.width, height: placement.control.size.height)
            .desktopBarGlass(appearance, bar: placement.bar, finish: options?.barFinish ?? .clear)
        }
    }
}
