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

/// Reflect registration separately from the saved choice. A suspended event tap
/// or a collision must never look like an active shortcut in Settings.
@MainActor @Observable final class SwitchingPreferences {
    var page = SwitchingPage.switcher
    var activeTrigger = WorkspaceRuntime.Trigger.off
    var shortcut = WorkspaceRuntime.Trigger.off
    var switcherStyle: WindowSwitcherStyle = .list
    var remote = true
    var dock = false
    var hoverApps = true
    var previewAxis: DockWindowPreviewLayout.Axis = .horizontal
    var style = DesktopBarStyle.numbers
    var problem: String?
}

struct SwitchingSettings: View {
    let runtime: WorkspaceRuntime

    static func makeWindow(runtime: WorkspaceRuntime) -> NSWindow {
        SettingsWindowChrome.makeGuidedWindow(
            host: NSHostingController(rootView: Self(runtime: runtime)), title: "Switching & Dock",
            minimum: .init(width: 680, height: 452), size: .init(width: 742, height: 462))
    }

    var body: some View {
        @Bindable var options = runtime.switching
        ScrollView {
            SwitchingGuide(runtime: runtime, page: $options.page)
                .padding(.horizontal, 26)
                .padding(.top, 10)
                .padding(.bottom, 26)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minWidth: 680, minHeight: 420)
        .guidedWindowBackground(runtime.model.configuration.overlayAppearance)
    }
}

/// Both entry points use the same actions. The example never observes the
/// desktop or asks for Screen Recording, including in the setup preview.
struct SwitchingGuide: View {
    let runtime: WorkspaceRuntime?
    @Binding var page: SwitchingPage
    @State private var exampleStyle = WindowSwitcherStyle.list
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
                SwitchingExample(page: page, style: runtime?.barStyle ?? .numbers, switcher: style, axis: axis)
                VStack(alignment: .leading, spacing: 11) {
                    switch page {
                    case .switcher:
                        Text("Switch between windows").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Text("Tap to switch back. Hold to browse, then release to switch.")
                        if let runtime {
                            switcher(runtime)
                        }
                        HStack(spacing: 8) {
                            choice("List", symbol: "list.bullet", selected: style == .list) { setStyle(.list) }
                            choice("Grid", symbol: "square.grid.2x2", selected: style == .grid) { setStyle(.grid) }
                        }
                        .accessibilityElement(children: .contain).accessibilityLabel("Window Switcher view")
                        Text("Add Shift to go back. Type to search, then press Return to switch. Esc cancels.")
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
                        Text("Hover to preview a desktop. Click to switch. Open the list or grid to choose a workspace or Saved Layout.")
                        if let runtime {
                            desktopBar(runtime)
                        }
                        Text("The bar fits beside the Dock and shrinks to buttons when space is tight.")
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
            Picker("Shortcut", selection: Binding(get: { options.shortcut }, set: { runtime.chooseShortcut($0) })) {
                Text("Off").tag(WorkspaceRuntime.Trigger.off)
                Text("Option-Tab").tag(WorkspaceRuntime.Trigger.option)
                Text("Command-Tab").tag(WorkspaceRuntime.Trigger.command)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.large)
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
    @State private var icons: [NSImage?] = []
    @State private var selected = 1
    @State private var grid: Bool?
    private let titles = ["Research", "Writing", "Planning"]
    private let apps = ["Safari", "Notes", "Calendar"]
    private let screen = BTRect(x: 0, y: 0, width: 1200, height: 800)

    var body: some View {
        ZStack {
            backdrop
            switch page {
            case .switcher:
                exampleList(grid: switcher == .grid, search: true)
            case .previews:
                WindowPreviewExample(axis: axis, icon: icons.first ?? nil)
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
                        .padding(14).workspaceGlass(radius: 20)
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
            icons = ["com.apple.Safari", "com.apple.Notes", "com.apple.iCal"].map { bundle in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle).map {
                    NSWorkspace.shared.icon(forFile: $0.path)
                }
            }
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
        .frame(width: 288, height: 322)
        .accessibilityHidden(true)
    }

    private func exampleList(grid: Bool, search: Bool = false) -> some View {
        let layout = grid ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 1))
        return VStack(spacing: 8) {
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
                            if search { Text(titles[index]).font(.caption.weight(.medium)) }
                        } else {
                            Text(apps[index]).fontWeight(.medium)
                            Text(titles[index]).foregroundStyle(.primary.opacity(0.86))
                            Spacer(minLength: 0)
                        }
                    }
                    .lineLimit(1).padding(.vertical, 8).padding(.horizontal, grid ? 2 : 8)
                    .frame(maxWidth: .infinity)
                    .background((search || !grid) && index == selected ? Color.accentColor : .clear,
                                in: .rect(cornerRadius: 11))
                }
            }
        }
        .padding(10)
        .frame(width: 244)
        .workspaceGlass(radius: 20)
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
                                                   style: style, namedIndex: selected) {
            DesktopBar(placement: placement, items: items, visit: { id in
                if let index = items.firstIndex(where: { $0.id == id }) { selected = index }
                grid = nil
            }, open: { value in grid = grid == value ? nil : value })
            .frame(width: placement.control.size.width, height: placement.control.size.height)
            .workspaceGlass(radius: 19)
        }
    }
}
